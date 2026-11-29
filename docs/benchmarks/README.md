# Vantage 0.15.4 vs BlueMap 5.29: render benchmark (2026-11-29)

## Results

Medians and ranges over interleaved runs. The output folder was wiped before every run; asset and resource caches were kept.

| | Vantage 0.15.4 | BlueMap 5.29 CLI |
|---|---|---|
| Full render, all 3 dimensions | **8.8 s** (8.6–8.8, 3 runs) | **5.4–6.0 min** (322 s, 362 s; 2 runs) |
| Peak memory (max RSS) | **~465 MiB** (462–470) | **~790–815 MiB** with `-Xmx4g`; 834 MiB with `-Xmx1g` (and slower: 421 s) |
| Map size on disk | **68 MB** | 343 MB |

Speed: about 37–42× faster on this world. Memory: about 40% less peak memory. Size: about 5× smaller.

## Setup

- Hardware: cloud VM, 4 vCPU Intel Xeon @ 2.1 GHz, 15 GiB RAM, Ubuntu 24.04.
- World: `node scripts/make-fixture-world.mjs --out world85 --chunks 85` (85×85 = 7,225 chunks per dimension: overworld, nether and end; the end has 3,599 populated chunks). The world is generated, not a played save.
- Assets: real Minecraft 26.3 client assets and data (misode/mcmeta `26.3-assets` and `26.3-data`), the same files for both tools.
- Vantage: `vantage render world85 --out vmap --threads 4` (ReleaseFast build of v0.15.4, assets in `~/.cache/vantage/assets/26.3`).
- BlueMap: `java -Xmx4g -jar bluemap-5.29-cli.jar -r` on OpenJDK 25.0.5, default `core.conf` and map configs except: `render-thread-count: 4`, `accept-download: true`, `metrics: false`, map `world:` paths, and `ignore-missing-light-data: true`.
- Timing and memory: GNU `/usr/bin/time -f "%e %M"`, measuring the whole process start to finish (for BlueMap that includes JVM startup).
- Script: [run.sh](run.sh).

## Caveats (read before quoting)

- **The ratio is not representative of real worlds.** The generated world has no stored light data, so BlueMap needs `ignore-missing-light-data: true` (Vantage computes its own lighting). Its terrain is also simpler than a played world. On a real 7,225-chunk save, a 16-thread Windows desktop, BlueMap 5.22, the gap was 7× (3.8 s vs 28.3 s) and 2.8× on disk. Expect real worlds to fall nearer 7× than 40×.
- Peak memory is a fairer comparison than time. Lowering BlueMap's heap to 1 GiB didn't lower its RSS; most of it is outside the Java heap.
- BlueMap can't reach Mojang from the sandbox, so its piston-meta URL was patched to a local server holding a manifest and a client jar built from the same 26.3 assets ([patchcp.py](patchcp.py)). This changes only where the jar is downloaded from, not how BlueMap renders.
- VM timing noise is about ±10%.
