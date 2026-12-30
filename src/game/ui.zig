//! What the panels share: their place in the world, the ray on them and the glass look.
const std = @import("std");
const v = @import("vec.zig");
const catalog = @import("catalog.zig");
const Game = @import("game.zig").Game;
const scene_types = @import("../render/scene.zig");

pub const Canvas = scene_types.ui.Canvas;
pub const Color = scene_types.ui.Color;
pub const Rect = scene_types.ui.Rect;
pub const Icon = scene_types.ui.Icon;

/// Metres per pixel of a panel, unless it says otherwise.
pub const unit = 0.0005;
pub const margin = 24;
pub const gap = 8;
const corner = 24;
pub const round = 14;

pub const accent: Color = .{ 0.96, 0.60, 0.07, 1 };
pub const accent_down: Color = .{ 0.80, 0.46, 0.02, 1 };
pub const accent_soft: Color = .{ 1.0, 0.82, 0.48, 0.96 };
pub const glass: Color = .{ 0.93, 0.945, 0.965, 0.72 };
pub const tile: Color = .{ 1, 1, 1, 0.3 };
pub const line: Color = .{ 0.55, 0.60, 0.68, 0.45 };
pub const ink: Color = .{ 0.13, 0.16, 0.21, 1 };
pub const muted: Color = .{ 0.16, 0.19, 0.25, 1 };
pub const white: Color = .{ 1, 1, 1, 1 };
pub const danger: Color = .{ 0.82, 0.16, 0.12, 1 };

pub const Geometry = struct {
    pose: v.Pose,
    width: f32,
    height: f32,
    unit: f32 = unit,

    pub fn begin(p: Geometry, c: *Canvas) void {
        c.begin(v.matrix(p.pose, .{ p.width * p.unit / 2, p.height * p.unit / 2, 1 }), p.width, p.height);
    }

    /// Where a pixel is in the world, `out` metres in front of the panel.
    pub fn world(p: Geometry, at: [2]f32, out: f32) v.Vec3 {
        return v.apply(p.pose, p.local(at, out));
    }
    pub fn local(p: Geometry, at: [2]f32, out: f32) v.Vec3 {
        return .{ (at[0] - p.width / 2) * p.unit, (p.height / 2 - at[1]) * p.unit, out };
    }

    pub const Hit = struct { distance: f32, at: [2]f32 };

    /// Where a ray from the front meets the panel.
    pub fn hit(p: Geometry, origin: v.Vec3, direction: v.Vec3) ?Hit {
        const normal = v.rotate(p.pose.rotation, .{ 0, 0, 1 });
        const towards = v.dot(direction, normal);
        if (towards > -1e-3) return null;
        const t = v.dot(v.sub(p.pose.position, origin), normal) / towards;
        if (t < 0) return null;
        const on = v.unapply(p.pose, v.add(origin, v.scale(direction, t)));
        const at: [2]f32 = .{ on[0] / p.unit + p.width / 2, p.height / 2 - on[1] / p.unit };
        if (at[0] < 0 or at[0] >= p.width or at[1] < 0 or at[1] >= p.height) return null;
        return .{ .distance = t, .at = at };
    }
};

/// A rounded pane of glass with a soft shadow and a mark of the accent colour.
pub fn background(c: *Canvas, width: f32, height: f32) void {
    const whole: Rect = .{ .x = 0, .y = 0, .w = width, .h = height };
    c.add(.{ .shadow = .{ .rect = whole.grown(2), .radius = corner, .blur = 14, .color = .{ 0.02, 0.04, 0.08, 0.28 } } });
    c.box(whole, corner, glass);
    c.stroke(whole, corner, 2, .{ 1, 1, 1, 0.9 });
    c.box(.{ .x = width / 2 - 48, .y = 6, .w = 96, .h = 5 }, 3, accent);
}

pub const State = struct { selected: bool = false, hover: bool = false, down: bool = false, danger: bool = false };

/// The face of a button; returns the colour for what is on it.
pub fn button(c: *Canvas, rect: Rect, state: State) Color {
    const down = state.down and state.hover;
    const face = if (down) rect.grown(-3) else if (state.hover) rect.grown(2) else rect;
    const strong = if (state.danger) danger else if (down) accent_down else accent;
    if (state.hover) c.add(.{ .shadow = .{ .rect = face, .radius = round, .blur = 8, .color = .{ 0.9, 0.55, 0.05, 0.45 } } });
    const fill = if (down or state.selected or state.danger) strong else if (state.hover) accent_soft else tile;
    c.box(face, round, fill);
    if (!state.selected and !down) c.stroke(face, round, 2, if (state.hover) accent else line);
    return if (down or state.selected or state.danger) white else ink;
}

/// A button with one line of text in its middle.
pub fn labelled(c: *Canvas, rect: Rect, label: []const u8, size: f32, state: State) void {
    const color = button(c, rect, state);
    c.text(.{ .at = rect.centre(), .size = size, .color = color, .string = label, .anchor = .center, .bold = state.selected, .width = rect.w - 6 });
}

/// Whether the right trigger is squeezed or a panel was just pressed, for buttons to show it.
pub fn pressing(g: *const Game) bool {
    return g.hands[1].now.trigger > 0.3 or (g.pressed >= 0 and g.time - g.pressed < 0.15);
}

/// A paint of the catalog as the panels draw it.
pub fn paintColor(index: u8) Color {
    var out: Color = .{ 0, 0, 0, 1 };
    for (catalog.paints[index].color[0..3], out[0..3]) |linear, *c| {
        c.* = if (linear <= 0.0031308) linear * 12.92 else 1.055 * std.math.pow(f32, linear, 1.0 / 2.4) - 0.055;
    }
    return out;
}
