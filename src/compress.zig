//! Chunk decompression via vendored libdeflate (see vendor/libdeflate, MIT)
//! and zstd (see vendor/zstd, BSD).
//!
//! We vendor the fastest C decompressor rather than depend on the system zlib
//! (not present on Windows) or the churning std.compress. Anvil chunk payloads
//! are whole-buffer decompressions with a known-ish growth factor — exactly
//! libdeflate's fast path (~2-3× system zlib). Zlib covers
//! chunks (compression type 2); gzip covers type 1 and `level.dat`. Zstd
//! covers Linear region files, which compress whole regions (or buckets of
//! them) as one frame.

const std = @import("std");
const c = @import("libdeflate");
const zstd = @import("zstd");

/// Inflate a zlib-wrapped (RFC 1950) buffer into a freshly allocated slice.
pub fn inflateZlib(allocator: std.mem.Allocator, src: []const u8) ![]u8 {
    return inflate(allocator, src, .zlib);
}

/// Inflate a gzip-wrapped (RFC 1952) buffer into a freshly allocated slice.
pub fn inflateGzip(allocator: std.mem.Allocator, src: []const u8) ![]u8 {
    return inflate(allocator, src, .gzip);
}

/// Gzip-wrap `src` (RFC 1952) into a freshly allocated slice. `level` is
/// libdeflate's 1 (fastest) .. 12 (best); 6 is the balanced default. Tiles are
/// written gzip-wrapped: the quantized geometry compresses ~8×, and the viewer
/// (or the serving layer) inflates transparently.
pub fn gzipCompress(allocator: std.mem.Allocator, src: []const u8, level: i32) ![]u8 {
    const comp = c.libdeflate_alloc_compressor(level) orelse return error.OutOfMemory;
    defer c.libdeflate_free_compressor(comp);
    const bound = c.libdeflate_gzip_compress_bound(comp, src.len);
    const dst = try allocator.alloc(u8, bound);
    const actual = c.libdeflate_gzip_compress(comp, src.ptr, src.len, dst.ptr, bound);
    if (actual == 0) {
        allocator.free(dst);
        return error.DeflateFailed;
    }
    return try allocator.realloc(dst, actual);
}

const Wrapper = enum { zlib, gzip };

fn inflate(allocator: std.mem.Allocator, src: []const u8, wrapper: Wrapper) ![]u8 {
    const d = c.libdeflate_alloc_decompressor() orelse return error.OutOfMemory;
    defer c.libdeflate_free_decompressor(d);

    var cap: usize = @max(src.len *| 4, 128 * 1024);
    while (true) {
        const dst = try allocator.alloc(u8, cap);
        var actual: usize = 0;
        const rc = switch (wrapper) {
            .zlib => c.libdeflate_zlib_decompress(d, src.ptr, src.len, dst.ptr, cap, &actual),
            .gzip => c.libdeflate_gzip_decompress(d, src.ptr, src.len, dst.ptr, cap, &actual),
        };
        switch (rc) {
            c.LIBDEFLATE_SUCCESS => return try allocator.realloc(dst, actual),
            c.LIBDEFLATE_INSUFFICIENT_SPACE => {
                allocator.free(dst);
                cap *|= 2;
            },
            else => {
                allocator.free(dst);
                return error.InflateFailed;
            },
        }
    }
}

/// Decompress one zstd frame into a freshly allocated slice: in one call when
/// the frame header declares its size, otherwise into a growing buffer.
pub fn zstdDecompress(allocator: std.mem.Allocator, src: []const u8) ![]u8 {
    return zstdDecompressLimited(allocator, src, max_zstd_output, @max(src.len *| 4, 128 * 1024));
}

/// `zstdDecompress` with an explicit output cap and initial streaming buffer
/// (both small in tests).
fn zstdDecompressLimited(allocator: std.mem.Allocator, src: []const u8, max_output: u64, initial: usize) ![]u8 {
    const dctx = try newDctx();
    defer _ = zstd.ZSTD_freeDCtx(dctx);

    const declared = zstd.ZSTD_getFrameContentSize(src.ptr, src.len);
    if (declared == zstd_contentsize_error) return error.ZstdFailed;
    if (declared != zstd_contentsize_unknown) {
        // A declared size is exact, so one call fills the buffer. Bound it so
        // a corrupt header can't request an absurd allocation.
        if (declared > max_output) return error.ZstdFailed;
        const dst = try allocator.alloc(u8, @intCast(declared));
        errdefer allocator.free(dst);
        const n = zstd.ZSTD_decompressDCtx(dctx, dst.ptr, dst.len, src.ptr, src.len);
        if (zstd.ZSTD_isError(n) != 0 or n != dst.len) return error.ZstdFailed;
        return dst;
    }

    // Streaming frame (no content size): decode into a growing buffer.
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    const limit: usize = @intCast(max_output);
    try out.ensureTotalCapacity(allocator, @min(initial, limit));
    var in: zstd.ZSTD_inBuffer = .{ .src = src.ptr, .size = src.len, .pos = 0 };
    while (true) {
        if (out.items.len == out.capacity and out.capacity < limit) {
            try out.ensureTotalCapacity(allocator, @min(out.capacity *| 2, limit));
        }
        // Never write past the limit. At the limit, a zero-length output
        // still lets a frame that ends exactly there consume its trailer.
        const spare = out.allocatedSlice()[out.items.len..@min(out.capacity, limit)];
        var ob: zstd.ZSTD_outBuffer = .{ .dst = spare.ptr, .size = spare.len, .pos = 0 };
        const in_before = in.pos;
        const rc = zstd.ZSTD_decompressStream(dctx, &ob, &in);
        if (zstd.ZSTD_isError(rc) != 0) return error.ZstdFailed;
        out.items.len += ob.pos;
        if (rc == 0) return out.toOwnedSlice(allocator); // frame complete
        if (in.pos == in.size and ob.pos < ob.size) return error.ZstdFailed; // truncated
        if (out.items.len >= limit and in.pos == in_before) return error.ZstdFailed; // over the limit
    }
}

