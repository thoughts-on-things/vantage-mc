//! Linear region (.linear) reader.
//!
//! Linear stores the same 32×32 chunks of uncompressed chunk NBT as Anvil, but
//! zstd-compresses them together instead of one zlib stream per padded
//! 4 KiB-sector chunk, so worlds come out about half the size. Two versions are
//! in use, both framed by the same 8-byte signature at the start and the end
//! of the file. All integers are big-endian.
//!
//! v1 (LinearPaper, xymb-endcrystalme/LinearRegionFileFormatTools, Leaf):
//!   0..8   signature 0xc3ff13183cca9d9a
//!   8      version: 1, or 2 from Leaf and the format's own tools, which
//!          write this layout under version 2 too (told apart from the
//!          bucket layout by the length check below)
//!   9..17  newest chunk timestamp
//!   17     compression level
//!   18..20 chunk count
//!   20..24 compressed length N
//!   24..32 hash (unused, zero)
//!   32..   one zstd frame of N bytes. Decompressed: 1024 × [u32 size, u32
//!          timestamp], then each present chunk's NBT back to back in index
//!          order (`z*32 + x`).
//!   then   signature
//!
//! v2 (Pumpkin, Linear v2 "buckets"):
//!   0..8   signature
//!   8      version (2)
//!   9..17  newest chunk timestamp
//!   17     grid size G ∈ {1, 2, 4, 8, 16, 32}: the region splits into G×G
//!          buckets of (32/G)² chunks, each its own zstd frame
//!   18..26 region x, z (i32 each; the file name is authoritative here)
//!   26..154 chunk-exists bitmap (advisory: the format's notes say not to
//!          rely on it, so chunk presence comes from the buckets)
//!   154..  NBT feature dictionary: [u8 key len, key, u32 value]*, then 0
//!   then   G² × [u32 compressed size, i8 level, u64 xxhash64 (seed 0)]
//!   then   the G² bucket frames, in bucket order (row-major over the grid).
//!          Decompressed, a bucket is (32/G)² × [u32 size, u64 timestamp,
//!          size bytes of NBT], row-major within the bucket.
//!   then   signature
//!
//! Reading one chunk means decompressing its whole frame (the region in v1,
//! its bucket in v2), so decompressed frames live in a shared `Cache` that
//! every tile worker reads through.

const std = @import("std");
const region = @import("region.zig");
const compress = @import("compress.zig");

pub const signature = [8]u8{ 0xc3, 0xff, 0x13, 0x18, 0x3c, 0xca, 0x9d, 0x9a };

const v1_header_len = 32;
const zstd_magic = [_]u8{ 0x28, 0xb5, 0x2f, 0xfd };
const v1_chunk_table_len = region.CHUNKS * 8;
const v2_superblock_len = 26;
const v2_bitmap_len = region.CHUNKS / 8;
const v2_bucket_entry_len = 13;
const v2_record_len = 12;

pub const Error = error{
    BadSignature,
    UnsupportedVersion,
    BadGrid,
    Truncated,
    BadLength,
    ChecksumMismatch,
    BadChunkTable,
};

pub fn hasSignature(bytes: []const u8) bool {
    return bytes.len >= signature.len and std.mem.eql(u8, bytes[0..signature.len], &signature);
}

/// One zstd frame's byte range in the file.
pub const Frame = struct {
    offset: u64,
    len: u32,
    /// v2 records an xxhash64 of every bucket frame.
    xxhash: ?u64 = null,
};

/// Where a chunk lives: which frame, and which slot within it.
pub const Slot = struct { frame: usize, local: usize };

/// A file's frame table, parsed from its header.
pub const Layout = struct {
    version: u8,
    /// Buckets per side: 1 for v1 (the whole region is one frame).
    grid: u8,
    frames: []const Frame,

    pub fn chunksPerFrame(self: Layout) usize {
        return region.CHUNKS / (@as(usize, self.grid) * self.grid);
    }

    /// Inverse of `locate`: the region chunk index (`z*32 + x`) of a slot.
    pub fn chunkAt(self: Layout, slot: Slot) usize {
        const stride: usize = 32 / @as(usize, self.grid);
        const x = (slot.frame % self.grid) * stride + slot.local % stride;
        const z = (slot.frame / self.grid) * stride + slot.local / stride;
        return z * 32 + x;
    }

    pub fn locate(self: Layout, lx: u5, lz: u5) Slot {
        const stride: usize = 32 / @as(usize, self.grid);
        const x: usize = lx;
        const z: usize = lz;
        return .{
            .frame = (z / stride) * self.grid + x / stride,
            .local = (z % stride) * stride + x % stride,
        };
    }
};

