//! What the angle grinder and the drill do to parts, and what follows the pieces; cut.zig has them at work.
const std = @import("std");
const v = @import("vec.zig");
const catalog = @import("catalog.zig");
const model = @import("model.zig");
const solid = @import("solid.zig");
const welds = @import("welds.zig");
const fasten = @import("fasten.zig");
const paint = @import("paint.zig");
const marks = @import("marks.zig");
const tools = @import("tools.zig");
const draw_mod = @import("draw.zig");
const scene_types = @import("../render/scene.zig");
const input = @import("../input.zig");
const game_mod = @import("game.zig");
const Game = game_mod.Game;
const HandState = game_mod.HandState;
const mesh = scene_types.mesh;

/// How far a piece that nothing holds is set off, so that the cut shows.
const kerf = 0.006;

pub const Bit = struct { name: []const u8, diameter: f32 };
/// 42 mm takes a rod, 105 mm a pipe.
pub const bits = [_]Bit{
    .{ .name = "12 mm", .diameter = 0.012 },
    .{ .name = "25 mm", .diameter = 0.025 },
    .{ .name = "42 mm", .diameter = 0.042 },
    .{ .name = "60 mm", .diameter = 0.06 },
    .{ .name = "105 mm", .diameter = 0.105 },
};

/// A plane in the part's frame.
pub const Cut = struct { part: u32, normal: v.Vec3, offset: f32, valid: bool };
pub const Bore = struct { part: u32, axis: u32, side: f32, center: v.Vec3, radius: f32, valid: bool };

/// What the grinder would take off: the weld from `part` to `other`, or its nail when `other` is 0.
pub const Grind = struct { part: u32, other: u32, at: v.Vec3, seam: [4]v.Vec3 = undefined, bead: ?u32 = null };

/// The aim snaps to a seam or nail this near, and holds on to it a little further, so it does not flicker.
const snap_in = 0.04;
const snap_out = 0.06;

/// A chamfer along an edge; `drag` while the trigger is down.
pub const Bevel = struct {
    part: u32,
    edge: solid.Edge,
    width: f32,
    valid: bool,
    drag: ?struct { at: f32, from: f32 } = null,
};

/// The widths a bevel snaps to while "Grid" is on, in metres.
const widths = [_]f32{ 0.001, 0.002, 0.003, 0.005, 0.008, 0.01, 0.015, 0.02, 0.025, 0.03, 0.04, 0.05, 0.075, 0.1 };

const spark_color = [3]f32{ 1, 0.5, 0.08 };

const Puff = struct { at: v.Vec3 = .{ 0, 0, 0 }, color: [3]f32 = .{ 0, 0, 0 }, start: f32 = -10, glow: f32 = 0.6 };

pub const Puffs = struct {
    all: [4]Puff = @splat(.{}),
    next: usize = 0,
    /// The live line at the hand: lengths, or why it will not work.
    text: [48]u8 = undefined,
    len: usize = 0,

    pub fn add(p: *Puffs, puff: Puff) void {
        p.all[p.next] = puff;
        p.next = (p.next + 1) % p.all.len;
    }
};

pub fn note(g: *const Game) []const u8 {
    return if (g.tool == .cut or g.tool == .bevel or g.tool == .drill) g.puffs.text[0..g.puffs.len] else "";
}

pub fn tell(g: *Game, comptime format: []const u8, arguments: anytype) void {
    const text = std.fmt.bufPrint(&g.puffs.text, format, arguments) catch g.puffs.text[0..];
    g.puffs.len = text.len;
}

pub fn reason(err: solid.Error) []const u8 {
    return switch (err) {
        error.Misses => "The cut misses the part",
        error.TooThin => "A piece would be too thin",
        error.CrossesHole => "The cut would cross a hole",
        error.TooManyCuts => "Too many slanted cuts",
        error.Slanted => "Rods and pipes cut square only",
        error.NearEdge => "Too near an edge for this bit",
        error.Overlaps => "It would run into another hole",
        error.TooManyHoles => "No more holes in this part",
        error.NotBox => "Only box-like parts can be bevelled",
        error.TooWide => "No room for a bevel here",
        error.NearHole => "The bevel would reach a hole",
        error.TooManyBevels => "No more bevels on this part",
    };
}

