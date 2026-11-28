//! Meshers: culled cubes, textured block models, and greedy plane-merging.
//!
//! The baseline pass emits, for every solid cell, each of its 6 faces only when
//! the neighbor in that direction is non-solid — hiding interior faces, the most
//! important thing any Minecraft mesher does. Output is indexed (4 verts +
//! 6 indices per quad).
//!
//! Faces carry flat per-face normals (for lighting) and the cell's flat color.

const std = @import("std");
const grid = @import("grid.zig");
const blocks = @import("blocks.zig");
const model = @import("model.zig");
const texture = @import("texture.zig");
const biome = @import("biome.zig");
const lighting = @import("light.zig");

pub const Mesh = struct {
    positions: std.ArrayList(f32) = .empty, // 3 per vertex (world coords)
    colors: std.ArrayList(u8) = .empty, // 4 per vertex (RGBA)
    normals: std.ArrayList(i8) = .empty, // 4 per vertex (xyz + pad)
    indices: std.ArrayList(u32) = .empty,
    vertex_count: u32 = 0,

    pub fn quadCount(self: Mesh) u32 {
        return self.vertex_count / 4;
    }
    pub fn triangleCount(self: Mesh) usize {
        return self.indices.items.len / 3;
    }
};

const Face = struct {
    /// Neighbor offset to test for culling.
    d: [3]i8,
    /// Outward normal.
    n: [3]i8,
    /// Four CCW corners (offsets within the unit cube) viewed from outside.
    corners: [4][3]u8,
};

// Corner offsets chosen so triangles (0,1,2) and (0,2,3) wind CCW outward.
const faces = [6]Face{
    .{ .d = .{ 1, 0, 0 }, .n = .{ 1, 0, 0 }, .corners = .{ .{ 1, 0, 1 }, .{ 1, 0, 0 }, .{ 1, 1, 0 }, .{ 1, 1, 1 } } }, // +X
    .{ .d = .{ -1, 0, 0 }, .n = .{ -1, 0, 0 }, .corners = .{ .{ 0, 0, 0 }, .{ 0, 0, 1 }, .{ 0, 1, 1 }, .{ 0, 1, 0 } } }, // -X
    .{ .d = .{ 0, 1, 0 }, .n = .{ 0, 1, 0 }, .corners = .{ .{ 0, 1, 0 }, .{ 0, 1, 1 }, .{ 1, 1, 1 }, .{ 1, 1, 0 } } }, // +Y
    .{ .d = .{ 0, -1, 0 }, .n = .{ 0, -1, 0 }, .corners = .{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 1, 0, 1 }, .{ 0, 0, 1 } } }, // -Y
    .{ .d = .{ 0, 0, 1 }, .n = .{ 0, 0, 1 }, .corners = .{ .{ 0, 0, 1 }, .{ 1, 0, 1 }, .{ 1, 1, 1 }, .{ 0, 1, 1 } } }, // +Z
    .{ .d = .{ 0, 0, -1 }, .n = .{ 0, 0, -1 }, .corners = .{ .{ 1, 0, 0 }, .{ 0, 0, 0 }, .{ 0, 1, 0 }, .{ 1, 1, 0 } } }, // -Z
};

pub fn build(arena: std.mem.Allocator, g: grid.Grid) !Mesh {
    var mesh: Mesh = .{};
    if (g.ids.len == 0) return mesh;

    var y: usize = 0;
    while (y < g.sy) : (y += 1) {
        var z: usize = 0;
        while (z < g.sz) : (z += 1) {
            var x: usize = 0;
            while (x < g.sx) : (x += 1) {
                const id = g.ids[g.index(x, y, z)];
                if (id == grid.AIR) continue;
                const color = blocks.lookup(g.nameOf(id)).color;
                const wx: f32 = @floatFromInt(@as(i64, g.min_x) + @as(i64, @intCast(x)));
                const wy: f32 = @floatFromInt(@as(i64, g.min_y) + @as(i64, @intCast(y)));
                const wz: f32 = @floatFromInt(@as(i64, g.min_z) + @as(i64, @intCast(z)));
                for (faces) |f| {
                    const nb = g.at(
                        @as(isize, @intCast(x)) + f.d[0],
                        @as(isize, @intCast(y)) + f.d[1],
                        @as(isize, @intCast(z)) + f.d[2],
                    );
                    if (nb != grid.AIR) continue; // interior face, cull
                    try emitQuad(arena, &mesh, wx, wy, wz, f, color);
                }
            }
        }
    }
    return mesh;
}

fn emitQuad(
    arena: std.mem.Allocator,
    mesh: *Mesh,
    wx: f32,
    wy: f32,
    wz: f32,
    f: Face,
    color: [3]u8,
) !void {
    const base = mesh.vertex_count;
    for (f.corners) |c| {
        try mesh.positions.appendSlice(arena, &.{
            wx + @as(f32, @floatFromInt(c[0])),
            wy + @as(f32, @floatFromInt(c[1])),
            wz + @as(f32, @floatFromInt(c[2])),
        });
        try mesh.colors.appendSlice(arena, &.{ color[0], color[1], color[2], 255 });
        try mesh.normals.appendSlice(arena, &.{ f.n[0], f.n[1], f.n[2], 0 });
    }
    try mesh.indices.appendSlice(arena, &.{
        base + 0, base + 1, base + 2,
        base + 0, base + 2, base + 3,
    });
    mesh.vertex_count += 4;
}

// ---------------------------------------------------------------------------
// Textured mesher: emits geometry from resolved block models with UVs,
// a texture-array layer per face, and a per-vertex tint multiply.
// ---------------------------------------------------------------------------

pub const Mesh2 = struct {
    positions: std.ArrayList(f32) = .empty, // 3/vert (world coords)
    normals: std.ArrayList(i8) = .empty, // 4/vert (xyz + pad)
    uv: std.ArrayList(f32) = .empty, // 2/vert
    layer: std.ArrayList(f32) = .empty, // 1/vert (texture-array layer)
    color: std.ArrayList(u8) = .empty, // 4/vert (tint multiply RGBA)
    biome: std.ArrayList(f32) = .empty, // 1/vert (grid biome id, for the biome layer)
    /// Lightmap-atlas UVs in half-texel units, 2 per vertex — present ONLY for
    /// the greedy (atlas-lit) vertex tail, so its length is
    /// `2 * (vertex_count - lm_start)`. Empty in flat-light mode and for fluids.
    lmuv: std.ArrayList(u16) = .empty,
    /// One flag per QUAD (`vertex_count / 4` entries): the quad is cave-dark —
    /// every cell it faces gets no sky light and holds no water, so it cannot
    /// be seen from anywhere the sky reaches. Bake-time metadata only; it
    /// drives the cave partition (see `partitionCaveTail`) and is not shipped
    /// per quad.
    cave: std.ArrayList(bool) = .empty,
    vertex_count: u32 = 0,

    // No index list: every emitter writes strict quads (4 verts, two CCW
    // triangles `[b,b+1,b+2, b,b+2,b+3]`), so indices are pure derivation —
    // serializers that still ship them synthesize the pattern (see tile.zig).

    pub fn triangleCount(self: Mesh2) usize {
        return self.vertex_count / 2; // per quad: 4 verts, 2 triangles
    }
};

/// A tile's baked light+AO atlas: one RGBA8 texel per block corner of every
/// greedy quad (R = sky·17, G = block·17, B = AO, A = 255), shelf-packed. The
/// shader samples it bilinearly, which reproduces per-vertex interpolation
/// exactly per block — and gives big merged quads the true per-block light
/// gradients that a 4-corner quad flattens.
pub const Lightmap = struct { w: u32 = 0, h: u32 = 0, texels: []u8 = &.{} };

/// Per-direction geometry winding (CCW outward, matching the flat mesher) plus
/// the uv-corner selectors that orient the texture upright on each face.
const TexFace = struct {
    dir: model.Dir,
    d: [3]i8, // neighbor offset
    n: [3]i8, // normal
    corners: [4][3]u1, // box-min/max selector per corner (x,y,z)
    uvsel: [4][2]u1, // (u,v) selector per corner: 0 -> uv[0]/uv[1], 1 -> uv[2]/uv[3]
};

const tex_faces = [6]TexFace{
    .{ .dir = .up, .d = .{ 0, 1, 0 }, .n = .{ 0, 1, 0 }, .corners = .{ .{ 0, 1, 0 }, .{ 0, 1, 1 }, .{ 1, 1, 1 }, .{ 1, 1, 0 } }, .uvsel = .{ .{ 0, 0 }, .{ 0, 1 }, .{ 1, 1 }, .{ 1, 0 } } },
    .{ .dir = .down, .d = .{ 0, -1, 0 }, .n = .{ 0, -1, 0 }, .corners = .{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 1, 0, 1 }, .{ 0, 0, 1 } }, .uvsel = .{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } } },
    .{ .dir = .north, .d = .{ 0, 0, -1 }, .n = .{ 0, 0, -1 }, .corners = .{ .{ 1, 0, 0 }, .{ 0, 0, 0 }, .{ 0, 1, 0 }, .{ 1, 1, 0 } }, .uvsel = .{ .{ 0, 1 }, .{ 1, 1 }, .{ 1, 0 }, .{ 0, 0 } } },
    .{ .dir = .south, .d = .{ 0, 0, 1 }, .n = .{ 0, 0, 1 }, .corners = .{ .{ 0, 0, 1 }, .{ 1, 0, 1 }, .{ 1, 1, 1 }, .{ 0, 1, 1 } }, .uvsel = .{ .{ 0, 1 }, .{ 1, 1 }, .{ 1, 0 }, .{ 0, 0 } } },
    .{ .dir = .west, .d = .{ -1, 0, 0 }, .n = .{ -1, 0, 0 }, .corners = .{ .{ 0, 0, 0 }, .{ 0, 0, 1 }, .{ 0, 1, 1 }, .{ 0, 1, 0 } }, .uvsel = .{ .{ 0, 1 }, .{ 1, 1 }, .{ 1, 0 }, .{ 0, 0 } } },
    .{ .dir = .east, .d = .{ 1, 0, 0 }, .n = .{ 1, 0, 0 }, .corners = .{ .{ 1, 0, 1 }, .{ 1, 0, 0 }, .{ 1, 1, 0 }, .{ 1, 1, 1 } }, .uvsel = .{ .{ 0, 1 }, .{ 1, 1 }, .{ 1, 0 }, .{ 0, 0 } } },
};

const BakedVertex = struct { pos: [3]f32, uv: [2]f32, n: [3]i8 };
const BakedFace = struct {
    verts: [4]BakedVertex,
    layer: f32,
    /// Which biome colormap (if any) tints this face; resolved to RGB per block
    /// position at emit time, since the same model bakes once but tints by biome.
    tint: biome.Tint,
    cull: ?model.Dir,
    /// Whether to compute per-vertex ambient occlusion for this face (only full,
    /// cullface-bearing faces — billboards/cross models stay full-bright).
    ao: bool = false,
    /// Eligible for greedy plane-merging: a full unit-square face on a cube
    /// boundary, axis-aligned, full-tile UV, with a cullface, from an occluder
    /// block. Such faces are emitted by the greedy pass (merged into big tiled
    /// quads); everything else (overlays, sub-cube models, cross/plants) stays
    /// per-block. Set by `markGreedy` once the block's occluder-ness is known.
    greedy: bool = false,
    /// Per corner, the three neighbour offsets (side1, side2, corner) sampled in
    /// the face's outward plane for AO. World-space (already rotation-baked).
    ao_off: [4][3][3]i8 = undefined,
};
const Cached = struct {
    faces: []BakedFace,
    occluder: bool,
};

/// Per-vertex AO brightness by occlusion level 0..3 (darkest concave corner ->
/// fully open). Tuned gentle so creases read without crushing the texture.
const AO_LUT = [4]u8{ 130, 178, 218, 255 };

/// A built tile: the opaque terrain mesh plus a separate transparent fluid mesh
/// (water). They are meshed together but drawn in two passes — the fluid mesh
/// blends over the already-drawn opaque one, so the seabed shows through.
/// `lm_start` is the first solid vertex lit by the lightmap atlas (the greedy
/// tail); everything before it carries per-vertex light as always.
pub const Built = struct {
    solid: Mesh2 = .{},
    fluid: Mesh2 = .{},
    lm_start: u32 = 0,
    /// First cave-dark vertex of the solid vertex-lit head `[0, lm_start)` —
    /// the head is partitioned `[surface][cave]` so a viewer can draw the
    /// surface prefix alone when the camera is above ground. `== lm_start`
    /// when the head has no cave tail; the maxInt default means "unset" and
    /// the serializer clamps it into range (hand-built test meshes get an
    /// all-surface section without spelling the fields out).
    solid_cave: u32 = std.math.maxInt(u32),
    /// First cave-dark vertex of the atlas-lit tail `[lm_start, V)`, same idea.
    solid_cave_lm: u32 = std.math.maxInt(u32),
    /// First cave-dark vertex of the fluid section.
    fluid_cave: u32 = std.math.maxInt(u32),
    lightmap: Lightmap = .{},
    light_ms: i64 = 0,
};

/// Baked-light quality. `flat` lights each face by the single cell it faces (hard
/// per-face steps). `smooth` averages the four cells around each vertex (the AO
/// neighbourhood) for soft gradients. Set at bake time (`--light`).
pub const LightQuality = enum { flat, smooth };

/// How a bake finds geometry nobody can ever see.
pub const CaveMode = union(enum) {
    /// Sky light decides (the overworld): faces below this world Y that look
    /// into an unlit, waterless cell are dropped. Null keeps every cave and
    /// enables the viewer's depth slice.
    sky_light: ?i32,
    /// Reachability decides (the nether, the end — nothing there has sky
    /// light): faces looking into a cell that is walled off from outside the
    /// tile window are dropped, at any height. See `light.computeOpen`.
    open_volume,
};

/// Build the textured mesh. `maps` are the biome colormaps and `reg` the
/// data-pack biome registry used to resolve each tinted face's colour from the
/// biome at its block position. Water is split into a transparent `fluid` mesh
/// (see `emitFluid`); everything else goes into the opaque `solid` mesh.
/// `interior`, if given, meshes only that XZ sub-box — the apron cells outside
/// it still feed culling/AO/light/biome-blend reads but emit no geometry.
/// `cave` selects how invisible geometry is found (see `MeshCtx.caveCulled`).
/// `max_threads` caps the internal mesh/greedy parallelism (0 = one thread per
/// core) — pass 1 when the caller already runs tiles in parallel, so N tile
/// workers don't each spawn N mesh threads.
pub fn buildTextured(
    arena: std.mem.Allocator,
    g: grid.Grid,
    resolver: model.Resolver,
    tex: *texture.Builder,
    maps: biome.Colormaps,
    reg: *biome.Registry,
    quality: LightQuality,
    blend_biomes: bool,
    interior: ?grid.Interior,
    cave: CaveMode,
    max_threads: usize,
    progress: ?std.Progress.Node,
) !Built {
    var mesh: Mesh2 = .{}; // opaque terrain
    var fluid: Mesh2 = .{}; // transparent water
    if (g.ids.len == 0) return .{ .solid = mesh, .fluid = fluid };

    const cache = try arena.alloc(?Cached, g.names.len);
    @memset(cache, null);

    // Precompute RGB per (biome, tint-kind) so per-face tinting is a lookup.
    const tint_colors = try buildTintTable(arena, g, maps, reg);
    const nkind = @as(usize, biome.Tint.count);

    // Precompute occluder-ness and fluid-ness per block id (bakes every present
    // type once) so cull/AO tests are a flat array read, not a re-bake. Fluids
    // are never geometry occluders, so the floor under them still meshes and
    // the neighbour sliver above a 14/16 surface still draws. `waterish` also
    // covers waterlogged blocks (seagrass, kelp, waterlogged stairs/…) so the
    // water reads as one continuous body, not a shell around each plant.
    const id_occluder = try arena.alloc(bool, g.names.len);
    const is_water = try arena.alloc(bool, g.names.len); // pure water (no block model)
    const is_lava = try arena.alloc(bool, g.names.len); // pure lava (no block model)
    const waterish = try arena.alloc(bool, g.names.len); // water OR waterlogged
    // Fluid level per id for the surface heights: pure water/lava read their
    // blockstate `level`; waterlogged blocks count as a source (0); the rest -1.
    const fluid_level = try arena.alloc(i16, g.names.len);
    var any_water = false;
    var any_lava = false;
    for (id_occluder, is_water, is_lava, waterish, fluid_level, 0..) |*o, *w, *lv, *wi, *lvl, id| {
        const nm = g.nameOf(@intCast(id));
        w.* = id != 0 and isWater(nm);
        lv.* = id != 0 and isLava(nm);
        wi.* = id != 0 and (w.* or isWaterlogged(nm, g.stateOf(@intCast(id))));
        lvl.* = if (w.* or lv.*) @intCast(parseLevel(g.stateOf(@intCast(id)))) else if (wi.*) 0 else -1;
        o.* = if (id == 0) false else (try getCached(arena, g, resolver, tex, cache, @intCast(id))).occluder;
        if (wi.*) any_water = true;
        if (lv.*) any_lava = true;
    }
    // Fluid texture layers, loaded only when the grid holds that fluid so a dry
    // tile doesn't pull unused animation frames into the shared atlas.
    const water_layers: FluidLayers = if (any_water) .{
        .still = @floatFromInt(tex.layerFor("block/water_still")),
        .flow = @floatFromInt(tex.layerFor("block/water_flow")),
    } else .{};
    const lava_layers: FluidLayers = if (any_lava) .{
        .still = @floatFromInt(tex.layerFor("block/lava_still")),
        .flow = @floatFromInt(tex.layerFor("block/lava_flow")),
    } else .{};

    // Per-id greedy-face table: which cached face (if any) is the greedy face in
    // each of the 6 directions. Built once from the populated cache so the greedy
    // pass can find a cell's mergeable face by a flat lookup.
    const greedy_faces = try arena.alloc([6]i16, g.names.len);
    // A "pure greedy occluder": every face merges in the greedy pass and it holds
    // no fluid, so the per-block pass emits nothing for it. Terrain (stone, dirt,
    // deepslate, …) is nearly all of these — skipping them lets meshRange avoid
    // re-walking the dense solid interior the greedy pass already owns.
    const id_pure_greedy = try arena.alloc(bool, g.names.len);
    for (greedy_faces, id_pure_greedy, 0..) |*gf, *pg, id| {
        gf.* = .{ -1, -1, -1, -1, -1, -1 };
        pg.* = false;
        const c = cache[id] orelse continue;
        var all_greedy = c.faces.len > 0;
        for (c.faces, 0..) |f, fi| {
            if (!f.greedy) {
                all_greedy = false;
                continue;
            }
            if (f.cull) |cd| gf[dirIndex(cd)] = @intCast(fi);
        }
        pg.* = all_greedy and !is_water[id] and !is_lava[id] and !waterish[id];
    }

    // Compute sky + block light and flood-fill it into the grid, so each face can
    // read the light of the cell it faces (see light.zig). Many worlds save no
    // light in their region files, so we derive it ourselves.
    const emission = try arena.alloc(u8, g.names.len);
    for (emission, 0..) |*e, id| e.* = if (id == 0) 0 else lighting.emissionOf(g.nameOf(@intCast(id)));
    // Lava stays opaque to LIGHT (closing the sky column, walling the flood)
    // even though it no longer occludes geometry; its cells still seed their
    // own emission, so the glow spreads outward from the body itself.
    const light_occluder = try arena.alloc(bool, g.names.len);
    for (light_occluder, id_occluder, is_lava) |*lo, o, lv| lo.* = o or lv;
    const t_light0 = std.Io.Timestamp.now(resolver.io, .awake);
    const light_node: ?std.Progress.Node = if (progress) |p| p.start("computing light", 0) else null;
    try lighting.compute(arena, g, light_occluder, emission, waterish);
    // Skyless dimensions replace the "is it lit?" cave test with "can anything
    // reach it?" — one flood over the same occluder table (see CaveMode).
    const open: []const bool = switch (cave) {
        .sky_light => &.{},
        .open_volume => try lighting.computeOpen(arena, g, light_occluder),
    };
    if (light_node) |n| n.end();
    const light_ms = t_light0.durationTo(std.Io.Timestamp.now(resolver.io, .awake)).toMilliseconds();

    // Mesh the geometry. Each cell's work reads only the (immutable) grid and the
    // pre-baked per-id caches, so we split the Y range across threads and append
    // the partials in Y order — byte-identical to a single-threaded pass.
    const mesh_node: ?std.Progress.Node = if (progress) |p| p.start("meshing geometry", 0) else null;
    defer if (mesh_node) |n| n.end();
    var ctx: MeshCtx = .{
        .g = g,
        .cache = cache,
        .id_occluder = id_occluder,
        .is_water = is_water,
        .is_lava = is_lava,
        .waterish = waterish,
        .tint_colors = tint_colors,
        .nkind = nkind,
        .water_layers = water_layers,
        .lava_layers = lava_layers,
        .quality = quality,
        .blend_biomes = blend_biomes,
        .fluid_level = fluid_level,
        .greedy_faces = greedy_faces,
        .id_pure_greedy = id_pure_greedy,
        .interior = interior orelse grid.Interior.full(g),
        .cave_y = switch (cave) {
            .sky_light => |y| y,
            .open_volume => null,
        },
        .open = open,
        .atlas = quality == .smooth,
        .has_water = any_water,
        .has_lava = any_lava,
    };
    const cpu = std.Thread.getCpuCount() catch 1;
    const budget = if (max_threads == 0) cpu else max_threads;
    const n_threads = @max(1, @min(budget, g.sy));
    if (n_threads <= 1) {
        try meshRange(&ctx, 0, g.sy, arena, &mesh, &fluid);
    } else {
        const partials = try arena.alloc(Partial, n_threads);
        const threads = try arena.alloc(std.Thread, n_threads);
        const slab = (g.sy + n_threads - 1) / n_threads;
        for (partials, 0..) |*p, i| {
            const y0 = @min(g.sy, i * slab);
            p.* = .{ .arena = std.heap.ArenaAllocator.init(std.heap.page_allocator), .y0 = y0, .y1 = @min(g.sy, y0 + slab) };
        }
        // A failed spawn (thread exhaustion) runs that slab inline instead of
        // failing the whole build.
        var n_spawned: usize = 0;
        for (partials) |*p| {
            if (std.Thread.spawn(.{}, meshWorker, .{ &ctx, p })) |t| {
                threads[n_spawned] = t;
                n_spawned += 1;
            } else |_| meshWorker(&ctx, p);
        }
        for (threads[0..n_spawned]) |t| t.join();
        for (partials) |*p| {
            defer p.arena.deinit();
            if (p.err) |e| return e;
            try appendMesh(arena, &mesh, &p.solid);
            try appendMesh(arena, &fluid, &p.fluid);
        }
    }

    // Greedy pass: merge the full-cube occluder faces (which the per-block pass
    // skipped) into big tiled quads. The 6 directions are independent, so they
    // run as 6 workers into disjoint meshes, concatenated in direction order
    // (inline when the thread budget is 1). Precompute each cell's per-direction
    // face visibility once so the six sweeps skip the neighbour probing.
    const fv = try buildFaceVis(&ctx, arena);
    ctx.face_vis = fv.vis;
    ctx.sky_vis = fv.sky;
    const gp = try arena.alloc(GreedyPartial, 6);
    for (gp, 0..) |*p, di| p.* = .{ .arena = std.heap.ArenaAllocator.init(std.heap.page_allocator), .di = di };
    if (n_threads <= 1) {
        for (gp) |*p| greedyWorker(&ctx, p);
    } else {
        const gthreads = try arena.alloc(std.Thread, 6);
        var n_spawned: usize = 0;
        for (gp) |*p| {
            if (std.Thread.spawn(.{}, greedyWorker, .{ &ctx, p })) |t| {
                gthreads[n_spawned] = t;
                n_spawned += 1;
            } else |_| greedyWorker(&ctx, p);
        }
        for (gthreads[0..n_spawned]) |t| t.join();
    }
    for (gp) |*p| if (p.err) |e| return e;
    for (gp) |*p| try appendMesh(arena, &mesh, &p.mesh);
    const lm_start = mesh.vertex_count; // the atlas-lit tail starts here
    const lightmap = try appendAtlasTail(arena, gp, &mesh);
    for (gp) |*p| p.arena.deinit(); // after packing — patches live in these

    // Partition each lighting segment so its cave-dark quads form a contiguous
    // tail: [surface][cave] within the vertex-lit head, and again within the
    // atlas-lit tail (which must itself stay contiguous for lm_start). The
    // viewer can then draw a surface-only PREFIX of each mesh — a shorter draw
    // range — while the camera is above ground, so cave systems stop costing
    // vertex work the moment nobody can see them, without dropping a single
    // face from the tile. Stable within each class: determinism and the
    // delta-coded streams' locality are preserved.
    const lmq = lm_start / 4;
    const solid_cave = try partitionCaveTail(&mesh, 0, lmq, lmq);
    const solid_cave_lm = try partitionCaveTail(&mesh, lmq, mesh.vertex_count / 4, lmq);
    const fluid_cave = try partitionCaveTail(&fluid, 0, fluid.vertex_count / 4, fluid.vertex_count / 4);

    return .{
        .solid = mesh,
        .fluid = fluid,
        .lm_start = lm_start,
        .solid_cave = solid_cave,
        .solid_cave_lm = solid_cave_lm,
        .fluid_cave = fluid_cave,
        .lightmap = lightmap,
        .light_ms = light_ms,
    };
}

/// Stable-partition the quads of `m` in `[q0, q1)` so every cave-dark quad
/// (see `Mesh2.cave`) sits after every surface quad, preserving relative order
/// within each class. `lm_base` is the mesh's first lmuv-bearing quad
/// (`lm_start / 4`): ranges at or above it also permute their slice of the
/// lmuv stream, ranges below it must not touch lmuv at all. Returns the first
/// cave quad's VERTEX index (`4·q1` when the range has no cave quads).
/// Scratch comes from a private page arena so the tile arena's peak doesn't
/// grow by another copy of the mesh.
fn partitionCaveTail(m: *Mesh2, q0: usize, q1: usize, lm_base: usize) !u32 {
    const n = q1 - q0;
    if (n == 0) return @intCast(4 * q1);
    std.debug.assert(m.cave.items.len == m.vertex_count / 4);
    var n_surface: usize = 0;
    for (m.cave.items[q0..q1]) |c| n_surface += @intFromBool(!c);
    // Already partitioned (all one class) — the common case for open terrain
    // and for fully-culled default bakes.
    if (n_surface == n or n_surface == 0) return @intCast(4 * (q0 + n_surface));

    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer scratch.deinit();
    const salloc = scratch.allocator();

    // Gather order: surface quads first, then cave quads, both in stream order.
    const order = try salloc.alloc(u32, n);
    var w: usize = 0;
    for (q0..q1) |q| {
        if (!m.cave.items[q]) {
            order[w] = @intCast(q);
            w += 1;
        }
    }
    for (q0..q1) |q| {
        if (m.cave.items[q]) {
            order[w] = @intCast(q);
            w += 1;
        }
    }

    try permuteQuads(f32, salloc, m.positions.items, order, q0, 12);
    try permuteQuads(f32, salloc, m.uv.items, order, q0, 8);
    try permuteQuads(f32, salloc, m.layer.items, order, q0, 4);
    try permuteQuads(u8, salloc, m.color.items, order, q0, 16);
    try permuteQuads(i8, salloc, m.normals.items, order, q0, 16);
    try permuteQuads(f32, salloc, m.biome.items, order, q0, 4);
    try permuteQuads(bool, salloc, m.cave.items, order, q0, 1);
    if (m.lmuv.items.len != 0 and q1 > lm_base) {
        std.debug.assert(q0 >= lm_base); // a range never straddles lm_start
        const tmp = try salloc.alloc(u16, n * 8);
        for (order, 0..) |src_q, k| {
            @memcpy(tmp[k * 8 ..][0..8], m.lmuv.items[(@as(usize, src_q) - lm_base) * 8 ..][0..8]);
        }
        @memcpy(m.lmuv.items[(q0 - lm_base) * 8 ..][0 .. n * 8], tmp);
    }
    return @intCast(4 * (q0 + n_surface));
}