/// Parse the header at the start of a Linear file. `prefix` is the file's
/// first bytes (at least the header; `error.Truncated` asks for more) and
/// `file_len` its full size, which must match what the header describes.
fn parseHeader(arena: std.mem.Allocator, prefix: []const u8, file_len: u64) !Layout {
    if (prefix.len < v1_header_len) return error.Truncated;
    if (!hasSignature(prefix)) return error.BadSignature;
    const version = prefix[8];
    if (version != 1 and version != 2) return error.UnsupportedVersion;
    // The v1 layout's compressed length, and whether it accounts for the file.
    const v1_len = std.mem.readInt(u32, prefix[20..24], .big);
    const is_v1_layout = file_len == v1_header_len + @as(u64, v1_len) + signature.len;
    // Leaf writes the v1 layout as version 2. In a bucket file bytes 20..24
    // hold region coordinates, which could account for the length by chance,
    // so a version-2 file also needs a zstd frame where v1's starts.
    const is_leaf = version == 2 and is_v1_layout and prefix.len >= v1_header_len + zstd_magic.len and
        std.mem.eql(u8, prefix[v1_header_len..][0..zstd_magic.len], &zstd_magic);
    if (version == 1 or is_leaf) {
        if (!is_v1_layout) return error.BadLength;
        const frames = try arena.alloc(Frame, 1);
        frames[0] = .{ .offset = v1_header_len, .len = v1_len };
        return .{ .version = 1, .grid = 1, .frames = frames };
    }
    return parseBucketHeader(arena, prefix, file_len);
}

/// The v2 (bucket layout) header after the signature and version check.
fn parseBucketHeader(arena: std.mem.Allocator, prefix: []const u8, file_len: u64) !Layout {
    const grid = prefix[17];
    switch (grid) {
        1, 2, 4, 8, 16, 32 => {},
        else => return error.BadGrid,
    }
    var pos: usize = v2_superblock_len + v2_bitmap_len;
    // Feature dictionary: skipped (no feature changes how chunks read).
    while (true) {
        if (pos >= prefix.len) return error.Truncated;
        const key_len = prefix[pos];
        pos += 1;
        if (key_len == 0) break;
        pos += @as(usize, key_len) + 4;
    }
    const count = @as(usize, grid) * grid;
    const table_end = pos + count * v2_bucket_entry_len;
    if (prefix.len < table_end) return error.Truncated;
    const frames = try arena.alloc(Frame, count);
    var offset: u64 = table_end;
    for (frames, 0..) |*f, i| {
        const e = prefix[pos + i * v2_bucket_entry_len ..][0..v2_bucket_entry_len];
        const len = std.mem.readInt(u32, e[0..4], .big);
        f.* = .{ .offset = offset, .len = len, .xxhash = std.mem.readInt(u64, e[5..13], .big) };
        offset += len;
    }
    if (file_len != offset + signature.len) return error.BadLength;
    return .{ .version = 2, .grid = grid, .frames = frames };
}

/// A chunk's byte range inside a decompressed frame (`len == 0`: absent).
const Span = struct { off: u32, len: u32 };

/// One decompressed frame: chunk NBT for each of its slots.
pub const FrameData = struct {
    bytes: []const u8,
    spans: []const Span,

    pub fn chunk(self: FrameData, local: usize) ?[]const u8 {
        const s = self.spans[local];
        if (s.len == 0) return null;
        return self.bytes[s.off..][0..s.len];
    }

    pub fn deinit(self: FrameData, gpa: std.mem.Allocator) void {
        gpa.free(self.bytes);
        gpa.free(self.spans);
    }
};

/// Verify and decompress frame `index` (`compressed` holds its bytes) and
/// index its chunks. Both slices of the result are allocated from `gpa`.
pub fn decodeFrame(gpa: std.mem.Allocator, layout: Layout, index: usize, compressed: []const u8) !FrameData {
    const frame = layout.frames[index];
    if (compressed.len != frame.len) return error.Truncated;
    if (frame.xxhash) |want| {
        if (std.hash.XxHash64.hash(0, compressed) != want) return error.ChecksumMismatch;
    }
    const slots = layout.chunksPerFrame();
    const spans = try gpa.alloc(Span, slots);
    errdefer gpa.free(spans);
    if (frame.len == 0) {
        // An empty v2 bucket (no chunks were ever saved there).
        @memset(spans, .{ .off = 0, .len = 0 });
        return .{ .bytes = try gpa.alloc(u8, 0), .spans = spans };
    }
    const bytes = try compress.zstdDecompress(gpa, compressed);
    errdefer gpa.free(bytes);
    if (bytes.len > std.math.maxInt(u32)) return error.BadChunkTable;
    switch (layout.version) {
        1 => {
            if (bytes.len < v1_chunk_table_len) return error.BadChunkTable;
            var off: usize = v1_chunk_table_len;
            for (spans, 0..) |*s, i| {
                const len = std.mem.readInt(u32, bytes[i * 8 ..][0..4], .big);
                if (len > bytes.len - off) return error.BadChunkTable;
                s.* = .{ .off = @intCast(off), .len = len };
                off += len;
            }
        },
        else => {
            var off: usize = 0;
            for (spans) |*s| {
                if (bytes.len - off < v2_record_len) return error.BadChunkTable;
                const len = std.mem.readInt(u32, bytes[off..][0..4], .big);
                off += v2_record_len;
                if (len > bytes.len - off) return error.BadChunkTable;
                s.* = .{ .off = @intCast(off), .len = len };
                off += len;
            }
        },
    }
    return .{ .bytes = bytes, .spans = spans };
}

