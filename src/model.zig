//! Block model resolver.
//!
//! Turns a block name into renderable geometry by walking the vanilla resource
//! pipeline exactly as the game does:
//!
//!   blockstates/<block>.json   -> pick a variant (or multipart parts)
//!     -> models/<model>.json    -> resolve `parent` chain (textures merge,
//!                                  child elements override)
//!     -> resolve `#texture` variable references to real texture paths
//!     -> per-element, per-face: texture, uv, cullface, rotation, tintindex
//!
//! Covers variant + parent + texture + element/face resolution, state-accurate
//! variant selection (block-state Properties -> normalized key), multipart
//! `when` matching, and per-face-orientation uv defaults. All allocations come
//! from `arena`.

const std = @import("std");
const json = std.json;

pub const Dir = enum {
    down,
    up,
    north,
    south,
    east,
    west,

    pub fn parse(s: []const u8) ?Dir {
        const map = .{
            .{ "down", Dir.down },   .{ "up", Dir.up },
            .{ "north", Dir.north }, .{ "south", Dir.south },
            .{ "east", Dir.east },   .{ "west", Dir.west },
            // tolerate legacy spellings
            .{ "bottom", Dir.down }, .{ "top", Dir.up },
        };
        inline for (map) |kv| {
            if (std.mem.eql(u8, s, kv[0])) return kv[1];
        }
        return null;
    }
};

pub const Face = struct {
    dir: Dir,
    /// Final texture path, namespace-stripped, e.g. "block/stone".
    texture: []const u8,
    /// [x1, y1, x2, y2] in 0..16 texel space.
    uv: [4]f64,
    cullface: ?Dir,
    /// Texture rotation in degrees (0/90/180/270).
    rotation: u16,
    /// Biome tint index, or -1 for none.
    tintindex: i32,
};

/// Element-local rotation (`"rotation"` in the model JSON) — a single rotation
/// about one axis through `origin` (model 0..16 space). `rescale` expands the
/// geometry so rotated faces reach the block edges (used by cross/rail models).
pub const Rotation = struct {
    origin: [3]f64,
    axis: enum { x, y, z },
    angle: f64, // degrees (one of -45,-22.5,0,22.5,45 in vanilla)
    rescale: bool,
};

pub const Element = struct {
    from: [3]f64,
    to: [3]f64,
    faces: []Face,
    rotation: ?Rotation = null,
    /// `"shade": false` (vines, cross plants, ladders…) disables the per-face
    /// direction shading — the game renders these at full top-face brightness.
    shade: bool = true,
};

pub const ResolvedModel = struct {
    elements: []Element,
    /// Whole-model rotation from the blockstate variant (degrees).
    x: u16 = 0,
    y: u16 = 0,
    /// Minecraft 26.4+.
    z: u16 = 0,
    uvlock: bool = false,
};

pub const Error = error{
    NotAnObject,
    NoModel,
    ParentLoop,
    BadElement,
} || std.mem.Allocator.Error || std.Io.Dir.ReadFileAllocError || json.ParseError(json.Scanner);

/// A `name\x00state` memo key in scratch storage: on the stack, or on the heap
/// when a long modded state doesn't fit. Memos that outlive a tile probe with
/// this and copy the key into their arena only on a miss.
pub const StateKey = struct {
    buf: [256]u8 = undefined,
    heap: ?[]u8 = null,

    pub fn build(self: *StateKey, name: []const u8, state: []const u8) ![]const u8 {
        if (std.fmt.bufPrint(&self.buf, "{s}\x00{s}", .{ name, state })) |k| return k else |_| {}
        self.heap = try std.fmt.allocPrint(std.heap.smp_allocator, "{s}\x00{s}", .{ name, state });
        return self.heap.?;
    }

    pub fn deinit(self: *StateKey) void {
        if (self.heap) |h| std.heap.smp_allocator.free(h);
    }
};

