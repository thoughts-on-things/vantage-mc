//! World-level helpers for the friendly `render` command.
//!
//! Locates a save's overworld region directory (classic `<save>/region` or the
//! newer `<save>/dimensions/minecraft/overworld/region`), indexes its region
//! files once (Anvil or Linear, see region.zig), scans the populated chunk
//! bounds from those indexes, and assembles a block grid spanning many
//! regions — so cross-region face culling is automatic, with no seams between
//! regions.

const std = @import("std");
const region = @import("region.zig");
const linear = @import("linear.zig");
const grid = @import("grid.zig");
const chunk = @import("chunk.zig");
const compress = @import("compress.zig");
const nbt = @import("nbt.zig");

pub const LoadedRegion = struct {
    x: i32,
    z: i32,
    /// Which chunks the file holds.
    present: region.Presence,
    /// How to find a chunk in the file. Chunk payloads are NOT held here:
    /// they're read from `path` per tile window, so memory stays flat no
    /// matter how many regions a world has.
    index: Index,
    path: []const u8,
    /// Changes whenever the region's location table or file metadata changes.
    /// Live-server tile revisions fold the overlapping region revisions into a
    /// stable cache key without hashing multi-megabyte chunk payloads.
    revision: u64,
};

pub const Index = union(region.Format) {
    /// The file's location table — its first 4 KiB (shorter if truncated).
    anvil: []const u8,
    /// The file's zstd frame table.
    linear: linear.Layout,

    fn dupe(self: Index, a: std.mem.Allocator) !Index {
        return switch (self) {
            .anvil => |table| .{ .anvil = try a.dupe(u8, table) },
            .linear => |l| .{ .linear = .{ .version = l.version, .grid = l.grid, .frames = try a.dupe(linear.Frame, l.frames) } },
        };
    }

    fn deinit(self: Index, a: std.mem.Allocator) void {
        switch (self) {
            .anvil => |table| a.free(table),
            .linear => |l| a.free(l.frames),
        }
    }
};

pub const ChunkBounds = struct {
    min_cx: i32 = 0,
    min_cz: i32 = 0,
    max_cx: i32 = 0,
    max_cz: i32 = 0,
    count: usize = 0,

    pub fn spanX(self: ChunkBounds) i32 {
        return self.max_cx - self.min_cx + 1;
    }
    pub fn spanZ(self: ChunkBounds) i32 {
        return self.max_cz - self.min_cz + 1;
    }
};

/// Find the overworld region directory for a save path. Accepts a save dir
/// (either layout) or a region dir handed in directly. Returns null if none has
/// region files.
pub fn findRegionDir(arena: std.mem.Allocator, io: std.Io, save_dir: []const u8) !?[]const u8 {
    const subs = [_][]const u8{
        "", // already a region dir
        "/region",
        "/dimensions/minecraft/overworld/region",
    };
    for (subs) |sub| {
        const path = try std.fmt.allocPrint(arena, "{s}{s}", .{ save_dir, sub });
        if (try dirHasRegions(io, path)) return path;
    }
    return null;
}

pub fn dirHasRegions(io: std.Io, path: []const u8) !bool {
    var dir = std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch return false;
    defer dir.close(io);
    var it = dir.iterate();
    while (try it.next(io)) |e| {
        if (e.kind == .file and region.parseName(e.name) != null) return true;
    }
    return false;
}

