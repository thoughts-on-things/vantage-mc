//! Region files: naming, format detection, and the Anvil (.mca) reader.
//!
//! A save's region directory holds one file per 32×32 chunks, either vanilla
//! Anvil (`r.X.Z.mca`) or Linear (`r.X.Z.linear`, see linear.zig). Both store
//! the same chunk NBT, so everything above this layer — chunk decoding,
//! meshing, caching — is format-agnostic.
//!
//! Anvil layout (see minecraft.wiki "Region file format"):
//!   0x0000..0x0FFF  location table: 1024 x 4-byte BE entries
//!                   [3-byte sector offset][1-byte sector count]
//!   0x1000..0x1FFF  timestamp table (ignored here)
//!   0x2000+         sector-aligned chunk payloads:
//!                   [4-byte BE length N][1-byte compression type][N-1 bytes data]
//!
//! A region holds 32x32 chunks; the location-table index is z*32 + x.

const std = @import("std");
const compress = @import("compress.zig");
const linear = @import("linear.zig");

pub const SECTOR = 4096;

/// Chunks per region (32×32); a chunk's index is `z*32 + x`.
pub const CHUNKS = 1024;

pub const Format = enum {
    anvil,
    linear,

    pub fn extension(self: Format) []const u8 {
        return switch (self) {
            .anvil => ".mca",
            .linear => ".linear",
        };
    }
};

/// Which of a region's chunks exist, by index `z*32 + x`.
pub const Presence = std.StaticBitSet(CHUNKS);

pub fn chunkIndex(lx: u5, lz: u5) usize {
    return @as(usize, lz) * 32 + lx;
}

pub const Name = struct { x: i32, z: i32, format: Format };

/// "r.-2.1.mca" -> {-2, 1, .anvil}; "r.0.3.linear" -> {0, 3, .linear}.
pub fn parseName(name: []const u8) ?Name {
    if (!std.mem.startsWith(u8, name, "r.")) return null;
    inline for (comptime std.enums.values(Format)) |format| {
        const ext = comptime format.extension();
        if (std.mem.endsWith(u8, name, ext) and name.len > "r.".len + ext.len) {
            const mid = name["r.".len .. name.len - ext.len];
            const dot = std.mem.indexOfScalar(u8, mid, '.') orelse return null;
            const x = std.fmt.parseInt(i32, mid[0..dot], 10) catch return null;
            const z = std.fmt.parseInt(i32, mid[dot + 1 ..], 10) catch return null;
            return .{ .x = x, .z = z, .format = format };
        }
    }
    return null;
}

/// The chunks an Anvil location table marks present. A short (truncated)
/// table marks none, matching how the window reader treats it.
pub fn anvilPresence(table: []const u8) Presence {
    var p: Presence = .empty;
    if (table.len < SECTOR) return p;
    for (0..CHUNKS) |i| {
        const e = table[i * 4 ..][0..4];
        if (e[0] != 0 or e[1] != 0 or e[2] != 0 or e[3] != 0) p.set(i);
    }
    return p;
}

pub const Compression = enum(u8) {
    gzip = 1,
    zlib = 2,
    none = 3,
    lz4 = 4,
    custom = 127,
    _,
};

pub const RawChunk = struct {
    compression: Compression,
    /// Still-compressed chunk payload (a slice into the region buffer).
    data: []const u8,
};

pub const Loc = struct { offset_sectors: u32, sector_count: u8 };

/// Look up a chunk's location-table entry. `table` is the start of a region
/// file — the full buffer, or just its first 4 KiB (the location table) when
/// the payloads are read from disk on demand.
pub fn locate(table: []const u8, lx: u5, lz: u5) ?Loc {
    const idx: usize = (@as(usize, lz) * 32 + lx) * 4;
    if (idx + 4 > table.len) return null;
    const off: u32 = (@as(u32, table[idx]) << 16) | (@as(u32, table[idx + 1]) << 8) | table[idx + 2];
    const cnt: u8 = table[idx + 3];
    if (off == 0 and cnt == 0) return null; // chunk absent
    return .{ .offset_sectors = off, .sector_count = cnt };
}

