//! The meshes of the hand tools, in metres: -Z forward, Y up, the palm at the origin.
const std = @import("std");
const scene = @import("scene.zig");
const Vertex = scene.Vertex;

const tau = 2.0 * std.math.pi;
const V = [3]f32;

/// Uploaded in this order after the built-in meshes; the first ones come from glTF files.
pub const Piece = enum {
    drill,
    wrench,
    crowbar,
    can,
    drill_bit,
    hole_saw,
    welder_grip,
    welder_neck,
    welder_nozzle,
    welder_trigger,
    welder_cable,
    grinder_body,
    grinder_grip,
    grinder_head,
    grinder_guard,
    grinder_disc,
    grinder_flange,
    grinder_label,
    nailer_body,
    nailer_black,
    nailer_magazine,
    nailer_nails,
    reel_flanges,
    reel_coil,
    reel_frame,
    reel_grip,
    trowel_blade,
    trowel_neck,
    trowel_handle,
    fab_shell,
    fab_dark,
    fab_glow,
    fab_metal,
    decal_body,
    decal_dark,
    decal_roll,
    decal_face,
    can_band,
    pencil_paint,
    pencil_wood,
    pencil_lead,
    tape_case,
    tape_grip,
    tape_metal,
    tape_blade,
    angle_arms,
    angle_knuckle,
    angle_display,
    impact_body,
    impact_dark,
    impact_hammer,
    impact_socket,
    hammer_handle,
    hammer_head,
};

pub fn id(piece: Piece) scene.MeshId {
    return @fromBackingInt(scene.mesh.count + @as(u32, @backingInt(piece)));
}

/// A glTF tool: which mesh of the file, and how it is turned and moved into the hand.
pub const Fit = struct {
    mesh: usize = 0,
    /// Turns about Y, then X, then Z, in that order, in degrees.
    turn: V = .{ 0, 0, 0 },
    move: V,
};

pub const fits = [_]Fit{
    .{ .turn = .{ -90, 0, 0 }, .move = .{ 0, -0.095, 0 } },
    .{ .turn = .{ 0, 0, 62 }, .move = .{ 0, 0, -0.07 } },
    .{ .turn = .{ 0, -90, 180 }, .move = .{ 0, 0, -0.13 } },
    .{ .turn = .{ 0, 0, 0 }, .move = .{ 0, -0.1, 0 } },
};

pub fn place(f: Fit, vertices: []Vertex) void {
    for (vertices) |*v| {
        inline for (.{ &v.position, &v.normal }) |p| {
            p.* = spin(p.*, 1, f.turn[0]);
            p.* = spin(p.*, 0, f.turn[1]);
            p.* = spin(p.*, 2, f.turn[2]);
        }
        v.position = add(v.position, f.move);
    }
}

fn spin(p: V, axis: usize, degrees: f32) V {
    const a = degrees * std.math.pi / 180.0;
    const i = (axis + 1) % 3;
    const j = (axis + 2) % 3;
    var out = p;
    out[i] = @cos(a) * p[i] - @sin(a) * p[j];
    out[j] = @sin(a) * p[i] + @cos(a) * p[j];
    return out;
}

fn add(a: V, b: V) V {
    return .{ a[0] + b[0], a[1] + b[1], a[2] + b[2] };
}
fn sub(a: V, b: V) V {
    return .{ a[0] - b[0], a[1] - b[1], a[2] - b[2] };
}
fn mul(a: V, s: f32) V {
    return .{ a[0] * s, a[1] * s, a[2] * s };
}
fn dot(a: V, b: V) f32 {
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
}
fn cross(a: V, b: V) V {
    return .{ a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0] };
}
fn norm(a: V) V {
    const l = @sqrt(dot(a, a));
    return if (l > 1e-12) mul(a, 1 / l) else .{ 0, 1, 0 };
}

/// A superellipse in the plane of its half axes `x` and `y`; `e` is 2 for an ellipse, more is squarer.
const Ring = struct {
    c: V,
    x: V,
    y: V,
    e: f32 = 2,

    fn at(r: Ring, i: usize, sides: usize) V {
        const a = @as(f32, @floatFromInt(i % sides)) / @as(f32, @floatFromInt(sides)) * tau;
        const c = @cos(a);
        const s = @sin(a);
        const p = 2 / r.e;
        return add(r.c, add(mul(r.x, std.math.copysign(std.math.pow(f32, @abs(c), p), c)), mul(r.y, std.math.copysign(std.math.pow(f32, @abs(s), p), s))));
    }
};

/// A ring across Z.
fn zr(z: f32, y: f32, half_width: f32, half_height: f32, e: f32) Ring {
    return .{ .c = .{ 0, y, z }, .x = .{ half_width, 0, 0 }, .y = .{ 0, half_height, 0 }, .e = e };
}
/// A ring across Y, for handles.
fn yr(y: f32, z: f32, half_width: f32, half_depth: f32, e: f32) Ring {
    return .{ .c = .{ 0, y, z }, .x = .{ half_width, 0, 0 }, .y = .{ 0, 0, half_depth }, .e = e };
}
/// A circle across X.
fn xr(x: f32, y: f32, z: f32, radius: f32) Ring {
    return .{ .c = .{ x, y, z }, .x = .{ 0, 0, radius }, .y = .{ 0, radius, 0 } };
}

