//! What is drawn of the land of terrain.zig: ground patches by distance, trees and bushes, boulders, meadow and pebbles.
const std = @import("std");
const math = @import("../math.zig");
const terrain = @import("../terrain.zig");
const scene_types = @import("scene.zig");
const trees = @import("trees.zig");
const meadow = @import("meadow.zig");

const mesh = scene_types.mesh;
const pattern = scene_types.pattern;
const Draw = scene_types.Draw;
const Material = scene_types.Material;

/// Leaves out the land and what stands on it from here on, to measure what the distance costs.
pub var limit: f32 = std.math.inf(f32);

const smallest_patch = 32;
/// Trees and boulders this near cast shadows.
const shadow_reach = 64;
const pebble_reach = 40;
const tree_reach = 600;
/// Trees this near cast into the near shadow map, bushes this near.
const tree_shade_reach = 64;
/// Plants further than this cast from their coarsest level.
const fine_shade_reach = 28;
const bush_shade_reach = 40;
const bush_reach = 250;
const meadow_reach = 40;
/// Where the meadow's near and middle levels end.
const meadow_near = 4;
const meadow_middle = 14;
/// Where a tree's near and middle levels of detail end, in its heights, and over what share of that they cross.
const tree_levels = [2]f32{ 1.8, 9 };
const blossom_levels = [2]f32{ 4, 9 };
const bush_levels = [2]f32{ 3, 12 };
const cross_fade = 0.12;

const stone: Material = .{ .color = .{ 0.16, 0.15, 0.135, 1 }, .roughness = 0.85, .pattern = pattern.concrete };

const species_count = std.enums.values(trees.Species).len;
const lod_count = std.enums.values(trees.Lod).len;
const level_count = std.enums.values(meadow.Level).len;
/// Parts of a plant: what is solid and what is cut out.
const Part = enum { solid, cut };

comptime {
    for (std.enums.values(trees.Species)) |s| std.debug.assert(std.mem.eql(u8, @tagName(s), @tagName(@as(terrain.Kind, @fromBackingInt(@backingInt(s))))));
}

const fixed = [_]scene_types.MeshId{ mesh.land_patch, mesh.horizon, mesh.rock };
const tree_slots = species_count * trees.variants * lod_count * 2;
/// One list of instances per mesh: the fixed ones, then the plants in the order render.zig uploads them.
pub const slots = fixed.len + tree_slots + level_count * 2;

fn treeSlot(species: trees.Species, variant: u32, lod: usize, part: Part) usize {
    return fixed.len + ((@as(usize, @backingInt(species)) * trees.variants + variant) * lod_count + lod) * 2 + @backingInt(part);
}

fn meadowSlot(level: meadow.Level, part: Part) usize {
    return fixed.len + tree_slots + @as(usize, @backingInt(level)) * 2 + @backingInt(part);
}

/// Opaque before cut-out, near before far, and the ground after what stands on it.
pub const order: [slots]usize = blk: {
    var out: [slots]usize = undefined;
    var n: usize = 0;
    for (std.enums.values(Part)) |part| {
        // wood, the meadow's blades and then the ground they hide
        for (0..lod_count) |lod| {
            for (std.enums.values(trees.Species)) |species| {
                for (0..trees.variants) |variant| {
                    if (part == .cut) break;
                    out[n] = treeSlot(species, variant, lod, part);
                    n += 1;
                }
            }
        }
        for (std.enums.values(meadow.Level)) |level| {
            out[n] = meadowSlot(level, part);
            n += 1;
        }
        if (part == .solid) {
            for ([_]usize{ 2, 0, 1 }) |i| {
                out[n] = i;
                n += 1;
            }
        }
    }
    for (0..lod_count) |lod| {
        for (std.enums.values(trees.Species)) |species| {
            for (0..trees.variants) |variant| {
                out[n] = treeSlot(species, variant, lod, .cut);
                n += 1;
            }
        }
    }
    std.debug.assert(n == slots);
    break :blk out;
};

