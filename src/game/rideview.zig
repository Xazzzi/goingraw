//! Seeing the machine from outside while riding it, and placing that camera.
const std = @import("std");
const v = @import("vec.zig");
const input = @import("../input.zig");
const terrain = @import("../terrain.zig");
const model = @import("model.zig");
const seat_mod = @import("seat.zig");
const scene_types = @import("../render/scene.zig");
const Game = @import("game.zig").Game;
const mesh = scene_types.mesh;

/// Camera from the driver's eyes, in a level frame facing as the seat does: right, up, back.
pub const default_offset: v.Vec3 = .{ 0, 0.9, 3 };
const nearest = 1.2;
const farthest = 8;
/// Camera metres per metre the hands pull.
const pull = 3;
const marker_reach = 0.15;

pub const State = struct {
    third: bool = false,
    /// Smoothed eyes and facing that the camera follows; null snaps to the seat.
    eyes: ?v.Vec3 = null,
    yaw: f32 = 0,
    /// Middle of both gripping hands in tracking space.
    pulled_from: ?v.Vec3 = null,
    /// The seat whose camera is shown to the wrench.
    seat: u32 = 0,
    /// Distance along the right ray while the camera is dragged.
    drag: ?f32 = null,
};

pub fn clamp(offset: v.Vec3) v.Vec3 {
    var out = offset;
    out[1] = std.math.clamp(out[1], -0.3, 5);
    const far = v.length(out);
    if (far > farthest) return v.scale(out, farthest / far);
    if (far < nearest) return if (far > 1e-3) v.scale(out, nearest / far) else .{ 0, 0, nearest };
    return out;
}

pub fn offsetOf(g: *const Game, seat: u32) v.Vec3 {
    for (g.doc.cameras.items) |c| if (c.seat == seat) return clamp(c.offset);
    return default_offset;
}

fn setOffset(g: *Game, seat: u32, offset: v.Vec3) !void {
    const value = clamp(offset);
    for (g.doc.cameras.items) |*c| if (c.seat == seat) {
        c.offset = value;
        return;
    };
    try g.doc.cameras.append(g.gpa, .{ .seat = seat, .offset = value });
}

pub fn toggle(g: *Game) void {
    g.ride.third = !g.ride.third;
    g.ride.eyes = null;
    seat_mod.recentre(g);
    if (g.ride.third) g.say("View from outside: hold both grips to move it", .{}) else g.say("View from the seat", .{});
}

/// Puts the tracking space so that the head is at the camera; level, and lagging a little.
pub fn follow(g: *Game, s: *seat_mod.Seated, part: model.Part, dt: f32) void {
    const r = &g.ride;
    const eyes = v.apply(part.pose(), seat_mod.eye);
    const facing = seat_mod.heading(part.rotation);
    var smooth = r.eyes orelse blk: {
        r.yaw = facing;
        break :blk eyes;
    };
    for (0..3) |i| {
        const tau: f32 = if (i == 1) 0.3 else 0.08;
        smooth[i] += (eyes[i] - smooth[i]) * (1 - @exp(-dt / tau));
    }
    if (v.distance(smooth, eyes) > 3) smooth = eyes;
    r.eyes = smooth;
    r.yaw += std.math.wrap(facing - r.yaw, std.math.pi) * (1 - @exp(-dt / 0.3));
    var at = v.add(smooth, v.rotate(v.yaw(r.yaw), offsetOf(g, s.part)));
    at[1] = @max(at[1], terrain.height(at[0], at[2]) + 0.4);
    const rotation = v.yaw(r.yaw + s.turn);
    s.frame = .{ .position = v.sub(at, v.rotate(rotation, s.head)), .rotation = rotation };
}

/// Seen from outside, both grips together take hold of the world and pull the camera around.
pub fn pullCamera(g: *Game) void {
    const r = &g.ride;
    const s = g.seated orelse return;
    const l = g.hands[input.left].now;
    const right = g.hands[input.right].now;
    if (!r.third or l.squeeze < 0.6 or right.squeeze < 0.6) {
        r.pulled_from = null;
        return;
    }
    g.controls.grips = 0;
    const mid = v.scale(v.add(l.grip.position, right.grip.position), 0.5);
    if (r.pulled_from) |was| {
        const moved = v.rotate(v.yaw(s.turn), v.sub(mid, was));
        setOffset(g, s.part, v.sub(offsetOf(g, s.part), v.scale(moved, pull))) catch {};
    }
    r.pulled_from = mid;
}

fn wrenchOut(g: *const Game) bool {
    return g.seated == null and (g.tool == .big_bolt or g.tool == .tune or g.tool == .bind);
}

fn marker(g: *const Game, part: model.Part) v.Vec3 {
    const facing = v.yaw(seat_mod.heading(part.rotation));
    return v.add(v.apply(part.pose(), seat_mod.eye), v.rotate(facing, offsetOf(g, part.id)));
}

/// On foot with the wrench: the last seat aimed at shows its camera, which the grip drags.
pub fn place(g: *Game) void {
    const r = &g.ride;
    if (!wrenchOut(g)) {
        r.drag = null;
        return;
    }
    const h = &g.hands[input.right];
    if (h.aim.what == .part and r.drag == null) {
        if (g.doc.part(h.aim.part)) |p| if (p.kind == .seat) {
            r.seat = p.id;
        };
    }
    const part = g.doc.part(r.seat) orelse return;
    const at = marker(g, part.*);
    const way = v.rotate(h.aim_pose.rotation, .{ 0, 0, -1 });
    if (r.drag) |distance| {
        if (!h.grip_down) {
            r.drag = null;
            return;
        }
        h.grip_was = true;
        const to = v.add(h.aim_pose.position, v.scale(way, distance));
        const facing = v.yaw(seat_mod.heading(part.rotation));
        setOffset(g, part.id, v.rotate(v.conj(facing), v.sub(to, v.apply(part.pose(), seat_mod.eye)))) catch {};
    } else if (h.gripPressed() and h.hold == null) {
        const along = @max(v.dot(v.sub(at, h.aim_pose.position), way), 0);
        const near = v.distance(at, h.grip.position) < marker_reach;
        if (!near and v.distance(at, v.add(h.aim_pose.position, v.scale(way, along))) > marker_reach) return;
        r.drag = v.distance(at, h.aim_pose.position);
        h.grip_was = true;
        g.pulse(input.right, 0.4, 0.03);
    }
}

pub fn draw(g: *Game) void {
    if (!wrenchOut(g)) return;
    const part = g.doc.part(g.ride.seat) orelse return;
    const at = marker(g, part.*);
    const pose: v.Pose = .{ .position = at, .rotation = v.yaw(seat_mod.heading(part.rotation)) };
    const dark: scene_types.Material = .{ .color = .{ 0.05, 0.05, 0.06, 1 }, .roughness = 0.4 };
    const lit: scene_types.Material = .{ .color = .{ 0.1, 0.8, 0.4, 1 }, .roughness = 0.4, .emissive = 1 };
    g.view.at(mesh.beveled_box, pose, .{ 0.16, 0.11, 0.1 }, dark);
    g.view.at(mesh.sphere, .{ .position = v.apply(pose, .{ 0, 0, -0.06 }) }, @splat(0.07), lit);
    g.view.bar(mesh.cylinder, at, v.apply(part.pose(), seat_mod.eye), 0.006, lit);
}
