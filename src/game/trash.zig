//! The trashcan: what is let go over it, or falls into it, is deleted.
const std = @import("std");
const v = @import("vec.zig");
const model = @import("model.zig");
const phys = @import("../phys.zig");
const draw_mod = @import("draw.zig");
const scene_types = @import("../render/scene.zig");
const game_mod = @import("game.zig");
const Game = game_mod.Game;

/// How high above the rim a thing may be let go.
const drop = 0.4;

fn over(can: model.Part, at: v.Vec3) bool {
    const local = v.unapply(can.pose(), .{ at[0], can.position[1], at[2] });
    return @abs(local[0]) < can.size[0] / 2 and @abs(local[2]) < can.size[2] / 2;
}

/// Room for the cans that are looked at; more of them than this take nothing.
const Cans = struct {
    all: [8]model.Part = undefined,
    len: usize = 0,

    fn find(g: *const Game) Cans {
        var out: Cans = .{};
        for (g.doc.parts.items) |p| {
            if (p.kind != .trashcan or out.len == out.all.len) continue;
            out.all[out.len] = p;
            out.len += 1;
        }
        return out;
    }
};

/// The can under a thing whose lowest point is at most `above` over its rim.
fn under(cans: *const Cans, center: v.Vec3, bottom: f32, above: f32) ?model.Part {
    for (cans.all[0..cans.len]) |can| {
        if (!over(can, center)) continue;
        const rim = can.position[1] + can.size[1] / 2;
        if (bottom <= rim + above and center[1] > can.position[1] - can.size[1] / 2) return can;
    }
    return null;
}

fn lowest(p: model.Part) f32 {
    return p.position[1] - v.extents(p.rotation, p.half())[1];
}

/// Fills `g.bodies` with the bodies of the parts; false if one must not be thrown away.
fn gather(g: *Game, ids: []const game_mod.Member) bool {
    g.bodies.clearRetainingCapacity();
    for (ids) |m| {
        const i = g.doc.index(m.part) orelse continue;
        const assembly = g.sim.assemblyOf(i);
        if (assembly.anchored) return false;
        g.bodies.appendAssumeCapacity(assembly.body);
    }
    for (g.doc.parts.items) |p| if (p.kind == .trashcan and mine(g, p.id)) return false;
    return g.bodies.items.len > 0;
}

fn mine(g: *const Game, id: u32) bool {
    return std.mem.indexOfScalar(phys.Body, g.bodies.items, g.sim.bodyOf(&g.doc, id)) != null;
}

/// Removes the parts of the gathered bodies.
fn bin(g: *Game, can: model.Part) !void {
    g.ids.clearRetainingCapacity();
    for (g.doc.parts.items) |p| if (mine(g, p.id)) g.ids.appendAssumeCapacity(p.id);
    for (g.ids.items) |id| g.doc.removePart(g.gpa, id);
    try g.sync();
    g.wakeAll();
    g.puffs.add(.{ .at = v.add(can.position, .{ 0, can.size[1] / 2, 0 }), .color = .{ 1, 0.45, 0.05 }, .start = g.time });
    for (0..2) |hand| g.pulse(hand, 0.7, 0.1);
    g.say("Binned {d} part{s}: B undoes", .{ g.ids.items.len, if (g.ids.items.len == 1) "" else "s" });
}

/// Deletes what a hand let go over a can. Undo goes back to before the grab.
pub fn released(g: *Game, part: u32, members: []const game_mod.Member) !bool {
    const p = (g.doc.part(part) orelse return false).*;
    var bottom = lowest(p);
    for (members) |m| if (g.doc.part(m.part)) |other| {
        bottom = @min(bottom, lowest(other.*));
    };
    const can = under(&Cans.find(g), p.position, bottom, drop) orelse return false;
    if (!gather(g, members)) return false;
    try bin(g, can);
    return true;
}

/// While physics runs, a loose thing without joints that lands on a can goes in.
pub fn fallen(g: *Game) !void {
    const cans = Cans.find(g);
    if (cans.len == 0) return;
    next: for (g.sim.assemblies.items) |a| {
        if (a.anchored) continue;
        var center: v.Vec3 = .{ 0, 0, 0 };
        var bottom: f32 = std.math.inf(f32);
        for (g.sim.order.items[a.first..][0..a.count]) |i| {
            const p = g.doc.parts.items[i];
            center = v.add(center, p.position);
            bottom = @min(bottom, lowest(p));
        }
        center = v.scale(center, 1 / @as(f32, @floatFromInt(a.count)));
        const can = under(&cans, center, bottom, 0.03) orelse continue;
        for (g.hands) |h| if (h.hold) |held| for (held.members.items) |m| {
            if (g.sim.bodyOf(&g.doc, m.part) == a.body) continue :next;
        };
        for (g.doc.joints.items) |j| {
            if (g.sim.bodyOf(&g.doc, j.b) == a.body or (j.a != 0 and g.sim.bodyOf(&g.doc, j.a) == a.body)) continue :next;
        }
        g.bodies.clearRetainingCapacity();
        g.bodies.appendAssumeCapacity(a.body);
        // undo sets it down beside the can, else it would fall straight back in
        var width: f32 = 0;
        for (g.sim.order.items[a.first..][0..a.count]) |i| width = @max(width, v.length(g.doc.parts.items[i].half()));
        const aside = v.add(can.position, .{ can.size[0] / 2 + width + 0.1, 0, 0 });
        const shift: v.Vec3 = .{ aside[0] - center[0], 0.02 - bottom, aside[2] - center[2] };
        for (g.sim.order.items[a.first..][0..a.count]) |i| g.doc.parts.items[i].position = v.add(g.doc.parts.items[i].position, shift);
        try g.remember();
        try bin(g, can);
        // the assemblies were made anew
        return;
    }
}

/// The mouth of each can glows while something is held over it.
pub fn draw(g: *Game) void {
    if (g.hands[0].hold == null and g.hands[1].hold == null) return;
    const cans = Cans.find(g);
    for (g.hands) |h| {
        const held = h.hold orelse continue;
        const p = g.doc.part(held.part) orelse continue;
        const can = under(&cans, p.position, lowest(p.*), drop) orelse continue;
        if (can.id == p.id) continue;
        const look: scene_types.Material = draw_mod.glow(.{ 1, 0.35, 0.05 }, 3);
        g.view.at(scene_types.mesh.torus, .{ .position = v.add(can.position, .{ 0, can.size[1] / 2 + 0.02, 0 }) }, .{ can.size[0] * 1.3, 0.1, can.size[2] * 1.3 }, look);
    }
}