/// Decompress exactly `dst.len` bytes from the start of a zstd frame, then
/// stop — the rest of the frame is never decoded. Reads a Linear v1 region's
/// 8 KiB chunk-size header without inflating the chunks behind it.
pub fn zstdDecompressPrefix(src: []const u8, dst: []u8) !void {
    const dctx = try newDctx();
    defer _ = zstd.ZSTD_freeDCtx(dctx);
    var in: zstd.ZSTD_inBuffer = .{ .src = src.ptr, .size = src.len, .pos = 0 };
    var ob: zstd.ZSTD_outBuffer = .{ .dst = dst.ptr, .size = dst.len, .pos = 0 };
    while (ob.pos < ob.size) {
        const before = in.pos;
        const rc = zstd.ZSTD_decompressStream(dctx, &ob, &in);
        if (zstd.ZSTD_isError(rc) != 0) return error.ZstdFailed;
        if (ob.pos == ob.size) break;
        if (rc == 0 or (in.pos == before and in.pos == in.size)) return error.ZstdFailed; // ended short
    }
}

/// A decompression context that accepts windows up to the output limit.
/// libzstd's streaming default stops at 128 MiB (2^27); a frame compressed
/// with a larger window (long-distance matching, or a streaming writer that
/// set one) is still valid Linear data.
fn newDctx() !*zstd.ZSTD_DCtx {
    const dctx = zstd.ZSTD_createDCtx() orelse return error.OutOfMemory;
    if (zstd.ZSTD_isError(zstd.ZSTD_DCtx_setParameter(dctx, zstd.ZSTD_d_windowLogMax, std.math.log2_int(u64, max_zstd_output))) != 0) {
        _ = zstd.ZSTD_freeDCtx(dctx);
        return error.ZstdFailed;
    }
    return dctx;
}

// zstd.h spells these `0ULL - 1` / `0ULL - 2`, which translate-c can't fold.
const zstd_contentsize_unknown = std.math.maxInt(c_ulonglong);
const zstd_contentsize_error = std.math.maxInt(c_ulonglong) - 1;

/// Upper bound on one decompressed zstd frame (a Linear region is capped at
/// 4 GiB by its format; real ones are tens of MiB). Guards corrupt headers.
const max_zstd_output: u64 = 1024 * 1024 * 1024;

test "inflateZlib round-trips a known blob" {
    // "hello vantage" (node: zlib.deflateSync).
    const compressed = [_]u8{
        0x78, 0x9c, 0xcb, 0x48, 0xcd, 0xc9, 0xc9, 0x57, 0x28, 0x4b,
        0xcc, 0x2b, 0x49, 0x4c, 0x4f, 0x05, 0x00, 0x23, 0xa0, 0x05,
        0x1b,
    };
    const out = try inflateZlib(std.testing.allocator, &compressed);
    defer std.testing.allocator.free(out);
    try std.testing.expectEqualStrings("hello vantage", out);
}

test "inflateGzip round-trips a known blob" {
    // "hello vantage" (node: zlib.gzipSync).
    const compressed = [_]u8{
        0x1f, 0x8b, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x0a,
        0xcb, 0x48, 0xcd, 0xc9, 0xc9, 0x57, 0x28, 0x4b, 0xcc, 0x2b,
        0x49, 0x4c, 0x4f, 0x05, 0x00, 0x22, 0x96, 0xf2, 0xd0, 0x0d,
        0x00, 0x00, 0x00,
    };
    const out = try inflateGzip(std.testing.allocator, &compressed);
    defer std.testing.allocator.free(out);
    try std.testing.expectEqualStrings("hello vantage", out);
}