/// What a region scan keeps per Linear file: its frame table and which
/// chunks exist.
pub const Index = struct {
    layout: Layout,
    presence: region.Presence,
    /// v2 buckets that failed to decode; their chunks are left out of `presence`.
    damaged_frames: usize = 0,
};

/// Read a Linear file's index. `prefix` is the start of `file` (any length —
/// more is read from `file` when it's too short); `file_len` its size.
/// `known` is this file's presence from an earlier scan of the same contents,
/// which spares v2 a decode. Otherwise v1 decompresses only its 8 KiB chunk
/// table, and v2 decompresses every bucket: its bitmap is advisory, so the
/// buckets are the only reliable record of which chunks exist.
pub fn readIndex(arena: std.mem.Allocator, io: std.Io, file: std.Io.File, file_len: u64, prefix: []const u8, known: ?region.Presence) !Index {
    if (file_len < v1_header_len + signature.len) return error.Truncated;
    var footer: [signature.len]u8 = undefined;
    if (try file.readPositionalAll(io, &footer, file_len - signature.len) != footer.len) return error.Truncated;
    if (!std.mem.eql(u8, &footer, &signature)) return error.BadSignature;

    const layout = parseHeader(arena, prefix, file_len) catch |err| switch (err) {
        error.Truncated => blk: {
            // A long v2 feature dictionary or big bucket table: read the
            // whole header region (bounded by the largest legal table).
            const more = try readAt(arena, io, file, 0, @min(file_len, 64 * 1024 + prefix.len));
            break :blk try parseHeader(arena, more, file_len);
        },
        else => return err,
    };
    if (known) |presence| return .{ .layout = layout, .presence = presence };
    if (layout.version == 2) {
        var damaged: usize = 0;
        const presence = try presenceFromFrames(arena, io, file, layout, &damaged);
        return .{ .layout = layout, .presence = presence, .damaged_frames = damaged };
    }

    // v1: the chunk table is the first 8 KiB of the frame. zstd emits nothing
    // until a whole block decodes, and a block is at most 128 KiB compressed,
    // so the table is in the prefix or in the frame's first ~128 KiB.
    const frame = layout.frames[0];
    var table: [v1_chunk_table_len]u8 = undefined;
    const in_prefix = prefix[@min(prefix.len, frame.offset)..];
    compress.zstdDecompressPrefix(in_prefix[0..@min(in_prefix.len, frame.len)], &table) catch {
        if (in_prefix.len >= frame.len) return error.BadChunkTable;
        const first_block_bound = 18 + 3 + 128 * 1024; // frame header + block header + block
        const head = try readAt(arena, io, file, frame.offset, @min(frame.len, first_block_bound));
        compress.zstdDecompressPrefix(head, &table) catch {
            // Only a writer using tiny blocks gets here: decode the frame.
            if (head.len >= frame.len) return error.BadChunkTable;
            const whole = try readAt(arena, io, file, frame.offset, frame.len);
            compress.zstdDecompressPrefix(whole, &table) catch return error.BadChunkTable;
        };
    };
    var presence: region.Presence = .empty;
    for (0..region.CHUNKS) |i| {
        if (std.mem.readInt(u32, table[i * 8 ..][0..4], .big) != 0) presence.set(i);
    }
    return .{ .layout = layout, .presence = presence };
}

fn readAt(arena: std.mem.Allocator, io: std.Io, file: std.Io.File, offset: u64, len: u64) ![]u8 {
    const buf = try arena.alloc(u8, @intCast(len));
    if (try file.readPositionalAll(io, buf, offset) != buf.len) return error.Truncated;
    return buf;
}

fn presenceFromFrames(arena: std.mem.Allocator, io: std.Io, file: std.Io.File, layout: Layout, damaged: *usize) !region.Presence {
    var presence: region.Presence = .empty;
    for (layout.frames, 0..) |f, fi| {
        if (f.len == 0) continue;
        const compressed = try readAt(arena, io, file, f.offset, f.len);
        const data = decodeFrame(std.heap.smp_allocator, layout, fi, compressed) catch |err| switch (err) {
            // Not cached as an absence: a later scan of this file must retry.
            error.OutOfMemory => return err,
            else => {
                damaged.* += 1;
                continue;
            },
        };
        defer data.deinit(std.heap.smp_allocator);
        for (data.spans, 0..) |s, local| {
            if (s.len > 0) presence.set(layout.chunkAt(.{ .frame = fi, .local = local }));
        }
    }
    return presence;
}