const PebblePoint = struct {
    x: f32,
    y: f32,
    z: f32,
    c: f32,
    s: f32,
    size: f32,
};

const PebbleCell = struct { first: u32, count: u16 };
/// What a boulder or plant is drawn as, worked out once.
const Cached = struct {
    instance: scene_types.Instance,
    species: trees.Species = undefined,
    variant: u32 = 0,
    height: f32,
};

pub const Land = struct {
    gpa: std.mem.Allocator,
    /// Of the first plant mesh; the rest follow as the slots do.
    plants: u32 = 0,
    /// Boulders that cast shadows, then what is only seen, then what only casts into the near shadow map.
    casters: std.ArrayList(Draw) = .empty,
    lists: [slots]std.ArrayList(scene_types.Instance) = @splat(.empty),
    shade: [slots]std.ArrayList(scene_types.Instance) = @splat(.empty),
    boulder_cache: std.ArrayList(Cached) = .empty,
    tree_cache: std.ArrayList(Cached) = .empty,
    bush_cache: std.ArrayList(Cached) = .empty,
    pebble_cells: std.AutoHashMapUnmanaged([2]i32, PebbleCell) = .empty,
    pebble_pool: std.ArrayList(PebblePoint) = .empty,

    pub fn deinit(self: *Land) void {
        self.casters.deinit(self.gpa);
        for (&self.lists) |*list| list.deinit(self.gpa);
        for (&self.shade) |*list| list.deinit(self.gpa);
        inline for (.{ &self.boulder_cache, &self.tree_cache, &self.bush_cache, &self.pebble_pool }) |list| list.deinit(self.gpa);
        self.pebble_cells.deinit(self.gpa);
    }

    pub fn meshOf(self: *const Land, slot: usize) scene_types.MeshId {
        return if (slot < fixed.len) fixed[slot] else @fromBackingInt(@intCast(self.plants + slot - fixed.len));
    }

    pub fn update(self: *Land, scene: *const scene_types.Scene) !void {
        self.casters.clearRetainingCapacity();
        for (&self.lists) |*list| list.clearRetainingCapacity();
        for (&self.shade) |*list| list.clearRetainingCapacity();
        if (!scene.ground) return;
        try self.patch(scene.focus, terrain.origin, terrain.origin, terrain.samples);
        try self.put(mesh.horizon, math.identity, .{ .color = .{ 0.035, 0.06, 0.028, 1 }, .roughness = 0.95, .pattern = pattern.mountain });
        const look = heading(scene.look);
        try self.fillCaches();
        try self.boulders(scene.focus, look);
        try self.vegetation(scene.focus, look, self.tree_cache.items, tree_shade_reach, std.math.inf(f32));
        try self.vegetation(scene.focus, look, self.bush_cache.items, bush_shade_reach, bush_reach);
        // near things first, so that what they hide is not shaded
        try self.meadows(scene, look);
        try self.pebbles(scene, look);
        for (&self.lists) |*list| std.sort.pdq(scene_types.Instance, list.items, scene.focus, nearer);
    }

    fn nearer(focus: [3]f32, a: scene_types.Instance, b: scene_types.Instance) bool {
        const x = a.model[3];
        const y = b.model[3];
        return std.math.hypot(x[0] - focus[0], x[2] - focus[2]) < std.math.hypot(y[0] - focus[0], y[2] - focus[2]);
    }

    fn put(self: *Land, kind: scene_types.MeshId, model: math.Mat4, material: Material) !void {
        const index = std.mem.indexOfScalar(scene_types.MeshId, &fixed, kind).?;
        try self.lists[index].append(self.gpa, .{ .model = model, .material = material });
    }

    /// Splits the square until its quads are small against their distance.
    fn patch(self: *Land, focus: [3]f32, x: f32, z: f32, size: f32) !void {
        const dx = @max(x - focus[0], 0, focus[0] - x - size);
        const dz = @max(z - focus[2], 0, focus[2] - z - size);
        if (size > smallest_patch and std.math.hypot(dx, dz) < size * 0.9) {
            const half = size / 2;
            for ([_][2]f32{ .{ 0, 0 }, .{ 1, 0 }, .{ 0, 1 }, .{ 1, 1 } }) |o| try self.patch(focus, x + o[0] * half, z + o[1] * half, half);
            return;
        }
        if (std.math.hypot(dx, dz) > limit) return;
        const instance = ground(x, z, size);
        try self.put(mesh.land_patch, instance.model, instance.material);
    }

    /// Everything that stands still and casts a shadow, however far: the whole land at full detail.
    pub fn statics(self: *Land, out: *std.ArrayList(Draw)) !void {
        var z = terrain.origin;
        while (z < terrain.origin + terrain.samples) : (z += smallest_patch) {
            var x = terrain.origin;
            while (x < terrain.origin + terrain.samples) : (x += smallest_patch)
                try out.append(self.gpa, .{ .mesh = mesh.land_patch, .instance = ground(x, z, smallest_patch) });
        }
        for (terrain.obstacles()) |o| {
            if (o.kind == .boulder) {
                try out.append(self.gpa, boulder(o));
                continue;
            }
            try self.still(out, o, .middle);
        }
        for (terrain.shrubs()) |o| try self.still(out, o, .far);
    }

    fn still(self: *Land, out: *std.ArrayList(Draw), o: terrain.Obstacle, lod: trees.Lod) !void {
        const instance = plantInstance(o, 0, 1);
        for (std.enums.values(Part)) |part| {
            const id = self.meshOf(treeSlot(terrain.speciesOf(o.kind), variantOf(o), @backingInt(lod), part));
            try out.append(self.gpa, .{ .mesh = id, .instance = instance });
        }
    }

    fn boulder(o: terrain.Obstacle) Draw {
        return draw(mesh.rock, placed(o.position, o.turn, .{ 2.1 * o.radius, 1.7 * o.radius, 2.1 * o.radius }), stone);
    }

    fn fillCaches(self: *Land) !void {
        if (self.tree_cache.items.len != 0) return;
        for (terrain.obstacles()) |o| {
            if (o.kind == .boulder) {
                try self.boulder_cache.append(self.gpa, .{ .instance = boulder(o).instance, .height = o.radius });
            } else try self.tree_cache.append(self.gpa, cached(o));
        }
        for (terrain.shrubs()) |o| try self.bush_cache.append(self.gpa, cached(o));
    }

    fn cached(o: terrain.Obstacle) Cached {
        return .{ .instance = plantInstance(o, 1, 1), .species = terrain.speciesOf(o.kind), .variant = variantOf(o), .height = o.height };
    }

    fn boulders(self: *Land, focus: [3]f32, look: [2]f32) !void {
        for (self.boulder_cache.items) |b| {
            const dx = b.instance.model[3][0] - focus[0];
            const dz = b.instance.model[3][2] - focus[2];
            const distance = std.math.hypot(dx, dz);
            if (distance > @min(tree_reach, limit)) continue;
            if (distance < shadow_reach) {
                try self.casters.append(self.gpa, .{ .mesh = mesh.rock, .instance = b.instance });
            } else if (visible(look, dx, dz, distance, b.height)) try self.put(mesh.rock, b.instance.model, b.instance.material);
        }
    }

    /// Trees or bushes, each at the level of detail its distance in heights asks for.
    fn vegetation(self: *Land, focus: [3]f32, look: [2]f32, plants: []const Cached, shade_reach: f32, reach: f32) !void {
        for (plants) |o| {
            const dx = o.instance.model[3][0] - focus[0];
            const dz = o.instance.model[3][2] - focus[2];
            const distance = std.math.hypot(dx, dz);
            if (distance > @min(reach, limit)) continue;
            const species = o.species;
            const variant = o.variant;
            if (distance < shade_reach) {
                const cast: trees.Lod = if (distance < fine_shade_reach) .middle else .far;
                for (std.enums.values(Part)) |part| try self.shade[treeSlot(species, variant, @backingInt(cast), part)].append(self.gpa, o.instance);
            }
            // crowns reach out about as far as the tree is high
            if (!visible(look, dx, dz, distance, 0.8 * o.height)) continue;
            const levels = switch (species) {
                .old_blossom => blossom_levels,
                .bush_round, .bush_wide => bush_levels,
                else => tree_levels,
            };
            var lod: usize = 0;
            var share: f32 = 1; // of the coarser level in a cross-fade
            for (levels) |heights| {
                const at = heights * o.height;
                const t = (distance - at * (1 - cross_fade / 2.0)) / (at * cross_fade);
                if (t <= 0) break;
                if (t < 1) {
                    share = t;
                    break;
                }
                lod += 1;
            }
            const crossing = share < 1;
            const solid = lod + @intFromBool(crossing and share > 0.5);
            // at the end of their reach they thin out
            const left = std.math.clamp((reach - distance) / 40, 0, 1);
            if (left > 0.5) try self.lists[treeSlot(species, variant, solid, .solid)].append(self.gpa, o.instance);
            try self.lists[treeSlot(species, variant, lod, .cut)].append(self.gpa, faded(o.instance, if (crossing) -share else left));
            if (crossing) try self.lists[treeSlot(species, variant, lod + 1, .cut)].append(self.gpa, faded(o.instance, share));
        }
    }

    fn faded(instance: scene_types.Instance, fade: f32) scene_types.Instance {
        var out = instance;
        out.material.color[3] = fade;
        return out;
    }

    fn variantOf(o: terrain.Obstacle) u32 {
        if (o.position[0] == terrain.hero[0]) return 0;
        return @intFromFloat(terrain.hash(@intFromFloat(o.position[0] * 8), @intFromFloat(o.position[2] * 8), 31) * trees.variants);
    }

    /// With its own tint and width; `fade` above 0 keeps that share of its pixels, below 0 the rest of them.
    fn plantInstance(o: terrain.Obstacle, wind: f32, fade: f32) scene_types.Instance {
        const cell = [2]i32{ @intFromFloat(o.position[0] * 8), @intFromFloat(o.position[2] * 8) };
        const hue = terrain.hash(cell[0], cell[1], 32);
        const bright = 0.8 + 0.4 * terrain.hash(cell[0], cell[1], 33);
        const conifer = o.kind == .fir or o.kind == .spruce_young;
        // from fresh yellow-green over mid to deep green, conifers from blue-green to dark
        const tones: [3][3]f32 = if (conifer) .{ .{ 0.75, 0.98, 1.2 }, .{ 0.85, 0.95, 0.9 }, .{ 0.7, 0.8, 0.6 } } else .{ .{ 1.3, 1.15, 0.6 }, .{ 1, 1, 0.9 }, .{ 0.66, 0.85, 0.85 } };
        const from: usize = if (hue < 0.5) 0 else 1;
        const t = hue * 2 - @as(f32, @floatFromInt(from));
        var tint: [3]f32 = undefined;
        for (&tint, tones[from], tones[from + 1]) |*c, a, b| c.* = (a + (b - a) * t) * bright;
        // the old trees' few leaves are olive, so that the blossom carries the crown
        if (o.kind == .old_blossom) tint = .{ 0.42 * bright, 0.46 * bright, 0.34 * bright };
        const hero = o.position[0] == terrain.hero[0];
        const wide = if (hero) 1 else 0.88 + 0.24 * terrain.hash(cell[0], cell[1], 34);
        const bark: f32 = if (o.kind == .birch) 2 else if (conifer) 1 else 0;
        return .{
            .model = placed(o.position, o.turn, .{ o.height * wide, o.height, o.height * wide }),
            .material = .{ .color = .{ tint[0], tint[1], tint[2], fade }, .metallic = wind, .roughness = bark },
        };
    }

    fn draw(kind: scene_types.MeshId, model: math.Mat4, material: Material) Draw {
        return .{ .mesh = kind, .instance = .{ .model = model, .material = material } };
    }

    fn ground(x: f32, z: f32, size: f32) scene_types.Instance {
        return .{ .model = placed(.{ x, 0, z }, 0, .{ size, 1, size }), .material = .{ .color = .{ 0.1, 0.13, 0.05, 1 }, .roughness = 0.9, .pattern = pattern.terrain } };
    }

    /// Patches on a world grid; the vertex shader puts them on the land and thins them by distance.
    fn meadows(self: *Land, scene: *const scene_types.Scene, look: [2]f32) !void {
        const focus = scene.focus;
        const side = meadow.side;
        var cells = Cells.around(focus, meadow_reach, side);
        while (cells.next()) |c| {
            const x = @as(f32, @floatFromInt(c[0])) * side;
            const z = @as(f32, @floatFromInt(c[1])) * side;
            const near = std.math.hypot(@max(x - focus[0], 0, focus[0] - x - side), @max(z - focus[2], 0, focus[2] - z - side));
            const dx = x + side / 2.0 - focus[0];
            const dz = z + side / 2.0 - focus[2];
            if (near > meadow_reach or (near > 2 and !visible(look, dx, dz, std.math.hypot(dx, dz), 3))) continue;
            const bare = bareWithin(scene.bare, x, z, side) orelse continue;
            const level: meadow.Level = if (near < meadow_near) .near else if (near < meadow_middle) .middle else .far;
            // turned in quarters and mirrored, so that the pattern does not repeat
            const way: u32 = @intFromFloat(terrain.hash(c[0], c[1], 50) * 8);
            var model = placed(.{ x + side / 2.0, 0, z + side / 2.0 }, @as(f32, @floatFromInt(way % 4)) * std.math.pi / 2.0, .{ if (way < 4) 1 else -1, 1, 1 });
            model[3][1] = 0;
            const instance: scene_types.Instance = .{ .model = model, .material = .{ .color = bare[0], .metallic = bare[1][0], .roughness = bare[1][1], .emissive = bare[1][2], .pattern = bare[1][3] } };
            for (std.enums.values(Part)) |part| try self.lists[meadowSlot(level, part)].append(self.gpa, instance);
        }
    }

    fn pebbleCell(self: *Land, c: [2]i32) !PebbleCell {
        if (self.pebble_cells.get(c)) |cell| return cell;
        if (self.pebble_cells.count() >= 512) {
            self.pebble_cells.clearRetainingCapacity();
            self.pebble_pool.clearRetainingCapacity();
        }
        const first: u32 = @intCast(self.pebble_pool.items.len);
        for (0..7) |n| {
            const seed: u32 = @intCast(300 + 4 * n);
            const x = (@as(f32, @floatFromInt(c[0])) + terrain.hash(c[0], c[1], seed)) * 8;
            const z = (@as(f32, @floatFromInt(c[1])) + terrain.hash(c[0], c[1], seed + 1)) * 8;
            if (std.math.hypot(x - terrain.plot_centre[0], z - terrain.plot_centre[1]) < 18) continue;
            const r = terrain.hash(c[0], c[1], seed + 2);
            const road = terrain.track(x, z);
            const size = if (road > 0.2) 0.02 + 0.05 * r else 0.05 + 0.3 * r * r * r;
            const turn = r * 40;
            try self.pebble_pool.append(self.gpa, .{
                .x = x,
                .y = terrain.height(x, z),
                .z = z,
                .c = @cos(turn),
                .s = @sin(turn),
                .size = size,
            });
        }
        const cell: PebbleCell = .{ .first = first, .count = @intCast(self.pebble_pool.items.len - first) };
        try self.pebble_cells.put(self.gpa, c, cell);
        return cell;
    }

    fn pebbles(self: *Land, scene: *const scene_types.Scene, look: [2]f32) !void {
        const focus = scene.focus;
        const reach_sq = pebble_reach * pebble_reach;
        var cells = Cells.around(focus, pebble_reach, 8);
        while (cells.next()) |c| {
            const cell = try self.pebbleCell(c);
            for (self.pebble_pool.items[cell.first..][0..cell.count]) |p| {
                const dx = p.x - focus[0];
                const dz = p.z - focus[2];
                const d2 = dx * dx + dz * dz;
                if (d2 > reach_sq) continue;
                const distance = @sqrt(d2);
                if (distance > 3 and behind(look, dx, dz, distance)) continue;
                if (covered(scene.bare, p.x, p.z)) continue;
                const fade = std.math.clamp((pebble_reach - distance) / 8, 0, 1);
                const s = p.size * fade;
                try self.put(mesh.rock, placedCS(.{ p.x, p.y, p.z }, p.c, p.s, .{ s, 0.6 * s, 1.3 * s }), stone);
            }
        }
    }
};

