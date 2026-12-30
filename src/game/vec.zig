//! Vectors, quaternions (x, y, z, w), poses and oriented boxes.
const std = @import("std");
const phys = @import("../phys.zig");
const math = @import("../math.zig");

pub const Vec3 = phys.Vec3;
pub const Quat = phys.Quat;
pub const Pose = phys.Pose;
pub const identity = phys.identity;

pub fn add(a: Vec3, b: Vec3) Vec3 {
    return .{ a[0] + b[0], a[1] + b[1], a[2] + b[2] };
}
pub fn sub(a: Vec3, b: Vec3) Vec3 {
    return .{ a[0] - b[0], a[1] - b[1], a[2] - b[2] };
}
pub fn scale(a: Vec3, s: f32) Vec3 {
    return .{ a[0] * s, a[1] * s, a[2] * s };
}
pub fn dot(a: Vec3, b: Vec3) f32 {
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
}
pub fn cross(a: Vec3, b: Vec3) Vec3 {
    return .{ a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0] };
}
pub fn length(a: Vec3) f32 {
    return @sqrt(dot(a, a));
}
pub fn distance(a: Vec3, b: Vec3) f32 {
    return length(sub(a, b));
}
pub fn normalize(a: Vec3) Vec3 {
    const l = length(a);
    return if (l > 1e-9) scale(a, 1 / l) else .{ 0, 1, 0 };
}

pub fn mul(a: Quat, b: Quat) Quat {
    return .{
        a[3] * b[0] + a[0] * b[3] + a[1] * b[2] - a[2] * b[1],
        a[3] * b[1] - a[0] * b[2] + a[1] * b[3] + a[2] * b[0],
        a[3] * b[2] + a[0] * b[1] - a[1] * b[0] + a[2] * b[3],
        a[3] * b[3] - a[0] * b[0] - a[1] * b[1] - a[2] * b[2],
    };
}
pub fn conj(q: Quat) Quat {
    return .{ -q[0], -q[1], -q[2], q[3] };
}
pub fn unit(q: Quat) Quat {
    const l = @sqrt(q[0] * q[0] + q[1] * q[1] + q[2] * q[2] + q[3] * q[3]);
    if (!(l > 1e-9)) return identity;
    return .{ q[0] / l, q[1] / l, q[2] / l, q[3] / l };
}
/// Part of the way from one turn to another, the short way round.
pub fn nlerp(a: Quat, b: Quat, t: f32) Quat {
    var cosine: f32 = 0;
    for (0..4) |i| cosine += a[i] * b[i];
    var out: Quat = undefined;
    for (0..4) |i| out[i] = a[i] + ((if (cosine < 0) -b[i] else b[i]) - a[i]) * t;
    return unit(out);
}

pub fn rotate(q: Quat, v: Vec3) Vec3 {
    const u: Vec3 = .{ q[0], q[1], q[2] };
    const t = scale(cross(u, v), 2);
    return add(add(v, scale(t, q[3])), cross(u, t));
}
pub fn axisAngle(axis: Vec3, angle: f32) Quat {
    const s = @sin(angle / 2);
    const a = normalize(axis);
    return .{ a[0] * s, a[1] * s, a[2] * s, @cos(angle / 2) };
}
pub fn yaw(angle: f32) Quat {
    return axisAngle(.{ 0, 1, 0 }, angle);
}
/// The shortest turn that takes direction `from` to `to`.
pub fn fromTo(from: Vec3, to: Vec3) Quat {
    const a = normalize(from);
    const b = normalize(to);
    const d = dot(a, b);
    if (d < -0.9999) {
        const other: Vec3 = if (@abs(a[0]) < 0.9) .{ 1, 0, 0 } else .{ 0, 1, 0 };
        return axisAngle(cross(a, other), std.math.pi);
    }
    const c = cross(a, b);
    return unit(.{ c[0], c[1], c[2], 1 + d });
}

