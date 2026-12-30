//! A 4 x 4 m patch of meadow that the vertex shader places, bends and thins out.
//! position = (root x, kind, root z), normal = offset from the root in metres at full size,
//! uv.x = floor(rank * 1024) + u, uv.y = v: from the root up for blades and stems, as the atlas for cards.
//! For blades and stems the fraction of `kind` is the turn about the vertical, 0.999 for a whole one.
const std = @import("std");
const Vertex = @import("scene.zig").Vertex;
const Mesh = @import("trees.zig").Mesh;

pub const Level = enum { near, middle, far };
pub const Kind = enum(u8) { blade, clock, yellow, weed, seed, stem };
pub const side = 4.0;

/// Items of each level are those whose rank, in 1024ths, is below this.
pub fn ranks(level: Level) u32 {
    return switch (level) {
        .near => 1024,
        .middle => 307,
        .far => 72,
    };
}

const area = side * side;
/// Blades stand on a jittered grid of this many each way.
const columns = 72;
const blades: u32 = columns * columns;
const clocks: u32 = 6 * area;
const yellows: u32 = 6 * area;
const weed_leaves: u32 = 5 * area;
const rosettes: u32 = weed_leaves / 5;
const seeds: u32 = 20;
const items: u32 = blades + clocks + yellows + rosettes + seeds;

const Item = struct { kind: Kind, root: [2]f32, rank: u32, seed: u64, leaves: u32 = 0 };

/// Blades and stems are solid; the rest are cards cut out of the atlas.
pub const Patch = struct {
    solid: Mesh,
    cards: Mesh,

    pub fn deinit(p: Patch, gpa: std.mem.Allocator) void {
        for ([2]Mesh{ p.solid, p.cards }) |m| {
            gpa.free(m.vertices);
            gpa.free(m.indices);
        }
    }
};

pub fn build(gpa: std.mem.Allocator, level: Level) !Patch {
    const all = try gpa.alloc(Item, items);
    defer gpa.free(all);
    var r: Random = .{ .state = 0x6d656164 };
    for (all, 0..) |*item, i| {
        var n: u32 = @intCast(i);
        var kind: Kind = .blade;
        if (n >= blades) {
            n -= blades;
            kind = .clock;
            for ([_]struct { Kind, u32 }{ .{ .clock, clocks }, .{ .yellow, yellows }, .{ .weed, rosettes }, .{ .seed, seeds } }) |group| {
                kind = group[0];
                if (n < group[1]) break;
                n -= group[1];
            }
        }
        // grass on a jittered grid, the rest anywhere
        var root: [2]f32 = if (kind == .blade) .{
            (@as(f32, @floatFromInt(n % columns)) + r.float()) * side / columns,
            (@as(f32, @floatFromInt(n / columns)) + r.float()) * side / columns,
        } else .{ r.range(0, side), r.range(0, side) };
        if (kind == .blade) {
            // drawn towards the nearest tuft
            const tufts = 16.0 / side;
            for (&root) |*c| {
                const cell = @floor(c.* * tufts);
                c.* += ((cell + 0.5) / tufts - c.*) * 0.4;
            }
        } else if (kind == .clock or kind == .yellow) {
            // flowers in groups of six
            var group: Random = .{ .state = @as(u64, n / 6) *% 0xd1b54a32d192ed03 +% @backingInt(kind) };
            for (&root) |*c| c.* = @mod(group.range(0, side) + r.range(-0.3, 0.3), side);
        }
        // flowers have low ranks, to be seen further off than the grass
        const top: f32 = if (kind == .clock or kind == .yellow) 307 else 1024;
        item.* = .{ .kind = kind, .root = root, .rank = @intFromFloat(r.float() * top), .seed = r.state ^ i *% 0x9e3779b97f4a7c15 };
        if (kind == .weed) item.leaves = ([4]u32{ 4, 6, 5, 5 })[n % 4];
    }
    std.mem.sort(Item, all, {}, struct {
        fn less(_: void, a: Item, b: Item) bool {
            return a.rank < b.rank;
        }
    }.less);

    var b: Builder = .{ .gpa = gpa };
    defer for (&b.parts) |*part| {
        part.vertices.deinit(gpa);
        part.indices.deinit(gpa);
    };
    for (all) |item| {
        if (item.rank >= ranks(level)) break;
        try b.item(item, level);
    }
    var out: [2]Mesh = undefined;
    for (&out, &b.parts) |*m, *part| m.* = .{ .vertices = try part.vertices.toOwnedSlice(gpa), .indices = try part.indices.toOwnedSlice(gpa) };
    return .{ .solid = out[0], .cards = out[1] };
}

