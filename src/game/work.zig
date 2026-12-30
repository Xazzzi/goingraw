//! What a tool is doing this frame, and the sound, vibration and particles that follow from it.
const std = @import("std");
const v = @import("vec.zig");
const sound = @import("sound.zig");
const fx = @import("fx.zig");
const Game = @import("game.zig").Game;

pub const Machine = enum { grinder, drill, welder, impact_gun, wrench, crowbar, sprayer };
const count = std.enums.values(Machine).len;

pub const Report = struct {
    machine: Machine,
    hand: usize = 1,
    /// Where it works, or the tool itself while it runs free.
    at: v.Vec3,
    /// 0 while it touches nothing.
    load: f32 = 0,
    surface: sound.Surface = .steel,
};

pub const State = struct {
    now: [count]?Report = @splat(null),
    before: [count]?Report = @splat(null),
    time: f32 = 0,
    /// Half radians the bolt wrench has been turned, for its clicks.
    step: f32 = 0,
};

/// Call every frame a tool runs; starting and stopping follow from the calls.
pub fn report(g: *Game, r: Report) void {
    g.work.now[@backingInt(r.machine)] = r;
}

/// The load report of a machine as of the last update.
pub fn loaded(g: *const Game, m: Machine) ?Report {
    const r = g.work.before[@backingInt(m)] orelse return null;
    return if (r.load > 0) r else null;
}

/// Motor pitch of those that spin, 0 for those that do not.
fn motor(m: Machine) f32 {
    return switch (m) {
        .grinder => 1.6,
        .drill => 1.0,
        else => 0,
    };
}

/// Reports for the tools that do not do it themselves.
fn derive(g: *Game) void {
    if (g.tool == .big_bolt) if (g.state.driving) |d| {
        const step = @floor(d.turned / 0.5);
        if (step != g.work.step) g.sound(.{ .kind = .ratchet, .position = d.at, .strength = 0.8 });
        g.work.step = step;
    };
    if (g.saw.working) |w| return report(g, .{ .machine = if (w.drill) .drill else .grinder, .at = w.at, .load = w.load, .surface = .of(w.material) });
    const h = &g.hands[1];
    if (h.mode != .running or !h.tracked or h.hold != null) return;
    const touches = h.aim.what == .part and h.aim.distance < 2;
    const surface: sound.Surface = if (touches) if (g.doc.part(h.aim.part)) |p| .of(p.material) else .steel else .steel;
    const tip = h.aim_pose.position;
    const machine: Machine, const load: f32, const at: v.Vec3 = switch (g.tool) {
        .bevel => .{ .grinder, @floatFromInt(@intFromBool(g.state.bevel != null)), if (touches) h.aim.point else tip },
        .weld => if (g.state.laying) |l| .{ .welder, 1, l.to } else return,
        .bolt => if (g.state.driving) |d| if (d.spent) return else .{ .impact_gun, 1, d.at } else return,
        .spray => .{ .sprayer, @floatFromInt(@intFromBool(touches)), if (touches) h.aim.point else tip },
        else => return,
    };
    if (g.work.now[@backingInt(machine)] == null) report(g, .{ .machine = machine, .at = at, .load = load, .surface = surface });
}

pub fn update(g: *Game) void {
    derive(g);
    const dt = std.math.clamp(g.time - g.work.time, 0, 0.05);
    g.work.time = g.time;
    for (std.enums.values(Machine), 0..) |m, i| {
        const now = g.work.now[i];
        const before = g.work.before[i];
        const source: u32 = 0xff00 + @as(u32, @intCast(i));
        const pitch = motor(m);
        if (now == null and before != null) {
            if (pitch > 0) g.sound(.{ .kind = .spin_down, .position = before.?.at, .pitch = pitch, .strength = 0.6 });
        }
        const r = now orelse continue;
        if (before == null) {
            if (pitch > 0) g.sound(.{ .kind = .spin_up, .position = r.at, .pitch = pitch, .strength = 0.6 });
            if (m == .welder) g.sound(.{ .kind = .arc, .position = r.at });
            g.pulse(r.hand, 0.3, 0.04);
        }
        if (pitch > 0) {
            // the load drags the motor down
            g.sound(.{ .kind = .motor, .position = r.at, .pitch = pitch * (1 - 0.2 * r.load), .strength = 0.7, .source = source });
            g.pulse(r.hand, 0.08, 0.02);
        }
        if (m == .sprayer) g.sound(.{ .kind = .spraying, .position = r.at, .strength = 0.6, .source = source });
        if (r.load <= 0) continue;
        const kind: ?sound.Kind = switch (m) {
            .grinder => .grinding,
            .drill => .drilling,
            .welder => .welding,
            .impact_gun => .rattling,
            .crowbar => .prying,
            .wrench, .sprayer => null,
        };
        if (kind) |k| g.sound(.{ .kind = k, .surface = r.surface, .position = r.at, .strength = r.load, .source = source });
        // unsteady, as a bit that catches
        const rough = 0.8 + 0.2 * @sin(g.time * 137);
        const amplitude: f32 = switch (m) {
            .grinder => 0.55 * rough,
            .drill => 0.65 * rough,
            .impact_gun => if (@sin(g.time * 125) > 0) 1 else 0.2,
            .crowbar => 0.45 * rough,
            .welder => 0.2 * rough,
            .sprayer => 0.1,
            .wrench => 0,
        };
        g.pulse(r.hand, amplitude, 0.02);
        fx.working(g, r, dt);
    }
    g.work.before = g.work.now;
    g.work.now = @splat(null);
    fx.heard(g);
    fx.step(g, dt);
}
