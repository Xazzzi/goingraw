const std = @import("std");
const gr = @import("gr.zig");

const Quat = @Vector(4, f32);

/// Steadies a pointing direction while it trembles inside a small zone. A larger movement passes
/// through as it is, without delay.
pub const Steadier = struct {
    /// How far a direction may stray from the middle of its last `window` seconds.
    pub const Zone = struct {
        radians: f32,

        /// A ball of this size at the end of an arm. 0 leaves the direction as it is.
        pub fn fromBall(diameter_mm: f32) Zone {
            return .{ .radians = std.math.atan(diameter_mm / 2 / arm_mm) };
        }
    };

    const arm_mm = 700;
    const window = 0.1;
    const time_constant = 0.06;
    const zone_time_constant = 0.1;
    const capacity = 128;

    /// The zone in use, which follows the one asked for so that a change does not move the pointer at once.
    radians: f32 = 0,
    recent: [capacity]struct { ns: i64, direction: Quat } = undefined,
    count: usize = 0,
    steady: Quat = undefined,

    pub fn reset(self: *Steadier) void {
        self.count = 0;
    }

    /// The zone may differ with every call.
    pub fn update(self: *Steadier, zone: Zone, ns: i64, orientation: [4]f32) [4]f32 {
        const direction: Quat = orientation;
        if (self.count > 0 and ns <= self.recent[self.count - 1].ns) return self.steady;
        const seconds = if (self.count > 0) secondsBetween(self.recent[self.count - 1].ns, ns) else window;
        if (seconds >= window) {
            self.count = 0;
            self.steady = direction;
            self.radians = zone.radians;
        }
        self.remember(ns, direction);
        self.radians += (zone.radians - self.radians) * (1 - @exp(-seconds / zone_time_constant));
        if (zone.radians == 0 and self.radians < 1e-5) self.radians = 0;

        const calm = if (self.radians > 0) 1 - std.math.clamp(self.stray() / self.radians * 2 - 1, 0, 1) else 0;
        const lag = time_constant * calm * calm * (3 - 2 * calm);
        const share = if (lag > 1e-5) 1 - @exp(-seconds / lag) else 1;
        self.steady = mix(self.steady, direction, share);
        return self.steady;
    }

    fn remember(self: *Steadier, ns: i64, direction: Quat) void {
        var old: usize = 0;
        while (old < self.count and secondsBetween(self.recent[old].ns, ns) > window) old += 1;
        if (self.count - old == capacity) old += 1;
        std.mem.copyForwards(@TypeOf(self.recent[0]), self.recent[0..], self.recent[old..self.count]);
        self.count -= old;
        self.recent[self.count] = .{ .ns = ns, .direction = direction };
        self.count += 1;
    }

    fn stray(self: *const Steadier) f32 {
        const samples = self.recent[0..self.count];
        var sum: Quat = @splat(0);
        for (samples) |sample| sum += nearest(sample.direction, samples[0].direction);
        const middle = normalize(sum);
        var furthest: f32 = 0;
        for (samples) |sample| furthest = @max(furthest, angle(middle, sample.direction));
        return furthest;
    }
};

fn secondsBetween(from: i64, to: i64) f32 {
    return @as(f32, @floatFromInt(to - from)) / std.time.ns_per_s;
}

fn dot(a: Quat, b: Quat) f32 {
    return @reduce(.Add, a * b);
}

fn normalize(q: Quat) Quat {
    return q / @as(Quat, @splat(@sqrt(dot(q, q))));
}

/// q or -q, which turn the same way.
fn nearest(q: Quat, to: Quat) Quat {
    return if (dot(q, to) < 0) -q else q;
}

fn angle(a: Quat, b: Quat) f32 {
    const difference = nearest(a, b) - b;
    return 4 * std.math.asin(@min(@sqrt(dot(difference, difference)) / 2, 1));
}