const Random = struct {
    state: u64,

    fn float(r: *Random) f32 {
        r.state +%= 0x9e3779b97f4a7c15;
        var z = r.state;
        z = (z ^ (z >> 30)) *% 0xbf58476d1ce4e5b9;
        z = (z ^ (z >> 27)) *% 0x94d049bb133111eb;
        return @as(f32, @floatFromInt((z ^ (z >> 31)) >> 40)) / (1 << 24);
    }

    fn range(r: *Random, low: f32, high: f32) f32 {
        return low + (high - low) * r.float();
    }
};

/// Smooth noise in 0..1 that repeats with the patch.
fn noise(x: f32, z: f32, cells: u32) f32 {
    const scale = @as(f32, @floatFromInt(cells)) / side;
    const p = [2]f32{ x * scale, z * scale };
    var value: f32 = 0;
    for (0..2) |j| {
        for (0..2) |i| {
            const cx = (@as(u32, @intFromFloat(p[0])) + @as(u32, @intCast(i))) % cells;
            const cz = (@as(u32, @intFromFloat(p[1])) + @as(u32, @intCast(j))) % cells;
            var r: Random = .{ .state = cx *% 7919 +% cz *% 104729 +% cells };
            var weight: f32 = 1;
            for (p, [2]usize{ i, j }) |v, k| {
                const f = v - @floor(v);
                const s = f * f * (3 - 2 * f);
                weight *= if (k == 0) 1 - s else s;
            }
            value += weight * r.float();
        }
    }
    return value;
}

const Point = [3]f32;

fn add(a: Point, b: Point) Point {
    return .{ a[0] + b[0], a[1] + b[1], a[2] + b[2] };
}

fn mul(a: Point, s: f32) Point {
    return .{ a[0] * s, a[1] * s, a[2] * s };
}

const Part = struct {
    vertices: std.ArrayList(Vertex) = .empty,
    indices: std.ArrayList(u32) = .empty,
};