/// Parse a raw chunk out of its sector-aligned payload — `buf` starts at the
/// chunk's first sector (offset `Loc.offset_sectors * SECTOR` in the file) and
/// spans at most `Loc.sector_count` sectors.
pub fn rawChunkFromSectors(buf: []const u8) !?RawChunk {
    if (buf.len < 5) return error.Truncated;
    const len = std.mem.readInt(u32, buf[0..4], .big);
    if (len == 0) return null;
    // High bit of the compression byte marks an external .mcc chunk,
    // which is not supported.
    const comp_byte = buf[4];
    if (comp_byte & 0x80 != 0) return error.ExternalChunk;
    const comp: Compression = @fromBackingInt(@intCast(comp_byte));
    const data_len: usize = len - 1; // length counts the compression byte
    if (5 + data_len > buf.len) return error.Truncated;
    return RawChunk{ .compression = comp, .data = buf[5 .. 5 + data_len] };
}

pub const Region = struct {
    bytes: []const u8,

    pub fn fromBytes(bytes: []const u8) Region {
        return .{ .bytes = bytes };
    }

    /// Return the raw (still-compressed) chunk at local coords, or null if absent.
    pub fn rawChunk(self: Region, lx: u5, lz: u5) !?RawChunk {
        const loc = locate(self.bytes, lx, lz) orelse return null;
        const start: usize = @as(usize, loc.offset_sectors) * SECTOR;
        if (start >= self.bytes.len) return error.Truncated;
        const end = @min(self.bytes.len, start + @as(usize, loc.sector_count) * SECTOR);
        return rawChunkFromSectors(self.bytes[start..end]);
    }
};

/// Decompress a raw chunk into NBT bytes.
pub fn decompress(allocator: std.mem.Allocator, raw: RawChunk) ![]u8 {
    return switch (raw.compression) {
        .zlib => compress.inflateZlib(allocator, raw.data),
        .gzip => compress.inflateGzip(allocator, raw.data),
        .none => allocator.dupe(u8, raw.data),
        else => error.UnsupportedCompression,
    };
}

/// A whole region file already in memory, either format — the single-file
/// debug commands (`mesh`, `histo`, `biomes`) read through this. The format
/// comes from the file's contents: Linear files carry a signature, Anvil
/// files have none.
pub const File = union(Format) {
    anvil: Region,
    linear: linear.Decoded,

    /// Linear payloads are decompressed into `arena` up front.
    pub fn fromBytes(arena: std.mem.Allocator, bytes: []const u8) !File {
        if (linear.hasSignature(bytes)) return .{ .linear = try linear.decodeFile(arena, bytes) };
        return .{ .anvil = Region.fromBytes(bytes) };
    }

    /// The chunk's uncompressed NBT, or null if absent. Anvil payloads
    /// inflate into `arena`; Linear ones are already resident.
    pub fn chunkNbt(self: File, arena: std.mem.Allocator, lx: u5, lz: u5) !?[]const u8 {
        switch (self) {
            .anvil => |reg| {
                const raw = (try reg.rawChunk(lx, lz)) orelse return null;
                return try decompress(arena, raw);
            },
            .linear => |dec| return dec.chunk(lx, lz),
        }
    }
};

test "parseName" {
    try std.testing.expectEqual(Name{ .x = -2, .z = 1, .format = .anvil }, parseName("r.-2.1.mca").?);
    try std.testing.expectEqual(Name{ .x = 0, .z = 0, .format = .anvil }, parseName("r.0.0.mca").?);
    try std.testing.expectEqual(Name{ .x = 3, .z = -7, .format = .linear }, parseName("r.3.-7.linear").?);
    try std.testing.expect(parseName("r.0.mca") == null);
    try std.testing.expect(parseName("r..mca") == null);
    try std.testing.expect(parseName("level.dat") == null);
    try std.testing.expect(parseName("r.0.0.mcc") == null);
    try std.testing.expect(parseName("r.0.0.linear.wip") == null);
}

test "anvilPresence follows the location table" {
    var table = @as([SECTOR]u8, @splat(0));
    table[chunkIndex(5, 2) * 4 + 2] = 2; // offset 2
    table[chunkIndex(5, 2) * 4 + 3] = 1; // one sector
    const p = anvilPresence(&table);
    try std.testing.expectEqual(@as(usize, 1), p.count());
    try std.testing.expect(p.isSet(chunkIndex(5, 2)));
    try std.testing.expectEqual(@as(usize, 0), anvilPresence(table[0..100]).count());
}
