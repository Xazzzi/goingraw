//! One temperature per part: engines, motors and brakes warm it, air and coolant cool it.
const std = @import("std");
const phys = @import("../phys.zig");
const v = @import("vec.zig");
const model = @import("model.zig");
const catalog = @import("catalog.zig");
const systems = @import("systems.zig");
const Game = @import("game.zig").Game;

pub const air = 20.0;
/// An engine gives less from `hot` on, and nothing at `seized`.
pub const hot = 110.0;
pub const seized = 150.0;
/// J/kg/K, low so that trouble shows in minutes.
const capacity = 100.0;
/// W/K that running water takes away.
const water = 300.0;

pub const Heat = struct {
    /// Degrees above the air, by part id; parts not listed are as warm as the air.
    above: std.AutoHashMapUnmanaged(u32, f32) = .empty,
    /// Seconds until the next round of cooling.
    wait: f32 = 0,

    pub fn deinit(h: *Heat, gpa: std.mem.Allocator) void {
        h.above.deinit(gpa);
    }
};

pub fn temperature(g: *const Game, id: u32) f32 {
    return air + (g.heat.above.get(id) orelse 0);
}

/// Puts joules into a part.
pub fn add(g: *Game, id: u32, joules: f32) void {
    const p = g.doc.part(id) orelse return;
    const found = g.heat.above.getOrPutValue(g.gpa, id, 0) catch return;
    found.value_ptr.* += joules / (@max(p.mass(), 0.5) * capacity);
}

/// Share of its torque an engine still gives.
pub fn vigour(g: *const Game, id: u32) f32 {
    return std.math.clamp((seized - temperature(g, id)) / (seized - hot), 0, 1);
}

/// Cooling, a few times a second.
pub fn tick(g: *Game) void {
    const h = &g.heat;
    h.wait += g.clock.dt;
    if (h.wait < 0.1 - 1e-5) return;
    const span = h.wait;
    h.wait = 0;
    var stale: [64]u32 = undefined;
    var stale_count: usize = 0;
    var it = h.above.iterator();
    while (it.next()) |entry| {
        const i = g.doc.index(entry.key_ptr.*) orelse {
            if (stale_count < stale.len) {
                stale[stale_count] = entry.key_ptr.*;
                stale_count += 1;
            }
            continue;
        };
        const p = g.doc.parts.items[i];
        const s = p.size;
        const area = 2 * (s[0] * s[1] + s[1] * s[2] + s[0] * s[2]);
        const wind = v.length(g.sim.world.velocity(g.sim.bodyOf(&g.doc, p.id)).linear);
        var conductance = (15 + 4 * wind) * area;
        if (systems.cooled(g, @intCast(i))) conductance += water;
        entry.value_ptr.* *= @exp(-conductance * span / (@max(p.mass(), 0.5) * capacity));
    }
    for (stale[0..stale_count]) |id| _ = h.above.remove(id);
}

const starter = @import("starter.zig");

test "a part cools in air, and engines lose torque when hot" {
    const gpa = std.testing.allocator;
    const g = try Game.init(gpa, std.testing.io, .{ .starter = false });
    defer g.deinit();
    const id = try starter.add(g, .engine, .{ 0, 1, 0 }, .{});
    try g.sync();
    add(g, id, 1e6);
    const before = temperature(g, id);
    try std.testing.expect(before > seized and vigour(g, id) == 0);
    for (0..1200) |_| tick(g);
    try std.testing.expect(temperature(g, id) < before and temperature(g, id) > air);
}