/// Index every region file (`r.X.Z.mca` or `r.X.Z.linear`) in a region
/// directory (once). Only each file's header is read here — the 4 KiB Anvil
/// location table, or Linear's frame table and chunk list — since a large
/// world's region set can be tens of GB, which used to be loaded whole and
/// held for the entire render, OOM-killing the process. Payloads stream in
/// `assembleWindow`. A directory caught mid-conversion with both formats of
/// one region keeps the more recently written file. `previous` is the last
/// catalog of this directory (empty for a first scan): unchanged Linear v2
/// files reuse its chunk lists rather than decompressing every bucket again.
pub fn loadRegions(arena: std.mem.Allocator, io: std.Io, region_dir: []const u8, previous: []const LoadedRegion) ![]LoadedRegion {
    var prior = std.StringHashMap(*const LoadedRegion).init(arena);
    defer prior.deinit();
    for (previous) |*r| if (r.index == .linear) try prior.put(r.path, r);

    var candidates: std.ArrayList(Candidate) = .empty;
    {
        var dir = try std.Io.Dir.cwd().openDir(io, region_dir, .{ .iterate = true });
        defer dir.close(io);
        var it = dir.iterate();
        while (try it.next(io)) |e| {
            if (e.kind != .file) continue;
            const name = region.parseName(e.name) orelse continue;
            const path = try std.fmt.allocPrint(arena, "{s}/{s}", .{ region_dir, e.name });
            try candidates.append(arena, .{ .name = name, .path = path, .prior = prior.get(path) });
        }
    }
    indexCandidates(io, candidates.items);
    defer for (candidates.items) |c| if (c.result) |snap| snap.index.deinit(std.heap.smp_allocator) else |_| {};

    var out: std.ArrayList(LoadedRegion) = .empty;
    var mtimes: std.ArrayList(i128) = .empty;
    // Region coords -> slot in `out`, to spot both formats of one region.
    var slots = std.AutoHashMap(u64, usize).init(arena);
    for (candidates.items) |c| {
        const snapshot = c.result catch |err| switch (err) {
            // An unstable file is expected during a Minecraft save, but it must
            // fail the whole candidate epoch. Publishing a catalog with that
            // region silently missing would create a transient map deletion.
            error.RegionChangedDuringRead => return err,
            else => {
                std.debug.print("warning: skipping region file {s}: {s}\n", .{ c.path, @errorName(err) });
                continue;
            },
        };
        const loaded: LoadedRegion = .{
            .x = c.name.x,
            .z = c.name.z,
            .present = snapshot.present,
            .index = try snapshot.index.dupe(arena),
            .path = c.path,
            .revision = snapshot.revision,
        };
        const slot = try slots.getOrPut(packChunk(c.name.x, c.name.z));
        if (slot.found_existing) {
            if (snapshot.mtime > mtimes.items[slot.value_ptr.*]) {
                out.items[slot.value_ptr.*] = loaded;
                mtimes.items[slot.value_ptr.*] = snapshot.mtime;
            }
        } else {
            slot.value_ptr.* = out.items.len;
            try out.append(arena, loaded);
            try mtimes.append(arena, snapshot.mtime);
        }
    }
    std.mem.sort(LoadedRegion, out.items, {}, struct {
        fn lessThan(_: void, lhs: LoadedRegion, rhs: LoadedRegion) bool {
            return lhs.z < rhs.z or (lhs.z == rhs.z and lhs.x < rhs.x);
        }
    }.lessThan);
    return out.toOwnedSlice(arena);
}

const Candidate = struct {
    name: region.Name,
    path: []const u8,
    prior: ?*const LoadedRegion,
    /// Index allocated from `smp_allocator`: workers can't share the arena.
    result: anyerror!IndexSnapshot = error.NotIndexed,
};

/// Index every candidate file, in parallel: a v2 file's first scan decodes
/// all its buckets, so a large world's startup is CPU-bound. At most one
/// worker per core; each claims the next unindexed file.
fn indexCandidates(io: std.Io, candidates: []Candidate) void {
    const Ctx = struct {
        io: std.Io,
        candidates: []Candidate,
        next: std.atomic.Value(usize) = .init(0),

        fn run(ctx: *@This()) void {
            while (true) {
                const i = ctx.next.fetchAdd(1, .monotonic);
                if (i >= ctx.candidates.len) return;
                const c = &ctx.candidates[i];
                c.result = readStableIndex(std.heap.smp_allocator, ctx.io, c.path, c.name.format, c.prior);
            }
        }
    };
    var ctx: Ctx = .{ .io = io, .candidates = candidates };
    const workers = @min(std.Thread.getCpuCount() catch 4, candidates.len);
    var group: std.Io.Group = .init;
    for (1..workers) |_| {
        // If a helper can't get a thread, the others cover its files.
        group.concurrent(io, Ctx.run, .{&ctx}) catch break;
    }
    Ctx.run(&ctx);
    group.await(io) catch |err| switch (err) {
        error.Canceled => unreachable, // nothing cancels a scan
    };
}

