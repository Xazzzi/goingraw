//! Procedural unit meshes, in the order of scene.mesh.
const std = @import("std");
const Vertex = @import("scene.zig").Vertex;
const terrain = @import("../terrain.zig");

const pi = std.math.pi;
const tau = 2.0 * std.math.pi;

/// The shader keeps the rounded edges of such a mesh at a fixed size.
pub const rounded: u32 = 1;
/// The shader lifts such a mesh onto the land.
pub const draped: u32 = 2;

pub const Builder = struct {
    gpa: std.mem.Allocator,
    vertices: std.ArrayList(Vertex) = .empty,
    indices: std.ArrayList(u32) = .empty,

    pub fn deinit(self: *Builder) void {
        self.vertices.deinit(self.gpa);
        self.indices.deinit(self.gpa);
    }

    pub fn clear(self: *Builder) void {
        self.vertices.clearRetainingCapacity();
        self.indices.clearRetainingCapacity();
    }

    fn vertex(self: *Builder, position: [3]f32, normal: [3]f32, uv: [2]f32) !u32 {
        const index: u32 = @intCast(self.vertices.items.len);
        try self.vertices.append(self.gpa, .{ .position = position, .normal = normal, .uv = uv });
        return index;
    }

    fn triangle(self: *Builder, a: u32, b: u32, c: u32) !void {
        try self.indices.appendSlice(self.gpa, &.{ a, b, c });
    }

    fn quadIndices(self: *Builder, a: u32, b: u32, c: u32, d: u32) !void {
        try self.triangle(a, b, c);
        try self.triangle(a, c, d);
    }

    /// Flat shaded, counter-clockwise from the front.
    fn quad(self: *Builder, corners: [4][3]f32) !void {
        const normal = normalize(cross(sub(corners[2], corners[0]), sub(corners[3], corners[1])));
        var i: [4]u32 = undefined;
        for (&i, corners, [4][2]f32{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } }) |*out, corner, uv|
            out.* = try self.vertex(corner, normal, uv);
        try self.quadIndices(i[0], i[1], i[2], i[3]);
    }

    /// Connects rows of `width` vertices that follow each other from `first`.
    fn grid(self: *Builder, first: u32, width: u32, rows: u32) !void {
        for (0..rows - 1) |row| {
            for (0..width - 1) |column| {
                const a = first + @as(u32, @intCast(row)) * width + @as(u32, @intCast(column));
                try self.quadIndices(a, a + 1, a + width + 1, a + width);
            }
        }
    }

    /// Same as `grid`, with reversed triangle winding for opposite-facing patches.
    fn gridFlipped(self: *Builder, first: u32, width: u32, rows: u32) !void {
        for (0..rows - 1) |row| {
            for (0..width - 1) |column| {
                const a = first + @as(u32, @intCast(row)) * width + @as(u32, @intCast(column));
                try self.quadIndices(a, a + width, a + width + 1, a + 1);
            }
        }
    }

    const Point = struct { r: f32, y: f32, nr: f32, ny: f32 };

    /// Turns a segment of a profile around Y.
    fn band(self: *Builder, from: Point, to: Point, segments: u32) !void {
        const first: u32 = @intCast(self.vertices.items.len);
        for ([_]Point{ from, to }) |p| {
            for (0..segments + 1) |i| {
                const u = fraction(i, segments);
                const c = @cos(u * tau);
                const s = -@sin(u * tau);
                _ = try self.vertex(.{ p.r * c, p.y, p.r * s }, normalize(.{ p.nr * c, p.ny, p.nr * s }), .{ u, p.y });
            }
        }
        try self.grid(first, segments + 1, 2);
    }

    /// A flat-shaded segment from (r0, y0) to (r1, y1).
    fn side(self: *Builder, r0: f32, y0: f32, r1: f32, y1: f32, segments: u32) !void {
        const dr = r1 - r0;
        const dy = y1 - y0;
        const length = @sqrt(dr * dr + dy * dy);
        const nr = dy / length;
        const ny = -dr / length;
        try self.band(.{ .r = r0, .y = y0, .nr = nr, .ny = ny }, .{ .r = r1, .y = y1, .nr = nr, .ny = ny }, segments);
    }

    pub fn build(self: *Builder, id: u32) !u32 {
        switch (id) {
            0 => try self.box(.{ 0, 0, 0 }, .{ 1, 1, 1 }),
            1 => {
                try self.roundedBox(2);
                return rounded;
            },
            2 => {
                try self.side(0, -0.5, 0.5, -0.5, 24);
                try self.side(0.5, -0.5, 0.5, 0.5, 24);
                try self.side(0.5, 0.5, 0, 0.5, 24);
            },
            3 => try self.roundProfile(0.5, 0, 16, 24),
            4 => try self.roundProfile(0.25, 0.25, 10, 16),
            5 => {
                try self.side(0, -0.5, 0.5, -0.5, 24);
                try self.side(0.5, -0.5, 0, 0.5, 24);
            },
            6 => try self.torus(0.375, 0.125, 32, 10),
            7 => try self.tyre(),
            8 => try self.rim(),
            9 => try self.gear(20),
            10 => try self.coil(6, 0.43, 0.07, 108, 6),
            11 => {
                try self.side(0.4, -0.5, 0.5, -0.5, 24);
                try self.side(0.5, -0.5, 0.5, 0.5, 24);
                try self.side(0.5, 0.5, 0.4, 0.5, 24);
                try self.side(0.4, 0.5, 0.4, -0.5, 24);
            },
            12 => try self.quad(.{ .{ -0.5, 0, 0.5 }, .{ 0.5, 0, 0.5 }, .{ 0.5, 0, -0.5 }, .{ -0.5, 0, -0.5 } }),
            13 => try self.prism(),
            14 => try self.hipEnd(),
            15 => {
                try self.landPatch(32);
                return draped;
            },
            16 => try self.lump(.{ 0, 0, 0 }, 0.5, 6, 9, 1),
            17 => try self.horizon(),
            18 => {
                try self.roundedBox(1);
                return rounded;
            },
            19 => {
                try self.side(0, -0.5, 0.5, -0.5, 12);
                try self.side(0.5, -0.5, 0.5, 0.5, 12);
                try self.side(0.5, 0.5, 0, 0.5, 12);
            },
            20 => try self.roundProfile(0.5, 0, 8, 12),
            21 => try self.roundProfile(0.25, 0.25, 6, 10),
            22 => try self.torus(0.375, 0.125, 16, 6),
            else => unreachable,
        }
        return 0;
    }

    /// Rows along z of a unit square, then its edge again at y = -1 for the skirt.
    fn landPatch(self: *Builder, quads: u32) !void {
        const width = quads + 1;
        for (0..width) |row| {
            for (0..width) |column| _ = try self.vertex(.{ fraction(column, quads), 0, fraction(row, quads) }, .{ 0, 1, 0 }, .{ 0, 0 });
        }
        try self.gridFlipped(0, width, width);
        for (0..4) |edge| {
            var previous: [2]u32 = undefined;
            for (0..width) |i| {
                const k: u32 = @intCast(i);
                const column, const row = switch (edge) {
                    0 => .{ k, 0 },
                    1 => .{ quads, k },
                    2 => .{ quads - k, quads },
                    else => .{ 0, quads - k },
                };
                const top = row * width + column;
                const at = self.vertices.items[top].position;
                const low = try self.vertex(.{ at[0], -1, at[2] }, .{ 0, 1, 0 }, .{ 0, 0 });
                if (i != 0) try self.quadIndices(previous[0], top, low, previous[1]);
                previous = .{ top, low };
            }
        }
    }

    /// Bent blades; their normals lean up so that they light like the ground they stand on.
    fn lump(self: *Builder, centre: [3]f32, radius: f32, rings: u32, segments: u32, seed: u32) !void {
        const first: u32 = @intCast(self.vertices.items.len);
        for (0..rings + 1) |ring| {
            const angle = (fraction(ring, rings) - 0.5) * pi;
            for (0..segments + 1) |i| {
                const u = fraction(i, segments) * tau;
                const n = [3]f32{ @cos(angle) * @cos(u), @sin(angle), -@cos(angle) * @sin(u) };
                // the seam and the poles share a radius
                const pole = ring == 0 or ring == rings;
                const h: u32 = @truncate((if (pole) 0 else i % segments) *% 7919 +% ring *% 104729 +% seed *% 15485863);
                const r = radius * (0.72 + 0.28 * @as(f32, @floatFromInt((h *% 2654435761) >> 24)) / 255);
                _ = try self.vertex(.{ centre[0] + n[0] * r, centre[1] + n[1] * r, centre[2] + n[2] * r }, n, .{ 0, 0 });
            }
        }
        try self.grid(first, segments + 1, rings + 1);
    }

    /// Four ragged tiers.
    fn horizon(self: *Builder) !void {
        const around = 384;
        const rings = 50;
        const half = terrain.samples / 2;
        const first: u32 = @intCast(self.vertices.items.len);
        const points = try self.gpa.alloc([around][3]f32, rings);
        defer self.gpa.free(points);
        for (points, 0..) |*ring, r| {
            for (ring, 0..) |*p, i| {
                const a = fraction(i, around) * tau;
                const c = @cos(a);
                const s = @sin(a);
                const edge = half / @max(@abs(c), @abs(s));
                // the first ring hides under the land, the second meets its edge
                const t = fraction(r -| 1, rings - 2);
                const radius = if (r == 0) edge - 14 else edge + (far_reach - edge) * std.math.pow(f32, t, 1.5);
                const x = radius * c;
                const z = radius * s;
                const shore = terrain.height(x, z) - if (r == 0) @as(f32, 9) else 0.6;
                const away = ease(0, 170, radius - edge);
                p.* = .{ x, shore + (farHeight(x, z, radius) - shore) * away, z };
            }
        }
        for (0..rings) |r| {
            for (0..around + 1) |i| {
                const k = i % around;
                const east = points[r][(k + 1) % around];
                const west = points[r][(k + around - 1) % around];
                const out = points[@min(r + 1, rings - 1)][k];
                const in = points[r -| 1][k];
                const normal = normalize(cross(sub(out, in), sub(east, west)));
                _ = try self.vertex(points[r][k], if (normal[1] < 0) .{ -normal[0], -normal[1], -normal[2] } else normal, .{ 0, 0 });
            }
        }
        try self.grid(first, around + 1, rings);
    }

    fn tri(self: *Builder, corners: [3][3]f32) !void {
        const normal = normalize(cross(sub(corners[1], corners[0]), sub(corners[2], corners[0])));
        var i: [3]u32 = undefined;
        for (&i, corners) |*out, corner| out.* = try self.vertex(corner, normal, .{ corner[0], corner[1] });
        try self.triangle(i[0], i[1], i[2]);
    }

    fn prism(self: *Builder) !void {
        const a = [3]f32{ -0.5, -0.5, 0.5 };
        const b = [3]f32{ 0.5, -0.5, 0.5 };
        const c = [3]f32{ 0, 0.5, 0.5 };
        const d = [3]f32{ -0.5, -0.5, -0.5 };
        const e = [3]f32{ 0.5, -0.5, -0.5 };
        const f = [3]f32{ 0, 0.5, -0.5 };
        try self.tri(.{ a, b, c });
        try self.tri(.{ e, d, f });
        try self.quad(.{ b, e, f, c });
        try self.quad(.{ d, a, c, f });
        try self.quad(.{ d, e, b, a });
    }

    fn hipEnd(self: *Builder) !void {
        const a = [3]f32{ -0.5, -0.5, 0.5 };
        const b = [3]f32{ 0.5, -0.5, 0.5 };
        const d = [3]f32{ -0.5, -0.5, -0.5 };
        const e = [3]f32{ 0.5, -0.5, -0.5 };
        const apex = [3]f32{ 0, 0.5, -0.5 };
        try self.tri(.{ a, b, apex });
        try self.tri(.{ b, e, apex });
        try self.tri(.{ d, a, apex });
        try self.tri(.{ e, d, apex });
        try self.quad(.{ d, e, b, a });
    }

    fn box(self: *Builder, centre: [3]f32, size: [3]f32) !void {
        var corners: [8][3]f32 = undefined;
        for (&corners, 0..) |*corner, i| {
            for (corner, centre, size, 0..) |*out, c, s, axis|
                out.* = c + if (i >> @intCast(axis) & 1 != 0) s / 2 else -s / 2;
        }
        const faces = [6][4]u3{
            .{ 1, 3, 7, 5 }, .{ 0, 4, 6, 2 }, .{ 2, 6, 7, 3 },
            .{ 0, 1, 5, 4 }, .{ 4, 5, 7, 6 }, .{ 0, 2, 3, 1 },
        };
        for (faces) |f| try self.quad(.{ corners[f[0]], corners[f[1]], corners[f[2]], corners[f[3]] });
    }

    /// Positions hold the corner's sign and normals the direction from it, see scene.vert.
    fn roundedBox(self: *Builder, segments: u32) !void {
        const width = 2 * (segments + 1);
        for (0..6) |face| {
            const axis = face / 2;
            const sign: f32 = if (face % 2 == 0) 1 else -1;
            const first: u32 = @intCast(self.vertices.items.len);
            for (0..width) |row| {
                for (0..width) |column| {
                    var position: [3]f32 = undefined;
                    var normal: [3]f32 = undefined;
                    position[axis] = sign;
                    normal[axis] = sign;
                    for ([2]usize{ column, row }, [2]usize{ (axis + 1) % 3, (axis + 2) % 3 }) |i, other| {
                        const high = i > segments;
                        const step = if (high) i - segments - 1 else segments - i;
                        const corner: f32 = if (high) 1 else -1;
                        position[other] = corner;
                        normal[other] = corner * @tan(fraction(step, segments) * pi / 4);
                    }
                    _ = try self.vertex(position, normalize(normal), .{ 0, 0 });
                }
            }
            if (sign > 0) try self.grid(first, width, width) else try self.gridFlipped(first, width, width);
        }
    }

    /// A sphere, or a capsule with its halves `shift` above and below the middle.
    fn roundProfile(self: *Builder, radius: f32, shift: f32, rings: u32, segments: u32) !void {
        const first: u32 = @intCast(self.vertices.items.len);
        var count: u32 = 0;
        for (0..rings + 1) |ring| {
            const angle = (fraction(ring, rings) - 0.5) * pi;
            const halves: []const f32 = if (shift != 0 and ring == rings / 2) &.{ -1, 1 } else if (ring < rings / 2) &.{-1} else &.{1};
            for (halves) |half| {
                for (0..segments + 1) |i| {
                    const u = fraction(i, segments);
                    const n = [3]f32{ @cos(angle) * @cos(u * tau), @sin(angle), -@cos(angle) * @sin(u * tau) };
                    _ = try self.vertex(.{ n[0] * radius, n[1] * radius + half * shift, n[2] * radius }, n, .{ u, fraction(ring, rings) });
                }
                count += 1;
            }
        }
        try self.grid(first, segments + 1, count);
    }

    fn torus(self: *Builder, ring: f32, thickness: f32, segments: u32, sides: u32) !void {
        const first: u32 = @intCast(self.vertices.items.len);
        for (0..sides + 1) |j| {
            const v = fraction(j, sides) * tau;
            for (0..segments + 1) |i| {
                const u = fraction(i, segments) * tau;
                const n = [3]f32{ @cos(v) * @cos(u), @sin(v), -@cos(v) * @sin(u) };
                const r = ring + thickness * @cos(v);
                _ = try self.vertex(.{ r * @cos(u), thickness * @sin(v), -r * @sin(u) }, n, .{ u, v });
            }
        }
        try self.grid(first, segments + 1, sides + 1);
    }

    /// Width along Y; blocks of tread in a chevron.
    fn tyre(self: *Builder) !void {
        const segments = 48;
        // the inside faces the axis
        try self.side(0.3, -0.3, 0.34, -0.42, segments);
        try self.side(0.34, 0.42, 0.3, 0.3, segments);
        try self.side(0.3, 0.3, 0.3, -0.3, segments);
        const shoulder = [_]Point{
            .{ .r = 0.34, .y = 0.42, .nr = 0, .ny = 1 },
            .{ .r = 0.41, .y = 0.5, .nr = 0.1, .ny = 1 },
            .{ .r = 0.45, .y = 0.48, .nr = 0.6, .ny = 0.8 },
            .{ .r = 0.47, .y = 0.42, .nr = 1, .ny = 0.3 },
        };
        for (0..shoulder.len - 1) |i| {
            try self.band(shoulder[i], shoulder[i + 1], segments);
            var from = shoulder[i + 1];
            var to = shoulder[i];
            inline for (.{ &from, &to }) |p| {
                p.y = -p.y;
                p.ny = -p.ny;
            }
            try self.band(from, to, segments);
        }
        try self.side(0.47, -0.42, 0.47, 0.42, segments);
        const blocks = 20;
        for (0..blocks) |i| {
            for ([_]f32{ -1, 1 }) |half| {
                const start = fraction(i, blocks) + if (half > 0) 0.5 / @as(f32, blocks) else 0;
                try self.treadBlock(start * tau, 0.6 / @as(f32, blocks) * tau, half);
            }
        }
    }

    fn treadBlock(self: *Builder, angle: f32, span: f32, half: f32) !void {
        const skew = span * 0.8;
        var c: [8][3]f32 = undefined;
        for (&c, 0..) |*corner, i| {
            const a = angle + (if (i & 1 != 0) span else 0) + if (i & 2 != 0) skew else 0;
            const y: f32 = half * @as(f32, if (i & 2 != 0) 0.42 else 0.05);
            const r: f32 = if (i & 4 != 0) 0.5 else 0.465;
            corner.* = .{ r * @cos(a), y, -r * @sin(a) };
        }
        const faces = [5][4]u3{ .{ 4, 5, 7, 6 }, .{ 0, 4, 6, 2 }, .{ 1, 3, 7, 5 }, .{ 0, 1, 5, 4 }, .{ 2, 6, 7, 3 } };
        for (faces) |f| {
            var q = [4][3]f32{ c[f[0]], c[f[1]], c[f[2]], c[f[3]] };
            if (half < 0) std.mem.swap([3]f32, &q[1], &q[3]);
            try self.quad(q);
        }
    }

    fn rim(self: *Builder) !void {
        const segments = 24;
        try self.side(0.27, -0.36, 0.31, -0.36, segments);
        try self.side(0.31, -0.36, 0.31, 0.36, segments);
        try self.side(0.31, 0.36, 0.27, 0.36, segments);
        try self.side(0.27, 0.36, 0.27, -0.36, segments);
        try self.side(0, -0.3, 0.09, -0.3, segments);
        try self.side(0.09, -0.3, 0.09, 0.3, segments);
        try self.side(0.09, 0.3, 0, 0.42, segments);
        for (0..5) |i| {
            const a = fraction(i, 5) * tau;
            const along = [3]f32{ @cos(a), 0, -@sin(a) };
            const across = [3]f32{ @sin(a), 0, @cos(a) };
            var c: [8][3]f32 = undefined;
            for (&c, 0..) |*corner, k| {
                const r: f32 = if (k & 1 != 0) 0.28 else 0.07;
                const w: f32 = if (k & 4 != 0) 0.04 else -0.04;
                const y: f32 = if (k & 2 != 0) 0.28 else 0.12;
                corner.* = .{ along[0] * r + across[0] * w, y, along[2] * r + across[2] * w };
            }
            const faces = [6][4]u3{ .{ 1, 3, 7, 5 }, .{ 0, 4, 6, 2 }, .{ 2, 6, 7, 3 }, .{ 0, 1, 5, 4 }, .{ 4, 5, 7, 6 }, .{ 0, 2, 3, 1 } };
            for (faces) |f| try self.quad(.{ c[f[0]], c[f[1]], c[f[2]], c[f[3]] });
        }
    }

    fn gear(self: *Builder, teeth: u32) !void {
        const hole = 0.12;
        const points = teeth * 4;
        for (0..points) |i| {
            var p: [2][2]f32 = undefined;
            var h: [2][2]f32 = undefined;
            for (0..2) |k| {
                const j = (i + k) % points;
                const a = fraction(j, points) * tau;
                const r: f32 = if (j % 4 == 1 or j % 4 == 2) 0.5 else 0.41;
                p[k] = .{ r * @cos(a), -r * @sin(a) };
                h[k] = .{ hole * @cos(a), -hole * @sin(a) };
            }
            try self.quad(.{ .{ h[0][0], 0.5, h[0][1] }, .{ p[0][0], 0.5, p[0][1] }, .{ p[1][0], 0.5, p[1][1] }, .{ h[1][0], 0.5, h[1][1] } });
            try self.quad(.{ .{ h[1][0], -0.5, h[1][1] }, .{ p[1][0], -0.5, p[1][1] }, .{ p[0][0], -0.5, p[0][1] }, .{ h[0][0], -0.5, h[0][1] } });
            try self.quad(.{ .{ p[0][0], -0.5, p[0][1] }, .{ p[1][0], -0.5, p[1][1] }, .{ p[1][0], 0.5, p[1][1] }, .{ p[0][0], 0.5, p[0][1] } });
            try self.quad(.{ .{ h[1][0], -0.5, h[1][1] }, .{ h[0][0], -0.5, h[0][1] }, .{ h[0][0], 0.5, h[0][1] }, .{ h[1][0], 0.5, h[1][1] } });
        }
    }

    fn coil(self: *Builder, turns: f32, ring: f32, wire: f32, segments: u32, sides: u32) !void {
        const first: u32 = @intCast(self.vertices.items.len);
        const length = 1 - 2 * wire;
        for (0..segments + 1) |i| {
            const t = fraction(i, segments);
            const a = t * turns * tau;
            const radial = [3]f32{ @cos(a), 0, @sin(a) };
            const tangent = normalize(.{ -@sin(a) * ring * turns * tau, length, @cos(a) * ring * turns * tau });
            const up = normalize(cross(tangent, radial));
            for (0..sides + 1) |j| {
                const v = fraction(j, sides) * tau;
                var n: [3]f32 = undefined;
                for (&n, radial, up) |*out, x, y| out.* = x * @cos(v) + y * @sin(v);
                _ = try self.vertex(.{
                    radial[0] * ring + n[0] * wire,
                    (t - 0.5) * length + n[1] * wire,
                    radial[2] * ring + n[2] * wire,
                }, n, .{ t, v });
            }
        }
        try self.grid(first, sides + 1, segments + 1);
        for ([_]u32{ 0, segments }) |end| {
            const row = first + end * (sides + 1);
            for (1..sides - 1) |j| try self.triangle(row, row + @as(u32, @intCast(j)), row + @as(u32, @intCast(j)) + 1);
        }
    }
};