fn largest(a: v.Vec3) usize {
    var out: usize = 0;
    for (1..3) |i| {
        if (@abs(a[i]) > @abs(a[out])) out = i;
    }
    return out;
}

fn aimed(g: *Game, h: *const HandState) ?model.Part {
    if (!h.tracked or h.hold != null or h.aim.what != .part) return null;
    return (g.doc.part(h.aim.part) orelse return null).*;
}

/// The grinder's bevel mode: chamfers the edge the aim is on.
pub fn beveller(g: *Game, h: *HandState) !void {
    const edged = g.state.bevel;
    g.state.bevel = null;
    g.puffs.len = 0;
    if (edged) |b| if (b.drag != null) return widen(g, h, b);
    const p = aimed(g, h) orelse return;
    if (solid.drillable(p.kind)) {
        const same = if (edged) |b| if (b.part == p.id) b.edge else null else null;
        const normal = v.rotate(v.conj(p.rotation), h.aim.normal);
        if (solid.edgeAt(p, v.unapply(p.pose(), h.aim.point), normal, same)) |edge| return hover(g, h, p, edge);
        return tell(g, "Aim at an edge", .{});
    }
    tell(g, "{s}: cannot be bevelled", .{catalog.info(p.kind).name});
    if (h.triggerPressed()) g.say("{s}", .{note(g)});
}

/// The widest bevel up to `wanted` that the edge takes, or why it takes none.
fn fit(p: model.Part, edge: solid.Edge, wanted: f32) solid.Error!f32 {
    var why: solid.Error = error.TooWide;
    if (solid.bevel(p, edge, wanted)) |_| return wanted else |err| why = err;
    var i = widths.len;
    while (i > 0) {
        i -= 1;
        if (widths[i] >= wanted) continue;
        if (solid.bevel(p, edge, widths[i])) |_| return widths[i] else |err| why = err;
    }
    return why;
}

fn offer(g: *Game, p: model.Part, edge: solid.Edge, wanted: f32) Bevel {
    if (fit(p, edge, wanted)) |width| {
        tell(g, "Bevel {d:.0} mm x {d:.0} deg{s}", .{ width * 1000, edge.slope(), if (width < wanted) ", widest" else "" });
        return .{ .part = p.id, .edge = edge, .width = width, .valid = true };
    } else |err| {
        tell(g, "{s}", .{reason(err)});
        return .{ .part = p.id, .edge = edge, .width = wanted, .valid = false };
    }
}

/// How far from the edge the aim is on the face it started on.
fn aside(p: model.Part, edge: solid.Edge, h: *const HandState) ?f32 {
    const from = v.unapply(p.pose(), h.aim_pose.position);
    const ray = v.rotate(v.conj(p.rotation), v.rotate(h.aim_pose.rotation, .{ 0, 0, -1 }));
    const facing = v.dot(ray, edge.normals[0]);
    if (@abs(facing) < 0.02) return null;
    const t = v.dot(v.sub(edge.a, from), edge.normals[0]) / facing;
    if (t < 0) return null;
    const off = v.sub(v.add(from, v.scale(ray, t)), edge.a);
    const along = v.normalize(v.sub(edge.b, edge.a));
    return v.length(v.sub(off, v.scale(along, v.dot(off, along))));
}

fn hover(g: *Game, h: *HandState, p: model.Part, edge: solid.Edge) void {
    var b = offer(g, p, edge, g.state.bevel_width);
    if (h.triggerPressed()) {
        if (b.valid) b.drag = .{ .at = aside(p, edge, h) orelse 0, .from = b.width } else g.say("{s}", .{note(g)});
    }
    g.state.bevel = b;
}