/// A whole Linear file decompressed in memory (the single-file debug
/// commands; renders go through `Cache`).
pub const Decoded = struct {
    layout: Layout,
    frames: []const FrameData,

    pub fn chunk(self: Decoded, lx: u5, lz: u5) ?[]const u8 {
        const slot = self.layout.locate(lx, lz);
        return self.frames[slot.frame].chunk(slot.local);
    }
};

/// Decode a whole Linear file. Everything is allocated from `arena`.
pub fn decodeFile(arena: std.mem.Allocator, bytes: []const u8) !Decoded {
    if (bytes.len < signature.len or !std.mem.eql(u8, bytes[bytes.len - signature.len ..], &signature)) return error.BadSignature;
    const layout = try parseHeader(arena, bytes, bytes.len);
    const frames = try arena.alloc(FrameData, layout.frames.len);
    for (frames, layout.frames, 0..) |*out, f, i| {
        out.* = try decodeFrame(arena, layout, i, bytes[f.offset..][0..f.len]);
    }
    return .{ .layout = layout, .frames = frames };
}

/// Decompressed frames shared by every tile worker. A tile window touches a
/// few chunks of each region it overlaps, and neighbouring tiles touch the
/// same regions, so each frame is decompressed once and reused while it stays
/// within `budget` bytes, least recently used out first. A frame being read
/// is pinned (`acquire` … `release`) and never evicted; concurrent requests
/// for a frame that's still loading wait for the one load instead of
/// repeating it. Keys include the region's scan revision, so a rewritten file
/// never serves stale chunks.
pub const Cache = struct {
    io: std.Io,
    gpa: std.mem.Allocator,
    budget: usize,
    mutex: std.Io.Mutex = .init,
    loaded: std.Io.Condition = .init,
    entries: std.AutoHashMapUnmanaged(Key, *Entry) = .empty,
    /// Ready, unpinned frames, least recently used first: the eviction order.
    idle: std.DoublyLinkedList = .{},
    used: usize = 0,
    /// Frames decompressed so far (each load counts once, however many
    /// workers asked for it).
    loads: usize = 0,

    pub const Key = struct { path_hash: u64, revision: u64, frame: usize };

    const Entry = struct {
        key: Key,
        refs: u32,
        /// Linked into `idle` while ready and unpinned.
        node: std.DoublyLinkedList.Node = .{},
        state: union(enum) { loading, ready: FrameData, failed: anyerror },

        fn bytes(e: *const Entry) usize {
            const data = e.state.ready;
            return data.bytes.len + data.spans.len * @sizeOf(Span);
        }
    };

    pub fn init(io: std.Io, gpa: std.mem.Allocator, budget: usize) Cache {
        return .{ .io = io, .gpa = gpa, .budget = budget };
    }

    pub fn deinit(self: *Cache) void {
        var it = self.entries.valueIterator();
        while (it.next()) |e| self.destroy(e.*);
        self.entries.deinit(self.gpa);
    }

    /// Pin frame `frame` of the Linear file at `path`, loading it on a miss.
    /// Pair every successful call with `release`.
    pub fn acquire(self: *Cache, path: []const u8, revision: u64, layout: Layout, frame: usize) !*const FrameData {
        const k: Key = .{ .path_hash = std.hash.Wyhash.hash(0, path), .revision = revision, .frame = frame };
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);

        const gop = try self.entries.getOrPut(self.gpa, k);
        if (gop.found_existing) {
            const e = gop.value_ptr.*;
            if (e.refs == 0 and e.state == .ready) self.idle.remove(&e.node);
            e.refs += 1;
            while (e.state == .loading) self.loaded.waitUncancelable(self.io, &self.mutex);
            return self.result(e);
        }

        // Miss: publish a loading entry, then load without holding the lock.
        const e = self.gpa.create(Entry) catch |err| {
            self.entries.removeByPtr(gop.key_ptr);
            return err;
        };
        e.* = .{ .key = k, .refs = 1, .state = .loading };
        gop.value_ptr.* = e;
        self.mutex.unlock(self.io);
        const loaded = self.load(path, layout, frame);
        self.mutex.lockUncancelable(self.io);

        self.loads += 1;
        if (loaded) |data| {
            e.state = .{ .ready = data };
            self.used += e.bytes();
            self.evictLocked();
        } else |err| {
            e.state = .{ .failed = err };
        }
        self.loaded.broadcast(self.io);
        return self.result(e);
    }

    /// The outcome of a settled entry the caller holds a reference to.
    fn result(self: *Cache, e: *Entry) !*const FrameData {
        switch (e.state) {
            .ready => |*data| return data,
            .failed => |err| {
                self.unpinLocked(e);
                return err;
            },
            .loading => unreachable,
        }
    }

    /// Unpin a frame returned by `acquire`.
    pub fn release(self: *Cache, data: *const FrameData) void {
        const state: *const @FieldType(Entry, "state") = @fieldParentPtr("ready", data);
        const e: *Entry = @constCast(@fieldParentPtr("state", state));
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.unpinLocked(e);
    }

    fn load(self: *Cache, path: []const u8, layout: Layout, frame: usize) !FrameData {
        const f = layout.frames[frame];
        const compressed = try self.gpa.alloc(u8, f.len);
        defer self.gpa.free(compressed);
        if (f.len > 0) {
            var file = try std.Io.Dir.cwd().openFile(self.io, path, .{});
            defer file.close(self.io);
            if (try file.readPositionalAll(self.io, compressed, f.offset) != compressed.len) return error.Truncated;
        }
        return decodeFrame(self.gpa, layout, frame, compressed);
    }

    fn unpinLocked(self: *Cache, e: *Entry) void {
        e.refs -= 1;
        if (e.refs != 0) return;
        switch (e.state) {
            // A failed load isn't cached: the next request retries it.
            .failed => self.removeLocked(e),
            .ready => {
                self.idle.append(&e.node);
                self.evictLocked();
            },
            .loading => unreachable,
        }
    }

    /// Drop idle frames, least recently used first, until within budget.
    fn evictLocked(self: *Cache) void {
        while (self.used > self.budget) {
            const node = self.idle.popFirst() orelse return;
            self.removeLocked(@fieldParentPtr("node", node));
        }
    }

    /// Forget an entry that is idle (already off the list) or failed.
    fn removeLocked(self: *Cache, e: *Entry) void {
        _ = self.entries.remove(e.key);
        self.destroy(e);
    }

    fn destroy(self: *Cache, e: *Entry) void {
        if (e.state == .ready) {
            self.used -= e.bytes();
            e.state.ready.deinit(self.gpa);
        }
        self.gpa.destroy(e);
    }
};

