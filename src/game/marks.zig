//! Pencil dots, tape lengths and angles left on things. Their points are targets that aims and placed
//! parts snap to.
const std = @import("std");
const v = @import("vec.zig");
const model = @import("model.zig");
const ui = @import("ui.zig");
const menu = @import("menu.zig");
const draw_mod = @import("draw.zig");
const scene = @import("../render/scene.zig");
const input = @import("../input.zig");
const game_mod = @import("game.zig");
const Game = game_mod.Game;

pub const max_marks = 256;
/// How near the aim must come to take a mark's point.
pub const reach = 0.03;
const pixel = 0.0005;
const trailer = "MRKS";

/// One point is a pencil dot, two a tape, three an angle with its corner second.
pub const Mark = extern struct {
    count: u32 = 0,
    /// The part each point is on; 0 is the world.
    parts: [3]u32 = @splat(0),
    /// In the frame of its part.
    points: [3][3]f32 = @splat(@splat(0)),
};

/// The points of a tape or angle still being taken.
pub const Pending = Mark;

pub fn place(doc: *const model.Doc, m: Mark, i: usize) v.Vec3 {
    const id = m.parts[i];
    if (id == 0) return m.points[i];
    const at = doc.index(id) orelse return m.points[i];
    return v.apply(doc.parts.items[at].pose(), m.points[i]);
}

/// Every point a mark offers: its own, and the middle of each tape.
pub fn targets(doc: *const model.Doc, out: *[4 * max_marks]v.Vec3) []v.Vec3 {
    var n: usize = 0;
    for (doc.marks.items) |m| {
        for (0..m.count) |i| {
            out[n] = place(doc, m, i);
            n += 1;
        }
        if (m.count != 2) continue;
        out[n] = v.scale(v.add(place(doc, m, 0), place(doc, m, 1)), 0.5);
        n += 1;
    }
    return out[0..n];
}

pub fn near(points: []const v.Vec3, at: v.Vec3) ?v.Vec3 {
    var best: f32 = reach;
    var found: ?v.Vec3 = null;
    for (points) |p| {
        const d = v.distance(p, at);
        if (d >= best) continue;
        best = d;
        found = p;
    }
    return found;
}

/// Draws the aim onto a mark it nearly meets, so every tool works from the mark.
pub fn snapAim(g: *const Game, aim: *game_mod.Aim) void {
    if (aim.what != .part and aim.what != .ground) return;
    if (near(g.snapping.marks, aim.point)) |p| aim.point = p;
}

/// Call once a frame, before anything aims or places.
pub fn refresh(g: *Game) void {
    g.snapping.marks = targets(&g.doc, &g.targets);
}

fn put(g: *const Game, m: *Mark, id: u32, at: v.Vec3) void {
    const i = m.count;
    m.parts[i] = id;
    m.points[i] = if (id == 0) at else v.unapply(g.doc.parts.items[g.doc.index(id).?].pose(), at);
    m.count += 1;
}

/// The point aimed at; on a face it takes the middle when it is nearly there.
fn aimed(g: *const Game) ?struct { id: u32, at: v.Vec3 } {
    const aim = g.hands[input.right].aim;
    if (aim.what == .ground) return .{ .id = 0, .at = aim.point };
    if (aim.what != .part) return null;
    if (near(g.snapping.marks, aim.point)) |p| return .{ .id = aim.part, .at = p };
    const part = g.doc.parts.items[g.doc.index(aim.part) orelse return null];
    var local = v.unapply(part.pose(), aim.point);
    for (&local) |*x| {
        if (@abs(x.*) < 0.02) x.* = 0;
    }
    // the face aimed at stays where it was hit
    const normal = v.rotate(v.conj(part.rotation), aim.normal);
    const hit = v.unapply(part.pose(), aim.point);
    for (0..3) |i| if (@abs(normal[i]) > 0.9) {
        local[i] = hit[i];
    };
    return .{ .id = aim.part, .at = v.apply(part.pose(), local) };
}

