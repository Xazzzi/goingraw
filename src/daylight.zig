//! Where the sun and the moon stand by the hour. World space: Y up.
const std = @import("std");

const latitude = std.math.degreesToRadians(46.0);
const declination = std.math.degreesToRadians(14.0);
/// The hour of the highest sun.
const noon: f32 = 12.57;
/// The hour of a new world, and where the sun stands then, on the plan.
pub const morning: f32 = 7.4;
const morning_towards = [2]f32{ 0.602, -0.736 };

/// East, up, north.
fn path(hour: f32) [3]f32 {
    const turn = (hour - noon) * (std.math.tau / 24.0);
    const c = @cos(turn);
    return .{
        -@cos(declination) * @sin(turn),
        @sin(latitude) * @sin(declination) + @cos(latitude) * @cos(declination) * c,
        @cos(latitude) * @sin(declination) - @sin(latitude) * @cos(declination) * c,
    };
}

/// Direction towards the sun; `hour` is 0 to 24.
pub fn sun(hour: f32) [3]f32 {
    const p = path(hour);
    const m = path(morning);
    // turned about the vertical so that the morning sun stands over the hill
    const yaw = std.math.atan2(morning_towards[1], morning_towards[0]) - std.math.atan2(-m[2], m[0]);
    const c = @cos(yaw);
    const s = @sin(yaw);
    return .{ c * p[0] + s * p[2], p[1], s * p[0] - c * p[2] };
}

/// Half a day behind the sun, so that it is up through the night.
pub fn moon(hour: f32) [3]f32 {
    return sun(@mod(hour + 12, 24));
}

const testing = std.testing;

fn elevation(d: [3]f32) f32 {
    return std.math.radiansToDegrees(std.math.asin(d[1]));
}

test "the morning sun stands over the hill, noon is high and it sets in the evening" {
    const d = sun(morning);
    try testing.expectApproxEqAbs(18.6, elevation(d), 0.8);
    const flat = std.math.hypot(d[0], d[2]);
    const towards = std.math.hypot(morning_towards[0], morning_towards[1]);
    try testing.expectApproxEqAbs(morning_towards[0] / towards, d[0] / flat, 1e-3);
    try testing.expectApproxEqAbs(morning_towards[1] / towards, d[2] / flat, 1e-3);
    try testing.expectApproxEqAbs(58, elevation(sun(noon)), 0.5);
    try testing.expectApproxEqAbs(0, elevation(sun(19.5)), 1.5);
}

test "directions are unit and the moon is up at night" {
    var hour: f32 = 0;
    while (hour < 24) : (hour += 0.25) {
        const d = sun(hour);
        try testing.expectApproxEqAbs(1, d[0] * d[0] + d[1] * d[1] + d[2] * d[2], 1e-4);
        if (d[1] < -0.07) try testing.expect(moon(hour)[1] > 0.1);
    }
}