// ---------------------------------------------------------------- tests

/// Test-only writer: builds Linear files around stored (uncompressed) zstd
/// blocks, so the container logic is tested without a zstd compressor. Real
/// compressed frames are covered by compress.zig's tests and the fixture
/// conversion script.
pub const testing = struct {
    pub const Chunk = struct { lx: u5, lz: u5, nbt: []const u8 };

    /// A single-frame zstd stream holding `data` in raw blocks. Without
    /// `declare_size` the frame is like a streaming writer's (Leaf's
    /// ZstdOutputStream): no content size, just a 2 MiB window.
    fn rawZstd(a: std.mem.Allocator, data: []const u8, declare_size: bool) ![]u8 {
        var out: std.ArrayList(u8) = .empty;
        try out.appendSlice(a, &.{ 0x28, 0xb5, 0x2f, 0xfd }); // magic
        if (declare_size) {
            try out.append(a, 0xa0); // FCS 4 bytes + single segment
            try out.appendSlice(a, &std.mem.toBytes(std.mem.nativeToLittle(u32, @intCast(data.len))));
        } else {
            try out.appendSlice(a, &.{ 0x00, 0x58 }); // no FCS; window 2^21
        }
        const max_block = 1 << 17;
        var off: usize = 0;
        while (true) {
            const n = @min(max_block, data.len - off);
            const last: u32 = @intFromBool(off + n == data.len);
            const hdr: u32 = last | (0 << 1) | (@as(u32, @intCast(n)) << 3); // raw block
            try out.appendSlice(a, std.mem.toBytes(std.mem.nativeToLittle(u32, hdr))[0..3]);
            try out.appendSlice(a, data[off..][0..n]);
            off += n;
            if (last == 1) break;
        }
        return out.toOwnedSlice(a);
    }

    fn put(comptime T: type, list: *std.ArrayList(u8), a: std.mem.Allocator, v: T) !void {
        var b: [@sizeOf(T)]u8 = undefined;
        std.mem.writeInt(T, &b, v, .big);
        try list.appendSlice(a, &b);
    }

    fn find(chunks: []const Chunk, i: usize) ?[]const u8 {
        for (chunks) |c| if (region.chunkIndex(c.lx, c.lz) == i) return c.nbt;
        return null;
    }

    pub const V1Options = struct {
        /// Leaf and the format's tools write this layout as version 2.
        version: u8 = 1,
        declare_size: bool = true,
    };

    pub fn v1(a: std.mem.Allocator, chunks: []const Chunk, opts: V1Options) ![]u8 {
        var raw: std.ArrayList(u8) = .empty;
        for (0..region.CHUNKS) |i| {
            const len: u32 = if (find(chunks, i)) |n| @intCast(n.len) else 0;
            try put(u32, &raw, a, len);
            try put(u32, &raw, a, if (len > 0) 1700000000 else 0);
        }
        for (0..region.CHUNKS) |i| if (find(chunks, i)) |n| try raw.appendSlice(a, n);
        const frame = try rawZstd(a, raw.items, opts.declare_size);
        var out: std.ArrayList(u8) = .empty;
        try out.appendSlice(a, &signature);
        try out.append(a, opts.version);
        try put(u64, &out, a, 1700000000);
        try out.append(a, 6);
        try put(u16, &out, a, @intCast(chunks.len));
        try put(u32, &out, a, @intCast(frame.len));
        try put(u64, &out, a, 0);
        try out.appendSlice(a, frame);
        try out.appendSlice(a, &signature);
        return out.toOwnedSlice(a);
    }

    /// `bitmap` lists the chunks the advisory bitmap claims (normally
    /// `chunks`; writers get it wrong).
    pub fn v2(a: std.mem.Allocator, grid: u8, chunks: []const Chunk, bitmap_chunks: []const Chunk) ![]u8 {
        const layout: Layout = .{ .version = 2, .grid = grid, .frames = &.{} };
        const count = @as(usize, grid) * grid;
        const frames = try a.alloc([]u8, count);
        for (frames, 0..) |*f, b| {
            var raw: std.ArrayList(u8) = .empty;
            var any = false;
            for (0..layout.chunksPerFrame()) |local| {
                const n = find(chunks, layout.chunkAt(.{ .frame = b, .local = local }));
                any = any or n != null;
                try put(u32, &raw, a, if (n) |d| @intCast(d.len) else 0);
                try put(u64, &raw, a, if (n != null) 1700000000 else 0);
                if (n) |d| try raw.appendSlice(a, d);
            }
            // Leave one all-empty bucket as a zero-length frame, like a
            // writer that never touched it.
            f.* = if (any or b != count - 1) try rawZstd(a, raw.items, true) else try a.alloc(u8, 0);
        }
        var out: std.ArrayList(u8) = .empty;
        try out.appendSlice(a, &signature);
        try out.append(a, 2);
        try put(u64, &out, a, 1700000000);
        try out.append(a, grid);
        try put(i32, &out, a, 0);
        try put(i32, &out, a, 0);
        var bitmap = @as([v2_bitmap_len]u8, @splat(0));
        for (bitmap_chunks) |c| {
            const i = region.chunkIndex(c.lx, c.lz);
            bitmap[i / 8] |= @as(u8, 1) << @intCast(i % 8);
        }
        try out.appendSlice(a, &bitmap);
        // One feature entry, to exercise skipping the dictionary.
        try out.append(a, 7);
        try out.appendSlice(a, "vantage");
        try put(u32, &out, a, 42);
        try out.append(a, 0);
        for (frames) |f| {
            try put(u32, &out, a, @intCast(f.len));
            try out.append(a, 1);
            try put(u64, &out, a, std.hash.XxHash64.hash(0, f));
        }
        for (frames) |f| try out.appendSlice(a, f);
        try out.appendSlice(a, &signature);
        return out.toOwnedSlice(a);
    }
};