const Builder = struct {
    gpa: std.mem.Allocator,
    /// The solid part and the cards; `at` says which the next vertices and triangles go to.
    parts: [2]Part = .{ .{}, .{} },
    at: usize = 0,
    root: [2]f32 = .{ 0, 0 },
    rank: f32 = 0,
    turn: f32 = 0,

    fn vertex(b: *Builder, kind: Kind, offset: Point, u: f32, v: f32) !u32 {
        const solid = kind == .blade or kind == .stem;
        b.at = @intFromBool(!solid);
        const part = &b.parts[b.at];
        const index: u32 = @intCast(part.vertices.items.len);
        const turned: f32 = if (solid) b.turn / std.math.tau * 0.999 else 0;
        try part.vertices.append(b.gpa, .{
            .position = .{ b.root[0], @as(f32, @floatFromInt(@backingInt(kind))) + turned, b.root[1] },
            .normal = offset,
            .uv = .{ b.rank + std.math.clamp(u, 0.002, 0.998), std.math.clamp(v, 0.002, 0.998) },
        });
        return index;
    }

    fn triangle(b: *Builder, x: u32, y: u32, z: u32) !void {
        try b.parts[b.at].indices.appendSlice(b.gpa, &.{ x, y, z });
    }

    /// Rows of two along a spine from the root end; `upward` runs v from the root to the tip.
    fn strip(b: *Builder, kind: Kind, spine: []const Point, half: Point, upward: bool) !void {
        const first: u32 = @intCast(b.parts[@intFromBool(kind != .blade and kind != .stem)].vertices.items.len);
        for (spine, 0..) |p, i| {
            const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(spine.len - 1));
            const v = if (upward) t else 1 - t;
            _ = try b.vertex(kind, add(p, mul(half, -1)), 0, v);
            _ = try b.vertex(kind, add(p, half), 1, v);
        }
        for (0..spine.len - 1) |i| {
            const a = first + @as(u32, @intCast(i)) * 2;
            try b.triangle(a, a + 1, a + 3);
            try b.triangle(a, a + 3, a + 2);
        }
    }

    fn item(b: *Builder, it: Item, level: Level) !void {
        b.root = it.root;
        b.rank = @floatFromInt(it.rank);
        var r: Random = .{ .state = it.seed };
        const turn = r.range(0, std.math.tau);
        b.turn = turn;
        const out: Point = .{ @cos(turn), 0, @sin(turn) };
        const across: Point = .{ -out[2], 0, out[0] };
        switch (it.kind) {
            .blade => {
                const tussock = noise(it.root[0], it.root[1], 9) * 0.7 + noise(it.root[0], it.root[1], 23) * 0.3;
                const high = std.math.clamp(0.12 + 0.62 * (tussock - 0.22) + r.range(-0.14, 0.2), 0.1, 0.6);
                const half = mul(across, r.range(0.0012, 0.0032));
                const bend = r.range(0.1, 0.9);
                const mid = add(mul(out, bend * high * 0.3), .{ 0, high * (0.62 - 0.08 * bend), 0 });
                const tip = add(mul(out, bend * high), .{ 0, high * (1 - 0.45 * bend * bend), 0 });
                switch (level) {
                    .near => {
                        const a = try b.vertex(.blade, mul(half, -1), 0, 0);
                        const c = try b.vertex(.blade, half, 1, 0);
                        const d = try b.vertex(.blade, add(mid, mul(half, -0.7)), 0, 0.6);
                        const e = try b.vertex(.blade, add(mid, mul(half, 0.7)), 1, 0.6);
                        const t = try b.vertex(.blade, tip, 0.5, 1);
                        try b.triangle(a, c, e);
                        try b.triangle(a, e, d);
                        try b.triangle(d, e, t);
                    },
                    // widest halfway, so that a bent blade stays thin with one vertex less
                    .middle => {
                        const foot = try b.vertex(.blade, .{ 0, 0, 0 }, 0.5, 0);
                        const d = try b.vertex(.blade, add(mid, mul(half, -1.2)), 0, 0.6);
                        const e = try b.vertex(.blade, add(mid, mul(half, 1.2)), 1, 0.6);
                        const t = try b.vertex(.blade, tip, 0.5, 1);
                        try b.triangle(foot, e, d);
                        try b.triangle(d, e, t);
                    },
                    .far => {
                        const a = try b.vertex(.blade, mul(half, -1), 0, 0);
                        const c = try b.vertex(.blade, half, 1, 0);
                        try b.triangle(a, c, try b.vertex(.blade, tip, 0.5, 1));
                    },
                }
            },
            .clock, .yellow => {
                const clock = it.kind == .clock;
                const high = if (clock) r.range(0.25, 0.45) else r.range(0.1, 0.3);
                const top = add(mul(out, high * r.range(0.02, 0.22)), .{ 0, high, 0 });
                try b.strip(.stem, &.{ .{ 0, 0, 0 }, top }, mul(across, 0.0016), true);
                const half = if (clock) r.range(0.032, 0.042) else r.range(0.02, 0.026);
                if (clock) {
                    const axes = [3][2]Point{ .{ out, .{ 0, 1, 0 } }, .{ across, .{ 0, 1, 0 } }, .{ out, across } };
                    for (axes) |q| try b.strip(.clock, &.{ add(top, mul(q[1], -half)), add(top, mul(q[1], half)) }, mul(q[0], half), false);
                } else {
                    const tilt = r.range(0.1, 0.6);
                    const lean = mul(add(mul(out, @cos(tilt)), .{ 0, @sin(tilt), 0 }), half);
                    try b.strip(.yellow, &.{ add(top, mul(lean, -1)), add(top, lean) }, mul(across, half), false);
                    try b.strip(.yellow, &.{ add(top, .{ 0, -half * 0.6, 0 }), add(top, .{ 0, half * 0.5, 0 }) }, mul(across, half * 0.85), false);
                }
            },
            .weed => {
                for (0..it.leaves) |i| {
                    const a = turn + std.math.tau * @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(it.leaves)) + r.range(-0.4, 0.4);
                    const dir: Point = .{ @cos(a), 0, @sin(a) };
                    const long = r.range(0.08, 0.18);
                    const rise = r.range(0.25, 0.85);
                    const mid = add(mul(dir, long * 0.45), .{ 0, long * rise * 0.6, 0 });
                    const tip = add(mul(dir, long * 0.95), .{ 0, long * rise * 0.55, 0 });
                    try b.strip(.weed, &.{ .{ 0, 0.004, 0 }, mid, tip }, mul(.{ -dir[2], 0, dir[0] }, long * 0.4), false);
                }
            },
            .seed => {
                const high = r.range(0.4, 0.7);
                const mid = add(mul(out, high * 0.04), .{ 0, high * 0.55, 0 });
                const tip = add(mul(out, high * r.range(0.1, 0.28)), .{ 0, high, 0 });
                try b.strip(.seed, &.{ .{ 0, 0, 0 }, mid, tip }, mul(across, high * 0.065), false);
            },
            .stem => unreachable,
        }
    }
};

