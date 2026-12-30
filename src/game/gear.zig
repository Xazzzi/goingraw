//! Toothed parts: their tooth figures, which of them mesh and how fast, and their meshes.
//! `size[0]` of a gear or worm is its diameter; a ring gear's rim lies outside its pitch circle.
const std = @import("std");
const v = @import("vec.zig");
const catalog = @import("catalog.zig");
const model = @import("model.zig");
const Vertex = @import("../render/scene.zig").Vertex;
const Part = model.Part;
pub const Form = model.Gear;

/// Tooth size as the module in metres; a part with 0 has the standard one.
pub const standard = 0.015;
pub const modules = [_]f32{ 0.01, 0.015, 0.025, 0.04 };
pub const min_teeth = 8;
pub const max_teeth = 120;
pub const max_helix = 45;

pub fn toothed(k: catalog.Kind) bool {
    return k == .gear or k == .rack or k == .worm;
}

pub fn module(p: Part) f32 {
    return if (p.module > 0) p.module else standard;
}

pub fn isRing(p: Part) bool {
    return p.kind == .gear and p.gear == .ring;
}

pub fn rimOf(m: f32) f32 {
    return @max(1.5 * m, 0.02);
}

/// The radius at which it meshes.
pub fn radius(p: Part) f32 {
    return p.size[0] / 2 - if (isRing(p)) rimOf(module(p)) else 0;
}

/// Teeth of a gear or rack, threads of a worm.
pub fn teeth(p: Part) u32 {
    const count = switch (p.kind) {
        .worm => return p.starts,
        .rack => p.size[0] / (std.math.pi * module(p)),
        else => 2 * radius(p) / module(p),
    };
    return @intFromFloat(@max(@round(count), 3));
}

/// The size that gives the part `n` teeth of its tooth size.
pub fn sized(p: Part, n: u32) v.Vec3 {
    const m = module(p);
    const count: f32 = @floatFromInt(n);
    var size = p.size;
    if (p.kind == .rack) {
        size[0] = count * std.math.pi * m;
        return size;
    }
    const diameter = count * m + if (isRing(p)) 2 * rimOf(m) else 0;
    size[0] = diameter;
    size[2] = diameter;
    return size;
}

/// Share of the box's round volume that a ring gear leaves.
pub fn refresh(p: *Part) void {
    if (p.kind != .gear) return;
    const inner = if (isRing(p.*)) radius(p.*) / (p.size[0] / 2) else 0;
    p.share = std.math.clamp(1 - inner * inner, 0.05, 1);
}

pub fn axis(p: Part) v.Vec3 {
    return v.rotate(p.rotation, .{ 0, 1, 0 });
}

/// Speed of q about its own Y per speed of p about its own, and whether p is a worm that drives q.
pub const Mesh = struct { ratio: f32, worm: bool = false };
pub const Fit = union(enum) { apart, wrong: []const u8, ok: Mesh };

/// Whether two gears or worms mesh, and if they only touch, why not.
pub fn fit(p: Part, q: Part) Fit {
    if (p.kind == .worm or q.kind == .worm) {
        if (p.kind == q.kind) return .apart;
        if (p.kind == .worm) return worm(p, q);
        // told from the gear's side, but the worm drives
        return switch (worm(q, p)) {
            .ok => |m| .{ .ok = .{ .ratio = 1 / m.ratio, .worm = true } },
            else => |other| other,
        };
    }
    if (p.kind != .gear or q.kind != .gear) return .apart;
    const bevels = @as(u2, @intFromBool(p.gear == .bevel)) + @intFromBool(q.gear == .bevel);
    if (bevels == 2) return bevel(p, q);
    const a = axis(p);
    const b = axis(q);
    const parallel = v.dot(a, b);
    if (@abs(parallel) < 0.97) return .apart;
    const d = v.sub(q.position, p.position);
    const along = v.dot(d, a);
    if (@abs(along) > (p.size[1] + q.size[1]) / 2) return .apart;
    const apart = v.length(v.sub(d, v.scale(a, along)));
    const rp = radius(p);
    const rq = radius(q);
    if (isRing(p) or isRing(q)) {
        if (isRing(p) and isRing(q)) return .apart;
        const outer = if (isRing(p)) rp else rq;
        const inner = if (isRing(p)) rq else rp;
        const m = @max(module(p), module(q));
        if (inner > outer - m or @abs(apart - (outer - inner)) > 0.8 * m) return .apart;
        if (bevels > 0) return .{ .wrong = "Bevels mesh only with bevels" };
        if (!sameTooth(p, q)) return .{ .wrong = "Tooth sizes differ" };
        if (p.angle != q.angle) return .{ .wrong = "Ring and pinion need the same helix" };
        return .{ .ok = .{ .ratio = rp / rq * std.math.sign(parallel) } };
    }
    if (apart < (rp + rq) * 0.86 or apart > (rp + rq) * 1.05) return .apart;
    if (bevels > 0) return .{ .wrong = "Bevels mesh only with bevels" };
    if (!sameTooth(p, q)) return .{ .wrong = "Tooth sizes differ" };
    if (p.angle != -q.angle) return .{ .wrong = "Helix angles must be opposite" };
    return .{ .ok = .{ .ratio = -rp / rq * std.math.sign(parallel) } };
}

