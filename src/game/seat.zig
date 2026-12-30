//! Sitting in a seat: the view rides along and the controllers drive what the seat is part of.
const std = @import("std");
const input = @import("../input.zig");
const v = @import("vec.zig");
const Game = @import("game.zig").Game;
const model = @import("model.zig");
const walk = @import("walk.zig");
const rideview = @import("rideview.zig");
const drive = @import("drive.zig");

pub const Seated = struct {
    part: u32,
    /// Where the head was in tracking space when the player sat down or recentred.
    head: v.Vec3,
    /// Turn of the tracking space against the seat.
    turn: f32,
    /// Last well-defined heading of the seat, held across an exact 180-degree inversion.
    last_heading: f32 = 0,
    frame: v.Pose = .{},
    /// The eye with the bob of a walking machine taken out.
    eye: ?v.Vec3 = null,
    /// Backing up with the brake trigger, until it is let go.
    reversing: bool = false,
};

/// What the driver asks for; all zero when nobody is seated.
pub const Controls = struct {
    throttle: f32 = 0,
    brake: f32 = 0,
    /// Left stick right and up, right stick right and up.
    axes: [4]f32 = @splat(0),
    /// Right grip less left grip.
    grips: f32 = 0,
};

pub const eye: v.Vec3 = .{ 0, 0.5, 0.05 };

pub fn heading(q: v.Quat) f32 {
    return headingFrom(q, 0);
}

/// Turn about the vertical, continuous through pitch flips and rolls.
pub fn headingFrom(q: v.Quat, fallback: f32) f32 {
    if (q[1] * q[1] + q[3] * q[3] < 1e-6) return fallback;
    return std.math.wrap(2 * std.math.atan2(q[1], q[3]), std.math.pi);
}

pub fn sit(g: *Game, id: u32) !void {
    g.dropAll();
    g.state.pick = null;
    if (g.frozen) g.setFrozen(false);
    g.ride.eyes = null;
    const part_heading = if (g.doc.part(id)) |p| heading(p.rotation) else 0;
    g.seated = .{ .part = id, .head = g.stage_head.position, .turn = -heading(g.stage_head.rotation), .last_heading = part_heading };
    g.machine.seat = 0;
    follow(g, 0);
    if (g.walkers.find(g.sim.bodyOf(&g.doc, id)) != null) {
        g.say("Stick walks, triggers grab, A leaves", .{});
    } else g.say("A leaves, left stick drives", .{});
    for (0..2) |hand| g.pulse(hand, 0.5, 0.08);
}

pub fn recentre(g: *Game) void {
    const s = &(g.seated orelse return);
    s.head = g.stage_head.position;
    s.turn = -heading(g.stage_head.rotation);
    follow(g, 0);
}

/// Turns the view about the head, wherever that is by now.
pub fn turn(g: *Game, angle: f32) void {
    const s = &(g.seated orelse return);
    const now = g.stage_head.position;
    s.head = v.sub(now, v.rotate(v.yaw(-angle), v.sub(now, s.head)));
    s.turn += angle;
    follow(g, 0);
}

/// Stands the player beside the seat.
pub fn leave(g: *Game) void {
    const s = g.seated orelse return;
    g.seated = null;
    g.controls = .{};
    g.foot = .{};
    const part = g.doc.part(s.part) orelse return;
    const stand = beside(g, part.*);
    g.rig_yaw = heading(s.frame.rotation);
    const offset = v.rotate(v.yaw(g.rig_yaw), g.stage_head.position);
    g.rig = .{ stand[0] - offset[0], 0, stand[2] - offset[2] };
    g.feet = walk.floorAt(g, stand[0], stand[2], part.position[1] + 0.2);
}

/// A free spot next to the seat: left, right, behind, then in front.
fn beside(g: *const Game, part: model.Part) v.Vec3 {
    var spots: [4]v.Vec3 = undefined;
    for (&spots, [_]v.Vec3{ .{ -1, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 0, 1 }, .{ 0, 0, -1 } }) |*spot, way| {
        var side = v.rotate(part.rotation, way);
        side[1] = 0;
        spot.* = v.add(part.position, v.scale(v.normalize(side), 1.3));
    }
    for (spots) |spot| {
        const floor = walk.floorAt(g, spot[0], spot[2], part.position[1] + 0.2);
        if (walk.blocked(g, spot[0], spot[2], floor) == null) return spot;
    }
    return spots[0];
}

/// Moves the view with the seat.
pub fn follow(g: *Game, dt: f32) void {
    const s = &(g.seated orelse return);
    const part = g.doc.part(s.part) orelse return leave(g);
    if (g.ride.third) return rideview.follow(g, s, part.*, dt);
    s.last_heading = headingFrom(part.rotation, s.last_heading);
    const rotation = v.yaw(s.last_heading + s.turn);
    var at = v.apply(part.pose(), eye);
    if (g.walkers.find(g.sim.bodyOf(&g.doc, s.part)) != null) {
        var smooth = s.eye orelse at;
        // up and down is what makes a walking cockpit sickening, so it lags most
        for (0..3) |i| {
            const tau: f32 = if (i == 1) 0.3 else 0.12;
            smooth[i] += (at[i] - smooth[i]) * (1 - @exp(-dt / tau));
        }
        if (v.distance(smooth, at) > 0.5) smooth = at;
        s.eye = smooth;
        at = smooth;
    } else s.eye = null;
    s.frame = .{ .position = v.sub(at, v.rotate(rotation, s.head)), .rotation = rotation };
}

pub fn read(g: *Game) void {
    const l = g.hands[input.left].now;
    const r = g.hands[input.right].now;
    const dead = struct {
        fn zone(x: f32) f32 {
            return if (@abs(x) < 0.12) 0 else (x - std.math.copysign(@as(f32, 0.12), x)) / 0.88;
        }
    }.zone;
    drive.current(g, g.seated.?.part) catch {};
    const m = &g.machine;
    const y = dead(l.stick[1]);
    const pulled = if (g.menu.open and g.hands[input.right].aim.what == .menu) 0 else r.trigger;
    g.controls = .{
        .throttle = if (m.stick_drives) @max(y, 0) else pulled,
        .brake = if (m.stick_drives) @max(-y, 0) else l.trigger,
        .axes = .{ dead(l.stick[0]), dead(l.stick[1]), dead(r.stick[0]), dead(r.stick[1]) },
        .grips = (if (g.hands[input.right].lever == null) r.squeeze else 0) - (if (g.hands[input.left].lever == null) l.squeeze else 0),
    };
    rideview.pullCamera(g);
}

test "seat heading stays continuous through a full pitch flip and a full roll" {
    for ([_]f32{ 0, 0.7, -1.9, 2.8 }) |yaw| {
        for ([_]v.Vec3{ .{ 1, 0, 0 }, .{ 0, 0, 1 } }) |axis| {
            var last = yaw;
            var deg: usize = 0;
            while (deg <= 360) : (deg += 5) {
                const angle = std.math.degreesToRadians(@as(f32, @floatFromInt(deg)));
                const q = v.mul(v.yaw(yaw), v.axisAngle(axis, angle));
                const h = headingFrom(q, last);
                const diff = @abs(std.math.wrap(h - last, std.math.pi));
                try std.testing.expect(diff < 0.05);
                last = h;
            }
        }
    }
}
