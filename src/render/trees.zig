//! Procedural trees and bushes: bark tubes and leaf cards of foliage.zig, 1 high, standing on y = 0.
//! Card uv: x = layer + u, y = v + floor(occlusion * 15), occlusion 1 being open to the sky.
const std = @import("std");
const Vertex = @import("scene.zig").Vertex;
const Layer = @import("foliage.zig").Layer;

pub const Species = enum { old_blossom, oak, linden, birch, fir, spruce_young, bush_round, bush_wide };
pub const variants = 2;
pub const Lod = enum { near, middle, far };

pub const Mesh = struct { vertices: []Vertex, indices: []u32 };

pub const Tree = struct {
    wood: Mesh,
    leaves: Mesh,

    pub fn deinit(t: Tree, gpa: std.mem.Allocator) void {
        for ([2]Mesh{ t.wood, t.leaves }) |m| {
            gpa.free(m.vertices);
            gpa.free(m.indices);
        }
    }
};

/// At the foot, above the root flare, relative to height.
pub fn trunkRadius(species: Species) f32 {
    return switch (species) {
        .old_blossom => 0.055,
        .oak => 0.045,
        .linden => 0.036,
        .birch => 0.018,
        .fir => 0.026,
        .spruce_young => 0.024,
        .bush_round => 0.022,
        .bush_wide => 0.02,
    };
}

/// Metres.
pub fn heightRange(species: Species) [2]f32 {
    return switch (species) {
        .old_blossom => .{ 9, 12 },
        .oak => .{ 9, 14 },
        .linden => .{ 8, 13 },
        .birch => .{ 8, 12 },
        .fir => .{ 10, 20 },
        .spruce_young => .{ 3, 7 },
        .bush_round => .{ 1, 2.2 },
        .bush_wide => .{ 1.2, 2.6 },
    };
}

pub fn build(gpa: std.mem.Allocator, species: Species, variant: u32, lod: Lod) !Tree {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var g: Grower = .{
        .arena = arena.allocator(),
        .state = 0x2545f4914f6cdd1d +% @as(u64, @backingInt(species)) *% 0x9e3779b97f4a7c15 +% @as(u64, variant) *% 0xd1b54a32d192ed03,
        .species = species,
        .trunk_radius = trunkRadius(species),
    };
    switch (species) {
        .fir, .spruce_young => try g.conifer(lod),
        .old_blossom => try g.veteran(lod),
        else => try g.broadleaf(lod),
    }
    g.fit();
    const wood = try copy(gpa, g.wood);
    errdefer {
        gpa.free(wood.vertices);
        gpa.free(wood.indices);
    }
    return .{ .wood = wood, .leaves = try copy(gpa, g.leaves) };
}

fn copy(gpa: std.mem.Allocator, part: Part) !Mesh {
    const vertices = try gpa.dupe(Vertex, part.vertices.items);
    errdefer gpa.free(vertices);
    return .{ .vertices = vertices, .indices = try gpa.dupe(u32, part.indices.items) };
}

const V = @Vector(3, f32);
const up: V = .{ 0, 1, 0 };
const tau = std.math.tau;

fn mul(a: V, s: f32) V {
    return a * @as(V, @splat(s));
}

fn dot(a: V, b: V) f32 {
    return @reduce(.Add, a * b);
}

fn length(a: V) f32 {
    return @sqrt(dot(a, a));
}

fn normalize(a: V) V {
    const l = length(a);
    return if (l < 1e-8) up else mul(a, 1 / l);
}

fn cross(a: V, b: V) V {
    return .{ a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0] };
}

fn lerp(a: V, b: V, t: f32) V {
    return a + mul(b - a, t);
}

const Part = struct {
    vertices: std.ArrayList(Vertex) = .empty,
    indices: std.ArrayList(u32) = .empty,
};

/// A branch as a polyline with a radius at each point. Rank 0 is the trunk, 3 a twig.
const Branch = struct {
    points: []V,
    radii: []f32,
    rank: u8,

    fn at(b: Branch, t: f32) struct { p: V, dir: V, r: f32 } {
        const n = b.points.len - 1;
        const f = std.math.clamp(t, 0, 0.999) * @as(f32, @floatFromInt(n));
        const i: usize = @intFromFloat(f);
        const k = f - @floor(f);
        return .{
            .p = lerp(b.points[i], b.points[i + 1], k),
            .dir = normalize(b.points[i + 1] - b.points[i]),
            .r = b.radii[i] + (b.radii[i + 1] - b.radii[i]) * k,
        };
    }
};

/// A lump of the crown. `from` is the lobe whose limb feeds this one, or the trunk.
const Lobe = struct { c: V, r: V, from: ?usize = null };

/// Where a card of leaves roots.
const Site = struct { at: V, dir: V, hub: V, occ: f32, layer: Layer, size: f32 };

const Shape = struct {
    fork: f32,
    /// The trunk goes on up to this height, or ends at the fork.
    leader: f32 = 0,
    lean: f32 = 0.03,
    gnarl: f32 = 0.06,
    limb_gnarl: f32 = 0.09,
    limb_radius: f32 = 0.62,
    /// Upward bow of the limbs as a share of their length.
    arch: f32 = 0.1,
    boughs: u32,
    twigs: u32,
    leaves: u32,
    twig: f32,
    card: f32,
    layer: Layer,
    other: Layer,
    other_share: f32 = 0,
    far_layer: Layer = .clump,
    hang: f32 = 0,
    stems: bool = false,
    /// Cards strewn about the leader inside the crown.
    core: u32 = 0,
    crown: V,
};

