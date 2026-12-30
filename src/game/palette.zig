//! The panel that floats on the left while the spray can or the decal gun is out: colours, nozzles and decals.
const std = @import("std");
const v = @import("vec.zig");
const ui = @import("ui.zig");
const catalog = @import("catalog.zig");
const paint = @import("paint.zig");
const spray = @import("spray.zig");
const tools = @import("tools.zig");
const menu = @import("menu.zig");
const ring = @import("ring.zig");
const panels = @import("panels.zig");
const input = @import("../input.zig");
const scene_types = @import("../render/scene.zig");
const Game = @import("game.zig").Game;
const Follow = @import("follow.zig").Follow;

pub const width = 680;
const chip_top = 80;
const chip_step = (width - 40) / catalog.paints.len;

pub const Action = union(enum) {
    color: u8,
    nozzle: u8,
    tool: tools.Tool,
    shape: u8,
    resize: f32,
    turn: f32,
};

pub const Button = struct { rect: ui.Rect, label: []const u8 = "", action: Action };

fn at(x: f32, y: f32, w: f32, h: f32, label: []const u8, action: Action) Button {
    return .{ .rect = .{ .x = x, .y = y, .w = w, .h = h }, .label = label, .action = action };
}

/// The paints, two rows tall, the first of which strips.
const chips = blk: {
    var out: []const Button = &.{};
    for (0..catalog.paints.len) |i| {
        out = out ++ [_]Button{at(20 + i * chip_step, chip_top, chip_step - 3, 72, "", .{ .color = i })};
    }
    break :blk out;
};

const spray_buttons = blk: {
    var out: []const Button = chips;
    for (spray.nozzles, 0..) |n, i| {
        out = out ++ [_]Button{at(130 + i * 178, 184, 168, 60, n.name, .{ .nozzle = i })};
    }
    break :blk out ++ [_]Button{
        at(130, 262, 250, 60, "Spray", .{ .tool = .spray }),
        at(392, 262, 250, 60, "Fill part", .{ .tool = .paint }),
    };
};

const characters = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ";
const shape_rows = (paint.shapes.len + 3) / 4;
const digits_top = 178 + shape_rows * 54;
const size_top = digits_top + 3 * 52 + 12;
const mode_top = size_top + 64;

const decal_buttons = blk: {
    @setEvalBranchQuota(10000);
    var out: []const Button = chips;
    for (paint.shapes, 0..) |name, i| {
        out = out ++ [_]Button{at(24 + (i % 4) * 159, 178 + (i / 4) * 54, 155, 50, name, .{ .shape = i })};
    }
    for (0..characters.len) |i| {
        const line: u32 = if (i < 10) 0 else 1 + (i - 10) / 13;
        const column: u32 = if (i < 10) i else (i - 10) % 13;
        out = out ++ [_]Button{at(24 + column * 49, digits_top + line * 52, 45, 48, characters[i..][0..1], .{ .shape = characters[i] })};
    }
    break :blk out ++ [_]Button{
        at(130, size_top, 90, 56, "-", .{ .resize = 0.8 }),
        at(230, size_top, 90, 56, "+", .{ .resize = 1.25 }),
        at(466, size_top, 90, 56, "<", .{ .turn = std.math.pi / 12.0 }),
        at(566, size_top, 90, 56, ">", .{ .turn = -std.math.pi / 12.0 }),
        at(130, mode_top, 250, 56, "Place", .{ .tool = .decal }),
        at(392, mode_top, 250, 56, "Peel", .{ .tool = .peel }),
    };
};

pub fn buttons(g: *const Game) []const Button {
    return if (ring.held(g) == .decals) decal_buttons else spray_buttons;
}

fn heightOf(g: *const Game) f32 {
    return if (ring.held(g) == .decals) mode_top + 120 else 400;
}

/// The colour the tool in hand works with; the fill mode may apply a material instead.
fn color(g: *const Game) ?u8 {
    if (g.tool == .paint) return if (g.state.painting) g.state.paint else null;
    return g.state.spray.color;
}