const far_reach = 3300;

fn ease(low: f32, high: f32, x: f32) f32 {
    const t = std.math.clamp((x - low) / (high - low), 0, 1);
    return t * t * (3 - 2 * t);
}

/// Sharp crests: octaves of noise folded at its middle, finer ones only along the crests.
fn ridged(x: f32, z: f32, seed: u32) f32 {
    var sum: f32 = 0;
    var size: f32 = 0.5;
    var weight: f32 = 1;
    var u = x;
    var w = z;
    for (0..5) |octave| {
        const fold = 1 - @abs(2 * terrain.noise(u, w, seed + @as(u32, @intCast(octave))) - 1);
        const crest = fold * fold * weight;
        sum += crest * size;
        weight = std.math.clamp(crest * 2, 0, 1);
        size *= 0.55;
        // turned each time, so that no crest follows the noise's grid
        const next = 1.67 * u - 1.21 * w + 13.1;
        w = 1.21 * u + 1.67 * w + 5.7;
        u = next;
    }
    return sum;
}

fn farHeight(x: f32, z: f32, radius: f32) f32 {
    const towards = [2]f32{ x / radius, z / radius };
    // high in places, with gaps to the sky, and low where the morning sun stands
    const massif = ease(0.3, 0.68, terrain.noise(towards[0] * 2.3 + 5, towards[1] * 2.3 + 5, 41));
    const sunward = 1 - 0.6 * ease(0.75, 0.98, towards[0] * 0.63 - towards[1] * 0.77);
    const rolling = 0.65 * terrain.noise(x / 270, z / 270, 42) + 0.35 * terrain.noise(x / 110, z / 110, 43);
    const crests = std.math.pow(f32, ridged(x / 430, z / 430, 45), 1.5);
    const hills = ease(330, 620, radius) * (1 - 0.65 * ease(950, 1350, radius)) * (6 + 90 * crests + 40 * rolling);
    const range = ease(1300, 2350, radius) * (210 + 560 * std.math.pow(f32, ridged(x / 1050, z / 1050, 44), 1.5)) * (0.12 + 0.88 * massif) * sunward;
    return 6 + @max(hills, range) - 300 * ease(2850, far_reach, radius);
}

fn fraction(i: usize, of: u32) f32 {
    return @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(of));
}

fn sub(a: [3]f32, b: [3]f32) [3]f32 {
    return .{ a[0] - b[0], a[1] - b[1], a[2] - b[2] };
}

fn cross(a: [3]f32, b: [3]f32) [3]f32 {
    return .{ a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0] };
}

fn normalize(a: [3]f32) [3]f32 {
    const length = @sqrt(a[0] * a[0] + a[1] * a[1] + a[2] * a[2]);
    if (length == 0) return a;
    return .{ a[0] / length, a[1] / length, a[2] / length };
}