const test_chunks = [_]testing.Chunk{
    .{ .lx = 0, .lz = 0, .nbt = "origin" },
    .{ .lx = 31, .lz = 0, .nbt = "east edge" },
    .{ .lx = 17, .lz = 9, .nbt = "middle" },
    .{ .lx = 31, .lz = 31, .nbt = "far corner" },
};

fn expectChunks(dec: Decoded) !void {
    for (test_chunks) |c| try std.testing.expectEqualStrings(c.nbt, dec.chunk(c.lx, c.lz).?);
    try std.testing.expect(dec.chunk(1, 0) == null);
    try std.testing.expect(dec.chunk(16, 16) == null);
}

test "decodeFile reads v1 and every v2 grid size" {
    var arena_inst = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_inst.deinit();
    const a = arena_inst.allocator();
    try expectChunks(try decodeFile(a, try testing.v1(a, &test_chunks, .{})));
    // Leaf's flavour: the v1 layout as version 2, streamed without a size.
    try expectChunks(try decodeFile(a, try testing.v1(a, &test_chunks, .{ .version = 2, .declare_size = false })));
    for ([_]u8{ 1, 2, 4, 8, 16, 32 }) |grid| {
        try expectChunks(try decodeFile(a, try testing.v2(a, grid, &test_chunks, &test_chunks)));
    }
}

test "Layout.locate maps chunks into buckets row-major" {
    const l: Layout = .{ .version = 2, .grid = 2, .frames = &.{} };
    try std.testing.expectEqual(Slot{ .frame = 0, .local = 0 }, l.locate(0, 0));
    try std.testing.expectEqual(Slot{ .frame = 1, .local = 15 }, l.locate(31, 0));
    try std.testing.expectEqual(Slot{ .frame = 2, .local = 16 }, l.locate(0, 17));
    try std.testing.expectEqual(Slot{ .frame = 3, .local = 255 }, l.locate(31, 31));
    for (0..32) |x| for (0..32) |z| {
        try std.testing.expectEqual(z * 32 + x, l.chunkAt(l.locate(@intCast(x), @intCast(z))));
    };
    const one: Layout = .{ .version = 1, .grid = 1, .frames = &.{} };
    try std.testing.expectEqual(Slot{ .frame = 0, .local = 9 * 32 + 17 }, one.locate(17, 9));
}