/// Whether any region is Linear — those worlds need a frame cache and bake in
/// region-grouped tile order.
pub fn hasLinear(regions: []const LoadedRegion) bool {
    for (regions) |r| if (r.index == .linear) return true;
    return false;
}

/// Aggregate identity of a region catalog. Because `loadRegions` sorts by
/// coordinate, the result is independent of directory enumeration order.
pub fn catalogRevision(regions: []const LoadedRegion) u64 {
    var hasher = std.hash.Wyhash.init(0x5641_4e54_4147_4531); // "VANTAGE1"
    for (regions) |r| {
        hasher.update(std.mem.asBytes(&r.x));
        hasher.update(std.mem.asBytes(&r.z));
        hasher.update(std.mem.asBytes(&r.revision));
    }
    return hasher.final();
}

/// Cheap change gate for a long-running server scan: filenames, sizes and
/// mtimes only. Location tables are re-read only when this value advances.
pub fn catalogMetadataRevision(arena: std.mem.Allocator, io: std.Io, region_dir: []const u8) !u64 {
    // mtime widens to i128: @sizeOf(i96) is 16 but only 12 bytes are defined
    // on store, so hashing an i96's bytes would fold undefined padding into
    // the fingerprint and could spuriously "change" the catalog every scan.
    const Metadata = struct { x: i32, z: i32, format: region.Format, size: u64, mtime: i128 };
    var entries: std.ArrayList(Metadata) = .empty;
    var dir = try std.Io.Dir.cwd().openDir(io, region_dir, .{ .iterate = true });
    defer dir.close(io);
    var it = dir.iterate();
    while (try it.next(io)) |entry| {
        if (entry.kind != .file) continue;
        const name = region.parseName(entry.name) orelse continue;
        const stat = dir.statFile(io, entry.name, .{}) catch continue;
        try entries.append(arena, .{ .x = name.x, .z = name.z, .format = name.format, .size = stat.size, .mtime = stat.mtime.nanoseconds });
    }
    std.mem.sort(Metadata, entries.items, {}, struct {
        fn lessThan(_: void, lhs: Metadata, rhs: Metadata) bool {
            if (lhs.z != rhs.z) return lhs.z < rhs.z;
            if (lhs.x != rhs.x) return lhs.x < rhs.x;
            return @backingInt(lhs.format) < @backingInt(rhs.format);
        }
    }.lessThan);
    var hasher = std.hash.Wyhash.init(0x5641_4e54_4d45_5441); // "VANTMETA"
    for (entries.items) |entry| {
        // Hash fields individually: hashing the struct itself would include
        // padding bytes whose contents are not part of the metadata identity.
        hasher.update(std.mem.asBytes(&entry.x));
        hasher.update(std.mem.asBytes(&entry.z));
        // Only Linear files fold in their format, so Anvil-only catalogs
        // keep the fingerprint they had before Linear support.
        if (entry.format != .anvil) hasher.update(std.mem.asBytes(&entry.format));
        hasher.update(std.mem.asBytes(&entry.size));
        hasher.update(std.mem.asBytes(&entry.mtime));
    }
    return hasher.final();
}

pub const RegionRevisionIndex = std.AutoHashMap(u64, u64);

