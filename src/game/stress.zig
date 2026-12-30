//! How near each part is to giving way under what its joints, welds and knocks put on it.
const std = @import("std");
const phys = @import("../phys.zig");
const v = @import("vec.zig");
const model = @import("model.zig");
const catalog = @import("catalog.zig");
const solid = @import("solid.zig");
const shop = @import("shop.zig");
const Game = @import("game.zig").Game;

/// How long over its strength a thing must be to give way (seconds).
const patience: f32 = 3 * phys.tick;

pub const Stress = struct {
    /// By part index: share of the strength in use, holding its peak for a moment.
    load: [model.max_parts]f32 = @splat(0),
    /// The same for this tick alone, which is what breaks things.
    now: [model.max_parts]f32 = @splat(0),
    over: [model.max_parts]f32 = @splat(0),
    /// Seconds over its strength per live joint state index.
    joint_over: [model.max_parts]f32 = @splat(0),
    /// By assembly index, last tick's velocity and the acceleration felt, smoothed over a few ticks.
    velocity: [model.max_parts]v.Vec3 = undefined,
    felt: [model.max_parts]f32 = @splat(9.81),
    generation: ?u32 = null,
};

/// Newtons a part takes pulled along, and Nm it takes bent, both the weak way.
fn strength(p: model.Part) struct { pull: f32, bend: f32 } {
    var s: [3]f32 = p.size;
    std.mem.sort(f32, &s, {}, std.sort.asc(f32));
    const fill = catalog.info(p.kind).fill * p.share;
    const pascal = 1e6 * catalog.material(p.material).tension * fill;
    return .{ .pull = pascal * s[0] * s[1], .bend = pascal * s[1] * s[0] * s[0] / 6 };
}

fn put(g: *Game, id: u32, force: f32, arm: f32) void {
    const i = g.doc.index(id) orelse return;
    const s = strength(g.doc.parts.items[i]);
    const share = force / @max(s.pull, 1) + force * arm / @max(s.bend, 0.1);
    g.stress.now[i] = @max(g.stress.now[i], share);
    g.stress.load[i] = @max(g.stress.load[i], share);
}

/// Newtons a joint holds: by the weaker of the two parts it sits on.
fn jointStrength(g: *Game, j: model.Joint) f32 {
    var out = std.math.inf(f32);
    for ([2]u32{ j.a, j.b }) |id| {
        const p = (g.doc.part(id) orelse continue).*;
        out = @min(out, strength(p).pull / 4);
    }
    return out;
}

