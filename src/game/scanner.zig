//! The handheld scanner: a thermal or stress picture of what it is pointed at, and nothing else.
const std = @import("std");
const v = @import("vec.zig");
const model = @import("model.zig");
const catalog = @import("catalog.zig");
const heat = @import("heat.zig");
const zoom = @import("zoom.zig");
const Game = @import("game.zig").Game;

/// How far it sees, and the cosine of half its field.
const range = 8.0;
const field = 0.9;

pub const Mode = enum { stress, heat };

/// 0 to 1 of what a part shows in the scanner's mode.
fn reading(g: *const Game, index: usize) f32 {
    const p = g.doc.parts.items[index];
    return switch (g.scan) {
        .stress => std.math.clamp(g.stress.load[index], 0, 1),
        .heat => std.math.clamp((heat.temperature(g, p.id) - heat.air) / (heat.seized - heat.air), 0, 1),
    };
}

/// False colour for a part in view, null otherwise.
pub fn tint(g: *const Game, index: usize) ?[3]f32 {
    if (g.tool != .scan or g.seated != null) return null;
    const h = g.hands[1];
    const p = g.doc.parts.items[index];
    const at = if (zoom.of(g, p.id)) |z| z.shown(p.position) else p.position;
    const to = v.sub(at, h.aim_pose.position);
    const distance = v.length(to);
    const forward = v.rotate(h.aim_pose.rotation, .{ 0, 0, -1 });
    if (distance > range or v.dot(to, forward) < field * distance) return null;
    // dark blue, purple, orange, yellow-white
    const stops = [4][3]f32{ .{ 0.01, 0.01, 0.2 }, .{ 0.35, 0, 0.45 }, .{ 0.95, 0.25, 0 }, .{ 1, 0.95, 0.6 } };
    const x = reading(g, index) * 3;
    const i: usize = @min(@as(usize, @intFromFloat(x)), 2);
    var out: [3]f32 = undefined;
    for (&out, stops[i], stops[i + 1]) |*c, a, b| c.* = a + (b - a) * (x - @as(f32, @floatFromInt(i)));
    return out;
}

pub fn status(g: *const Game, id: u32, buffer: []u8) ?[]const u8 {
    const i = g.doc.index(id) orelse return null;
    const name = catalog.info(g.doc.parts.items[i].kind).name;
    return (switch (g.scan) {
        .stress => std.fmt.bufPrint(buffer, "{s}: {d:.0}% of its strength", .{ name, 100 * g.stress.load[i] }),
        .heat => std.fmt.bufPrint(buffer, "{s}: {d:.0} C", .{ name, heat.temperature(g, id) }),
    }) catch null;
}

/// The trigger swaps the picture.
pub fn update(g: *Game) void {
    if (!g.hands[1].triggerPressed()) return;
    g.scan = if (g.scan == .stress) .heat else .stress;
    g.say("Scanner: {t}", .{g.scan});
    g.sound(.{ .kind = .beep, .position = g.hands[1].grip.position });
}