fn sameTooth(p: Part, q: Part) bool {
    return @abs(module(p) - module(q)) < 0.15 * module(p);
}

/// Both face their +Y to where the axes cross.
fn bevel(p: Part, q: Part) Fit {
    const a = axis(p);
    const b = axis(q);
    if (@abs(v.dot(a, b)) > 0.17) return .apart;
    const rp = radius(p);
    const rq = radius(q);
    const near = @max(1.5 * module(p), 0.02);
    for ([_][2]f32{ .{ 1, 1 }, .{ 1, -1 }, .{ -1, 1 }, .{ -1, -1 } }) |side| {
        const apex_p = v.add(p.position, v.scale(a, side[0] * rq));
        const apex_q = v.add(q.position, v.scale(b, side[1] * rp));
        if (v.distance(apex_p, apex_q) > near) continue;
        if (side[0] < 0 or side[1] < 0) return .{ .wrong = "Bevel faces away: flip it" };
        if (!sameTooth(p, q)) return .{ .wrong = "Tooth sizes differ" };
        return .{ .ok = .{ .ratio = -rp / rq } };
    }
    return .apart;
}

/// The worm `w` moves `starts` teeth of the wheel a turn; a right-hand thread unless its angle is below 0.
fn worm(w: Part, q: Part) Fit {
    if (q.kind != .gear) return .apart;
    const a = axis(w);
    const b = axis(q);
    if (@abs(v.dot(a, b)) > 0.17) return .apart;
    const d = v.sub(q.position, w.position);
    const rw = w.size[0] / 2;
    const rq = radius(q);
    if (@abs(v.dot(d, a)) > w.size[1] / 2 or @abs(v.dot(d, b)) > q.size[1] / 2 + rw * 0.5) return .apart;
    const n = v.sub(v.sub(d, v.scale(a, v.dot(d, a))), v.scale(b, v.dot(d, b)));
    const apart = v.length(n);
    if (apart < (rw + rq) * 0.86 or apart > (rw + rq) * 1.08) return .apart;
    if (q.gear != .spur) return .{ .wrong = "A worm drives a spur or helical gear" };
    if (!sameTooth(w, q)) return .{ .wrong = "Tooth sizes differ" };
    const way = std.math.sign(v.dot(v.cross(b, v.scale(n, 1 / apart)), a));
    const hand: f32 = if (w.angle < 0) -1 else 1;
    const ratio = @as(f32, @floatFromInt(w.starts)) / @as(f32, @floatFromInt(teeth(q)));
    return .{ .ok = .{ .ratio = ratio * way * hand, .worm = true } };
}

/// Whether the pinion's teeth suit the rack's, and it stands on the toothed face.
pub fn suitsRack(pinion: Part, rack: Part, radial: v.Vec3) bool {
    if (pinion.gear != .spur or !sameTooth(pinion, rack) or pinion.angle != -rack.angle) return false;
    if (@abs(v.dot(axis(pinion), v.rotate(rack.rotation, .{ 0, 0, 1 }))) < 0.9) return false;
    return v.dot(v.normalize(radial), v.rotate(rack.rotation, .{ 0, 1, 0 })) < -0.9;
}

fn across(d: v.Vec3, a: v.Vec3, fallback: v.Vec3) v.Vec3 {
    var out = v.sub(d, v.scale(a, v.dot(d, a)));
    if (v.length(out) < 1e-3) out = v.sub(fallback, v.scale(a, v.dot(fallback, a)));
    if (v.length(out) < 1e-3) out = v.cross(a, .{ a[1], a[2], a[0] });
    return v.normalize(out);
}