pub fn indexRegionRevisions(arena: std.mem.Allocator, regions: []const LoadedRegion) !RegionRevisionIndex {
    var index = RegionRevisionIndex.init(arena);
    for (regions) |r| try index.put(packChunk(r.x, r.z), r.revision);
    return index;
}

/// Revision of one Vantage tile, including its one-chunk seam apron. Only
/// region files whose chunk extents intersect the bake window participate, so
/// a save elsewhere in a huge world does not invalidate the player's view.
pub fn tileRevision(regions: []const LoadedRegion, tx: i32, tz: i32, tile_chunks: i32) u64 {
    const cx0 = tx * tile_chunks - 1;
    const cz0 = tz * tile_chunks - 1;
    const cx1 = (tx + 1) * tile_chunks;
    const cz1 = (tz + 1) * tile_chunks;
    var hasher = std.hash.Wyhash.init(packChunk(tx, tz));
    for (regions) |r| {
        const rcx0 = r.x * 32;
        const rcz0 = r.z * 32;
        if (rcx0 + 31 < cx0 or rcx0 > cx1 or rcz0 + 31 < cz0 or rcz0 > cz1) continue;
        hasher.update(std.mem.asBytes(&r.x));
        hasher.update(std.mem.asBytes(&r.z));
        hasher.update(std.mem.asBytes(&r.revision));
    }
    // Zero is reserved for non-revising local live sessions.
    return hasher.final() | 1;
}

/// Indexed form used while building a live server epoch. A tile window touches
/// only a handful of 32×32-chunk regions, so this is O(overlap) rather than
/// O(total world regions).
pub fn tileRevisionIndexed(index: *const RegionRevisionIndex, tx: i32, tz: i32, tile_chunks: i32) u64 {
    const cx0 = tx * tile_chunks - 1;
    const cz0 = tz * tile_chunks - 1;
    const cx1 = (tx + 1) * tile_chunks;
    const cz1 = (tz + 1) * tile_chunks;
    var hasher = std.hash.Wyhash.init(packChunk(tx, tz));
    var rz = @divFloor(cz0, 32);
    while (rz <= @divFloor(cz1, 32)) : (rz += 1) {
        var rx = @divFloor(cx0, 32);
        while (rx <= @divFloor(cx1, 32)) : (rx += 1) {
            const revision = index.get(packChunk(rx, rz)) orelse continue;
            hasher.update(std.mem.asBytes(&rx));
            hasher.update(std.mem.asBytes(&rz));
            hasher.update(std.mem.asBytes(&revision));
        }
    }
    return hasher.final() | 1;
}

/// Bytes read from the front of a Linear file at scan time: its header and,
/// usually, v1's chunk table, which zstd yields only once the first block
/// (up to 128 KiB compressed, ~10–20 KiB in practice) is in. A bigger first
/// block costs one more bounded read.
const linear_prefix_len = 32 * 1024;

const IndexSnapshot = struct { present: region.Presence, index: Index, revision: u64, mtime: i128 };