pub fn pencil(g: *Game) !void {
    const hit = aimed(g) orelse return;
    var i: usize = 0;
    while (i < g.doc.marks.items.len) : (i += 1) {
        const m = g.doc.marks.items[i];
        for (0..m.count) |k| {
            if (v.distance(place(&g.doc, m, k), hit.at) > 0.012) continue;
            try g.remember();
            _ = g.doc.marks.orderedRemove(i);
            g.sound(.{ .kind = .scratch, .position = g.hands[1].aim.point });
            return g.say("Rubbed out", .{});
        }
    }
    var made: Mark = .{};
    put(g, &made, hit.id, hit.at);
    try keep(g, made);
    g.say("Marked", .{});
}

/// A pull of the tape or the angle tool.
pub fn measure(g: *Game, points: u32) !void {
    const hit = aimed(g) orelse return;
    const pending = &g.state.measure;
    put(g, pending, hit.id, hit.at);
    g.pulse(input.right, 0.4, 0.02);
    g.sound(.{ .kind = .click, .position = g.hands[1].aim.point });
    if (pending.count < points) return;
    const made = pending.*;
    pending.* = .{};
    try keep(g, made);
    var buffer: [32]u8 = undefined;
    g.say("{s}", .{reading(&g.doc, made, &buffer)});
}

fn keep(g: *Game, m: Mark) !void {
    if (g.doc.marks.items.len == max_marks) return g.say("No room for more marks", .{});
    try g.remember();
    try g.doc.marks.append(g.gpa, m);
    g.sound(.{ .kind = .scratch, .position = g.hands[1].aim.point });
    g.pulse(input.right, 0.5, 0.03);
}

pub fn angleAt(a: v.Vec3, corner: v.Vec3, b: v.Vec3) f32 {
    const x = v.normalize(v.sub(a, corner));
    const y = v.normalize(v.sub(b, corner));
    return std.math.radiansToDegrees(std.math.acos(std.math.clamp(v.dot(x, y), -1, 1)));
}

fn reading(doc: *const model.Doc, m: Mark, buffer: []u8) []const u8 {
    if (m.count == 3) return std.fmt.bufPrint(buffer, "{d:.1} deg", .{angleAt(place(doc, m, 0), place(doc, m, 1), place(doc, m, 2))}) catch "?";
    const length = v.distance(place(doc, m, 0), place(doc, m, 1));
    return std.fmt.bufPrint(buffer, "{d:.1} cm", .{length * 100}) catch "?";
}

/// A part is gone: its marks go with it.
pub fn forget(doc: *model.Doc, id: u32) void {
    var i: usize = 0;
    while (i < doc.marks.items.len) {
        const m = doc.marks.items[i];
        if (std.mem.indexOfScalar(u32, m.parts[0..m.count], id) != null) _ = doc.marks.orderedRemove(i) else i += 1;
    }
}

/// After `whole` became `pieces`, moves each of its points to the piece it lies on.
pub fn relay(doc: *model.Doc, whole: model.Part, pieces: []const u32) void {
    for (doc.marks.items) |*m| for (0..m.count) |i| {
        if (m.parts[i] != whole.id) continue;
        const at = v.apply(whole.pose(), m.points[i]);
        var best: f32 = std.math.inf(f32);
        for (pieces) |id| {
            const p = doc.parts.items[doc.index(id) orelse continue];
            const local = v.unapply(p.pose(), at);
            var out: f32 = 0;
            for (local, p.half()) |x, h| out = @max(out, @abs(x) - h);
            if (out >= best) continue;
            best = out;
            m.parts[i] = id;
        }
        m.points[i] = v.unapply(doc.parts.items[doc.index(m.parts[i]).?].pose(), at);
    };
}

/// Marks follow the rest of a save, so that a save without any is as before.
pub fn append(doc: *const model.Doc, gpa: std.mem.Allocator, out: *std.ArrayList(u8)) !void {
    if (doc.marks.items.len == 0) return;
    try out.appendSlice(gpa, std.mem.sliceAsBytes(doc.marks.items));
    const count: u32 = @intCast(doc.marks.items.len);
    try out.appendSlice(gpa, std.mem.asBytes(&count));
    try out.appendSlice(gpa, trailer);
}