/// Turns p so that its local axis `local` points along `to`, by the least turn.
fn turned(p: Part, local: v.Vec3, to: v.Vec3) v.Quat {
    return v.unit(v.mul(v.fromTo(v.rotate(p.rotation, local), to), p.rotation));
}

/// The part moved, turned and re-toothed so that it meshes with q; null if the two cannot.
pub fn seated(p: Part, q: Part) ?Part {
    var out = p;
    const d = v.sub(p.position, q.position);
    if (q.kind == .rack) {
        if (p.kind != .gear or p.gear != .spur) return null;
        out.module = module(q);
        out.angle = -q.angle;
        out.size = sized(out, teeth(p));
        const up = v.rotate(q.rotation, .{ 0, 1, 0 });
        const length = v.rotate(q.rotation, .{ 1, 0, 0 });
        out.rotation = turned(p, .{ 0, 1, 0 }, v.rotate(q.rotation, .{ 0, 0, 1 }));
        const along = std.math.clamp(v.dot(d, length), -q.size[0] / 2, q.size[0] / 2);
        out.position = v.add(v.add(q.position, v.scale(length, along)), v.scale(up, q.size[1] / 2 + radius(out)));
        return out;
    }
    if (p.kind == .rack) {
        if (q.kind != .gear or q.gear != .spur) return null;
        out.module = module(q);
        out.angle = -q.angle;
        out.size = sized(out, teeth(p));
        const b = axis(q);
        const up = v.scale(across(d, b, .{ 0, -1, 0 }), -1);
        const length = v.cross(up, b);
        const first = v.fromTo(.{ 0, 0, 1 }, b);
        const turn = v.fromTo(v.rotate(first, .{ 0, 1, 0 }), up);
        out.rotation = v.unit(v.mul(turn, first));
        const along = std.math.clamp(v.dot(d, length), -out.size[0] / 2, out.size[0] / 2);
        out.position = v.add(v.add(q.position, v.scale(length, along)), v.scale(up, -(radius(q) + out.size[1] / 2)));
        return out;
    }
    if (p.kind == .worm) {
        if (q.kind != .gear or q.gear != .spur) return null;
        out.module = module(q);
        out.size = p.size;
        const b = axis(q);
        const n = across(d, b, .{ 0, 1, 0 });
        out.rotation = turned(p, .{ 0, 1, 0 }, v.cross(b, n));
        out.position = v.add(q.position, v.scale(n, p.size[0] / 2 + radius(q)));
        return out;
    }
    if (p.kind != .gear) return null;
    out.module = module(q);
    out.size = sized(out, teeth(p));
    if (q.kind == .worm) {
        if (p.gear != .spur) return null;
        const a = axis(q);
        const n = across(d, a, .{ 0, 1, 0 });
        var own = v.cross(a, n);
        if (v.dot(own, axis(p)) < 0) own = v.scale(own, -1);
        out.rotation = turned(p, .{ 0, 1, 0 }, own);
        out.position = v.add(q.position, v.scale(n, q.size[0] / 2 + radius(out)));
        return out;
    }
    if (q.kind != .gear or (p.gear == .bevel) != (q.gear == .bevel)) return null;
    const b = axis(q);
    if (p.gear == .bevel) {
        const rp = radius(out);
        const rq = radius(q);
        const apex = v.add(q.position, v.scale(b, rp));
        const a = across(v.sub(apex, p.position), b, axis(p));
        out.rotation = turned(p, .{ 0, 1, 0 }, a);
        out.position = v.sub(apex, v.scale(a, rq));
        return out;
    }
    if (p.gear == .ring and q.gear == .ring) return null;
    out.angle = if (p.gear == .ring or q.gear == .ring) q.angle else -q.angle;
    const own = if (v.dot(axis(p), b) < 0) v.scale(b, -1) else b;
    out.rotation = turned(p, .{ 0, 1, 0 }, own);
    const rp = radius(out);
    const rq = radius(q);
    if ((p.gear == .ring and rp < rq + module(q)) or (q.gear == .ring and rq < rp + module(q))) return null;
    const apart = if (p.gear == .ring or q.gear == .ring) @abs(rp - rq) else rp + rq;
    out.position = v.add(q.position, v.scale(across(d, b, .{ 1, 0, 0 }), apart));
    return out;
}

// --- meshes ---