/// Scatter the per-quad blocks of `items` (`per` elements per quad) into
/// `[q0, q0+order.len)` following `order` (absolute quad indices).
fn permuteQuads(comptime T: type, salloc: std.mem.Allocator, items: []T, order: []const u32, q0: usize, comptime per: usize) !void {
    const tmp = try salloc.alloc(T, order.len * per);
    defer salloc.free(tmp);
    for (order, 0..) |src_q, k| {
        @memcpy(tmp[k * per ..][0..per], items[@as(usize, src_q) * per ..][0..per]);
    }
    @memcpy(items[q0 * per ..][0 .. order.len * per], tmp);
}

/// Append the atlas-lit quads to `mesh` — reordered patch-height-first (stable)
/// so shelf packing is dense (same-height rects share shelves; ~90% of shipped
/// texels are real instead of ~20%) — and shelf-pack their patches into the
/// tile atlas in that same order, so a quad's stream neighbours are also its
/// atlas neighbours and the lmuv/position deltas stay small. Each quad's
/// rect-local lmuv gets its final origin added here. Returns an empty lightmap
/// when there are no patches (flat-light mode, or all-uniform greedy light).
fn appendAtlasTail(arena: std.mem.Allocator, gp: []GreedyPartial, mesh: *Mesh2) !Lightmap {
    var total: usize = 0;
    var max_w: usize = 1;
    var n_rects: usize = 0;
    for (gp) |*p| {
        n_rects += p.lm.rects.items.len;
        std.debug.assert(p.lm_mesh.lmuv.items.len == p.lm.rects.items.len * 8);
        for (p.lm.rects.items) |r| {
            total += @as(usize, r[0]) * r[1];
            max_w = @max(max_w, r[0]);
        }
    }
    if (n_rects == 0) return .{};

    // Flatten (dims, owning partial, quad index within it, patch offset).
    const Flat = struct { dims: [2]u16, part: u8, quad: u32, patch_off: u32 };
    const flat = try arena.alloc(Flat, n_rects);
    {
        var ri: usize = 0;
        for (gp, 0..) |*p, pi| {
            var off: u32 = 0;
            for (p.lm.rects.items, 0..) |r, qi| {
                flat[ri] = .{ .dims = r, .part = @intCast(pi), .quad = @intCast(qi), .patch_off = off };
                off += @as(u32, r[0]) * r[1] * 4;
                ri += 1;
            }
        }
    }
    const order = try arena.alloc(u32, n_rects);
    for (order, 0..) |*o, i| o.* = @intCast(i);
    std.mem.sort(u32, order, flat, struct {
        fn lt(f: []Flat, a: u32, b: u32) bool {
            if (f[a].dims[1] != f[b].dims[1]) return f[a].dims[1] > f[b].dims[1];
            return a < b; // stable: emission order within a height class
        }
    }.lt);

    // Shelf packing at power-of-two widths: near-square, widening only if the
    // height would pass the conservative 4096 GPU-safe cap (lmuv half-texels
    // also stay comfortably inside u16 that way).
    var w: usize = 256;
    while (w < max_w or w * w < total) w *= 2;
    const origins = try arena.alloc([2]u32, n_rects); // indexed by SORTED position
    var h: usize = 0;
    while (true) {
        var x: usize = 0;
        var y: usize = 0;
        var shelf_h: usize = 0;
        for (order, 0..) |ri, k| {
            const r = flat[ri].dims;
            if (x + r[0] > w) {
                y += shelf_h;
                x = 0;
                shelf_h = 0;
            }
            origins[k] = .{ @intCast(x), @intCast(y) };
            x += r[0];
            shelf_h = @max(shelf_h, r[1]);
        }
        h = y + shelf_h;
        if (h <= 4096 or w >= 4096) break;
        w *= 2;
    }

    const texels = try arena.alloc(u8, w * h * 4);
    @memset(texels, 0);
    for (order, 0..) |ri, k| {
        const f = flat[ri];
        const p = &gp[f.part];
        const tw: usize = f.dims[0];
        const th: usize = f.dims[1];
        const o = origins[k];
        for (0..th) |j| {
            const src = p.lm.patches.items[f.patch_off + j * tw * 4 ..][0 .. tw * 4];
            const dst = texels[((o[1] + j) * w + o[0]) * 4 ..][0 .. tw * 4];
            @memcpy(dst, src);
        }
        // Append the quad's vertex streams in sorted order, with the atlas
        // origin folded into its rect-local lmuv.
        const q: usize = f.quad;
        const src = &p.lm_mesh;
        try mesh.positions.appendSlice(arena, src.positions.items[q * 12 ..][0..12]);
        try mesh.uv.appendSlice(arena, src.uv.items[q * 8 ..][0..8]);
        try mesh.layer.appendSlice(arena, src.layer.items[q * 4 ..][0..4]);
        try mesh.color.appendSlice(arena, src.color.items[q * 16 ..][0..16]);
        try mesh.normals.appendSlice(arena, src.normals.items[q * 16 ..][0..16]);
        try mesh.biome.appendSlice(arena, src.biome.items[q * 4 ..][0..4]);
        for (0..4) |vi| {
            try mesh.lmuv.append(arena, src.lmuv.items[(q * 4 + vi) * 2 + 0] + @as(u16, @intCast(2 * o[0])));
            try mesh.lmuv.append(arena, src.lmuv.items[(q * 4 + vi) * 2 + 1] + @as(u16, @intCast(2 * o[1])));
        }
        try mesh.cave.append(arena, src.cave.items[q]);
        mesh.vertex_count += 4;
    }

    // VTL9 stores two interleaved bytes per texel: sky/block (4 bits each),
    // then the full 8-bit AO value. Sky and block are natively 0..15 (the
    // working atlas holds them multiplied by 17), so this is lossless. Compact
    // in-place after every patch has been copied: dst=2i is always behind
    // src=4i, avoiding another tile-sized allocation and leaving the result
    // compact in memory. The tile writer transposes these two channels into
    // planes for substantially better gzip locality.
    const n = w * h;
    for (0..n) |i| {
        const sky = texels[i * 4] / 17;
        const block = texels[i * 4 + 1] / 17;
        texels[i * 2] = (sky << 4) | block;
        texels[i * 2 + 1] = texels[i * 4 + 2];
    }
    return .{ .w = @intCast(w), .h = @intCast(h), .texels = texels[0 .. n * 2] };
}

/// A fluid's texture-array layers: the still texture (flat tops, bottoms) and
/// the flow texture (sides, and tops that slope — see `emitFluid`).
const FluidLayers = struct { still: f32 = 0, flow: f32 = 0 };

/// Which fluid `emitFluid` is drawing. Water goes to the transparent mesh
/// (biome-tinted, depth in alpha); lava to the opaque solid mesh (untinted,
/// lit by its own full-bright cell).
const Fluid = enum { water, lava };

/// Immutable, shareable context for the per-cell mesh pass (read by every thread).
const MeshCtx = struct {
    g: grid.Grid,
    cache: []?Cached,
    id_occluder: []const bool,
    is_water: []const bool,
    is_lava: []const bool,
    waterish: []const bool,
    tint_colors: [][3]u8,
    nkind: usize,
    water_layers: FluidLayers = .{},
    lava_layers: FluidLayers = .{},
    quality: LightQuality,
    /// Blend biome tint colours across borders (vanilla-style grass/foliage/water
    /// gradients) rather than stepping per biome cell. See `blendedTint`.
    blend_biomes: bool,
    /// Per block id, the fluid level for the liquid surface algorithm: 0 = source
    /// (or waterlogged), 1..7 = flowing (decreasing height), >=8 = falling/full,
    /// -1 = not a fluid surface. Drives the real Minecraft fluid heights so flowing
    /// water/lava slopes into waves (see `liquidCornerHeight`).
    fluid_level: []const i16,
    /// Per block id, the cached-face index of its greedy face in each of the 6
    /// directions (see `dirIndex`), or -1. The greedy pass uses this to find a
    /// cell's mergeable face; the per-block pass skips faces marked `greedy`.
    greedy_faces: [][6]i16,
    /// Per block id, whether the block is a pure greedy occluder (every face
    /// merges in the greedy pass, no fluid) — the per-block pass emits nothing
    /// for it and skips the cell outright. Dense terrain is almost entirely this.
    /// Empty (never indexed) for the greedy-only unit tests, which don't run the
    /// per-block pass; production always sets it.
    id_pure_greedy: []const bool = &.{},
    /// Per grid cell (over the interior XZ × full Y), a 6-bit mask: bit `di` is
    /// set iff the cell has a visible greedy face in direction `di` (occluder
    /// with a greedy face there, neighbour not solid and not cave-culled). Built
    /// once by `buildFaceVis` before the greedy pass so the six per-direction
    /// sweeps read one contiguous byte instead of re-probing neighbours 6× —
    /// the dense solid interior (every neighbour occluding) collapses to a
    /// single masked skip. Empty until set; the per-block pass never reads it.
    face_vis: []const u8 = &.{},
    /// Companion mask to `face_vis`, same shape: bit `di` is set when the cell's
    /// visible greedy face in that direction looks into a SKY-LIT (or water)
    /// cell. A merged rect with no set bit is cave-dark (see `Mesh2.cave`).
    /// Built together with `face_vis`; empty until set.
    sky_vis: []const u8 = &.{},
    /// The XZ sub-box to emit geometry for (the whole grid unless this is a
    /// tiled render with an apron). Cells outside are read but never emitted.
    interior: grid.Interior,
    /// Cave culling: when set, faces below this world Y that look into a dark
    /// cell (sky light 0) are skipped — cutting the invisible cave geometry
    /// that otherwise dominates tile size on modern (1.18+) worlds. Faces looking into water
    /// are always kept, so deep ocean floors survive (sky light attenuates to
    /// 0 under ~15 blocks of water). Null = render everything.
    cave_y: ?i32,
    /// Reachability mask (`CaveMode.open_volume`, skyless dimensions): one flag
    /// per grid cell, set when something outside the window can reach it. When
    /// present it REPLACES the sky-light cave test at every height — a face
    /// looking into an unreachable cell is invisible wherever it sits. Empty
    /// for sky-lit dimensions.
    open: []const bool = &.{},
    /// Lightmap-atlas mode (smooth light): greedy merges ignore light/AO — the
    /// per-block-corner values bake into a per-tile atlas instead of vertices,
    /// so lighting gradients no longer fragment merges. Flat light keeps the
    /// legacy per-vertex path (flat light is per BLOCK, which a corner-grid
    /// texture can't represent without smoothing it).
    atlas: bool = false,
    /// Whether the grid holds any water/lava at all — lets the per-slice
    /// fluid-top sweep skip dry slices without scanning them.
    has_water: bool = false,
    has_lava: bool = false,

    /// Whether cell (x,y,z) is hidden: unreachable (skyless dimensions), or in
    /// the dark below the cave-culling horizon (sky-lit ones).
    fn caveDark(ctx: *const MeshCtx, x: isize, y: isize, z: isize) bool {
        if (ctx.open.len > 0) return !ctx.reachable(x, y, z);
        const cave_y = ctx.cave_y orelse return false;
        if (y < 0 or @as(i64, ctx.g.min_y) + @as(i64, y) >= cave_y) return false;
        return ctx.g.lightAt(x, y, z) >> 4 == 0; // dark = no sky light reaches it
    }

    /// Openness lookup for `open_volume` bakes. Out-of-window cells count as
    /// reachable: the mask only proves enclosure INSIDE the window, and a face
    /// at its edge belongs to the neighbouring tile's interior anyway.
    fn reachable(ctx: *const MeshCtx, x: isize, y: isize, z: isize) bool {
        if (x < 0 or y < 0 or z < 0) return true;
        const ux: usize = @intCast(x);
        const uy: usize = @intCast(y);
        const uz: usize = @intCast(z);
        if (ux >= ctx.g.sx or uy >= ctx.g.sy or uz >= ctx.g.sz) return true;
        return ctx.open[ctx.g.index(ux, uy, uz)];
    }

    /// Whether the face lit by cell (x,y,z) is invisible cave geometry. Faces
    /// looking into water are never culled (ocean/lake floors).
    fn caveCulled(ctx: *const MeshCtx, x: isize, y: isize, z: isize) bool {
        if (!ctx.caveDark(x, y, z)) return false;
        return !ctx.waterish[ctx.g.at(x, y, z)];
    }

    /// Whether a face looking into cell (x,y,z) is hidden from the sky: the
    /// cell gets no sky light and holds no water. The same predicate as
    /// `caveCulled` without the Y horizon — it CLASSIFIES kept faces for the
    /// cave partition (surface prefix vs cave tail) instead of dropping them.
    ///
    /// Skyless dimensions have no such split: everything that survived the
    /// reachability cull IS the map, so it all belongs to the surface prefix.
    /// Marking it cave-dark would hide the whole nether the moment the viewer
    /// dropped cave geometry for an above-ground camera.
    fn skyHidden(ctx: *const MeshCtx, x: isize, y: isize, z: isize) bool {
        if (ctx.open.len > 0) return false;
        if (ctx.g.lightAt(x, y, z) >> 4 != 0) return false;
        return !ctx.waterish[ctx.g.at(x, y, z)];
    }
};

/// One thread's slice of the mesh: its own arena (page-backed) and Y range.
const Partial = struct {
    solid: Mesh2 = .{},
    fluid: Mesh2 = .{},
    arena: std.heap.ArenaAllocator,
    y0: usize,
    y1: usize,
    err: ?anyerror = null,
};

fn meshWorker(ctx: *const MeshCtx, p: *Partial) void {
    meshRange(ctx, p.y0, p.y1, p.arena.allocator(), &p.solid, &p.fluid) catch |e| {
        p.err = e;
    };
}

/// Mesh the Y range [y0, y1) into `mesh` (opaque) and `fluid` (water), in y,z,x
/// order so threaded partials concatenate byte-identically. All grid/cache reads
/// are immutable; only the two output meshes (per-thread) are written.
fn meshRange(ctx: *const MeshCtx, y0: usize, y1: usize, alloc: std.mem.Allocator, mesh: *Mesh2, fluid: *Mesh2) !void {
    const g = ctx.g;
    // Per-slice greedy sweep over flat fluid tops (the bulk of fluid geometry —
    // ocean surface sheets). Scratch is allocated once per worker; `merged_*`
    // marks the cells whose top face the sweep already emitted so the per-cell
    // pass skips it.
    const slice_n = g.sx * g.sz;
    var tops: TopScratch = .{
        .present = try alloc.alloc(bool, slice_n),
        .keys = try alloc.alloc(GKey, slice_n),
        .used = try alloc.alloc(bool, slice_n),
    };
    const merged_water = try alloc.alloc(bool, slice_n);
    const merged_lava = try alloc.alloc(bool, slice_n);
    @memset(merged_water, false);
    @memset(merged_lava, false);
    var y = y0;
    while (y < y1) : (y += 1) {
        if (ctx.has_water) try meshFluidTops(ctx, alloc, y, .water, fluid, &tops, merged_water);
        if (ctx.has_lava) try meshFluidTops(ctx, alloc, y, .lava, mesh, &tops, merged_lava);
        var z: usize = ctx.interior.z0;
        while (z < ctx.interior.z1) : (z += 1) {
            var x: usize = ctx.interior.x0;
            while (x < ctx.interior.x1) : (x += 1) {
                const id = g.ids[g.index(x, y, z)];
                if (id == grid.AIR) continue;
                // Pure terrain blocks are emitted whole by the greedy pass — skip
                // the per-cell work (biome, coords, face scan) the greedy pass
                // will redo anyway.
                if (ctx.id_pure_greedy[id]) continue;
                const bid: usize = g.biomeAt(x, y, z);
                const wx: f32 = @floatFromInt(@as(i64, g.min_x) + @as(i64, @intCast(x)));
                const wy: f32 = @floatFromInt(@as(i64, g.min_y) + @as(i64, @intCast(y)));
                const wz: f32 = @floatFromInt(@as(i64, g.min_z) + @as(i64, @intCast(z)));

                const xi: isize = @intCast(x);
                const yi: isize = @intCast(y);
                const zi: isize = @intCast(z);

                // Pure water: transparent pass only (no block model). Boundary
                // faces, surface lip, depth — see emitFluid. Dark underground
                // water below the cave horizon is culled with the caves.
                if (ctx.is_water[id]) {
                    if (!ctx.caveDark(xi, yi, zi)) try emitFluid(alloc, fluid, ctx, .water, x, y, z, wx, wy, wz, bid, merged_water[z * g.sx + x]);
                    continue;
                }
                // Pure lava: opaque fluid-height geometry into the solid mesh.
                // Its cells carry no sky light (lava closes the light column),
                // so cave culling happens per-face inside emitFluid against the
                // cell each face looks into, like solid blocks do.
                if (ctx.is_lava[id]) {
                    try emitFluid(alloc, mesh, ctx, .lava, x, y, z, wx, wy, wz, bid, merged_lava[z * g.sx + x]);
                    continue;
                }

                const cb = ctx.cache[id].?; // populated by the occluder pre-pass
                for (cb.faces) |face| {
                    if (face.greedy) continue; // emitted (merged) by the greedy pass
                    // Cave-partition class: a face is dark when the cell it
                    // faces (its own cell for cull-less billboards) is hidden
                    // from the sky — the horizonless twin of the cull above.
                    var cave = false;
                    if (face.cull) |c| {
                        const off = dirOffset(c);
                        if (ctx.id_occluder[g.at(xi + off[0], yi + off[1], zi + off[2])]) continue;
                        if (ctx.caveCulled(xi + off[0], yi + off[1], zi + off[2])) continue;
                        cave = ctx.skyHidden(xi + off[0], yi + off[1], zi + off[2]);
                    } else {
                        if (ctx.caveCulled(xi, yi, zi)) continue;
                        cave = ctx.skyHidden(xi, yi, zi);
                    }
                    const rgb = ctx.tint_colors[bid * ctx.nkind + @backingInt(face.tint)];
                    var ao = [4]u8{ 255, 255, 255, 255 };
                    if (face.ao) {
                        for (0..4) |ci| ao[ci] = cornerAo(g, ctx.id_occluder, x, y, z, face.ao_off[ci]);
                    }
                    // A face is lit by the cell it faces (the air the cullface
                    // looks into); billboards with no cullface read their own cell.
                    const lo: [3]i8 = if (face.cull) |c| dirOffset(c) else .{ 0, 0, 0 };
                    const flat_l = g.lightAt(xi + lo[0], yi + lo[1], zi + lo[2]);
                    var lights = [4]u8{ flat_l, flat_l, flat_l, flat_l };
                    // Smooth lighting: average each vertex's neighbourhood (same
                    // cells as AO). Only full, cullface-bearing faces have the AO
                    // offsets; billboards stay flat-lit.
                    if (ctx.quality == .smooth and face.ao) {
                        const base = [3]i8{ face.verts[0].n[0], face.verts[0].n[1], face.verts[0].n[2] };
                        for (0..4) |ci| lights[ci] = cornerLight(g, ctx.id_occluder, x, y, z, base, face.ao_off[ci]);
                    }
                    try emitBaked(alloc, mesh, ctx, wx, wy, wz, face, rgb, ao, lights, bid, cave);
                }

                // Waterlogged block (seagrass, kelp, waterlogged stair/…): it just
                // rendered its model into the opaque mesh; now lay continuous water
                // over its cell so it sits *in* the water instead of in a shell.
                if (ctx.waterish[id] and !ctx.caveDark(xi, yi, zi)) {
                    try emitFluid(alloc, fluid, ctx, .water, x, y, z, wx, wy, wz, bid, merged_water[z * g.sx + x]);
                }
            }
        }
    }
}

/// Append `src`'s vertex streams to `dst` — concatenates a thread's partial
/// mesh into the combined one. Quad topology is positional, so no index rebase.
fn appendMesh(alloc: std.mem.Allocator, dst: *Mesh2, src: *const Mesh2) !void {
    try dst.positions.appendSlice(alloc, src.positions.items);
    try dst.uv.appendSlice(alloc, src.uv.items);
    try dst.layer.appendSlice(alloc, src.layer.items);
    try dst.color.appendSlice(alloc, src.color.items);
    try dst.normals.appendSlice(alloc, src.normals.items);
    try dst.biome.appendSlice(alloc, src.biome.items);
    try dst.lmuv.appendSlice(alloc, src.lmuv.items);
    try dst.cave.appendSlice(alloc, src.cave.items);
    dst.vertex_count += src.vertex_count;
}

// ---------------------------------------------------------------------------
// Greedy plane-merging: full-cube occluder faces (marked `greedy` at bake
// time) are merged into big quads with repeat-wrapped, tiled UV — one quad for a
// run of identical adjacent faces instead of one per block. The merge key folds
// in block id, biome and the per-vertex AO + light, so only locally-uniform runs
// merge; a 1×1 merge is byte-identical to the per-block quad, and lighting
// gradients simply fragment the run (no visual change, just fewer merges).
// ---------------------------------------------------------------------------

/// One of the 6 face directions, with its normal axis and the two in-plane axes
/// the greedy sweep merges across (slice perpendicular to `nax`, merge in u,v).
const GDir = struct { dir: model.Dir, n: [3]i8, nax: u2, uax: u2, vax: u2 };

const gdirs = [6]GDir{
    .{ .dir = .east, .n = .{ 1, 0, 0 }, .nax = 0, .uax = 1, .vax = 2 },
    .{ .dir = .west, .n = .{ -1, 0, 0 }, .nax = 0, .uax = 1, .vax = 2 },
    .{ .dir = .up, .n = .{ 0, 1, 0 }, .nax = 1, .uax = 0, .vax = 2 },
    .{ .dir = .down, .n = .{ 0, -1, 0 }, .nax = 1, .uax = 0, .vax = 2 },
    .{ .dir = .south, .n = .{ 0, 0, 1 }, .nax = 2, .uax = 0, .vax = 1 },
    .{ .dir = .north, .n = .{ 0, 0, -1 }, .nax = 2, .uax = 0, .vax = 1 },
};

fn dirIndex(d: model.Dir) usize {
    return switch (d) {
        .east => 0,
        .west => 1,
        .up => 2,
        .down => 3,
        .south => 4,
        .north => 5,
    };
}

/// Merge key for one cell-face: same key ⇒ identical, tileable face. Block id
/// pins the texture/uv/rotation; biome pins the tint; AO+light pin the shading.
const GKey = struct { id: u16, biome: u16, ao: [4]u8, light: [4]u8 };

const Rect = struct { u: usize, v: usize, w: usize, h: usize, key: GKey };

/// Classic 2D greedy rectangle cover of a U×V slice: grow a run in u while the
/// key matches, then grow the whole row-band in v while every cell matches, mark
/// it used and emit one rectangle. `used` is a caller-owned U*V scratch buffer.
fn greedyMerge(
    present: []const bool,
    keys: []const GKey,
    used: []bool,
    U: usize,
    V: usize,
    out: *std.ArrayList(Rect),
    alloc: std.mem.Allocator,
) !void {
    @memset(used[0 .. U * V], false);
    var v: usize = 0;
    while (v < V) : (v += 1) {
        var u: usize = 0;
        while (u < U) {
            const start = v * U + u;
            if (!present[start] or used[start]) {
                u += 1;
                continue;
            }
            const k = keys[start];
            var w: usize = 1;
            while (u + w < U) : (w += 1) {
                const j = v * U + (u + w);
                if (!present[j] or used[j] or !std.meta.eql(keys[j], k)) break;
            }
            var h: usize = 1;
            outer: while (v + h < V) : (h += 1) {
                var t: usize = 0;
                while (t < w) : (t += 1) {
                    const j = (v + h) * U + (u + t);
                    if (!present[j] or used[j] or !std.meta.eql(keys[j], k)) break :outer;
                }
            }
            var dv: usize = 0;
            while (dv < h) : (dv += 1) {
                var du: usize = 0;
                while (du < w) : (du += 1) used[(v + dv) * U + (u + du)] = true;
            }
            try out.append(alloc, .{ .u = u, .v = v, .w = w, .h = h, .key = k });
            u += w;
        }
    }
}

/// The greedy pass' precomputed per-cell masks: face visibility plus the
/// sky-lit classification bit per direction (see `MeshCtx.face_vis` /
/// `MeshCtx.sky_vis`).
const FaceVis = struct { vis: []u8, sky: []u8 };

/// Precompute the per-direction greedy-face visibility mask (see
/// `MeshCtx.face_vis`) in one linear pass over the interior XZ columns × full Y.
/// For each occluder cell, set bit `di` when its greedy face in that direction
/// looks into a non-solid, non-cave-culled neighbour — exactly the condition the
/// per-direction sweep used to re-derive with two grid probes per cell. Reusing
/// the neighbour id for both the occluder and the water test makes this cheaper
/// than one sweep's probing, and the six sweeps then read one byte per cell.
/// The companion `sky` mask records, for each visible face, whether the faced
/// cell is sky-lit or water — the cave-partition classification, computed here
/// while the neighbour id and light are already at hand.
fn buildFaceVis(ctx: *const MeshCtx, alloc: std.mem.Allocator) !FaceVis {
    const g = ctx.g;
    const vis = try alloc.alloc(u8, g.sx * g.sy * g.sz);
    const sky = try alloc.alloc(u8, g.sx * g.sy * g.sz);
    @memset(vis, 0);
    @memset(sky, 0);
    const x0 = ctx.interior.x0;
    const x1 = ctx.interior.x1;
    var y: usize = 0;
    while (y < g.sy) : (y += 1) {
        var z = ctx.interior.z0;
        while (z < ctx.interior.z1) : (z += 1) {
            var gi = g.index(x0, y, z);
            var x = x0;
            while (x < x1) : ({
                x += 1;
                gi += 1;
            }) {
                const id = g.ids[gi];
                if (id == grid.AIR) continue;
                const gf = ctx.greedy_faces[id];
                var mask: u8 = 0;
                var sky_mask: u8 = 0;
                inline for (0..6) |di| {
                    if (gf[di] >= 0) {
                        const n = gdirs[di].n;
                        const nx = @as(isize, @intCast(x)) + n[0];
                        const ny = @as(isize, @intCast(y)) + n[1];
                        const nz = @as(isize, @intCast(z)) + n[2];
                        const nid = g.at(nx, ny, nz);
                        if (!ctx.id_occluder[nid] and !(ctx.caveDark(nx, ny, nz) and !ctx.waterish[nid])) {
                            mask |= @as(u8, 1) << di;
                            // Skyless bakes have no cave tail (see skyHidden).
                            if (ctx.open.len > 0 or g.lightAt(nx, ny, nz) >> 4 != 0 or ctx.waterish[nid])
                                sky_mask |= @as(u8, 1) << di;
                        }
                    }
                }
                vis[gi] = mask;
                sky[gi] = sky_mask;
            }
        }
    }
    return .{ .vis = vis, .sky = sky };
}