/// While the trigger is down, moving the aim away from the edge widens the bevel; letting go grinds it.
fn widen(g: *Game, h: *HandState, held: Bevel) !void {
    const p = (g.doc.part(held.part) orelse return).*;
    if (!h.tracked) return;
    const drag = held.drag.?;
    var wanted = held.width;
    if (aside(p, held.edge, h)) |now| {
        wanted = @max(drag.from + now - drag.at, widths[0]);
        if (g.snapping.grid > 0) {
            var best = widths[0];
            for (widths) |w| {
                if (@abs(w - wanted) < @abs(best - wanted)) best = w;
            }
            wanted = best;
        } else wanted = v.round(wanted, 0.001);
    }
    var b = offer(g, p, held.edge, wanted);
    b.drag = drag;
    if (h.trigger_down) {
        if (b.width != held.width) g.pulse(input.right, 0.2, 0.01);
        g.state.bevel = b;
        return;
    }
    if (!b.valid) return g.say("{s}", .{note(g)});
    try bevel(g, b.part, b.edge, b.width);
}

/// Chamfers an edge; the shaving goes as sparks or dust.
pub fn bevel(g: *Game, id: u32, edge: solid.Edge, width: f32) !void {
    const whole = (g.doc.part(id) orelse return).*;
    var made = solid.bevel(whole, edge, width) catch |err| return g.say("{s}", .{reason(err)});
    try g.remember();
    made.version +%= 1;
    g.doc.part(id).?.* = made;
    g.state.bevel_width = width;
    try g.sync();
    g.wakeAll();
    const metal = switch (whole.material) {
        .steel, .aluminium, .lead => true,
        else => false,
    };
    const color = if (metal) spark_color else draw_mod.lookOf(whole).color[0..3].*;
    for ([_]f32{ 0.2, 0.5, 0.8 }) |share| {
        const at = v.apply(whole.pose(), v.add(edge.a, v.scale(v.sub(edge.b, edge.a), share)));
        g.puffs.add(.{ .at = at, .color = color, .start = g.time, .glow = if (metal) 6 else 0.6 });
    }
    g.pulse(input.right, 0.9, 0.08);
    g.sound(.{ .kind = .cut, .surface = .of(whole.material), .position = whole.position, .strength = 0.7 });
    g.say("Bevelled {d:.0} mm: {d:.2} kg", .{ width * 1000, made.mass() });
}

/// Splits a part; welds, joints, wires and pipes go to the piece they are on.
pub fn cut(g: *Game, id: u32, normal: v.Vec3, offset: f32) !void {
    const whole = (g.doc.part(id) orelse return).*;
    const made = solid.split(whole, normal, offset) catch |err| return g.say("{s}", .{reason(err)});
    if (g.doc.parts.items.len >= model.max_parts) return error.TooManyParts;
    try g.remember();
    g.dropAll();
    var lifted: paint.Lifted = .{};
    defer lifted.deinit(g.gpa);
    try paint.lift(g.gpa, &g.doc.layers, whole, &lifted);
    // the larger piece keeps the id
    const big: usize = if (made.pieces[0].mass() >= made.pieces[1].mass()) 0 else 1;
    var first = made.pieces[big];
    first.version +%= 1;
    var carried = try welds.lift(&g.doc, g.gpa, id);
    defer carried.deinit(g.gpa);
    var fastened = try fasten.lift(&g.doc, g.gpa, id);
    defer fastened.deinit(g.gpa);
    g.doc.part(id).?.* = first;
    const new_id = try g.doc.addPart(g.gpa, made.pieces[1 - big]);
    const second = g.doc.part(new_id).?.*;
    first = g.doc.part(id).?.*;
    try paint.lay(g.gpa, &g.doc.layers, &lifted, &.{ first, second });
    marks.relay(&g.doc, whole, &.{ id, new_id });

    var i: usize = 0;
    var count = g.doc.welds.items.len;
    while (i < count) {
        const w = g.doc.welds.items[i];
        const other_id = if (w.a == id) w.b else if (w.b == id) w.a else {
            i += 1;
            continue;
        };
        const other = g.doc.part(other_id) orelse {
            i += 1;
            continue;
        };
        const on_first = solid.touches(first, other.*, 0.03);
        const on_second = solid.touches(second, other.*, 0.03);
        const nearer_second = solid.outside(second, v.unapply(second.pose(), other.position)) < solid.outside(first, v.unapply(first.pose(), other.position));
        if (on_second or (!on_first and nearer_second)) {
            try g.doc.weld(g.gpa, new_id, other_id);
            if (!on_first) {
                _ = g.doc.welds.orderedRemove(i);
                count -= 1;
                continue;
            }
        }
        i += 1;
    }
    for (g.doc.joints.items) |*j| {
        for ([2]*u32{ &j.a, &j.b }, [2]*v.Vec3{ &j.anchor_a, &j.anchor_b }) |end, anchor| {
            if (end.* != id) continue;
            const world = v.apply(whole.pose(), anchor.*);
            const to_first = v.unapply(first.pose(), world);
            const to_second = v.unapply(second.pose(), world);
            if (solid.outside(second, to_second) < solid.outside(first, to_first)) {
                end.* = new_id;
                anchor.* = to_second;
            } else anchor.* = to_first;
        }
    }
    try welds.drop(&g.doc, g.gpa, id, new_id, carried.items);
    try fasten.drop(&g.doc, g.gpa, id, new_id, fastened.items);
    if (loose(g, new_id)) {
        const p = g.doc.part(new_id).?;
        const way = v.rotate(whole.rotation, v.scale(normal, if (big == 0) kerf else -kerf));
        p.position = v.add(p.position, way);
    }
    try g.sync();
    g.wakeAll();
    g.state.cut = null;
    const look = draw_mod.lookOf(whole);
    g.puffs.add(.{ .at = v.apply(whole.pose(), v.scale(normal, offset)), .color = look.color[0..3].*, .start = g.time });
    g.pulse(input.right, 0.9, 0.08);
    g.sound(.{ .kind = .cut, .surface = .of(whole.material), .position = whole.position });
    g.say("Cut: {d:.1} + {d:.1} kg", .{ first.mass(), second.mass() });
}