/// Minecraft may be appending sectors while Vantage scans. Read metadata on
/// both sides of the header read and retry (with a short backoff, so a burst
/// of writes to this file can finish) if it moved underneath us; after the
/// last attempt the whole candidate epoch fails rather than publishing torn
/// state — a later server scan retries, a one-shot render reports the error.
/// Reads land in a stack buffer; `out` only holds the one stable copy, so
/// retries during a noisy save can't leak dead tables into a snapshot arena.
/// (Linear writers replace files atomically, but the same check covers a
/// rename landing between the reads.) `prior` is this path's entry in the
/// previous catalog, if any.
fn readStableIndex(out: std.mem.Allocator, io: std.Io, path: []const u8, format: region.Format, prior: ?*const LoadedRegion) !IndexSnapshot {
    var buf: [linear_prefix_len]u8 = undefined;
    const want: usize = switch (format) {
        .anvil => region.SECTOR,
        .linear => linear_prefix_len,
    };
    var attempt: usize = 0;
    while (attempt < 4) : (attempt += 1) {
        if (attempt > 0) std.Io.sleep(io, std.Io.Duration.fromMilliseconds(15), .awake) catch {};
        const before = try std.Io.Dir.cwd().statFile(io, path, .{});
        var file = try std.Io.Dir.cwd().openFile(io, path, .{});
        defer file.close(io);
        const n = try file.readPositionalAll(io, buf[0..want], 0);
        const prefix = buf[0..n];
        const timestamp_bits: u96 = @bitCast(before.mtime.nanoseconds);
        const seed = before.size ^ @as(u64, @truncate(timestamp_bits));
        // Anvil: the location table identifies the contents along with size
        // and mtime. Linear: its header pins every frame's length (and v2's
        // hashes), so it does the same.
        const revision = std.hash.Wyhash.hash(seed, prefix[0..@min(prefix.len, region.SECTOR)]);
        // Linear's index may need more than the prefix; it reads from the
        // same open file, so it sees the same contents. Its scratch reads
        // (whole frames, at worst) are freed here, not left in `arena`.
        var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer scratch.deinit();
        const linear_index: ?linear.Index = switch (format) {
            .anvil => null,
            .linear => linear.readIndex(scratch.allocator(), io, file, before.size, prefix, if (prior) |p|
                if (p.revision == revision) p.present else null
            else
                null) catch |err| {
                // A file replaced since `before` was parsed against the
                // wrong size: retry rather than drop the region.
                const now = try std.Io.Dir.cwd().statFile(io, path, .{});
                if (now.size != before.size or now.mtime.nanoseconds != before.mtime.nanoseconds) continue;
                return err;
            },
        };
        const after = try std.Io.Dir.cwd().statFile(io, path, .{});
        if (before.size != after.size or before.mtime.nanoseconds != after.mtime.nanoseconds) continue;
        if (linear_index) |li| {
            if (li.damaged_frames > 0) std.debug.print("warning: {s}: {d} damaged bucket(s) skipped\n", .{ path, li.damaged_frames });
            return .{
                .present = li.presence,
                .index = try (Index{ .linear = li.layout }).dupe(out),
                .revision = revision,
                .mtime = after.mtime.nanoseconds,
            };
        }
        return .{
            .present = region.anvilPresence(prefix),
            .index = try (Index{ .anvil = prefix }).dupe(out),
            .revision = revision,
            .mtime = after.mtime.nanoseconds,
        };
    }
    return error.RegionChangedDuringRead;
}

/// Bounding box + count of populated chunks, read from the region indexes
/// already in memory (no extra I/O).
pub fn populatedBounds(regions: []const LoadedRegion) ChunkBounds {
    var b: ChunkBounds = .{
        .min_cx = std.math.maxInt(i32),
        .min_cz = std.math.maxInt(i32),
        .max_cx = std.math.minInt(i32),
        .max_cz = std.math.minInt(i32),
    };
    for (regions) |r| {
        var it = r.present.iterator(.{});
        while (it.next()) |i| {
            const cx = r.x * 32 + @as(i32, @intCast(i % 32));
            const cz = r.z * 32 + @as(i32, @intCast(i / 32));
            b.min_cx = @min(b.min_cx, cx);
            b.max_cx = @max(b.max_cx, cx);
            b.min_cz = @min(b.min_cz, cz);
            b.max_cz = @max(b.max_cz, cz);
            b.count += 1;
        }
    }
    if (b.count == 0) b = .{};
    return b;
}

/// Pack signed chunk coords into one map key.
pub fn packChunk(cx: i32, cz: i32) u64 {
    return (@as(u64, @as(u32, @bitCast(cx))) << 32) | @as(u32, @bitCast(cz));
}

/// Inverse of `packChunk`.
pub fn unpackChunk(key: u64) [2]i32 {
    return .{ @bitCast(@as(u32, @truncate(key >> 32))), @bitCast(@as(u32, @truncate(key))) };
}

