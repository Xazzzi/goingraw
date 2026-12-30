//! Weight that only lies on a part: who carries what, and how it bends the carrier.
const std = @import("std");
const v = @import("vec.zig");
const model = @import("model.zig");
const Game = @import("game.zig").Game;

/// Seconds between looks: stacks change slowly.
const every: f32 = 0.2;
const gap = 0.012;

/// One part lying on another: `mass` acts at `along` on the carrier's longest axis.
const Load = struct { part: u32, along: f32, mass: f32 };

pub const Rest = struct {
    wait: f32 = 0,
    generation: ?u32 = null,
    /// Newtons and lever arm by part index, from the last look.
    force: [model.max_parts]f32 = @splat(0),
    arm: [model.max_parts]f32 = @splat(0),
};

fn longest(p: model.Part) usize {
    var long: usize = 0;
    for (p.size, 0..) |s, i| if (s > p.size[long]) {
        long = i;
    };
    return long;
}

/// Where a point falls along the part's longest axis, from its middle.
fn along(p: model.Part, point: v.Vec3) f32 {
    const long = longest(p);
    return std.math.clamp(v.unapply(p.pose(), point)[long], -p.size[long] / 2, p.size[long] / 2);
}

/// Whether `q` lies on `p`.
pub fn on(q: model.Part, p: model.Part) bool {
    const reach = v.length(p.size) / 2 + v.length(q.size) / 2;
    if (v.distance(p.position, q.position) > reach + gap) return false;
    const bottom = q.position[1] - v.extents(q.rotation, q.half())[1];
    const top = p.position[1] + v.extents(p.rotation, p.half())[1];
    // q is above p, and not merely beside it
    return q.position[1] > p.position[1] and bottom > top - 0.05 and v.boxesTouch(p.pose(), p.half(), q.pose(), q.half(), gap);
}

pub fn tick(g: *Game) void {
    const r = &g.rest;
    if (r.generation == g.sim.generation) {
        r.wait += g.clock.dt;
        if (r.wait < every - 1e-5) return;
    }
    r.wait = 0;
    r.generation = g.sim.generation;
    look(g) catch {};
}

fn look(g: *Game) !void {
    const gpa = g.gpa;
    const r = &g.rest;
    const parts = g.doc.parts.items;
    const sim = &g.sim;
    @memset(r.force[0..parts.len], 0);
    @memset(r.arm[0..parts.len], 0);

    var loads: std.ArrayList(Load) = .empty;
    defer loads.deinit(gpa);
    // by assembly: what lies on it, and on which assemblies it lies
    const carried = try gpa.alloc(f32, sim.assemblies.items.len);
    defer gpa.free(carried);
    @memset(carried, 0);
    const Stacked = struct { assembly: u32, height: f32 };
    var order: std.ArrayList(Stacked) = .empty;
    defer order.deinit(gpa);
    for (sim.assemblies.items, 0..) |a, k| {
        if (!a.anchored) try order.append(gpa, .{ .assembly = @intCast(k), .height = sim.world.pose(a.body).position[1] });
    }
    // the highest first, so that a stack adds up on the way down
    std.mem.sort(Stacked, order.items, {}, struct {
        fn higher(_: void, x: Stacked, y: Stacked) bool {
            return x.height > y.height;
        }
    }.higher);

    var under: std.ArrayList([2]u32) = .empty;
    defer under.deinit(gpa);
    for (order.items) |s| {
        const a = sim.assemblies.items[s.assembly];
        under.clearRetainingCapacity();
        var mass = carried[s.assembly];
        for (sim.order.items[a.first..][0..a.count]) |qi| {
            const q = parts[qi];
            mass += q.mass();
            for (parts, 0..) |p, pi| {
                if (sim.states.items[pi].assembly == s.assembly or !on(q, p)) continue;
                try under.append(gpa, .{ @intCast(pi), qi });
            }
        }
        for (under.items) |u| {
            const share = mass / @as(f32, @floatFromInt(under.items.len));
            const p = parts[u[0]];
            try loads.append(gpa, .{ .part = u[0], .along = along(p, parts[u[1]].position), .mass = share });
            carried[sim.states.items[u[0]].assembly] += share;
        }
    }

    // each loaded part is a beam on whatever holds it up
    for (loads.items) |l| {
        const p = parts[l.part];
        var below: ?f32 = null;
        var above: ?f32 = null;
        var held = false;
        const holders = struct {
            fn add(at: f32, x: f32, lo: *?f32, hi: *?f32) void {
                if (at <= x and (lo.* == null or at > lo.*.?)) lo.* = at;
                if (at >= x and (hi.* == null or at < hi.*.?)) hi.* = at;
            }
        };
        for (parts) |s| {
            if (s.id == p.id or !on(p, s)) continue;
            held = true;
            // a long support holds over its whole width
            const long = longest(p);
            var axis: v.Vec3 = .{ 0, 0, 0 };
            axis[long] = 1;
            const width = v.dot(v.extents(v.mul(v.conj(p.rotation), s.rotation), s.half()), axis);
            const centre = v.unapply(p.pose(), s.position)[long];
            holders.add(std.math.clamp(l.along, centre - width, centre + width), l.along, &below, &above);
        }
        for (g.doc.joints.items) |j| {
            if (model.jointInfo(j.kind).link or (j.a != p.id and j.b != p.id)) continue;
            held = true;
            const points = @TypeOf(g.sim).anchors(&g.doc, j);
            holders.add(along(p, points[if (j.a == p.id) 0 else 1]), l.along, &below, &above);
        }
        for (g.doc.welds.items) |w| {
            if (w.a != p.id and w.b != p.id) continue;
            const other = g.doc.part(if (w.a == p.id) w.b else w.a) orelse continue;
            held = true;
            holders.add(along(p, other.position), l.along, &below, &above);
        }
        if (p.pinned) {
            held = true;
            holders.add(0, l.along, &below, &above);
        }
        // flat on the ground, nothing bends
        if (!held) continue;
        const arm = if (below != null and above != null) span: {
            const x = l.along - below.?;
            const y = above.? - l.along;
            break :span if (x + y > 1e-4) x * y / (x + y) else 0;
        } else if (below) |b| l.along - b else if (above) |a| a - l.along else 0;
        const force = l.mass * 9.81;
        // moments of several loads add up
        const moment = r.force[l.part] * r.arm[l.part] + force * arm;
        r.force[l.part] += force;
        r.arm[l.part] = moment / r.force[l.part];
    }
}

const starter = @import("starter.zig");

test "a thin board between two blocks snaps under a heavy weight, a thick one holds" {
    const gpa = std.testing.allocator;
    for ([2]f32{ 0.008, 0.08 }, [2]bool{ false, true }) |thick, holds| {
        const g = try Game.init(gpa, std.testing.io, .{ .starter = false });
        defer g.deinit();
        for ([2]f32{ -0.5, 0.5 }) |x| _ = try starter.add(g, .block, .{ x, 0.1, 0 }, .{});
        _ = try starter.add(g, .plate, .{ 0, 0.2 + thick / 2, 0 }, .{ .size = .{ 1.2, thick, 0.2 }, .material = .wood });
        _ = try starter.add(g, .block, .{ 0, 0.31 + thick, 0 }, .{ .size = .{ 0.2, 0.2, 0.2 }, .material = .lead });
        try g.sync();
        const count = g.doc.parts.items.len;
        for (0..120) |_| g.clock.step(g, @import("../phys.zig").tick);
        try std.testing.expectEqual(holds, g.doc.parts.items.len == count);
    }
}
