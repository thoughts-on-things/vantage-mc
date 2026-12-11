# Contributing to Vantage

Thanks for your interest! Vantage is young and moving fast — issues, bug
reports, and PRs are all welcome.

## Repo layout

| Path | What it is |
| --- | --- |
| `src/` | The native generator (Zig): region/NBT parsing, model resolver, mesher, tile encoder |
| `web/` | The `@thoughts-on-things/vantage-mc` npm package (tile decoder, three.js renderer, React components) and its demo app |
| `desktop/` | Tauri 2 app for Windows, macOS, and Linux: React/Vite frontend, Rust host, and bundled Zig sidecar |
| `vendor/` | Vendored C libraries (libdeflate, zstd, stb_image) — don't edit, update wholesale |

## Dev setup

You need [Zig](https://ziglang.org) **0.17.1** (the version is pinned —
pre-1.0 Zig breaks between releases) and **Node 22.18+**. The
[`Justfile`](./Justfile) ([`just`](https://just.systems)) wraps the loop:

```sh
just build         # zig build → zig-out/bin/vantage
just test          # zig build test
just fmt           # zig fmt .
just ci            # everything CI runs: fmt-check + test + build
just web-install   # npm install for web/
```

There are no system library dependencies — the C decompressors are vendored —
so `zig build` works out of the box on macOS, Linux, and Windows.

For the desktop studio, the same task runner owns the complete loop:

```sh
just desktop       # native Tauri app + Zig sidecar, with automatic bootstrap
just desktop-ui    # fast browser-only React/CSS loop
just site          # marketing site + linked viewer
just doctor        # actionable prerequisite diagnostics
just verify        # Zig + renderer + desktop + Rust checks
just package       # this OS's production installers
```

To develop or verify the multiplayer server-to-viewer path, use the supervised
root command instead of manually coordinating terminals and credentials:

```sh
just server-dev                              # bundled world + authenticated viewer
just server-dev "/path/to/server/world"      # exercise a real Java server save
just server-smoke                            # auth/CORS/manifest/lazy-bake preflight
```

`just server-dev-help` lists port, cache, scan, browser, and build
overrides. The command installs missing viewer dependencies, prefixes both
services' logs, and owns their shutdown.

To render something you need assets extracted from a Minecraft client jar
(`just extract <client.jar>`, any 1.18+ version) and a world save. See the
[README](./README.md#quick-start).

When validating a newly released Minecraft version, run
`just audit-special <client.jar>`. The compatibility audit recursively resolves
block-model parents and fails if a new zero-element model family is not
explicitly supported or classified as intentionally geometry-free. Passing the
audit proves coverage classification, not exact vanilla UVs, animation, text,
patterns, or NBT-driven appearance.

### A world with every dimension

Most saves lying around are overworld-only: the nether and the end have no
region files until a player actually goes there, so there is usually nothing to
develop dimension rendering against. This writes a synthetic one — real Anvil
region files, no Mojang world data:

```sh
node scripts/make-fixture-world.mjs --out .vantage-dev/fixture --chunks 12
zig-out/bin/vantage render .vantage-dev/fixture --out web/public
```

The nether has a bedrock roof and floor, 3D-noise caverns, a lava sea, ceiling
glowstone, biome patches and a nether-brick bridge; the end has a lens-shaped
main island with obsidian spires, outer islands and chorus plants over the
void. It is deterministic (same flags, same bytes), so it is a fair thing to
measure against. `--chunks 32` gives a bigger one that exercises the LOD
pyramid and is a reasonable performance test.

To test the Linear region format, convert it (v1 by default; `--version 2
--grid N` for Pumpkin's bucketed v2). The Linear copy renders the same map as
the Anvil one. The files still differ, because Linear worlds bake tiles in
region-grouped order, which numbers biomes and texture layers differently.

```sh
node scripts/mca-to-linear.mjs .vantage-dev/fixture .vantage-dev/fixture-linear
zig-out/bin/vantage render .vantage-dev/fixture-linear --out web/public
```

### Web package

```sh
cd web
npm run dev        # Vite dev server at http://127.0.0.1:8753 (serves public/)
npm run typecheck  # tsc --noEmit
npm test           # vitest
npm run build      # tsdown → dist/
```

`just render "<save>"` bakes tiles into `web/public/`, then `npm run dev`
serves the demo viewer over them.

## Before you open a PR

- `just verify` passes (version sync, Zig formatting/tests, renderer + site builds, desktop frontend, Rustfmt, and strict Clippy).
- `just ci` remains the fast Zig-only check when a change cannot affect the web or desktop workspaces.
- For web changes: `npm ci && npm run ci && npm run build:demo` in `web/`.
- New behavior comes with a test where practical — decoder/format changes in
  particular (there are inline `test` blocks in the Zig sources and vitest
  suites in `web/test/`).
- Changes to the tile format must stay versioned: bump the magic (`VTL*`,
  `VLR*`) or manifest `format` rather than silently changing the layout, and
  keep the decoder able to read every version the generator ever emitted.
- Keep PRs focused; separate refactors from behavior changes.

### Commits and releases

Use [Conventional Commits](https://www.conventionalcommits.org/) for changes
that should appear in a release: `feat:` creates a minor release and `fix:` or
`perf:` creates a patch release. Add `!` (for example, `feat!:`) and a
`BREAKING CHANGE:` footer for a major release.

Release Please maintains the release PR and changelog from commits merged to
`main`. Merging that PR creates the tag and GitHub release, cross-compiles the
five CLI archives, builds the desktop installers for Windows (MSI + NSIS),
macOS (Apple silicon and Intel `.dmg`), and Linux (AppImage, deb, rpm) along
with the signed `latest.json` auto-update feed, and publishes
`@thoughts-on-things/vantage-mc` to npm with provenance. Once every file is on
the GitHub release, the **Publish to downloads site** job copies them to
[downloads.thoughtsonthingsllc.com/vantage/](https://downloads.thoughtsonthingsllc.com/#vantage)
(the `downloads` R2 bucket), refreshes the version-free copies under
`vantage/latest/`, and writes the `vantage/latest.json` update feed the desktop
app polls. A failed publish job can be retried safely; uploads are
overwrite-safe and npm publishing first checks whether that exact version
already exists. To republish an existing release, run the Release workflow by
hand with `publish_tag` set (for example `v0.15.1`).

Publishing to the downloads site needs a Cloudflare API token with *Workers R2
Storage: Edit* on the account, stored as the `CLOUDFLARE_API_TOKEN` repository
secret (`gh secret set CLOUDFLARE_API_TOKEN --repo thoughts-on-things/vantage-mc`).
If the token can't read account memberships, also set the `CLOUDFLARE_ACCOUNT_ID`
repository variable.

Maintainers must configure the npm package's trusted publisher once with
organization `thoughts-on-things`, repository `vantage-mc`, workflow
`release.yml`, and environment left blank. The workflow uses OIDC and does not
need an `NPM_TOKEN` secret.

## Performance matters here

Performance is the project's #1 goal. For changes on the hot paths (parsing,
meshing, encoding, the viewer's frame loop): include before/after numbers in
the PR (the generator prints per-stage timings; the viewer has an FPS/frame
panel), avoid per-block allocations in inner loops (arena-per-region is the
pattern), and prefer data-oriented layouts.

## Reporting bugs

A great world-rendering bug report includes: the Minecraft version, the
generator command and its output, and — if you can — a small region file or
coordinates that reproduce it. Screenshots of wrong-vs-expected rendering help
a lot.