/// The set of populated chunk coords (packed with `packChunk`), read from the
/// region indexes already in memory — no chunk I/O. Sparse worlds (a
/// few trails across hundreds of regions) tile-enumerate from this instead of
/// the bounding box, so empty tiles are never visited.
pub fn populatedChunks(arena: std.mem.Allocator, regions: []const LoadedRegion) !std.AutoHashMap(u64, void) {
    var set = std.AutoHashMap(u64, void).init(arena);
    for (regions) |r| {
        var it = r.present.iterator(.{});
        while (it.next()) |i| {
            const cx = r.x * 32 + @as(i32, @intCast(i % 32));
            const cz = r.z * 32 + @as(i32, @intCast(i / 32));
            try set.put(packChunk(cx, cz), {});
        }
    }
    return set;
}

/// World spawn from `<save>/level.dat` (gzip-wrapped NBT). Modern saves
/// (1.21.5+) store `Data.spawn.pos` as a 3-int array; older ones store
/// `Data.SpawnX/Y/Z`. Null when the file is absent or unreadable — callers
/// fall back to centring on the populated bounds.
pub fn readSpawn(arena: std.mem.Allocator, io: std.Io, save_dir: []const u8) ?[3]i32 {
    const path = std.fmt.allocPrint(arena, "{s}/level.dat", .{save_dir}) catch return null;
    const raw = std.Io.Dir.cwd().readFileAlloc(io, path, arena, .unlimited) catch return null;
    const bytes = compress.inflateGzip(arena, raw) catch return null;
    var parser = nbt.Parser{ .buf = bytes, .arena = arena };
    const root = parser.parseRoot() catch return null;
    const data = nbt.get(root, "Data") orelse return null;
    if (data.* != .compound) return null;

    // Modern layout: spawn { pos: [x, y, z], dimension, yaw, pitch }.
    if (nbt.get(data.compound, "spawn")) |sp| {
        if (sp.* == .compound) {
            if (nbt.get(sp.compound, "pos")) |pos| {
                if (pos.* == .int_array and pos.int_array.len >= 3) {
                    return .{ pos.int_array[0], pos.int_array[1], pos.int_array[2] };
                }
            }
        }
    }

    // Legacy layout: SpawnX / SpawnY / SpawnZ ints.
    const sx = nbt.get(data.compound, "SpawnX") orelse return null;
    const sy = nbt.get(data.compound, "SpawnY") orelse return null;
    const sz = nbt.get(data.compound, "SpawnZ") orelse return null;
    if (sx.* != .int or sy.* != .int or sz.* != .int) return null;
    return .{ sx.int, sy.int, sz.int };
}

/// Assemble a grid over the world-chunk window [cx0..cx1] x [cz0..cz1] (inclusive,
/// world chunk coords), reading from whichever loaded regions overlap it. Chunk
/// payloads are read from disk here (Anvil: positional reads guided by the
/// in-memory location tables; Linear: frames through `cache`) into `arena` — a
/// tile's window is the only chunk data a worker holds, so memory doesn't
/// scale with world size. Decoded chunks share one grid, so faces cull across
/// region boundaries. `prog`, if given, advances once per chunk attempted.
pub fn assembleWindow(
    arena: std.mem.Allocator,
    io: std.Io,
    loaded: []const LoadedRegion,
    cache: *linear.Cache,
    cx0: i32,
    cz0: i32,
    cx1: i32,
    cz1: i32,
    stats: *grid.Stats,
    prog: ?std.Progress.Node,
) !grid.Grid {
    var chunks: std.ArrayList(chunk.Chunk) = .empty;
    const window: Window = .{ .cx0 = cx0, .cz0 = cz0, .cx1 = cx1, .cz1 = cz1 };
    for (loaded) |*r| {
        if (r.x * 32 + 31 < cx0 or r.x * 32 > cx1 or r.z * 32 + 31 < cz0 or r.z * 32 > cz1) continue;
        switch (r.index) {
            .anvil => |table| {
                // One handle per overlapping region for the whole window —
                // workers on other tiles hold their own, so there's no
                // shared-seek state.
                var file = std.Io.Dir.cwd().openFile(io, r.path, .{}) catch {
                    // The file vanished or turned unreadable since the scan.
                    continue;
                };
                defer file.close(io);
                var source: AnvilSource = .{ .io = io, .file = file, .table = table };
                try walkRegion(arena, r, &source, window, stats, prog, &chunks);
            },
            .linear => |layout| {
                var source: LinearSource = try .init(arena, cache, r, layout);
                defer source.deinit();
                try walkRegion(arena, r, &source, window, stats, prog, &chunks);
            },
        }
    }
    return grid.buildGrid(arena, chunks.items, stats);
}