const Grower = struct {
    arena: std.mem.Allocator,
    state: u64,
    species: Species,
    trunk_radius: f32,
    branches: std.ArrayList(Branch) = .empty,
    sites: std.ArrayList(Site) = .empty,
    wood: Part = .{},
    leaves: Part = .{},

    fn float(g: *Grower) f32 {
        g.state +%= 0x9e3779b97f4a7c15;
        var z = g.state;
        z = (z ^ (z >> 30)) *% 0xbf58476d1ce4e5b9;
        z = (z ^ (z >> 27)) *% 0x94d049bb133111eb;
        return @as(f32, @floatFromInt((z ^ (z >> 31)) >> 40)) / (1 << 24);
    }

    fn range(g: *Grower, low: f32, high: f32) f32 {
        return low + (high - low) * g.float();
    }

    fn direction(g: *Grower) V {
        const y = g.range(-1, 1);
        const a = g.range(0, tau);
        const q = @sqrt(1 - y * y);
        return .{ q * @cos(a), y, q * @sin(a) };
    }

    /// A crooked path from a to b, bowed by `arch`.
    fn branch(g: *Grower, a: V, b: V, segments: usize, gnarl: f32, arch: V, r0: f32, r1: f32, rank: u8) !Branch {
        const points = try g.arena.alloc(V, segments + 1);
        const radii = try g.arena.alloc(f32, segments + 1);
        const span = length(b - a);
        var drift: V = @splat(0);
        for (points, radii, 0..) |*p, *r, i| {
            const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(segments));
            drift = mul(drift, 0.6) + mul(g.direction(), gnarl * span * 0.65);
            const free = 4 * t * (1 - t);
            p.* = lerp(a, b, t) + mul(arch, free) + mul(drift, @min(1, free * 1.5));
            r.* = r0 + (r1 - r0) * t;
        }
        const out: Branch = .{ .points = points, .radii = radii, .rank = rank };
        try g.branches.append(g.arena, out);
        return out;
    }

    fn shape(g: *Grower, lobes: *std.ArrayList(Lobe)) !Shape {
        const a = g.arena;
        const turn = g.range(0, tau);
        switch (g.species) {
            .oak => {
                try lobes.append(a, .{ .c = .{ 0, 0.82, 0 }, .r = .{ 0.23, 0.18, 0.23 } });
                for (0..6) |i| {
                    const angle = turn + tau * @as(f32, @floatFromInt(i)) / 6.0 + g.range(-0.3, 0.3);
                    const reach = g.range(0.29, 0.39);
                    const height = if (i % 2 == 0) g.range(0.43, 0.53) else g.range(0.6, 0.72);
                    try lobes.append(a, .{ .c = .{ @cos(angle) * reach, height, @sin(angle) * reach }, .r = .{ 0.19, 0.15, 0.19 } });
                }
                return .{ .fork = 0.26, .leader = 0.7, .gnarl = 0.05, .limb_gnarl = 0.11, .boughs = 6, .twigs = 4, .leaves = 10, .twig = 0.1, .card = 0.086, .layer = .broadleaf, .other = .broadleaf, .core = 130, .crown = .{ 0, 0.62, 0 } };
            },
            .linden => {
                try lobes.append(a, .{ .c = .{ 0, 0.8, 0 }, .r = .{ 0.21, 0.21, 0.21 } });
                for (0..9) |i| {
                    const angle = turn + 2.39996 * @as(f32, @floatFromInt(i));
                    const height = 0.3 + 0.05 * @as(f32, @floatFromInt(i)) + g.range(-0.03, 0.03);
                    const reach = 0.24 - 0.5 * (height - 0.5) * (height - 0.5) + g.range(-0.03, 0.02);
                    try lobes.append(a, .{ .c = .{ @cos(angle) * reach, height, @sin(angle) * reach }, .r = .{ 0.17, 0.16, 0.17 } });
                }
                return .{ .fork = 0.2, .leader = 0.82, .lean = 0.015, .gnarl = 0.03, .limb_gnarl = 0.06, .limb_radius = 0.45, .arch = 0.06, .boughs = 4, .twigs = 4, .leaves = 9, .twig = 0.085, .card = 0.086, .layer = .broadleaf, .other = .bush, .other_share = 0.4, .core = 300, .crown = .{ 0, 0.58, 0 } };
            },
            .birch => {
                try lobes.append(a, .{ .c = .{ 0, 0.91, 0 }, .r = .{ 0.09, 0.11, 0.09 } });
                for (0..10) |i| {
                    const angle = turn + 2.39996 * @as(f32, @floatFromInt(i));
                    const height = 0.42 + 0.047 * @as(f32, @floatFromInt(i)) + g.range(-0.025, 0.025);
                    const reach = g.range(0.09, 0.19) * (1.15 - 0.4 * height);
                    try lobes.append(a, .{ .c = .{ @cos(angle) * reach, height, @sin(angle) * reach }, .r = .{ 0.1, 0.1, 0.1 } });
                }
                return .{ .fork = 0.42, .leader = 0.92, .lean = 0.07, .gnarl = 0.035, .limb_gnarl = 0.05, .limb_radius = 0.45, .arch = 0.16, .boughs = 4, .twigs = 4, .leaves = 6, .twig = 0.1, .card = 0.088, .layer = .birch, .other = .birch, .far_layer = .birch, .hang = 1, .crown = .{ 0, 0.66, 0 } };
            },
            .bush_round, .bush_wide => {
                const wide = g.species == .bush_wide;
                const count: usize = if (wide) 11 else 9;
                const spread: f32 = if (wide) 0.66 else 0.34;
                for (0..count) |i| {
                    const angle = turn + 2.39996 * @as(f32, @floatFromInt(i));
                    const d = spread * @sqrt((@as(f32, @floatFromInt(i)) + 0.3) / @as(f32, @floatFromInt(count))) * g.range(0.8, 1.15);
                    // every other lobe sits low, so that no bare stems show
                    const height = if (i % 2 == 1) g.range(0.1, 0.24) else std.math.clamp(0.82 - d * (if (wide) @as(f32, 0.6) else 0.9) + g.range(-0.14, 0.08), 0.3, 0.82);
                    try lobes.append(a, .{ .c = .{ @cos(angle) * d, height, @sin(angle) * d }, .r = .{ 0.25, 0.21, 0.25 } });
                }
                return .{ .fork = 0, .stems = true, .limb_gnarl = 0.08, .arch = 0.1, .boughs = 4, .twigs = 3, .leaves = 8, .twig = 0.14, .card = 0.14, .layer = .bush, .other = .broadleaf, .other_share = if (wide) 0.15 else 0.3, .crown = .{ 0, 0.4, 0 } };
            },
            else => unreachable,
        }
    }

    fn broadleaf(g: *Grower, lod: Lod) !void {
        var lobes: std.ArrayList(Lobe) = .empty;
        const s = try g.shape(&lobes);
        const r = g.trunk_radius;

        var trunk: ?Branch = null;
        if (!s.stems) {
            const lean = g.range(0, tau);
            const fork: V = .{ @cos(lean) * s.lean, s.fork, @sin(lean) * s.lean };
            const top: f32 = if (s.leader > 0) 0.82 else 0.72;
            trunk = try g.branch(.{ 0, -0.03, 0 }, fork, 6, s.gnarl, @splat(0), r * 1.1, r * top, 0);
            if (s.leader > 0) {
                const end: V = .{ fork[0] * 0.3, s.leader, fork[2] * 0.3 };
                trunk = try g.branch(fork, end, 7, s.gnarl * 0.6, .{ fork[0] * 0.5, 0, fork[2] * 0.5 }, r * top, r * 0.16, 0);
                // one tube, or the joint would show
                const low = g.branches.items[g.branches.items.len - 2];
                trunk.?.points = try std.mem.concat(g.arena, V, &.{ low.points, trunk.?.points[1..] });
                trunk.?.radii = try std.mem.concat(g.arena, f32, &.{ low.radii, trunk.?.radii[1..] });
                g.branches.items.len -= 2;
                try g.branches.append(g.arena, trunk.?);
            }
        }

        const limbs = try g.arena.alloc(Branch, lobes.items.len);
        for (lobes.items, limbs, 0..) |lobe, *limb, i| {
            var start: V = .{ 0, -0.02, 0 };
            var radius = r * s.limb_radius;
            if (lobe.from) |from| {
                const at = limbs[from].at(g.range(0.35, 0.55));
                start = at.p;
                radius = at.r * 0.75;
            } else if (s.stems) {
                start = .{ lobe.c[0] * 0.15 + g.range(-0.03, 0.03), -0.025, lobe.c[2] * 0.15 + g.range(-0.03, 0.03) };
                radius = r * g.range(0.6, 1);
            } else if (s.leader > 0) {
                // leave the leader well below the lobe
                const t = std.math.clamp((lobe.c[1] - s.fork - 0.25) / (s.leader - s.fork), 0, 0.9);
                // the first 6 of 13 segments are below the fork
                const at = trunk.?.at((6 + 7 * t) / 13.0);
                start = at.p;
                radius = @min(at.r * 0.8, radius);
            } else {
                const at = trunk.?.at(0.85 + 0.14 * @as(f32, @floatFromInt(i % 3)) / 2);
                start = at.p;
                radius = r * s.limb_radius;
            }
            const span = length(lobe.c - start);
            limb.* = try g.branch(start, lobe.c, 7, s.limb_gnarl, mul(up, s.arch * span), radius, r * 0.1, if (lobe.from == null) 1 else 2);
        }

        for (lobes.items, limbs) |lobe, limb| {
            for (0..s.boughs) |i| {
                const t = 0.35 + 0.65 * (@as(f32, @floatFromInt(i)) + g.float()) / @as(f32, @floatFromInt(s.boughs));
                const from = limb.at(if (i + 1 == s.boughs) 1 else t);
                var aim = g.direction();
                aim[1] = aim[1] * 0.8 + 0.15;
                const target = lobe.c + normalize(aim) * lobe.r * @as(V, @splat(g.range(0.6, 0.95)));
                const span = length(target - from.p);
                const limb_end = try g.branch(from.p, target, 3, s.limb_gnarl, mul(up, (s.arch + s.hang * 0.2) * span), @min(from.r * 0.75, r * 0.3), r * 0.05, 2);
                for (0..s.twigs) |k| {
                    const along = 0.25 + 0.75 * (@as(f32, @floatFromInt(k)) + g.float()) / @as(f32, @floatFromInt(s.twigs));
                    const root = limb_end.at(if (k + 1 == s.twigs) 1 else along);
                    var heading = root.dir + mul(g.direction(), 1.1) + mul(normalize(root.p - lobe.c), 0.6);
                    heading[1] += 0.2 - 1.3 * s.hang;
                    const end = root.p + mul(normalize(heading), s.twig * g.range(0.7, 1.2));
                    const twig = try g.branch(root.p, end, 2, 0.08, mul(up, 0.15 * s.hang * s.twig), @min(root.r * 0.8, r * 0.09), r * 0.025, 3);
                    for (0..s.leaves) |m| {
                        const place: f32 = if (m == 0) 1 else g.range(0.1, 0.9);
                        const at = twig.at(place);
                        try g.site(s, lobes.items, lobe, at.p, at.dir);
                    }
                }
                try g.site(s, lobes.items, lobe, limb_end.at(0.65).p, limb_end.at(0.65).dir);
            }
        }

        // leaves about the leader, so that the middle of the crown is not hollow
        for (0..s.core) |i| {
            const t = (@as(f32, @floatFromInt(i)) + g.float()) / @as(f32, @floatFromInt(s.core));
            const at = trunk.?.at((6 + 7 * (0.2 + 0.8 * t)) / 13.0);
            var out = g.direction();
            out[1] *= 0.5;
            const p = at.p + mul(out, g.range(0.04, 0.17) * (1.2 - 0.7 * t));
            try g.site(s, lobes.items, .{ .c = .{ at.p[0], p[1], at.p[2] }, .r = @splat(0.2) }, p, normalize(out));
        }

        switch (lod) {
            .near => {
                for (g.branches.items) |b| {
                    const sides: u32 = switch (b.rank) {
                        0 => 10,
                        1 => 7,
                        2 => if (b.points.len > 4) 5 else 3,
                        else => 3,
                    };
                    try g.tube(b, sides, if (b.rank >= 2) b.points.len - 1 else 1);
                }
                for (g.sites.items) |at| try g.card(s, at);
            },
            .middle => {
                for (g.branches.items) |b| {
                    if (b.rank == 0) try g.tube(b, 6, 2) else if (b.points.len > 4) try g.tube(b, 3, 2);
                }
                try g.clusters(s, 134, 2, 1.1);
            },
            .far => {
                for (g.branches.items) |b| {
                    if (b.rank == 0) try g.tube(b, 3, 7) else if (b.rank == 1 and g.wood.indices.items.len < 18 * 3) try g.tube(b, 3, 7);
                }
                try g.clusters(s, 24, 2, if (s.hang > 0) 1.3 else if (s.stems) 1.12 else 1.05);
            },
        }
    }

    /// A smooth path through `knots`, roughened.
    fn curve(g: *Grower, knots: []const V, segments: usize, gnarl: f32, r0: f32, r1: f32, rank: u8) !Branch {
        const points = try g.arena.alloc(V, segments + 1);
        const radii = try g.arena.alloc(f32, segments + 1);
        var drift: V = @splat(0);
        for (points, radii, 0..) |*p, *r, i| {
            const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(segments));
            const f = @min(t * @as(f32, @floatFromInt(knots.len - 1)), @as(f32, @floatFromInt(knots.len - 1)) - 0.001);
            const k: usize = @intFromFloat(f);
            const u = f - @floor(f);
            const a = knots[k -| 1];
            const b = knots[k];
            const c = knots[k + 1];
            const d = knots[@min(k + 2, knots.len - 1)];
            const spline = mul(b, 2) + mul(c - a, u) + mul(mul(a, 2) - mul(b, 5) + mul(c, 4) - d, u * u) + mul(mul(b - c, 3) + d - a, u * u * u);
            drift = mul(drift, 0.45) + mul(g.direction(), gnarl);
            p.* = mul(spline, 0.5) + mul(drift, @min(1, 5 * t * (1 - t)));
            r.* = r0 + (r1 - r0) * @sqrt(t);
        }
        const out: Branch = .{ .points = points, .radii = radii, .rank = rank };
        try g.branches.append(g.arena, out);
        return out;
    }

    /// The old tree: long crooked limbs that reach out level and droop, under a net of fine twigs.
    fn veteran(g: *Grower, lod: Lod) !void {
        const s: Shape = .{ .fork = 0.24, .boughs = 0, .twigs = 0, .leaves = 0, .twig = 0, .card = 0.082, .layer = .broadleaf, .other = .blossom, .other_share = 0.82, .far_layer = .clump, .crown = .{ 0, 0.55, 0 } };
        const r = g.trunk_radius;
        const lean = g.range(0, tau);
        const fork: V = .{ @cos(lean) * 0.035, s.fork, @sin(lean) * 0.035 };
        const trunk = try g.curve(&.{ .{ 0, -0.03, 0 }, .{ -fork[0] * 0.6, 0.09, -fork[2] * 0.6 }, fork }, 7, 0.011, r * 1.12, r * 0.86, 0);

        var limbs: [10]Branch = undefined;
        const turn = g.range(0, tau);
        for (&limbs, 0..) |*limb, i| {
            const level = i < 6;
            const angle = turn + if (level) tau * @as(f32, @floatFromInt(i)) / 6.0 + g.range(-0.3, 0.3) else tau * (@as(f32, @floatFromInt(i - 6)) + 0.4) / 4.0 + g.range(-0.4, 0.4);
            const out: V = .{ @cos(angle), 0, @sin(angle) };
            const from = trunk.at(if (level) g.range(0.72, 0.98) else 1).p;
            const aside = mul(cross(out, up), g.range(-0.09, 0.09));
            const reach = if (level) g.range(0.6, 0.76) else g.range(0.16, 0.44);
            const high = if (level) g.range(0.4, 0.57) else g.range(0.8, 0.93);
            var knots: [4]V = .{ from, mul(out, reach * 0.34) + aside, mul(out, reach * 0.7) - aside, mul(out, reach) };
            knots[1][1] = from[1] + (high - from[1]) * 0.6;
            knots[2][1] = if (level) high + g.range(-0.01, 0.05) else from[1] + (high - from[1]) * 0.82;
            knots[3][1] = if (level) high - g.range(0.08, 0.15) else high;
            limb.* = try g.curve(&knots, 10, 0.014, r * @as(f32, if (level) 0.6 else 0.52), r * 0.07, 1);
        }

        const branches = 9;
        for (limbs, 0..) |limb, i| {
            for (0..branches) |k| {
                const t = 0.24 + 0.76 * (@as(f32, @floatFromInt(k)) + g.float()) / branches;
                const root = limb.at(if (k + 1 == branches) 1 else t);
                const side = normalize(cross(root.dir, up));
                const hand: f32 = if ((k + i) % 2 == 0) 1 else -1;
                var heading = mul(root.dir, 0.55) + mul(side, hand * g.range(0.5, 1.1)) + mul(g.direction(), 0.35);
                heading[1] += g.range(-0.15, 0.95);
                const long = g.range(0.12, 0.24) * (1.15 - 0.4 * t);
                const end = root.p + mul(normalize(heading), long);
                const mid = lerp(root.p, end, 0.5) + mul(up, long * 0.14) + mul(g.direction(), long * 0.16);
                const spur = try g.curve(&.{ root.p, mid, end - mul(up, long * 0.08) }, 4, 0.006, @min(root.r * 0.7, r * 0.17), r * 0.03, 2);
                const hub = lerp(root.p, end, 0.5) - mul(up, 0.05);
                for (0..7) |m| {
                    const along = 0.15 + 0.85 * (@as(f32, @floatFromInt(m)) + g.float()) / 7.0;
                    const at = spur.at(if (m == 6) 1 else along);
                    var spread = at.dir * @as(V, @splat(0.5)) + g.direction();
                    spread[1] += 0.25;
                    const tip = at.p + mul(normalize(spread), g.range(0.045, 0.1));
                    const twig = try g.curve(&.{ at.p, lerp(at.p, tip, 0.5) + mul(g.direction(), 0.012), tip }, 2, 0.003, r * 0.04, r * 0.016, 3);
                    for ([3]f32{ 1, 0.65, 0.3 }) |place| {
                        const spot = twig.at(place);
                        try g.airy(s, spot.p, spot.dir, hub);
                    }
                }
                const near_end = spur.at(0.45);
                try g.airy(s, near_end.p, near_end.dir, hub);
            }
        }

        switch (lod) {
            .near => {
                for (g.branches.items) |b| try g.tube(b, switch (b.rank) {
                    0 => 10,
                    1 => 7,
                    2 => 4,
                    else => 3,
                }, if (b.rank == 3) b.points.len - 1 else 1);
                for (g.sites.items) |at| try g.card(s, at);
            },
            .middle => {
                for (g.branches.items) |b| {
                    if (b.rank == 0) try g.tube(b, 6, 3) else if (b.rank == 1) try g.tube(b, 3, 2);
                }
                try g.clusters(s, 370, 1, 0.8);
            },
            .far => {
                try g.tube(trunk, 3, 7);
                for (limbs[0..3]) |limb| try g.tube(limb, 3, 5);
                try g.clusters(s, 58, 1, 0.95);
            },
        }
    }

    fn airy(g: *Grower, s: Shape, p: V, dir: V, hub: V) !void {
        const open = std.math.clamp(length((p - s.crown) * V{ 0.8, 1.4, 0.8 }) / 0.5, 0, 1);
        const layer = if (g.float() < s.other_share) s.other else s.layer;
        try g.sites.append(g.arena, .{ .at = p, .dir = dir, .hub = hub, .occ = 0.55 + 0.45 * open, .layer = layer, .size = s.card * g.range(0.75, 1.25) });
    }

    fn site(g: *Grower, s: Shape, lobes: []const Lobe, lobe: Lobe, p: V, dir: V) !void {
        // buried in every lobe means in the shade
        var depth: f32 = 10;
        for (lobes) |other| depth = @min(depth, length((p - other.c) / other.r));
        const open = std.math.clamp((depth - 0.35) / 0.7, 0, 1);
        const low = std.math.clamp((p[1] - lobe.c[1]) / lobe.r[1] * 0.5 + 0.5, 0, 1);
        const outer = std.math.clamp(length((p - s.crown) * V{ 1, 1.3, 1 }) / 0.45, 0, 1);
        const layer = if (g.float() < s.other_share) s.other else s.layer;
        try g.sites.append(g.arena, .{ .at = p, .dir = dir, .hub = lobe.c, .occ = std.math.clamp((0.25 + 0.75 * open) * (0.65 + 0.35 * low) * (0.6 + 0.4 * outer), 0, 1), .layer = layer, .size = s.card * g.range(0.75, 1.2) });
    }

    /// Normals of the whole lobe and crown, so that foliage shades as soft volumes.
    fn soft(p: V, hub: V, crown: V) V {
        return normalize(mul(normalize(p - hub), 0.4) + mul(normalize(p - crown), 0.8) + mul(up, 0.35));
    }

    fn card(g: *Grower, s: Shape, at: Site) !void {
        var heading = mul(at.dir, 0.7) + mul(g.direction(), 0.9);
        if (s.hang > 0) heading = mul(g.direction(), 0.4) - up;
        const axis = normalize(heading);
        const side = normalize(cross(axis, g.direction()));
        const root = at.at - mul(axis, at.size * 0.22);
        const spine = [2]V{ root, root + mul(axis, at.size) };
        const normals = [2]V{ soft(spine[0], at.hub, s.crown), soft(spine[1], at.hub, s.crown) };
        try g.strip(&spine, &normals, mul(side, at.size * 0.5), at.layer, at.occ);
    }

    /// Fewer and larger cards in the places of many small ones (k-means over the sites).
    /// `crossed` cards share each place, so that none vanishes when seen edge on.
    fn clusters(g: *Grower, s: Shape, wanted: usize, crossed: usize, grow: f32) !void {
        const sites = g.sites.items;
        const k = @min(wanted, sites.len);
        const Cluster = struct { c: V, sum: V = @splat(0), hub: V = @splat(0), count: f32 = 0, spread: f32 = 0, occ: f32 = 0, other: f32 = 0 };
        const all = try g.arena.alloc(Cluster, k);
        const centres = try g.arena.alloc(V, sites.len);
        for (centres, sites) |*c, at| c.* = at.at + mul(at.dir, at.size * 0.25);
        for (all, 0..) |*c, i| c.* = .{ .c = centres[i * sites.len / k] };
        const owner = try g.arena.alloc(usize, sites.len);
        for (0..5) |round| {
            for (centres, owner) |p, *o| {
                var best: f32 = 1e9;
                for (all, 0..) |c, i| {
                    const d = dot(p - c.c, p - c.c);
                    if (d < best) {
                        best = d;
                        o.* = i;
                    }
                }
            }
            if (round == 4) break;
            for (all) |*c| {
                c.sum = @splat(0);
                c.count = 0;
            }
            for (centres, owner) |p, o| {
                all[o].sum += p;
                all[o].count += 1;
            }
            for (all) |*c| {
                if (c.count > 0) c.c = mul(c.sum, 1 / c.count);
            }
        }
        for (all) |*c| c.count = 0;
        for (sites, centres, owner) |at, p, o| {
            const c = &all[o];
            c.count += 1;
            c.spread += dot(p - c.c, p - c.c);
            c.hub += at.hub;
            c.occ += at.occ;
            c.other += @floatFromInt(@intFromBool(at.layer == .blossom));
        }
        for (all) |c| {
            if (c.count == 0) continue;
            const size = (@sqrt(c.spread / c.count) * 2.4 + s.card * (0.55 + 0.04 * @min(c.count, 10))) * grow;
            const layer: Layer = if (g.float() < c.other / c.count * 1.15) .blossom_clump else s.far_layer;
            const upright = layer != .birch;
            var lean = mul(g.direction(), 0.75) + up;
            if (s.hang > 0) lean = mul(g.direction(), 0.35) + up;
            // a hanging spray has its root at the top
            const axis = mul(normalize(lean), if (upright) 1 else -1);
            var side = normalize(cross(axis, g.direction()));
            const hub = mul(c.hub, 1 / c.count);
            const narrow: f32 = if (s.hang > 0 and crossed == 1) 0.45 else 0.55;
            const vary = g.range(0.7, 1.3);
            for (0..crossed) |_| {
                const spine = [2]V{ c.c - mul(axis, size * vary * 0.5), c.c + mul(axis, size * vary * 0.5) };
                const normals = [2]V{ soft(spine[0], hub, s.crown), soft(spine[1], hub, s.crown) };
                try g.strip(&spine, &normals, mul(side, size * vary * narrow), layer, @min(1, c.occ / c.count + @as(f32, if (g.species == .bush_wide and wanted < 40) 0.26 else 0.07)));
                side = normalize(cross(axis, side));
            }
        }
    }

    /// A card along a spine from the twig's root to its tip.
    fn strip(g: *Grower, spine: []const V, normals: []const V, half: V, layer: Layer, occ: f32) !void {
        const part = &g.leaves;
        const first: u32 = @intCast(part.vertices.items.len);
        const bucket = @floor(std.math.clamp(occ, 0, 1) * 15);
        const base: f32 = @floatFromInt(@backingInt(layer));
        for (spine, normals, 0..) |p, n, i| {
            const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(spine.len - 1));
            const v = 0.998 - 0.996 * t;
            for ([2]f32{ -1, 1 }) |side| {
                try part.vertices.append(g.arena, .{ .position = p + mul(half, side), .normal = n, .uv = .{ base + @as(f32, if (side < 0) 0.002 else 0.998), bucket + v } });
            }
        }
        for (0..spine.len - 1) |i| {
            const a = first + @as(u32, @intCast(i)) * 2;
            try part.indices.appendSlice(g.arena, &.{ a, a + 1, a + 3, a, a + 3, a + 2 });
        }
    }

    /// Bark around a branch, keeping every `step`th point.
    fn tube(g: *Grower, b: Branch, sides: u32, step: usize) !void {
        const part = &g.wood;
        const first: u32 = @intCast(part.vertices.items.len);
        const r = g.trunk_radius;
        const repeat: f32 = @max(1, @round(b.radii[0] / r * 2));
        var frame: V = if (@abs(b.points[1][0] - b.points[0][0]) > @abs(b.points[1][1] - b.points[0][1])) .{ 0, 0, 1 } else .{ 1, 0, 0 };
        var rows: u32 = 0;
        var along: f32 = 0;
        var previous = b.points[0];
        const last = b.points.len - 1;
        var i: usize = 0;
        // a root flare needs rings close to the ground
        const flared = b.rank == 0 and b.points[0][1] < 0;
        var extra: usize = if (flared and sides > 4) 2 else 0;
        while (true) {
            var p = b.points[i];
            var radius = b.radii[i];
            if (flared and i == 0 and extra < 2 and sides > 4) {
                const t: f32 = if (extra == 1) 0.2 else 0.5;
                p = lerp(b.points[0], b.points[1], t);
                radius = b.radii[0] + (b.radii[1] - b.radii[0]) * t;
            }
            const tangent = normalize(b.points[@min(i + 1, last)] - b.points[i -| 1]);
            frame = normalize(frame - mul(tangent, dot(frame, tangent)));
            const other = cross(frame, tangent);
            along += length(p - previous);
            previous = p;
            for (0..sides + 1) |k| {
                const u = @as(f32, @floatFromInt(k % sides)) / @as(f32, @floatFromInt(sides));
                const a = u * tau;
                const n = mul(frame, @cos(a)) + mul(other, @sin(a));
                var wide = radius;
                if (b.rank == 0) {
                    const foot = @exp(-@max(p[1], 0) / (r * 0.9));
                    wide *= 1 + foot * (0.45 + 0.3 * @sin(a * 3)) + 0.09 * @sin(a * 3 + p[1] * 31) * @as(f32, if (g.species == .old_blossom) 1.8 else 0.6);
                }
                try part.vertices.append(g.arena, .{ .position = p + mul(n, wide), .normal = n, .uv = .{ @as(f32, @floatFromInt(k)) / @as(f32, @floatFromInt(sides)) * repeat, along / (tau * r) } });
            }
            rows += 1;
            if (extra > 0) {
                extra -= 1;
                if (extra == 0) i = @min(step, last);
                continue;
            }
            if (i == last) break;
            i = @min(i + step, last);
        }
        for (0..rows - 1) |row| {
            for (0..sides) |k| {
                const a = first + @as(u32, @intCast(row)) * (sides + 1) + @as(u32, @intCast(k));
                try part.indices.appendSlice(g.arena, &.{ a, a + 1, a + sides + 2, a, a + sides + 2, a + sides + 1 });
            }
        }
    }

    fn conifer(g: *Grower, lod: Lod) !void {
        const young = g.species == .spruce_young;
        const r = g.trunk_radius;
        const lowest: f32 = if (young) 0.06 else 0.17;
        const widest: f32 = if (young) 0.3 else 0.23;
        const lean = [2]f32{ g.range(-0.012, 0.012), g.range(-0.012, 0.012) };
        const trunk = try g.branch(.{ 0, -0.03, 0 }, .{ lean[0], 0.97, lean[1] }, 10, 0.004, @splat(0), r * 1.08, r * 0.08, 0);
        const sides: u32 = switch (lod) {
            .near => 10,
            .middle => 5,
            .far => 3,
        };
        try g.tube(trunk, sides, switch (lod) {
            .near => 1,
            .middle => 5,
            .far => 10,
        });

        const whorls: u32 = if (young) 18 else 21;
        const span = 0.93 - lowest;
        const turn = g.range(0, tau);
        for (0..whorls) |w| {
            const t = @as(f32, @floatFromInt(w)) / @as(f32, @floatFromInt(whorls));
            const reach = widest * std.math.pow(f32, 1 - t * 0.94, 0.8) * g.range(0.82, 1.15);
            const count: u32 = if (t > 0.75) 4 else 5;
            for (0..count) |i| {
                const height = lowest + span * t + g.range(-0.014, 0.014);
                const angle = turn + tau * @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(count)) + 2.4 * @as(f32, @floatFromInt(w)) + g.range(-0.3, 0.3);
                const out: V = .{ @cos(angle), 0, @sin(angle) };
                const long = reach * g.range(0.75, 1.15);
                const from = trunk.at((height + 0.03) / 1.0).p;
                // old boughs droop low down, young ones at the top reach upwards
                const rise = long * (-0.42 + 0.85 * t * t + g.range(-0.08, 0.08));
                var end = from + mul(out, long) + mul(up, rise);
                end[1] = @max(end[1], 0.015);
                const sag: V = .{ 0, -long * 0.16 * (1 - t), 0 };
                const path = [4]V{ from, lerp(from, end, 0.36) + sag, lerp(from, end, 0.7) + sag, end + mul(up, long * 0.07) };
                const side = normalize(cross(out, up));
                if (lod == .near) {
                    var points = path;
                    points[3] = lerp(path[2], path[3], 0.2);
                    var radii = [4]f32{ r * 0.22 * (1 - t * 0.6), r * 0.15 * (1 - t * 0.6), r * 0.09, r * 0.03 };
                    try g.tube(.{ .points = &points, .radii = &radii, .rank = 3 }, 3, 1);
                }
                const occ = std.math.clamp(0.45 + 0.5 * t + g.range(-0.1, 0.25), 0, 1);
                switch (lod) {
                    .near => {
                        try g.bough(&.{ path[0], path[1], path[3] }, side, long * 0.42, g.range(-0.3, 0.3), occ);
                        // two tilted sprays give the bough body from the side
                        for ([2]f32{ -1, 1 }) |hand| {
                            const a = lerp(path[1], path[0], 0.4);
                            const tip = path[2] + mul(side, hand * long * 0.26) - mul(up, long * 0.06);
                            try g.bough(&.{ a, lerp(a, tip, 0.5) + mul(up, long * 0.04), tip }, normalize(cross(tip - a, up)), long * 0.24, hand * g.range(0.5, 1.0), occ * 0.85);
                        }
                        const hang = lerp(path[1], path[2], 0.5);
                        try g.bough(&.{ path[1] + mul(up, long * 0.03), lerp(hang, path[2], 0.6) - mul(up, long * 0.12), path[3] - mul(up, long * 0.1) }, side, long * 0.2, 1.25, occ * 0.7);
                    },
                    .middle => try g.bough(&.{ path[0], path[1], path[3] + mul(out, long * 0.05) }, side, long * 0.55, g.range(-0.7, 0.7), occ),
                    .far => {},
                }
            }
        }

        // tiers seen from the side: the crown's body from far off, its core nearer by
        const tiers: u32 = switch (lod) {
            .near => 14,
            .middle => 9,
            .far => 14,
        };
        const planes: u32 = switch (lod) {
            .near => 2,
            .middle => 2,
            .far => 3,
        };
        for (0..tiers) |i| {
            const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(tiers));
            const scale: f32 = switch (lod) {
                .near => 0.55,
                .middle => 0.75,
                .far => 1.18,
            };
            const low = lowest + span * t - (if (young) @as(f32, 0.06) else 0.05);
            const half = (widest * std.math.pow(f32, 1 - t * 0.93, 0.8) + 0.012) * scale;
            const high = @min(1.0, low + span / @as(f32, @floatFromInt(tiers)) * 2.3 + 0.04);
            for (0..planes) |p| {
                const angle = turn + std.math.pi * @as(f32, @floatFromInt(p)) / @as(f32, @floatFromInt(planes)) + 2.4 * @as(f32, @floatFromInt(i)) + g.range(-0.2, 0.2);
                const side: V = .{ @cos(angle), 0, @sin(angle) };
                const tilt = mul(cross(side, up), g.range(-0.03, 0.03));
                const spine = [2]V{ .{ 0, @max(low, -0.01), 0 }, V{ 0, high, 0 } + tilt };
                const n = normalize(cross(side, up) + mul(up, 0.7));
                try g.strip(&spine, &.{ n, n }, mul(side, half * g.range(0.9, 1.1)), .conifer_far, (if (lod == .far) @as(f32, 0.27) else 0.45) + 0.5 * t);
            }
        }
        // the leader shoot
        for (0..if (lod == .far) 0 else 3) |i| {
            const angle = turn + std.math.pi / 3.0 * @as(f32, @floatFromInt(i));
            const side: V = .{ @cos(angle), 0, @sin(angle) };
            const spine = [2]V{ .{ lean[0], 0.88, lean[1] }, .{ lean[0], 1.0, lean[1] } };
            const n = normalize(cross(side, up) + up);
            try g.strip(&spine, &.{ n, n }, mul(side, 0.03), .conifer, 1);
        }
        if (lod == .near and !young) {
            for (0..11) |i| {
                const angle = g.range(0, tau);
                const out: V = .{ @cos(angle), 0, @sin(angle) };
                const from: V = .{ 0, 0.05 + 0.011 * @as(f32, @floatFromInt(i)), 0 };
                _ = try g.branch(from, from + mul(out, g.range(0.05, 0.11)) - mul(up, g.range(0.0, 0.03)), 2, 0.1, @splat(0), r * 0.12, r * 0.02, 3);
                try g.tube(g.branches.items[g.branches.items.len - 1], 3, 1);
            }
        }
    }

    /// A conifer spray lying along `spine`, rolled about it.
    fn bough(g: *Grower, spine: []const V, side: V, half: f32, roll: f32, occ: f32) !void {
        const axis = normalize(spine[spine.len - 1] - spine[0]);
        const normal = normalize(cross(side, axis));
        const across = mul(side, @cos(roll)) + mul(normal, @sin(roll));
        var normals: [3]V = undefined;
        for (normals[0..spine.len], spine) |*n, p| n.* = normalize(normalize(.{ p[0], 0.001, p[2] }) + mul(up, 0.7));
        try g.strip(spine, normals[0..spine.len], mul(across, half), .conifer, occ);
    }

    /// Makes the highest point exactly 1 and keeps everything just above the ground.
    fn fit(g: *Grower) void {
        var top: f32 = 0;
        for ([2]*Part{ &g.wood, &g.leaves }) |part| {
            for (part.vertices.items) |v| top = @max(top, v.position[1]);
        }
        const scale = 1 / top;
        for ([2]*Part{ &g.wood, &g.leaves }) |part| {
            for (part.vertices.items) |*v| {
                for (&v.position) |*x| x.* *= scale;
                v.position[1] = @max(v.position[1], -0.03);
                v.normal = normalize(v.normal);
            }
        }
    }
};