const Out = struct {
    gpa: std.mem.Allocator,
    vertices: *std.ArrayList(Vertex),
    indices: *std.ArrayList(u32),

    /// Flat shaded, with the normal on the side of `out`.
    fn quad(o: Out, c: [4]v.Vec3, out: v.Vec3) !void {
        var n = v.normalize(v.cross(v.sub(c[2], c[0]), v.sub(c[3], c[1])));
        if (v.dot(n, out) < 0) n = v.scale(n, -1);
        const first: u32 = @intCast(o.vertices.items.len);
        for (c) |p| try o.vertices.append(o.gpa, .{ .position = p, .normal = n });
        for ([_]u32{ 0, 1, 2, 0, 2, 3 }) |i| try o.indices.append(o.gpa, first + i);
    }
};

/// Angle `a` counts anticlockwise seen from +Y.
fn polar(r: f32, a: f32, y: f32) v.Vec3 {
    return .{ r * @cos(a), y, -r * @sin(a) };
}

/// Spur, helical, bevel and ring gears, racks and worms, in the part's frame.
pub fn mesh(p: Part, gpa: std.mem.Allocator, vertices: *std.ArrayList(Vertex), indices: *std.ArrayList(u32)) !void {
    const out: Out = .{ .gpa = gpa, .vertices = vertices, .indices = indices };
    return switch (p.kind) {
        .rack => rackMesh(out, p),
        .worm => wormMesh(out, p),
        else => wheelMesh(out, p),
    };
}

fn wheelMesh(out: Out, p: Part) !void {
    const n = teeth(p);
    const m = module(p);
    const ring = isRing(p);
    const height = p.size[1];
    const outer = p.size[0] / 2;
    const pitch = radius(p);
    const depth = @min(1.8 * m, pitch * 0.35);
    // the far face of the teeth from the middle, and the other edge of the body
    const tip = if (ring) pitch - depth else pitch;
    const root = if (ring) pitch else pitch - depth;
    const body = if (ring) outer else 0.24 * pitch;
    const lean = @tan(std.math.degreesToRadians(@as(f32, @floatFromInt(p.angle))));
    const slices: u32 = if (p.angle != 0) 6 else 1;
    const points = n * 4;
    for (0..points) |i| {
        var profile: [2]f32 = undefined;
        var angle: [2]f32 = undefined;
        for (0..2) |k| {
            const j = (i + k) % points;
            angle[k] = @as(f32, @floatFromInt(i + k)) / @as(f32, @floatFromInt(points)) * std.math.tau;
            profile[k] = if (j % 4 == 1 or j % 4 == 2) tip else root;
        }
        for (0..slices) |s| {
            var ends: [2][2]v.Vec3 = undefined;
            var inner: [2][2]v.Vec3 = undefined;
            for (0..2) |e| {
                const t = @as(f32, @floatFromInt(s + e)) / @as(f32, @floatFromInt(slices));
                const y = (t - 0.5) * height;
                // a 45 degree cone about the pitch circle in the middle
                const scale: f32 = if (p.gear == .bevel) std.math.clamp(1 - y / pitch, 0.4, 1.6) else 1;
                for (0..2) |k| {
                    const a = angle[k] + y * lean / pitch;
                    ends[e][k] = polar(profile[k] * scale, a, y);
                    inner[e][k] = polar(body * scale, a, y);
                }
            }
            const middle = (angle[0] + angle[1]) / 2;
            const radial = polar(1, middle, 0);
            const towards: f32 = if (ring) -1 else 1;
            try out.quad(.{ ends[0][0], ends[0][1], ends[1][1], ends[1][0] }, v.scale(radial, towards));
            try out.quad(.{ inner[0][0], inner[0][1], inner[1][1], inner[1][0] }, v.scale(radial, -towards));
            if (s == 0) try out.quad(.{ inner[0][0], ends[0][0], ends[0][1], inner[0][1] }, .{ 0, -1, 0 });
            if (s == slices - 1) try out.quad(.{ inner[1][0], ends[1][0], ends[1][1], inner[1][1] }, .{ 0, 1, 0 });
        }
    }
}