test "levels are prefixes of the same items" {
    const gpa = std.testing.allocator;
    var patches: [3]Patch = undefined;
    for (&patches, std.enums.values(Level)) |*p, level| p.* = try build(gpa, level);
    defer for (patches) |p| p.deinit(gpa);
    // per level, the items of the solid part and of the cards apart
    var lists: [3][2]std.ArrayList([3]f32) = @splat(@splat(.empty));
    defer for (&lists) |*pair| for (pair) |*l| l.deinit(gpa);
    for (patches, &lists) |patch, *pair| {
        for ([2]Mesh{ patch.solid, patch.cards }, pair) |m, *list| {
            var last: [3]f32 = @splat(-1);
            for (m.vertices) |v| {
                try std.testing.expect(v.position[0] >= 0 and v.position[0] <= side and v.position[2] >= 0 and v.position[2] <= side);
                const key = [3]f32{ v.position[0], v.position[2], @floor(v.uv[0]) };
                if (std.mem.eql(f32, &key, &last)) continue;
                if (list.items.len > 0) try std.testing.expect(key[2] >= last[2]);
                last = key;
                try list.append(gpa, key);
            }
            for (m.indices) |i| try std.testing.expect(i < m.vertices.len);
        }
    }
    // the grass grows all over the patch
    var quarters: [4]usize = @splat(0);
    for (patches[0].solid.vertices) |v| quarters[@intFromBool(v.position[0] > side / 2.0) + 2 * @as(usize, @intFromBool(v.position[2] > side / 2.0))] += 1;
    for (quarters) |q| try std.testing.expect(q > patches[0].solid.vertices.len / 5);
    for (lists[1..], [_]f32{ 0.3, 0.07 }, [_]f32{ 0.03, 0.015 }) |pair, share, within| {
        for (pair, lists[0]) |list, all| for (list.items, all.items[0..list.items.len]) |x, y| try std.testing.expectEqualSlices(f32, &x, &y);
        try std.testing.expectApproxEqAbs(share, @as(f32, @floatFromInt(pair[0].items.len)) / @as(f32, @floatFromInt(lists[0][0].items.len)), within);
    }
}
