const std = @import("std");
const manifest = @import("build.zig.zon");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Single source of truth for `vantage --version`.
    const options = b.addOptions();
    options.addOption([]const u8, "version", manifest.version);

    const exe = b.addExecutable(.{
        .name = "vantage",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            // C interop for the vendored decompressor + image decoder: vendor
            // the fastest C libraries rather than depend on system libs (absent
            // on Windows) or the churning std.compress. No system dependencies
            // ⇒ one static binary per OS.
            .link_libc = true,
        }),
    });
    exe.root_module.addOptions("build_options", options);
    // C headers are translated by the build system (Zig 0.17 removed
    // `@cImport`); sources import them as the `libdeflate` / `stb_image`
    // modules.
    exe.root_module.addImport("libdeflate", translateHeader(b, "vendor/libdeflate/libdeflate.h", target, optimize));
    exe.root_module.addImport("stb_image", translateHeader(b, "vendor/stb/stb_image.h", target, optimize));
    exe.root_module.addImport("zstd", translateHeader(b, "vendor/zstd/lib/zstd.h", target, optimize));
    // Embed the public protocol contract from docs/ into the binary so
    // `GET /v1/openapi.json`, repository docs, and launcher generation all use
    // one exact source of truth.
    exe.root_module.addAnonymousImport("server_openapi", .{ .root_source_file = serverOpenApi(b) });
    // Embed the standalone viewer app (web/dist-viewer, from `npm run
    // build:viewer`) so `vantage serve` is a complete map server in one file.
    // Building without it still works — serve hosts the world data and the
    // fallback page explains how to get the viewer.
    exe.root_module.addAnonymousImport("viewer_assets", .{ .root_source_file = viewerAssets(b) });
    // Vendored libdeflate (chunk/level.dat decompression): whole-buffer zlib +
    // gzip decode, ~2-3× faster than system zlib. Decompression-only subset.
    exe.root_module.addIncludePath(b.path("vendor/libdeflate"));
    exe.root_module.addCSourceFiles(.{
        .files = &.{
            "vendor/libdeflate/lib/adler32.c",
            "vendor/libdeflate/lib/crc32.c",
            "vendor/libdeflate/lib/deflate_compress.c",
            "vendor/libdeflate/lib/deflate_decompress.c",
            "vendor/libdeflate/lib/gzip_compress.c",
            "vendor/libdeflate/lib/gzip_decompress.c",
            "vendor/libdeflate/lib/utils.c",
            "vendor/libdeflate/lib/zlib_decompress.c",
            "vendor/libdeflate/lib/arm/cpu_features.c",
            "vendor/libdeflate/lib/x86/cpu_features.c",
        },
        // libdeflate 1.26+ requires C11; GNU mode keeps POSIX declarations
        // such as O_CLOEXEC visible on glibc (arm/cpu_features.c).
        .flags = &.{"-std=gnu11"},
    });
    // Vendored zstd (Linear region decompression): the reference decoder,
    // decompression-only subset. ZSTD_TRACE is off so no weak symbols are
    // needed (not every target linker has them).
    exe.root_module.addIncludePath(b.path("vendor/zstd/lib"));
    exe.root_module.addCSourceFiles(.{
        .files = &.{
            "vendor/zstd/lib/common/debug.c",
            "vendor/zstd/lib/common/entropy_common.c",
            "vendor/zstd/lib/common/error_private.c",
            "vendor/zstd/lib/common/fse_decompress.c",
            "vendor/zstd/lib/common/xxhash.c",
            "vendor/zstd/lib/common/zstd_common.c",
            "vendor/zstd/lib/decompress/huf_decompress.c",
            "vendor/zstd/lib/decompress/zstd_ddict.c",
            "vendor/zstd/lib/decompress/zstd_decompress.c",
            "vendor/zstd/lib/decompress/zstd_decompress_block.c",
        },
        .flags = &.{ "-std=gnu11", "-DZSTD_TRACE=0" },
    });
    // x86-64 Huffman fast path; the file assembles to nothing on targets
    // zstd doesn't enable it for (see ZSTD_ENABLE_ASM_X86_64_BMI2).
    exe.root_module.addAssemblyFile(b.path("vendor/zstd/lib/decompress/huf_decompress_amd64.S"));
    // Vendored stb_image (PNG decode) — C interop. PNG-only, decode-from-memory
    // (see the impl TU).
    exe.root_module.addIncludePath(b.path("vendor/stb"));
    exe.root_module.addCSourceFile(.{
        .file = b.path("vendor/stb/stb_image_impl.c"),
        .flags = &.{"-std=c99"},
    });
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    const run_step = b.step("run", "Run the vantage CLI");
    run_step.dependOn(&run_cmd.step);

    const exe_tests = b.addTest(.{ .root_module = exe.root_module });
    const run_exe_tests = b.addRunArtifact(exe_tests);
    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&run_exe_tests.step);
}

fn translateHeader(
    b: *std.Build,
    header: []const u8,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) *std.Build.Module {
    const tc = b.addTranslateC(.{
        .root_source_file = b.path(header),
        .target = target,
        .optimize = optimize,
    });
    return tc.createModule();
}

fn serverOpenApi(b: *std.Build) std.Build.LazyPath {
    const wf = b.addWriteFiles();
    _ = wf.addCopyFile(b.path("docs/server-openapi.json"), "server-openapi.json");
    return wf.add("server_openapi.zig", "pub const json = @embedFile(\"server-openapi.json\");\n");
}

/// Generate the `viewer_assets` module for `vantage serve`: every file under
/// web/dist-viewer, copied into the build cache and @embedFile'd from a
/// generated source file. When the bundle hasn't been built the module is an
/// empty list, not an error — the core generator must never require npm.
fn viewerAssets(b: *std.Build) std.Build.LazyPath {
    const io = b.graph.io;
    const wf = b.addWriteFiles();
    var code: std.ArrayList(u8) = .empty;
    const a = b.allocator;
    code.appendSlice(a,
        \\//! Generated by build.zig — the standalone viewer bundle `vantage serve` hosts.
        \\pub const File = struct { path: []const u8, bytes: []const u8 };
        \\pub const files = [_]File{
        \\
    ) catch @panic("OOM");
    // The bundle is scanned at configure time, so re-run configuration when it
    // appears, disappears, or gains/loses files (copied contents are tracked by
    // the WriteFile step itself).
    b.dependOnDirectoryContents(b.path("web"));
    scan: {
        const rel = "web/dist-viewer";
        var dir = b.root.openDir(io, rel, .{ .iterate = true }) catch break :scan;
        b.dependOnDirectoryContents(b.path(rel));
        defer dir.close(io);
        var walker = dir.walk(a) catch break :scan;
        defer walker.deinit();
        while (walker.next(io) catch break :scan) |entry| {
            if (entry.kind == .directory) {
                b.dependOnDirectoryContents(b.path(b.pathJoin(&.{ rel, entry.path })));
                continue;
            }
            if (entry.kind != .file) continue;
            // URL + embed paths always use forward slashes (the walker hands
            // back platform separators on Windows).
            const sub = a.dupe(u8, entry.path) catch @panic("OOM");
            std.mem.replaceScalar(u8, sub, '\\', '/');
            const src = b.pathJoin(&.{ rel, sub });
            _ = wf.addCopyFile(b.path(src), sub);
            code.print(a, "    .{{ .path = \"/{s}\", .bytes = @embedFile(\"{s}\") }},\n", .{ sub, sub }) catch @panic("OOM");
        }
    }
    code.appendSlice(a, "};\n") catch @panic("OOM");
    return wf.add("viewer_assets.zig", code.items);
}