fn loose(g: *const Game, id: u32) bool {
    for (g.doc.welds.items) |w| if (w.a == id or w.b == id) return false;
    for (g.doc.joints.items) |j| if (j.a == id or j.b == id) return false;
    return !g.doc.parts.items[g.doc.index(id).?].pinned;
}

/// Where the two parts meet: the outline of the contact, and the point of it nearest to the aim.
fn seam(a: model.Part, b: model.Part, point: v.Vec3) Grind {
    const at = v.unapply(a.pose(), point);
    const center = v.unapply(a.pose(), b.position);
    const reach = v.extents(v.mul(v.conj(a.rotation), b.rotation), b.half());
    var low: v.Vec3 = undefined;
    var high: v.Vec3 = undefined;
    var flat: usize = 0;
    for (a.half(), 0..) |half, i| {
        const from = @max(-half, center[i] - reach[i]);
        const to = @min(half, center[i] + reach[i]);
        low[i] = @min(from, to);
        high[i] = @max(from, to);
        if (high[i] - low[i] < high[flat] - low[flat]) flat = i;
    }
    const x = (flat + 1) % 3;
    const y = (flat + 2) % 3;
    var corners: [4]v.Vec3 = undefined;
    for (&corners, [4][2]f32{ .{ low[x], low[y] }, .{ high[x], low[y] }, .{ high[x], high[y] }, .{ low[x], high[y] } }) |*c, side| {
        c[flat] = std.math.clamp(at[flat], low[flat], high[flat]);
        c[x] = side[0];
        c[y] = side[1];
    }
    var out: Grind = .{ .part = a.id, .other = b.id, .at = undefined };
    var best = std.math.inf(f32);
    for (0..4) |i| {
        const along = v.sub(corners[(i + 1) % 4], corners[i]);
        const t = std.math.clamp(v.dot(v.sub(at, corners[i]), along) / @max(v.dot(along, along), 1e-9), 0, 1);
        const on = v.add(corners[i], v.scale(along, t));
        if (v.distance(at, on) >= best) continue;
        best = v.distance(at, on);
        out.at = v.apply(a.pose(), on);
    }
    for (&out.seam, corners) |*world, c| world.* = v.apply(a.pose(), c);
    return out;
}