pub fn tick(g: *Game) void {
    const st = &g.stress;
    const parts = g.doc.parts.items;
    const fresh = st.generation != g.sim.generation;
    st.generation = g.sim.generation;
    if (fresh) {
        @memset(st.load[0..parts.len], 0);
        @memset(st.over[0..parts.len], 0);
        @memset(st.joint_over[0..@min(g.sim.joint_states.items.len, st.joint_over.len)], 0);
    }
    const dt = g.clock.dt;
    if (dt <= 0) return;
    @memset(st.now[0..parts.len], 0);
    // a peak fades over about a second
    const fade = @exp(-dt / 0.27);
    for (st.load[0..parts.len]) |*l| l.* *= fade;

    var broken: ?u32 = null;
    for (g.sim.joint_states.items, 0..) |c, ji| {
        const j = (g.doc.joint(c.id) orelse continue).*;
        if (model.jointInfo(j.kind).link or !g.sim.world.isJointValid(c.handle)) continue;
        const force = g.sim.world.jointForce(c.handle);
        const points = @TypeOf(g.sim).anchors(&g.doc, j);
        for ([2]u32{ j.a, j.b }, points) |id, at| if (g.doc.part(id)) |p| put(g, id, force, v.distance(p.position, at));
        var limit = jointStrength(g, j);
        const fasten = @import("fasten.zig");
        if (fasten.pivot(j)) for (g.doc.fasteners.items) |f| if ((f.a == j.a and f.b == j.b) or (f.a == j.b and f.b == j.a)) {
            limit = fasten.capacity(&g.doc, f);
        };
        if (ji < st.joint_over.len) {
            st.joint_over[ji] = if (force > limit) st.joint_over[ji] + dt else 0;
            if (st.joint_over[ji] >= patience - 1e-5) broken = c.id;
        } else if (force > limit) {
            broken = c.id;
        }
    }
    // what a knock or a swing does to each part's own weight
    const smooth = 1 - @exp(-dt / 0.029);
    for (g.sim.assemblies.items, 0..) |a, k| {
        if (a.anchored) continue;
        const now = g.sim.world.velocity(a.body).linear;
        const change = v.sub(now, st.velocity[k]);
        st.velocity[k] = now;
        if (fresh) {
            st.felt[k] = 9.81;
            continue;
        }
        st.felt[k] += (v.length(v.add(v.scale(change, 1.0 / dt), .{ 0, 9.81, 0 })) - st.felt[k]) * smooth;
        // a lone part takes a knock all over, so nothing bends it
        if (a.count < 2) continue;
        for (g.sim.order.items[a.first..][0..a.count]) |i| {
            const p = parts[i];
            put(g, p.id, p.mass() * st.felt[k], @max(p.size[0], p.size[1], p.size[2]) / 8);
        }
    }

    for (g.doc.parts.items, 0..) |p, i| {
        if (g.rest.force[i] > 0) put(g, p.id, g.rest.force[i], g.rest.arm[i]);
    }

    if (broken) |id| {
        g.doc.removeJoint(id);
        g.sync() catch {};
        g.wakeAll();
        g.say("A joint broke", .{});
        g.pulse(1, 0.8, 0.08);
        return;
    }
    for (g.doc.parts.items, 0..) |p, i| {
        st.over[i] = if (st.now[i] > 1 and solid.cuttable(p.kind)) st.over[i] + dt else 0;
        if (st.over[i] < patience - 1e-5) continue;
        snap(g, p);
        return;
    }
}

/// Breaks a part in two across its longest side.
fn snap(g: *Game, p: model.Part) void {
    var long: usize = 0;
    for (p.size, 0..) |s, i| if (s > p.size[long]) {
        long = i;
    };
    var normal: v.Vec3 = .{ 0, 0, 0 };
    normal[long] = 1;
    const before = g.doc.parts.items.len;
    shop.cut(g, p.id, normal, 0) catch return;
    if (g.doc.parts.items.len == before) return;
    g.say("{s} snapped", .{catalog.info(p.kind).name});
    g.pulse(1, 0.8, 0.08);
}

const starter = @import("starter.zig");
const tools = @import("tools.zig");

test "a thin rod snaps under a load that a thick one carries" {
    const gpa = std.testing.allocator;
    for ([2]f32{ 0.006, 0.1 }, [2]bool{ false, true }) |thick, holds| {
        const g = try Game.init(gpa, std.testing.io, .{ .starter = false, .frozen = true });
        defer g.deinit();
        const top = try starter.add(g, .block, .{ 0, 3, 0 }, .{ .material = .steel });
        g.doc.part(top).?.pinned = true;
        const arm = try starter.add(g, .beam, .{ 0.6, 3, 0 }, .{ .size = .{ 1, thick, thick }, .material = .wood });
        const weight = try starter.add(g, .block, .{ 1.2, 3, 0 }, .{ .size = .{ 0.2, 0.2, 0.2 }, .material = .lead });
        try g.sync();
        _ = try tools.connect(g, .fixed, .{ .part = top, .point = .{ 0.1, 3, 0 }, .normal = .{ 1, 0, 0 } }, .{ .part = arm, .point = .{ 0.1, 3, 0 }, .normal = .{ 1, 0, 0 } });
        _ = try tools.connect(g, .fixed, .{ .part = arm, .point = .{ 1.1, 3, 0 }, .normal = .{ 1, 0, 0 } }, .{ .part = weight, .point = .{ 1.1, 3, 0 }, .normal = .{ 1, 0, 0 } });
        try g.sync();
        g.setFrozen(false);
        const count = g.doc.parts.items.len;
        for (0..60) |_| g.clock.step(g, phys.tick);
        try std.testing.expectEqual(holds, g.doc.parts.items.len == count);
    }
}