pub const Resolver = struct {
    arena: std.mem.Allocator,
    io: std.Io,
    /// Absolute path to the `assets/minecraft` directory.
    root: []const u8,
    /// Optional cross-call memo of resolveBlock results, keyed "name\x00state".
    /// A tiled render resolves the same (block, state) pairs for every tile;
    /// with the memo each pair hits the blockstate/model JSON files once per
    /// run instead of once per tile. Results live in `arena`, so the memo's
    /// lifetime must not exceed it.
    memo: ?*std.StringHashMap([]ResolvedModel) = null,
    /// Guards `memo` and `arena` when tiles are meshed on multiple threads.
    /// Shared by every copy of the resolver (the struct is passed by value).
    lock: ?*std.Io.Mutex = null,

    /// Resolve every part of a block into a flat list of ResolvedModels (one per
    /// chosen variant / matching multipart part). `state` is the normalized
    /// block-state key ("axis=x", "facing=north,half=bottom", …); pass "" for the
    /// default. Most blocks yield exactly one model.
    pub fn resolveBlock(self: Resolver, block_name: []const u8, state: []const u8) ![]ResolvedModel {
        if (self.lock) |l| l.lockUncancelable(self.io);
        defer if (self.lock) |l| l.unlock(self.io);
        if (self.memo) |memo| {
            // The memo and its arena outlive every tile (a whole `live`/`server`
            // session), so probe with a scratch key and copy only on a miss.
            var probe: StateKey = .{};
            defer probe.deinit();
            const pk = try probe.build(block_name, state);
            if (memo.get(pk)) |parts| return parts;
            const parts = try self.resolveBlockUncached(block_name, state);
            try memo.put(try self.arena.dupe(u8, pk), parts);
            return parts;
        }
        return self.resolveBlockUncached(block_name, state);
    }

    fn resolveBlockUncached(self: Resolver, block_name: []const u8, state: []const u8) ![]ResolvedModel {
        const name = stripNs(block_name);
        const path = try std.fmt.allocPrint(self.arena, "{s}/blockstates/{s}.json", .{ self.root, name });
        const v = try self.loadJson(path);
        if (v != .object) return error.NotAnObject;
        const obj = v.object;

        var out: std.ArrayList(ResolvedModel) = .empty;

        if (obj.get("variants")) |variants| {
            const chosen = pickVariant(variants, state) orelse return error.NoModel;
            try out.append(self.arena, try self.resolveApply(chosen));
        } else if (obj.get("multipart")) |mp| {
            if (mp == .array) {
                for (mp.array.items) |part| {
                    if (part != .object) continue;
                    if (part.object.get("when")) |w| {
                        if (!matchWhen(w, state)) continue;
                    }
                    const apply = part.object.get("apply") orelse continue;
                    out.append(self.arena, try self.resolveApply(apply)) catch {};
                }
            }
        } else return error.NoModel;

        return out.toOwnedSlice(self.arena);
    }

    /// An "apply"/variant value: an object {model,x,y,z,uvlock} or an array of them
    /// (we take the first). Resolves the referenced model.
    fn resolveApply(self: Resolver, value: json.Value) !ResolvedModel {
        const o = switch (value) {
            .object => value.object,
            .array => if (value.array.items.len > 0 and value.array.items[0] == .object)
                value.array.items[0].object
            else
                return error.NoModel,
            else => return error.NoModel,
        };
        const model_ref = blk: {
            const m = o.get("model") orelse return error.NoModel;
            if (m != .string) return error.NoModel;
            break :blk m.string;
        };

        var g: Gathered = .{ .textures = std.StringHashMap([]const u8).init(self.arena) };
        try self.gather(model_ref, &g, 0);

        const elements = try self.buildElements(g);
        return .{
            .elements = elements,
            .x = @intCast(asInt(o.get("x"), 0)),
            .y = @intCast(asInt(o.get("y"), 0)),
            .z = @intCast(asInt(o.get("z"), 0)),
            .uvlock = asBool(o.get("uvlock"), false),
        };
    }

    const Gathered = struct {
        textures: std.StringHashMap([]const u8),
        elements: ?json.Array = null,
    };

    /// Walk the parent chain. Parent is gathered first so the child overrides it
    /// (textures merge, elements replace).
    fn gather(self: Resolver, ref: []const u8, g: *Gathered, depth: u8) Error!void {
        if (depth > 32) return error.ParentLoop;
        const path = try std.fmt.allocPrint(self.arena, "{s}/models/{s}.json", .{ self.root, stripNs(ref) });
        const v = try self.loadJson(path);
        if (v != .object) return error.NotAnObject;
        const obj = v.object;

        if (obj.get("parent")) |p| {
            if (p == .string) try self.gather(p.string, g, depth + 1);
        }
        if (obj.get("textures")) |t| {
            if (t == .object) {
                var it = t.object.iterator();
                while (it.next()) |e| {
                    // Minecraft 26.2 wraps translucent sprite references in
                    // {"sprite":"...","force_translucent":true}. Older
                    // packs use the string directly. Geometry only needs the
                    // sprite path; PNG alpha already drives Vantage's cutout /
                    // alpha-to-coverage path.
                    if (textureSprite(e.value_ptr.*)) |sprite|
                        try g.textures.put(e.key_ptr.*, sprite);
                }
            }
        }
        if (obj.get("elements")) |e| {
            if (e == .array) g.elements = e.array;
        }
    }

    fn buildElements(self: Resolver, g: Gathered) ![]Element {
        const raw = g.elements orelse return &.{};
        var elements: std.ArrayList(Element) = .empty;
        for (raw.items) |el| {
            if (el != .object) continue;
            const eo = el.object;
            const from = readVec3(eo.get("from")) orelse continue;
            const to = readVec3(eo.get("to")) orelse continue;

            var faces: std.ArrayList(Face) = .empty;
            if (eo.get("faces")) |f| {
                if (f == .object) {
                    var it = f.object.iterator();
                    while (it.next()) |entry| {
                        const dir = Dir.parse(entry.key_ptr.*) orelse continue;
                        if (entry.value_ptr.* != .object) continue;
                        const fo = entry.value_ptr.*.object;

                        const tex_ref = blk: {
                            const t = fo.get("texture") orelse break :blk "";
                            break :blk textureSprite(t) orelse "";
                        };
                        const texture = self.resolveTexture(g.textures, tex_ref, 0) orelse "block/missing";

                        const uv = readVec4(fo.get("uv")) orelse defaultUv(dir, from, to);
                        const cull = blk: {
                            const c = fo.get("cullface") orelse break :blk null;
                            break :blk if (c == .string) Dir.parse(c.string) else null;
                        };
                        try faces.append(self.arena, .{
                            .dir = dir,
                            .texture = texture,
                            .uv = uv,
                            .cullface = cull,
                            .rotation = @intCast(asInt(fo.get("rotation"), 0)),
                            .tintindex = @intCast(asInt(fo.get("tintindex"), -1)),
                        });
                    }
                }
            }
            try elements.append(self.arena, .{
                .from = from,
                .to = to,
                .faces = try faces.toOwnedSlice(self.arena),
                .rotation = readRotation(eo.get("rotation")),
                .shade = asBool(eo.get("shade"), true),
            });
        }
        return elements.toOwnedSlice(self.arena);
    }

    /// Resolve a face's texture reference (e.g. "#all") through the textures map
    /// to a final path.
    ///
    /// The game strips a leading `#` and then looks the name up in the model's
    /// texture slots either way, so a bare slot name is a reference too — and
    /// vanilla ships models that rely on it (`block/heavy_core` binds every
    /// face to `"all"`, no `#`). Slot names never contain a `/`, so a real
    /// texture path can't be mistaken for one.
    fn resolveTexture(self: Resolver, textures: std.StringHashMap([]const u8), ref: []const u8, depth: u8) ?[]const u8 {
        if (depth > 16 or ref.len == 0) return null;
        const key = if (ref[0] == '#') ref[1..] else ref;
        if (std.mem.indexOfScalar(u8, key, '/') == null) {
            if (textures.get(key)) |next| return self.resolveTexture(textures, next, depth + 1);
        }
        if (ref[0] == '#') return null; // an explicit reference to a slot nothing defines
        return stripNs(ref);
    }

    fn loadJson(self: Resolver, path: []const u8) !json.Value {
        const bytes = try std.Io.Dir.cwd().readFileAlloc(self.io, path, self.arena, .unlimited);
        return json.parseFromSliceLeaky(json.Value, self.arena, bytes, .{});
    }
};

