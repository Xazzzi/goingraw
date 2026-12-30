//! Sparks, dust, chips, paint mist, the welding arc with its glare, and cooling beads.
const std = @import("std");
const v = @import("vec.zig");
const sound = @import("sound.zig");
const work = @import("work.zig");
const catalog = @import("catalog.zig");
const draw_mod = @import("draw.zig");
const mesh = @import("../render/scene.zig").mesh;
const Game = @import("game.zig").Game;

const Sort = enum { spark, dust, chip, mist };

const Particle = struct {
    at: v.Vec3 = .{ 0, 0, 0 },
    velocity: v.Vec3 = .{ 0, 0, 0 },
    color: [3]f32 = .{ 0, 0, 0 },
    age: f32 = 1,
    life: f32 = 0,
    sort: Sort = .spark,
};

/// Seconds a bead glows.
const cooling = 6.0;

const Bead = struct { a: v.Vec3 = .{ 0, 0, 0 }, b: v.Vec3 = .{ 0, 0, 0 }, start: f32 = -cooling };

pub const State = struct {
    all: [160]Particle = @splat(.{}),
    next: usize = 0,
    beads: [24]Bead = @splat(.{}),
    bead: usize = 0,
    random: std.Random.DefaultPrng = .init(7),
    /// Particles owed by the lasting sources.
    owed: f32 = 0,
};

pub fn bead(g: *Game, a: v.Vec3, b: v.Vec3) void {
    g.fx.beads[g.fx.bead] = .{ .a = a, .b = b, .start = g.time };
    g.fx.bead = (g.fx.bead + 1) % g.fx.beads.len;
}

fn spread(s: *State, amount: f32) v.Vec3 {
    const r = s.random.random();
    return .{ (r.float(f32) - 0.5) * amount, (r.float(f32) - 0.5) * amount, (r.float(f32) - 0.5) * amount };
}

pub fn burst(g: *Game, sort: Sort, at: v.Vec3, color: [3]f32, n: usize) void {
    // sparks stream off the side of the tool that turns
    const stream: v.Vec3 = if (sort == .spark) v.rotate(g.hands[1].aim_pose.rotation, .{ -0.9, 0.7, 0.5 }) else .{ 0, 0.12, 0 };
    const s = &g.fx;
    for (0..n) |_| {
        const r = s.random.random();
        const fast: f32 = switch (sort) {
            .spark => 2.4,
            .dust => 0.6,
            .chip => 0.9,
            .mist => 0.25,
        };
        var velocity = spread(s, fast);
        velocity = v.add(velocity, stream);
        const life: f32 = switch (sort) {
            .spark => 0.25,
            .dust => 0.9,
            .chip => 0.6,
            .mist => 0.35,
        };
        s.all[s.next] = .{ .at = at, .velocity = velocity, .color = color, .age = 0, .life = life * (0.6 + 0.8 * r.float(f32)), .sort = sort };
        s.next = (s.next + 1) % s.all.len;
    }
}

const hot: [3]f32 = .{ 1, 0.55, 0.12 };

fn metal(s: sound.Surface) bool {
    return s == .steel or s == .aluminium or s == .lead;
}

fn shade(s: sound.Surface) [3]f32 {
    // the look of wood is darkened by its grain
    if (s == .wood or s == .plywood) return .{ 0.62, 0.42, 0.22 };
    const m = @backingInt(s);
    if (m < std.enums.values(catalog.Material).len) return catalog.material(@fromBackingInt(@intCast(m))).look.color[0..3].*;
    return .{ 0.4, 0.33, 0.22 };
}

/// Particles of a tool under load.
pub fn working(g: *Game, r: work.Report, dt: f32) void {
    const s = &g.fx;
    const rate: f32 = switch (r.machine) {
        .grinder => 200,
        .drill => 50,
        .welder => 60,
        .sprayer => 70,
        .impact_gun, .wrench, .crowbar => 0,
    };
    s.owed = @min(s.owed + rate * dt, 8);
    const n: usize = @intFromFloat(s.owed);
    s.owed -= @floatFromInt(n);
    switch (r.machine) {
        .grinder => if (metal(r.surface)) burst(g, .spark, r.at, hot, n) else burst(g, .dust, r.at, shade(r.surface), n),
        .drill => burst(g, .chip, r.at, shade(r.surface), n),
        .welder => burst(g, .spark, r.at, .{ 0.7, 0.8, 1 }, n),
        .sprayer => {
            const chosen = g.state.spray.color;
            const c: [3]f32 = if (chosen == 0) .{ 0.5, 0.55, 0.6 } else catalog.paints[chosen].color;
            burst(g, .mist, r.at, c, n);
        },
        .impact_gun, .wrench, .crowbar => {},
    }
}

