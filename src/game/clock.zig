//! Runs the physics in fixed ticks, paused or in slow motion without changing what a tick does.
const std = @import("std");
const phys = @import("../phys.zig");
const systems = @import("systems.zig");
const Game = @import("game.zig").Game;
const starter = @import("starter.zig");

const speeds = [_]f32{ 1, 0.5, 0.25, 0.1 };
/// Largest total simulated time stepped in a single rendered frame (protects against long stalls).
const max_frame_dt: f32 = 1.0 / 30.0;
/// Largest single physics step; normal 60-144 Hz and slow motion run 1 step/frame, hitches split cleanly.
const max_step_dt: f32 = 1.0 / 60.0;

pub const Clock = struct {
    paused: bool = false,
    speed: u2 = 0,
    /// Duration of the physics step currently running, in seconds.
    dt: f32 = phys.tick,

    pub fn rate(c: Clock) f32 {
        return if (c.paused) 0 else speeds[c.speed];
    }

    pub fn slower(c: *Clock) void {
        c.speed +%= 1;
    }

    pub fn label(c: Clock) []const u8 {
        if (c.paused) return "PAUSED";
        return ([_][]const u8{ "", "Speed 50%", "Speed 25%", "Speed 10%" })[c.speed];
    }

    pub fn step(c: *Clock, g: *Game, dt: f32) void {
        const r = c.rate();
        if (r == 0) {
            g.rumble = 0;
            return;
        }
        const total = @min(dt * r, max_frame_dt);
        if (total <= 1e-6) return;
        const substeps: u32 = @max(1, @as(u32, @intFromFloat(@ceil(total / max_step_dt))));
        const step_dt = total / @as(f32, @floatFromInt(substeps));
        c.dt = step_dt;
        for (0..substeps) |_| {
            for (systems.all) |system| system(g);
            g.sim.world.stepDt(step_dt);
            g.sim.readBack(&g.doc, 1);
        }
    }
};

fn drop(speed: u2, paused: bool) !f32 {
    const gpa = std.testing.allocator;
    const g = try Game.init(gpa, std.testing.io, .{ .starter = false });
    defer g.deinit();
    const id = try starter.add(g, .block, .{ 0, 20, 0 }, .{});
    try g.sync();
    g.clock.speed = speed;
    for (0..60) |_| g.clock.step(g, phys.tick);
    g.clock.paused = paused;
    for (0..60) |_| g.clock.step(g, phys.tick);
    return 20 - g.doc.part(id).?.position[1];
}

test "slow motion falls as far as less time, and pause keeps the motion" {
    const full = try drop(0, false);
    const quarter = try drop(2, false);
    const held = try drop(0, true);
    // a fall goes with the square of the time
    try std.testing.expectApproxEqRel(full / 16, quarter, 0.15);
    try std.testing.expectApproxEqRel(full / 4, held, 0.15);
}

test "a resumed pause carries on at the old velocity" {
    const gpa = std.testing.allocator;
    const g = try Game.init(gpa, std.testing.io, .{ .starter = false });
    defer g.deinit();
    const id = try starter.add(g, .block, .{ 0, 20, 0 }, .{});
    try g.sync();
    for (0..60) |_| g.clock.step(g, phys.tick);
    const body = g.sim.bodyOf(&g.doc, id);
    const before = g.sim.world.velocity(body).linear[1];
    g.clock.paused = true;
    for (0..60) |_| g.clock.step(g, phys.tick);
    g.clock.paused = false;
    try std.testing.expectApproxEqAbs(before, g.sim.world.velocity(body).linear[1], 1e-4);
}

test "a constant-speed body takes equal steps at 90 Hz, 72 Hz, and slow motion" {
    const gpa = std.testing.allocator;
    const g = try Game.init(gpa, std.testing.io, .{ .starter = false });
    defer g.deinit();
    g.sim.world.setGravity(.{ 0, 0, 0 });
    const id = try starter.add(g, .block, .{ 0, 5, 0 }, .{});
    try g.sync();
    const body = g.sim.bodyOf(&g.doc, id);
    const speed: f32 = 9.0;
    // 90 Hz, then mid-run switch to 72 Hz (e.g. battery saver), then 25% slow motion
    for ([_]struct { dt: f32, speed_idx: u2 }{
        .{ .dt = 1.0 / 90.0, .speed_idx = 0 },
        .{ .dt = 1.0 / 72.0, .speed_idx = 0 },
        .{ .dt = 1.0 / 90.0, .speed_idx = 2 },
    }) |mode| {
        g.clock.speed = mode.speed_idx;
        const expected = speed * mode.dt * g.clock.rate();
        var prev_x = g.doc.part(id).?.position[0];
        for (0..10) |_| {
            g.sim.world.setVelocity(body, .{ .linear = .{ speed, 0, 0 } });
            g.clock.step(g, mode.dt);
            const x = g.doc.part(id).?.position[0];
            try std.testing.expectApproxEqAbs(expected, x - prev_x, 0.002);
            prev_x = x;
        }
    }
}