/// Mesh one of the 6 greedy directions: for each slice perpendicular to the
/// direction, fill the (present, key) mask from the grid, greedy-merge it, and
/// emit the merged quads — vertex-lit ones into `mesh`, atlas-lit ones into
/// `lm_mesh` (with their lightmap patches in `out_lm`). Reads only immutable
/// grid/cache state, so the 6 directions run as independent workers into
/// disjoint output meshes.
fn meshGreedyDir(ctx: *const MeshCtx, alloc: std.mem.Allocator, mesh: *Mesh2, lm_mesh: *Mesh2, out_lm: *LmPartial, di: usize) !void {
    const g = ctx.g;
    const gd = gdirs[di];
    const dims = [3]usize{ g.sx, g.sy, g.sz };
    const N = dims[gd.nax];
    const U = dims[gd.uax];
    const V = dims[gd.vax];
    if (N == 0 or U == 0 or V == 0) return;

    // Interior bounds per axis (Y is never restricted); iteration stays inside
    // them, so merged rects can't cross into the apron.
    const lo3 = [3]usize{ ctx.interior.x0, 0, ctx.interior.z0 };
    const hi3 = [3]usize{ ctx.interior.x1, g.sy, ctx.interior.z1 };

    const present = try alloc.alloc(bool, U * V);
    const keys = try alloc.alloc(GKey, U * V);
    const used = try alloc.alloc(bool, U * V);
    var rects: std.ArrayList(Rect) = .empty;
    const noff = gd.n;

    // Grid strides per axis (see grid.index: x contiguous, z by sx, y by sz·sx),
    // so a cell's flat index advances by one add along the swept row. `bit` is
    // this direction's slot in the precomputed visibility mask.
    const stride = [3]usize{ 1, g.sz * g.sx, g.sx };
    const su = stride[gd.uax];
    const sv = stride[gd.vax];
    const sn = stride[gd.nax];
    const bit: u8 = @as(u8, 1) << @intCast(di);
    // Production shares one mask pair across all six directions (built in
    // `buildTextured`); a direct caller (unit tests) gets them built on demand.
    var vis = ctx.face_vis;
    var sky_vis = ctx.sky_vis;
    if (vis.len == 0) {
        const fv = try buildFaceVis(ctx, alloc);
        vis = fv.vis;
        sky_vis = fv.sky;
    }

    var s: usize = lo3[gd.nax];
    while (s < hi3[gd.nax]) : (s += 1) {
        @memset(present, false);
        var v: usize = lo3[gd.vax];
        while (v < hi3[gd.vax]) : (v += 1) {
            var u: usize = lo3[gd.uax];
            var gi = s * sn + v * sv + u * su;
            while (u < hi3[gd.uax]) : ({
                u += 1;
                gi += su;
            }) {
                // The dense solid interior (no visible face this direction)
                // collapses to this single masked skip — no id or neighbour read.
                if (vis[gi] & bit == 0) continue;
                const id = g.ids[gi];
                const idx = v * U + u;
                present[idx] = true;
                var cell = [3]usize{ 0, 0, 0 };
                cell[gd.nax] = s;
                cell[gd.uax] = u;
                cell[gd.vax] = v;
                const x = cell[0];
                const y = cell[1];
                const z = cell[2];
                if (ctx.atlas) {
                    // Atlas mode: light/AO live in the per-tile lightmap, not
                    // the merge key — gradients no longer fragment merges, and
                    // the per-cell corner sampling moves to one pass per atlas
                    // texel at emit time (shared corners sampled once, not 4×).
                    keys[idx] = .{ .id = id, .biome = g.biomeAt(x, y, z), .ao = @splat(255), .light = @splat(255) };
                    continue;
                }
                const xi: isize = @intCast(x);
                const yi: isize = @intCast(y);
                const zi: isize = @intCast(z);
                const fi = ctx.greedy_faces[id][di];
                const face = ctx.cache[id].?.faces[@intCast(fi)];
                var ao = [4]u8{ 255, 255, 255, 255 };
                for (0..4) |ci| ao[ci] = cornerAo(g, ctx.id_occluder, x, y, z, face.ao_off[ci]);
                const flat_l = g.lightAt(xi + noff[0], yi + noff[1], zi + noff[2]);
                var lights = [4]u8{ flat_l, flat_l, flat_l, flat_l };
                if (ctx.quality == .smooth) {
                    const base_n = [3]i8{ face.verts[0].n[0], face.verts[0].n[1], face.verts[0].n[2] };
                    for (0..4) |ci| lights[ci] = cornerLight(g, ctx.id_occluder, x, y, z, base_n, face.ao_off[ci]);
                }
                keys[idx] = .{ .id = id, .biome = g.biomeAt(x, y, z), .ao = ao, .light = lights };
            }
        }
        rects.clearRetainingCapacity();
        try greedyMerge(present, keys, used, U, V, &rects, alloc);
        for (rects.items) |r| {
            var base = [3]usize{ 0, 0, 0 };
            base[gd.nax] = s;
            base[gd.uax] = r.u;
            base[gd.vax] = r.v;
            // Cave-partition class: dark unless ANY merged cell's faced cell
            // sees sky (or water). Conservative on purpose — a wall running
            // from a lit entrance into the dark stays in the always-drawn
            // surface prefix, so nothing visible from outside is ever cut.
            var cave = true;
            scan: for (0..r.h) |dv| {
                var gi2 = s * sn + (r.v + dv) * sv + r.u * su;
                var t: usize = 0;
                while (t < r.w) : ({
                    t += 1;
                    gi2 += su;
                }) {
                    if (sky_vis[gi2] & bit != 0) {
                        cave = false;
                        break :scan;
                    }
                }
            }
            if (!ctx.atlas) {
                try emitGreedyQuad(alloc, mesh, ctx, gd, di, base, r, null, cave);
                continue;
            }
            // Uniform-light rects stay vertex-lit in the plain mesh; gradient
            // rects go to the atlas-lit mesh (joined AFTER every vertex-lit
            // quad, so the atlas region is one contiguous tail — no per-vertex
            // flags, and its lmuv stream delta-codes like positions do).
            if (try sampleLmPatch(ctx, alloc, out_lm, gd, di, s, r)) |uni| {
                try emitGreedyQuad(alloc, mesh, ctx, gd, di, base, r, uni, cave);
            } else {
                try emitGreedyQuad(alloc, lm_mesh, ctx, gd, di, base, r, null, cave);
            }
        }
    }
}

/// The per-direction lightmap output: one (tw × th) texel patch per
/// NON-UNIFORM emitted rect, in rect order, RGBA8 (R sky·17, G block·17,
/// B AO, A 255). Packed into the tile atlas after the direction workers join.
const LmPartial = struct {
    /// Texel dims per rect, rect order (tw = w+1, th = h+1).
    rects: std.ArrayList([2]u16) = .empty,
    /// The rects' texel bytes, concatenated in the same order.
    patches: std.ArrayList(u8) = .empty,
};

/// A rect whose light + AO turned out identical at every corner — the common
/// case (open flat ground, dark cave floors). It carries its constants per
/// vertex like any quad and stays OUT of the atlas.
const LmUniform = struct { light: u8, ao: u8 };

/// Sample one merged rect's per-block-corner light + AO. Uniform rects return
/// their constant and append nothing; varying rects append their atlas patch
/// to `out` and return null. A corner texel is a function of the world-space
/// corner (adjacent blocks agree on shared corners — that's why per-vertex
/// smooth lighting is seamless), so texel (i,j) samples block
/// (min(i,w-1), min(j,h-1)) at its (i==w, j==h) corner via the face's baked
/// AO offsets.
fn sampleLmPatch(ctx: *const MeshCtx, alloc: std.mem.Allocator, out: *LmPartial, gd: GDir, di: usize, s: usize, r: Rect) !?LmUniform {
    const g = ctx.g;
    const face = ctx.cache[r.key.id].?.faces[@intCast(ctx.greedy_faces[r.key.id][di])];
    // (su, sv) -> the face's corner index, for its per-corner AO offsets.
    var cmap: [2][2]usize = undefined;
    for (face.verts, 0..) |vtx, ci| {
        cmap[@intFromFloat(vtx.pos[gd.uax])][@intFromFloat(vtx.pos[gd.vax])] = ci;
    }
    const base_n = [3]i8{ face.verts[0].n[0], face.verts[0].n[1], face.verts[0].n[2] };
    const tw: usize = r.w + 1;
    const th: usize = r.h + 1;
    const texels = try out.patches.addManyAsSlice(alloc, tw * th * 4);
    var uniform = true;
    var j: usize = 0;
    while (j <= r.h) : (j += 1) {
        const sv: usize = if (j == r.h) 1 else 0;
        var i: usize = 0;
        while (i <= r.w) : (i += 1) {
            const su: usize = if (i == r.w) 1 else 0;
            var cell = [3]usize{ 0, 0, 0 };
            cell[gd.nax] = s;
            cell[gd.uax] = r.u + @min(i, r.w - 1);
            cell[gd.vax] = r.v + @min(j, r.h - 1);
            const ci = cmap[su][sv];
            const ao = cornerAo(g, ctx.id_occluder, cell[0], cell[1], cell[2], face.ao_off[ci]);
            const l = cornerLight(g, ctx.id_occluder, cell[0], cell[1], cell[2], base_n, face.ao_off[ci]);
            const o = (j * tw + i) * 4;
            texels[o + 0] = (l >> 4) * 17; // sky 0..15 -> 0..255
            texels[o + 1] = (l & 0x0F) * 17; // block 0..15 -> 0..255
            texels[o + 2] = ao;
            texels[o + 3] = 255;
            if (texels[o] != texels[0] or texels[o + 1] != texels[1] or texels[o + 2] != texels[2]) uniform = false;
        }
    }
    if (uniform) {
        // Constant light/AO: keep it per-vertex, reclaim the patch bytes.
        const light = (texels[0] / 17) << 4 | (texels[1] / 17);
        const ao = texels[2];
        out.patches.shrinkRetainingCapacity(out.patches.items.len - tw * th * 4);
        return .{ .light = light, .ao = ao };
    }
    try out.rects.append(alloc, .{ @intCast(tw), @intCast(th) });
    return null;
}

/// Emit one merged greedy quad. Positions and UV are the unit face scaled across
/// the merged w×h footprint (UV tiles via repeat-wrap). Light/AO per vertex come
/// from the merge key (flat mode), from `uni` (an atlas-mode rect that sampled
/// uniform), or are placeholders for atlas-lit rects (the lightmap wins).
fn emitGreedyQuad(alloc: std.mem.Allocator, mesh: *Mesh2, ctx: *const MeshCtx, gd: GDir, di: usize, base: [3]usize, r: Rect, uni: ?LmUniform, cave: bool) !void {
    const g = ctx.g;
    const id = r.key.id;
    const face = ctx.cache[id].?.faces[@intCast(ctx.greedy_faces[id][di])];
    const w_f: f32 = @floatFromInt(r.w);
    const h_f: f32 = @floatFromInt(r.h);
    const base_world = [3]f32{
        @as(f32, @floatFromInt(g.min_x)) + @as(f32, @floatFromInt(base[0])),
        @as(f32, @floatFromInt(g.min_y)) + @as(f32, @floatFromInt(base[1])),
        @as(f32, @floatFromInt(g.min_z)) + @as(f32, @floatFromInt(base[2])),
    };
    const rgb = ctx.tint_colors[@as(usize, r.key.biome) * ctx.nkind + @backingInt(face.tint)];
    const bid_f: f32 = @floatFromInt(r.key.biome);
    const blend = ctx.blend_biomes and isBlendable(face.tint);
    const min_xf: f32 = @floatFromInt(g.min_x);
    const min_yf: f32 = @floatFromInt(g.min_y);
    const min_zf: f32 = @floatFromInt(g.min_z);

    // Affine UV basis from the unit face: uv00 at (su,sv)=(0,0); the per-axis
    // deltas tile across the run (×w along uax, ×h along vax).
    var uv00 = [2]f32{ 0, 0 };
    var uv10 = [2]f32{ 0, 0 };
    var uv01 = [2]f32{ 0, 0 };
    for (face.verts) |vtx| {
        const su = vtx.pos[gd.uax];
        const sv = vtx.pos[gd.vax];
        if (su == 0 and sv == 0) uv00 = vtx.uv else if (su == 1 and sv == 0) uv10 = vtx.uv else if (su == 0 and sv == 1) uv01 = vtx.uv;
    }
    const duv_u = [2]f32{ uv10[0] - uv00[0], uv10[1] - uv00[1] };
    const duv_v = [2]f32{ uv01[0] - uv00[0], uv01[1] - uv00[1] };

    for (face.verts, 0..) |vtx, ci| {
        const su = vtx.pos[gd.uax]; // 0 or 1
        const sv = vtx.pos[gd.vax]; // 0 or 1
        var pos = base_world;
        pos[gd.uax] += su * w_f;
        pos[gd.vax] += sv * h_f;
        pos[gd.nax] += vtx.pos[gd.nax]; // boundary side (0 or 1)
        try mesh.positions.appendSlice(alloc, &.{ pos[0], pos[1], pos[2] });
        try mesh.uv.appendSlice(alloc, &.{
            uv00[0] + su * w_f * duv_u[0] + sv * h_f * duv_v[0],
            uv00[1] + su * w_f * duv_u[1] + sv * h_f * duv_v[1],
        });
        try mesh.layer.append(alloc, face.layer);
        const col = if (blend) blendedTint(ctx, face.tint, pos[0] - min_xf, pos[1] - min_yf, pos[2] - min_zf) else rgb;
        const v_ao = if (uni) |un| un.ao else r.key.ao[ci];
        const v_light = if (uni) |un| un.light else r.key.light[ci];
        try mesh.color.appendSlice(alloc, &.{ col[0], col[1], col[2], v_ao });
        try mesh.normals.appendSlice(alloc, &.{ vtx.n[0], vtx.n[1], vtx.n[2], @bitCast(v_light) });
        try mesh.biome.append(alloc, bid_f);
        if (ctx.atlas and uni == null) {
            // Rect-LOCAL lightmap UV in half-texel units, so a vertex at
            // corner (su·w, sv·h) samples texel centre (i + 0.5): value =
            // 2·(su·w) + 1. The atlas packer adds 2·origin once rects have
            // their final spots.
            try mesh.lmuv.appendSlice(alloc, &.{
                @as(u16, @intFromFloat(su * w_f)) * 2 + 1,
                @as(u16, @intFromFloat(sv * h_f)) * 2 + 1,
            });
        }
    }
    try mesh.cave.append(alloc, cave);
    mesh.vertex_count += 4;
}

/// One greedy direction's output: its own page-backed arena, the vertex-lit
/// mesh, the atlas-lit mesh (joined after ALL vertex-lit geometry so the
/// atlas region is one contiguous tail), and the lightmap patches.
const GreedyPartial = struct {
    mesh: Mesh2 = .{},
    lm_mesh: Mesh2 = .{},
    lm: LmPartial = .{},
    arena: std.heap.ArenaAllocator,
    di: usize,
    err: ?anyerror = null,
};

fn greedyWorker(ctx: *const MeshCtx, p: *GreedyPartial) void {
    meshGreedyDir(ctx, p.arena.allocator(), &p.mesh, &p.lm_mesh, &p.lm, p.di) catch |e| {
        p.err = e;
    };
}

fn isWater(name: []const u8) bool {
    return std.mem.eql(u8, model.stripNs(name), "water");
}

fn isLava(name: []const u8) bool {
    return std.mem.eql(u8, model.stripNs(name), "lava");
}

/// Whether a block holds water in its cell (so water should flow through it
/// rather than wall it off). Explicit `waterlogged=true` comes from the
/// blockstate; the always-water-filled plants are defined in game *code*, not
/// data, so a small curated set is unavoidable — kept minimal and version-stable.
fn isWaterlogged(name: []const u8, state: []const u8) bool {
    if (std.mem.indexOf(u8, state, "waterlogged=true") != null) return true;
    const always = [_][]const u8{ "seagrass", "tall_seagrass", "kelp", "kelp_plant", "bubble_column" };
    const b = model.stripNs(name);
    for (always) |w| if (std.mem.eql(u8, b, w)) return true;
    return false;
}

/// Parse the `level=N` fluid level out of a blockstate key (default 0 = source).
fn parseLevel(state: []const u8) u8 {
    const i = std.mem.indexOf(u8, state, "level=") orelse return 0;
    var j = i + "level=".len;
    var v: u8 = 0;
    while (j < state.len and state[j] >= '0' and state[j] <= '9') : (j += 1) v = v *% 10 +% (state[j] - '0');
    return v;
}

/// Fluid "own" surface height (0..1) for a level, matching the game:
/// source (0) → 14/16, flowing 1..7 → (14 − level·1.9)/16, falling (≥8) → full.
fn liquidBaseHeight(level: i16) f32 {
    if (level >= 8) return 1.0;
    return (14.0 - @as(f32, @floatFromInt(level)) * 1.9) / 16.0;
}

/// One top corner's surface height (0..1) for the fluid cell at (x,y,z), averaged
/// over the 2×2 of cells meeting at the corner (`xo`,`zo` ∈ {−1,0}). `merge` is
/// the same-fluid group (waterish for water, is_lava for lava). Mirrors the
/// game's liquid renderer: a same-liquid block directly above any of the
/// 2×2 forces a full corner; a source neighbour pins it to 14/16; otherwise it is
/// the average base height, with air cells counting as 0 (pulling the corner down)
/// and solid cells ignored. Deterministic per world corner, so adjacent cells
/// agree on the shared height → watertight.
fn liquidCornerHeight(ctx: *const MeshCtx, merge: []const bool, x: isize, y: isize, z: isize, xo: isize, zo: isize) f32 {
    const g = ctx.g;
    var ix = xo;
    while (ix <= xo + 1) : (ix += 1) {
        var iz = zo;
        while (iz <= zo + 1) : (iz += 1) {
            if (merge[g.at(x + ix, y + 1, z + iz)]) return 1.0;
        }
    }
    var sum: f32 = 0;
    var count: f32 = 0;
    ix = xo;
    while (ix <= xo + 1) : (ix += 1) {
        var iz = zo;
        while (iz <= zo + 1) : (iz += 1) {
            const id = g.at(x + ix, y, z + iz);
            if (merge[id]) {
                const lvl = ctx.fluid_level[id];
                if (lvl == 0) return 14.0 / 16.0; // a source corner is fixed at 14/16
                sum += liquidBaseHeight(lvl);
                count += 1;
            } else if (id == grid.AIR) {
                count += 1; // air contributes 0 height, lowering the average
            }
        }
    }
    if (sum == 0 or count == 0) return 3.0 / 16.0; // "shouldn't happen" fallback
    return sum / count;
}

/// Quantize a unit-normal component to i8 (−127..127); finer than `quantNormal`
/// (which snaps to cube axes) so the sloped water surface keeps its tilt.
fn quantSlope(f: f32) i8 {
    return @intFromFloat(std.math.clamp(@round(f * 127.0), -127.0, 127.0));
}

/// Scratch for the per-slice flat fluid-top sweep, sized `g.sx * g.sz` and
/// allocated once per mesh worker (see `meshRange`).
const TopScratch = struct {
    present: []bool,
    keys: []GKey,
    used: []bool,
    rects: std.ArrayList(Rect) = .empty,
};

/// The fluid-top merge key rides `GKey`: `ao` carries the f32 bits of the
/// surface height (corners must agree to the BIT to merge — that's what keeps
/// merged sheets watertight against per-cell neighbours) and `light` packs
/// [light byte, water depth, cave flag, 0]. Block id is irrelevant — a source
/// and a falling column merge fine if their exposed tops line up. The cave
/// flag (the cell above is sky-hidden) rides the key so a merged sheet never
/// mixes partition classes; water tops can't mix anyway (their light IS the
/// above cell's), lava tops can (lava is lit by its own full-bright cell).
fn fluidTopKey(bid: u16, light: u8, depth: u8, h: f32, cave: bool) GKey {
    return .{ .id = 0, .biome = bid, .ao = @bitCast(h), .light = .{ light, depth, @intFromBool(cave), 0 } };
}

/// Greedy-merge the FLAT exposed fluid tops of one y-slice into big
/// still-texture rectangles — one quad instead of one per cell across open
/// water, which is where fluid geometry lives (an ocean's interior is culled;
/// its surface sheet is not). Only tops whose four corners share one height
/// merge; sloping/flowing tops keep their per-cell waves. The key pins biome,
/// light and depth, so a 1×1 rect is byte-identical to the per-cell quad it
/// replaces and gradients simply fragment the run. Covered cells are flagged
/// in `merged` and `emitFluid` skips their up face.
fn meshFluidTops(
    ctx: *const MeshCtx,
    alloc: std.mem.Allocator,
    y: usize,
    kind: Fluid,
    mesh: *Mesh2,
    s: *TopScratch,
    merged: []bool,
) !void {
    const g = ctx.g;
    const U = g.sx;
    @memset(merged, false);
    @memset(s.present, false);
    const merge = if (kind == .water) ctx.waterish else ctx.is_lava;
    const yi: isize = @intCast(y);
    var any = false;
    var z: usize = ctx.interior.z0;
    while (z < ctx.interior.z1) : (z += 1) {
        const zi: isize = @intCast(z);
        var x: usize = ctx.interior.x0;
        while (x < ctx.interior.x1) : (x += 1) {
            const id = g.ids[g.index(x, y, z)];
            if (id == grid.AIR) continue;
            if (kind == .water) {
                if (!ctx.waterish[id]) continue;
            } else if (!ctx.is_lava[id]) continue;
            const xi: isize = @intCast(x);
            if (kind == .water and ctx.caveDark(xi, yi, zi)) continue;
            const above = g.at(xi, yi + 1, zi);
            if (ctx.id_occluder[above] or merge[above]) continue; // top face hidden
            if (kind == .lava and ctx.caveCulled(xi, yi + 1, zi)) continue;
            // Flat-top test: same corner heights emitFluid would compute. A
            // falling cell (level ≥ 8) with an exposed top is a full-height
            // flat; anything else must agree at all four corners.
            var h: f32 = 1.0;
            if (ctx.fluid_level[id] < 8) {
                h = liquidCornerHeight(ctx, merge, xi, yi, zi, -1, -1);
                if (h != liquidCornerHeight(ctx, merge, xi, yi, zi, -1, 0)) continue;
                if (h != liquidCornerHeight(ctx, merge, xi, yi, zi, 0, -1)) continue;
                if (h != liquidCornerHeight(ctx, merge, xi, yi, zi, 0, 0)) continue;
            }
            var depth: u8 = 255;
            if (kind == .water) {
                var below: u32 = 0;
                var yy: isize = yi - 1;
                while (below < 32 and merge[g.at(xi, yy, zi)]) : (yy -= 1) below += 1;
                depth = depthFactor(below);
            }
            // Water tops are lit by the cell above; lava by its own full-bright cell.
            const light = if (kind == .lava) g.lightAt(xi, yi, zi) else g.lightAt(xi, yi + 1, zi);
            const idx = z * U + x;
            s.present[idx] = true;
            s.keys[idx] = fluidTopKey(@intCast(g.biomeAt(x, y, z)), light, depth, h, ctx.skyHidden(xi, yi + 1, zi));
            any = true;
        }
    }
    if (!any) return;

    s.rects.clearRetainingCapacity();
    try greedyMerge(s.present, s.keys, s.used, U, g.sz, &s.rects, alloc);

    const layers = if (kind == .water) ctx.water_layers else ctx.lava_layers;
    const blend = ctx.blend_biomes and kind == .water;
    const min_xf: f32 = @floatFromInt(g.min_x);
    const min_yf: f32 = @floatFromInt(g.min_y);
    const min_zf: f32 = @floatFromInt(g.min_z);
    for (s.rects.items) |r| {
        for (0..r.h) |dv| {
            const row = (r.v + dv) * U + r.u;
            @memset(merged[row .. row + r.w], true);
        }
        const h: f32 = @bitCast(r.key.ao);
        const light: i8 = @bitCast(r.key.light[0]);
        const depth = r.key.light[1];
        const bid: usize = r.key.biome;
        const bid_f: f32 = @floatFromInt(bid);
        const base_rgb: [3]u8 = if (kind == .water)
            ctx.tint_colors[bid * ctx.nkind + @backingInt(biome.Tint.water)]
        else
            .{ 255, 255, 255 };
        const w_f: f32 = @floatFromInt(r.w);
        const d_f: f32 = @floatFromInt(r.h);
        const x0 = min_xf + @as(f32, @floatFromInt(r.u));
        const z0 = min_zf + @as(f32, @floatFromInt(r.v));
        const py = min_yf + @as(f32, @floatFromInt(y)) + h;
        // Corner and UV order match the up face in `tex_faces`; UV spans the
        // block footprint so the still texture tiles via repeat-wrap.
        const corners = [4][2]f32{ .{ 0, 0 }, .{ 0, 1 }, .{ 1, 1 }, .{ 1, 0 } };
        for (corners) |c| {
            const px = x0 + c[0] * w_f;
            const pz = z0 + c[1] * d_f;
            try mesh.positions.appendSlice(alloc, &.{ px, py, pz });
            try mesh.uv.appendSlice(alloc, &.{ c[0] * w_f, c[1] * d_f });
            try mesh.layer.append(alloc, layers.still);
            const col = if (blend) blendedTint(ctx, .water, px - min_xf, py - min_yf, pz - min_zf) else base_rgb;
            try mesh.color.appendSlice(alloc, &.{ col[0], col[1], col[2], depth });
            try mesh.normals.appendSlice(alloc, &.{ 0, 127, 0, light });
            try mesh.biome.append(alloc, bid_f);
        }
        try mesh.cave.append(alloc, r.key.light[2] != 0);
        mesh.vertex_count += 4;
    }
}

