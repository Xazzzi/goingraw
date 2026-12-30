//! Makes building precise: flush contact with faces and the floor, edge and centre alignment,
//! and optional rotation steps and position grid.
const std = @import("std");
const v = @import("vec.zig");
const terrain = @import("../terrain.zig");
const model = @import("model.zig");

pub const Settings = struct {
    /// Metres; 0 turns position snapping off.
    grid: f32 = 0,
    /// Radians; 0 turns rotation snapping off.
    angle: f32 = 0,
    surface: bool = true,
    /// Points that a part's middle or edges line up with on the surface it rests on.
    marks: []const v.Vec3 = &.{},
};

/// How close a face must come to be drawn onto another, and where it is wholly there.
pub const reach = 0.09;
const face_rest = 0.025;
/// The same for edges and centres lining up.
const align_reach = 0.06;
const align_rest = 0.015;
/// The same for a face tilted against another.
const tilt_reach = std.math.degreesToRadians(12.0);
const tilt_rest = std.math.degreesToRadians(4.0);
/// How far past the edge of a face a part still feels it.
const overhang = 0.04;

/// How much of the way to the snapped place a part goes, from how far off it is.
pub fn strength(off: f32, full: f32, none: f32) f32 {
    const u = std.math.clamp((none - @abs(off)) / (none - full), 0, 1);
    return u * u * (3 - 2 * u);
}

/// `x` warped towards the nearest option. The warp ends half way to the next one, so nothing jumps.
const Line = struct {
    values: [64]f32 = undefined,
    len: usize = 0,

    fn add(l: *Line, x: f32) void {
        if (l.len == l.values.len) return;
        l.values[l.len] = x;
        l.len += 1;
    }

    fn warp(l: *const Line, x: f32) f32 {
        var nearest: ?f32 = null;
        for (l.values[0..l.len]) |o| if (nearest == null or @abs(x - o) < @abs(x - nearest.?)) {
            nearest = o;
        };
        const n = nearest orelse return x;
        var none: f32 = align_reach;
        for (l.values[0..l.len]) |o| if (@abs(o - n) > 1e-4) {
            none = @min(none, @abs(o - n) / 2);
        };
        return x + (n - x) * strength(x - n, @min(align_rest, none / 2), none);
    }
};

pub const Result = struct {
    pose: v.Pose,
    /// The part whose face is touched; 0 is the floor, null none.
    target: ?u32 = null,
};

const axes = [6]v.Vec3{ .{ 1, 0, 0 }, .{ -1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, -1, 0 }, .{ 0, 0, 1 }, .{ 0, 0, -1 } };

/// The 24 axis-aligned cube orientations, precomputed at compile time.
const right_angles: [24]v.Quat = blk: {
    @setEvalBranchQuota(10000);
    var out: [24]v.Quat = undefined;
    var n: usize = 0;
    for (axes) |x| {
        for (axes) |y| {
            if (@abs(v.dot(x, y)) > 0.5) continue;
            const first = v.fromTo(.{ 1, 0, 0 }, x);
            const moved = v.rotate(first, .{ 0, 1, 0 });
            const second = v.axisAngle(x, std.math.atan2(v.dot(v.cross(moved, y), x), v.dot(moved, y)));
            out[n] = v.unit(v.mul(second, first));
            n += 1;
        }
    }
    break :blk out;
};

/// The nearest of the 24 axis-aligned turns, plus the rest rounded to `step` around its main axis.
pub fn rotation(q: v.Quat, step: f32) v.Quat {
    if (step <= 0) return q;
    var best: v.Quat = v.identity;
    var best_dot: f32 = 0;
    for (right_angles) |candidate| {
        const d = @abs(candidate[0] * q[0] + candidate[1] * q[1] + candidate[2] * q[2] + candidate[3] * q[3]);
        if (d > best_dot) {
            best_dot = d;
            best = candidate;
        }
    }
    var rest = v.mul(q, v.conj(best));
    if (rest[3] < 0) rest = .{ -rest[0], -rest[1], -rest[2], -rest[3] };
    const axis: v.Vec3 = .{ rest[0], rest[1], rest[2] };
    const sine = v.length(axis);
    if (sine < 1e-5) return best;
    const angle = 2 * std.math.atan2(sine, rest[3]);
    var direction = v.scale(axis, 1 / sine);
    for (axes) |a| {
        if (v.dot(a, direction) > 0.8) direction = a;
    }
    return v.unit(v.mul(v.axisAngle(direction, v.round(angle, step)), best));
}

/// `q` turned towards laying one of its faces square to the unit `normal`, the more the nearer it is.
fn flatten(q: v.Quat, normal: v.Vec3, weight: f32) v.Quat {
    for (axes) |a| {
        const side = v.rotate(q, a);
        const off = std.math.acos(std.math.clamp(v.dot(side, normal), -1, 1));
        if (off >= tilt_reach) continue;
        const share = weight * strength(off, tilt_rest, tilt_reach);
        const axis = v.cross(side, normal);
        const sine = v.length(axis);
        if (sine < 1e-6) return q;
        return v.unit(v.mul(v.axisAngle(v.scale(axis, 1 / sine), off * share), q));
    }
    return q;
}

