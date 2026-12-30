//! The player's hands and forearms, and the two hip holsters below the head.
const std = @import("std");
const v = @import("vec.zig");
const input = @import("../input.zig");
const ring = @import("ring.zig");
const hud = @import("hud.zig");
const grips = @import("grips.zig");
const scene_types = @import("../render/scene.zig");
const figure = @import("figure.zig");
const Game = @import("game.zig").Game;
const mesh = scene_types.mesh;

/// How close a hand has to be to a holster.
pub const reach = 0.14;
const upper_arm = 0.29;
const forearm = 0.26;
/// How far the hips are below standing eyes.
const hips_down = 0.73;
/// The hips turn only when the head looks further off than this.
const neck_turn = std.math.degreesToRadians(40.0);

pub const Body = struct {
    yaw: f32 = 0,
    pelvis: v.Vec3 = .{ 0, 0, 0 },
    holsters: [2]?ring.Kind = .{ null, null },
    /// Which holster each hand is in.
    over: [2]?usize = .{ null, null },
    /// Smoothed anatomical hand poses for left and right hands.
    poses: [2]figure.HandPose = .{ figure.relaxed, figure.relaxed },
    /// Skinned vertex buffers for left and right hands (updated in place each frame).
    verts: [2][figure.vertex_count]scene_types.Vertex = undefined,
};

fn forward(yaw: f32) v.Vec3 {
    return v.rotate(v.yaw(yaw), .{ 0, 0, -1 });
}

fn sideways(yaw: f32) v.Vec3 {
    return v.rotate(v.yaw(yaw), .{ 1, 0, 0 });
}

fn angleOf(q: v.Quat) f32 {
    const f = v.rotate(q, .{ 0, 0, -1 });
    const flat = v.add(f, v.scale(v.rotate(q, .{ 0, 1, 0 }), -f[1]));
    return std.math.atan2(-flat[0], -flat[2]);
}

pub fn holsterAt(b: *const Body, side: usize) v.Vec3 {
    const out: f32 = if (side == input.left) -0.2 else 0.2;
    return v.add(b.pelvis, v.add(v.scale(sideways(b.yaw), out), v.add(v.scale(forward(b.yaw), 0.04), .{ 0, 0.03, 0 })));
}

/// The elbow or knee of a limb from `root` to `end`, bent towards `pole`; too short a limb stretches.
pub fn joint(root: v.Vec3, end: v.Vec3, first: f32, second: f32, pole: v.Vec3) v.Vec3 {
    const span = v.sub(end, root);
    const far = v.length(span);
    if (far < 1e-4) return v.add(root, v.scale(v.normalize(pole), first));
    const way = v.scale(span, 1 / far);
    if (far >= first + second) return v.add(root, v.scale(way, far * first / (first + second)));
    const d = @max(far, @abs(first - second) + 1e-3);
    const along = (first * first - second * second + d * d) / (2 * d);
    const out = @sqrt(@max(first * first - along * along, 0));
    const bend = v.normalize(v.sub(pole, v.scale(way, v.dot(pole, way))));
    return v.add(root, v.add(v.scale(way, along), v.scale(bend, out)));
}

pub fn update(g: *Game, dt: f32) void {
    const b = &g.body;
    const off = std.math.wrap(angleOf(g.head.rotation) - b.yaw, std.math.pi);
    const walking = g.foot.speed != 0;
    if (walking or @abs(off) > neck_turn) {
        const aim = if (walking) off else off - std.math.copysign(@as(f32, neck_turn), off);
        b.yaw += aim * (1 - @exp(-dt / 0.15));
    }
    const base = g.feet + g.rig[1];
    const under = v.sub(g.head.position, v.scale(forward(b.yaw), 0.2));
    b.pelvis = .{ under[0], base + @max(g.head.position[1] - base - hips_down, 0.2), under[2] };
    holsters(g);
}

/// Hand to hip with the grip: holsters the tool, draws one into an empty hand, or swaps them.
fn holsters(g: *Game) void {
    const b = &g.body;
    // a tool taken from the ring leaves its holster
    if (ring.held(g)) |k| for (&b.holsters) |*slot| {
        if (slot.* == k) slot.* = null;
    };
    for (&g.hands, 0..) |*h, i| {
        const was = b.over[i];
        b.over[i] = null;
        if (!h.tracked or h.hold != null or g.seated != null or g.ring.open) continue;
        for (0..2) |side| if (v.distance(h.grip.position, holsterAt(b, side)) < reach) {
            b.over[i] = side;
        };
        const side = b.over[i] orelse continue;
        if (was != side) g.pulse(i, 0.3, 0.012);
        if (!h.gripPressed()) continue;
        h.grip_was = true;
        const current = ring.held(g);
        const stored = b.holsters[side];
        if (current == null and stored == null) continue;
        ring.take(g, stored);
        b.holsters[side] = current;
        g.pulse(i, 0.6, 0.04);
    }
}

