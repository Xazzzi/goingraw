//! The spray can and the decal gun: what their triggers do, and the mist.
const std = @import("std");
const hud = @import("hud.zig");
const v = @import("vec.zig");
const catalog = @import("catalog.zig");
const model = @import("model.zig");
const paint = @import("paint.zig");
const draw_mod = @import("draw.zig");
const scene_types = @import("../render/scene.zig");
const input = @import("../input.zig");
const game_mod = @import("game.zig");
const Game = game_mod.Game;
const HandState = game_mod.HandState;

const range = 3.0;
const tick = 1.0 / 30.0;
/// Coverage of 15 per texel that the middle of a dab adds each tick.
const flow = 5.0;
const smallest = 0.02;
const largest = 0.75;

pub const Nozzle = struct { name: []const u8, spread: f32 };
/// The radius of the dab per metre to the surface.
pub const nozzles = [_]Nozzle{
    .{ .name = "Fine", .spread = 0.025 },
    .{ .name = "Medium", .spread = 0.07 },
    .{ .name = "Wide", .spread = 0.15 },
};

pub const State = struct {
    color: u8 = 1,
    nozzle: u8 = 1,
    /// The decal to stick: a value of `paint.shapes`, or a character.
    shape: u8 = 0,
    size: f32 = 0.12,
    /// Turned on top of what the wrist says.
    turn: f32 = 0,
    /// What the trigger would stick on, shown faintly.
    mark: ?paint.Decal = null,
    /// Where the mist flies.
    target: ?v.Vec3 = null,
    /// Whether this pull of the trigger can be undone already.
    stroke: bool = false,
    last: f32 = 0,

    pub fn cancel(s: *State) void {
        s.mark = null;
        s.target = null;
        s.stroke = false;
    }

    pub fn resize(s: *State, factor: f32) void {
        s.size = std.math.clamp(s.size * factor, smallest, largest);
    }
};

fn aimed(g: *Game, h: *const HandState) ?*model.Part {
    if (!h.tracked or h.hold != null or h.aim.what != .part) return null;
    return g.doc.part(h.aim.part);
}

pub fn spray(g: *Game, h: *HandState) !void {
    const s = &g.state.spray;
    s.target = null;
    if (!h.trigger_down) {
        s.stroke = false;
        return;
    }
    if (!h.tracked or h.hold != null or h.aim.what == .menu) return;
    const way = v.rotate(h.aim_pose.rotation, .{ 0, 0, -1 });
    const hit = h.aim.what == .part and h.aim.distance < range;
    s.target = if (hit) h.aim.point else v.add(h.aim_pose.position, v.scale(way, 0.6));
    g.pulse(input.right, 0.12, 0.02);
    const p = aimed(g, h) orelse return;
    if (!hit or g.time - s.last < tick) return;
    s.last = g.time;
    if (!s.stroke) {
        try g.remember();
        s.stroke = true;
    }
    const back = v.conj(p.rotation);
    const radius = std.math.clamp(0.008 + h.aim.distance * nozzles[s.nozzle].spread, 0.012, 0.3);
    _ = paint.spray(g.gpa, &g.doc.layers, p.*, v.unapply(p.pose(), h.aim.point), v.rotate(back, h.aim.normal), v.rotate(back, way), radius, s.color, flow) catch |err| {
        if (err != error.NoRoom) return err;
        g.say("No room for more paint", .{});
    };
}

/// The decal that would go where the ray is, upright as the wrist holds it.
fn placed(g: *Game, h: *const HandState, p: model.Part) paint.Decal {
    const s = g.state.spray;
    const back = v.conj(p.rotation);
    const face = paint.faceOf(v.rotate(back, h.aim.normal));
    const at = paint.onFace(face, v.unapply(p.pose(), h.aim.point));
    const b = paint.basis(face);
    var up = v.rotate(back, v.rotate(h.aim_pose.rotation, .{ 0, 1, 0 }));
    // held flat over the face, the way the gun points is up
    if (std.math.hypot(v.dot(up, b.right), v.dot(up, b.up)) < 0.3) up = v.rotate(back, v.rotate(h.aim_pose.rotation, .{ 0, 0, -1 }));
    var angle = std.math.atan2(-v.dot(up, b.right), v.dot(up, b.up));
    if (g.snapping.angle > 0) angle = v.round(angle, g.snapping.angle);
    return .{ .part = p.id, .shape = s.shape, .face = face, .color = if (s.color == 0) 7 else s.color, .u = at[0], .v = at[1], .angle = angle + s.turn, .size = s.size };
}

pub fn decal(g: *Game, h: *HandState) !void {
    const s = &g.state.spray;
    s.mark = null;
    const p = aimed(g, h) orelse return;
    {
        const y = h.now.stick[1];
        if (@abs(y) > 0.3 and @abs(h.now.stick[0]) < 0.5) s.resize(@exp(y * g.dt * 1.5));
    }
    s.mark = placed(g, h, p.*);
    if (!h.triggerPressed()) return;
    try g.remember();
    g.doc.layers.stick(g.gpa, s.mark.?) catch |err| {
        if (err != error.NoRoom) return err;
        g.gpa.free(g.undos.pop().?);
        return g.say("No room for more decals", .{});
    };
    g.pulse(input.right, 0.7, 0.05);
    g.sound(.{ .kind = .decal, .position = h.aim.point });
}

pub fn peel(g: *Game, h: *HandState) !void {
    if (!h.triggerPressed()) return;
    const p = aimed(g, h) orelse return;
    const back = v.conj(p.rotation);
    const face = paint.faceOf(v.rotate(back, h.aim.normal));
    try g.remember();
    if (!g.doc.layers.peel(p.id, face, v.unapply(p.pose(), h.aim.point))) {
        g.gpa.free(g.undos.pop().?);
        return g.say("No decal there", .{});
    }
    g.pulse(input.right, 0.5, 0.04);
    g.sound(.{ .kind = .decal, .position = h.aim.point, .pitch = 1.3 });
    g.say("Peeled off", .{});
}

/// Whether the right stick sizes a decal, and so must not raise the view.
pub fn sizing(g: *const Game) bool {
    return g.tool == .decal and g.state.spray.mark != null;
}

/// Droplets from the nozzle to where they land.
pub fn draw(g: *Game) void {
    if (g.tool != .spray) return;
    const target = g.state.spray.target orelse return;
    const nozzle = v.apply(hud.toolPose(g, .spray), hud.tipOf(.spray));
    const way = v.sub(target, nozzle);
    const length = v.length(way);
    const side = v.normalize(v.cross(way, .{ 0.3, 1, 0.1 }));
    const other = v.normalize(v.cross(way, side));
    const color = g.state.spray.color;
    const c: [3]f32 = if (color == 0) .{ 0.5, 0.55, 0.6 } else catalog.paints[color].color;
    const spread = 0.008 + length * nozzles[g.state.spray.nozzle].spread;
    for (0..36) |i| {
        const k: f32 = @floatFromInt(i);
        const t = @mod(k * 0.137 + g.time * 5, 1.0);
        const angle = k * 2.4 + g.time * 3;
        const off = spread * t * (0.25 + 0.75 * @mod(k * 0.31, 1.0));
        const at = v.add(v.add(nozzle, v.scale(way, t)), v.add(v.scale(side, @cos(angle) * off), v.scale(other, @sin(angle) * off)));
        g.view.at(scene_types.mesh.sphere, .{ .position = at }, @splat(0.004 + 0.006 * t), draw_mod.glow(c, 0.5));
    }
}