pub fn apply(p: Pose, local: Vec3) Vec3 {
    return add(p.position, rotate(p.rotation, local));
}
pub fn unapply(p: Pose, world: Vec3) Vec3 {
    return rotate(conj(p.rotation), sub(world, p.position));
}
pub fn compose(a: Pose, b: Pose) Pose {
    return .{ .position = apply(a, b.position), .rotation = unit(mul(a.rotation, b.rotation)) };
}
pub fn inverse(p: Pose) Pose {
    const r = conj(p.rotation);
    return .{ .position = rotate(r, scale(p.position, -1)), .rotation = r };
}

pub fn matrix(p: Pose, size: Vec3) math.Mat4 {
    const x = rotate(p.rotation, .{ size[0], 0, 0 });
    const y = rotate(p.rotation, .{ 0, size[1], 0 });
    const z = rotate(p.rotation, .{ 0, 0, size[2] });
    const t = p.position;
    return .{ .{ x[0], x[1], x[2], 0 }, .{ y[0], y[1], y[2], 0 }, .{ z[0], z[1], z[2], 0 }, .{ t[0], t[1], t[2], 1 } };
}

/// Half extents, along the axes of the parent frame, of a box turned by q.
pub fn extents(q: Quat, half: Vec3) Vec3 {
    var out: Vec3 = .{ 0, 0, 0 };
    for (0..3) |i| {
        var axis: Vec3 = .{ 0, 0, 0 };
        axis[i] = half[i];
        const w = rotate(q, axis);
        for (0..3) |k| out[k] += @abs(w[k]);
    }
    return out;
}

/// How far along `direction` a ray enters a box, if it starts outside and does.
pub fn rayBox(box: Pose, half: Vec3, origin: Vec3, direction: Vec3) ?f32 {
    const o = unapply(box, origin);
    const d = rotate(conj(box.rotation), direction);
    var enter: f32 = -std.math.inf(f32);
    var leave: f32 = std.math.inf(f32);
    for (0..3) |i| {
        if (@abs(d[i]) < 1e-5) {
            if (@abs(o[i]) > half[i]) return null;
            continue;
        }
        const a = (-half[i] - o[i]) / d[i];
        const b = (half[i] - o[i]) / d[i];
        enter = @max(enter, @min(a, b));
        leave = @min(leave, @max(a, b));
    }
    return if (enter >= 0 and enter <= leave) enter else null;
}

/// Distance from a point to a box, 0 inside.
pub fn boxDistance(box: Pose, half: Vec3, point: Vec3) f32 {
    var d = unapply(box, point);
    for (0..3) |i| d[i] = @max(@abs(d[i]) - half[i], 0);
    return length(d);
}

/// Separating axis test: whether the boxes are within `margin` of each other.
pub fn boxesTouch(a: Pose, half_a: Vec3, b: Pose, half_b: Vec3, margin: f32) bool {
    var axes_a: [3]Vec3 = undefined;
    var axes_b: [3]Vec3 = undefined;
    for (0..3) |i| {
        var e: Vec3 = .{ 0, 0, 0 };
        e[i] = 1;
        axes_a[i] = rotate(a.rotation, e);
        axes_b[i] = rotate(b.rotation, e);
    }
    const d = sub(b.position, a.position);
    var axes: [15]Vec3 = undefined;
    for (0..3) |i| {
        axes[i] = axes_a[i];
        axes[3 + i] = axes_b[i];
        for (0..3) |j| axes[6 + i * 3 + j] = cross(axes_a[i], axes_b[j]);
    }
    for (axes) |axis| {
        const l = length(axis);
        if (l < 1e-3) continue;
        var reach: f32 = 0;
        for (0..3) |i| reach += half_a[i] * @abs(dot(axes_a[i], axis)) + half_b[i] * @abs(dot(axes_b[i], axis));
        if (@abs(dot(d, axis)) - reach > margin * l) return false;
    }
    return true;
}

pub fn round(value: f32, step: f32) f32 {
    return if (step > 0) @round(value / step) * step else value;
}