fn soft(color: [3]f32) scene_types.Material {
    return .{ .color = .{ color[0], color[1], color[2], 1 }, .roughness = 0.85 };
}

const skin = soft(.{ 0.6, 0.29, 0.16 });
const dark = soft(.{ 0.02, 0.012, 0.01 });
/// Wristbands tell left from right, and tests/vr/run.sh looks for them.
const bands = [2]scene_types.Material{ soft(.{ 0.02, 0.18, 0.6 }), soft(.{ 0.7, 0.16, 0.01 }) };

fn put(g: *Game, shape: scene_types.Shape, pose: v.Pose, size: v.Vec3, look: scene_types.Material) void {
    g.view.shapes.ensureUnusedCapacity(g.view.gpa, 1) catch return;
    g.view.shapes.appendAssumeCapacity(shape);
    g.view.at(scene_types.custom(g.view.shapes.items.len - 1), pose, size, look);
}

/// A limb shape from `a` to `b`, twist-aligned so its local +X stays close to `ref_x`.
fn stretchAligned(g: *Game, shape: scene_types.Shape, a: v.Vec3, b: v.Vec3, ref_x: v.Vec3, wide: f32, look: scene_types.Material) void {
    const way = v.sub(b, a);
    const length = v.length(way);
    if (length < 1e-4) return;
    const y_ax = v.scale(way, 1 / length);
    const base_rot = v.fromTo(.{ 0, 1, 0 }, y_ax);
    const cur_x = v.rotate(base_rot, .{ 1, 0, 0 });
    const proj = v.sub(ref_x, v.scale(y_ax, v.dot(ref_x, y_ax)));
    const rot = if (v.length(proj) > 1e-4) blk: {
        const want_x = v.normalize(proj);
        const c = std.math.clamp(v.dot(cur_x, want_x), -1, 1);
        const s = v.dot(y_ax, v.cross(cur_x, want_x));
        break :blk v.unit(v.mul(v.axisAngle(y_ax, std.math.atan2(s, c)), base_rot));
    } else base_rot;
    put(g, shape, .{ .position = v.scale(v.add(a, b), 0.5), .rotation = rot }, .{ wide, length, wide }, look);
}

fn part(a: v.Vec3, b: v.Vec3, share: f32) v.Vec3 {
    return v.add(a, v.scale(v.sub(b, a), share));
}

/// Natural orientation of an empty hand in OpenXR grip space (wrist back toward +Z, thumb up).
pub const empty_grip = v.axisAngle(.{ 1, 0, 0 }, 64.0 * std.math.pi / 180.0);

fn targetPose(g: *const Game, side: usize, tool: ?ring.Kind) figure.HandPose {
    const h = g.hands[side];
    if (tool) |kind| {
        const gr = grips.of(kind);
        return figure.solveGrip(side, gr.pose, gr.collider, h.now.trigger);
    }
    if (h.hold != null or h.lever != null) return figure.gripPose(0.022, null);
    if (h.aim.what == .menu) return figure.point_pose;
    const squeeze = std.math.clamp(@max(h.now.squeeze, h.now.trigger * 0.5), 0, 1);
    return figure.HandPose.lerp(figure.relaxed, figure.gripPose(0.020, h.now.trigger), squeeze);
}