/// Emit a fluid cell's boundary faces — water into the transparent mesh, lava
/// into the opaque solid mesh. A face draws only when its neighbour is neither
/// opaque (would hide it) nor the same fluid (merged), so an ocean interior is
/// empty and only the surface sheet + exposed edges cost geometry. The top
/// surface uses real Minecraft fluid corner heights (see `liquidCornerHeight`),
/// so flowing fluid slopes into waves; the up face's normal carries that slope
/// so the ridges catch light.
///
/// Textures follow the game's fluid renderer: a flat top samples the *still*
/// texture; a sloping top samples the *flow* texture's centred half-scale
/// window rotated to the downhill direction; side faces always sample the flow
/// texture (its frames scroll downward), the window tracking the surface
/// height; bottoms are still. All windows stay inside [0,1] so tile UV
/// quantization and mip sampling are unaffected.
///
/// Water rides a 0..1 depth factor (cells below, capped) in the colour alpha —
/// the shader turns it into opacity so shallow water is clear and deep water
/// reads as solid blue. Lava is untinted/opaque and lit by its OWN cell (block
/// light 15 → full bright, like the game) rather than the cell a face looks
/// into, and cave-culls per face since lava cells themselves carry no sky light.
fn emitFluid(
    arena: std.mem.Allocator,
    mesh: *Mesh2,
    ctx: *const MeshCtx,
    kind: Fluid,
    x: usize,
    y: usize,
    z: usize,
    wx: f32,
    wy: f32,
    wz: f32,
    bid: usize,
    skip_top: bool,
) !void {
    const g = ctx.g;
    const id_occluder = ctx.id_occluder;
    // Same-fluid merge group: faces between two cells of the group are interior.
    const merge = if (kind == .water) ctx.waterish else ctx.is_lava;
    const xi: isize = @intCast(x);
    const yi: isize = @intCast(y);
    const zi: isize = @intCast(z);
    // Visible-face mask first: a fully enclosed cell (ocean interior, or a
    // surface cell whose top merged into a greedy rect — `skip_top` — with no
    // exposed sides) costs six neighbour reads and nothing else. The corner
    // heights and the water depth scan below only run for cells that draw.
    var vis: [6]bool = undefined;
    var n_vis: usize = 0;
    for (tex_faces, &vis) |tf, *v| {
        v.* = false;
        if (skip_top and tf.n[1] > 0) continue;
        const nb = g.at(xi + tf.d[0], yi + tf.d[1], zi + tf.d[2]);
        if (id_occluder[nb] or merge[nb]) continue; // hidden by solid / merged with same fluid
        if (kind == .lava and ctx.caveCulled(xi + tf.d[0], yi + tf.d[1], zi + tf.d[2])) continue;
        v.* = true;
        n_vis += 1;
    }
    if (n_vis == 0) return;
    const layers = if (kind == .water) ctx.water_layers else ctx.lava_layers;
    const blend = ctx.blend_biomes and kind == .water;
    const base_rgb: [3]u8 = if (kind == .water)
        ctx.tint_colors[bid * ctx.nkind + @backingInt(biome.Tint.water)]
    else
        .{ 255, 255, 255 };
    const min_xf: f32 = @floatFromInt(g.min_x);
    const min_yf: f32 = @floatFromInt(g.min_y);
    const min_zf: f32 = @floatFromInt(g.min_z);
    // Per-corner surface heights (real Minecraft fluid levels). A falling cell
    // (level ≥ 8) or a source with same liquid directly above fills full height;
    // otherwise each top corner averages the fluid around it (see
    // `liquidCornerHeight`). `cornerH[cx][cz]` indexes the local (x,z) corner.
    const self_level = ctx.fluid_level[g.at(xi, yi, zi)];
    const full_top = self_level >= 8 or (self_level == 0 and merge[g.at(xi, yi + 1, zi)]);
    var cornerH: [2][2]f32 = .{ .{ 1, 1 }, .{ 1, 1 } };
    if (!full_top) {
        inline for (0..2) |cx| {
            inline for (0..2) |cz| {
                const xo: isize = if (cx == 0) -1 else 0;
                const zo: isize = if (cz == 0) -1 else 0;
                cornerH[cx][cz] = liquidCornerHeight(ctx, merge, xi, yi, zi, xo, zo);
            }
        }
    }
    // Surface (up-face) normal from the corner-height gradient, so wave ridges
    // shade; the side/bottom faces keep their axis normals.
    const dhdx = ((cornerH[1][0] + cornerH[1][1]) - (cornerH[0][0] + cornerH[0][1])) * 0.5;
    const dhdz = ((cornerH[0][1] + cornerH[1][1]) - (cornerH[0][0] + cornerH[1][0])) * 0.5;
    const inv = 1.0 / @sqrt(dhdx * dhdx + dhdz * dhdz + 1.0);
    const up_n = [3]i8{ quantSlope(-dhdx * inv), quantSlope(inv), quantSlope(-dhdz * inv) };
    // A tilted surface is flowing: its top face samples the flow texture's
    // centred half-scale window rotated so the pattern runs downhill (the
    // gradient points uphill; a=0 flows toward +Z). Flat cells — the common
    // case — skip the trig.
    const flowing = @abs(dhdx) > 1e-4 or @abs(dhdz) > 1e-4;
    var fcos: f32 = 1;
    var fsin: f32 = 0;
    if (flowing) {
        const fa = std.math.atan2(-dhdx, -dhdz);
        fcos = @cos(fa);
        fsin = @sin(fa);
    }
    // Depth: count same-fluid cells directly below (capped) -> 0..1 in the
    // alpha (water opacity; lava is opaque and full-alpha).
    var depth: u8 = 255;
    if (kind == .water) {
        var below: u32 = 0;
        var yy: isize = yi - 1;
        while (below < 32 and merge[g.at(xi, yy, zi)]) : (yy -= 1) below += 1;
        depth = depthFactor(below);
    }
    const own_light: i8 = @bitCast(g.lightAt(xi, yi, zi));
    const bid_f: f32 = @floatFromInt(bid);

    for (tex_faces, vis) |tf, visible| {
        if (!visible) continue;
        const lp: i8 = if (kind == .lava) own_light else @bitCast(g.lightAt(xi + tf.d[0], yi + tf.d[1], zi + tf.d[2]));
        // Cave-partition class from the faced cell for BOTH fluids — lava is
        // LIT by its own cell, but sky-visibility is a property of the air the
        // face looks into.
        const face_cave = ctx.skyHidden(xi + tf.d[0], yi + tf.d[1], zi + tf.d[2]);
        const is_up = tf.n[1] > 0;
        const is_side = tf.n[1] == 0;
        const flow_top = is_up and flowing;
        const layer = if (flow_top or is_side) layers.flow else layers.still;
        for (0..4) |i| {
            const cs = tf.corners[i];
            const py: f32 = if (cs[1] == 1) cornerH[@as(usize, cs[0])][@as(usize, cs[2])] else 0.0;
            const px = wx + @as(f32, @floatFromInt(cs[0]));
            const pyw = wy + py;
            const pz = wz + @as(f32, @floatFromInt(cs[2]));
            try mesh.positions.appendSlice(arena, &.{ px, pyw, pz });
            var u: f32 = @floatFromInt(tf.uvsel[i][0]);
            var v: f32 = @floatFromInt(tf.uvsel[i][1]);
            if (flow_top) {
                const cx = @as(f32, @floatFromInt(cs[0])) - 0.5;
                const cz = @as(f32, @floatFromInt(cs[2])) - 0.5;
                u = 0.5 + 0.5 * (cx * fcos - cz * fsin);
                v = 0.5 + 0.5 * (cx * fsin + cz * fcos);
            } else if (is_side) {
                u *= 0.5;
                v = 0.5 - py * 0.5;
            }
            try mesh.uv.appendSlice(arena, &.{ u, v });
            try mesh.layer.append(arena, layer);
            const col = if (blend) blendedTint(ctx, .water, px - min_xf, pyw - min_yf, pz - min_zf) else base_rgb;
            try mesh.color.appendSlice(arena, &.{ col[0], col[1], col[2], depth });
            const nrm: [3]i8 = if (is_up) up_n else .{ tf.n[0], tf.n[1], tf.n[2] };
            try mesh.normals.appendSlice(arena, &.{ nrm[0], nrm[1], nrm[2], lp });
            try mesh.biome.append(arena, bid_f);
        }
        try mesh.cave.append(arena, face_cave);
        mesh.vertex_count += 4;
    }
}

/// Water depth as a 0..1 factor (0 = surface/shallow, 1 = deep) for `below`
/// cells of water, saturating near ~16 deep. The shader maps it to opacity.
fn depthFactor(below: u32) u8 {
    const t = @min(@as(f32, @floatFromInt(below)) / 16.0, 1.0);
    return @intFromFloat(t * 255.0);
}

/// Ambient-occlusion brightness for one face corner: 3-4 = open, 0 = a full
/// concave pocket. side1 & side2 both solid forces the darkest level.
fn cornerAo(g: grid.Grid, id_occluder: []const bool, x: usize, y: usize, z: usize, off: [3][3]i8) u8 {
    const s1 = occ(g, id_occluder, x, y, z, off[0]);
    const s2 = occ(g, id_occluder, x, y, z, off[1]);
    const cn = occ(g, id_occluder, x, y, z, off[2]);
    const level: usize = if (s1 == 1 and s2 == 1) 0 else 3 - @as(usize, s1 + s2 + cn);
    return AO_LUT[level];
}

/// Smooth per-vertex light: average the sky and block light of the (up to four)
/// non-occluding cells touching this corner — the outward neighbour (`base`) plus
/// the two edge cells and the diagonal (`off`, the same neighbourhood AO uses).
/// Occluders are skipped so a vertex by a wall isn't darkened twice (that's the
/// AO term's job); if every cell is solid, fall back to the outward cell.
fn cornerLight(g: grid.Grid, id_occluder: []const bool, x: usize, y: usize, z: usize, base: [3]i8, off: [3][3]i8) u8 {
    var sky: u32 = 0;
    var blk: u32 = 0;
    var cnt: u32 = 0;
    const cells = [4][3]i8{ base, off[0], off[1], off[2] };
    for (cells) |c| {
        const ix = @as(isize, @intCast(x)) + c[0];
        const iy = @as(isize, @intCast(y)) + c[1];
        const iz = @as(isize, @intCast(z)) + c[2];
        if (id_occluder[g.at(ix, iy, iz)]) continue;
        const l = g.lightAt(ix, iy, iz);
        sky += l >> 4;
        blk += l & 0x0F;
        cnt += 1;
    }
    if (cnt == 0) return g.lightAt(
        @as(isize, @intCast(x)) + base[0],
        @as(isize, @intCast(y)) + base[1],
        @as(isize, @intCast(z)) + base[2],
    );
    const s: u8 = @intCast(sky / cnt);
    const b: u8 = @intCast(blk / cnt);
    return (s << 4) | b;
}

fn occ(g: grid.Grid, id_occluder: []const bool, x: usize, y: usize, z: usize, o: [3]i8) u8 {
    const nb = g.at(
        @as(isize, @intCast(x)) + o[0],
        @as(isize, @intCast(y)) + o[1],
        @as(isize, @intCast(z)) + o[2],
    );
    return if (id_occluder[nb]) 1 else 0;
}

/// `[biome_id][tint_kind] -> RGB` flat table. Index 0 covers the no-data biome
/// (resolves to plains-like defaults), so a missing biome never indexes OOB.
/// Tints that vary by biome and so should blend across borders. The rest
/// (spruce/birch/lily leaf colours, `none`) are constants — no blending needed.
fn isBlendable(t: biome.Tint) bool {
    return switch (t) {
        .grass, .foliage, .water => true,
        else => false,
    };
}

/// One biome cell's precomputed tint colour for `kind`, clamping the cell coords
/// to the grid edge so a border blend extrapolates the edge biome rather than
/// reading biome 0 (the "" sentinel) past the world edge.
fn cellTint(ctx: *const MeshCtx, bx: i32, by: usize, bz: i32, kind: usize) [3]u8 {
    const g = ctx.g;
    const cx: usize = @intCast(std.math.clamp(bx, 0, @as(i32, @intCast(g.bsx - 1))));
    const cz: usize = @intCast(std.math.clamp(bz, 0, @as(i32, @intCast(g.bsz - 1))));
    const id = g.biome_ids[g.biomeIndex(cx, by, cz)];
    return ctx.tint_colors[@as(usize, id) * ctx.nkind + kind];
}

/// Biome tint for a blendable `kind`, bilinearly interpolated across the
/// quarter-resolution biome grid in X/Z so colours ramp smoothly over biome
/// borders (matching vanilla's grass/foliage/water blend) instead of stepping at
/// each 4-block biome cell. `lx`,`ly`,`lz` are world-LOCAL coords (use the vertex
/// corner); Y picks the nearest biome layer (vanilla blends horizontally only).
/// Because two faces meeting at an edge sample the same field there, per-block and
/// merged greedy quads stay seamless. Blends in sRGB byte space, as vanilla does.
fn blendedTint(ctx: *const MeshCtx, kind: biome.Tint, lx: f32, ly: f32, lz: f32) [3]u8 {
    const g = ctx.g;
    const k = @backingInt(kind);
    if (g.biome_ids.len == 0 or g.bsx == 0 or g.bsy == 0 or g.bsz == 0)
        return ctx.tint_colors[k]; // biome 0 fallback
    // Biome cells are 4 blocks wide with centres at block 2,6,10,… so a corner at
    // block p maps to cell coordinate p/4 − 0.5; bilinear over the 4 nearest cells.
    const fx = lx * 0.25 - 0.5;
    const fz = lz * 0.25 - 0.5;
    const x0f = @floor(fx);
    const z0f = @floor(fz);
    const tx = fx - x0f;
    const tz = fz - z0f;
    const x0: i32 = @intFromFloat(x0f);
    const z0: i32 = @intFromFloat(z0f);
    const by: usize = @intCast(std.math.clamp(@as(i32, @intFromFloat(@floor(ly * 0.25))), 0, @as(i32, @intCast(g.bsy - 1))));
    const c00 = cellTint(ctx, x0, by, z0, k);
    const c10 = cellTint(ctx, x0 + 1, by, z0, k);
    const c01 = cellTint(ctx, x0, by, z0 + 1, k);
    const c11 = cellTint(ctx, x0 + 1, by, z0 + 1, k);
    var out: [3]u8 = undefined;
    inline for (0..3) |i| {
        const top = @as(f32, @floatFromInt(c00[i])) * (1 - tx) + @as(f32, @floatFromInt(c10[i])) * tx;
        const bot = @as(f32, @floatFromInt(c01[i])) * (1 - tx) + @as(f32, @floatFromInt(c11[i])) * tx;
        out[i] = @intFromFloat(@round(std.math.clamp(top * (1 - tz) + bot * tz, 0, 255)));
    }
    return out;
}

fn buildTintTable(arena: std.mem.Allocator, g: grid.Grid, maps: biome.Colormaps, reg: *biome.Registry) ![][3]u8 {
    const nkind = @as(usize, biome.Tint.count);
    const nbiome = @max(1, g.biome_names.len);
    // Every kind, straight off the enum: a hand-written list silently leaves the
    // slot of a newly added tint uninitialized, and faces using it then read
    // whatever the arena happened to hold.
    const kinds = std.enums.values(biome.Tint);
    const out = try arena.alloc([3]u8, nbiome * nkind);
    for (0..nbiome) |bi| {
        const name = if (bi < g.biome_names.len) g.biome_names[bi] else "";
        const info = if (name.len == 0) biome.default_biome else reg.lookup(name);
        for (kinds) |k| out[bi * nkind + @backingInt(k)] = biome.colorFor(maps, k, info);
    }
    return out;
}

fn getCached(
    arena: std.mem.Allocator,
    g: grid.Grid,
    resolver: model.Resolver,
    tex: *texture.Builder,
    cache: []?Cached,
    id: u16,
) !Cached {
    if (cache[id]) |c| return c;
    const c = try bake(arena, g.nameOf(id), g.stateOf(id), resolver, tex);
    cache[id] = c;
    return c;
}

fn bakeSpecialModel(arena: std.mem.Allocator, tex: *texture.Builder, block_name: []const u8, special: SpecialBlockModel) !Cached {
    var list: std.ArrayList(BakedFace) = .empty;
    var layer_index = tex.layerForRegion(special.texture, special.region);
    if (layer_index == 0) {
        if (special.alternate_texture) |alternate|
            layer_index = tex.layerForRegion(alternate, special.region);
    }
    // Minecraft 26.2 moved beds and signs from packed entity sheets to
    // ordinary per-face block textures. Retain the old sheet first for older
    // clients, then use the new full-tile surface when present.
    if (layer_index == 0) {
        if (try generatedSpecialTexture(arena, block_name, special)) |alternate|
            layer_index = tex.layerForRegion(alternate.path, alternate.region);
    }
    // Resource packs and caches from older Vantage builds may omit entity
    // sheets. Keep the corrected multipart geometry and use the curated
    // family color rather than exposing the checkerboard missing layer.
    if (layer_index == 0) {
        if (blockEntityBox(block_name)) |fallback|
            layer_index = try tex.solidLayer(fallback.color);
    }
    try bakeSpecialBox(arena, &list, @floatFromInt(layer_index), special);
    return .{ .faces = try list.toOwnedSlice(arena), .occluder = false };
}

fn bake(arena: std.mem.Allocator, name: []const u8, state: []const u8, resolver: model.Resolver, tex: *texture.Builder) !Cached {
    var list: std.ArrayList(BakedFace) = .empty;

    // Fluids contribute no baked geometry and never occlude — both are drawn by
    // emitFluid with real surface heights (water into the transparent pass,
    // lava as opaque fluid geometry), so the terrain under/behind them meshes
    // and the neighbour sliver above a 14/16 surface still draws.
    if (isWater(name) or isLava(name)) return .{ .faces = &.{}, .occluder = false };

    const parts = resolver.resolveBlock(name, state) catch {
        if (specialBlockModel(name, state)) |special|
            return bakeSpecialModel(arena, tex, name, special);
        // Preserve the non-occluding inset compatibility shape for recognized
        // renderer-only suffixes even when their blockstate/model JSON is absent
        // or malformed. This prevents unknown special blocks from reverting to
        // adjacent full-cell beams on the resolver-error path.
        if (blockEntityBox(name)) |box| {
            const layer: f32 = @floatFromInt(try tex.solidLayer(box.color));
            try bakeBox(arena, &list, layer, box.height, box.inset);
            return .{ .faces = try list.toOwnedSlice(arena), .occluder = false };
        }
        // Fallback: a flat-color full cube via a solid texture-array layer
        // (unresolved blocks). Opaque fallbacks occlude.
        const occluder = !isTransparent(name);
        const layer: f32 = @floatFromInt(try tex.solidLayer(blocks.lookup(name).color));
        try bakeFullCube(arena, &list, layer, .none);
        markGreedy(list.items, occluder);
        return .{ .faces = try list.toOwnedSlice(arena), .occluder = occluder };
    };

    // Block entities resolve to empty block models because Minecraft draws them
    // through special renderers. Recreate their static geometry with the same
    // packed entity textures. Inset geometry deliberately has no cull face, so
    // adjacent chests/beds remain visibly separate instead of merging into beams.
    if (!partsHaveGeometry(parts)) {
        if (specialBlockModel(name, state)) |special| {
            return bakeSpecialModel(arena, tex, name, special);
        }
        // Portals have generated shaders rather than reusable textures; retain a
        // dark static surface. True invisible markers remain geometry-free.
        if (blockEntityBox(name)) |box| {
            const layer: f32 = @floatFromInt(try tex.solidLayer(box.color));
            try bakeBox(arena, &list, layer, box.height, box.inset);
            return .{ .faces = try list.toOwnedSlice(arena), .occluder = false };
        }
    }

    for (parts) |rm| {
        for (rm.elements, 0..) |el, ei| {
            const x0: f32 = @floatCast(el.from[0] / 16.0);
            const y0: f32 = @floatCast(el.from[1] / 16.0);
            const z0: f32 = @floatCast(el.from[2] / 16.0);
            const x1: f32 = @floatCast(el.to[0] / 16.0);
            const y1: f32 = @floatCast(el.to[1] / 16.0);
            const z1: f32 = @floatCast(el.to[2] / 16.0);
            const lo = [3]f32{ x0, y0, z0 };
            const hi = [3]f32{ x1, y1, z1 };
            // Nudge inner elements (e.g. grass overlay) outward to avoid z-fighting.
            const nudge: f32 = @as(f32, @floatFromInt(ei)) * 0.0008;

            for (el.faces) |mf| {
                const tf = texFaceFor(mf.dir);
                const layer_idx = tex.layerFor(mf.texture);
                const layer: f32 = @floatFromInt(layer_idx);
                const tint: biome.Tint = if (mf.tintindex >= 0) biome.tintFor(name, tex, layer_idx) else .none;
                // The cullface direction must rotate with the model, or rotated
                // blocks (logs, deepslate axis variants) cull against the wrong
                // neighbor and punch holes.
                const cull: ?model.Dir = if (mf.cullface) |cf| rotateDir(cf, rm.x, rm.y, rm.z) else null;
                // AO only on cullface-bearing faces (real exposed block faces);
                // cross/plant billboards have no cullface and stay full-bright.
                const ao_on = mf.cullface != null;
                // Face texture rotation (0/90/180/270) cycles which uv corner each
                // vertex samples, rotating the texture on the face.
                //
                // `uvlock` counter-rotates faces *parallel to the rotation axis*
                // so their texture stays world-aligned while the geometry turns
                // (stair/slab tops keep their grain when the block faces east).
                const lock: usize = if (rm.uvlock) uvLockSteps(tf.dir, rm.x, rm.y, rm.z) else 0;
                const uvsteps: usize = ((@as(usize, mf.rotation) / 90) + lock) % 4;
                var bf: BakedFace = .{ .verts = undefined, .layer = layer, .tint = tint, .cull = cull, .ao = ao_on };
                for (0..4) |i| {
                    const cs = tf.corners[i];
                    var p = [3]f32{
                        if (cs[0] == 1) hi[0] else lo[0],
                        if (cs[1] == 1) hi[1] else lo[1],
                        if (cs[2] == 1) hi[2] else lo[2],
                    };
                    var n = [3]f32{ @floatFromInt(tf.n[0]), @floatFromInt(tf.n[1]), @floatFromInt(tf.n[2]) };
                    if (el.rotation) |er| applyElementRot(&p, &n, er);
                    rotate(&p, &n, rm.x, rm.y, rm.z);
                    if (ao_on) bf.ao_off[i] = cornerAoOffsets(n, p);
                    const uvsel = tf.uvsel[(i + uvsteps) % 4];
                    const u: f32 = @floatCast((if (uvsel[0] == 1) mf.uv[2] else mf.uv[0]) / 16.0);
                    const v: f32 = @floatCast((if (uvsel[1] == 1) mf.uv[3] else mf.uv[1]) / 16.0);
                    bf.verts[i] = .{
                        .pos = .{ p[0] + n[0] * nudge, p[1] + n[1] * nudge, p[2] + n[2] * nudge },
                        // Model uv and the uploaded texture rows share the same
                        // origin (v=0 = top texel row), so v passes through
                        // unflipped — flipping here turns every asymmetric
                        // texture (flowers, grass side overlay) upside down.
                        .uv = .{ u, v },
                        // `shade: false` (vines, cross plants, ladders…): store an
                        // up normal so the shader's face-direction shading reads
                        // 1.0 — the game draws these at full brightness, and the
                        // side-face darkening is why foliage looked muddy.
                        .n = if (el.shade)
                            .{ quantNormal(n[0]), quantNormal(n[1]), quantNormal(n[2]) }
                        else
                            .{ 0, 1, 0 },
                    };
                }
                try list.append(arena, bf);
            }
        }
    }

    const occluder = !isTransparent(name) and isFullCube(parts);
    markGreedy(list.items, occluder);
    return .{
        .faces = try list.toOwnedSlice(arena),
        .occluder = occluder,
    };
}

/// Mark which of a block's baked faces may be greedy plane-merged. Only occluder
/// blocks qualify, and only their full-cube boundary faces (see `isGreedyGeom`);
/// overlays, sub-cube elements and cross/plant billboards are left per-block.
///
/// A face is also disqualified when another face shares its boundary plane (same
/// cull direction) — the coincident-overlay pattern (grass_block_side +
/// grass_block_side_overlay, mycelium, podzol, nylium…). Greedy-merging the base
/// would shunt it into the separate greedy mesh drawn *after* the per-block
/// overlay, so at distance (once the tiny outward nudge drops below depth
/// precision) the untinted base wins the depth test and z-fights/flickers. Kept
/// per-block, base and overlay emit in element order (base then overlay) into the
/// same mesh, so LEQUAL + draw order lets the overlay win deterministically.
fn markGreedy(face_list: []BakedFace, occluder: bool) void {
    if (!occluder) return;
    for (face_list, 0..) |*f, i| {
        if (!isGreedyGeom(f.*)) {
            f.greedy = false;
            continue;
        }
        var shares_plane = false;
        for (face_list, 0..) |other, j| {
            if (i == j) continue;
            if (other.cull) |oc| {
                if (f.cull) |fc| {
                    if (oc == fc) {
                        shares_plane = true;
                        break;
                    }
                }
            }
        }
        f.greedy = !shares_plane;
    }
}

/// True when a baked face is a full unit-square face lying on a cube boundary:
/// axis-aligned unit normal, every vertex on the 0/1 cube corners, full-tile UV,
/// and a cullface. Such a face tiles seamlessly, so the greedy pass can merge a
/// run of them into one big quad with repeat-wrapped UV. Rotated full cubes (logs
/// on an axis) still pass — a 90° rotation about the block centre maps cube
/// corners to cube corners — while sub-cube models and nudged overlays do not.
fn isGreedyGeom(bf: BakedFace) bool {
    if (bf.cull == null) return false;
    const n = bf.verts[0].n;
    const nsum: u32 = @as(u32, @abs(n[0])) + @as(u32, @abs(n[1])) + @as(u32, @abs(n[2]));
    if (nsum != 1) return false; // exactly one axis-aligned unit normal component
    var mn = [3]f32{ 1, 1, 1 };
    var mx = [3]f32{ 0, 0, 0 };
    for (bf.verts) |v| {
        if (v.n[0] != n[0] or v.n[1] != n[1] or v.n[2] != n[2]) return false;
        for (0..3) |a| {
            const p = v.pos[a];
            if (p != 0.0 and p != 1.0) return false;
            mn[a] = @min(mn[a], p);
            mx[a] = @max(mx[a], p);
        }
        if ((v.uv[0] != 0.0 and v.uv[0] != 1.0) or (v.uv[1] != 0.0 and v.uv[1] != 1.0)) return false;
    }
    const nax: usize = if (n[0] != 0) 0 else if (n[1] != 0) 1 else 2;
    for (0..3) |a| {
        if (a == nax) {
            if (mn[a] != mx[a]) return false; // single boundary plane
        } else if (mn[a] != 0.0 or mx[a] != 1.0) return false; // spans the full edge
    }
    return true;
}

fn partsHaveGeometry(parts: []const model.ResolvedModel) bool {
    for (parts) |rm| {
        if (rm.elements.len > 0) return true;
    }
    return false;
}

const SpecialKind = enum {
    box,
    chest,
    bed,
    sign,
    hanging_sign,
    banner,
    head,
    shulker,
    pot,
    conduit,
    golem,
};

const ChestPart = enum { single, left, right };
const GolemPose = enum { standing, sitting, running, star };

/// Static map-renderer approximation for blocks delegated to vanilla special
/// renderers. Geometry and one representative atlas crop are state-aware where
/// the block state determines silhouette, but this deliberately does not model
/// animation, sign text, banner/pot patterns, custom head skins, seasonal/NBT
/// appearance, or exact per-face vanilla UV islands.
const SpecialBlockModel = struct {
    texture: []const u8,
    alternate_texture: ?[]const u8 = null,
    region: texture.Region,
    facing: model.Dir = .south,
    inset: f32,
    height: f32,
    kind: SpecialKind = .box,
    wall_mounted: bool = false,
    head_part: bool = false,
    attached: bool = false,
    chest_part: ChestPart = .single,
    golem_pose: GolemPose = .standing,
};