fn rackMesh(out: Out, p: Part) !void {
    const half = p.half();
    const n = teeth(p);
    const pitch = p.size[0] / @as(f32, @floatFromInt(n));
    const depth = @min(1.8 * module(p), p.size[1] * 0.6);
    const low = half[1] - depth;
    const lean = @tan(std.math.degreesToRadians(@as(f32, @floatFromInt(p.angle))));
    for (0..n) |i| {
        const x = -half[0] + pitch * @as(f32, @floatFromInt(i));
        const line = [6][2]f32{ .{ 0, low }, .{ 0.15, low }, .{ 0.35, half[1] }, .{ 0.65, half[1] }, .{ 0.85, low }, .{ 1, low } };
        for (0..5) |k| {
            const x0 = x + line[k][0] * pitch;
            const x1 = x + line[k + 1][0] * pitch;
            const y0 = line[k][1];
            const y1 = line[k + 1][1];
            // the flanks of a helical rack run askew across it
            var at: [2][2]f32 = undefined;
            for (&at, [_]f32{ -half[2], half[2] }) |*side, z| {
                side.* = .{ std.math.clamp(x0 + z * lean, -half[0], half[0]), std.math.clamp(x1 + z * lean, -half[0], half[0]) };
            }
            try out.quad(.{ .{ at[0][0], y0, -half[2] }, .{ at[0][1], y1, -half[2] }, .{ at[1][1], y1, half[2] }, .{ at[1][0], y0, half[2] } }, .{ 0, 1, 0 });
            for ([_]f32{ -half[2], half[2] }, at) |z, side| {
                try out.quad(.{ .{ side[0], -half[1], z }, .{ side[1], -half[1], z }, .{ side[1], y1, z }, .{ side[0], y0, z } }, .{ 0, 0, z });
            }
        }
    }
    try out.quad(.{ .{ -half[0], -half[1], -half[2] }, .{ half[0], -half[1], -half[2] }, .{ half[0], -half[1], half[2] }, .{ -half[0], -half[1], half[2] } }, .{ 0, -1, 0 });
    for ([_]f32{ -half[0], half[0] }) |x| {
        try out.quad(.{ .{ x, -half[1], -half[2] }, .{ x, low, -half[2] }, .{ x, low, half[2] }, .{ x, -half[1], half[2] } }, .{ x, 0, 0 });
    }
}

fn wormMesh(out: Out, p: Part) !void {
    const m = module(p);
    const half = p.size[1] / 2;
    const tip = p.size[0] / 2;
    const core = @max(tip - 1.8 * m, tip * 0.5);
    const starts: u32 = p.starts;
    const lead = @as(f32, @floatFromInt(starts)) * std.math.pi * m;
    const hand: f32 = if (p.angle < 0) -1 else 1;
    const segments = 20;
    for (0..segments) |i| {
        const a0 = @as(f32, @floatFromInt(i)) / segments * std.math.tau;
        const a1 = @as(f32, @floatFromInt(i + 1)) / segments * std.math.tau;
        const radial = polar(1, (a0 + a1) / 2, 0);
        try out.quad(.{ polar(core, a0, -half), polar(core, a1, -half), polar(core, a1, half), polar(core, a0, half) }, radial);
        for ([_]f32{ -half, half }) |y| try out.quad(.{ .{ 0, y, 0 }, polar(core, a0, y), polar(core, a1, y), .{ 0, y, 0 } }, .{ 0, y, 0 });
    }
    const turns: u32 = @intFromFloat(@ceil(p.size[1] / lead) + 1);
    const profile = [4][2]f32{ .{ -0.32, core }, .{ -0.13, tip }, .{ 0.13, tip }, .{ 0.32, core } };
    for (0..starts) |start| {
        const phase = @as(f32, @floatFromInt(start)) / @as(f32, @floatFromInt(starts)) * std.math.tau;
        for (0..turns * segments) |i| {
            var ring: [2][4]v.Vec3 = undefined;
            var inside = true;
            for (0..2) |e| {
                const t = @as(f32, @floatFromInt(i + e)) / segments;
                const a = phase + hand * t * std.math.tau;
                const y = -half - lead / 2 + t * lead;
                inside = inside and y >= -half and y <= half;
                for (profile, &ring[e]) |point, *at| at.* = polar(point[1], a, std.math.clamp(y + point[0] * std.math.pi * m, -half, half));
            }
            if (!inside) continue;
            const radial = v.normalize(.{ ring[0][1][0], 0, ring[0][1][2] });
            const outward = [3]v.Vec3{ .{ 0, -1, 0 }, radial, .{ 0, 1, 0 } };
            for (0..3) |k| try out.quad(.{ ring[0][k], ring[1][k], ring[1][k + 1], ring[0][k + 1] }, outward[k]);
        }
    }
}
