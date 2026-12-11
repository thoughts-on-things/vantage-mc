#!/usr/bin/env node
// Convert a save's Anvil region files (.mca) to the Linear format (.linear),
// so Vantage's Linear reader can be tested and benchmarked against the same
// world in both formats (a render of each must be byte-identical).
//
//   node scripts/mca-to-linear.mjs <save-or-region-dir> <out-dir> [--version 1|2] [--grid N] [--level N]
//
// Every `region` directory under the input (all dimensions) is mirrored into
// <out-dir>, with level.dat and other files copied as-is. v1 is LinearPaper's
// format (one zstd frame per region); v2 is Pumpkin's (an N×N grid of
// separately compressed buckets, default 2). See src/linear.zig for the byte
// layouts. Dependency-free: zstd comes from node:zlib (Node 22.15+).

import { zstdCompressSync, inflateSync, gunzipSync, constants } from 'node:zlib';
import { mkdirSync, readFileSync, readdirSync, statSync, writeFileSync, copyFileSync } from 'node:fs';
import { join, relative, resolve, sep } from 'node:path';

const SIGNATURE = Buffer.from('c3ff13183cca9d9a', 'hex');
const SECTOR = 4096;

function parseArgs(argv) {
  const opts = { version: 1, grid: 2, level: 6, positional: [] };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === '--version') opts.version = Number(argv[++i]);
    else if (a === '--grid') opts.grid = Number(argv[++i]);
    else if (a === '--level') opts.level = Number(argv[++i]);
    else opts.positional.push(a);
  }
  if (opts.positional.length !== 2 || ![1, 2].includes(opts.version) || ![1, 2, 4, 8, 16, 32].includes(opts.grid)) {
    console.error('usage: mca-to-linear.mjs <save-or-region-dir> <out-dir> [--version 1|2] [--grid 1|2|4|8|16|32] [--level N]');
    process.exit(2);
  }
  return opts;
}

/** Read every chunk of an Anvil file: index -> { nbt, timestamp }. */
function readAnvil(bytes) {
  const chunks = new Map();
  if (bytes.length < 2 * SECTOR) return chunks;
  for (let i = 0; i < 1024; i++) {
    const off = bytes.readUIntBE(i * 4, 3);
    const count = bytes[i * 4 + 3];
    if (off === 0 && count === 0) continue;
    const start = off * SECTOR;
    const len = bytes.readUInt32BE(start);
    if (len === 0) continue;
    const type = bytes[start + 4];
    const data = bytes.subarray(start + 5, start + 4 + len);
    let nbt;
    if (type === 1) nbt = gunzipSync(data);
    else if (type === 2) nbt = inflateSync(data);
    else if (type === 3) nbt = Buffer.from(data);
    else throw new Error(`chunk ${i}: unsupported compression type ${type}`);
    chunks.set(i, { nbt, timestamp: bytes.readUInt32BE(SECTOR + i * 4) });
  }
  return chunks;
}

const zstd = (buf, level) =>
  zstdCompressSync(buf, {
    params: { [constants.ZSTD_c_compressionLevel]: level, [constants.ZSTD_c_checksumFlag]: 1 },
  });

function u8(v) {
  return Buffer.from([v & 0xff]);
}
function u16(v) {
  const b = Buffer.alloc(2);
  b.writeUInt16BE(v);
  return b;
}
function u32(v) {
  const b = Buffer.alloc(4);
  b.writeUInt32BE(v);
  return b;
}
function u64(v) {
  const b = Buffer.alloc(8);
  b.writeBigUInt64BE(BigInt(v));
  return b;
}
function i32(v) {
  const b = Buffer.alloc(4);
  b.writeInt32BE(v);
  return b;
}

function newest(chunks) {
  let t = 0;
  for (const c of chunks.values()) t = Math.max(t, c.timestamp);
  return t;
}

function writeV1(chunks, level) {
  const parts = [];
  for (let i = 0; i < 1024; i++) {
    const c = chunks.get(i);
    parts.push(u32(c ? c.nbt.length : 0), u32(c ? c.timestamp : 0));
  }
  for (let i = 0; i < 1024; i++) if (chunks.has(i)) parts.push(chunks.get(i).nbt);
  const frame = zstd(Buffer.concat(parts), level);
  return Buffer.concat([
    SIGNATURE,
    u8(1),
    u64(newest(chunks)),
    u8(level),
    u16(chunks.size),
    u32(frame.length),
    u64(0),
    frame,
    SIGNATURE,
  ]);
}

// xxhash64 (seed 0) of each v2 bucket. node:crypto has no xxhash, so this is
// the reference algorithm over BigInt — slow, but fixtures are small.
const P1 = 0x9e3779b185ebca87n;
const P2 = 0xc2b2ae3d27d4eb4fn;
const P3 = 0x165667b19e3779f9n;
const P4 = 0x85ebca77c2b2ae63n;
const P5 = 0x27d4eb2f165667c5n;
const M = (1n << 64n) - 1n;
const rotl = (x, r) => ((x << BigInt(r)) | (x >> BigInt(64 - r))) & M;
const round = (acc, lane) => (rotl((acc + lane * P2) & M, 31) * P1) & M;
const merge = (acc, v) => ((((acc ^ round(0n, v)) * P1) & M) + P4) & M;