test "corrupt files are rejected" {
    var arena_inst = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_inst.deinit();
    const a = arena_inst.allocator();
    const good = try testing.v2(a, 2, &test_chunks, &test_chunks);

    const bad_hash = try a.dupe(u8, good);
    bad_hash[bad_hash.len - signature.len - 1] ^= 0xff; // last bucket byte
    try std.testing.expectError(error.ChecksumMismatch, decodeFile(a, bad_hash));

    try std.testing.expectError(error.BadSignature, decodeFile(a, good[0 .. good.len - 1]));
    const bad_version = try a.dupe(u8, good);
    bad_version[8] = 3;
    try std.testing.expectError(error.UnsupportedVersion, decodeFile(a, bad_version));
    const bad_grid = try a.dupe(u8, good);
    bad_grid[17] = 3;
    try std.testing.expectError(error.BadGrid, decodeFile(a, bad_grid));

    const v1 = try testing.v1(a, &test_chunks, .{});
    const short = try std.mem.concat(a, u8, &.{ v1[0 .. v1.len - signature.len - 1], &signature });
    try std.testing.expectError(error.BadLength, decodeFile(a, short));
}

test "a bucket file whose coordinates mimic the v1 length stays v2" {
    var arena_inst = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_inst.deinit();
    const a = arena_inst.allocator();
    const file = try testing.v2(a, 2, &test_chunks, &test_chunks);
    // Bytes 20..24 straddle region x and z; make them read as v1's length.
    std.mem.writeInt(u32, file[20..24], @intCast(file.len - v1_header_len - signature.len), .big);
    const d = try decodeFile(a, file);
    try std.testing.expectEqual(@as(u8, 2), d.layout.version);
    try std.testing.expectEqualStrings("middle", d.chunk(17, 9).?);
}

fn writeTmp(dir: std.Io.Dir, io: std.Io, name: []const u8, bytes: []const u8) !void {
    try dir.writeFile(io, .{ .sub_path = name, .data = bytes });
}

test "readIndex finds chunks from the v1 table and the v2 buckets" {
    const io = std.testing.io;
    var arena_inst = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_inst.deinit();
    const a = arena_inst.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const cases = [_]struct { name: []const u8, bytes: []u8 }{
        .{ .name = "v1", .bytes = try testing.v1(a, &test_chunks, .{}) },
        .{ .name = "v1-as-2", .bytes = try testing.v1(a, &test_chunks, .{ .version = 2, .declare_size = false }) },
        .{ .name = "v2", .bytes = try testing.v2(a, 4, &test_chunks, &test_chunks) },
        // The bitmap is advisory: blank or wrong, the buckets decide.
        .{ .name = "v2-blank", .bytes = try testing.v2(a, 4, &test_chunks, &.{}) },
        .{ .name = "v2-partial", .bytes = try testing.v2(a, 4, &test_chunks, test_chunks[0..1]) },
    };
    for (cases) |case| {
        try writeTmp(tmp.dir, io, case.name, case.bytes);
        var file = try tmp.dir.openFile(io, case.name, .{});
        defer file.close(io);
        // A 40-byte prefix forces the "read more" paths.
        for ([_]usize{ 40, case.bytes.len }) |prefix_len| {
            const idx = try readIndex(a, io, file, case.bytes.len, case.bytes[0..prefix_len], null);
            try std.testing.expectEqual(test_chunks.len, idx.presence.count());
            for (test_chunks) |c| try std.testing.expect(idx.presence.isSet(region.chunkIndex(c.lx, c.lz)));
        }
    }
}

test "Cache shares, pins, evicts, and retries frames" {
    const io = std.testing.io;
    var arena_inst = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_inst.deinit();
    const a = arena_inst.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const bytes = try testing.v2(a, 2, &test_chunks, &test_chunks);
    try writeTmp(tmp.dir, io, "r.0.0.linear", bytes);
    const path = try tmp.dir.realPathFileAlloc(io, "r.0.0.linear", a);
    const layout = try parseHeader(a, bytes, bytes.len);

    // A zero budget keeps nothing that isn't pinned.
    var cache = Cache.init(io, std.testing.allocator, 0);
    defer cache.deinit();
    const f0 = try cache.acquire(path, 1, layout, 0);
    const again = try cache.acquire(path, 1, layout, 0);
    try std.testing.expectEqual(f0, again); // shared, not reloaded
    try std.testing.expectEqualStrings("origin", f0.chunk(0).?);
    cache.release(again);
    try std.testing.expectEqual(@as(usize, 1), cache.entries.count()); // still pinned
    cache.release(f0);
    try std.testing.expectEqual(@as(usize, 0), cache.entries.count()); // evicted

    // A different revision is a different key.
    const r1 = try cache.acquire(path, 1, layout, 3);
    const r2 = try cache.acquire(path, 2, layout, 3);
    try std.testing.expect(r1 != r2);
    try std.testing.expectEqualStrings("far corner", r2.chunk(255).?);
    cache.release(r1);
    cache.release(r2);

    // Failures aren't cached.
    try std.testing.expectError(error.FileNotFound, cache.acquire("/nonexistent/r.0.0.linear", 1, layout, 0));
    try std.testing.expectEqual(@as(usize, 0), cache.entries.count());
}