pub const Builder = struct {
    gpa: std.mem.Allocator,
    vertices: std.ArrayList(Vertex) = .empty,
    indices: std.ArrayList(u32) = .empty,

    pub fn deinit(b: *Builder) void {
        b.vertices.deinit(b.gpa);
        b.indices.deinit(b.gpa);
    }

    fn vertex(b: *Builder, p: V, n: V) !u32 {
        const i: u32 = @intCast(b.vertices.items.len);
        try b.vertices.append(b.gpa, .{ .position = p, .normal = n });
        return i;
    }

    fn triangle(b: *Builder, x: u32, y: u32, z: u32) !void {
        try b.indices.appendSlice(b.gpa, &.{ x, y, z });
    }

    /// A flat triangle.
    fn flat(b: *Builder, p: [3]V, n: V) !void {
        const x = try b.vertex(p[0], n);
        const y = try b.vertex(p[1], n);
        const z = try b.vertex(p[2], n);
        try b.triangle(x, y, z);
    }

    fn strip(b: *Builder, p: [4]V, n: [4]V) !void {
        var i: [4]u32 = undefined;
        for (&i, p, n) |*out, point, normal| out.* = try b.vertex(point, normal);
        try b.triangle(i[0], i[1], i[2]);
        try b.triangle(i[0], i[2], i[3]);
    }

    /// Skins the rings, smooth; a ring given twice makes a sharp edge there. Both ends are closed.
    fn loft(b: *Builder, rings: []const Ring, sides: usize) !void {
        const first: u32 = @intCast(b.vertices.items.len);
        // which way round the rings go against the way they follow each other
        var next: usize = 1;
        while (next + 1 < rings.len and same3(rings[next].c, rings[0].c)) next += 1;
        const facing: f32 = if (dot(cross(rings[0].x, rings[0].y), sub(rings[next].c, rings[0].c)) < 0) -1 else 1;
        for (rings, 0..) |r, k| {
            const before = if (k > 0 and !same(rings[k - 1], r)) rings[k - 1] else r;
            const after = if (k + 1 < rings.len and !same(rings[k + 1], r)) rings[k + 1] else r;
            for (0..sides) |i| {
                const p = r.at(i, sides);
                const around = sub(r.at(i + 1, sides), r.at(i + sides - 1, sides));
                const along = sub(after.at(i, sides), before.at(i, sides));
                _ = try b.vertex(p, mul(norm(cross(around, along)), facing));
            }
        }
        for (0..rings.len - 1) |k| {
            if (same(rings[k], rings[k + 1])) continue;
            for (0..sides) |i| {
                const a = first + @as(u32, @intCast(k * sides + i));
                const c = first + @as(u32, @intCast(k * sides + (i + 1) % sides));
                const up: u32 = @intCast(sides);
                try b.triangle(a, c, c + up);
                try b.triangle(a, c + up, a + up);
            }
        }
        for ([_]usize{ 0, rings.len - 1 }) |k| {
            const r = rings[k];
            const n = mul(norm(cross(r.x, r.y)), if (k == 0) -facing else facing);
            for (0..sides) |i| try b.flat(.{ r.c, r.at(i, sides), r.at(i + 1, sides) }, n);
        }
    }

    fn same(a: Ring, b: Ring) bool {
        return std.meta.eql(a, b);
    }
    fn same3(a: V, b: V) bool {
        return std.meta.eql(a, b);
    }

    /// A round bar through the points.
    fn tube(b: *Builder, path: []const V, radius: f32, sides: usize) !void {
        var rings: [64]Ring = undefined;
        var side: V = .{ 1, 0, 0 };
        for (path, 0..) |p, i| {
            const way = norm(sub(path[@min(i + 1, path.len - 1)], path[if (i > 0) i - 1 else 0]));
            if (@abs(dot(side, way)) > 0.9) side = .{ 0, 1, 0 };
            side = norm(sub(side, mul(way, dot(side, way))));
            rings[i] = .{ .c = p, .x = mul(side, radius), .y = mul(cross(way, side), radius) };
        }
        try b.loft(rings[0..path.len], sides);
    }

    /// A curve through four control points.
    fn bezier(c: [4]V, comptime n: usize) [n]V {
        var out: [n]V = undefined;
        for (&out, 0..) |*p, i| {
            const t = @as(f32, @floatFromInt(i)) / @as(f32, n - 1);
            const u = 1 - t;
            p.* = add(add(mul(c[0], u * u * u), mul(c[1], 3 * u * u * t)), add(mul(c[2], 3 * u * t * t), mul(c[3], t * t * t)));
        }
        return out;
    }

    /// Extrudes a simple polygon given as (u, v) points, `thickness` along u cross v, with bevelled edges.
    fn plate(b: *Builder, origin: V, u: V, v: V, points: []const [2]f32, thickness: f32, bevel: f32) !void {
        const n = norm(cross(u, v));
        const count = points.len;
        var area: f32 = 0;
        for (points, 0..) |p, i| {
            const q = points[(i + 1) % count];
            area += p[0] * q[1] - q[0] * p[1];
        }
        const turn: f32 = if (area > 0) 1 else -1;
        var inset: [64][2]f32 = undefined;
        for (points, 0..) |p, i| {
            const before = edgeNormal(points[(i + count - 1) % count], p, turn);
            const after = edgeNormal(p, points[(i + 1) % count], turn);
            const mx = before[0] + after[0];
            const my = before[1] + after[1];
            const k = bevel / @max(0.35, 1 + before[0] * after[0] + before[1] * after[1]);
            inset[i] = .{ p[0] - mx * k, p[1] - my * k };
        }
        const map = struct {
            fn point(o: V, a: V, c: V, d: V, p: [2]f32, w: f32) V {
                return add(add(o, add(mul(a, p[0]), mul(c, p[1]))), mul(d, w));
            }
        }.point;
        const half = thickness / 2;
        for (0..count) |i| {
            const j = (i + 1) % count;
            const own = edgeNormal(points[i], points[j], turn);
            const beside = [2][2]f32{ edgeNormal(points[(i + count - 1) % count], points[i], turn), edgeNormal(points[j], points[(j + 1) % count], turn) };
            // shallow corners are shaded round
            var walls: [2]V = undefined;
            for (&walls, beside) |*wall, other| {
                const round: f32 = if (own[0] * other[0] + own[1] * other[1] > 0.85) 1 else 0;
                wall.* = norm(add(mul(u, own[0] + round * other[0]), mul(v, own[1] + round * other[1])));
            }
            const ends = [2]usize{ i, j };
            var low: [2]V = undefined;
            var high: [2]V = undefined;
            for (&low, &high, ends) |*l, *h, k| {
                l.* = map(origin, u, v, n, points[k], -half + bevel);
                h.* = map(origin, u, v, n, points[k], half - bevel);
            }
            try b.strip(.{ low[0], low[1], high[1], high[0] }, .{ walls[0], walls[1], walls[1], walls[0] });
            for ([_]f32{ -1, 1 }, [_][2]V{ low, high }) |side, rim| {
                const face = [2]V{ map(origin, u, v, n, inset[i], side * half), map(origin, u, v, n, inset[j], side * half) };
                const slope = [2]V{ norm(add(walls[0], mul(n, side))), norm(add(walls[1], mul(n, side))) };
                try b.strip(.{ rim[0], rim[1], face[1], face[0] }, .{ slope[0], slope[1], slope[1], slope[0] });
            }
        }
        // ears are clipped off until the face is used up
        var left: [64]usize = undefined;
        for (0..count) |i| left[i] = i;
        var m = count;
        var guard: usize = 0;
        var i: usize = 0;
        while (m > 2 and guard < 4096) : (guard += 1) {
            const a = inset[left[(i + m - 1) % m]];
            const c = inset[left[i % m]];
            const d = inset[left[(i + 1) % m]];
            var ear = turn * area2(a, c, d) > 0;
            if (ear) for (left[0..m]) |other| {
                const p = inset[other];
                if (std.meta.eql(p, a) or std.meta.eql(p, c) or std.meta.eql(p, d)) continue;
                if (turn * area2(a, c, p) >= 0 and turn * area2(c, d, p) >= 0 and turn * area2(d, a, p) >= 0) ear = false;
            };
            if (!ear) {
                i += 1;
                continue;
            }
            for ([_]f32{ -1, 1 }) |side|
                try b.flat(.{ map(origin, u, v, n, a, side * half), map(origin, u, v, n, c, side * half), map(origin, u, v, n, d, side * half) }, mul(n, side));
            const at = i % m;
            std.mem.copyForwards(usize, left[at .. m - 1], left[at + 1 .. m]);
            m -= 1;
        }
    }

    fn area2(a: [2]f32, b: [2]f32, c: [2]f32) f32 {
        return (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0]);
    }

    fn edgeNormal(a: [2]f32, b: [2]f32, turn: f32) [2]f32 {
        const dx = b[0] - a[0];
        const dy = b[1] - a[1];
        const l = @max(@sqrt(dx * dx + dy * dy), 1e-9);
        return .{ turn * dy / l, -turn * dx / l };
    }

    /// A plate seen from the right side, its points given as (z, y).
    fn sidePlate(b: *Builder, x: f32, points: []const [2]f32, thickness: f32, bevel: f32) !void {
        try b.plate(.{ x, 0, 0 }, .{ 0, 0, 1 }, .{ 0, 1, 0 }, points, thickness, bevel);
    }

    /// A trigger behind the given point.
    fn trigger(b: *Builder, y: f32, z: f32) !void {
        try b.sidePlate(0, &.{ .{ z, y + 0.012 }, .{ z - 0.009, y + 0.01 }, .{ z - 0.006, y - 0.004 }, .{ z - 0.01, y - 0.02 }, .{ z - 0.001, y - 0.022 }, .{ z + 0.008, y - 0.006 } }, 0.011, 0.002);
    }

    /// A pistol grip with swells for the fingers, its top `lean` forward of its foot.
    fn pistolGrip(b: *Builder, top: f32, foot: f32, lean: f32, width: f32, depth: f32) !void {
        var rings: [13]Ring = undefined;
        for (&rings, 0..) |*r, i| {
            const t = @as(f32, @floatFromInt(i)) / 12;
            const y = top + (foot - top) * t;
            const swell = 1 + 0.07 * @sin(t * 3 * tau) + 0.12 * t * t;
            r.* = yr(y, lean * (t - 0.5), width * (0.95 + 0.08 * @sin(t * std.math.pi)), depth * swell, 2.8);
        }
        try b.loft(&rings, 20);
    }

    /// A ring of the given radii in the YZ plane, `thickness` wide along X, from angle `from` to `to`.
    fn arc(b: *Builder, x: f32, y: f32, z: f32, inner: f32, outer: f32, from: f32, to: f32, thickness: f32) !void {
        const n = 24;
        var points: [2 * n + 2][2]f32 = undefined;
        for (0..n + 1) |i| {
            const a = (from + (to - from) * @as(f32, @floatFromInt(i)) / n) * std.math.pi / 180.0;
            points[i] = .{ z + outer * @cos(a), y + outer * @sin(a) };
            points[2 * n + 1 - i] = .{ z + inner * @cos(a), y + inner * @sin(a) };
        }
        try b.sidePlate(x, &points, thickness, @min(0.0015, thickness / 4));
    }

    pub fn build(b: *Builder, piece: Piece) !void {
        b.vertices.clearRetainingCapacity();
        b.indices.clearRetainingCapacity();
        switch (piece) {
            .drill, .wrench, .crowbar, .can => unreachable,
            // a flat carpenter's pencil, its point whittled with a knife
            .pencil_paint => try b.loft(&.{ zr(0.085, 0, 0.0085, 0.005, 5), zr(-0.085, 0, 0.0085, 0.005, 5) }, 24),
            .pencil_wood => try b.loft(&.{ zr(-0.085, 0, 0.0083, 0.0048, 5), zr(-0.103, 0, 0.0052, 0.0028, 3), zr(-0.116, 0, 0.003, 0.0014, 6) }, 24),
            .pencil_lead => try b.loft(&.{ zr(-0.115, 0, 0.0029, 0.0012, 6), zr(-0.122, 0, 0.0022, 0.0008, 6), zr(-0.125, 0, 0.0006, 0.0004, 4) }, 16),
            // a pocket tape: a rounded case, a bumper, a belt clip and the hooked blade
            .tape_case => try b.sidePlate(0, &.{ .{ -0.042, -0.018 }, .{ 0.022, -0.018 }, .{ 0.036, -0.006 }, .{ 0.038, 0.022 }, .{ 0.028, 0.044 }, .{ 0.008, 0.054 }, .{ -0.022, 0.052 }, .{ -0.038, 0.038 }, .{ -0.046, 0.012 } }, 0.032, 0.006),
            .tape_grip => {
                try b.sidePlate(0, &.{ .{ 0.012, -0.022 }, .{ 0.026, -0.02 }, .{ 0.041, -0.006 }, .{ 0.043, 0.023 }, .{ 0.031, 0.048 }, .{ 0.01, 0.059 }, .{ -0.012, 0.058 }, .{ -0.012, 0.05 }, .{ 0.008, 0.051 }, .{ 0.026, 0.041 }, .{ 0.035, 0.022 }, .{ 0.033, -0.004 }, .{ 0.02, -0.015 } }, 0.037, 0.002);
                // the thumb lock over the mouth
                try b.loft(&.{ zr(-0.02, 0.054, 0.009, 0.005, 5), zr(-0.036, 0.046, 0.009, 0.004, 5) }, 16);
            },
            .tape_metal => {
                try b.sidePlate(0.0195, &.{ .{ -0.012, 0.0 }, .{ 0.012, 0.0 }, .{ 0.014, 0.036 }, .{ -0.01, 0.036 } }, 0.0025, 0.0008);
                for ([_][2]f32{ .{ 0.026, -0.006 }, .{ -0.032, -0.002 }, .{ -0.006, 0.042 } }) |screw|
                    try b.loft(&.{ xr(-0.018, screw[1], screw[0], 0.003), xr(0.018, screw[1], screw[0], 0.003) }, 10);
                // the hook at the end of the blade
                try b.sidePlate(0, &.{ .{ -0.141, -0.021 }, .{ -0.138, -0.021 }, .{ -0.138, -0.007 }, .{ -0.133, -0.007 }, .{ -0.133, -0.005 }, .{ -0.141, -0.005 } }, 0.019, 0.0005);
            },
            .tape_blade => try b.loft(&.{ zr(-0.044, -0.008, 0.008, 0.0009, 2), zr(-0.138, -0.008, 0.008, 0.0009, 2) }, 16),
            // an electronic angle finder: two arms of square tube opened about the hinge in front
            .angle_arms => {
                try b.sidePlate(0.006, &.{ .{ -0.175, -0.012 }, .{ 0.085, -0.012 }, .{ 0.085, 0.012 }, .{ -0.175, 0.012 } }, 0.014, 0.0025);
                try b.sidePlate(-0.008, &.{ .{ -0.168, -0.01 }, .{ -0.156, 0.01 }, .{ 0.028, 0.152 }, .{ 0.042, 0.132 } }, 0.014, 0.0025);
            },
            .angle_knuckle => {
                try b.loft(&.{ xr(-0.019, 0, -0.163, 0.016), xr(0.017, 0, -0.163, 0.016) }, 24);
                try b.loft(&.{ xr(-0.024, 0, -0.163, 0.008), xr(0.022, 0, -0.163, 0.008) }, 16);
                try b.sidePlate(0.006, &.{ .{ 0.085, -0.0125 }, .{ 0.093, -0.01 }, .{ 0.093, 0.01 }, .{ 0.085, 0.0125 } }, 0.015, 0.002);
            },
            .angle_display => {
                try b.sidePlate(0.014, &.{ .{ -0.09, -0.008 }, .{ -0.035, -0.008 }, .{ -0.035, 0.008 }, .{ -0.09, 0.008 } }, 0.002, 0.0005);
                try b.loft(&.{ zr(-0.01, 0.012, 0.004, 0.003, 2), zr(0.022, 0.012, 0.004, 0.003, 2) }, 12);
            },
            .hammer_handle => try b.loft(&.{ zr(0.07, 0, 0.012, 0.017, 2.6), zr(-0.06, 0, 0.011, 0.015, 2.6), zr(-0.14, 0, 0.008, 0.011, 2.4), zr(-0.256, 0, 0.009, 0.013, 3) }, 20),
            // the round face below, the claw above
            .hammer_head => {
                try b.loft(&.{ yr(-0.062, -0.24, 0.014, 0.014, 2), yr(-0.045, -0.24, 0.014, 0.014, 2), yr(-0.04, -0.24, 0.009, 0.009, 2), yr(-0.018, -0.24, 0.012, 0.014, 3), yr(0.018, -0.24, 0.012, 0.014, 3) }, 24);
                for ([_]f32{ -0.006, 0.006 }) |x| try b.sidePlate(x, &.{ .{ -0.226, 0.016 }, .{ -0.254, 0.016 }, .{ -0.238, 0.05 }, .{ -0.212, 0.072 }, .{ -0.228, 0.046 } }, 0.007, 0.001);
            },
            .impact_body => {
                // the short motor housing, its domed back, and the neck of the handle
                try b.loft(&.{
                    zr(-0.078, 0.05, 0.027, 0.029, 2.4), zr(-0.072, 0.05, 0.033, 0.036, 2.4), zr(0.004, 0.05, 0.034, 0.037, 2.4),
                    zr(0.02, 0.05, 0.028, 0.03, 2.4),    zr(0.027, 0.05, 0.014, 0.015, 2),
                }, 32);
                try b.loft(&.{ yr(0.026, -0.022, 0.019, 0.028, 3), yr(0.008, -0.014, 0.0155, 0.022, 2.8) }, 24);
                // the battery
                try b.loft(&.{ yr(-0.07, 0.016, 0.02, 0.028, 4), yr(-0.078, 0.018, 0.029, 0.042, 5), yr(-0.108, 0.02, 0.029, 0.042, 5), yr(-0.114, 0.02, 0.024, 0.036, 5) }, 28);
            },
            .impact_dark => {
                try b.pistolGrip(0.012, -0.072, 0.024, 0.0155, 0.02);
                try b.trigger(0.004, -0.028);
                // the bumper round the hammer case, and the vents
                try b.loft(&.{ zr(-0.076, 0.05, 0.0345, 0.0375, 2.4), zr(-0.086, 0.05, 0.0345, 0.0375, 2.4) }, 32);
                for (0..4) |i| {
                    const z = -0.022 + 0.01 * @as(f32, @floatFromInt(i));
                    for ([_]f32{ -1, 1 }) |side| try b.sidePlate(side * 0.0338, &.{ .{ z, 0.038 }, .{ z - 0.004, 0.038 }, .{ z - 0.008, 0.062 }, .{ z - 0.004, 0.062 } }, 0.0025, 0.0005);
                }
            },
            .impact_hammer => {
                try b.loft(&.{
                    zr(-0.084, 0.05, 0.031, 0.031, 2), zr(-0.112, 0.05, 0.028, 0.028, 2), zr(-0.122, 0.05, 0.018, 0.018, 2),
                    zr(-0.134, 0.05, 0.016, 0.016, 2), zr(-0.134, 0.05, 0.008, 0.008, 2),
                }, 32);
                // the square drive
                try b.loft(&.{ zr(-0.132, 0.05, 0.0065, 0.0065, 8), zr(-0.147, 0.05, 0.0065, 0.0065, 8) }, 16);
            },
            // of unit width and length, sized by the game to the bolt
            .impact_socket => try b.loft(&.{
                zr(0.5, 0, 0.42, 0.42, 2),  zr(0.12, 0, 0.42, 0.42, 2),  zr(0.08, 0, 0.5, 0.5, 2),   zr(-0.5, 0, 0.5, 0.5, 2),
                zr(-0.5, 0, 0.5, 0.5, 2),   zr(-0.5, 0, 0.36, 0.36, 2),  zr(-0.1, 0, 0.36, 0.36, 2),
            }, 6),
            // both of unit length and width, sized by the game to the bit in the chuck
            .drill_bit => {
                const turns = 48;
                var rings: [turns + 3]Ring = undefined;
                for (0..turns + 1) |i| {
                    const t = @as(f32, @floatFromInt(i)) / turns;
                    const a = t * 1.5 * tau;
                    rings[i] = .{ .c = .{ 0, 0, 0.5 - t * 0.85 }, .x = .{ 0.5 * @cos(a), 0.5 * @sin(a), 0 }, .y = .{ -0.26 * @sin(a), 0.26 * @cos(a), 0 }, .e = 2.6 };
                }
                rings[turns + 1] = zr(-0.35, 0, 0.001, 0.001, 2);
                rings[turns + 2] = zr(-0.5, 0, 0.001, 0.001, 2);
                try b.loft(rings[0 .. turns + 2], 20);
            },
            .hole_saw => {
                try b.loft(&.{
                    zr(0.5, 0, 0.11, 0.11, 2),   zr(0.22, 0, 0.11, 0.11, 2), zr(0.22, 0, 0.5, 0.5, 2),
                    zr(0.22, 0, 0.5, 0.5, 2),    zr(-0.36, 0, 0.5, 0.5, 2),  zr(-0.36, 0, 0.5, 0.5, 2),
                    zr(-0.36, 0, 0.44, 0.44, 2), zr(0.14, 0, 0.44, 0.44, 2),
                }, 32);
                for (0..16) |i| {
                    const a = @as(f32, @floatFromInt(i)) / 16 * tau;
                    const c = a + tau / 16.0;
                    const low: V = .{ 0.5 * @cos(a), 0.5 * @sin(a), -0.36 };
                    try b.flat(.{ low, .{ 0.5 * @cos(c), 0.5 * @sin(c), -0.36 }, .{ low[0], low[1], -0.47 } }, norm(.{ @cos(a), @sin(a), 0 }));
                }
                try b.loft(&.{ zr(0.2, 0, 0.07, 0.07, 2), zr(-0.45, 0, 0.07, 0.07, 2), zr(-0.56, 0, 0.001, 0.001, 2) }, 10);
            },
            .welder_grip => {
                try b.pistolGrip(0.035, -0.07, 0.045, 0.015, 0.019);
                // the head that takes the neck, and the hand guard
                try b.loft(&.{
                    zr(0.02, 0.045, 0.012, 0.012, 2.5),  zr(0.012, 0.045, 0.019, 0.02, 2.5),   zr(-0.04, 0.046, 0.019, 0.02, 2.5),
                    zr(-0.04, 0.046, 0.026, 0.028, 3.5), zr(-0.048, 0.046, 0.026, 0.028, 3.5), zr(-0.048, 0.046, 0.013, 0.013, 2),
                    zr(-0.066, 0.05, 0.012, 0.012, 2),
                }, 24);
                // the boot where the cable goes in
                for (0..4) |i| {
                    const y = -0.072 - 0.008 * @as(f32, @floatFromInt(i));
                    const z = 0.025 + 0.004 * @as(f32, @floatFromInt(i));
                    const r = 0.0165 - 0.0014 * @as(f32, @floatFromInt(i));
                    try b.loft(&.{ yr(y, z, r, r, 2), yr(y - 0.006, z + 0.003, r, r, 2) }, 16);
                }
            },
            .welder_neck => {
                const path = bezier(.{ .{ 0, 0.049, -0.062 }, .{ 0, 0.056, -0.095 }, .{ 0, 0.062, -0.1 }, .{ 0, 0.062, -0.13 } }, 12);
                try b.tube(&path, 0.0075, 14);
                try b.loft(&.{ zr(-0.126, 0.062, 0.0115, 0.0115, 2), zr(-0.138, 0.062, 0.0115, 0.0115, 2) }, 20);
            },
            .welder_nozzle => {
                try b.loft(&.{
                    zr(-0.136, 0.062, 0.0125, 0.0125, 2), zr(-0.14, 0.062, 0.0142, 0.0142, 2), zr(-0.168, 0.062, 0.014, 0.014, 2),
                    zr(-0.178, 0.062, 0.0105, 0.0105, 2), zr(-0.178, 0.062, 0.008, 0.008, 2),  zr(-0.175, 0.062, 0.008, 0.008, 2),
                }, 24);
                try b.loft(&.{ zr(-0.175, 0.062, 0.004, 0.004, 2), zr(-0.184, 0.062, 0.003, 0.003, 2), zr(-0.184, 0.062, 0.0008, 0.0008, 2), zr(-0.192, 0.062, 0.0008, 0.0008, 2) }, 10);
            },
            .welder_trigger => try b.trigger(0.012, -0.022),
            .welder_cable => {
                const path = bezier(.{ .{ 0, -0.098, 0.037 }, .{ 0, -0.16, 0.06 }, .{ 0.01, -0.19, 0.11 }, .{ 0.02, -0.18, 0.2 } }, 16);
                try b.tube(&path, 0.0085, 10);
            },
            .grinder_body => {
                try b.loft(&.{
                    zr(-0.035, 0.008, 0.024, 0.026, 2.6), zr(-0.052, 0.01, 0.033, 0.034, 2.6), zr(-0.085, 0.01, 0.034, 0.035, 2.4),
                    zr(-0.135, 0.01, 0.033, 0.034, 2.4),  zr(-0.145, 0.01, 0.029, 0.03, 2.4),
                }, 28);
                // the collar that holds the battery
                try b.loft(&.{ zr(0.072, 0.002, 0.022, 0.027, 3), zr(0.082, 0.002, 0.029, 0.033, 3.5), zr(0.092, 0.002, 0.029, 0.033, 3.5) }, 28);
            },
            .grinder_grip => {
                try b.loft(&.{
                    zr(-0.036, 0.008, 0.025, 0.027, 2.6), zr(-0.02, 0.004, 0.019, 0.023, 2.4), zr(0.012, 0, 0.018, 0.022, 2.4),
                    zr(0.045, 0, 0.0195, 0.0235, 2.4),    zr(0.073, 0.002, 0.022, 0.027, 3),
                }, 28);
                // the battery
                try b.loft(&.{
                    zr(0.092, -0.002, 0.03, 0.036, 6),  zr(0.096, -0.002, 0.034, 0.04, 6), zr(0.138, -0.002, 0.034, 0.04, 6),
                    zr(0.144, -0.002, 0.029, 0.035, 6),
                }, 28);
                // vents
                for (0..4) |i| {
                    const z = -0.062 - 0.011 * @as(f32, @floatFromInt(i));
                    for ([_]f32{ -1, 1 }) |side| try b.sidePlate(side * 0.0335, &.{ .{ z, 0.002 }, .{ z - 0.004, 0.002 }, .{ z - 0.01, 0.022 }, .{ z - 0.006, 0.022 } }, 0.0025, 0.0005);
                }
                // the switch on top
                try b.loft(&.{ zr(-0.066, 0.045, 0.006, 0.002, 4), zr(-0.07, 0.046, 0.009, 0.004, 4), zr(-0.096, 0.046, 0.009, 0.004, 4), zr(-0.1, 0.044, 0.006, 0.002, 4) }, 16);
            },
            .grinder_head => {
                try b.loft(&.{
                    zr(-0.143, 0.01, 0.028, 0.03, 2.6),   zr(-0.147, 0.01, 0.033, 0.034, 3.2), zr(-0.19, 0.008, 0.032, 0.03, 3.2),
                    zr(-0.206, 0.006, 0.022, 0.022, 2.4),
                }, 28);
                // the spindle boss towards the disc, and the screws
                try b.loft(&.{ xr(-0.028, 0, -0.174, 0.022), xr(-0.04, 0, -0.174, 0.022), xr(-0.04, 0, -0.174, 0.012), xr(-0.047, 0, -0.174, 0.012) }, 20);
                for ([_]f32{ -0.155, -0.193 }) |z| for ([_]f32{ -0.006, 0.022 }) |y| try b.loft(&.{ xr(0.028, y, z, 0.004), xr(0.0335, y, z, 0.0035) }, 10);
            },
            .grinder_guard => {
                try b.arc(-0.052, 0, -0.174, 0.022, 0.068, -15, 165, 0.0025);
                try b.arc(-0.044, 0, -0.174, 0.064, 0.068, -15, 165, 0.018);
                try b.arc(-0.036, 0, -0.174, 0.018, 0.03, 0, 360 - 0.5, 0.003);
            },
            // the disc and its flange are round their own centre, so that they spin
            .grinder_disc => try b.loft(&.{ xr(-0.0012, 0, 0, 0.0605), xr(0.0012, 0, 0, 0.0605) }, 40),
            .grinder_label => {
                try b.arc(0, 0, 0, 0.018, 0.033, 20, 160, 0.0028);
                try b.arc(0, 0, 0, 0.018, 0.033, 200, 340, 0.0028);
            },
            .grinder_flange => {
                try b.loft(&.{ xr(-0.007, 0, 0, 0.008), xr(-0.006, 0, 0, 0.011), xr(-0.0015, 0, 0, 0.011), xr(-0.0015, 0, 0, 0.017), xr(0.002, 0, 0, 0.017) }, 6);
                try b.loft(&.{ xr(-0.012, 0, 0, 0.0045), xr(-0.006, 0, 0, 0.0045) }, 12);
            },
            .nailer_body => {
                try b.loft(&.{
                    zr(-0.142, 0.062, 0.026, 0.028, 2.6), zr(-0.132, 0.062, 0.036, 0.038, 2.6), zr(-0.092, 0.062, 0.033, 0.036, 2.6),
                    zr(-0.075, 0.064, 0.042, 0.045, 2.2), zr(-0.008, 0.064, 0.043, 0.046, 2.2),
                }, 32);
                // the neck of the handle
                try b.loft(&.{ yr(0.04, -0.028, 0.02, 0.03, 3), yr(0.02, -0.018, 0.016, 0.024, 2.8), yr(0.012, -0.014, 0.015, 0.021, 2.8) }, 24);
                try b.loft(&.{ yr(-0.064, 0.016, 0.018, 0.025, 3), yr(-0.082, 0.022, 0.019, 0.027, 3.5), yr(-0.09, 0.024, 0.016, 0.023, 3.5) }, 24);
            },
            .nailer_black => {
                try b.pistolGrip(0.014, -0.064, 0.026, 0.0155, 0.02);
                // the cap of the cylinder with its exhaust, the nose, and the air fitting
                try b.loft(&.{
                    zr(-0.008, 0.064, 0.044, 0.047, 2.2), zr(0.004, 0.064, 0.044, 0.047, 2.2), zr(0.018, 0.064, 0.036, 0.038, 2.2),
                    zr(0.022, 0.064, 0.02, 0.022, 2),     zr(0.028, 0.064, 0.018, 0.02, 2),
                }, 32);
                try b.loft(&.{ zr(-0.142, 0.06, 0.02, 0.024, 4), zr(-0.162, 0.056, 0.016, 0.02, 4), zr(-0.166, 0.053, 0.011, 0.016, 4) }, 24);
                try b.loft(&.{ yr(-0.089, 0.025, 0.009, 0.009, 2), yr(-0.1, 0.028, 0.009, 0.009, 2), yr(-0.1, 0.028, 0.006, 0.006, 2), yr(-0.112, 0.031, 0.006, 0.006, 2) }, 8);
                try b.trigger(0.008, -0.031);
                // the contact foot
                try b.sidePlate(0, &.{ .{ -0.166, 0.062 }, .{ -0.198, 0.058 }, .{ -0.198, 0.043 }, .{ -0.19, 0.043 }, .{ -0.19, 0.05 }, .{ -0.166, 0.052 } }, 0.014, 0.002);
                for ([_]f32{ -0.102, -0.118 }) |z| try b.loft(&.{ zr(z, 0.062, 0.0375, 0.0405, 2.6), zr(z - 0.006, 0.062, 0.0375, 0.0405, 2.6) }, 32);
            },
            .nailer_magazine => {
                try b.sidePlate(0, &.{ .{ -0.176, 0.046 }, .{ -0.152, 0.048 }, .{ 0.05, -0.078 }, .{ 0.05, -0.102 }, .{ 0.03, -0.11 }, .{ -0.176, 0.02 } }, 0.02, 0.003);
                // the brace to the foot of the handle
                try b.sidePlate(0, &.{ .{ 0.028, -0.076 }, .{ 0.038, -0.084 }, .{ 0.03, -0.096 }, .{ 0.016, -0.088 } }, 0.016, 0.002);
                try b.sidePlate(0, &.{ .{ -0.17, 0.07 }, .{ -0.196, 0.058 }, .{ -0.196, 0.046 }, .{ -0.17, 0.046 } }, 0.011, 0.0015);
            },
            .nailer_nails => for (0..11) |i| {
                const z = -0.128 + 0.0135 * @as(f32, @floatFromInt(i));
                const y = 0.012 - (z + 0.128) * 0.63;
                for ([_]f32{ -0.011, 0.011 }) |x| try b.sidePlate(x, &.{ .{ z, y + 0.008 }, .{ z + 0.007, y + 0.0036 }, .{ z - 0.001, y - 0.009 }, .{ z - 0.008, y - 0.0046 } }, 0.0016, 0.0003);
            },
            .reel_flanges => for ([_]f32{ -0.033, 0.033 }) |x| {
                try b.arc(x, 0.062, -0.03, 0.05, 0.064, 0, 360 - 0.5, 0.008);
                try b.arc(x, 0.062, -0.03, 0.006, 0.02, 0, 360 - 0.5, 0.008);
                for (0..6) |k| {
                    const a = @as(f32, @floatFromInt(k)) / 6 * tau;
                    const way = [2]f32{ @cos(a), @sin(a) };
                    var points: [4][2]f32 = undefined;
                    for (&points, [_][2]f32{ .{ 0.017, -0.006 }, .{ 0.052, -0.0045 }, .{ 0.052, 0.0045 }, .{ 0.017, 0.006 } }) |*out, p|
                        out.* = .{ -0.03 + p[0] * way[0] - p[1] * way[1], 0.062 + p[0] * way[1] + p[1] * way[0] };
                    try b.sidePlate(x, &points, 0.005, 0.0012);
                }
            },
            .reel_coil => {
                // layers of wire wound side by side
                for (0..9) |i| {
                    const x = -0.0248 + 0.0062 * @as(f32, @floatFromInt(i));
                    const radius: f32 = if (i % 2 == 0) 0.041 else 0.0385;
                    var path: [33]V = undefined;
                    for (&path, 0..) |*p, k| {
                        const a = @as(f32, @floatFromInt(k)) / 32 * tau;
                        p.* = .{ x, 0.062 + radius * @sin(a), -0.03 + radius * @cos(a) };
                    }
                    try b.tube(&path, 0.0036, 8);
                }
                // the free end
                const path = bezier(.{ .{ 0, 0.101, -0.03 }, .{ 0, 0.104, -0.07 }, .{ 0, 0.062, -0.08 }, .{ 0, 0.062, -0.12 } }, 14);
                try b.tube(&path, 0.0036, 8);
            },
            .reel_frame => {
                try b.loft(&.{ xr(-0.043, 0.062, -0.03, 0.008), xr(0.043, 0.062, -0.03, 0.008) }, 16);
                for ([_]f32{ -0.042, 0.042 }) |x| {
                    const path = [_]V{ .{ x, 0.062, -0.03 }, .{ x, 0.02, -0.012 }, .{ x * 0.85, -0.006, -0.006 }, .{ x * 0.25, -0.02, 0 } };
                    try b.tube(&path, 0.0055, 10);
                }
                // the crank
                try b.loft(&.{ xr(0.043, 0.062, -0.03, 0.012), xr(0.05, 0.062, -0.03, 0.012) }, 16);
                try b.sidePlate(0.052, &.{ .{ -0.036, 0.068 }, .{ -0.026, 0.07 }, .{ -0.002, 0.04 }, .{ -0.012, 0.034 } }, 0.005, 0.0012);
                try b.loft(&.{ xr(0.054, 0.039, -0.007, 0.0065), xr(0.074, 0.039, -0.007, 0.0065) }, 12);
                // the plug at the end of the wire
                try b.loft(&.{ zr(-0.118, 0.062, 0.006, 0.006, 2), zr(-0.124, 0.062, 0.01, 0.01, 2), zr(-0.146, 0.062, 0.01, 0.01, 2), zr(-0.15, 0.062, 0.006, 0.006, 2) }, 16);
                for ([_]f32{ -0.004, 0.004 }) |x| try b.tube(&.{ .{ x, 0.062, -0.148 }, .{ x, 0.062, -0.166 } }, 0.0017, 8);
            },
            .reel_grip => try b.pistolGrip(-0.012, -0.076, 0.012, 0.0145, 0.018),
            .trowel_blade => try b.plate(.{ 0, -0.042, 0 }, .{ 1, 0, 0 }, .{ 0, 0, -1 }, &.{
                .{ -0.05, 0.09 }, .{ 0.05, 0.09 }, .{ 0.064, 0.125 }, .{ 0.048, 0.18 }, .{ 0.022, 0.24 }, .{ 0.003, 0.272 }, .{ -0.003, 0.272 }, .{ -0.022, 0.24 }, .{ -0.048, 0.18 }, .{ -0.064, 0.125 },
            }, 0.0028, 0.0008),
            .trowel_neck => {
                const path = [_]V{ .{ 0, 0, -0.05 }, .{ 0, -0.001, -0.072 }, .{ 0, -0.012, -0.086 }, .{ 0, -0.03, -0.092 }, .{ 0, -0.037, -0.102 }, .{ 0, -0.039, -0.12 }, .{ 0, -0.0405, -0.17 } };
                try b.tube(path[0..6], 0.0062, 12);
                // the spine along the blade, and the ferrule
                try b.loft(&.{ zr(-0.108, -0.039, 0.008, 0.0035, 2), zr(-0.19, -0.041, 0.002, 0.001, 2) }, 12);
                try b.loft(&.{ zr(-0.042, 0, 0.0158, 0.0158, 2), zr(-0.058, 0, 0.0145, 0.0145, 2), zr(-0.062, 0, 0.008, 0.008, 2) }, 20);
            },
            .trowel_handle => try b.loft(&.{
                zr(0.068, 0, 0.009, 0.01, 2),   zr(0.062, 0, 0.0165, 0.0175, 2),  zr(0.04, 0, 0.0185, 0.02, 2), zr(0.012, 0, 0.0145, 0.016, 2),
                zr(-0.02, 0, 0.0165, 0.018, 2), zr(-0.043, 0, 0.0145, 0.0145, 2),
            }, 24),
            .fab_shell => {
                try b.loft(&.{
                    zr(0.05, 0.047, 0.014, 0.018, 4),   zr(0.038, 0.047, 0.027, 0.031, 4),   zr(-0.03, 0.047, 0.029, 0.032, 4),
                    zr(-0.058, 0.047, 0.025, 0.027, 3), zr(-0.072, 0.046, 0.02, 0.021, 2.4),
                }, 32);
                // the fins about the emitter
                for ([_]f32{ -1, 1 }) |side| try b.sidePlate(side * 0.026, &.{ .{ -0.04, 0.06 }, .{ -0.12, 0.064 }, .{ -0.16, 0.054 }, .{ -0.12, 0.052 }, .{ -0.06, 0.044 }, .{ -0.04, 0.036 } }, 0.006, 0.0015);
            },
            .fab_dark => {
                try b.pistolGrip(0.028, -0.066, 0.034, 0.015, 0.019);
                try b.trigger(0.01, -0.028);
                try b.sidePlate(0, &.{ .{ -0.066, 0.02 }, .{ 0.012, 0.024 }, .{ 0.008, 0.008 }, .{ -0.018, 0.004 }, .{ -0.05, -0.006 }, .{ -0.064, 0.002 } }, 0.022, 0.003);
                // the power cell under the grip
                try b.loft(&.{ yr(-0.064, 0.018, 0.02, 0.026, 5), yr(-0.082, 0.022, 0.021, 0.028, 5), yr(-0.09, 0.024, 0.017, 0.023, 5) }, 24);
                try b.loft(&.{ zr(-0.07, 0.046, 0.016, 0.017, 2), zr(-0.128, 0.046, 0.008, 0.008, 2), zr(-0.158, 0.046, 0.005, 0.005, 2) }, 20);
                try b.loft(&.{ zr(0.022, 0.081, 0.012, 0.003, 6), zr(-0.034, 0.081, 0.012, 0.003, 6) }, 20);
            },
            .fab_glow => {
                for ([_][2]f32{ .{ -0.088, 0.021 }, .{ -0.108, 0.018 }, .{ -0.128, 0.015 } }) |ring| {
                    var path: [25]V = undefined;
                    for (&path, 0..) |*p, k| {
                        const a = @as(f32, @floatFromInt(k)) / 24 * tau;
                        p.* = .{ ring[1] * @cos(a), 0.046 + ring[1] * @sin(a), ring[0] };
                    }
                    try b.tube(&path, 0.0028, 8);
                }
                try b.loft(&.{ zr(-0.156, 0.046, 0.004, 0.004, 2), zr(-0.163, 0.046, 0.009, 0.009, 2), zr(-0.17, 0.046, 0.003, 0.003, 2) }, 16);
                try b.loft(&.{ zr(0.016, 0.085, 0.009, 0.0015, 6), zr(-0.028, 0.085, 0.009, 0.0015, 6) }, 16);
                for ([_]f32{ -0.0285, 0.0285 }) |x| try b.sidePlate(x, &.{ .{ 0.03, 0.05 }, .{ -0.036, 0.05 }, .{ -0.036, 0.044 }, .{ 0.03, 0.044 } }, 0.0022, 0.0005);
            },
            .fab_metal => {
                for ([_]f32{ -0.022, 0.022 }) |x| try b.tube(&.{ .{ x, 0.026, -0.04 }, .{ x, 0.026, -0.11 }, .{ x * 0.5, 0.036, -0.135 } }, 0.0042, 10);
                try b.loft(&.{ zr(-0.066, 0.046, 0.024, 0.025, 2), zr(-0.078, 0.046, 0.023, 0.024, 2), zr(-0.082, 0.046, 0.016, 0.017, 2) }, 32);
            },
            .decal_body => {
                try b.loft(&.{
                    zr(0.042, 0.042, 0.012, 0.016, 3),  zr(0.03, 0.042, 0.022, 0.026, 3.5), zr(-0.05, 0.042, 0.022, 0.026, 3.5),
                    zr(-0.082, 0.042, 0.016, 0.018, 3),
                }, 28);
                try b.sidePlate(0, &.{ .{ 0.02, 0.062 }, .{ 0.006, 0.104 }, .{ -0.02, 0.104 }, .{ -0.012, 0.062 } }, 0.012, 0.002);
            },
            .decal_dark => {
                try b.pistolGrip(0.024, -0.072, 0.03, 0.0145, 0.019);
                try b.trigger(0.008, -0.028);
                try b.loft(&.{ zr(-0.08, 0.042, 0.011, 0.011, 2), zr(-0.116, 0.042, 0.011, 0.011, 2) }, 16);
                try b.loft(&.{ xr(-0.026, 0.096, -0.008, 0.006), xr(0.026, 0.096, -0.008, 0.006) }, 12);
                // the pad and the roller that feeds it
                try b.loft(&.{ zr(-0.114, 0.042, 0.03, 0.03, 8), zr(-0.118, 0.042, 0.036, 0.036, 8), zr(-0.13, 0.042, 0.036, 0.036, 8) }, 32);
                try b.loft(&.{ xr(-0.03, 0.004, -0.108, 0.009), xr(0.03, 0.004, -0.108, 0.009) }, 16);
                for ([_]f32{ -0.033, 0.033 }) |x| try b.sidePlate(x, &.{ .{ -0.07, 0.04 }, .{ -0.114, 0.014 }, .{ -0.114, -0.002 }, .{ -0.102, -0.002 }, .{ -0.064, 0.03 } }, 0.004, 0.001);
            },
            .decal_roll => {
                // the roll of labels and the strip running down to the pad
                try b.loft(&.{ xr(-0.02, 0.096, -0.008, 0.033), xr(0.02, 0.096, -0.008, 0.033) }, 32);
                try b.sidePlate(0, &.{ .{ -0.012, 0.129 }, .{ -0.116, 0.081 }, .{ -0.116, 0.079 }, .{ -0.012, 0.127 } }, 0.034, 0.0004);
            },
            .decal_face => try b.loft(&.{ zr(-0.13, 0.042, 0.028, 0.028, 10), zr(-0.134, 0.042, 0.028, 0.028, 10) }, 32),
            .can_band => try b.loft(&.{ yr(-0.03, 0, 0.0386, 0.0386, 2), yr(0.004, 0, 0.0386, 0.0386, 2) }, 40),
        }
    }
};

test "every tool mesh is sound and they stay small" {
    var b: Builder = .{ .gpa = std.testing.allocator };
    defer b.deinit();
    var triangles: usize = 0;
    for (std.enums.values(Piece)[fits.len..]) |piece| {
        try b.build(piece);
        triangles += b.indices.items.len / 3;
        for (b.indices.items) |i| try std.testing.expect(i < b.vertices.items.len);
        for (b.vertices.items) |v| {
            for (v.position) |c| try std.testing.expect(std.math.isFinite(c) and @abs(c) <= 0.6);
            try std.testing.expectApproxEqAbs(1, dot(v.normal, v.normal), 0.01);
        }
    }
    try std.testing.expect(triangles < 40000);
}
