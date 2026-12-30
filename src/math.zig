const gr = @import("gr.zig");

/// Column-major, multiplies column vectors.
pub const Mat4 = [4][4]f32;

const Vec4 = @Vector(4, f32);

pub fn mul(a: Mat4, b: Mat4) Mat4 {
    var out: Mat4 = undefined;
    for (&out, b) |*column, v| {
        var sum: Vec4 = @splat(0);
        for (a, v) |axis, weight| sum += @as(Vec4, axis) * @as(Vec4, @splat(weight));
        column.* = sum;
    }
    return out;
}

/// Reversed-infinite projection for an off-centre field of view, camera looking down -Z.
pub fn projection(fov: [4]f32) Mat4 {
    const near = 0.05;
    const left = @tan(fov[0]);
    const right = @tan(fov[1]);
    const up = @tan(fov[2]);
    const down = @tan(fov[3]);
    return .{
        .{ 2 / (right - left), 0, 0, 0 },
        .{ 0, 2 / (up - down), 0, 0 },
        .{ (right + left) / (right - left), (up + down) / (up - down), 0, -1 },
        .{ 0, 0, near, 0 },
    };
}

pub const identity: Mat4 = scale(.{ 1, 1, 1 });

pub fn translate(by: [3]f32) Mat4 {
    var m = identity;
    m[3] = .{ by[0], by[1], by[2], 1 };
    return m;
}

pub fn scale(by: [3]f32) Mat4 {
    return .{ .{ by[0], 0, 0, 0 }, .{ 0, by[1], 0, 0 }, .{ 0, 0, by[2], 0 }, .{ 0, 0, 0, 1 } };
}

pub fn fromPose(pose: gr.Pose) Mat4 {
    const x, const y, const z, const w = pose.orientation;
    const p = pose.position;
    return .{
        .{ 1 - 2 * (y * y + z * z), 2 * (x * y + z * w), 2 * (x * z - y * w), 0 },
        .{ 2 * (x * y - z * w), 1 - 2 * (x * x + z * z), 2 * (y * z + x * w), 0 },
        .{ 2 * (x * z + y * w), 2 * (y * z - x * w), 1 - 2 * (x * x + y * y), 0 },
        .{ p[0], p[1], p[2], 1 },
    };
}

/// Inverse of a rotation and translation.
pub fn invertRigid(m: Mat4) Mat4 {
    const t = m[3];
    return .{
        .{ m[0][0], m[1][0], m[2][0], 0 },
        .{ m[0][1], m[1][1], m[2][1], 0 },
        .{ m[0][2], m[1][2], m[2][2], 0 },
        .{ -dot(m[0], t), -dot(m[1], t), -dot(m[2], t), 1 },
    };
}

fn dot(a: Vec4, b: Vec4) f32 {
    return @reduce(.Add, a * b);
}