test "readIndex reuses a known presence without decoding" {
    const io = std.testing.io;
    var arena_inst = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_inst.deinit();
    const a = arena_inst.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const bytes = try testing.v2(a, 2, &test_chunks, &test_chunks);
    try writeTmp(tmp.dir, io, "r", bytes);
    var file = try tmp.dir.openFile(io, "r", .{});
    defer file.close(io);
    var known: region.Presence = .empty;
    known.set(7);
    const idx = try readIndex(a, io, file, bytes.len, bytes, known);
    try std.testing.expectEqual(@as(usize, 1), idx.presence.count());
    try std.testing.expect(idx.presence.isSet(7));
}

test "readIndex leaves a damaged v2 bucket out and counts it" {
    const io = std.testing.io;
    var arena_inst = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_inst.deinit();
    const a = arena_inst.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const bytes = try testing.v2(a, 2, &test_chunks, &test_chunks);
    const layout = try parseHeader(a, bytes, bytes.len);
    const f = layout.frames[layout.locate(31, 0).frame]; // also holds (17,9)
    bytes[f.offset + f.len - 1] ^= 0xff;
    try writeTmp(tmp.dir, io, "r", bytes);
    var file = try tmp.dir.openFile(io, "r", .{});
    defer file.close(io);
    const idx = try readIndex(a, io, file, bytes.len, bytes, null);
    try std.testing.expectEqual(@as(usize, 1), idx.damaged_frames);
    try std.testing.expectEqual(@as(usize, 2), idx.presence.count());
    try std.testing.expect(idx.presence.isSet(region.chunkIndex(0, 0)));
    try std.testing.expect(idx.presence.isSet(region.chunkIndex(31, 31)));
}

test "Cache evicts the least recently used idle frame" {
    const io = std.testing.io;
    var arena_inst = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_inst.deinit();
    const a = arena_inst.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const bytes = try testing.v2(a, 2, &test_chunks, &test_chunks);
    try writeTmp(tmp.dir, io, "r.0.0.linear", bytes);
    const path = try tmp.dir.realPathFileAlloc(io, "r.0.0.linear", a);
    const layout = try parseHeader(a, bytes, bytes.len);

    // Room for two of the 256-slot frames, not three.
    const frame_bytes = 256 * @sizeOf(Span) + 256 * v2_record_len;
    var cache = Cache.init(io, std.testing.allocator, 2 * frame_bytes + 64);
    defer cache.deinit();
    for ([_]usize{ 0, 1, 0, 2 }) |f| cache.release(try cache.acquire(path, 1, layout, f));
    // 0 was used after 1, so 1 went when 2 arrived.
    try std.testing.expectEqual(@as(usize, 3), cache.loads);
    try std.testing.expectEqual(@as(usize, 2), cache.entries.count());
    cache.release(try cache.acquire(path, 1, layout, 0));
    try std.testing.expectEqual(@as(usize, 3), cache.loads); // still cached
    cache.release(try cache.acquire(path, 1, layout, 1));
    try std.testing.expectEqual(@as(usize, 4), cache.loads); // reloaded
}

test "Cache loads a frame once for concurrent requests, and fails them all" {
    const io = std.testing.io;
    var arena_inst = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_inst.deinit();
    const a = arena_inst.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const bytes = try testing.v2(a, 2, &test_chunks, &test_chunks);
    try writeTmp(tmp.dir, io, "r.0.0.linear", bytes);
    const good = try tmp.dir.realPathFileAlloc(io, "r.0.0.linear", a);
    const layout = try parseHeader(a, bytes, bytes.len);

    var cache = Cache.init(io, std.testing.allocator, 1 << 20);
    defer cache.deinit();
    const Worker = struct {
        fn run(c: *Cache, path: []const u8, l: Layout, out: *?anyerror) void {
            for (0..50) |_| {
                const data = c.acquire(path, 1, l, 3) catch |err| {
                    out.* = err;
                    return;
                };
                if (!std.mem.eql(u8, data.chunk(255).?, "far corner")) out.* = error.TestUnexpectedResult;
                c.release(data);
            }
        }
    };
    for ([_][]const u8{ good, "/nonexistent/r.0.0.linear" }) |path| {
        var errs: [8]?anyerror = @splat(null);
        var threads: [8]std.Thread = undefined;
        for (&threads, &errs) |*t, *e| t.* = try std.Thread.spawn(.{}, Worker.run, .{ &cache, path, layout, e });
        for (threads) |t| t.join();
        if (path.ptr == good.ptr) {
            for (errs) |e| try std.testing.expect(e == null);
            // One load however many threads raced for the frame.
            try std.testing.expectEqual(@as(usize, 1), cache.loads);
        } else {
            for (errs) |e| try std.testing.expectEqual(@as(?anyerror, error.FileNotFound), e);
        }
    }
    // The failed loads left nothing behind.
    try std.testing.expectEqual(@as(usize, 1), cache.entries.count());
}