pub const Palette = struct {
    pose: v.Pose = .{},
    follow: Follow = .{},
    /// The pixel the ray is on.
    hover: ?[2]f32 = null,
    /// Shut by its X, until the tool is taken again.
    closed: bool = false,

    pub fn visible(g: *const Game) bool {
        const kind = ring.held(g) orelse return false;
        if (kind != .spray and kind != .decals) return false;
        if (g.seated != null or g.palette.closed) return false;
        return g.panels.spots.get(.palette).pose != null or (!g.menu.open and !g.browser.open);
    }

    /// Low on the left, floating with the body; it holds still while the ray is on it.
    pub fn place(p: *Palette, g: *const Game) void {
        const kind = ring.held(g);
        if (kind != .spray and kind != .decals) p.closed = false;
        if (!visible(g)) {
            p.follow.set = false;
            return;
        }
        if (p.hover == null or !p.follow.set or p.follow.turning or p.follow.walking or p.follow.rising) p.follow.update(g.stage_head, g.dt);
        p.pose = p.follow.pose(g.worldFromStage(), 0.55, 1.0, 0.35);
    }

    pub fn geometry(p: *const Palette, g: *const Game) ui.Geometry {
        return panels.apply(g, .palette, .{ .pose = p.pose, .width = width, .height = heightOf(g), .unit = 0.00083 });
    }

    /// Distance to the panel along a ray from the front; remembers the pixel.
    pub fn ray(p: *Palette, g: *const Game, origin: v.Vec3, direction: v.Vec3) ?f32 {
        p.hover = null;
        if (!visible(g)) return null;
        const hit = p.geometry(g).hit(origin, direction) orelse return null;
        p.hover = hit.at;
        return hit.distance;
    }

    pub fn hovered(p: *const Palette, g: *const Game) ?Button {
        const on = p.hover orelse return null;
        for (buttons(g)) |b| if (b.rect.has(on)) return b;
        return null;
    }

    /// The world point of the middle of a button.
    pub fn point(p: *const Palette, g: *const Game, action: Action) ?v.Vec3 {
        for (buttons(g)) |b| if (std.meta.eql(b.action, action)) return p.geometry(g).world(b.rect.centre(), 0);
        return null;
    }

    pub fn press(p: *Palette, g: *Game) void {
        const action = (p.hovered(g) orelse return).action;
        g.pressed = g.time;
        g.pulse(input.right, 0.3, 0.015);
        const s = &g.state.spray;
        switch (action) {
            .color => |c| if (g.tool == .paint) {
                g.state.paint = c;
                g.state.painting = true;
            } else {
                s.color = c;
            },
            .nozzle => |n| s.nozzle = n,
            .tool => |t| tools.select(g, t),
            .shape => |shape| {
                s.shape = shape;
                if (g.tool != .decal) tools.select(g, .decal);
            },
            .resize => |factor| {
                s.resize(factor);
                g.say("Decal {d:.0} cm", .{s.size * 200});
            },
            .turn => |by| s.turn += by,
        }
    }

    fn current(g: *const Game, action: Action) bool {
        return switch (action) {
            .color => |c| color(g) == c,
            .nozzle => |n| g.state.spray.nozzle == n,
            .tool => |t| g.tool == t,
            .shape => |shape| g.state.spray.shape == shape,
            .resize, .turn => false,
        };
    }

    pub fn render(p: *const Palette, g: *const Game, c: *ui.Canvas) void {
        const surface = p.geometry(g);
        surface.begin(c);
        panels.layer(g, .palette, c);
        ui.background(c, surface.width, surface.height);
        const decals = ring.held(g) == .decals;
        c.icon(.{ 44, 44 }, 40, if (decals) .decals else .spray, ui.accent);
        c.text(.{ .at = .{ 76, 44 }, .size = 36, .color = ui.ink, .string = if (decals) "Decal gun" else "Spray can", .bold = true });
        const chosen = color(g);
        const name = if (chosen) |n| (if (n == 0 and !decals) "Strip paint" else catalog.paints[n].name) else "Material";
        c.text(.{ .at = .{ width - ui.margin, 44 }, .size = 32, .color = ui.muted, .string = name, .anchor = .right });
        const over = p.hovered(g);
        const down = ui.pressing(g);
        for (buttons(g)) |b| {
            const hover = over != null and std.meta.eql(over.?.action, b.action);
            const picked = current(g, b.action);
            switch (b.action) {
                .color => |n| {
                    if (picked) c.box(b.rect.grown(5), 14, ui.accent) else if (hover) c.box(b.rect.grown(4), 13, ui.accent_soft);
                    c.box(b.rect, 9, if (n == 0) ui.white else ui.paintColor(n));
                    c.stroke(b.rect, 9, 2, ui.line);
                    if (n == 0) c.icon(b.rect.centre(), 30, .close, ui.danger);
                },
                else => ui.labelled(c, b.rect, b.label, 32, .{ .selected = picked, .hover = hover, .down = down }),
            }
        }
        const label = struct {
            fn at(canvas: *ui.Canvas, x: f32, y: f32, string: []const u8) void {
                canvas.text(.{ .at = .{ x, y }, .size = 32, .color = ui.muted, .string = string });
            }
        }.at;
        const hint = if (decals) "Wrist turns, right stick sizes" else if (g.tool == .paint) "Trigger coats the whole part" else "Hold the trigger to spray";
        if (decals) {
            label(c, 32, size_top + 28, "Size");
            label(c, 392, size_top + 28, "Turn");
            label(c, 32, mode_top + 28, "Mode");
        } else {
            label(c, 32, 214, "Jet");
            label(c, 32, 292, "Mode");
        }
        c.text(.{ .at = .{ width / 2, surface.height - 36 }, .size = 32, .color = ui.muted, .string = hint, .anchor = .center });
    }
};
