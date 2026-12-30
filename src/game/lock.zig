//! The workpiece lock holds one piece and all that is fixed to it still; what hangs on hinges still swings.
const std = @import("std");
const v = @import("vec.zig");
const phys = @import("../phys.zig");
const draw_mod = @import("draw.zig");
const input = @import("../input.zig");
const Game = @import("game.zig").Game;

pub const State = struct {
    /// The held body and those it passes through while a joining tool runs.
    held: phys.Body = .world,
    through: std.ArrayList(phys.Body) = .empty,
    generation: u32 = 0,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.through.deinit(gpa);
    }
};

/// Locks the held part, else the one pointed at; the locked piece itself, or nothing, lets go.
pub fn button(g: *Game) !void {
    var id: u32 = 0;
    for ([2]usize{ input.right, input.left }) |i| if (g.hands[i].hold) |h| {
        if (id == 0) id = h.part;
    };
    const aim = g.hands[input.right].aim;
    if (id == 0 and aim.what == .part) id = aim.part;
    if (id == 0) return release(g);
    const d = &g.doc;
    if (d.part(g.sim.locked) != null and g.sim.bodyOf(d, g.sim.locked) == g.sim.bodyOf(d, id)) return release(g);
    if (g.sim.anchoredPart(d, id)) return g.say("Nailed to the world already", .{});
    g.dropAll();
    g.sim.locked = id;
    try g.sync();
    g.wakeAll();
    g.pulse(input.right, 0.8, 0.06);
    g.sound(.{ .kind = .clunk, .position = d.part(id).?.position });
    g.say("Workpiece locked", .{});
}

pub fn release(g: *Game) !void {
    if (g.sim.locked == 0) return;
    g.sim.locked = 0;
    try g.sync();
    g.wakeAll();
    g.pulse(input.right, 0.5, 0.04);
    g.say("Workpiece released", .{});
}

fn joining(g: *const Game) bool {
    return switch (g.tool) {
        .weld, .pin, .bolt, .big_bolt, .rivet, .screw, .nail, .hammer => g.hands[input.right].trigger_down,
        else => false,
    };
}

/// The off hand's part goes through others while a joining tool runs, so it does not push them.
pub fn update(g: *Game) !void {
    const s = &g.lock;
    const hold = g.hands[input.left].hold;
    const body = if (hold != null and joining(g)) g.sim.bodyOf(&g.doc, hold.?.part) else .world;
    if (body == s.held and s.generation == g.sim.generation) return;
    const w = &g.sim.world;
    for (s.through.items) |other| if (w.isValid(s.held) and w.isValid(other)) w.ignorePair(s.held, other, false);
    s.through.clearRetainingCapacity();
    s.held = body;
    s.generation = g.sim.generation;
    if (body == .world) return;
    for (g.sim.assemblies.items) |a| {
        if (a.body == body) continue;
        try s.through.append(g.gpa, a.body);
        w.ignorePair(body, a.body, true);
    }
}

/// The edges of the locked part glow.
pub fn draw(g: *Game) void {
    const p = g.doc.part(g.sim.locked) orelse return;
    draw_mod.outline(&g.view, p.*, .{ 1, 0.6, 0.05 }, 1);
}