/// Estimates shoulder position with clavicle protraction/elevation toward the reaching hand,
/// and solves 2-bone arm IK whose elbow swivel follows the hand's natural forearm axis + gravity bias.
fn solveArm(
    head_pos: v.Vec3,
    torso_yaw: f32,
    left_side: bool,
    wrist: v.Vec3,
    hand_rot: v.Quat,
) struct { shoulder: v.Vec3, elbow: v.Vec3 } {
    const out: f32 = if (left_side) -1 else 1;
    const fwd = forward(torso_yaw);
    const aside = v.scale(sideways(torso_yaw), out);
    // Base glenohumeral joint below and behind head
    const base_shoulder = v.add(head_pos, v.add(v.scale(aside, 0.185), v.add(v.scale(fwd, -0.07), .{ 0, -0.24, 0 })));
    // Subtle clavicle protraction / elevation when reaching forward, high, or far
    const reach_vec = v.sub(wrist, base_shoulder);
    const reach_len = v.length(reach_vec);
    const reach_dir = if (reach_len > 1e-4) v.scale(reach_vec, 1 / reach_len) else fwd;
    const stretch_t = std.math.clamp((reach_len - 0.35) / 0.25, 0.0, 1.0);
    const elev_t = std.math.clamp(reach_dir[1], 0.0, 1.0);
    const shoulder = v.add(
        base_shoulder,
        v.add(v.scale(reach_dir, 0.045 * stretch_t), .{ 0, 0.035 * elev_t, 0 }),
    );

    // Hand-driven elbow hint: forearm naturally extends from wrist along +Y with ~12 deg resting dorsiflexion (Taylor & Schwarz Fig. 11)
    const hand_forearm_local: v.Vec3 = v.normalize(.{ if (left_side) 0.20 else -0.20, 0.98, 0.0 });
    const hand_forearm = v.rotate(hand_rot, hand_forearm_local);
    const elbow_hint = v.add(wrist, v.scale(hand_forearm, forearm));
    const from_hand = v.normalize(v.sub(elbow_hint, shoulder));

    // Anatomical gravity + outward bias keeps the elbow outside the ribcage and prevents flipping overhead
    const natural_pole = v.normalize(v.add(v.scale(aside, 0.55), v.add(v.scale(fwd, -0.35), .{ 0, -0.85, 0 })));
    const blended_pole = v.add(v.scale(from_hand, 0.72), v.scale(natural_pole, 0.28));

    var elbow = joint(shoulder, wrist, upper_arm, forearm, blended_pole);
    // Prevent elbow from tucking inside the torso midline
    const side_proj = v.dot(v.sub(elbow, shoulder), aside);
    if (side_proj < -0.04) {
        const push_pole = v.add(blended_pole, v.scale(aside, 0.6));
        elbow = joint(shoulder, wrist, upper_arm, forearm, push_pole);
    }
    return .{ .shoulder = shoulder, .elbow = elbow };
}

pub fn draw(g: *Game) void {
    const b = &g.body;
    const facing = v.yaw(b.yaw);
    const look = angleOf(g.head.rotation);
    // Estimate upper-body torso yaw from hips/head blended gently toward the head look
    const torso_yaw = b.yaw + std.math.wrap(look - b.yaw, std.math.pi) * 0.45;
    const from = g.view.draws.items.len;
    const blend = if (g.dt > 0) 1.0 - @exp(-g.dt / 0.045) else 1.0;
    for (&g.hands, 0..) |*h, i| {
        if (!h.tracked) continue;
        const left_side = i == input.left;
        // the hand stays on the handle, also while a surface pushes the tool back
        const tool = if (i == input.right) hud.shown(g) else null;
        const at = if (tool) |kind| v.compose(hud.toolPose(g, kind), grips.of(kind).pose) else v.compose(h.grip, .{ .rotation = empty_grip });
        const wrist_local: v.Vec3 = .{ if (left_side) -figure.wrist_pos[0] else figure.wrist_pos[0], figure.wrist_pos[1], figure.wrist_pos[2] };
        const wrist = v.apply(at, wrist_local);
        const arm = solveArm(g.head.position, torso_yaw, left_side, wrist, at.rotation);
        const arm_dir = v.normalize(v.sub(arm.elbow, wrist));
        const end = v.add(wrist, v.scale(arm_dir, forearm));
        // Forearm starts right at the wrist pivot (slight 6mm overlap into carpal joint) and follows elbow->wrist
        const wrist_cap = v.sub(wrist, v.scale(arm_dir, 0.006));
        const forearm_dir_local = v.normalize(v.rotate(v.conj(at.rotation), arm_dir));
        const dorsal_x = v.rotate(at.rotation, .{ 1, 0, 0 });

        const want = targetPose(g, i, tool);
        b.poses[i] = figure.HandPose.lerp(b.poses[i], want, blend);
        figure.skin(i, b.poses[i], forearm_dir_local, &b.verts[i]);
        put(g, .{
            .key = @as(u64, 0xF16) << 32 | (100 + i),
            .vertices = &b.verts[i],
            .indices = figure.indicesOf(i),
            .dynamic = true,
        }, at, .{ 1, 1, 1 }, skin);

        stretchAligned(g, figure.forearm, end, wrist_cap, dorsal_x, 1, skin);
        stretchAligned(g, figure.band, part(wrist, end, 0.16), part(wrist, end, 0.02), dorsal_x, 1, bands[i]);
    }
    // they cast no shadow, as there is no body to cast the rest
    for (g.view.draws.items[from..]) |*d| d.layer = .hand;
    if (g.seated != null) return;
    for (0..2) |i| {
        const at = holsterAt(b, i);
        const lit = b.over[0] == i or b.over[1] == i;
        // an empty holster shows only under a hand
        if (lit or b.holsters[i] != null) g.view.at(mesh.torus, .{ .position = at }, @splat(0.1), if (lit) bands[i] else dark);
        if (b.holsters[i]) |kind| {
            const down = v.mul(facing, v.axisAngle(.{ 1, 0, 0 }, -std.math.pi / 2.0));
            hud.toolModel(g, kind, .{ .position = at, .rotation = down }, 0.8, false);
        }
    }
}