const SpecialTexture = struct {
    path: []const u8,
    region: texture.Region,
};

const full_tile_region: texture.Region = .{
    .x = 0,
    .y = 0,
    .w = 16,
    .h = 16,
    .reference_w = 16,
    .reference_h = 16,
};

const bed_textures = std.StaticStringMap([]const u8).initComptime(.{
    .{ "white", "entity/bed/white" },           .{ "orange", "entity/bed/orange" }, .{ "magenta", "entity/bed/magenta" },
    .{ "light_blue", "entity/bed/light_blue" }, .{ "yellow", "entity/bed/yellow" }, .{ "lime", "entity/bed/lime" },
    .{ "pink", "entity/bed/pink" },             .{ "gray", "entity/bed/gray" },     .{ "light_gray", "entity/bed/light_gray" },
    .{ "cyan", "entity/bed/cyan" },             .{ "purple", "entity/bed/purple" }, .{ "blue", "entity/bed/blue" },
    .{ "brown", "entity/bed/brown" },           .{ "green", "entity/bed/green" },   .{ "red", "entity/bed/red" },
    .{ "black", "entity/bed/black" },
});

const shulker_textures = std.StaticStringMap([]const u8).initComptime(.{
    .{ "white", "entity/shulker/shulker_white" },           .{ "orange", "entity/shulker/shulker_orange" },
    .{ "magenta", "entity/shulker/shulker_magenta" },       .{ "light_blue", "entity/shulker/shulker_light_blue" },
    .{ "yellow", "entity/shulker/shulker_yellow" },         .{ "lime", "entity/shulker/shulker_lime" },
    .{ "pink", "entity/shulker/shulker_pink" },             .{ "gray", "entity/shulker/shulker_gray" },
    .{ "light_gray", "entity/shulker/shulker_light_gray" }, .{ "cyan", "entity/shulker/shulker_cyan" },
    .{ "purple", "entity/shulker/shulker_purple" },         .{ "blue", "entity/shulker/shulker_blue" },
    .{ "brown", "entity/shulker/shulker_brown" },           .{ "green", "entity/shulker/shulker_green" },
    .{ "red", "entity/shulker/shulker_red" },               .{ "black", "entity/shulker/shulker_black" },
});

const sign_textures = std.StaticStringMap([]const u8).initComptime(.{
    .{ "oak", "entity/signs/oak" },           .{ "spruce", "entity/signs/spruce" },   .{ "birch", "entity/signs/birch" },
    .{ "jungle", "entity/signs/jungle" },     .{ "acacia", "entity/signs/acacia" },   .{ "dark_oak", "entity/signs/dark_oak" },
    .{ "mangrove", "entity/signs/mangrove" }, .{ "cherry", "entity/signs/cherry" },   .{ "pale_oak", "entity/signs/pale_oak" },
    .{ "bamboo", "entity/signs/bamboo" },     .{ "crimson", "entity/signs/crimson" }, .{ "warped", "entity/signs/warped" },
});

const hanging_sign_textures = std.StaticStringMap([]const u8).initComptime(.{
    .{ "oak", "entity/signs/hanging/oak" },           .{ "spruce", "entity/signs/hanging/spruce" },   .{ "birch", "entity/signs/hanging/birch" },
    .{ "jungle", "entity/signs/hanging/jungle" },     .{ "acacia", "entity/signs/hanging/acacia" },   .{ "dark_oak", "entity/signs/hanging/dark_oak" },
    .{ "mangrove", "entity/signs/hanging/mangrove" }, .{ "cherry", "entity/signs/hanging/cherry" },   .{ "pale_oak", "entity/signs/hanging/pale_oak" },
    .{ "bamboo", "entity/signs/hanging/bamboo" },     .{ "crimson", "entity/signs/hanging/crimson" }, .{ "warped", "entity/signs/hanging/warped" },
});

const banner_textures = std.StaticStringMap([]const u8).initComptime(.{
    .{ "white", "block/white_wool" },           .{ "orange", "block/orange_wool" }, .{ "magenta", "block/magenta_wool" },
    .{ "light_blue", "block/light_blue_wool" }, .{ "yellow", "block/yellow_wool" }, .{ "lime", "block/lime_wool" },
    .{ "pink", "block/pink_wool" },             .{ "gray", "block/gray_wool" },     .{ "light_gray", "block/light_gray_wool" },
    .{ "cyan", "block/cyan_wool" },             .{ "purple", "block/purple_wool" }, .{ "blue", "block/blue_wool" },
    .{ "brown", "block/brown_wool" },           .{ "green", "block/green_wool" },   .{ "red", "block/red_wool" },
    .{ "black", "block/black_wool" },
});

const head_textures = std.StaticStringMap([]const u8).initComptime(.{
    .{ "skeleton", "entity/skeleton/skeleton" }, .{ "wither_skeleton", "entity/skeleton/wither_skeleton" },
    .{ "zombie", "entity/zombie/zombie" },       .{ "creeper", "entity/creeper/creeper" },
    .{ "piglin", "entity/piglin/piglin" },       .{ "dragon", "entity/enderdragon/dragon" },
    .{ "player", "entity/player/wide/steve" },
});

fn stateProperty(state: []const u8, key: []const u8) ?[]const u8 {
    var parts = std.mem.splitScalar(u8, state, ',');
    while (parts.next()) |part| {
        const eq = std.mem.indexOfScalar(u8, part, '=') orelse continue;
        if (std.mem.eql(u8, part[0..eq], key)) return part[eq + 1 ..];
    }
    return null;
}

fn stateFacing(state: []const u8) model.Dir {
    if (stateProperty(state, "facing")) |value| {
        if (std.mem.eql(u8, value, "north")) return .north;
        if (std.mem.eql(u8, value, "east")) return .east;
        if (std.mem.eql(u8, value, "west")) return .west;
        if (std.mem.eql(u8, value, "up")) return .up;
        if (std.mem.eql(u8, value, "down")) return .down;
        return .south;
    }
    // Standing signs, banners and heads use a 16-step clockwise rotation.
    if (stateProperty(state, "rotation")) |value| {
        const step = std.fmt.parseInt(u8, value, 10) catch return .south;
        return switch (((step + 2) / 4) % 4) {
            0 => .south,
            1 => .west,
            2 => .north,
            else => .east,
        };
    }
    return .south;
}

fn familyPrefix(name: []const u8, suffix: []const u8) ?[]const u8 {
    if (!std.mem.endsWith(u8, name, suffix)) return null;
    return name[0 .. name.len - suffix.len];
}

fn generatedSpecialTexture(arena: std.mem.Allocator, full_name: []const u8, special: SpecialBlockModel) !?SpecialTexture {
    const name = model.stripNs(full_name);
    const path = switch (special.kind) {
        .bed => try std.fmt.allocPrint(arena, "block/{s}_{s}_up", .{
            name,
            if (special.head_part) "head" else "foot",
        }),
        .sign => blk: {
            const wood = familyPrefix(name, "_wall_sign") orelse familyPrefix(name, "_sign") orelse return null;
            break :blk try std.fmt.allocPrint(arena, "block/{s}_sign", .{wood});
        },
        .hanging_sign => blk: {
            const wood = familyPrefix(name, "_wall_hanging_sign") orelse familyPrefix(name, "_hanging_sign") orelse return null;
            break :blk try std.fmt.allocPrint(arena, "block/{s}_hanging_sign", .{wood});
        },
        else => return null,
    };
    return .{ .path = path, .region = full_tile_region };
}

fn chestTexture(name: []const u8, state: []const u8) ?[]const u8 {
    const base: []const u8 = if (std.mem.eql(u8, name, "chest"))
        "entity/chest/normal"
    else if (std.mem.eql(u8, name, "trapped_chest"))
        "entity/chest/trapped"
    else if (std.mem.eql(u8, name, "ender_chest"))
        return "entity/chest/ender"
    else if (copperColor(name, "copper_chest")) |_| blk: {
        var stage = name[0 .. name.len - "copper_chest".len];
        if (std.mem.startsWith(u8, stage, "waxed_")) stage = stage["waxed_".len..];
        if (std.mem.eql(u8, stage, "exposed_")) break :blk "entity/chest/copper_exposed";
        if (std.mem.eql(u8, stage, "weathered_")) break :blk "entity/chest/copper_weathered";
        if (std.mem.eql(u8, stage, "oxidized_")) break :blk "entity/chest/copper_oxidized";
        break :blk "entity/chest/copper";
    } else return null;
    const chest_type = stateProperty(state, "type") orelse "single";
    if (std.mem.eql(u8, chest_type, "left")) {
        if (std.mem.eql(u8, base, "entity/chest/normal")) return "entity/chest/normal_left";
        if (std.mem.eql(u8, base, "entity/chest/trapped")) return "entity/chest/trapped_left";
        if (std.mem.eql(u8, base, "entity/chest/copper")) return "entity/chest/copper_left";
        if (std.mem.eql(u8, base, "entity/chest/copper_exposed")) return "entity/chest/copper_exposed_left";
        if (std.mem.eql(u8, base, "entity/chest/copper_weathered")) return "entity/chest/copper_weathered_left";
        if (std.mem.eql(u8, base, "entity/chest/copper_oxidized")) return "entity/chest/copper_oxidized_left";
    }
    if (std.mem.eql(u8, chest_type, "right")) {
        if (std.mem.eql(u8, base, "entity/chest/normal")) return "entity/chest/normal_right";
        if (std.mem.eql(u8, base, "entity/chest/trapped")) return "entity/chest/trapped_right";
        if (std.mem.eql(u8, base, "entity/chest/copper")) return "entity/chest/copper_right";
        if (std.mem.eql(u8, base, "entity/chest/copper_exposed")) return "entity/chest/copper_exposed_right";
        if (std.mem.eql(u8, base, "entity/chest/copper_weathered")) return "entity/chest/copper_weathered_right";
        if (std.mem.eql(u8, base, "entity/chest/copper_oxidized")) return "entity/chest/copper_oxidized_right";
    }
    return base;
}

fn specialBlockModel(full_name: []const u8, state: []const u8) ?SpecialBlockModel {
    const name = model.stripNs(full_name);
    const facing = stateFacing(state);
    if (chestTexture(name, state)) |path| return .{
        .texture = path,
        .region = .{ .x = 14, .y = 33, .w = 14, .h = 10, .reference_w = 64, .reference_h = 64 },
        .facing = facing,
        .inset = 1.0 / 16.0,
        .height = 14.0 / 16.0,
        .kind = .chest,
        .chest_part = if (stateProperty(state, "type")) |part|
            if (std.mem.eql(u8, part, "left")) .left else if (std.mem.eql(u8, part, "right")) .right else .single
        else
            .single,
    };
    if (familyPrefix(name, "_bed")) |dye| if (bed_textures.get(dye)) |path| return .{
        .texture = path,
        .region = .{ .x = 6, .y = 28, .w = 16, .h = 16, .reference_w = 64, .reference_h = 64 },
        .facing = facing,
        .inset = 0.5 / 16.0,
        .height = 9.0 / 16.0,
        .kind = .bed,
        .head_part = if (stateProperty(state, "part")) |part| std.mem.eql(u8, part, "head") else false,
    };
    const hanging_suffixes = [_][]const u8{ "_wall_hanging_sign", "_hanging_sign" };
    for (hanging_suffixes) |suffix| if (familyPrefix(name, suffix)) |wood| if (hanging_sign_textures.get(wood)) |path| return .{
        .texture = path,
        .region = .{ .x = 2, .y = 12, .w = 14, .h = 10, .reference_w = 64, .reference_h = 32 },
        .facing = facing,
        .inset = 2.0 / 16.0,
        .height = 1.0,
        .kind = .hanging_sign,
        .wall_mounted = std.mem.eql(u8, suffix, "_wall_hanging_sign"),
        .attached = if (stateProperty(state, "attached")) |value| std.mem.eql(u8, value, "true") else false,
    };
    const sign_suffixes = [_][]const u8{ "_wall_sign", "_sign" };
    for (sign_suffixes) |suffix| if (familyPrefix(name, suffix)) |wood| if (sign_textures.get(wood)) |path| return .{
        .texture = path,
        .region = .{ .x = 2, .y = 2, .w = 24, .h = 12, .reference_w = 64, .reference_h = 32 },
        .facing = facing,
        .inset = 2.0 / 16.0,
        .height = 1.0,
        .kind = .sign,
        .wall_mounted = std.mem.eql(u8, suffix, "_wall_sign"),
    };
    if (familyPrefix(name, "_wall_banner") orelse familyPrefix(name, "_banner")) |dye| if (banner_textures.get(dye)) |path| return .{
        .texture = path,
        // Wool is an ordinary block tile, not a packed entity sheet. Sample
        // the entire image so vanilla and HD resource-pack textures both scale.
        .region = full_tile_region,
        .facing = facing,
        .inset = 6.5 / 16.0,
        .height = 1.0,
        .kind = .banner,
        .wall_mounted = std.mem.endsWith(u8, name, "_wall_banner"),
    };
    if (std.mem.endsWith(u8, name, "_skull") or std.mem.endsWith(u8, name, "_head")) {
        const suffix: []const u8 = if (std.mem.endsWith(u8, name, "_skull")) "_skull" else "_head";
        var mob = name[0 .. name.len - suffix.len];
        const wall_mounted = std.mem.endsWith(u8, mob, "_wall");
        if (wall_mounted) mob = mob[0 .. mob.len - "_wall".len];
        if (head_textures.get(mob)) |path| return .{
            .texture = path,
            .region = if (std.mem.eql(u8, mob, "dragon"))
                .{ .x = 16, .y = 0, .w = 16, .h = 16, .reference_w = 256, .reference_h = 256 }
            else
                .{ .x = 8, .y = 8, .w = 8, .h = 8, .reference_w = 64, .reference_h = if (std.mem.eql(u8, mob, "skeleton") or std.mem.eql(u8, mob, "wither_skeleton") or std.mem.eql(u8, mob, "creeper")) 32 else 64 },
            .facing = facing,
            .inset = 4.0 / 16.0,
            .height = 0.5,
            .kind = .head,
            .wall_mounted = wall_mounted,
        };
    }
    if (familyPrefix(name, "_shulker_box")) |dye| if (shulker_textures.get(dye)) |path| return .{
        .texture = path,
        .region = .{ .x = 16, .y = 0, .w = 16, .h = 12, .reference_w = 64, .reference_h = 64 },
        .facing = facing,
        .inset = 1.0 / 16.0,
        .height = 1.0,
        .kind = .shulker,
    };
    if (std.mem.eql(u8, name, "shulker_box")) return .{
        .texture = "entity/shulker/shulker",
        .region = .{ .x = 16, .y = 0, .w = 16, .h = 12, .reference_w = 64, .reference_h = 64 },
        .facing = facing,
        .inset = 1.0 / 16.0,
        .height = 1.0,
        .kind = .shulker,
    };
    if (std.mem.eql(u8, name, "decorated_pot")) return .{
        .texture = "entity/decorated_pot/decorated_pot_side",
        .region = .{ .x = 0, .y = 0, .w = 16, .h = 16, .reference_w = 16, .reference_h = 16 },
        .facing = facing,
        .inset = 3.0 / 16.0,
        .height = 1.0,
        .kind = .pot,
    };
    if (std.mem.eql(u8, name, "conduit")) return .{
        .texture = "entity/conduit/base",
        .region = .{ .x = 0, .y = 0, .w = 16, .h = 16, .reference_w = 32, .reference_h = 16 },
        .facing = facing,
        .inset = 5.0 / 16.0,
        .height = 11.0 / 16.0,
        .kind = .conduit,
    };
    if (copperColor(name, "copper_golem_statue")) |_| {
        var stage = name[0 .. name.len - "copper_golem_statue".len];
        if (std.mem.startsWith(u8, stage, "waxed_")) stage = stage["waxed_".len..];
        const path: []const u8 = if (std.mem.eql(u8, stage, "exposed_"))
            "entity/copper_golem/exposed_copper_golem"
        else if (std.mem.eql(u8, stage, "weathered_"))
            "entity/copper_golem/weathered_copper_golem"
        else if (std.mem.eql(u8, stage, "oxidized_"))
            "entity/copper_golem/oxidized_copper_golem"
        else
            "entity/copper_golem/copper_golem";
        const alternate: ?[]const u8 = if (std.mem.eql(u8, stage, "exposed_"))
            "entity/copper_golem/copper_golem_exposed"
        else if (std.mem.eql(u8, stage, "weathered_"))
            "entity/copper_golem/copper_golem_weathered"
        else if (std.mem.eql(u8, stage, "oxidized_"))
            "entity/copper_golem/copper_golem_oxidized"
        else
            null;
        return .{
            .texture = path,
            .alternate_texture = alternate,
            .region = .{ .x = 16, .y = 20, .w = 16, .h = 20, .reference_w = 64, .reference_h = 64 },
            .facing = facing,
            .inset = 3.0 / 16.0,
            .height = 1.0,
            .kind = .golem,
            .golem_pose = if (stateProperty(state, "copper_golem_pose")) |pose|
                if (std.mem.eql(u8, pose, "sitting"))
                    .sitting
                else if (std.mem.eql(u8, pose, "running"))
                    .running
                else if (std.mem.eql(u8, pose, "star"))
                    .star
                else
                    .standing
            else
                .standing,
        };
    }
    return null;
}

/// Approximate stand-in for a block whose visuals live in a block-entity
/// renderer (no model elements). Curated colors/heights for the common,
/// visually significant ones; null leaves the block invisible (correct for
/// markers like light or structure_void, which also resolve to no geometry).
const EntityBox = struct { color: [3]u8, height: f32, inset: f32 = 0 };

/// Vanilla `DyeColor` texture colours. Sixteen beds, banners and shulker boxes
/// differ *only* by their dye, so a single colour per family turns a built-up
/// base into a uniform smear — this is what makes them read as themselves.
const dye_colors = std.StaticStringMap([3]u8).initComptime(.{
    .{ "white", [3]u8{ 0xF9, 0xFF, 0xFE } },      .{ "orange", [3]u8{ 0xF9, 0x80, 0x1D } },
    .{ "magenta", [3]u8{ 0xC7, 0x4E, 0xBD } },    .{ "light_blue", [3]u8{ 0x3A, 0xB3, 0xDA } },
    .{ "yellow", [3]u8{ 0xFE, 0xD8, 0x3D } },     .{ "lime", [3]u8{ 0x80, 0xC7, 0x1F } },
    .{ "pink", [3]u8{ 0xF3, 0x8B, 0xAA } },       .{ "gray", [3]u8{ 0x47, 0x4F, 0x52 } },
    .{ "light_gray", [3]u8{ 0x9D, 0x9D, 0x97 } }, .{ "cyan", [3]u8{ 0x16, 0x9C, 0x9C } },
    .{ "purple", [3]u8{ 0x89, 0x32, 0xB8 } },     .{ "blue", [3]u8{ 0x3C, 0x44, 0xAA } },
    .{ "brown", [3]u8{ 0x83, 0x54, 0x32 } },      .{ "green", [3]u8{ 0x5E, 0x7C, 0x16 } },
    .{ "red", [3]u8{ 0xB0, 0x2E, 0x26 } },        .{ "black", [3]u8{ 0x1D, 0x1D, 0x21 } },
});

/// Mob heads/skulls, which are otherwise all bone-white.
const skull_colors = std.StaticStringMap([3]u8).initComptime(.{
    .{ "skeleton", [3]u8{ 0xD6, 0xD2, 0xCB } }, .{ "wither_skeleton", [3]u8{ 0x34, 0x34, 0x34 } },
    .{ "zombie", [3]u8{ 0x4C, 0x7F, 0x33 } },   .{ "creeper", [3]u8{ 0x60, 0xAC, 0x5B } },
    .{ "dragon", [3]u8{ 0x24, 0x1C, 0x28 } },   .{ "piglin", [3]u8{ 0xE3, 0x92, 0x8C } },
    .{ "player", [3]u8{ 0xB4, 0x88, 0x64 } },
});

/// Copper oxidation stages, shared by the copper chests and copper golem
/// statues added in the 1.21.9 copper drop.
const copper_colors = std.StaticStringMap([3]u8).initComptime(.{
    .{ "", [3]u8{ 0xC0, 0x6C, 0x50 } },           .{ "exposed_", [3]u8{ 0x9C, 0x7A, 0x65 } },
    .{ "weathered_", [3]u8{ 0x6E, 0x9A, 0x74 } }, .{ "oxidized_", [3]u8{ 0x4F, 0xA4, 0x7B } },
});

/// The dye in a `<dye>_<suffix>` block name, or null if either half doesn't fit.
fn dyedColor(name: []const u8, suffix: []const u8) ?[3]u8 {
    if (!std.mem.endsWith(u8, name, suffix)) return null;
    return dye_colors.get(name[0 .. name.len - suffix.len]);
}

/// The oxidation colour of a `[waxed_][stage_]copper_<thing>` block name, or
/// null when `name` isn't that thing.
fn copperColor(name: []const u8, suffix: []const u8) ?[3]u8 {
    if (!std.mem.endsWith(u8, name, suffix)) return null;
    var stage = name[0 .. name.len - suffix.len];
    // Wax only changes whether it oxidizes further, never how it looks.
    if (std.mem.startsWith(u8, stage, "waxed_")) stage = stage["waxed_".len..];
    return copper_colors.get(stage);
}

fn blockEntityBox(name: []const u8) ?EntityBox {
    const b = model.stripNs(name);
    if (std.mem.eql(u8, b, "chest") or std.mem.eql(u8, b, "trapped_chest"))
        return .{ .color = .{ 140, 100, 45 }, .height = 0.875, .inset = 1.0 / 16.0 };
    if (std.mem.eql(u8, b, "ender_chest"))
        return .{ .color = .{ 25, 55, 60 }, .height = 0.875, .inset = 1.0 / 16.0 };
    if (copperColor(b, "copper_chest")) |c| return .{ .color = c, .height = 0.875, .inset = 1.0 / 16.0 };
    if (copperColor(b, "copper_golem_statue")) |c| return .{ .color = c, .height = 1.0, .inset = 3.0 / 16.0 };
    if (dyedColor(b, "_bed")) |c| return .{ .color = c, .height = 0.5625, .inset = 0.5 / 16.0 };
    if (std.mem.endsWith(u8, b, "_bed"))
        return .{ .color = .{ 180, 60, 60 }, .height = 0.5625, .inset = 0.5 / 16.0 };
    if (std.mem.endsWith(u8, b, "sign"))
        return .{ .color = .{ 120, 95, 60 }, .height = 1.0, .inset = 2.0 / 16.0 };
    if (dyedColor(b, "_wall_banner") orelse dyedColor(b, "_banner")) |c|
        return .{ .color = c, .height = 1.0, .inset = 6.5 / 16.0 };
    if (std.mem.endsWith(u8, b, "banner"))
        return .{ .color = .{ 205, 205, 205 }, .height = 1.0, .inset = 6.5 / 16.0 };
    if (std.mem.endsWith(u8, b, "_skull") or std.mem.endsWith(u8, b, "_head")) {
        const kind = b[0 .. b.len - (if (std.mem.endsWith(u8, b, "_skull")) "_skull".len else "_head".len)];
        // `_wall_skull`/`_wall_head` name the same mob mounted sideways.
        const mob = if (std.mem.endsWith(u8, kind, "_wall")) kind[0 .. kind.len - "_wall".len] else kind;
        return .{ .color = skull_colors.get(mob) orelse .{ 225, 220, 200 }, .height = 0.5, .inset = 4.0 / 16.0 };
    }
    if (dyedColor(b, "_shulker_box")) |c| return .{ .color = c, .height = 1.0, .inset = 1.0 / 16.0 };
    if (std.mem.endsWith(u8, b, "shulker_box"))
        return .{ .color = .{ 150, 105, 160 }, .height = 1.0, .inset = 1.0 / 16.0 };
    if (std.mem.eql(u8, b, "decorated_pot"))
        return .{ .color = .{ 160, 90, 60 }, .height = 1.0, .inset = 3.0 / 16.0 };
    if (std.mem.eql(u8, b, "conduit"))
        return .{ .color = .{ 130, 180, 170 }, .height = 0.5, .inset = 5.0 / 16.0 };
    // The portal surfaces are drawn by an entity renderer as a near-black
    // starfield; leaving them invisible opens a hole through a stronghold's
    // floor into the terrain below.
    if (std.mem.eql(u8, b, "end_portal")) return .{ .color = .{ 10, 8, 20 }, .height = 0.75 };
    if (std.mem.eql(u8, b, "end_gateway")) return .{ .color = .{ 10, 8, 20 }, .height = 1.0 };
    return null;
}

test "block-entity stand-ins keep each block recognizable" {
    // Dyed families: the dye is the only thing that distinguishes them.
    try std.testing.expectEqual([3]u8{ 0x3C, 0x44, 0xAA }, blockEntityBox("minecraft:blue_bed").?.color);
    try std.testing.expectEqual([3]u8{ 0x5E, 0x7C, 0x16 }, blockEntityBox("minecraft:green_banner").?.color);
    try std.testing.expectEqual([3]u8{ 0x5E, 0x7C, 0x16 }, blockEntityBox("minecraft:green_wall_banner").?.color);
    try std.testing.expectEqual([3]u8{ 0xFE, 0xD8, 0x3D }, blockEntityBox("minecraft:yellow_shulker_box").?.color);
    // An undyed shulker box is still the vanilla purple one.
    try std.testing.expectEqual([3]u8{ 150, 105, 160 }, blockEntityBox("minecraft:shulker_box").?.color);

    // Copper chests and golem statues (1.21.9) rendered as nothing at all
    // before they were listed here; wax doesn't change the colour.
    try std.testing.expectEqual([3]u8{ 0xC0, 0x6C, 0x50 }, blockEntityBox("minecraft:copper_chest").?.color);
    try std.testing.expectEqual([3]u8{ 0x4F, 0xA4, 0x7B }, blockEntityBox("minecraft:oxidized_copper_chest").?.color);
    try std.testing.expectEqual(
        blockEntityBox("minecraft:weathered_copper_chest").?.color,
        blockEntityBox("minecraft:waxed_weathered_copper_chest").?.color,
    );
    try std.testing.expectEqual([3]u8{ 0x9C, 0x7A, 0x65 }, blockEntityBox("minecraft:exposed_copper_golem_statue").?.color);

    // Skulls by mob, wall-mounted or not.
    try std.testing.expectEqual([3]u8{ 0x4C, 0x7F, 0x33 }, blockEntityBox("minecraft:zombie_head").?.color);
    try std.testing.expectEqual([3]u8{ 0x4C, 0x7F, 0x33 }, blockEntityBox("minecraft:zombie_wall_head").?.color);
    try std.testing.expectEqual([3]u8{ 0x34, 0x34, 0x34 }, blockEntityBox("minecraft:wither_skeleton_skull").?.color);

    // Future or modded special families must never regress to a full-cell cube
    // that visually merges with adjacent blocks.
    try std.testing.expect(blockEntityBox("example:new_wood_sign").?.inset > 0);

    // Markers stay invisible: they have no geometry in game either.
    try std.testing.expect(blockEntityBox("minecraft:barrier") == null);
    try std.testing.expect(blockEntityBox("minecraft:structure_void") == null);
    try std.testing.expect(blockEntityBox("minecraft:moving_piston") == null);
}