const Window = struct { cx0: i32, cz0: i32, cx1: i32, cz1: i32 };

/// Decode the chunks of region `r` that fall inside `w` into `chunks`.
/// `source.chunkNbt(arena, lx, lz)` yields a chunk's uncompressed NBT in
/// `arena` (null when absent) — the only part that differs by format.
fn walkRegion(
    arena: std.mem.Allocator,
    r: *const LoadedRegion,
    source: anytype,
    w: Window,
    stats: *grid.Stats,
    prog: ?std.Progress.Node,
    chunks: *std.ArrayList(chunk.Chunk),
) !void {
    const rcx0 = r.x * 32;
    const rcz0 = r.z * 32;
    var wz = @max(w.cz0, rcz0);
    while (wz <= @min(w.cz1, rcz0 + 31)) : (wz += 1) {
        var wx = @max(w.cx0, rcx0);
        while (wx <= @min(w.cx1, rcx0 + 31)) : (wx += 1) {
            if (prog) |p| p.completeOne();
            const lx: u5 = @intCast(wx - rcx0);
            const lz: u5 = @intCast(wz - rcz0);
            const ch = readChunk(arena, source, lx, lz) catch |err| {
                // Widened: only Linear sources can report CorruptFrame.
                switch (@as(anyerror, err)) {
                    error.PreModernChunk => stats.chunks_premodern += 1,
                    error.UnsupportedCompression, error.ExternalChunk, error.CorruptFrame => stats.chunks_unreadable += 1,
                    else => {},
                }
                stats.chunks_missing += 1;
                continue;
            } orelse {
                stats.chunks_missing += 1;
                continue;
            };
            if (ch.sections.len == 0) {
                stats.chunks_missing += 1;
                continue;
            }
            stats.noteLoaded(ch);
            try chunks.append(arena, ch);
        }
    }
}

fn readChunk(arena: std.mem.Allocator, source: anytype, lx: u5, lz: u5) !?chunk.Chunk {
    const nbt_bytes = (try source.chunkNbt(arena, lx, lz)) orelse return null;
    return try chunk.decodeNbt(arena, nbt_bytes);
}

/// Anvil chunks: read the chunk's sectors from the open file and inflate
/// them. The sector buffer and NBT come from `arena` (the caller's per-tile
/// arena), freed together when the tile completes.
const AnvilSource = struct {
    io: std.Io,
    file: std.Io.File,
    table: []const u8,

    fn chunkNbt(self: *AnvilSource, arena: std.mem.Allocator, lx: u5, lz: u5) !?[]const u8 {
        const loc = region.locate(self.table, lx, lz) orelse return null;
        const size: usize = @as(usize, loc.sector_count) * region.SECTOR;
        if (size == 0) return null;
        const buf = try arena.alloc(u8, size);
        const n = try self.file.readPositionalAll(self.io, buf, @as(u64, loc.offset_sectors) * region.SECTOR);
        const raw = (try region.rawChunkFromSectors(buf[0..n])) orelse return null;
        return try region.decompress(arena, raw);
    }
};

