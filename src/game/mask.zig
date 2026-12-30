//! The welding mask on the forehead: a free hand grips it and pulls it down or pushes it up.
const std = @import("std");
const v = @import("vec.zig");
const hud = @import("hud.zig");
const modes = @import("modes.zig");
const draw_mod = @import("draw.zig");
const mesh = @import("../render/scene.zig").mesh;
const Game = @import("game.zig").Game;

/// How near the hand must be to take hold of the lowered one.
const near = 0.17;
/// Head space: where the hand finds it when up and when down.
const forehead: v.Vec3 = .{ 0, 0.1, -0.1 };
const visor: v.Vec3 = .{ 0, -0.02, -0.2 };

pub const State = struct {
    /// 0 up, 1 down.
    pull: f32 = 0,
    hand: ?usize = null,

    pub fn down(s: State) bool {
        return s.pull > 0.5;
    }
};

pub fn update(g: *Game) void {
    const s = &g.mask;
    if (s.hand) |i| {
        const h = &g.hands[i];
        if (h.tracked and h.grip_down) {
            h.grip_was = true;
            const at = v.unapply(g.head, h.grip.position);
            s.pull = std.math.clamp((forehead[1] - at[1]) / (forehead[1] - visor[1]), 0, 1);
            return;
        }
        s.hand = null;
        s.pull = if (s.down()) 1 else 0;
        g.sound(.{ .kind = .visor, .position = g.head.position, .strength = 0.6, .pitch = if (s.down()) 0.8 else 1.1 });
        g.pulse(i, 0.5, 0.03);
        return;
    }
    s.hand = if (s.down()) inFront(g) else if (g.tool == .weld) modes.forehead(g) else null;
    if (s.hand) |i| g.pulse(i, 0.4, 0.02);
}

/// A free hand that grips the lowered mask. Takes the press.
fn inFront(g: *Game) ?usize {
    for (&g.hands, 0..) |*h, i| {
        if (!h.gripPressed() or h.mode != .empty or v.distance(h.grip.position, v.apply(g.head, visor)) > near) continue;
        h.grip_was = true;
        return i;
    }
    return null;
}

pub fn draw(g: *Game) void {
    const s = g.mask;
    const welding = g.tool == .weld;
    if (welding) light(g);
    if (s.pull <= 0 and !welding) return;
    const shell: @import("../render/scene.zig").Material = .{ .color = .{ 0.02, 0.02, 0.025, 1 }, .roughness = 0.9 };
    // swings from above the eyes to in front of them
    const y = 0.22 * (1 - s.pull);
    const frame = struct {
        fn part(game: *Game, at: v.Vec3, size: v.Vec3, look: @import("../render/scene.zig").Material) void {
            game.view.at(mesh.box, .{ .position = v.apply(game.head, at), .rotation = game.head.rotation }, size, look);
        }
    };
    // its lower edge, which is all that shows while it is up
    frame.part(g, .{ 0, y - 0.085, -0.13 }, .{ 0.3, 0.012, 0.004 }, shell);
    if (s.pull <= 0.05) return;
    var glass = shell;
    glass.color = .{ 0.005, 0.02, 0.01, 0.75 };
    frame.part(g, .{ 0, y, -0.13 }, .{ 0.3, 0.158, 0.001 }, glass);
    frame.part(g, .{ 0, y + 0.19, -0.13 }, .{ 1, 0.23, 0.002 }, shell);
    frame.part(g, .{ 0, y - 0.19, -0.13 }, .{ 1, 0.23, 0.002 }, shell);
    for ([_]f32{ -0.325, 0.325 }) |x| frame.part(g, .{ x, y, -0.13 }, .{ 0.35, 0.17, 0.002 }, shell);
}

/// The lamp on the welder's handle: red while the mask is up.
fn light(g: *Game) void {
    if (hud.shown(g) != .welder) return;
    const pose = hud.toolPose(g, .welder);
    const color: [3]f32 = if (g.mask.down()) .{ 0.1, 1, 0.2 } else .{ 1, 0.04, 0.02 };
    g.view.at(mesh.sphere, .{ .position = v.apply(pose, .{ 0, 0.07, -0.11 }) }, @splat(0.014), draw_mod.glow(color, 5));
}