/// Read a model texture binding from both resource-pack schemas:
///
///   "all": "minecraft:block/glass"                         (<= 26.1)
///   "all": {"sprite":"minecraft:block/glass", ...}       (26.2+)
///
/// Unknown object forms deliberately return null so the normal missing-texture
/// fallback remains loud instead of silently sampling the wrong asset.
fn textureSprite(v: json.Value) ?[]const u8 {
    return switch (v) {
        .string => |s| s,
        .object => |o| blk: {
            const sprite = o.get("sprite") orelse break :blk null;
            break :blk if (sprite == .string) sprite.string else null;
        },
        else => null,
    };
}

/// Pick the variant whose key's conditions are all satisfied by `state`. Keys
/// list a subset of the block's properties (e.g. "axis=y"); the most specific
/// (longest) matching key wins. Falls back to the "" variant, then the first.
fn pickVariant(variants: json.Value, state: []const u8) ?json.Value {
    if (variants != .object) return null;
    var fallback: ?json.Value = null;
    var best: ?json.Value = null;
    var best_len: usize = 0;
    var it = variants.object.iterator();
    while (it.next()) |e| {
        const key = e.key_ptr.*;
        if (key.len == 0) {
            fallback = e.value_ptr.*;
            continue;
        }
        if (conditionsMatch(key, state) and (best == null or key.len > best_len)) {
            best = e.value_ptr.*;
            best_len = key.len;
        }
    }
    if (best) |b| return b;
    if (fallback) |f| return f;
    var it2 = variants.object.iterator();
    return if (it2.next()) |e| e.value_ptr.* else null;
}