test "trees are sound, within budget and deterministic" {
    const gpa = std.testing.allocator;
    var vertices: usize = 0;
    var indices: usize = 0;
    for (std.enums.values(Species)) |species| {
        for (0..variants) |variant| {
            for (std.enums.values(Lod)) |lod| {
                const tree = try build(gpa, species, @intCast(variant), lod);
                defer tree.deinit(gpa);
                const again = try build(gpa, species, @intCast(variant), lod);
                defer again.deinit(gpa);
                var top: f32 = 0;
                var triangles: usize = 0;
                for ([2]Mesh{ tree.wood, tree.leaves }, [2]Mesh{ again.wood, again.leaves }) |m, other| {
                    try std.testing.expectEqualSlices(u32, m.indices, other.indices);
                    try std.testing.expectEqualSlices(u8, std.mem.sliceAsBytes(m.vertices), std.mem.sliceAsBytes(other.vertices));
                    for (m.indices) |i| try std.testing.expect(i < m.vertices.len);
                    for (m.vertices) |v| {
                        try std.testing.expect(v.position[1] >= -0.05 and v.position[1] <= 1.02);
                        try std.testing.expectApproxEqAbs(1, length(v.normal), 1e-3);
                        top = @max(top, v.position[1]);
                    }
                    vertices += m.vertices.len;
                    indices += m.indices.len;
                    triangles += m.indices.len / 3;
                }
                try std.testing.expectApproxEqAbs(1, top, 1e-4);
                const most: usize = switch (lod) {
                    .near => if (species == .old_blossom) 13000 else 7000,
                    .middle => if (species == .old_blossom) 1100 else 900,
                    .far => if (species == .old_blossom) 160 else 120,
                };
                try std.testing.expect(triangles <= most);
                if (lod == .near) try std.testing.expect(triangles >= 3000);
            }
        }
    }
    try std.testing.expect(indices <= 420_000);
    try std.testing.expect(vertices <= 280_000);
}