/// The nail or weld seam of the part within reach of the aim; the one held last frame has the longer reach.
pub fn snapped(g: *Game, p: model.Part, point: v.Vec3, held: ?Grind) ?Grind {
    var best: ?Grind = null;
    var nearest = std.math.inf(f32);
    if (p.pinned and !catalog.info(p.kind).anchored) {
        const head = v.add(p.position, .{ 0, v.extents(p.rotation, p.half())[1], 0 });
        const distance = v.distance(point, head);
        const kept = if (held) |k| k.other == 0 and k.part == p.id else false;
        if (distance < @as(f32, if (kept) snap_out else snap_in)) {
            if (kept) return .{ .part = p.id, .other = 0, .at = head };
            best = .{ .part = p.id, .other = 0, .at = head };
            nearest = distance;
        }
    }
    for (g.doc.welds.items) |w| {
        const id = if (w.a == p.id) w.b else if (w.b == p.id) w.a else continue;
        if (welds.has(&g.doc, p.id, id)) continue;
        const found = seam(p, (g.doc.part(id) orelse continue).*, point);
        const distance = v.distance(point, found.at);
        // the same weld, seen from either of its parts
        const kept = if (held) |k| (k.part == p.id and k.other == id) or (k.part == id and k.other == p.id) else false;
        if (distance >= @as(f32, if (kept) snap_out else snap_in)) continue;
        if (kept) return found;
        if (distance >= nearest) continue;
        best = found;
        nearest = distance;
    }
    for (g.doc.beads.items, 0..) |b, i| {
        if (b.a != p.id and b.b != p.id) continue;
        const e = welds.ends(&g.doc, b) orelse continue;
        const at = welds.closest(e[0], e[1], point);
        const distance = v.distance(point, at);
        const kept = if (held) |k| k.bead == @as(u32, @intCast(i)) else false;
        if (distance >= @as(f32, if (kept) snap_out else snap_in) or (!kept and distance >= nearest)) continue;
        best = .{ .part = p.id, .other = if (b.a == p.id) b.b else b.a, .at = at, .seam = .{ e[0], e[0], e[1], e[1] }, .bead = @intCast(i) };
        if (kept) break;
        nearest = distance;
    }
    return best;
}

pub fn describeGrind(g: *Game, target: Grind) void {
    if (target.other == 0) tell(g, "Grind off the nail", .{}) else tell(g, "Grind off weld: {s}", .{catalog.info(g.doc.part(target.other).?.kind).name});
}

pub fn grindOff(g: *Game, target: Grind) !void {
    try g.remember();
    if (target.other == 0) {
        g.doc.part(target.part).?.pinned = false;
    } else {
        // the weld goes with its last bead
        if (target.bead) |i| if (i < g.doc.beads.items.len) {
            _ = g.doc.beads.orderedRemove(i);
        };
        if (!welds.has(&g.doc, target.part, target.other)) g.doc.removeWeld(target.part, target.other);
        // a lone bolt left behind pivots
        if (fasten.has(&g.doc, target.part, target.other)) try fasten.settle(&g.doc, g.gpa, target.part, target.other);
    }
    try g.sync();
    g.wakeAll();
    g.state.grind = null;
    g.puffs.add(.{ .at = target.at, .color = spark_color, .start = g.time, .glow = 6 });
    g.pulse(input.right, 0.9, 0.08);
    g.sound(.{ .kind = .unweld, .position = target.at });
    const held = if (target.other == 0) g.sim.anchoredPart(&g.doc, target.part) else g.sim.bodyOf(&g.doc, target.part) == g.sim.bodyOf(&g.doc, target.other);
    const what = if (target.other == 0) "Nail" else "Weld";
    g.say("{s} ground off{s}", .{ what, if (held) ", still held" else "" });
}

/// Puts a drilled part in place of the whole one.
pub fn bored(g: *Game, whole: model.Part, made: model.Part, at: v.Vec3) !void {
    try g.remember();
    g.doc.part(whole.id).?.* = made;
    try g.sync();
    g.wakeAll();
    g.puffs.add(.{ .at = at, .color = draw_mod.lookOf(whole).color[0..3].*, .start = g.time });
    g.pulse(input.right, 0.7, 0.15);
    g.sound(.{ .kind = .bore, .surface = .of(whole.material), .position = at });
    g.say("Drilled {s}: {d:.1} kg", .{ bits[g.state.bit].name, made.mass() });
}