test "special block models are textured, state-aware, and never full-cell cubes" {
    const single = specialBlockModel("minecraft:chest", "facing=east,type=single,waterlogged=false").?;
    try std.testing.expectEqualStrings("entity/chest/normal", single.texture);
    try std.testing.expectEqual(model.Dir.east, single.facing);
    try std.testing.expect(single.inset > 0 and single.height < 1);

    const left = specialBlockModel("minecraft:trapped_chest", "facing=north,type=left,waterlogged=false").?;
    try std.testing.expectEqualStrings("entity/chest/trapped_left", left.texture);
    try std.testing.expectEqual(model.Dir.north, left.facing);
    try std.testing.expectEqual(ChestPart.left, left.chest_part);
    const right = specialBlockModel("minecraft:chest", "facing=south,type=right").?;
    try std.testing.expectEqual(ChestPart.right, right.chest_part);

    const bed = specialBlockModel("minecraft:blue_bed", "facing=south,occupied=false,part=head").?;
    try std.testing.expectEqualStrings("entity/bed/blue", bed.texture);
    try std.testing.expectEqual(model.Dir.south, bed.facing);
    try std.testing.expect(bed.head_part);
    const bed_foot = specialBlockModel("minecraft:blue_bed", "facing=south,occupied=false,part=foot").?;
    try std.testing.expect(!bed_foot.head_part);
    try std.testing.expect(bed.height < single.height);

    const sign = specialBlockModel("minecraft:spruce_wall_sign", "facing=west,waterlogged=false").?;
    try std.testing.expectEqualStrings("entity/signs/spruce", sign.texture);
    try std.testing.expectEqual(model.Dir.west, sign.facing);
    try std.testing.expectEqual(texture.Region{ .x = 2, .y = 2, .w = 24, .h = 12, .reference_w = 64, .reference_h = 32 }, sign.region);

    const hanging = specialBlockModel("minecraft:oak_hanging_sign", "rotation=3,attached=false").?;
    try std.testing.expectEqual(texture.Region{ .x = 2, .y = 12, .w = 14, .h = 10, .reference_w = 64, .reference_h = 32 }, hanging.region);
    try std.testing.expect(!hanging.attached);
    const attached_hanging = specialBlockModel("minecraft:oak_hanging_sign", "rotation=3,attached=true").?;
    try std.testing.expect(attached_hanging.attached);

    const banner = specialBlockModel("minecraft:blue_wall_banner", "facing=north").?;
    try std.testing.expectEqual(full_tile_region, banner.region);

    const shulker = specialBlockModel("minecraft:yellow_shulker_box", "facing=up").?;
    try std.testing.expectEqualStrings("entity/shulker/shulker_yellow", shulker.texture);
    try std.testing.expectEqual(texture.Region{ .x = 16, .y = 0, .w = 16, .h = 12, .reference_w = 64, .reference_h = 64 }, shulker.region);
    try std.testing.expectEqual(model.Dir.up, shulker.facing);
    const downward_shulker = specialBlockModel("minecraft:yellow_shulker_box", "facing=down").?;
    try std.testing.expectEqual(model.Dir.down, downward_shulker.facing);

    const dragon = specialBlockModel("minecraft:dragon_head", "rotation=0").?;
    try std.testing.expectEqual(texture.Region{ .x = 16, .y = 0, .w = 16, .h = 16, .reference_w = 256, .reference_h = 256 }, dragon.region);

    const golem = specialBlockModel("minecraft:weathered_copper_golem_statue", "facing=south,copper_golem_pose=standing").?;
    try std.testing.expectEqualStrings("entity/copper_golem/weathered_copper_golem", golem.texture);
    try std.testing.expectEqualStrings("entity/copper_golem/copper_golem_weathered", golem.alternate_texture.?);
    try std.testing.expectEqual(GolemPose.standing, golem.golem_pose);
    const star_golem = specialBlockModel("minecraft:weathered_copper_golem_statue", "facing=south,copper_golem_pose=star").?;
    try std.testing.expectEqual(GolemPose.star, star_golem.golem_pose);

    // Every visible zero-element vanilla family must take the textured path.
    const covered = [_]struct { name: []const u8, state: []const u8 }{
        .{ .name = "minecraft:chest", .state = "facing=south,type=single" },
        .{ .name = "minecraft:ender_chest", .state = "facing=north" },
        .{ .name = "minecraft:oxidized_copper_chest", .state = "facing=east,type=right" },
        .{ .name = "minecraft:red_bed", .state = "facing=west,part=foot" },
        .{ .name = "minecraft:oak_sign", .state = "rotation=3" },
        .{ .name = "minecraft:oak_hanging_sign", .state = "attached=false,rotation=3" },
        .{ .name = "minecraft:white_banner", .state = "rotation=3" },
        .{ .name = "minecraft:blue_wall_banner", .state = "facing=north" },
        .{ .name = "minecraft:zombie_head", .state = "rotation=3" },
        .{ .name = "minecraft:wither_skeleton_wall_skull", .state = "facing=east" },
        .{ .name = "minecraft:shulker_box", .state = "facing=up" },
        .{ .name = "minecraft:decorated_pot", .state = "facing=south" },
        .{ .name = "minecraft:conduit", .state = "waterlogged=true" },
        .{ .name = "minecraft:weathered_copper_golem_statue", .state = "facing=south,copper_golem_pose=standing" },
    };
    for (covered) |case| try std.testing.expect(specialBlockModel(case.name, case.state) != null);

    // Renderer-only markers remain intentionally absent rather than becoming a
    // colored fallback cube.
    try std.testing.expect(specialBlockModel("minecraft:barrier", "") == null);
    try std.testing.expect(specialBlockModel("minecraft:structure_void", "") == null);
    try std.testing.expect(specialBlockModel("minecraft:moving_piston", "") == null);
}

test "beds and signs support the per-block textures used by newer clients" {
    var arena_inst = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_inst.deinit();
    const a = arena_inst.allocator();

    const bed = specialBlockModel("minecraft:blue_bed", "facing=south,part=head").?;
    try std.testing.expectEqualStrings(
        "block/blue_bed_head_up",
        (try generatedSpecialTexture(a, "minecraft:blue_bed", bed)).?.path,
    );

    const wall_sign = specialBlockModel("minecraft:spruce_wall_sign", "facing=west").?;
    try std.testing.expectEqualStrings(
        "block/spruce_sign",
        (try generatedSpecialTexture(a, "minecraft:spruce_wall_sign", wall_sign)).?.path,
    );

    const hanging = specialBlockModel("minecraft:oak_wall_hanging_sign", "facing=north").?;
    try std.testing.expectEqualStrings(
        "block/oak_hanging_sign",
        (try generatedSpecialTexture(a, "minecraft:oak_wall_hanging_sign", hanging)).?.path,
    );
}

test "special blocks survive resolver failures without full-cell fallback" {
    var arena_inst = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_inst.deinit();
    const a = arena_inst.allocator();
    const io = std.testing.io;
    const missing_root = "this/path/intentionally/does/not/exist";
    const resolver: model.Resolver = .{ .arena = a, .io = io, .root = missing_root };
    var tex = try texture.Builder.init(a, io, missing_root);

    const chest = try bake(a, "minecraft:chest", "facing=south,type=single", resolver, &tex);
    try std.testing.expect(!chest.occluder);
    try std.testing.expectEqual(@as(usize, 18), chest.faces.len);
    for (chest.faces) |face| for (face.verts) |vertex| {
        const p = vertex.pos;
        try std.testing.expect(p[0] != 0 or p[1] != 0 or p[2] != 0);
    };

    const future_sign = try bake(a, "example:new_wood_sign", "facing=south", resolver, &tex);
    try std.testing.expect(!future_sign.occluder);
    try std.testing.expectEqual(@as(usize, 6), future_sign.faces.len);
    var min_x: f32 = 1;
    var max_x: f32 = 0;
    var min_z: f32 = 1;
    var max_z: f32 = 0;
    for (future_sign.faces) |face| for (face.verts) |vertex| {
        min_x = @min(min_x, vertex.pos[0]);
        max_x = @max(max_x, vertex.pos[0]);
        min_z = @min(min_z, vertex.pos[2]);
        max_z = @max(max_z, vertex.pos[2]);
    };
    try std.testing.expect(min_x > 0 and max_x < 1 and min_z > 0 and max_z < 1);
}

test "special block geometry uses distinct parts instead of generic cubes" {
    const a = std.testing.allocator;
    const cases = [_]struct { kind: SpecialKind, faces: usize }{
        .{ .kind = .chest, .faces = 18 },
        .{ .kind = .bed, .faces = 18 },
        .{ .kind = .sign, .faces = 12 },
        .{ .kind = .hanging_sign, .faces = 18 },
        .{ .kind = .banner, .faces = 12 },
        .{ .kind = .shulker, .faces = 12 },
        .{ .kind = .pot, .faces = 12 },
        .{ .kind = .golem, .faces = 30 },
    };
    for (cases) |case| {
        var baked: std.ArrayList(BakedFace) = .empty;
        defer baked.deinit(a);
        try bakeSpecialBox(a, &baked, 1, .{
            .texture = "unused",
            .region = .{ .x = 0, .y = 0, .w = 1, .h = 1 },
            .inset = 0.1,
            .height = 0.9,
            .kind = case.kind,
        });
        try std.testing.expectEqual(case.faces, baked.items.len);
    }

    var chest: std.ArrayList(BakedFace) = .empty;
    defer chest.deinit(a);
    try bakeSpecialBox(a, &chest, 1, .{
        .texture = "unused",
        .region = .{ .x = 0, .y = 0, .w = 1, .h = 1 },
        .inset = 0.1,
        .height = 0.9,
        .kind = .chest,
        .facing = .south,
    });
    for (chest.items[12..18]) |face| for (face.verts) |vertex|
        try std.testing.expect(vertex.pos[2] > 0.9);

    var left_half: std.ArrayList(BakedFace) = .empty;
    defer left_half.deinit(a);
    try bakeSpecialBox(a, &left_half, 1, .{
        .texture = "unused",
        .region = .{ .x = 0, .y = 0, .w = 1, .h = 1 },
        .inset = 0.1,
        .height = 0.9,
        .kind = .chest,
        .chest_part = .left,
    });
    var right_half: std.ArrayList(BakedFace) = .empty;
    defer right_half.deinit(a);
    try bakeSpecialBox(a, &right_half, 1, .{
        .texture = "unused",
        .region = .{ .x = 0, .y = 0, .w = 1, .h = 1 },
        .inset = 0.1,
        .height = 0.9,
        .kind = .chest,
        .chest_part = .right,
    });
    var left_min_x: f32 = 1;
    var right_max_x: f32 = 0;
    for (left_half.items[0..6]) |face| {
        for (face.verts) |vertex| left_min_x = @min(left_min_x, vertex.pos[0]);
    }
    for (right_half.items[0..6]) |face| {
        for (face.verts) |vertex| right_max_x = @max(right_max_x, vertex.pos[0]);
    }
    try std.testing.expectApproxEqAbs(@as(f32, 0), left_min_x, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 1), right_max_x, 0.0001);
    for (left_half.items[12..18]) |face| for (face.verts) |vertex|
        try std.testing.expect(vertex.pos[0] <= 1.0 / 16.0);
    for (right_half.items[12..18]) |face| for (face.verts) |vertex|
        try std.testing.expect(vertex.pos[0] >= 15.0 / 16.0);

    var down_shulker: std.ArrayList(BakedFace) = .empty;
    defer down_shulker.deinit(a);
    try bakeSpecialBox(a, &down_shulker, 1, .{
        .texture = "unused",
        .region = .{ .x = 0, .y = 0, .w = 1, .h = 1 },
        .inset = 0.1,
        .height = 1,
        .kind = .shulker,
        .facing = .down,
    });
    for (down_shulker.items[0..6]) |face| for (face.verts) |vertex|
        try std.testing.expect(vertex.pos[1] >= 0.5);

    var north_shulker: std.ArrayList(BakedFace) = .empty;
    defer north_shulker.deinit(a);
    try bakeSpecialBox(a, &north_shulker, 1, .{
        .texture = "unused",
        .region = .{ .x = 0, .y = 0, .w = 1, .h = 1 },
        .inset = 0.1,
        .height = 1,
        .kind = .shulker,
        .facing = .north,
    });
    for (north_shulker.items[0..6]) |face| for (face.verts) |vertex|
        try std.testing.expect(vertex.pos[2] >= 0.5);

    var wall_hanging: std.ArrayList(BakedFace) = .empty;
    defer wall_hanging.deinit(a);
    try bakeSpecialBox(a, &wall_hanging, 1, .{
        .texture = "unused",
        .region = .{ .x = 0, .y = 0, .w = 1, .h = 1 },
        .inset = 0.1,
        .height = 1,
        .kind = .hanging_sign,
        .wall_mounted = true,
        .facing = .south,
    });
    try std.testing.expectEqual(@as(usize, 24), wall_hanging.items.len);
    for (wall_hanging.items[6..12]) |face| for (face.verts) |vertex| {
        try std.testing.expect(vertex.pos[1] >= 14.0 / 16.0);
        try std.testing.expect(vertex.pos[2] >= 6.0 / 16.0 and vertex.pos[2] <= 10.0 / 16.0);
    };

    var conduit: std.ArrayList(BakedFace) = .empty;
    defer conduit.deinit(a);
    try bakeSpecialBox(a, &conduit, 1, .{
        .texture = "unused",
        .region = .{ .x = 0, .y = 0, .w = 1, .h = 1 },
        .inset = 5.0 / 16.0,
        .height = 11.0 / 16.0,
        .kind = .conduit,
    });
    for (conduit.items) |face| for (face.verts) |vertex|
        try std.testing.expect(vertex.pos[1] >= 5.0 / 16.0 and vertex.pos[1] <= 11.0 / 16.0);

    var star_golem: std.ArrayList(BakedFace) = .empty;
    defer star_golem.deinit(a);
    try bakeSpecialBox(a, &star_golem, 1, .{
        .texture = "unused",
        .region = .{ .x = 0, .y = 0, .w = 1, .h = 1 },
        .inset = 3.0 / 16.0,
        .height = 1,
        .kind = .golem,
        .golem_pose = .star,
    });
    try std.testing.expectEqual(@as(usize, 36), star_golem.items.len);
    var raised_arm = false;
    for (star_golem.items[24..]) |face| {
        for (face.verts) |vertex|
            raised_arm = raised_arm or vertex.pos[1] >= 15.0 / 16.0;
    }
    try std.testing.expect(raised_arm);
}

const SpecialCuboid = struct { lo: [3]f32, hi: [3]f32 };

fn specialCullFace(cuboid: SpecialCuboid, dir: model.Dir, xrot: u16, yrot: u16) ?model.Dir {
    const touches_boundary = switch (dir) {
        .down => cuboid.lo[1] == 0,
        .up => cuboid.hi[1] == 1,
        .north => cuboid.lo[2] == 0,
        .south => cuboid.hi[2] == 1,
        .west => cuboid.lo[0] == 0,
        .east => cuboid.hi[0] == 1,
    };
    return if (touches_boundary) rotateDir(dir, xrot, yrot, 0) else null;
}

test "special cuboids cull only rotated cell-boundary faces" {
    const inset: SpecialCuboid = .{ .lo = .{ 0.25, 0.25, 0.25 }, .hi = .{ 0.75, 0.75, 0.75 } };
    for (std.enums.values(model.Dir)) |dir|
        try std.testing.expectEqual(@as(?model.Dir, null), specialCullFace(inset, dir, 0, 0));

    const boundary: SpecialCuboid = .{ .lo = .{ 0, 0, 0.25 }, .hi = .{ 0.5, 0.75, 1 } };
    try std.testing.expectEqual(model.Dir.down, specialCullFace(boundary, .down, 0, 90).?);
    try std.testing.expectEqual(model.Dir.west, specialCullFace(boundary, .south, 0, 90).?);
    try std.testing.expectEqual(model.Dir.north, specialCullFace(boundary, .west, 0, 90).?);
    try std.testing.expectEqual(@as(?model.Dir, null), specialCullFace(boundary, .up, 0, 90));
    try std.testing.expectEqual(@as(?model.Dir, null), specialCullFace(boundary, .north, 0, 90));
    try std.testing.expectEqual(@as(?model.Dir, null), specialCullFace(boundary, .east, 0, 90));
}

fn appendOrientedCuboid(
    arena: std.mem.Allocator,
    list: *std.ArrayList(BakedFace),
    layer: f32,
    cuboid: SpecialCuboid,
    xrot: u16,
    yrot: u16,
) !void {
    for (tex_faces) |tf| {
        var bf: BakedFace = .{
            .verts = undefined,
            .layer = layer,
            .tint = .none,
            .cull = specialCullFace(cuboid, tf.dir, xrot, yrot),
            .ao = false,
        };
        for (0..4) |i| {
            const cs = tf.corners[i];
            var p = [3]f32{
                if (cs[0] == 1) cuboid.hi[0] else cuboid.lo[0],
                if (cs[1] == 1) cuboid.hi[1] else cuboid.lo[1],
                if (cs[2] == 1) cuboid.hi[2] else cuboid.lo[2],
            };
            var n = [3]f32{ @floatFromInt(tf.n[0]), @floatFromInt(tf.n[1]), @floatFromInt(tf.n[2]) };
            rotate(&p, &n, xrot, yrot, 0);
            bf.verts[i] = .{
                .pos = p,
                .uv = .{ @floatFromInt(tf.uvsel[i][0]), @floatFromInt(tf.uvsel[i][1]) },
                .n = .{ quantNormal(n[0]), quantNormal(n[1]), quantNormal(n[2]) },
            };
        }
        try list.append(arena, bf);
    }
}

fn appendSpecialCuboid(
    arena: std.mem.Allocator,
    list: *std.ArrayList(BakedFace),
    layer: f32,
    cuboid: SpecialCuboid,
    yrot: u16,
) !void {
    return appendOrientedCuboid(arena, list, layer, cuboid, 0, yrot);
}

fn bakeSpecialBox(arena: std.mem.Allocator, list: *std.ArrayList(BakedFace), layer: f32, special: SpecialBlockModel) !void {
    const u: f32 = 1.0 / 16.0;
    const yrot: u16 = switch (special.facing) {
        .south => 0,
        .west => 90,
        .north => 180,
        .east => 270,
        else => 0,
    };
    const whole: SpecialCuboid = .{
        .lo = .{ special.inset, 0, special.inset },
        .hi = .{ 1.0 - special.inset, special.height, 1.0 - special.inset },
    };
    switch (special.kind) {
        .box => try appendSpecialCuboid(arena, list, layer, whole, yrot),
        .conduit => try appendSpecialCuboid(arena, list, layer, .{
            .lo = .{ 5 * u, 5 * u, 5 * u },
            .hi = .{ 11 * u, 11 * u, 11 * u },
        }, yrot),
        .chest => {
            // Double-chest halves meet at their connected edge while retaining
            // the one-pixel outer inset. Their one-pixel latch halves join into
            // one centered two-pixel latch instead of duplicating the hardware.
            const x0: f32 = if (special.chest_part == .left) 0 else u;
            const x1: f32 = if (special.chest_part == .right) 1 else 15 * u;
            const latch_x0: f32 = switch (special.chest_part) {
                .single => 7 * u,
                .left => 0,
                .right => 15 * u,
            };
            const latch_x1: f32 = switch (special.chest_part) {
                .single => 9 * u,
                .left => u,
                .right => 1,
            };
            try appendSpecialCuboid(arena, list, layer, .{ .lo = .{ x0, 0, u }, .hi = .{ x1, 10 * u, 15 * u } }, yrot);
            try appendSpecialCuboid(arena, list, layer, .{ .lo = .{ x0, 10 * u, u }, .hi = .{ x1, 14 * u, 15 * u } }, yrot);
            try appendSpecialCuboid(arena, list, layer, .{ .lo = .{ latch_x0, 7 * u, 14.75 * u }, .hi = .{ latch_x1, 12 * u, 15.75 * u } }, yrot);
        },
        .bed => {
            try appendSpecialCuboid(arena, list, layer, .{ .lo = .{ 0, 3 * u, 0 }, .hi = .{ 1, 9 * u, 1 } }, yrot);
            const leg_z0: f32 = if (special.head_part) 13 * u else u;
            const leg_z1: f32 = if (special.head_part) 15 * u else 3 * u;
            try appendSpecialCuboid(arena, list, layer, .{ .lo = .{ u, 0, leg_z0 }, .hi = .{ 3 * u, 3 * u, leg_z1 } }, yrot);
            try appendSpecialCuboid(arena, list, layer, .{ .lo = .{ 13 * u, 0, leg_z0 }, .hi = .{ 15 * u, 3 * u, leg_z1 } }, yrot);
        },
        .sign => {
            const board = if (special.wall_mounted)
                SpecialCuboid{ .lo = .{ 2 * u, 4 * u, 14.5 * u }, .hi = .{ 14 * u, 13 * u, 15.5 * u } }
            else
                SpecialCuboid{ .lo = .{ 2 * u, 7 * u, 7.5 * u }, .hi = .{ 14 * u, 16 * u, 8.5 * u } };
            try appendSpecialCuboid(arena, list, layer, board, yrot);
            if (!special.wall_mounted)
                try appendSpecialCuboid(arena, list, layer, .{ .lo = .{ 7 * u, 0, 7 * u }, .hi = .{ 9 * u, 7 * u, 9 * u } }, yrot);
        },
        .hanging_sign => {
            try appendSpecialCuboid(arena, list, layer, .{ .lo = .{ u, 3 * u, 7 * u }, .hi = .{ 15 * u, 12 * u, 9 * u } }, yrot);
            if (special.wall_mounted) {
                // Wall variants use the vanilla-style horizontal mounting bar
                // with two short hangers; they do not use the ceiling sign's
                // attached/unattached chain state.
                try appendSpecialCuboid(arena, list, layer, .{ .lo = .{ 0, 14 * u, 6 * u }, .hi = .{ 1, 1, 10 * u } }, yrot);
                try appendSpecialCuboid(arena, list, layer, .{ .lo = .{ 2 * u, 10 * u, 7.5 * u }, .hi = .{ 5 * u, 14 * u, 8.5 * u } }, yrot);
                try appendSpecialCuboid(arena, list, layer, .{ .lo = .{ 12 * u, 10 * u, 7.5 * u }, .hi = .{ 15 * u, 14 * u, 8.5 * u } }, yrot);
            } else if (special.attached) {
                // Attached signs use a rigid cap and central hanger; unattached
                // signs hang from two separated vertical chains.
                try appendSpecialCuboid(arena, list, layer, .{ .lo = .{ 2 * u, 12 * u, 7.5 * u }, .hi = .{ 14 * u, 14 * u, 8.5 * u } }, yrot);
                try appendSpecialCuboid(arena, list, layer, .{ .lo = .{ 7 * u, 14 * u, 7.5 * u }, .hi = .{ 9 * u, 16 * u, 8.5 * u } }, yrot);
            } else {
                try appendSpecialCuboid(arena, list, layer, .{ .lo = .{ 2 * u, 12 * u, 7.5 * u }, .hi = .{ 4 * u, 16 * u, 8.5 * u } }, yrot);
                try appendSpecialCuboid(arena, list, layer, .{ .lo = .{ 12 * u, 12 * u, 7.5 * u }, .hi = .{ 14 * u, 16 * u, 8.5 * u } }, yrot);
            }
        },
        .banner => {
            const cloth = if (special.wall_mounted)
                SpecialCuboid{ .lo = .{ 2 * u, 3 * u, 14.5 * u }, .hi = .{ 14 * u, 15 * u, 15.5 * u } }
            else
                SpecialCuboid{ .lo = .{ 2 * u, 3 * u, 7.5 * u }, .hi = .{ 14 * u, 15 * u, 8.5 * u } };
            try appendSpecialCuboid(arena, list, layer, cloth, yrot);
            if (!special.wall_mounted)
                try appendSpecialCuboid(arena, list, layer, .{ .lo = .{ 7.5 * u, 0, 7.5 * u }, .hi = .{ 8.5 * u, 1, 8.5 * u } }, yrot);
        },
        .head => {
            const head = if (special.wall_mounted)
                SpecialCuboid{ .lo = .{ 4 * u, 4 * u, 8 * u }, .hi = .{ 12 * u, 12 * u, 16 * u } }
            else
                SpecialCuboid{ .lo = .{ 4 * u, 0, 4 * u }, .hi = .{ 12 * u, 8 * u, 12 * u } };
            try appendSpecialCuboid(arena, list, layer, head, yrot);
        },
        .shulker => {
            const xrot: u16 = switch (special.facing) {
                .up => 0,
                .down => 180,
                else => 90,
            };
            const axis_yrot: u16 = switch (special.facing) {
                .north => 0,
                .east => 90,
                .south => 180,
                .west => 270,
                else => 0,
            };
            try appendOrientedCuboid(arena, list, layer, .{ .lo = .{ u, 0, u }, .hi = .{ 15 * u, 8 * u, 15 * u } }, xrot, axis_yrot);
            try appendOrientedCuboid(arena, list, layer, .{ .lo = .{ u, 8 * u, u }, .hi = .{ 15 * u, 1, 15 * u } }, xrot, axis_yrot);
        },
        .pot => {
            try appendSpecialCuboid(arena, list, layer, .{ .lo = .{ 3 * u, 0, 3 * u }, .hi = .{ 13 * u, 13 * u, 13 * u } }, yrot);
            try appendSpecialCuboid(arena, list, layer, .{ .lo = .{ 5 * u, 13 * u, 5 * u }, .hi = .{ 11 * u, 1, 11 * u } }, yrot);
        },
        .golem => switch (special.golem_pose) {
            .standing => {
                try appendSpecialCuboid(arena, list, layer, .{ .lo = .{ 4 * u, 5 * u, 4 * u }, .hi = .{ 12 * u, 12 * u, 12 * u } }, yrot);
                try appendSpecialCuboid(arena, list, layer, .{ .lo = .{ 5 * u, 12 * u, 5 * u }, .hi = .{ 11 * u, 1, 11 * u } }, yrot);
                try appendSpecialCuboid(arena, list, layer, .{ .lo = .{ 4 * u, 0, 4 * u }, .hi = .{ 7 * u, 5 * u, 7 * u } }, yrot);
                try appendSpecialCuboid(arena, list, layer, .{ .lo = .{ 9 * u, 0, 4 * u }, .hi = .{ 12 * u, 5 * u, 7 * u } }, yrot);
                try appendSpecialCuboid(arena, list, layer, .{ .lo = .{ 2 * u, 7 * u, 7 * u }, .hi = .{ 14 * u, 9 * u, 9 * u } }, yrot);
            },
            .sitting => {
                try appendSpecialCuboid(arena, list, layer, .{ .lo = .{ 4 * u, 3 * u, 4 * u }, .hi = .{ 12 * u, 10 * u, 12 * u } }, yrot);
                try appendSpecialCuboid(arena, list, layer, .{ .lo = .{ 5 * u, 10 * u, 5 * u }, .hi = .{ 11 * u, 15 * u, 11 * u } }, yrot);
                try appendSpecialCuboid(arena, list, layer, .{ .lo = .{ 4 * u, 0, 6 * u }, .hi = .{ 7 * u, 3 * u, 12 * u } }, yrot);
                try appendSpecialCuboid(arena, list, layer, .{ .lo = .{ 9 * u, 0, 6 * u }, .hi = .{ 12 * u, 3 * u, 12 * u } }, yrot);
                try appendSpecialCuboid(arena, list, layer, .{ .lo = .{ 2 * u, 5 * u, 7 * u }, .hi = .{ 14 * u, 7 * u, 9 * u } }, yrot);
            },
            .running => {
                try appendSpecialCuboid(arena, list, layer, .{ .lo = .{ 4 * u, 5 * u, 4 * u }, .hi = .{ 12 * u, 12 * u, 12 * u } }, yrot);
                try appendSpecialCuboid(arena, list, layer, .{ .lo = .{ 5 * u, 12 * u, 5 * u }, .hi = .{ 11 * u, 1, 11 * u } }, yrot);
                try appendSpecialCuboid(arena, list, layer, .{ .lo = .{ 4 * u, 0, u }, .hi = .{ 7 * u, 5 * u, 7 * u } }, yrot);
                try appendSpecialCuboid(arena, list, layer, .{ .lo = .{ 9 * u, 0, 9 * u }, .hi = .{ 12 * u, 5 * u, 15 * u } }, yrot);
                try appendSpecialCuboid(arena, list, layer, .{ .lo = .{ 2 * u, 7 * u, 3 * u }, .hi = .{ 5 * u, 9 * u, 10 * u } }, yrot);
                try appendSpecialCuboid(arena, list, layer, .{ .lo = .{ 11 * u, 7 * u, 6 * u }, .hi = .{ 14 * u, 9 * u, 13 * u } }, yrot);
            },
            .star => {
                try appendSpecialCuboid(arena, list, layer, .{ .lo = .{ 4 * u, 5 * u, 4 * u }, .hi = .{ 12 * u, 12 * u, 12 * u } }, yrot);
                try appendSpecialCuboid(arena, list, layer, .{ .lo = .{ 5 * u, 12 * u, 5 * u }, .hi = .{ 11 * u, 1, 11 * u } }, yrot);
                try appendSpecialCuboid(arena, list, layer, .{ .lo = .{ 4 * u, 0, 4 * u }, .hi = .{ 7 * u, 5 * u, 7 * u } }, yrot);
                try appendSpecialCuboid(arena, list, layer, .{ .lo = .{ 9 * u, 0, 4 * u }, .hi = .{ 12 * u, 5 * u, 7 * u } }, yrot);
                try appendSpecialCuboid(arena, list, layer, .{ .lo = .{ u, 9 * u, 7 * u }, .hi = .{ 4 * u, 15 * u, 9 * u } }, yrot);
                try appendSpecialCuboid(arena, list, layer, .{ .lo = .{ 12 * u, 9 * u, 7 * u }, .hi = .{ 15 * u, 15 * u, 9 * u } }, yrot);
            },
        },
    }
}