/// True if every "k=v" condition in a comma-joined key is present in `state`.
fn conditionsMatch(key: []const u8, state: []const u8) bool {
    var it = std.mem.splitScalar(u8, key, ',');
    while (it.next()) |cond| {
        const eq = std.mem.indexOfScalar(u8, cond, '=') orelse return false;
        if (!hasKV(state, cond[0..eq], cond[eq + 1 ..])) return false;
    }
    return true;
}

/// True if `state` contains the segment "k=v".
fn hasKV(state: []const u8, k: []const u8, v: []const u8) bool {
    var it = std.mem.splitScalar(u8, state, ',');
    while (it.next()) |seg| {
        const eq = std.mem.indexOfScalar(u8, seg, '=') orelse continue;
        if (std.mem.eql(u8, seg[0..eq], k) and std.mem.eql(u8, seg[eq + 1 ..], v)) return true;
    }
    return false;
}

/// Evaluate a multipart `when`: a map of "k": "v" (or "v1|v2" alternatives) that
/// all must hold, or {"OR":[…]} / {"AND":[…]} of nested conditions.
fn matchWhen(w: json.Value, state: []const u8) bool {
    if (w != .object) return true;
    const o = w.object;
    if (o.get("OR")) |orv| {
        if (orv == .array) {
            for (orv.array.items) |sub| if (matchWhen(sub, state)) return true;
            return false;
        }
    }
    if (o.get("AND")) |andv| {
        if (andv == .array) {
            for (andv.array.items) |sub| if (!matchWhen(sub, state)) return false;
        }
    }
    var it = o.iterator();
    while (it.next()) |e| {
        const k = e.key_ptr.*;
        if (std.mem.eql(u8, k, "OR") or std.mem.eql(u8, k, "AND")) continue;
        const vstr = switch (e.value_ptr.*) {
            .string => |s| s,
            .bool => |b| if (b) "true" else "false",
            else => continue,
        };
        // The property must equal one of the "|"-separated alternatives.
        var any = false;
        var alts = std.mem.splitScalar(u8, vstr, '|');
        while (alts.next()) |alt| {
            if (hasKV(state, k, alt)) {
                any = true;
                break;
            }
        }
        if (!any) return false;
    }
    return true;
}

/// Strip a leading `namespace:` (e.g. "minecraft:block/stone" -> "block/stone").
pub fn stripNs(ref: []const u8) []const u8 {
    if (std.mem.indexOfScalar(u8, ref, ':')) |i| return ref[i + 1 ..];
    return ref;
}

fn asF64(v: ?json.Value, default: f64) f64 {
    const val = v orelse return default;
    return switch (val) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        else => default,
    };
}

fn asInt(v: ?json.Value, default: i64) i64 {
    const val = v orelse return default;
    return switch (val) {
        .integer => |i| i,
        .float => |f| @intFromFloat(f),
        else => default,
    };
}

fn asBool(v: ?json.Value, default: bool) bool {
    const val = v orelse return default;
    return switch (val) {
        .bool => |b| b,
        else => default,
    };
}

fn readRotation(v: ?json.Value) ?Rotation {
    const val = v orelse return null;
    if (val != .object) return null;
    const o = val.object;
    const origin = readVec3(o.get("origin")) orelse .{ 8, 8, 8 };
    const axis: @FieldType(Rotation, "axis") = blk: {
        const ax = o.get("axis") orelse return null;
        if (ax != .string) return null;
        if (std.mem.eql(u8, ax.string, "x")) break :blk .x;
        if (std.mem.eql(u8, ax.string, "y")) break :blk .y;
        if (std.mem.eql(u8, ax.string, "z")) break :blk .z;
        return null;
    };
    return .{
        .origin = origin,
        .axis = axis,
        .angle = asF64(o.get("angle"), 0),
        .rescale = asBool(o.get("rescale"), false),
    };
}

fn readVec3(v: ?json.Value) ?[3]f64 {
    const val = v orelse return null;
    if (val != .array or val.array.items.len < 3) return null;
    const a = val.array.items;
    return .{ asF64(a[0], 0), asF64(a[1], 0), asF64(a[2], 0) };
}