pub const Mouth = struct { point: v.Vec3, axis: v.Vec3 };

/// The drilled hole a joint pick is on: its middle and axis in the world.
pub fn holePicked(g: *Game, pick: tools.Pick) ?Mouth {
    const p = g.doc.part(pick.part) orelse return null;
    const h = solid.holeAt(p.*, v.unapply(p.pose(), pick.point), 0.015) orelse return null;
    var axis: v.Vec3 = .{ 0, 0, 0 };
    axis[h.axis] = 1;
    return .{ .point = v.apply(p.pose(), h.center), .axis = v.rotate(p.rotation, axis) };
}

/// A loose rod, pipe or wheel joined at the base's hole is put through it.
pub fn seatAxle(g: *Game, base: tools.Pick, mover: *tools.Pick) void {
    const hole = holePicked(g, base) orelse return;
    const p = g.doc.part(mover.part) orelse return;
    if (catalog.info(p.kind).form != .cylinder or !loose(g, p.id)) return;
    var own = v.rotate(p.rotation, .{ 0, 1, 0 });
    if (v.dot(own, hole.axis) < 0) own = v.scale(own, -1);
    p.rotation = v.unit(v.mul(v.fromTo(own, hole.axis), p.rotation));
    p.position = hole.point;
    p.version +%= 1;
    mover.point = hole.point;
}

/// The bevel, the weld to grind off, and the dust.
pub fn draw(g: *Game) void {
    const view = &g.view;
    const good = draw_mod.glow(.{ 0.2, 0.9, 1 }, 2.5);
    const bad = draw_mod.glow(.{ 1, 0.1, 0.05 }, 2.5);
    if (g.tool == .bevel) if (g.state.bevel) |b| if (g.doc.part(b.part)) |p| {
        const look = if (b.valid) good else bad;
        const plane_of = b.edge.plane(b.width);
        var poly = solid.of(p.*);
        poly.clip(plane_of[0..3].*, plane_of[3], 255);
        var outline = false;
        for (poly.faces[0..poly.len]) |f| {
            if (f.source != 255) continue;
            outline = true;
            for (0..f.len) |i| view.bar(mesh.cylinder, v.apply(p.pose(), f.points[i]), v.apply(p.pose(), f.points[(i + 1) % f.len]), 0.004, look);
        }
        if (!outline or !b.valid) view.bar(mesh.cylinder, v.apply(p.pose(), b.edge.a), v.apply(p.pose(), b.edge.b), 0.005, look);
    };
    if (g.tool == .cut) if (g.state.grind) |target| {
        const look = draw_mod.glow(spark_color, 3);
        if (target.other != 0) for (0..4) |i| if (v.distance(target.seam[i], target.seam[(i + 1) % 4]) > 0.001) view.bar(mesh.cylinder, target.seam[i], target.seam[(i + 1) % 4], 0.007, look);
        view.at(mesh.sphere, .{ .position = target.at }, @splat(0.03), look);
    };
    for (g.puffs.all) |puff| {
        const age = g.time - puff.start;
        if (age < 0 or age > 0.7) continue;
        for (0..14) |i| {
            const k: f32 = @floatFromInt(i);
            const angle = k * 2.4;
            const speed = 0.25 + 0.04 * @mod(k, 5.0);
            const at: v.Vec3 = .{
                puff.at[0] + @cos(angle) * speed * age,
                puff.at[1] + (0.5 + 0.1 * @mod(k, 3.0)) * age - 1.8 * age * age,
                puff.at[2] + @sin(angle) * speed * age,
            };
            view.at(mesh.sphere, .{ .position = at }, @splat(0.022 * (1 - age / 0.7)), .{ .color = .{ puff.color[0], puff.color[1], puff.color[2], 1 }, .emissive = puff.glow });
        }
    }
}