function xxh64(buf) {
  const n = buf.length;
  let p = 0;
  let h;
  if (n >= 32) {
    let v1 = (P1 + P2) & M;
    let v2 = P2;
    let v3 = 0n;
    let v4 = (0n - P1) & M;
    while (p + 32 <= n) {
      v1 = round(v1, buf.readBigUInt64LE(p));
      v2 = round(v2, buf.readBigUInt64LE(p + 8));
      v3 = round(v3, buf.readBigUInt64LE(p + 16));
      v4 = round(v4, buf.readBigUInt64LE(p + 24));
      p += 32;
    }
    h = (rotl(v1, 1) + rotl(v2, 7) + rotl(v3, 12) + rotl(v4, 18)) & M;
    h = merge(merge(merge(merge(h, v1), v2), v3), v4);
  } else {
    h = P5;
  }
  h = (h + BigInt(n)) & M;
  while (p + 8 <= n) {
    h = (((rotl(h ^ round(0n, buf.readBigUInt64LE(p)), 27) * P1) & M) + P4) & M;
    p += 8;
  }
  if (p + 4 <= n) {
    h = (((rotl(h ^ ((BigInt(buf.readUInt32LE(p)) * P1) & M), 23) * P2) & M) + P3) & M;
    p += 4;
  }
  while (p < n) {
    h = (rotl(h ^ ((BigInt(buf[p]) * P5) & M), 11) * P1) & M;
    p += 1;
  }
  h ^= h >> 33n;
  h = (h * P2) & M;
  h ^= h >> 29n;
  h = (h * P3) & M;
  h ^= h >> 32n;
  return h;
}

function writeV2(chunks, grid, level, rx, rz) {
  const stride = 32 / grid;
  const buckets = [];
  for (let b = 0; b < grid * grid; b++) {
    const parts = [];
    for (let local = 0; local < stride * stride; local++) {
      const x = (b % grid) * stride + (local % stride);
      const z = Math.floor(b / grid) * stride + Math.floor(local / stride);
      const c = chunks.get(z * 32 + x);
      parts.push(u32(c ? c.nbt.length : 0), u64(c ? c.timestamp : 0));
      if (c) parts.push(c.nbt);
    }
    // Like Pumpkin, compress every bucket, even an empty one.
    buckets.push(zstd(Buffer.concat(parts), level));
  }
  const bitmap = Buffer.alloc(128);
  for (const i of chunks.keys()) bitmap[i >> 3] |= 1 << (i & 7);
  const table = buckets.map((d) => Buffer.concat([u32(d.length), u8(level), u64(xxh64(d))]));
  return Buffer.concat([
    SIGNATURE,
    u8(2),
    u64(newest(chunks)),
    u8(grid),
    i32(rx),
    i32(rz),
    bitmap,
    u8(0), // empty feature dictionary
    ...table,
    ...buckets,
    SIGNATURE,
  ]);
}

function convertTree(src, dst, opts, stats) {
  mkdirSync(dst, { recursive: true });
  for (const entry of readdirSync(src, { withFileTypes: true })) {
    const from = join(src, entry.name);
    if (entry.isDirectory()) {
      convertTree(from, join(dst, entry.name), opts, stats);
      continue;
    }
    const m = /^r\.(-?\d+)\.(-?\d+)\.mca$/.exec(entry.name);
    if (!m) {
      copyFileSync(from, join(dst, entry.name));
      continue;
    }
    const anvil = readFileSync(from);
    const chunks = readAnvil(anvil);
    const out =
      opts.version === 1 ? writeV1(chunks, opts.level) : writeV2(chunks, opts.grid, opts.level, Number(m[1]), Number(m[2]));
    writeFileSync(join(dst, `r.${m[1]}.${m[2]}.linear`), out);
    stats.files++;
    stats.anvil += anvil.length;
    stats.linear += out.length;
  }
}

// Self-test the xxhash port against the reference empty-input digest.
if (xxh64(Buffer.alloc(0)) !== 0xef46db3751d8e999n) throw new Error('xxh64 self-test failed');

const opts = parseArgs(process.argv.slice(2));
const [src, dst] = opts.positional;
if (!statSync(src).isDirectory()) throw new Error(`${src} is not a directory`);
// Output inside the input would be walked (and copied into itself) forever.
const absSrc = resolve(src);
const absDst = resolve(dst);
if (absDst === absSrc || absDst.startsWith(absSrc + sep)) {
  console.error(`out-dir must not be inside the input (${src})`);
  process.exit(2);
}
const stats = { files: 0, anvil: 0, linear: 0 };
convertTree(src, dst, opts, stats);
const mib = (n) => (n / 1048576).toFixed(1);
console.log(
  `converted ${stats.files} region files to Linear v${opts.version}${opts.version === 2 ? ` (grid ${opts.grid})` : ''}: ` +
    `${mib(stats.anvil)} MiB -> ${mib(stats.linear)} MiB in ${relative(process.cwd(), dst) || dst}`,
);