/// Snaps a part at `wanted`. `skip` says which parts move with it; `lowest` is how far below the
/// part's centre the moving group reaches.
pub fn part(
    settings: Settings,
    parts: []const model.Part,
    skip: []const bool,
    wanted: v.Pose,
    half: v.Vec3,
    lowest: ?f32,
) Result {
    var pose = wanted;
    var best: ?usize = null;
    var best_axis: usize = 0;
    var best_weight: f32 = 0;
    if (settings.surface) {
        for (parts, 0..) |t, i| {
            if (i < skip.len and skip[i]) continue;
            const t_half = t.half();
            const rough = v.length(t_half) + v.length(half) + reach;
            if (v.distance(t.position, wanted.position) > rough) continue;
            const relative = rotation(v.unit(v.mul(v.conj(t.rotation), wanted.rotation)), settings.angle);
            const e = v.extents(relative, half);
            const d = v.unapply(t.pose(), wanted.position);
            for (0..3) |axis| {
                const gap = @abs(d[axis]) - (t_half[axis] + e[axis]);
                var weight = strength(gap, face_rest, reach);
                for (0..3) |other| {
                    const over = t_half[other] + e[other] - @abs(d[other]);
                    if (other != axis) weight *= std.math.clamp(1 + over / overhang, 0, 1);
                }
                if (weight <= best_weight) continue;
                best = i;
                best_axis = axis;
                best_weight = weight;
            }
        }
    }

    var result: Result = .{ .pose = pose };
    if (best) |i| {
        const t = parts[i];
        const t_half = t.half();
        var relative = rotation(v.unit(v.mul(v.conj(t.rotation), wanted.rotation)), settings.angle);
        var d = v.unapply(t.pose(), wanted.position);
        var out: v.Vec3 = .{ 0, 0, 0 };
        out[best_axis] = std.math.sign(d[best_axis]);
        relative = flatten(relative, out, best_weight);
        // and its sides along the edges of the other
        var side: v.Vec3 = .{ 0, 0, 0 };
        side[(best_axis + 1) % 3] = 1;
        relative = flatten(relative, side, best_weight);
        const e = v.extents(relative, half);
        for (0..3) |axis| {
            if (axis == best_axis) {
                const at = std.math.copysign(t_half[axis] + e[axis], d[axis]);
                d[axis] += (at - d[axis]) * best_weight;
                continue;
            }
            const flush = t_half[axis] - e[axis];
            var line: Line = .{};
            for ([_]f32{ 0, flush, -flush, t_half[axis] + e[axis], -(t_half[axis] + e[axis]) }) |option| line.add(option);
            for (settings.marks) |mark| {
                const at = v.unapply(t.pose(), mark);
                if (@abs(at[0]) > t_half[0] + 0.02 or @abs(at[1]) > t_half[1] + 0.02 or @abs(at[2]) > t_half[2] + 0.02) continue;
                for ([_]f32{ at[axis], at[axis] + e[axis], at[axis] - e[axis] }) |option| line.add(option);
            }
            const to = line.warp(d[axis]);
            d[axis] = if (to == d[axis]) v.round(d[axis], settings.grid) else d[axis] + (to - d[axis]) * best_weight;
        }
        pose = .{ .position = v.apply(t.pose(), d), .rotation = v.unit(v.mul(t.rotation, relative)) };
        const touching = @abs(d[best_axis]) - (t_half[best_axis] + e[best_axis]) < 0.005;
        if (touching) result.target = t.id;
    } else {
        pose.rotation = rotation(wanted.rotation, settings.angle);
        const gap = wanted.position[1] - v.extents(pose.rotation, half)[1] - terrain.height(wanted.position[0], wanted.position[2]);
        if (settings.surface) pose.rotation = flatten(pose.rotation, .{ 0, 1, 0 }, strength(gap, face_rest, reach));
        const e = v.extents(pose.rotation, half);
        for (0..3) |axis| pose.position[axis] = v.round(pose.position[axis] - e[axis], settings.grid) + e[axis];
        for ([_]usize{ 0, 2 }) |axis| {
            var line: Line = .{};
            for (settings.marks) |mark| {
                const other = 2 - axis;
                if (@abs(mark[1] - terrain.height(mark[0], mark[2])) > 0.02 or @abs(mark[other] - wanted.position[other]) > e[other] + align_reach) continue;
                for ([_]f32{ mark[axis], mark[axis] + e[axis], mark[axis] - e[axis] }) |option| line.add(option);
            }
            pose.position[axis] = line.warp(pose.position[axis]);
        }
    }

    const below = lowest orelse v.extents(pose.rotation, half)[1];
    const e = v.extents(pose.rotation, half);
    const ground = terrain.highestUnder(pose.position[0], pose.position[2], 0, e[0], e[2]);
    const bottom = pose.position[1] - below - ground;
    if (bottom < 0) pose.position[1] = ground + below else if (settings.surface) pose.position[1] -= bottom * strength(bottom, face_rest, reach);
    if (pose.position[1] - below - ground < 0.005 and result.target == null) result.target = 0;
    result.pose = pose;
    return result;
}
