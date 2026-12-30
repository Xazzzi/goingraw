//! Shows one object larger or smaller to work on, while the world keeps its real size. A hand that
//! reaches into the shown object is mapped back to real size, so tools need no code of their own.
const std = @import("std");
const v = @import("vec.zig");
const model = @import("model.zig");
const input = @import("../input.zig");
const game_mod = @import("game.zig");
const Game = game_mod.Game;
const HandState = game_mod.HandState;

const smallest = 0.25;
const largest = 8.0;
/// How close to real size a scale sticks to it, as a ratio.
const stick = 1.12;

pub const View = struct {
    pivot: v.Vec3,
    factor: f32,

    pub fn shown(z: View, p: v.Vec3) v.Vec3 {
        return v.add(z.pivot, v.scale(v.sub(p, z.pivot), z.factor));
    }
    pub fn real(z: View, p: v.Vec3) v.Vec3 {
        return v.add(z.pivot, v.scale(v.sub(p, z.pivot), 1 / z.factor));
    }
};

pub const State = struct {
    /// A part of the scaled object; 0 is none.
    focus: u32 = 0,
    view: View = .{ .pivot = .{ 0, 0, 0 }, .factor = 1 },
    /// The assemblies of the object.
    members: std.StaticBitSet(model.max_parts) = .empty,
    gesture: ?struct { span: f32, factor: f32 } = null,
    /// The part last pointed at, which a gesture takes.
    last: u32 = 0,
    mapped: [2]bool = @splat(false),
    /// Where the hands really are while they are mapped.
    hands: [2]struct { grip: v.Pose, aim: v.Pose } = undefined,
};

pub fn has(g: *const Game, id: u32) bool {
    if (g.zoom.focus == 0) return false;
    const i = g.doc.index(id) orelse return false;
    return i < g.sim.states.items.len and g.zoom.members.isSet(g.sim.states.items[i].assembly);
}

/// The view that part `id` is drawn in.
pub fn of(g: *const Game, id: u32) ?View {
    return if (has(g, id)) g.zoom.view else null;
}

pub fn reset(g: *Game) void {
    g.zoom.focus = 0;
    g.zoom.view.factor = 1;
    g.zoom.gesture = null;
}

fn refresh(g: *Game) !void {
    const z = &g.zoom;
    if (z.focus == 0) return;
    if (!g.frozen or g.seated != null or g.doc.index(z.focus) == null) return reset(g);
    try g.group(z.focus);
    z.members = .empty;
    for (g.ids.items) |id| z.members.set(g.sim.states.items[g.doc.index(id).?].assembly);
}

fn map(g: *Game, i: usize) void {
    const h = &g.hands[i];
    g.zoom.hands[i] = .{ .grip = h.grip, .aim = h.aim_pose };
    h.grip.position = g.zoom.view.real(h.grip.position);
    h.aim_pose.position = g.zoom.view.real(h.aim_pose.position);
}

fn unmap(g: *Game, i: usize) void {
    const h = &g.hands[i];
    h.grip = g.zoom.hands[i].grip;
    h.aim_pose = g.zoom.hands[i].aim;
}

fn onObject(g: *const Game, h: *const HandState) bool {
    return switch (h.aim.what) {
        .part => has(g, h.aim.part),
        .joint => if (g.doc.joint_index.get(h.aim.joint)) |i| has(g, g.doc.joints.items[i].b) else false,
        .handle => true,
        else => if (g.touched(h.*)) |id| has(g, id) else false,
    };
}

/// Points the hand at the object as it is shown, else at the world as it is.
pub fn aim(g: *Game, h: *HandState, i: usize) !void {
    const z = &g.zoom;
    if (i == 0) try refresh(g);
    // what a hand has begun it ends in the same view
    const busy = h.hold != null or h.trigger_down;
    if (z.focus == 0) z.mapped[i] = false;
    if (z.focus == 0 or !h.tracked or (busy and !z.mapped[i])) return g.aimWorld(h, i);
    if (busy) {
        map(g, i);
        return g.aimWorld(h, i);
    }
    z.mapped[i] = false;
    g.aimWorld(h, i);
    if (h.aim.what == .menu) return;
    map(g, i);
    g.aimWorld(h, i);
    if (onObject(g, h)) {
        z.mapped[i] = true;
        return;
    }
    unmap(g, i);
    g.aimWorld(h, i);
    // the object is not where it really is, so it cannot be pointed at there
    if (onObject(g, h)) h.aim = .{};
}

/// Both grips on empty air: pulling the hands apart or together scales the object last pointed at.
pub fn gesture(g: *Game) !void {
    const z = &g.zoom;
    const r = &g.hands[input.right];
    if (r.aim.what == .part) z.last = r.aim.part;
    const a = &g.hands[0];
    const b = &g.hands[1];
    const gripping = a.grip_down and b.grip_down and a.hold == null and b.hold == null;
    const span = v.distance(
        if (z.mapped[0]) z.hands[0].grip.position else a.grip.position,
        if (z.mapped[1]) z.hands[1].grip.position else b.grip.position,
    );
    const now = z.gesture orelse {
        if (!gripping or !(a.gripPressed() or b.gripPressed()) or !g.frozen or g.seated != null or g.ring.open) return;
        for ([_]*HandState{ a, b }) |h| if (h.aim.what == .part or h.aim.what == .joint or g.touched(h.*) != null) return;
        if (g.doc.index(z.last) == null or span < 0.05) return;
        if (!has(g, z.last)) try take(g, z.last);
        z.gesture = .{ .span = span, .factor = z.view.factor };
        return;
    };
    if (!gripping) {
        z.gesture = null;
        if (z.view.factor == 1) reset(g);
        return;
    }
    var factor = std.math.clamp(now.factor * span / now.span, smallest, largest);
    if (factor < stick and factor > 1.0 / stick) factor = 1;
    if (factor == 1 and z.view.factor != 1) for (0..2) |hand| g.pulse(hand, 0.5, 0.03);
    z.view.factor = factor;
    g.say("Shown at {d}%", .{@round(factor * 100)});
}

/// Takes the object of `id`, standing on the same spot at any scale.
fn take(g: *Game, id: u32) !void {
    const z = &g.zoom;
    reset(g);
    z.focus = id;
    try refresh(g);
    var low: v.Vec3 = @splat(std.math.inf(f32));
    var high: v.Vec3 = @splat(-std.math.inf(f32));
    for (g.doc.parts.items) |p| {
        if (!has(g, p.id)) continue;
        const e = v.extents(p.rotation, p.half());
        for (0..3) |k| {
            low[k] = @min(low[k], p.position[k] - e[k]);
            high[k] = @max(high[k], p.position[k] + e[k]);
        }
    }
    z.view.pivot = .{ (low[0] + high[0]) / 2, low[1], (low[2] + high[2]) / 2 };
}

/// Puts mapped hands back where they are, for drawing.
pub fn end(g: *Game) !void {
    const z = &g.zoom;
    for (0..2) |i| {
        if (!z.mapped[i] or z.focus == 0) continue;
        const h = &g.hands[i];
        unmap(g, i);
        h.aim.point = z.view.shown(h.aim.point);
        h.aim.distance *= z.view.factor;
    }
    try refresh(g);
}
