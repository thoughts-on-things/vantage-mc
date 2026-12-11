<div align="center">

<a href="https://vantage.beacon-mc.io">
  <img src="./docs/readme/hero.webp" width="100%" alt="Vantage: your Minecraft world, mapped in seconds. Vantage turns a Java save into a 3D map you can explore in any browser. About 4 seconds for a 7,000-chunk world on a desktop, three dimensions in one viewer, about 24× smaller than raw geometry, zero uploads." />
</a>

<br />

[![CI](https://github.com/thoughts-on-things/vantage-mc/actions/workflows/ci.yml/badge.svg)](https://github.com/thoughts-on-things/vantage-mc/actions/workflows/ci.yml)
[![Latest release](https://img.shields.io/github/v/release/thoughts-on-things/vantage-mc?label=release&color=5b9bff)](https://github.com/thoughts-on-things/vantage-mc/releases/latest)
[![npm](https://img.shields.io/npm/v/@thoughts-on-things/vantage-mc?label=npm&color=57d06a)](https://www.npmjs.com/package/@thoughts-on-things/vantage-mc)
[![License: MIT](https://img.shields.io/badge/license-MIT-64789c.svg)](./LICENSE)

**[Live demo](https://vantage.beacon-mc.io/?world=demo)** ·
**[Download](https://vantage.beacon-mc.io/#desktop)** ·
[Quick start](#quick-start) ·
[Multiplayer](#multiplayer) ·
[Web viewer](./web/README.md) ·
[Website](https://vantage.beacon-mc.io)

</div>

<br />

<a href="https://vantage.beacon-mc.io/?world=demo">
  <img src="./docs/readme/demo.webp" width="100%" alt="A coastline in the demo world, rendered in 3D by Vantage. Click to open the live demo." />
</a>

<p align="center"><sub>This is the demo world. Click it to explore it live.</sub></p>

## Choose your path

| I want to… | Start here |
| --- | --- |
| **Map worlds on my computer** | [Download Vantage Desktop](https://vantage.beacon-mc.io/#desktop) for Windows, macOS or Linux |
| **Explore a multiplayer server's map** | Vantage Desktop → **Servers** → the address your admin gave you ([details](./docs/server.md#connecting-from-vantage-desktop)) |
| **Render or host maps from the command line** | [Grab the CLI](https://downloads.thoughtsonthingsllc.com/#vantage), then follow the [quick start](#quick-start) |
| **Add the viewer to a web app** | [`@thoughts-on-things/vantage-mc`](https://www.npmjs.com/package/@thoughts-on-things/vantage-mc) · [package guide](./web/README.md) |
| **Run Vantage next to a multiplayer server** | [Server overview](https://vantage.beacon-mc.io/server/) · [integration guide](./docs/server.md) |

## Vantage Desktop

**No command line needed.** Vantage Desktop finds your worlds from Minecraft, Prism, MultiMC, CurseForge, Modrinth, GDLauncher and Beacon. Pick one, and it renders the map (caves included) and opens it. Nothing leaves your machine, and updates install themselves.

| Platform | Get it |
| --- | --- |
| **Windows** 10 & 11 (64-bit) | Signed `.exe` installer · updates itself |
| **macOS** | `.dmg` for Apple silicon and Intel · updates itself |
| **Linux** (x86-64) | `.AppImage` updates itself · `.deb` and `.rpm` update through your package manager |

<p align="center">
  <a href="https://vantage.beacon-mc.io/#desktop"><b>Download for your OS →</b></a>
  &nbsp;·&nbsp;
  <a href="https://downloads.thoughtsonthingsllc.com/#vantage">All downloads</a>
</p>

## Quick start

**1. Get the CLI.** It's one small static binary for Linux, macOS and Windows: no Java, no installer, no dependencies.

```sh
# Linux x86-64. Other platforms: https://downloads.thoughtsonthingsllc.com/#vantage
curl -sL https://downloads.thoughtsonthingsllc.com/vantage/latest/vantage-x86_64-linux.tar.gz | tar xz
sudo install vantage /usr/local/bin/   # or keep it local and run ./vantage
```

Builds are published for `x86_64-linux`, `aarch64-linux`, `x86_64-macos`, `aarch64-macos` and `x86_64-windows` at `https://downloads.thoughtsonthingsllc.com/vantage/latest/vantage-<platform>.tar.gz` (`.zip` on Windows). Each file has a `.sha256` next to it, and every release stays available under its version, e.g. `vantage-0.15.1-x86_64-linux.tar.gz`.

**2. Render your world and open it.**

```sh
vantage extract                                              # textures, from your installed Minecraft
vantage render "$HOME/.minecraft/saves/My World" --out my-map    # every dimension, in seconds
vantage serve my-map --open                                  # opens the map in your browser
```

**3. Share it.** A finished map is just a folder of static files: host it on any web server, S3 bucket or Pages site. `vantage serve` bundles the viewer for you; on your own host, load the map with the [web viewer package](./web/README.md) (or its [`<VantageViewer>`](./web/README.md) React component) pointed at the hosted `manifest.json`.

```text
my-map/
├─ manifest.json
├─ terrain.vtexarr
├─ tiles/
│  └─ t.<x>.<z>.vtile
└─ lowres/
```

<details>
<summary><b>More things to try</b></summary>

<br />

| Goal | Command |
| --- | --- |
| Explore right away, rendering on demand | `vantage live "$HOME/.minecraft/saves/My World" --open` |
| Keep every cave for the cave view | `vantage render "<save>" --caves full` |
| Show live players on the map | `vantage live "~/world" --players-file /run/players.json` |
| Run the multiplayer sidecar ([guide](./docs/server.md)) | `vantage server /srv/minecraft/world` |
| See every flag | `vantage --help` |

Vantage finds an installed Minecraft client jar automatically when extracting assets, renders every discovered dimension by default, and **never writes to the source world**.

</details>

## Why Vantage

| | |
| --- | --- |
| **Fast** | A whole world renders in seconds, so re-rendering is cheap. |
| **The whole world, any zoom** | Zoom out until everything you have explored fits on one screen. There is no fog wall. |
| **Smooth in the browser** | Tiles decode on the GPU, so panning stays smooth even at 16 million triangles. |
| **A map is a folder** | The output is static files. Host it on any web server, S3 bucket or Pages site. |
| **Every view is a link** | The camera position lives in the URL. Copy it and the other person sees exactly what you see. |
| **Nether and End too** | All three dimensions in one viewer. The Nether renders with its roof taken off. |
| **Biomes, light and flight** | Press <kbd>B</kbd> for the biome layer, change the time of day, or fly through the world with WASD. |
| **Private** | Everything runs on your machine. Your save is never uploaded or modified. |
| **Vanilla worlds** | Works on plain Java Edition saves, in vanilla Anvil or the smaller Linear format (Pumpkin, LinearPaper, Leaf). No mods or gameplay plugins. |

<div align="center">
  <img src="./docs/render-biomes.jpg" width="100%" alt="The biome layer: terrain painted by biome, with a clickable legend listing each biome's share of the world" />
  <br />
  <sub>The biome layer. Click a legend row to highlight it, or hover the map to identify one.</sub>
</div>

## The numbers

<img src="./docs/readme/benchmark.webp" width="100%" alt="Benchmark, Vantage 0.15.4 vs BlueMap 5.29. Full render, start to finish: 8.8 seconds vs 5.4 to 6.0 minutes. Peak memory: about 465 MiB vs about 800 MiB. Map size on disk: 68 MB vs 343 MB." />

<details>
<summary><b>Full comparison and method</b></summary>

| | **Vantage 0.15.4** | BlueMap 5.29 CLI |
| --- | --- | --- |
| Full render, start to finish | **8.8 s** (at least 7× faster) | 5.4–6.0 min |
| Peak memory | **~465 MiB** (~40% less) | ~800 MiB |
| Map size on disk | **68 MB** (2.8–5× smaller) | 343 MB |
| Runtime | **one native binary**, no Java | Java 25 JVM |
| Hosting | static files | static files or bundled server |

<sub>Measured with Vantage 0.15.4 and BlueMap 5.29 on a 4-core cloud VM: a generated 7,225-chunk world, all three dimensions, 4 render threads each, default settings, assets cached, output wiped between runs. Generated worlds favor Vantage more than played ones: on a real 7,225-chunk save (16-thread desktop, BlueMap 5.22, <code>java -Xmx4g -jar bluemap-5.22-cli.jar -r</code>) the gap was 7× faster and 2.8× smaller. BlueMap is excellent software. Method and scripts are in <a href="./docs/benchmarks/README.md">docs/benchmarks</a>; the race replay of the real save is on the <a href="https://vantage.beacon-mc.io/#numbers">website</a>.</sub>

</details>

## Cave view

**Look inside your world.** Slice the map at any height to see the caves, ores and mineshafts underneath. Press <kbd>C</kbd> in the [live demo](https://vantage.beacon-mc.io/?world=demo) to try it.

<img src="./docs/readme/cave-view.webp" width="100%" alt="The cave view's depth slice peeling a Minecraft world open to reveal the caves underneath" />

- **One extra flag:** `vantage render <save> --caves full`. It costs disk space, not render time. The desktop app always keeps caves.
- Solid rock draws as a dark grid, so the caves stand out.
- The slice height is part of the URL, so you can share what you find.

## Live players

**See who's online.** Players appear as their actual models, walking around the map as they play.

<img src="./docs/readme/players.jpg" width="100%" alt="The Vantage map with five players on it: a roster panel on the left, and one player followed by the camera with a highlighted name tag" />

<p align="center"><sub>Click a name to fly there. Pin someone and the camera follows them.</sub></p>

- **No plugin required.** Your server writes a small JSON file and Vantage draws it. If you run BlueMap, point Vantage at the `live/players.json` BlueMap already writes.
- With no integration at all, Vantage reads last-known positions from the save and shows them faded, with when each player was last seen.
- Tiles near players render first, so the map is ready where people are.
- Skins are generated from each player's ID by default, so no outside skin service sees who is online.

Details in [docs/players.md](./docs/players.md).

## Multiplayer

<img src="./docs/readme/multiplayer.webp" width="100%" alt="How a server map is served: the server world (region files on disk) to Vantage (renders tiles as players look) to your site or launcher (checks who is allowed in)." />

**Put your server's map online.** `vantage server` runs next to a Java server and keeps a live map of its world. It only reads the save, and your existing login decides who can see it. Native launchers, web apps and reverse proxies all use the same few GET endpoints. Players connect from Vantage Desktop's **Servers** screen, with no save file and no local render.

**[Server overview](https://vantage.beacon-mc.io/server/)** · [Integration guide](./docs/server.md) · [Protocol (OpenAPI)](./docs/server-openapi.json)

## Documentation

| Topic | Where |
| --- | --- |
| **Product site and live demo** | [vantage.beacon-mc.io](https://vantage.beacon-mc.io) |
| **Web viewer package** | [web/README.md](./web/README.md) |
| **Multiplayer serving** | [docs/server.md](./docs/server.md) |
| **Live player positions** | [docs/players.md](./docs/players.md) |
| **Streaming design** | [docs/streaming.md](./docs/streaming.md) |
| **Performance roadmap** | [docs/performance-roadmap.md](./docs/performance-roadmap.md) |
| **Development setup and repo layout** | [CONTRIBUTING.md](./CONTRIBUTING.md) |
| **Changelog** | [CHANGELOG.md](./CHANGELOG.md) |

## Community

Found a bug or have an idea? [Issues](https://github.com/thoughts-on-things/vantage-mc/issues) and [discussions](https://github.com/thoughts-on-things/vantage-mc/discussions) are the fastest way to reach us. Contributions are welcome; start with [CONTRIBUTING.md](./CONTRIBUTING.md).

<br />

<div align="center">
<sub>
Vantage is part of <a href="https://beacon-mc.io">Beacon</a>, the home for self-hosted Minecraft, by <a href="https://thoughtsonthingsllc.com">Thoughts on Things</a>, an independent software studio.<br />
<a href="./LICENSE">MIT licensed</a>. Not an official Minecraft product. Not approved by or associated with Mojang or Microsoft.
</sub>
</div>