const Cells = struct {
    first: [2]i32,
    last: [2]i32,
    at: [2]i32,

    fn around(focus: [3]f32, reach: f32, size: f32) Cells {
        const first = [2]i32{ @intFromFloat(@floor((focus[0] - reach) / size)), @intFromFloat(@floor((focus[2] - reach) / size)) };
        return .{ .first = first, .at = first, .last = .{ @intFromFloat(@floor((focus[0] + reach) / size)), @intFromFloat(@floor((focus[2] + reach) / size)) } };
    }

    fn next(self: *Cells) ?[2]i32 {
        if (self.at[1] > self.last[1]) return null;
        const out = self.at;
        self.at[0] += 1;
        if (self.at[0] > self.last[0]) self.at = .{ self.first[0], self.at[1] + 1 };
        return out;
    }
};

fn covered(bare: []const [4]f32, x: f32, z: f32) bool {
    for (bare) |box| if (x > box[0] and z > box[1] and x < box[2] and z < box[3]) return true;
    return false;
}

/// The rectangles where nothing grows that reach into the square, as two; null if one covers it all.
fn bareWithin(bare: []const [4]f32, x: f32, z: f32, side: f32) ?[2][4]f32 {
    var out: [2][4]f32 = @splat(.{ 1, 1, -1, -1 });
    var count: usize = 0;
    for (bare) |box| {
        if (box[0] >= x + side or box[2] <= x or box[1] >= z + side or box[3] <= z) continue;
        if (box[0] <= x and box[1] <= z and box[2] >= x + side and box[3] >= z + side) return null;
        if (count < 2) {
            out[count] = box;
        } else out[1] = .{ @min(out[1][0], box[0]), @min(out[1][1], box[1]), @max(out[1][2], box[2]), @max(out[1][3], box[3]) };
        count += 1;
    }
    return out;
}