/// Particles of the things done at once.
pub fn heard(g: *Game) void {
    for (g.heard.slice()) |e| {
        // the event tells of the whole part, the grinder of the place
        const at = if (g.work.before[@backingInt(work.Machine.grinder)]) |r| r.at else e.position;
        switch (e.kind) {
            .cut => if (metal(e.surface)) burst(g, .spark, at, hot, 24) else burst(g, .dust, at, shade(e.surface), 24),
            .bore => burst(g, .chip, e.position, shade(e.surface), 14),
            .unweld => burst(g, .spark, e.position, hot, 24),
            .nail, .rivet, .hammer => burst(g, .spark, e.position, hot, 3),
            else => {},
        }
    }
}

pub fn step(g: *Game, dt: f32) void {
    for (&g.fx.all) |*p| {
        if (p.age >= p.life) continue;
        p.age += dt;
        const gravity: f32 = switch (p.sort) {
            .spark, .chip => 6,
            .dust => 0.3,
            .mist => 0,
        };
        const drag: f32 = switch (p.sort) {
            .spark => 1,
            .chip => 2,
            .dust, .mist => 4,
        };
        p.velocity = v.scale(p.velocity, @max(0, 1 - drag * dt));
        p.velocity[1] -= gravity * dt;
        p.at = v.add(p.at, v.scale(p.velocity, dt));
    }
}

pub fn draw(g: *Game) void {
    const view = &g.view;
    for (g.fx.all) |p| {
        if (p.age >= p.life) continue;
        const left = 1 - p.age / p.life;
        switch (p.sort) {
            // a streak along its flight
            .spark => view.bar(mesh.box, p.at, v.sub(p.at, v.scale(p.velocity, 0.018)), 0.003, draw_mod.glow(p.color, 8 * left)),
            .dust => view.at(mesh.sphere, .{ .position = p.at }, @splat((0.006 + 0.012 * (1 - left)) * @min(1, left * 4)), .{ .color = .{ p.color[0], p.color[1], p.color[2], 1 }, .roughness = 1, .emissive = 0.6 }),
            .chip => view.at(mesh.box, .{ .position = p.at, .rotation = v.fromTo(.{ 0, 1, 0 }, p.velocity) }, .{ 0.004, 0.012 * left, 0.004 }, .{ .color = .{ p.color[0], p.color[1], p.color[2], 1 }, .roughness = 0.5 }),
            .mist => view.at(mesh.sphere, .{ .position = p.at }, @splat(0.006 * left + 0.002), .{ .color = .{ p.color[0], p.color[1], p.color[2], 1 }, .roughness = 1 }),
        }
    }
    for (g.fx.beads) |b| {
        const age = (g.time - b.start) / cooling;
        if (age < 0 or age >= 1) continue;
        const heat = (1 - age) * (1 - age);
        const look = draw_mod.glow(.{ 1, 0.08 + 0.3 * heat, 0.06 * heat }, 3.5 * heat + 0.1);
        view.bar(mesh.cylinder, b.a, b.b, 0.0125, look);
        view.at(mesh.sphere, .{ .position = b.b }, @splat(0.0135), look);
    }
    arc(g);
}

/// The arc, and without the mask a glare over the seam for whoever looks at it.
fn arc(g: *Game) void {
    const r = work.loaded(g, .welder) orelse return;
    const view = &g.view;
    const flicker = 0.8 + 0.2 * @sin(g.time * 91) * @sin(g.time * 47);
    view.at(mesh.sphere, .{ .position = r.at }, @splat(0.012 * flicker), draw_mod.glow(.{ 0.75, 0.85, 1 }, 25));
    if (g.mask.down()) return;
    const forward = v.rotate(g.head.rotation, .{ 0, 0, -1 });
    const facing = v.dot(forward, v.normalize(v.sub(r.at, g.head.position)));
    // none from 50 degrees off, all of it within 20
    const seen = std.math.clamp((facing - 0.64) / 0.3, 0, 1);
    if (seen <= 0) return;
    // discs that face the eyes, just clear of the seam: together a soft round light
    const back = v.normalize(v.sub(g.head.position, r.at));
    const pose: v.Pose = .{ .position = v.add(r.at, v.scale(back, 0.05)), .rotation = v.fromTo(.{ 0, 1, 0 }, back) };
    var look = draw_mod.glow(.{ 0.8, 0.88, 1 }, 1.1 * flicker);
    look.roughness = 1;
    const discs = 24;
    for (0..discs) |i| {
        const share = @as(f32, @floatFromInt(i + 1)) / discs;
        look.color[3] = (0.24 * (1 - share) + 0.004) * seen;
        const across = 0.4 * share;
        var at = pose;
        at.position = v.add(pose.position, v.scale(back, 0.004 * (1 - share)));
        view.at(mesh.cylinder, at, .{ across, 0.0005, across }, look);
    }
}