fn mix(from: Quat, to: Quat, share: f32) Quat {
    if (share >= 1) return to;
    return normalize(from + (nearest(to, from) - from) * @as(Quat, @splat(share)));
}

const testing = std.testing;
const ball: Steadier.Zone = .fromBall(40);

fn turned(degrees: f32) [4]f32 {
    const half = std.math.degreesToRadians(degrees) / 2;
    return .{ 0, @sin(half), 0, @cos(half) };
}

fn degreesOf(orientation: [4]f32) f32 {
    return std.math.radiansToDegrees(2 * std.math.atan2(orientation[1], orientation[3]));
}

test "the zone is a ping-pong ball at arm's length" {
    try testing.expectApproxEqAbs(1.64, std.math.radiansToDegrees(ball.radians), 0.01);
}

test "tremble inside the zone gets smaller at any frame rate" {
    for ([_]i64{ 72, 120, 500 }) |hz| {
        var steadier: Steadier = .{};
        var furthest: f32 = 0;
        for (0..@intCast(hz)) |i| {
            const seconds = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(hz));
            const out = degreesOf(steadier.update(ball, @divTrunc(@as(i64, @intCast(i)) * std.time.ns_per_s, hz), turned(0.4 * @sin(63 * seconds))));
            if (seconds > 0.5) furthest = @max(furthest, @abs(out));
        }
        try testing.expect(furthest < 0.16);
    }
}

test "a swing passes through unchanged and a stop has no jump" {
    var steadier: Steadier = .{};
    var last: f32 = 0;
    for (0..240) |i| {
        const frame: f32 = @floatFromInt(i);
        const degrees = std.math.clamp(frame - 60, 0, 60);
        const out = degreesOf(steadier.update(ball, @as(i64, @intCast(i)) * 8_333_333, turned(degrees)));
        if (i > 66 and i < 120) try testing.expectApproxEqAbs(degrees, out, 0.01);
        try testing.expect(out - last > -0.01 and out - last < 2.5);
        last = out;
    }
    try testing.expectApproxEqAbs(60, last, 0.01);
}

test "a small aim settles exactly on the target" {
    var steadier: Steadier = .{};
    var out: f32 = 0;
    for (0..120) |i| out = degreesOf(steadier.update(ball, @as(i64, @intCast(i)) * 8_333_333, turned(if (i < 60) 0 else 0.2)));
    try testing.expectApproxEqAbs(0.2, out, 0.001);
}

test "a gap starts afresh and either sign of a quaternion is the same" {
    var steadier: Steadier = .{};
    _ = steadier.update(ball, 0, turned(0));
    try testing.expectApproxEqAbs(1, degreesOf(steadier.update(ball, std.time.ns_per_s, turned(1))), 1e-3);
    var flipped = turned(1);
    for (&flipped) |*value| value.* = -value.*;
    const out: Quat = steadier.update(ball, std.time.ns_per_s + 8_333_333, flipped);
    try testing.expect(angle(out, turned(1)) < 1e-3);
}

test "the zone can change at any time without a jump" {
    const still: Steadier.Zone = .fromBall(0);
    const large: Steadier.Zone = .fromBall(60);
    var steadier: Steadier = .{};
    var last: f32 = 0;
    for (0..480) |i| {
        const seconds = @as(f32, @floatFromInt(i)) / 120;
        const zone = if (i < 120) still else if (i < 240) large else if (i < 360) ball else still;
        // sways by 1 degree at 1 Hz, so by up to 0.05 degrees a frame
        const degrees = @sin(2 * std.math.pi * seconds);
        const out = degreesOf(steadier.update(zone, @as(i64, @intCast(i)) * 8_333_333, turned(degrees)));
        try testing.expect(@abs(out - last) < 0.12);
        if (i < 120 or i > 420) try testing.expectApproxEqAbs(degrees, out, 1e-3);
        if (i == 239) try testing.expect(@abs(degrees - out) > 0.1);
        last = out;
    }
}