fn readVec4(v: ?json.Value) ?[4]f64 {
    const val = v orelse return null;
    if (val != .array or val.array.items.len < 4) return null;
    const a = val.array.items;
    return .{ asF64(a[0], 0), asF64(a[1], 0), asF64(a[2], 0), asF64(a[3], 0) };
}

/// Default face UV derived from the element box, per Minecraft's mapping.
fn defaultUv(dir: Dir, from: [3]f64, to: [3]f64) [4]f64 {
    return switch (dir) {
        .down => .{ from[0], from[2], to[0], to[2] },
        .up => .{ from[0], from[2], to[0], to[2] },
        .north => .{ 16 - to[0], 16 - to[1], 16 - from[0], 16 - from[1] },
        .south => .{ from[0], 16 - to[1], to[0], 16 - from[1] },
        .west => .{ from[2], 16 - to[1], to[2], 16 - from[1] },
        .east => .{ 16 - to[2], 16 - to[1], 16 - from[2], 16 - from[1] },
    };
}

test "stripNs" {
    try std.testing.expectEqualStrings("block/stone", stripNs("minecraft:block/stone"));
    try std.testing.expectEqualStrings("block/stone", stripNs("block/stone"));
}

test "Dir.parse" {
    try std.testing.expectEqual(Dir.down, Dir.parse("down").?);
    try std.testing.expectEqual(Dir.down, Dir.parse("bottom").?);
    try std.testing.expectEqual(Dir.up, Dir.parse("up").?);
    try std.testing.expect(Dir.parse("sideways") == null);
}

test "variant condition + when matching" {
    // subset match: variant key "axis=y" against a fuller state.
    try std.testing.expect(conditionsMatch("axis=y", "axis=y"));
    try std.testing.expect(!conditionsMatch("axis=x", "axis=y"));
    try std.testing.expect(conditionsMatch("facing=east,half=bottom", "facing=east,half=bottom,shape=straight,waterlogged=false"));
    try std.testing.expect(!conditionsMatch("facing=east,half=top", "facing=east,half=bottom"));

    // multipart `when`: plain AND, "|" alternatives, and OR.
    var arena_inst = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_inst.deinit();
    const a = arena_inst.allocator();
    const when_or = try json.parseFromSliceLeaky(json.Value, a, "{\"OR\":[{\"north\":\"true\"},{\"south\":\"true\"}]}", .{});
    try std.testing.expect(matchWhen(when_or, "north=true,south=false"));
    try std.testing.expect(!matchWhen(when_or, "north=false,south=false"));
    const when_alt = try json.parseFromSliceLeaky(json.Value, a, "{\"facing\":\"north|south\"}", .{});
    try std.testing.expect(matchWhen(when_alt, "facing=south"));
    try std.testing.expect(!matchWhen(when_alt, "facing=east"));
}

test "texture variable resolution chains through the map" {
    const a = std.testing.allocator;
    var m = std.StringHashMap([]const u8).init(a);
    defer m.deinit();
    try m.put("all", "#base");
    try m.put("base", "minecraft:block/stone");
    const r: Resolver = .{ .arena = a, .io = undefined, .root = "" };
    try std.testing.expectEqualStrings("block/stone", r.resolveTexture(m, "#all", 0).?);
    try std.testing.expectEqualStrings("block/dirt", r.resolveTexture(m, "block/dirt", 0).?);
    try std.testing.expect(r.resolveTexture(m, "#missing", 0) == null);
    // Vanilla's own block/heavy_core binds its faces to "all" with no `#`, and
    // the game resolves it as a slot all the same.
    try std.testing.expectEqualStrings("block/stone", r.resolveTexture(m, "all", 0).?);
    // A path that happens to share a slot's name is still a path.
    try std.testing.expectEqualStrings("block/all", r.resolveTexture(m, "block/all", 0).?);
}

test "textureSprite accepts legacy strings and 26.2 sprite objects" {
    var arena_inst = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_inst.deinit();
    const a = arena_inst.allocator();

    const legacy = try json.parseFromSliceLeaky(json.Value, a, "\"minecraft:block/stone\"", .{});
    try std.testing.expectEqualStrings("minecraft:block/stone", textureSprite(legacy).?);

    const wrapped = try json.parseFromSliceLeaky(
        json.Value,
        a,
        "{\"sprite\":\"minecraft:block/glass\",\"force_translucent\":true}",
        .{},
    );
    try std.testing.expectEqualStrings("minecraft:block/glass", textureSprite(wrapped).?);

    const unknown = try json.parseFromSliceLeaky(json.Value, a, "{\"texture\":\"minecraft:block/dirt\"}", .{});
    try std.testing.expect(textureSprite(unknown) == null);
}