/// The look's direction on the plan, zero if it has none.
fn heading(look: [3]f32) [2]f32 {
    const length = std.math.hypot(look[0], look[2]);
    return if (length < 0.2) .{ 0, 0 } else .{ look[0] / length, look[2] / length };
}

/// Near things are kept unless well behind; further ones only within both eyes' cone, with some margin.
fn visible(look: [2]f32, dx: f32, dz: f32, distance: f32, radius: f32) bool {
    if (look[0] == 0 and look[1] == 0) return true;
    if (distance < 12 + radius) return !behind(look, dx, dz, distance);
    const half = comptime std.math.degreesToRadians(58.0);
    return @abs(look[0] * dz - look[1] * dx) * @cos(half) - (look[0] * dx + look[1] * dz) * @sin(half) <= radius;
}

/// Well out of both eyes' view, with room for a turn of the head within the frame.
fn behind(look: [2]f32, dx: f32, dz: f32, distance: f32) bool {
    return look[0] * dx + look[1] * dz < -0.3 * distance;
}

/// Moved, turned about the vertical and scaled.
fn placed(position: [3]f32, turn: f32, size: [3]f32) math.Mat4 {
    return placedCS(position, @cos(turn), @sin(turn), size);
}

fn placedCS(position: [3]f32, c: f32, s: f32, size: [3]f32) math.Mat4 {
    return .{
        .{ c * size[0], 0, -s * size[0], 0 },
        .{ 0, size[1], 0, 0 },
        .{ s * size[2], 0, c * size[2], 0 },
        .{ position[0], position[1], position[2], 1 },
    };
}