test "gzipCompress round-trips through inflateGzip" {
    const a = std.testing.allocator;
    const unit = "vantage tiles compress well because quantized data repeats ";
    const payload: [20 * unit.len]u8 = @bitCast(@as([20][unit.len]u8, @splat(unit.*)));
    const packed_ = try gzipCompress(a, &payload, 6);
    defer a.free(packed_);
    try std.testing.expect(packed_.len < payload.len / 2);
    const back = try inflateGzip(a, packed_);
    defer a.free(back);
    try std.testing.expectEqualStrings(&payload, back);
}

// "hello vantage hello vantage hello vantage" (node: zlib.zstdCompressSync),
// so the frame declares its content size and uses a back-reference.
const zstd_hello = [_]u8{
    0x28, 0xb5, 0x2f, 0xfd, 0x20, 0x29, 0xa5, 0x00, 0x00, 0x70, 0x68, 0x65,
    0x6c, 0x6c, 0x6f, 0x20, 0x76, 0x61, 0x6e, 0x74, 0x61, 0x67, 0x65, 0x20,
    0x01, 0x00, 0x11, 0x4e, 0x25,
};

test "zstdDecompress round-trips a known frame" {
    const out = try zstdDecompress(std.testing.allocator, &zstd_hello);
    defer std.testing.allocator.free(out);
    try std.testing.expectEqualStrings("hello vantage hello vantage hello vantage", out);
}

test "zstdDecompressPrefix stops after the requested bytes" {
    var buf: [13]u8 = undefined;
    try zstdDecompressPrefix(&zstd_hello, &buf);
    try std.testing.expectEqualStrings("hello vantage", &buf);
    var too_long: [64]u8 = undefined;
    try std.testing.expectError(error.ZstdFailed, zstdDecompressPrefix(&zstd_hello, &too_long));
}

// 300 000 × 'a' with no declared content size (node: zlib.zstdCompressSync,
// ZSTD_c_contentSizeFlag 0), so it takes the streaming path.
const zstd_stream_a = [_]u8{
    0x28, 0xb5, 0x2f, 0xfd, 0x00, 0x48, 0x54, 0x00, 0x00, 0x10, 0x61, 0x61,
    0x01, 0x00, 0xfb, 0xff, 0x39, 0xc0, 0x02, 0x02, 0x00, 0x10, 0x61, 0x03,
    0x9f, 0x04, 0x61,
};
const zstd_stream_a_len = 300_000;

test "zstdDecompress streams a frame without a content size, growing the buffer" {
    const a = std.testing.allocator;
    // A small initial buffer forces several doublings.
    const out = try zstdDecompressLimited(a, &zstd_stream_a, max_zstd_output, 1000);
    defer a.free(out);
    try std.testing.expectEqual(@as(usize, zstd_stream_a_len), out.len);
    for (out) |b| try std.testing.expectEqual(@as(u8, 'a'), b);
}

test "zstdDecompress streaming honours the output limit" {
    const a = std.testing.allocator;
    // Ending exactly at the limit is fine; one byte less is not.
    const exact = try zstdDecompressLimited(a, &zstd_stream_a, zstd_stream_a_len, 1000);
    defer a.free(exact);
    try std.testing.expectEqual(@as(usize, zstd_stream_a_len), exact.len);
    try std.testing.expectError(error.ZstdFailed, zstdDecompressLimited(a, &zstd_stream_a, zstd_stream_a_len - 1, 1000));
    // Declared-size frames are checked against the limit up front.
    try std.testing.expectError(error.ZstdFailed, zstdDecompressLimited(a, &zstd_hello, 10, 1000));
}

test "zstdDecompress accepts windows beyond libzstd's 128 MiB streaming default" {
    // 1000 × 'b', streamed with windowLog 28 and no content size (node:
    // zlib.createZstdCompress), which zstd's default decoder refuses.
    const frame = [_]u8{
        0x28, 0xb5, 0x2f, 0xfd, 0x00, 0x90, 0x4d, 0x00, 0x00, 0x10, 0x62, 0x62,
        0x01, 0x00, 0xe3, 0x2b, 0x80, 0x05,
    };
    const out = try zstdDecompress(std.testing.allocator, &frame);
    defer std.testing.allocator.free(out);
    try std.testing.expectEqual(@as(usize, 1000), out.len);
    var prefix: [10]u8 = undefined;
    try zstdDecompressPrefix(&frame, &prefix);
    try std.testing.expectEqualStrings("bbbbbbbbbb", &prefix);
}

test "zstdDecompress rejects a truncated stream" {
    try std.testing.expectError(error.ZstdFailed, zstdDecompress(std.testing.allocator, zstd_stream_a[0 .. zstd_stream_a.len - 3]));
}

test "zstdDecompress rejects garbage" {
    const garbage = [_]u8{ 0x28, 0xb5, 0x2f, 0xfd, 0xff, 0xff, 0xff };
    try std.testing.expectError(error.ZstdFailed, zstdDecompress(std.testing.allocator, &garbage));
}

test "inflateZlib rejects garbage" {
    const garbage = [_]u8{ 0xde, 0xad, 0xbe, 0xef };
    try std.testing.expectError(error.InflateFailed, inflateZlib(std.testing.allocator, &garbage));
}