/// Bake an inset compatibility stand-in for a renderer-only block whose source
/// entity texture is unavailable. Insetting prevents adjacent unknowns from
/// merging into the solid beams produced by the old full-cell fallback.
fn bakeBox(arena: std.mem.Allocator, list: *std.ArrayList(BakedFace), layer: f32, height: f32, inset: f32) !void {
    try appendSpecialCuboid(arena, list, layer, .{
        .lo = .{ inset, 0, inset },
        .hi = .{ 1.0 - inset, height, 1.0 - inset },
    }, 0);
}

fn bakeFullCube(arena: std.mem.Allocator, list: *std.ArrayList(BakedFace), layer: f32, tint: biome.Tint) !void {
    for (tex_faces) |tf| {
        var bf: BakedFace = .{ .verts = undefined, .layer = layer, .tint = tint, .cull = tf.dir, .ao = true };
        const n = [3]f32{ @floatFromInt(tf.n[0]), @floatFromInt(tf.n[1]), @floatFromInt(tf.n[2]) };
        for (0..4) |i| {
            const cs = tf.corners[i];
            const p = [3]f32{ @floatFromInt(cs[0]), @floatFromInt(cs[1]), @floatFromInt(cs[2]) };
            bf.ao_off[i] = cornerAoOffsets(n, p);
            bf.verts[i] = .{
                .pos = p,
                .uv = .{ @floatFromInt(tf.uvsel[i][0]), @floatFromInt(tf.uvsel[i][1]) },
                .n = tf.n,
            };
        }
        try list.append(arena, bf);
    }
}

/// The three neighbour offsets (side1, side2, corner) for one face corner's AO,
/// in the plane just outside the face. `n` is the (rotated) face normal; `p` the
/// corner position in 0..1 cube space — its side on each tangent axis picks the
/// neighbour direction. Correct for axis-aligned cube faces (the vast majority);
/// approximate for sub-cube elements, which is why AO is gated to cullface faces.
fn cornerAoOffsets(n: [3]f32, p: [3]f32) [3][3]i8 {
    const base = [3]i8{ quantNormal(n[0]), quantNormal(n[1]), quantNormal(n[2]) };
    var du = [3]i8{ 0, 0, 0 };
    var dv = [3]i8{ 0, 0, 0 };
    var have_u = false;
    for (0..3) |a| {
        if (base[a] != 0) continue;
        const sign: i8 = if (p[a] > 0.5) 1 else -1;
        if (!have_u) {
            du[a] = sign;
            have_u = true;
        } else {
            dv[a] = sign;
        }
    }
    return .{ addv(base, du), addv(base, dv), addv(addv(base, du), dv) };
}

fn addv(a: [3]i8, b: [3]i8) [3]i8 {
    return .{ a[0] + b[0], a[1] + b[1], a[2] + b[2] };
}

/// `rgb` is the face's biome tint (shared by all 4 verts); `ao` and `light` are
/// per-vertex — AO brightness in the colour's alpha, packed sky/block light in
/// the normal's spare 4th byte (equal across verts for flat-quality faces).
fn emitBaked(arena: std.mem.Allocator, mesh: *Mesh2, ctx: *const MeshCtx, wx: f32, wy: f32, wz: f32, face: BakedFace, rgb: [3]u8, ao: [4]u8, light: [4]u8, bid: usize, cave: bool) !void {
    const bid_f: f32 = @floatFromInt(bid);
    const blend = ctx.blend_biomes and isBlendable(face.tint);
    const ox = wx - @as(f32, @floatFromInt(ctx.g.min_x));
    const oy = wy - @as(f32, @floatFromInt(ctx.g.min_y));
    const oz = wz - @as(f32, @floatFromInt(ctx.g.min_z));
    for (face.verts, 0..) |v, i| {
        const col = if (blend) blendedTint(ctx, face.tint, ox + v.pos[0], oy + v.pos[1], oz + v.pos[2]) else rgb;
        try mesh.positions.appendSlice(arena, &.{ wx + v.pos[0], wy + v.pos[1], wz + v.pos[2] });
        try mesh.uv.appendSlice(arena, &.{ v.uv[0], v.uv[1] });
        try mesh.layer.append(arena, face.layer);
        try mesh.color.appendSlice(arena, &.{ col[0], col[1], col[2], ao[i] });
        try mesh.normals.appendSlice(arena, &.{ v.n[0], v.n[1], v.n[2], @bitCast(light[i]) });
        try mesh.biome.append(arena, bid_f);
    }
    try mesh.cave.append(arena, cave);
    mesh.vertex_count += 4;
}

/// Extra uv corner cycles that keep a `uvlock` face's texture world-aligned.
/// Only faces parallel to a single-axis rotation need one: the +normal face
/// counter-cycles, the −normal face cycles forward (derived from the corner and
/// uvsel tables and the shared negative-angle rotation convention; the
/// "uvlock keeps faces parallel to the axis world-aligned" test checks it).
/// Faces perpendicular to the axis relocate without spinning. Combined
/// rotations (top-half stairs) are left uncorrected: the cycle model can't
/// express the mirror an x=180 flip introduces.
fn uvLockSteps(dir: model.Dir, xdeg: u16, ydeg: u16, zdeg: u16) usize {
    const xk = (@as(usize, xdeg) / 90) % 4;
    const yk = (@as(usize, ydeg) / 90) % 4;
    const zk = (@as(usize, zdeg) / 90) % 4;
    // Exactly one axis may turn; faces on that axis are (+normal, −normal).
    const turns, const plus: model.Dir, const minus: model.Dir = blk: {
        if (xk == 0 and zk == 0 and yk != 0) break :blk .{ yk, .up, .down };
        if (yk == 0 and zk == 0 and xk != 0) break :blk .{ xk, .east, .west };
        if (xk == 0 and yk == 0 and zk != 0) break :blk .{ zk, .south, .north };
        return 0;
    };
    if (dir == plus) return (4 - turns) % 4;
    if (dir == minus) return turns;
    return 0;
}

fn texFaceFor(dir: model.Dir) TexFace {
    for (tex_faces) |tf| {
        if (tf.dir == dir) return tf;
    }
    return tex_faces[0];
}

fn dirVecF(dir: model.Dir) [3]f32 {
    return switch (dir) {
        .down => .{ 0, -1, 0 },
        .up => .{ 0, 1, 0 },
        .north => .{ 0, 0, -1 },
        .south => .{ 0, 0, 1 },
        .west => .{ -1, 0, 0 },
        .east => .{ 1, 0, 0 },
    };
}

fn vecToDir(v: [3]f32) model.Dir {
    const ax = @abs(v[0]);
    const ay = @abs(v[1]);
    const az = @abs(v[2]);
    if (ax >= ay and ax >= az) return if (v[0] > 0) .east else .west;
    if (ay >= az) return if (v[1] > 0) .up else .down;
    return if (v[2] > 0) .south else .north;
}

/// Rotate a face direction by the model's z/x/y rotation (same convention as
/// the geometry rotation), so cullface stays aligned with the rotated face.
fn rotateDir(dir: model.Dir, xdeg: u16, ydeg: u16, zdeg: u16) model.Dir {
    const xk: u2 = @intCast((xdeg / 90) % 4);
    const yk: u2 = @intCast((ydeg / 90) % 4);
    const zk: u2 = @intCast((zdeg / 90) % 4);
    if (xk == 0 and yk == 0 and zk == 0) return dir;
    var v = dirVecF(dir);
    rotAxis(&v, .z, zk, false);
    rotAxis(&v, .x, xk, false);
    rotAxis(&v, .y, yk, false);
    return vecToDir(v);
}

fn dirOffset(dir: model.Dir) [3]i8 {
    return switch (dir) {
        .down => .{ 0, -1, 0 },
        .up => .{ 0, 1, 0 },
        .north => .{ 0, 0, -1 },
        .south => .{ 0, 0, 1 },
        .west => .{ -1, 0, 0 },
        .east => .{ 1, 0, 0 },
    };
}

fn quantNormal(f: f32) i8 {
    if (f > 0.5) return 1;
    if (f < -0.5) return -1;
    return 0;
}

/// Apply an element-local `rotation` (arbitrary angle about one axis through
/// `origin`) to a vertex position and its normal. `rescale` expands the
/// perpendicular axes by 1/cos(angle) so rotated faces reach the block edges
/// (the cross/plant models rely on this for their diagonal × shape).
fn applyElementRot(p: *[3]f32, n: *[3]f32, rot: model.Rotation) void {
    const ax: u2 = switch (rot.axis) {
        .x => 0,
        .y => 1,
        .z => 2,
    };
    const o = [3]f32{
        @floatCast(rot.origin[0] / 16.0),
        @floatCast(rot.origin[1] / 16.0),
        @floatCast(rot.origin[2] / 16.0),
    };
    const ang: f32 = @floatCast(rot.angle * std.math.pi / 180.0);
    const c = @cos(ang);
    const s = @sin(ang);

    var v = [3]f32{ p[0] - o[0], p[1] - o[1], p[2] - o[2] };
    rotAxisAngle(&v, ax, c, s);
    if (rot.rescale and @abs(c) > 1.0e-4) {
        const sc = 1.0 / @abs(c);
        if (ax != 0) v[0] *= sc;
        if (ax != 1) v[1] *= sc;
        if (ax != 2) v[2] *= sc;
    }
    p.* = .{ v[0] + o[0], v[1] + o[1], v[2] + o[2] };
    rotAxisAngle(n, ax, c, s); // direction only — no translate, no rescale
}

/// Rotate a vector about axis `ax` (0=x,1=y,2=z) by (cos, sin).
fn rotAxisAngle(v: *[3]f32, ax: u2, c: f32, s: f32) void {
    switch (ax) {
        0 => {
            const a = v[1] * c - v[2] * s;
            const b = v[1] * s + v[2] * c;
            v[1] = a;
            v[2] = b;
        },
        1 => {
            const a = v[0] * c + v[2] * s;
            const b = -v[0] * s + v[2] * c;
            v[0] = a;
            v[2] = b;
        },
        2 => {
            const a = v[0] * c - v[1] * s;
            const b = v[0] * s + v[1] * c;
            v[0] = a;
            v[1] = b;
        },
        3 => unreachable,
    }
}

/// Rotate position and normal around the block center (0.5) by the blockstate
/// variant's z, then x, then y rotation (degrees, multiples of 90). Minecraft
/// 26.4 added `z` (icicles use z=180 alone); applying it first extends the
/// existing x-then-y order, but no vanilla state combines z with x or y yet.
fn rotate(p: *[3]f32, n: *[3]f32, xdeg: u16, ydeg: u16, zdeg: u16) void {
    const xk: u2 = @intCast((xdeg / 90) % 4);
    const yk: u2 = @intCast((ydeg / 90) % 4);
    const zk: u2 = @intCast((zdeg / 90) % 4);
    if (xk == 0 and yk == 0 and zk == 0) return;
    rotAxis(p, .z, zk, true);
    rotAxis(n, .z, zk, false);
    rotAxis(p, .x, xk, true);
    rotAxis(n, .x, xk, false);
    rotAxis(p, .y, yk, true);
    rotAxis(n, .y, yk, false);
}

const Axis = enum { x, y, z };
fn rotAxis(v: *[3]f32, axis: Axis, k: u2, recenter: bool) void {
    const c: f32 = if (recenter) 0.5 else 0.0;
    // Work on a local copy centered at origin (normals use c=0).
    var px = v[0] - c;
    var py = v[1] - c;
    var pz = v[2] - c;
    var i: u2 = 0;
    while (i < k) : (i += 1) {
        switch (axis) {
            // Blockstate x+90 tips the model's top toward north: up -> north.
            // Verified against vanilla assets (barrel facing=up is the default
            // model, facing=north is x=90): (x, y, z) -> (x, z, -y).
            .x => {
                const ny = pz;
                const nz = -py;
                py = ny;
                pz = nz;
            },
            // Blockstate y+90 turns the model clockwise seen from above:
            // north -> east (ladder facing=east is y=90 on a north-facing
            // model): (x, y, z) -> (-z, y, x).
            .y => {
                const nx = -pz;
                const nz = px;
                px = nx;
                pz = nz;
            },
            // Blockstate z+90 (26.4+) follows the same negative-angle rule as
            // x and y (vanilla rotates by -angle about each axis):
            // (x, y, z) -> (y, -x, z): up -> east, and z=180 flips up -> down.
            .z => {
                const nx = py;
                const ny = -px;
                px = nx;
                py = ny;
            },
        }
    }
    v[0] = px + c;
    v[1] = py + c;
    v[2] = pz + c;
}

fn isFullCube(parts: []model.ResolvedModel) bool {
    for (parts) |rm| {
        for (rm.elements) |el| {
            if (el.from[0] == 0 and el.from[1] == 0 and el.from[2] == 0 and
                el.to[0] == 16 and el.to[1] == 16 and el.to[2] == 16 and el.faces.len >= 6)
                return true;
        }
    }
    return false;
}

/// Blocks that should NOT occlude their neighbours' faces (you can see past
/// them), so adjacent faces still draw. Leaves are deliberately excluded: they
/// are full cubes and *should* occlude, or a canopy renders every internal
/// alpha-cutout face as overlapping slivers. Their feathery edges still show
/// because outer faces (against air) are never culled.
fn isTransparent(name: []const u8) bool {
    // Water occludes (oceans are otherwise a solid block of internal faces); you
    // see the surface, not the floor — fine for a map. Genuinely see-through
    // blocks (glass, panes, bars) stay non-occluding.
    const needles = [_][]const u8{ "glass", "slime", "honey", "pane", "barrier", "_bars" };
    for (needles) |nd| {
        if (std.mem.indexOf(u8, name, nd) != null) return true;
    }
    return false;
}

test "applyElementRot turns the cross plane diagonal (45deg y, rescale)" {
    // A point on the -x face of the cross plane maps to the block's +z edge.
    var p = [3]f32{ 0.05, 0.5, 0.5 };
    var n = [3]f32{ 0, 0, -1 };
    applyElementRot(&p, &n, .{ .origin = .{ 8, 8, 8 }, .axis = .y, .angle = 45, .rescale = true });
    try std.testing.expectApproxEqAbs(@as(f32, 0.05), p[0], 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), p[1], 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 0.95), p[2], 0.01);
    // The normal rotates with it (now points diagonally), staying unit-ish.
    const len = @sqrt(n[0] * n[0] + n[1] * n[1] + n[2] * n[2]);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), len, 0.01);
}

test "cornerAoOffsets samples the right in-plane neighbours" {
    // Up face (+Y), min corner (x=0,z=0): tangents point toward -x and -z.
    const lo = cornerAoOffsets(.{ 0, 1, 0 }, .{ 0, 1, 0 });
    try std.testing.expectEqual([3]i8{ -1, 1, 0 }, lo[0]); // side along -x
    try std.testing.expectEqual([3]i8{ 0, 1, -1 }, lo[1]); // side along -z
    try std.testing.expectEqual([3]i8{ -1, 1, -1 }, lo[2]); // diagonal corner
    // Up face, max corner (x=1,z=1): tangents point toward +x and +z.
    const hi = cornerAoOffsets(.{ 0, 1, 0 }, .{ 1, 1, 1 });
    try std.testing.expectEqual([3]i8{ 1, 1, 0 }, hi[0]);
    try std.testing.expectEqual([3]i8{ 0, 1, 1 }, hi[1]);
    try std.testing.expectEqual([3]i8{ 1, 1, 1 }, hi[2]);
}

test "rotateDir matches the geometry/normal rotation convention" {
    // Vanilla conventions: x=90 tips up -> north (barrel facing=up is the
    // default model, facing=north is x=90); y=90 turns north -> east (ladder).
    try std.testing.expectEqual(model.Dir.up, rotateDir(.up, 0, 0, 0));
    try std.testing.expectEqual(model.Dir.north, rotateDir(.up, 90, 0, 0));
    try std.testing.expectEqual(model.Dir.east, rotateDir(.north, 0, 90, 0));
    // Cross-check directly against the normal rotation used for geometry.
    for ([_]model.Dir{ .down, .up, .north, .south, .west, .east }) |d| {
        var n = dirVecF(d);
        rotAxis(&n, .x, 1, false);
        rotAxis(&n, .y, 1, false);
        try std.testing.expectEqual(vecToDir(n), rotateDir(d, 90, 90, 0));
    }
    // 26.4's z rotation: icicles hang from the ceiling by default and use
    // z=180 to stand on the floor.
    try std.testing.expectEqual(model.Dir.down, rotateDir(.up, 0, 0, 180));
    try std.testing.expectEqual(model.Dir.east, rotateDir(.up, 0, 0, 90));
    try std.testing.expectEqual(model.Dir.north, rotateDir(.north, 0, 0, 90));
}

test "z rotation turns positions about the block center" {
    // An off-center point on the model's +x side, normal pointing east.
    var p = [3]f32{ 1.0, 0.25, 0.5 };
    var n = [3]f32{ 1, 0, 0 };
    rotate(&p, &n, 0, 0, 90);
    // (x, y, z) -> (y, -x, z) about (0.5, 0.5, 0.5): east -> down.
    try std.testing.expectApproxEqAbs(@as(f32, 0.25), p[0], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), p[1], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), p[2], 1e-6);
    try std.testing.expectEqual(model.Dir.down, vecToDir(n));

    // z=180: a ceiling icicle's tip (bottom center) ends up at the top.
    p = .{ 0.5, 0.0, 0.5 };
    n = .{ 0, -1, 0 };
    rotate(&p, &n, 0, 0, 180);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), p[0], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), p[1], 1e-6);
    try std.testing.expectEqual(model.Dir.up, vecToDir(n));
}

/// World-space direction in which a baked face's texture `u` (and `v`) grows,
/// for a unit face rotated by (x, y, z) with `steps` extra uv corner cycles.
fn faceUvAxes(dir: model.Dir, xdeg: u16, ydeg: u16, zdeg: u16, steps: usize) [2][3]f32 {
    const tf = texFaceFor(dir);
    var axes: [2][3]f32 = .{ .{ 0, 0, 0 }, .{ 0, 0, 0 } };
    for (0..4) |i| {
        const cs = tf.corners[i];
        var p = [3]f32{ @floatFromInt(cs[0]), @floatFromInt(cs[1]), @floatFromInt(cs[2]) };
        var n = dirVecF(dir);
        rotate(&p, &n, xdeg, ydeg, zdeg);
        const uvsel = tf.uvsel[(i + steps) % 4];
        for (0..2) |k| {
            const w: f32 = if (uvsel[k] == 1) 1 else -1;
            for (0..3) |c| axes[k][c] += w * p[c];
        }
    }
    return axes;
}

test "uvlock keeps faces parallel to the axis world-aligned" {
    const Case = struct { faces: [2]model.Dir, x: u16, y: u16, z: u16 };
    const cases = [_]Case{
        .{ .faces = .{ .up, .down }, .x = 0, .y = 90, .z = 0 },
        .{ .faces = .{ .east, .west }, .x = 90, .y = 0, .z = 0 },
        .{ .faces = .{ .north, .south }, .x = 0, .y = 0, .z = 90 },
    };
    for (cases) |c| {
        for (1..4) |k| {
            const q: u16 = @intCast(k);
            const x = c.x * q;
            const y = c.y * q;
            const z = c.z * q;
            for (c.faces) |dir| {
                // A face parallel to the axis stays put, and its texture
                // should read exactly as it does unrotated.
                try std.testing.expectEqual(dir, rotateDir(dir, x, y, z));
                const want = faceUvAxes(dir, 0, 0, 0, 0);
                const got = faceUvAxes(dir, x, y, z, uvLockSteps(dir, x, y, z));
                for (0..2) |a| for (0..3) |i|
                    try std.testing.expectApproxEqAbs(want[a][i], got[a][i], 1e-5);
            }
        }
    }
}

test "greedyMerge covers a uniform field with one rectangle" {
    const a = std.testing.allocator;
    const U = 3;
    const V = 2;
    const k = GKey{ .id = 1, .biome = 0, .ao = .{ 255, 255, 255, 255 }, .light = .{ 240, 240, 240, 240 } };
    var present = @as([U * V]bool, @splat(true));
    var keys = @as([U * V]GKey, @splat(k));
    var used = @as([U * V]bool, @splat(false));
    var out: std.ArrayList(Rect) = .empty;
    defer out.deinit(a);
    try greedyMerge(&present, &keys, &used, U, V, &out, a);
    try std.testing.expectEqual(@as(usize, 1), out.items.len);
    try std.testing.expectEqual(@as(usize, 3), out.items[0].w);
    try std.testing.expectEqual(@as(usize, 2), out.items[0].h);
}

test "greedyMerge splits on differing keys" {
    const a = std.testing.allocator;
    const U = 2;
    const V = 2;
    const k1 = GKey{ .id = 1, .biome = 0, .ao = .{ 255, 255, 255, 255 }, .light = .{ 240, 240, 240, 240 } };
    const k2 = GKey{ .id = 2, .biome = 0, .ao = .{ 255, 255, 255, 255 }, .light = .{ 240, 240, 240, 240 } };
    var present = @as([4]bool, @splat(true));
    var keys = [_]GKey{ k1, k1, k1, k2 }; // row 0 uniform; row 1 splits at (1,1)
    var used = @as([4]bool, @splat(false));
    var out: std.ArrayList(Rect) = .empty;
    defer out.deinit(a);
    try greedyMerge(&present, &keys, &used, U, V, &out, a);
    try std.testing.expectEqual(@as(usize, 3), out.items.len);
}

test "greedyMerge skips absent cells" {
    const a = std.testing.allocator;
    const U = 2;
    const V = 1;
    const k = GKey{ .id = 1, .biome = 0, .ao = .{ 255, 255, 255, 255 }, .light = .{ 240, 240, 240, 240 } };
    var present = [_]bool{ false, true };
    var keys = [_]GKey{ k, k };
    var used = @as([2]bool, @splat(false));
    var out: std.ArrayList(Rect) = .empty;
    defer out.deinit(a);
    try greedyMerge(&present, &keys, &used, U, V, &out, a);
    try std.testing.expectEqual(@as(usize, 1), out.items.len);
    try std.testing.expectEqual(@as(usize, 1), out.items[0].u);
    try std.testing.expectEqual(@as(usize, 1), out.items[0].w);
}

test "single solid cell yields 6 culled-free faces" {
    const a = std.testing.allocator;
    var ids = [_]u16{1};
    var names = [_][]const u8{ "", "minecraft:stone" };
    const g: grid.Grid = .{
        .sx = 1,
        .sy = 1,
        .sz = 1,
        .min_x = 0,
        .min_y = 0,
        .min_z = 0,
        .ids = &ids,
        .names = &names,
    };
    var mesh = try build(a, g);
    defer {
        mesh.positions.deinit(a);
        mesh.colors.deinit(a);
        mesh.normals.deinit(a);
        mesh.indices.deinit(a);
    }
    try std.testing.expectEqual(@as(u32, 24), mesh.vertex_count); // 6 faces * 4
    try std.testing.expectEqual(@as(usize, 36), mesh.indices.items.len); // 6 * 6
    try std.testing.expectEqual(@as(usize, 12), mesh.triangleCount());
}

test "two adjacent cells cull their shared faces" {
    const a = std.testing.allocator;
    var ids = [_]u16{ 1, 1 };
    var names = [_][]const u8{ "", "minecraft:stone" };
    const g: grid.Grid = .{
        .sx = 2,
        .sy = 1,
        .sz = 1,
        .min_x = 0,
        .min_y = 0,
        .min_z = 0,
        .ids = &ids,
        .names = &names,
    };
    var mesh = try build(a, g);
    defer {
        mesh.positions.deinit(a);
        mesh.colors.deinit(a);
        mesh.normals.deinit(a);
        mesh.indices.deinit(a);
    }
    // 12 faces total minus the 2 shared interior faces = 10 quads.
    try std.testing.expectEqual(@as(u32, 10), mesh.quadCount());
}

