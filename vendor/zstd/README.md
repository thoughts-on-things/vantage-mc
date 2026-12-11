# zstd

The decompression-only subset of [zstd](https://github.com/facebook/zstd)
v1.6.0 (`lib/common`, `lib/decompress`, `lib/zstd.h`, `lib/zstd_errors.h`),
unmodified, under its BSD license (`LICENSE`). Vantage uses it to read Linear
region files. Update wholesale from a release tag; `build.zig` lists the
compiled files.