/// Linear chunks: copy the chunk's NBT out of its decompressed frame. Frames
/// come from the shared cache, pinned until the window is assembled.
const LinearSource = struct {
    cache: *linear.Cache,
    region: *const LoadedRegion,
    layout: linear.Layout,
    /// Per frame: pinned data, once requested.
    pins: []?*const linear.FrameData,
    /// Per frame: a failed load, so a corrupt frame is tried once per window.
    failed: []?anyerror,

    fn init(arena: std.mem.Allocator, cache: *linear.Cache, r: *const LoadedRegion, layout: linear.Layout) !LinearSource {
        const pins = try arena.alloc(?*const linear.FrameData, layout.frames.len);
        @memset(pins, null);
        const failed = try arena.alloc(?anyerror, layout.frames.len);
        @memset(failed, null);
        return .{ .cache = cache, .region = r, .layout = layout, .pins = pins, .failed = failed };
    }

    fn deinit(self: *LinearSource) void {
        for (self.pins) |p| if (p) |data| self.cache.release(data);
    }

    fn chunkNbt(self: *LinearSource, arena: std.mem.Allocator, lx: u5, lz: u5) !?[]const u8 {
        // Presence comes from v1's chunk table or v2's decoded buckets, so
        // absent chunks skip the frame.
        if (!self.region.present.isSet(region.chunkIndex(lx, lz))) return null;
        const slot = self.layout.locate(lx, lz);
        if (self.failed[slot.frame]) |err| return err;
        const data = self.pins[slot.frame] orelse blk: {
            const d = self.cache.acquire(self.region.path, self.region.revision, self.layout, slot.frame) catch |err| {
                // A frame that won't load or verify is damage, reported like
                // an unreadable Anvil chunk. Running out of memory, or the
                // file vanishing since the scan, isn't.
                const reported = switch (err) {
                    error.OutOfMemory, error.FileNotFound => err,
                    else => error.CorruptFrame,
                };
                self.failed[slot.frame] = reported;
                return reported;
            };
            self.pins[slot.frame] = d;
            break :blk d;
        };
        // Chunk names alias their NBT buffer, which must outlive the frame's
        // pin — so the tile gets its own copy, as Anvil's inflate gives it.
        return try arena.dupe(u8, data.chunk(slot.local) orelse return null);
    }
};

const empty_table = @as([region.SECTOR]u8, @splat(0));

fn testRegion(x: i32, z: i32, revision: u64) LoadedRegion {
    return .{ .x = x, .z = z, .present = .empty, .index = .{ .anvil = &empty_table }, .path = "r.mca", .revision = revision };
}

test "tileRevision invalidates only overlapping region aprons" {
    const base = [_]LoadedRegion{
        testRegion(0, 0, 10),
        testRegion(1, 0, 20),
    };
    var changed = base;
    changed[1].revision = 21;

    // Tile 0 spans chunks 0..7 (+ apron -1..8), nowhere near region x=1.
    try std.testing.expectEqual(tileRevision(&base, 0, 0, 8), tileRevision(&changed, 0, 0, 8));
    // Tile 4 spans chunks 32..39 (+ apron 31..40), touching both regions.
    try std.testing.expect(tileRevision(&base, 4, 0, 8) != tileRevision(&changed, 4, 0, 8));
}

test "indexed tile revisions match catalog scans" {
    const regions = [_]LoadedRegion{
        testRegion(-1, 0, 3),
        testRegion(0, 0, 5),
        testRegion(1, 1, 7),
    };
    var index = try indexRegionRevisions(std.testing.allocator, &regions);
    defer index.deinit();
    for ([_]i32{ -4, -1, 0, 3, 4, 7 }) |tx| {
        for ([_]i32{ -1, 0, 3, 4, 8 }) |tz| {
            try std.testing.expectEqual(tileRevision(&regions, tx, tz, 8), tileRevisionIndexed(&index, tx, tz, 8));
        }
    }
}
