//! Sticks on foot: the left one walks and strafes where the head points, the right one turns.
const std = @import("std");
const v = @import("vec.zig");
const input = @import("../input.zig");
const walk = @import("walk.zig");
const modes = @import("modes.zig");
const seat = @import("seat.zig");
const Game = @import("game.zig").Game;

pub const walk_speed = 2.2;
const turn_speed = std.math.degreesToRadians(100.0);
const stride = 0.7;

pub const State = struct {
    speed: f32 = 0,
    travelled: f32 = 0,
    /// The right stick has snapped and not come back yet.
    turned: bool = false,
};

/// Where the head points over the ground, also when looking far down or up.
pub fn headAngle(head: v.Quat) f32 {
    const f = v.rotate(head, .{ 0, 0, -1 });
    const up = v.rotate(head, .{ 0, 1, 0 });
    const flat = v.add(f, v.scale(up, -f[1]));
    return std.math.atan2(-flat[0], -flat[2]);
}

/// Dead zone taken out, rising from 0 at its edge.
fn pushed(value: f32, dead: f32) f32 {
    const past = @max(@abs(value) - dead, 0) / (1 - dead);
    return std.math.copysign(@min(past, 1), value);
}

/// Turns the world about the head, which stays where it is.
pub fn turn(g: *Game, head: v.Pose, angle: f32) void {
    if (g.seated != null) return seat.turn(g, angle);
    const before = v.compose(g.worldFromStage(), head).position;
    g.rig_yaw += angle;
    const around = v.rotate(v.yaw(g.rig_yaw), head.position);
    g.rig[0] = before[0] - around[0];
    g.rig[2] = before[2] - around[2];
}

/// Half of the fade that hides the turn, in seconds.
const fade_half = 0.05;

/// What is looked at now comes round to the player's real front, once the view is dark.
pub fn faceLook(g: *Game, head: v.Pose) void {
    g.modes.fade = .{ .angle = std.math.wrap(headAngle(head.rotation) - g.modes.front, std.math.pi) };
}

pub fn fade(g: *Game, head: v.Pose, dt: f32) void {
    const f = &(g.modes.fade orelse return);
    f.age += dt;
    if (!f.done and f.age >= fade_half) {
        f.done = true;
        turn(g, head, f.angle);
    }
    if (f.age >= 2 * fade_half) g.modes.fade = null;
}

pub fn brightness(g: *const Game) f32 {
    const f = g.modes.fade orelse return 1;
    return @min(@abs(f.age - fade_half) / fade_half, 1);
}

pub fn turning(g: *Game, head: v.Pose, dt: f32) void {
    const s = &g.foot;
    const x, const y = g.hands[input.right].now.stick;
    if (@abs(x) < 0.35) s.turned = false;
    if (modes.rotating(g) != null or (g.seated != null and g.machine.wired.contains(.right_x))) {
        s.turned = true;
        return;
    }
    // only the stronger axis counts
    if (@abs(x) <= @abs(y)) return;
    if (g.settings.snap_turn == 0) {
        const push = pushed(x, 0.2);
        turn(g, head, -push * @abs(push) * turn_speed * dt);
    } else if (!s.turned and @abs(x) > 0.7) {
        s.turned = true;
        turn(g, head, -std.math.sign(x) * g.settings.snap_turn);
    }
}

pub fn update(g: *Game, head: v.Pose, dt: f32) void {
    const s = &g.foot;
    turning(g, head, dt);
    const stick = g.hands[input.left].now.stick;
    const x = pushed(stick[0], 0.15);
    const y = pushed(stick[1], 0.12);
    const world = v.compose(g.worldFromStage(), head);
    // squared, so a light push creeps up to the work
    var way: v.Vec3 = .{ x, 0, -y };
    const push = @min(v.length(way), 1);
    way = v.scale(v.rotate(v.yaw(headAngle(world.rotation)), way), push * walk_speed);
    s.speed = push * push * walk_speed;
    walk.move(g, world.position, v.scale(way, dt), dt);

    s.travelled += s.speed * dt;
    if (s.travelled >= stride) {
        s.travelled -= stride;
        // a footstep: the sound thread's event belongs here
        g.pulse(input.left, 0.08, 0.008);
    }
}