test "blendedTint ramps linearly between two biome cells" {
    const a = std.testing.allocator;
    const nkind = @as(usize, biome.Tint.count);
    const gk = @backingInt(biome.Tint.grass);
    // Two biome cells in X (bsx=2): cell 0 -> biome id 1 (black), cell 1 -> id 2 (red).
    var biome_ids = [_]u16{ 1, 2 };
    // tint_colors rows for biome ids 0,1,2; only the grass column matters here.
    const tint = try a.alloc([3]u8, 3 * nkind);
    defer a.free(tint);
    @memset(tint, .{ 0, 0, 0 });
    tint[1 * nkind + gk] = .{ 0, 0, 0 };
    tint[2 * nkind + gk] = .{ 100, 0, 0 };
    const g: grid.Grid = .{
        .sx = 8,
        .sy = 4,
        .sz = 4,
        .min_x = 0,
        .min_y = 0,
        .min_z = 0,
        .ids = &.{},
        .names = &.{},
        .bsx = 2,
        .bsy = 1,
        .bsz = 1,
        .biome_ids = &biome_ids,
    };
    const ctx: MeshCtx = .{
        .g = g,
        .cache = &.{},
        .id_occluder = &.{},
        .is_water = &.{},
        .is_lava = &.{},
        .waterish = &.{},
        .tint_colors = tint,
        .nkind = nkind,
        .quality = .flat,
        .blend_biomes = true,
        .fluid_level = &.{},
        .greedy_faces = &.{},
        .interior = grid.Interior.full(g),
        .cave_y = null,
    };
    // Cell centres sit at block 2 and 6; the midpoint (block 4) is the 50% blend.
    try std.testing.expectEqual(@as(u8, 0), blendedTint(&ctx, .grass, 2, 0, 0)[0]);
    try std.testing.expectEqual(@as(u8, 100), blendedTint(&ctx, .grass, 6, 0, 0)[0]);
    try std.testing.expectEqual(@as(u8, 50), blendedTint(&ctx, .grass, 4, 0, 0)[0]);
    // Past the edge the nearest cell is held (no bleed to biome 0/black beyond).
    try std.testing.expectEqual(@as(u8, 0), blendedTint(&ctx, .grass, 0, 0, 0)[0]);
    try std.testing.expectEqual(@as(u8, 100), blendedTint(&ctx, .grass, 8, 0, 0)[0]);
}

test "greedy pass emits only interior cells (apron feeds reads, not geometry)" {
    // meshGreedyDir allocates scratch it never frees (arena-per-region in prod).
    var arena_inst = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_inst.deinit();
    const a = arena_inst.allocator();
    // A 4×1×4 slab of one block; interior = the middle 2×2. The up-faces of the
    // 4 interior cells merge into ONE 2×2 quad positioned inside the interior;
    // the 12 apron cells emit nothing.
    var ids = @as([16]u16, @splat(1));
    var names = [_][]const u8{ "", "minecraft:stone" };
    const g: grid.Grid = .{
        .sx = 4,
        .sy = 1,
        .sz = 4,
        .min_x = 0,
        .min_y = 0,
        .min_z = 0,
        .ids = &ids,
        .names = &names,
    };
    // Hand-baked full up-face (unit square at y=1), greedy-eligible.
    const up = dirIndex(.up);
    var faces_buf = [_]BakedFace{.{
        .verts = .{
            .{ .pos = .{ 0, 1, 0 }, .uv = .{ 0, 0 }, .n = .{ 0, 1, 0 } },
            .{ .pos = .{ 0, 1, 1 }, .uv = .{ 0, 1 }, .n = .{ 0, 1, 0 } },
            .{ .pos = .{ 1, 1, 1 }, .uv = .{ 1, 1 }, .n = .{ 0, 1, 0 } },
            .{ .pos = .{ 1, 1, 0 }, .uv = .{ 1, 0 }, .n = .{ 0, 1, 0 } },
        },
        .layer = 0,
        .tint = .none,
        .cull = .up,
        .ao = false,
        .greedy = true,
        .ao_off = @splat(.{ .{ 0, 1, 0 }, .{ 0, 1, 0 }, .{ 0, 1, 0 } }),
    }};
    var cache = [_]?Cached{ null, .{ .faces = &faces_buf, .occluder = true } };
    var greedy_faces = [_][6]i16{ .{ -1, -1, -1, -1, -1, -1 }, .{ -1, -1, -1, -1, -1, -1 } };
    greedy_faces[1][up] = 0;
    const nkind = @as(usize, biome.Tint.count);
    const tint = try a.alloc([3]u8, 1 * nkind); // only biome id 0 present
    @memset(tint, .{ 255, 255, 255 });
    var id_occluder = [_]bool{ false, true };
    const ctx: MeshCtx = .{
        .g = g,
        .cache = &cache,
        .id_occluder = &id_occluder,
        .is_water = &.{ false, false },
        .is_lava = &.{ false, false },
        .waterish = &.{ false, false },
        .tint_colors = tint,
        .nkind = nkind,
        .quality = .flat,
        .blend_biomes = false,
        .fluid_level = &.{ -1, -1 },
        .greedy_faces = &greedy_faces,
        .interior = .{ .x0 = 1, .z0 = 1, .x1 = 3, .z1 = 3 },
        .cave_y = null,
    };
    var out: Mesh2 = .{};
    var out_lm_mesh: Mesh2 = .{};
    var out_lm: LmPartial = .{};
    try meshGreedyDir(&ctx, a, &out, &out_lm_mesh, &out_lm, up);
    try std.testing.expectEqual(@as(u32, 4), out.vertex_count); // one merged quad
    // Every vertex lies within the interior box [1,3]×[1,3] (world == grid here).
    var i: usize = 0;
    while (i < out.vertex_count) : (i += 1) {
        const px = out.positions.items[i * 3 + 0];
        const pz = out.positions.items[i * 3 + 2];
        try std.testing.expect(px >= 1 and px <= 3);
        try std.testing.expect(pz >= 1 and pz <= 3);
    }
}

test "greedy pass classifies sky-lit vs cave-dark faces (flat mode fragments at the boundary)" {
    var arena_inst = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_inst.deinit();
    const a = arena_inst.allocator();
    // Stone floor at y=0, air at y=1; the air over x=1 is sky-lit, over x=2
    // pitch dark. Flat-light merge keys include the light, so the up-faces
    // fragment into a lit rect and a dark rect — the dark one must be flagged
    // cave, the lit one surface.
    var ids = @as([16]u16, @splat(1)) ++ @as([16]u16, @splat(0));
    var light = @as([32]u8, @splat(0));
    for (1..3) |z| {
        light[(1 * 4 + z) * 4 + 1] = 0xF0; // x=1: open sky
        light[(1 * 4 + z) * 4 + 2] = 0x00; // x=2: cave-dark
    }
    var names = [_][]const u8{ "", "minecraft:stone" };
    const g: grid.Grid = .{ .sx = 4, .sy = 2, .sz = 4, .min_x = 0, .min_y = 0, .min_z = 0, .ids = &ids, .names = &names, .light = &light };
    const up = dirIndex(.up);
    var faces_buf = [_]BakedFace{.{
        .verts = .{
            .{ .pos = .{ 0, 1, 0 }, .uv = .{ 0, 0 }, .n = .{ 0, 1, 0 } },
            .{ .pos = .{ 0, 1, 1 }, .uv = .{ 0, 1 }, .n = .{ 0, 1, 0 } },
            .{ .pos = .{ 1, 1, 1 }, .uv = .{ 1, 1 }, .n = .{ 0, 1, 0 } },
            .{ .pos = .{ 1, 1, 0 }, .uv = .{ 1, 0 }, .n = .{ 0, 1, 0 } },
        },
        .layer = 0,
        .tint = .none,
        .cull = .up,
        .ao = false,
        .greedy = true,
        .ao_off = @splat(.{ .{ 0, 1, 0 }, .{ 0, 1, 0 }, .{ 0, 1, 0 } }),
    }};
    var cache = [_]?Cached{ null, .{ .faces = &faces_buf, .occluder = true } };
    var greedy_faces = [_][6]i16{ .{ -1, -1, -1, -1, -1, -1 }, .{ -1, -1, -1, -1, -1, -1 } };
    greedy_faces[1][up] = 0;
    const nkind = @as(usize, biome.Tint.count);
    const tint = try a.alloc([3]u8, 1 * nkind);
    @memset(tint, .{ 255, 255, 255 });
    var id_occluder = [_]bool{ false, true };
    const ctx: MeshCtx = .{
        .g = g,
        .cache = &cache,
        .id_occluder = &id_occluder,
        .is_water = &.{ false, false },
        .is_lava = &.{ false, false },
        .waterish = &.{ false, false },
        .tint_colors = tint,
        .nkind = nkind,
        .quality = .flat,
        .blend_biomes = false,
        .fluid_level = &.{ -1, -1 },
        .greedy_faces = &greedy_faces,
        .interior = .{ .x0 = 1, .z0 = 1, .x1 = 3, .z1 = 3 },
        .cave_y = null,
    };
    var out: Mesh2 = .{};
    var out_lm_mesh: Mesh2 = .{};
    var out_lm: LmPartial = .{};
    try meshGreedyDir(&ctx, a, &out, &out_lm_mesh, &out_lm, up);
    // Two 1×2 rects (light differs along x), one flag per quad, dark second.
    try std.testing.expectEqual(@as(u32, 8), out.vertex_count);
    try std.testing.expectEqualSlices(bool, &.{ false, true }, out.cave.items);
}

test "partitionCaveTail moves cave quads to a stable tail (lmuv range included)" {
    var arena_inst = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_inst.deinit();
    const a = arena_inst.allocator();
    // Three quads tagged by their layer value (10, 20, 30); the middle one is
    // surface, the outer two cave. All three sit in the lmuv-bearing tail
    // (lm_base = 0) so the lmuv stream must follow the permutation too.
    var m: Mesh2 = .{};
    for (0..3) |q| {
        const tag: f32 = @floatFromInt((q + 1) * 10);
        for (0..4) |_| {
            try m.positions.appendSlice(a, &.{ tag, 0, 0 });
            try m.uv.appendSlice(a, &.{ tag, tag });
            try m.layer.append(a, tag);
            try m.color.appendSlice(a, &.{ 1, 2, 3, 4 });
            try m.normals.appendSlice(a, &.{ 0, 1, 0, 0 });
            try m.biome.append(a, tag);
            try m.lmuv.appendSlice(a, &.{ @intFromFloat(tag), @intFromFloat(tag + 1) });
        }
        try m.cave.append(a, q != 1);
        m.vertex_count += 4;
    }
    const boundary = try partitionCaveTail(&m, 0, 3, 0);
    // One surface quad → the boundary is vertex 4.
    try std.testing.expectEqual(@as(u32, 4), boundary);
    // Order is now [20, 10, 30]: surface first, then the cave quads in their
    // original relative order (stable).
    try std.testing.expectEqualSlices(f32, &.{ 20, 10, 30 }, &.{ m.layer.items[0], m.layer.items[4], m.layer.items[8] });
    try std.testing.expectEqual(@as(f32, 20), m.positions.items[0]);
    try std.testing.expectEqual(@as(f32, 10), m.positions.items[12]);
    try std.testing.expectEqual(@as(u16, 20), m.lmuv.items[0]);
    try std.testing.expectEqual(@as(u16, 11), m.lmuv.items[9]);
    try std.testing.expectEqualSlices(bool, &.{ false, true, true }, m.cave.items);
    // Ranges that end before lm_base leave the lmuv stream alone.
    const head_only = try partitionCaveTail(&m, 0, 1, 1);
    try std.testing.expectEqual(@as(u32, 4), head_only);
}

test "atlas mode: a merged rect yields one (w+1)x(h+1) lightmap patch + local lmuv" {
    var arena_inst = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_inst.deinit();
    const a = arena_inst.allocator();
    // A 4×2×4 grid: stone floor (y=0), air above (y=1) whose BLOCK light ramps
    // along x — so the floor's merged up-face has a light gradient and must
    // take the atlas path (uniform rects would elide themselves).
    var ids = @as([16]u16, @splat(1)) ++ @as([16]u16, @splat(0));
    var light = @as([32]u8, @splat(0xF0));
    for (0..4) |z| {
        for (0..4) |x| light[(1 * 4 + z) * 4 + x] = (15 << 4) | @as(u8, @intCast(x * 3));
    }
    var names = [_][]const u8{ "", "minecraft:stone" };
    const g: grid.Grid = .{ .sx = 4, .sy = 2, .sz = 4, .min_x = 0, .min_y = 0, .min_z = 0, .ids = &ids, .names = &names, .light = &light };
    const up = dirIndex(.up);
    var faces_buf = [_]BakedFace{.{
        .verts = .{
            .{ .pos = .{ 0, 1, 0 }, .uv = .{ 0, 0 }, .n = .{ 0, 1, 0 } },
            .{ .pos = .{ 0, 1, 1 }, .uv = .{ 0, 1 }, .n = .{ 0, 1, 0 } },
            .{ .pos = .{ 1, 1, 1 }, .uv = .{ 1, 1 }, .n = .{ 0, 1, 0 } },
            .{ .pos = .{ 1, 1, 0 }, .uv = .{ 1, 0 }, .n = .{ 0, 1, 0 } },
        },
        .layer = 0,
        .tint = .none,
        .cull = .up,
        .ao = false,
        .greedy = true,
        .ao_off = @splat(.{ .{ 0, 1, 0 }, .{ 0, 1, 0 }, .{ 0, 1, 0 } }),
    }};
    var cache = [_]?Cached{ null, .{ .faces = &faces_buf, .occluder = true } };
    var greedy_faces = [_][6]i16{ .{ -1, -1, -1, -1, -1, -1 }, .{ -1, -1, -1, -1, -1, -1 } };
    greedy_faces[1][up] = 0;
    const nkind = @as(usize, biome.Tint.count);
    const tint = try a.alloc([3]u8, 1 * nkind);
    @memset(tint, .{ 255, 255, 255 });
    var id_occluder = [_]bool{ false, true };
    const ctx: MeshCtx = .{
        .g = g,
        .cache = &cache,
        .id_occluder = &id_occluder,
        .is_water = &.{ false, false },
        .is_lava = &.{ false, false },
        .waterish = &.{ false, false },
        .tint_colors = tint,
        .nkind = nkind,
        .quality = .smooth,
        .blend_biomes = false,
        .fluid_level = &.{ -1, -1 },
        .greedy_faces = &greedy_faces,
        .interior = .{ .x0 = 1, .z0 = 1, .x1 = 3, .z1 = 3 },
        .cave_y = null,
        .atlas = true,
    };
    var out: Mesh2 = .{};
    var out_lm_mesh: Mesh2 = .{};
    var out_lm: LmPartial = .{};
    try meshGreedyDir(&ctx, a, &out, &out_lm_mesh, &out_lm, up);
    // The gradient rect lands in the atlas-lit mesh, not the vertex-lit one.
    try std.testing.expectEqual(@as(u32, 0), out.vertex_count);
    try std.testing.expectEqual(@as(u32, 4), out_lm_mesh.vertex_count);
    // One 2×2-block rect → a 3×3-texel patch, AO channel fully open (255).
    try std.testing.expectEqual(@as(usize, 1), out_lm.rects.items.len);
    try std.testing.expectEqual([2]u16{ 3, 3 }, out_lm.rects.items[0]);
    try std.testing.expectEqual(@as(usize, 3 * 3 * 4), out_lm.patches.items.len);
    try std.testing.expectEqual(@as(u8, 255), out_lm.patches.items[2]); // AO
    // The block-light ramp along x lands in the G channel: blocks x=1,2 → 3·17, 6·17.
    try std.testing.expectEqual(@as(u8, 51), out_lm.patches.items[1]);
    try std.testing.expectEqual(@as(u8, 102), out_lm.patches.items[4 + 1]);
    try std.testing.expectEqual(@as(u8, 255), out_lm.patches.items[0]); // sky 15
    // Rect-local half-texel lmuv per vertex: corners at 0 or 2·w, +1 centre bias.
    try std.testing.expectEqual(@as(usize, 8), out_lm_mesh.lmuv.items.len);
    for (0..4) |vi| {
        const lu = out_lm_mesh.lmuv.items[vi * 2];
        const lv = out_lm_mesh.lmuv.items[vi * 2 + 1];
        try std.testing.expect(lu == 1 or lu == 5);
        try std.testing.expect(lv == 1 or lv == 5);
    }
    // The vertex-stream light/AO are placeholders for atlas-lit quads.
    try std.testing.expectEqual(@as(i8, @bitCast(@as(u8, 255))), out_lm_mesh.normals.items[3]);
}

test "atlas mode: uniform-light rects stay vertex-lit and out of the atlas" {
    var arena_inst = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_inst.deinit();
    const a = arena_inst.allocator();
    // Same slab, but no light data: everything reads open sky — uniform.
    var ids = @as([16]u16, @splat(1));
    var names = [_][]const u8{ "", "minecraft:stone" };
    const g: grid.Grid = .{ .sx = 4, .sy = 1, .sz = 4, .min_x = 0, .min_y = 0, .min_z = 0, .ids = &ids, .names = &names };
    const up = dirIndex(.up);
    var faces_buf = [_]BakedFace{.{
        .verts = .{
            .{ .pos = .{ 0, 1, 0 }, .uv = .{ 0, 0 }, .n = .{ 0, 1, 0 } },
            .{ .pos = .{ 0, 1, 1 }, .uv = .{ 0, 1 }, .n = .{ 0, 1, 0 } },
            .{ .pos = .{ 1, 1, 1 }, .uv = .{ 1, 1 }, .n = .{ 0, 1, 0 } },
            .{ .pos = .{ 1, 1, 0 }, .uv = .{ 1, 0 }, .n = .{ 0, 1, 0 } },
        },
        .layer = 0,
        .tint = .none,
        .cull = .up,
        .ao = false,
        .greedy = true,
        .ao_off = @splat(.{ .{ 0, 1, 0 }, .{ 0, 1, 0 }, .{ 0, 1, 0 } }),
    }};
    var cache = [_]?Cached{ null, .{ .faces = &faces_buf, .occluder = true } };
    var greedy_faces = [_][6]i16{ .{ -1, -1, -1, -1, -1, -1 }, .{ -1, -1, -1, -1, -1, -1 } };
    greedy_faces[1][up] = 0;
    const nkind = @as(usize, biome.Tint.count);
    const tint = try a.alloc([3]u8, 1 * nkind);
    @memset(tint, .{ 255, 255, 255 });
    var id_occluder = [_]bool{ false, true };
    const ctx: MeshCtx = .{
        .g = g,
        .cache = &cache,
        .id_occluder = &id_occluder,
        .is_water = &.{ false, false },
        .is_lava = &.{ false, false },
        .waterish = &.{ false, false },
        .tint_colors = tint,
        .nkind = nkind,
        .quality = .smooth,
        .blend_biomes = false,
        .fluid_level = &.{ -1, -1 },
        .greedy_faces = &greedy_faces,
        .interior = .{ .x0 = 1, .z0 = 1, .x1 = 3, .z1 = 3 },
        .cave_y = null,
        .atlas = true,
    };
    var out: Mesh2 = .{};
    var out_lm_mesh: Mesh2 = .{};
    var out_lm: LmPartial = .{};
    try meshGreedyDir(&ctx, a, &out, &out_lm_mesh, &out_lm, up);
    try std.testing.expectEqual(@as(u32, 4), out.vertex_count);
    try std.testing.expectEqual(@as(u32, 0), out_lm_mesh.vertex_count);
    try std.testing.expectEqual(@as(usize, 0), out_lm.rects.items.len);
    try std.testing.expectEqual(@as(usize, 0), out_lm.patches.items.len); // reclaimed
    try std.testing.expectEqual(@as(usize, 0), out.lmuv.items.len);
    // The uniform light (open sky, no block light) is baked per vertex.
    try std.testing.expectEqual(@as(i8, @bitCast(@as(u8, 0xF0))), out.normals.items[3]);
}

test "fluid level parsing and base height" {
    try std.testing.expectEqual(@as(u8, 0), parseLevel(""));
    try std.testing.expectEqual(@as(u8, 0), parseLevel("waterlogged=true"));
    try std.testing.expectEqual(@as(u8, 3), parseLevel("level=3"));
    try std.testing.expectEqual(@as(u8, 8), parseLevel("level=8,foo=bar"));
    // Source renders at 14/16; falling/full at 1.0; flowing steps down.
    try std.testing.expectApproxEqAbs(@as(f32, 14.0 / 16.0), liquidBaseHeight(0), 1e-6);
    try std.testing.expectEqual(@as(f32, 1.0), liquidBaseHeight(8));
    try std.testing.expectApproxEqAbs(@as(f32, (14.0 - 7.0 * 1.9) / 16.0), liquidBaseHeight(7), 1e-6);
    try std.testing.expect(liquidBaseHeight(1) < liquidBaseHeight(0)); // flowing sits below source
}

test "emitFluid: a lone lava source emits fluid-height geometry, flow-textured sides" {
    var arena_inst = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_inst.deinit();
    const a = arena_inst.allocator();

    // 1×1×1 grid holding a single lava source; everything around is out-of-grid
    // (reads as air), so all 6 faces are exposed.
    var ids = [_]u16{1};
    var lightbuf = [_]u8{0x0F}; // block light 15 (lava's own glow)
    var names = [_][]const u8{ "", "minecraft:lava" };
    const g: grid.Grid = .{
        .sx = 1,
        .sy = 1,
        .sz = 1,
        .min_x = 0,
        .min_y = 0,
        .min_z = 0,
        .ids = &ids,
        .light = &lightbuf,
        .names = &names,
    };
    const nkind = @as(usize, biome.Tint.count);
    const tint = try a.alloc([3]u8, 1 * nkind);
    @memset(tint, .{ 10, 20, 30 });
    const ctx: MeshCtx = .{
        .g = g,
        .cache = &.{},
        .id_occluder = &.{ false, false },
        .is_water = &.{ false, false },
        .is_lava = &.{ false, true },
        .waterish = &.{ false, false },
        .tint_colors = tint,
        .nkind = nkind,
        .lava_layers = .{ .still = 5, .flow = 6 },
        .quality = .flat,
        .blend_biomes = false,
        .fluid_level = &.{ -1, 0 },
        .greedy_faces = &.{},
        .interior = grid.Interior.full(g),
        .cave_y = null,
    };
    var out: Mesh2 = .{};
    try emitFluid(a, &out, &ctx, .lava, 0, 0, 0, 0, 0, 0, 0, false);

    try std.testing.expectEqual(@as(u32, 24), out.vertex_count); // 6 faces
    // Every top vertex sits at the source height 14/16; none at full height.
    var top_verts: usize = 0;
    var i: usize = 0;
    while (i < out.vertex_count) : (i += 1) {
        const py = out.positions.items[i * 3 + 1];
        try std.testing.expect(py == 0.0 or py < 0.9);
        if (py > 0.0) {
            try std.testing.expectApproxEqAbs(@as(f32, 14.0 / 16.0), py, 1e-6);
            top_verts += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 12), top_verts); // top quad + 2 per side face
    // Faces: a flat source top samples the STILL layer; sides the FLOW layer.
    var still_faces: usize = 0;
    var flow_faces: usize = 0;
    var f: usize = 0;
    while (f < 6) : (f += 1) {
        const layer = out.layer.items[f * 4];
        if (layer == 5) still_faces += 1 else if (layer == 6) flow_faces += 1;
        // Untinted (white) + opaque alpha, lit by the cell's own block light 15.
        try std.testing.expectEqual(@as(u8, 255), out.color.items[f * 16 + 0]);
        try std.testing.expectEqual(@as(u8, 255), out.color.items[f * 16 + 3]);
        try std.testing.expectEqual(@as(i8, 0x0F), out.normals.items[f * 16 + 3]);
    }
    try std.testing.expectEqual(@as(usize, 2), still_faces); // flat top + bottom
    try std.testing.expectEqual(@as(usize, 4), flow_faces); // 4 sides
    // Side-face UVs stay in the flow texture's top-left quadrant-ish window:
    // u ∈ {0, .5}, v from (1-h)/2 at the surface down to .5 at the base.
    var k: usize = 0;
    while (k < out.vertex_count) : (k += 1) {
        const u = out.uv.items[k * 2];
        const v = out.uv.items[k * 2 + 1];
        try std.testing.expect(u >= 0.0 and u <= 1.0 and v >= 0.0 and v <= 1.0);
    }
}

test "meshFluidTops: a flat 4x4 water sheet merges into one top quad" {
    var arena_inst = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_inst.deinit();
    const a = arena_inst.allocator();

    // A floating 4×4×1 slab of water sources. Every top corner's 2×2 holds a
    // source (which pins it to 14/16), so the whole sheet is flat and must
    // merge into a single greedy rectangle; sides and bottoms stay per-cell.
    var ids = @as([16]u16, @splat(1));
    var lightbuf = @as([16]u8, @splat(0xF0));
    var names = [_][]const u8{ "", "minecraft:water" };
    const g: grid.Grid = .{
        .sx = 4,
        .sy = 1,
        .sz = 4,
        .min_x = 0,
        .min_y = 0,
        .min_z = 0,
        .ids = &ids,
        .light = &lightbuf,
        .names = &names,
    };
    const nkind = @as(usize, biome.Tint.count);
    const tint = try a.alloc([3]u8, 1 * nkind);
    @memset(tint, .{ 10, 20, 30 });
    const ctx: MeshCtx = .{
        .g = g,
        .cache = &.{},
        .id_occluder = &.{ false, false },
        .is_water = &.{ false, true },
        .is_lava = &.{ false, false },
        .waterish = &.{ false, true },
        .tint_colors = tint,
        .nkind = nkind,
        .water_layers = .{ .still = 3, .flow = 4 },
        .quality = .flat,
        .blend_biomes = false,
        .fluid_level = &.{ -1, 0 },
        .greedy_faces = &.{},
        .id_pure_greedy = &.{ false, false },
        .interior = grid.Interior.full(g),
        .cave_y = null,
        .has_water = true,
    };
    var solid: Mesh2 = .{};
    var fluid: Mesh2 = .{};
    try meshRange(&ctx, 0, 1, a, &solid, &fluid);

    try std.testing.expectEqual(@as(u32, 0), solid.vertex_count);
    // 1 merged top + 16 per-cell bottoms + 16 boundary sides.
    try std.testing.expectEqual(@as(u32, (1 + 16 + 16) * 4), fluid.vertex_count);
    // Exactly one up-facing quad, spanning the full 4×4 footprint at the
    // source height, with UV tiled across the run for repeat-wrap sampling.
    var i: usize = 0;
    var up_verts: usize = 0;
    var max_u: f32 = 0;
    var max_x: f32 = 0;
    while (i < fluid.vertex_count) : (i += 1) {
        if (fluid.normals.items[i * 4 + 1] != 127) continue;
        up_verts += 1;
        try std.testing.expectApproxEqAbs(@as(f32, 14.0 / 16.0), fluid.positions.items[i * 3 + 1], 1e-6);
        max_u = @max(max_u, fluid.uv.items[i * 2]);
        max_x = @max(max_x, fluid.positions.items[i * 3]);
    }
    try std.testing.expectEqual(@as(usize, 4), up_verts);
    try std.testing.expectEqual(@as(f32, 4.0), max_u);
    try std.testing.expectEqual(@as(f32, 4.0), max_x);
}