/// Splits the marks off the end of a save; returns the rest and the marks' bytes.
pub fn split(bytes: []const u8) !struct { []const u8, []const u8 } {
    if (!std.mem.endsWith(u8, bytes, trailer)) return .{ bytes, &.{} };
    if (bytes.len < 8) return error.BadSave;
    const count = std.mem.readInt(u32, bytes[bytes.len - 8 ..][0..4], .little);
    if (count == 0 or count > max_marks or bytes.len - 8 < count * @sizeOf(Mark)) return error.BadSave;
    const at = bytes.len - 8 - count * @sizeOf(Mark);
    var i = at;
    while (i < bytes.len - 8) : (i += @sizeOf(Mark)) {
        var m: Mark = undefined;
        @memcpy(std.mem.asBytes(&m), bytes[i..][0..@sizeOf(Mark)]);
        if (m.count < 1 or m.count > 3) return error.BadSave;
        for (m.points) |p| for (p) |x| if (!std.math.isFinite(x)) return error.BadSave;
    }
    return .{ bytes[0..at], bytes[at .. bytes.len - 8] };
}

fn bar(g: *Game, a: v.Vec3, b: v.Vec3, look: scene.Material) void {
    g.view.bar(scene.mesh.cylinder, a, b, 0.004, look);
}

fn one(g: *Game, m: Mark, open: ?v.Vec3) void {
    const look = draw_mod.glow(.{ 1, 0.75, 0.1 }, 1.5);
    var points: [3]v.Vec3 = undefined;
    for (0..m.count) |i| {
        points[i] = place(&g.doc, m, i);
        g.view.at(scene.mesh.sphere, .{ .position = points[i] }, @splat(0.012), look);
    }
    var n: usize = m.count;
    if (open) |p| if (n > 0) {
        points[n] = p;
        n += 1;
    };
    for (1..@max(n, 1)) |i| bar(g, points[i - 1], points[i], look);
}

/// The dots and lines, and the taking of one still open.
pub fn draw(g: *Game) void {
    for (g.doc.marks.items) |m| one(g, m, null);
    if (g.state.measure.count > 0) one(g, g.state.measure, if (aimed(g)) |hit| hit.at else null);
}

fn label(g: *const Game, c: *ui.Canvas, at: v.Vec3, string: []const u8) void {
    const geometry: ui.Geometry = .{ .pose = menu.facing(v.add(at, .{ 0, 0.04, 0 }), g.head.position), .width = 200, .height = 56, .unit = pixel };
    geometry.begin(c);
    c.box(.{ .x = 0, .y = 0, .w = 200, .h = 56 }, 12, ui.glass);
    c.print(.{ .at = .{ 100, 28 }, .size = 34, .color = ui.ink, .string = "", .anchor = .center, .bold = true, .width = 190 }, "{s}", .{string});
}

/// A label on each tape and angle, the newest first as far as boards last.
pub fn render(g: *const Game, c: *ui.Canvas) void {
    var left: usize = 10;
    var i = g.doc.marks.items.len;
    var buffer: [32]u8 = undefined;
    while (i > 0 and left > 0) {
        i -= 1;
        const m = g.doc.marks.items[i];
        if (m.count < 2) continue;
        const at = if (m.count == 3) place(&g.doc, m, 1) else v.scale(v.add(place(&g.doc, m, 0), place(&g.doc, m, 1)), 0.5);
        label(g, c, at, reading(&g.doc, m, &buffer));
        left -= 1;
    }
    const open = g.state.measure;
    if (open.count != 1) return;
    const hit = aimed(g) orelse return;
    var made = open;
    put(g, &made, hit.id, hit.at);
    label(g, c, hit.at, reading(&g.doc, made, &buffer));
}
