//! Axles: a rod through a hole, a ball bearing or a hub is a hinge that is worked out from where the parts are.
const std = @import("std");
const v = @import("vec.zig");
const catalog = @import("catalog.zig");
const model = @import("model.zig");
const gear = @import("gear.zig");
const heat = @import("heat.zig");
const phys = @import("../phys.zig");
const Game = @import("game.zig").Game;
const Doc = model.Doc;
const Part = model.Part;

/// `Joint.wrap` of the hinge of a rod in a hole, and of a hub or collar held fast on a rod.
const turn_mark = 129;
const clamp_mark = 130;
/// The hole through wheels, gears and pulleys fits the 40 mm rod.
const hub_radius = 0.021;
/// More play than this rattles.
const snug = 0.0025;
/// A collar this near a hub holds it.
const grips = 0.004;
/// Nm that a plain hole resists with, and a ball bearing.
const plain_friction = 1.5;
const bearing_friction = 0.02;
const rubbing = 0.15;

pub fn derived(j: model.Joint) bool {
    return j.wrap == turn_mark or j.wrap == clamp_mark;
}
pub fn clamped(j: model.Joint) bool {
    return j.wrap == clamp_mark;
}
/// Whether the rod or hub `j` moves can slide off.
pub fn slides(j: model.Joint) bool {
    return j.wrap == turn_mark and (j.stiffness > 0 or j.damping > 0);
}
pub fn rattles(j: model.Joint) bool {
    return j.wrap == turn_mark and (slides(j) or j.rest > snug);
}

fn isRod(k: catalog.Kind) bool {
    return k == .rod or k == .pipe;
}
fn isHub(p: Part) bool {
    return switch (p.kind) {
        .wheel, .small_wheel, .pulley, .worm => true,
        .gear => !gear.isRing(p),
        else => false,
    };
}

/// A hole in the world, `depth` long along `axis`.
const Bore = struct { center: v.Vec3, axis: v.Vec3, radius: f32, depth: f32 };

fn bores(p: *const Part, out: *[model.max_holes]Bore) []Bore {
    const own: ?struct { axis: usize, radius: f32 } = if (isHub(p.*)) .{ .axis = 1, .radius = hub_radius } else switch (p.kind) {
        .collar => .{ .axis = 1, .radius = 0.3 * p.size[0] },
        .bearing => .{ .axis = 2, .radius = 0.21 * p.size[0] },
        else => null,
    };
    var unit: v.Vec3 = .{ 0, 0, 0 };
    if (own) |o| {
        unit[o.axis] = 1;
        out[0] = .{ .center = p.position, .axis = v.rotate(p.rotation, unit), .radius = o.radius, .depth = p.size[o.axis] };
        return out[0..1];
    }
    for (p.drilled(), 0..) |h, i| {
        unit = .{ 0, 0, 0 };
        unit[h.axis] = 1;
        out[i] = .{ .center = v.apply(p.pose(), h.center), .axis = v.rotate(p.rotation, unit), .radius = h.radius, .depth = p.size[h.axis] };
    }
    return out[0..p.hole_count];
}

fn along(rod: Part) v.Vec3 {
    return v.rotate(rod.rotation, .{ 0, 1, 0 });
}

/// Where along the rod the hole is, if the rod is in it.
fn seated(rod: Part, b: Bore) ?f32 {
    const play = b.radius - rod.size[0] / 2;
    if (play < -1e-4) return null;
    const a = along(rod);
    const to = v.sub(b.center, rod.position);
    const at = v.dot(to, a);
    if (@abs(at) > rod.size[1] / 2 + b.depth / 4 or v.length(v.sub(to, v.scale(a, at))) > 1.5 * play + 0.003) return null;
    return if (v.length(v.cross(a, b.axis)) <= 0.1 + 2 * play / b.depth) at else null;
}

fn halfAlong(p: Part, a: v.Vec3) f32 {
    const local = v.rotate(v.conj(p.rotation), a);
    if (catalog.info(p.kind).form == .cylinder) return @abs(local[1]) * p.size[1] / 2 + @sqrt(@max(1 - local[1] * local[1], 0)) * p.size[0] / 2;
    return v.dot(.{ @abs(local[0]), @abs(local[1]), @abs(local[2]) }, p.half());
}

const Fit = struct { part: u32, at: f32, bore: Bore };

/// The parts that move as one with `start`.
fn body(d: *const Doc, gpa: std.mem.Allocator, start: u32, fast: []const model.Joint, out: *std.ArrayList(u32)) !void {
    out.clearRetainingCapacity();
    try out.append(gpa, start);
    var i: usize = 0;
    while (i < out.items.len) : (i += 1) {
        const id = out.items[i];
        for (d.welds.items) |w| {
            const other = if (w.a == id) w.b else if (w.b == id) w.a else continue;
            if (std.mem.indexOfScalar(u32, out.items, other) == null) try out.append(gpa, other);
        }
        for (fast) |j| {
            if (!clamped(j)) continue;
            const other = if (j.a == id) j.b else if (j.b == id) j.a else continue;
            if (std.mem.indexOfScalar(u32, out.items, other) == null) try out.append(gpa, other);
        }
    }
}

fn has(list: []const u32, id: u32) bool {
    return std.mem.indexOfScalar(u32, list, id) != null;
}

/// Whether another mechanism already joins the two bodies.
fn fitted(d: *const Doc, a: []const u32, b: []const u32) bool {
    for (d.joints.items) |j| {
        const info = model.jointInfo(j.kind);
        if (derived(j) or info.link or info.two_points) continue;
        if ((has(a, j.a) and has(b, j.b)) or (has(b, j.a) and has(a, j.b))) return true;
    }
    return false;
}

/// Makes the axle joints match where the rods, holes, hubs and collars are.
pub fn settle(d: *Doc, gpa: std.mem.Allocator) !void {
    var wanted: std.ArrayList(model.Joint) = .empty;
    defer wanted.deinit(gpa);
    var fits: std.ArrayList(Fit) = .empty;
    defer fits.deinit(gpa);
    var mine: std.ArrayList(u32) = .empty;
    defer mine.deinit(gpa);
    var theirs: std.ArrayList(u32) = .empty;
    defer theirs.deinit(gpa);
    for (d.parts.items) |rod| {
        if (!isRod(rod.kind)) continue;
        fits.clearRetainingCapacity();
        for (d.parts.items) |*p| {
            if (p.id == rod.id or v.distance(p.position, rod.position) > (v.length(p.size) + v.length(rod.size)) / 2) continue;
            var room: [model.max_holes]Bore = undefined;
            for (bores(p, &room)) |b| if (seated(rod, b)) |at| {
                try fits.append(gpa, .{ .part = p.id, .at = at, .bore = b });
                break;
            };
        }
        if (fits.items.len == 0) continue;
        for (fits.items) |c| {
            const collar = d.parts.items[d.index(c.part).?];
            // state 1 is a collar the wrench has loosened
            if (collar.kind != .collar or collar.state != 0) continue;
            try clamp(d, gpa, &wanted, rod.id, c.part);
            for (fits.items) |h| {
                if (!isHub(d.parts.items[d.index(h.part).?])) continue;
                if (@abs(h.at - c.at) - (h.bore.depth + c.bore.depth) / 2 <= grips) try clamp(d, gpa, &wanted, rod.id, h.part);
            }
        }
        try body(d, gpa, rod.id, wanted.items, &mine);
        for (fits.items, 0..) |f, i| {
            if (has(mine.items, f.part)) continue;
            try body(d, gpa, f.part, wanted.items, &theirs);
            // two holes in one frame carry the rod together
            const seen = for (fits.items[0..i]) |e| {
                if (has(theirs.items, e.part)) break true;
            } else false;
            if (seen or fitted(d, mine.items, theirs.items)) continue;
            try wanted.append(gpa, hinge(d, rod, fits.items, f, mine.items, theirs.items));
        }
    }
    var i: usize = 0;
    while (i < d.joints.items.len) {
        const j = &d.joints.items[i];
        const found = if (!derived(j.*)) i else for (wanted.items, 0..) |w, k| {
            if (w.wrap != j.wrap or w.a != j.a or w.b != j.b) continue;
            const old = j.*;
            j.* = w;
            j.id = old.id;
            j.offset = old.offset;
            _ = wanted.orderedRemove(k);
            break i;
        } else null;
        if (found == null) d.removeJoint(j.id) else i += 1;
    }
    for (wanted.items) |w| _ = try d.addJoint(gpa, w);
}

fn clamp(d: *const Doc, gpa: std.mem.Allocator, wanted: *std.ArrayList(model.Joint), rod: u32, id: u32) !void {
    if (d.welded(rod, id)) return;
    for (wanted.items) |j| if (j.a == rod and j.b == id) return;
    const none: v.Vec3 = .{ 0, 0, 0 };
    try wanted.append(gpa, .{ .kind = .fixed, .wrap = clamp_mark, .a = rod, .b = id, .anchor_a = none, .anchor_b = none });
}

/// The rod in the holes of the body of `f`: how far it slides either way, and its play.
fn hinge(d: *const Doc, rod: Part, fits: []const Fit, f: Fit, mine: []const u32, theirs: []const u32) model.Joint {
    const a = along(rod);
    const p = d.parts.items[d.index(f.part).?];
    const free = 0.02;
    var back = std.math.inf(f32);
    var ahead = std.math.inf(f32);
    var play = std.math.inf(f32);
    var first = std.math.inf(f32);
    var last = -std.math.inf(f32);
    var friction: f32 = 0;
    for (fits) |h| {
        if (!has(theirs, h.part)) continue;
        const half = h.bore.depth / 2;
        play = @min(play, @max(h.bore.radius - rod.size[0] / 2, 0));
        first = @min(first, h.at - half);
        last = @max(last, h.at + half);
        friction += if (d.parts.items[d.index(h.part).?].kind == .bearing) bearing_friction else plain_friction;
        back = @min(back, rod.size[1] / 2 - h.at + half + free);
        ahead = @min(ahead, rod.size[1] / 2 + h.at + half + free);
        for (mine) |id| {
            if (id == rod.id) continue;
            const q = d.parts.items[d.index(id) orelse continue];
            const to = v.sub(q.position, rod.position);
            const at = v.dot(to, a);
            if (v.length(v.sub(to, v.scale(a, at))) > v.length(q.size) / 2 + h.bore.radius) continue;
            const gap = @max(@abs(at - h.at) - halfAlong(q, a) - half, 0);
            if (at > h.at) back = @min(back, gap) else ahead = @min(ahead, gap);
        }
    }
    // a collar pushed up close leaves no room to slide
    if (back + ahead < 0.006) {
        back = 0;
        ahead = 0;
    }
    const hub = isHub(p) or p.kind == .collar;
    const point = v.add(rod.position, v.scale(a, f.at));
    const base = if (hub) rod else p;
    const mover = if (hub) p else rod;
    return .{
        .kind = .hinge,
        .wrap = turn_mark,
        .a = base.id,
        .b = mover.id,
        .anchor_a = v.unapply(base.pose(), point),
        .anchor_b = v.unapply(mover.pose(), point),
        .axis = v.rotate(v.conj(base.rotation), a),
        // a hub slides the other way than the rod does
        .stiffness = if (hub) ahead else back,
        .damping = if (hub) back else ahead,
        .rest = play,
        .speed = std.math.clamp(2 * play / @max(last - first, 0.001), 0.001, 0.5),
        .force = friction,
    };
}

pub fn create(w: *phys.World, j: model.Joint, a: phys.Body, b: phys.Body, point: v.Vec3, axis: v.Vec3) !phys.Joint {
    if (!rattles(j)) return w.hinge(a, b, point, axis, .{ .friction = j.force });
    return w.axle(a, b, point, axis, .{ .min = -j.stiffness, .max = j.damping, .play = j.rest, .tilt = j.speed, .friction = j.force });
}

/// Lets go of rods and hubs that have slid out, and warms plain holes by what they carry.
pub fn tick(g: *Game) void {
    var out = false;
    for (g.doc.joints.items) |j| {
        if (j.wrap != turn_mark) continue;
        const handle = g.sim.jointHandle(j.id) orelse continue;
        const p = g.doc.part(j.a) orelse continue;
        const q = g.doc.part(j.b) orelse continue;
        const rod = if (isRod(q.kind) and !isRod(p.kind)) q else p;
        const holder = if (rod == q) p else q;
        if (slides(j)) {
            var room: [model.max_holes]Bore = undefined;
            const in = for (bores(holder, &room)) |b| {
                if (seated(rod.*, b) != null) break true;
            } else false;
            out = out or !in;
        }
        if (holder.kind == .bearing) continue;
        const rubbed = rubbing * rod.size[0] / 2 * g.sim.world.jointForce(handle) + j.force;
        heat.add(g, holder.id, rubbed * @abs(g.sim.world.jointSpeed(handle)) * g.clock.dt);
    }
    if (out) g.sync() catch {};
}

/// Lines a part let go near a hole, a rod or a gear up with it. Joins nothing by itself.
pub fn seat(g: *Game, id: u32) !void {
    const i = g.doc.index(id) orelse return;
    const p = g.doc.parts.items[i];
    if (g.sim.anchoredPart(&g.doc, id)) return;
    var best: ?v.Pose = null;
    var nearest: f32 = 0.04;
    var thick = false;
    for (g.doc.parts.items, 0..) |*q, k| {
        if (g.sim.states.items[k].assembly == g.sim.states.items[i].assembly) continue;
        if (!(isRod(p.kind) or isRod(q.kind)) or v.distance(p.position, q.position) > (v.length(p.size) + v.length(q.size)) / 2 + 0.05) continue;
        const rod = if (isRod(p.kind)) &p else q;
        const holder = if (isRod(p.kind)) q else &p;
        var room: [model.max_holes]Bore = undefined;
        for (bores(holder, &room)) |b| {
            const a = along(rod.*);
            const way: v.Vec3 = if (v.dot(a, b.axis) < 0) v.scale(b.axis, -1) else b.axis;
            if (v.length(v.cross(a, way)) > 0.35) continue;
            const to = v.sub(b.center, rod.position);
            var at = v.dot(to, a);
            const off = v.length(v.sub(to, v.scale(a, at)));
            const half = rod.size[1] / 2;
            if (off >= nearest or @abs(at) > half + b.depth / 2 + 0.06) continue;
            if (rod.size[0] / 2 > b.radius + 1e-4) {
                thick = true;
                continue;
            }
            nearest = off;
            thick = false;
            // an end held at the mouth goes in
            at = std.math.clamp(at, -half + b.depth / 2, half - b.depth / 2);
            if (holder == &p) at = beside(g, rod.*, p, at);
            best = if (rod == &p)
                .{ .position = v.sub(b.center, v.scale(way, at)), .rotation = v.unit(v.mul(v.fromTo(a, way), p.rotation)) }
            else blk: {
                const turned = v.unit(v.mul(v.fromTo(way, a), p.rotation));
                const centre = v.sub(b.center, p.position);
                break :blk .{ .position = v.sub(v.add(rod.position, v.scale(a, at)), v.rotate(v.mul(turned, v.conj(p.rotation)), centre)), .rotation = turned };
            };
        }
    }
    if (best) |*pose| if (isRod(p.kind)) through(g, p, pose);
    const state = g.sim.states.items[i];
    if (best) |pose| {
        g.sim.place(&g.doc, state.assembly, v.compose(pose, v.inverse(state.local)));
        g.pulse(1, 0.5, 0.03);
        g.sound(.{ .kind = .click, .position = pose.position });
    } else if (thick) g.say("Too thick for the hole", .{});
    if (p.kind == .gear) pair(g, id);
    try g.sync();
}

/// Turns a rod that is in one hole so that it also goes through another one near its line.
fn through(g: *Game, rod: Part, pose: *v.Pose) void {
    const a = v.rotate(pose.rotation, .{ 0, 1, 0 });
    var centres: [2]v.Vec3 = undefined;
    var ats: [2]f32 = .{ std.math.inf(f32), -std.math.inf(f32) };
    for (g.doc.parts.items) |*q| {
        if (q.id == rod.id) continue;
        var room: [model.max_holes]Bore = undefined;
        for (bores(q, &room)) |b| {
            const to = v.sub(b.center, pose.position);
            const at = v.dot(to, a);
            if (@abs(at) > rod.size[1] / 2 or rod.size[0] / 2 > b.radius + 1e-4) continue;
            if (v.length(v.sub(to, v.scale(a, at))) > 0.06 or v.length(v.cross(a, b.axis)) > 0.2) continue;
            if (at < ats[0]) {
                ats[0] = at;
                centres[0] = b.center;
            }
            if (at > ats[1]) {
                ats[1] = at;
                centres[1] = b.center;
            }
        }
    }
    if (ats[1] - ats[0] < 0.1) return;
    const way = v.normalize(v.sub(centres[1], centres[0]));
    pose.rotation = v.unit(v.mul(v.fromTo(a, way), pose.rotation));
    pose.position = v.sub(centres[0], v.scale(way, ats[0]));
}

/// Pushes a hub or collar up against its neighbour on the rod.
fn beside(g: *Game, rod: Part, p: Part, wanted: f32) f32 {
    const half = halfAlong(p, v.rotate(p.rotation, if (p.kind == .bearing) .{ 0, 0, 1 } else .{ 0, 1, 0 }));
    var at = wanted;
    var nearest: f32 = 0.03;
    var taken: [16]struct { at: f32, half: f32 } = undefined;
    var count: usize = 0;
    for (g.doc.parts.items) |*q| {
        if (q.id == p.id or q.id == rod.id) continue;
        var room: [model.max_holes]Bore = undefined;
        for (bores(q, &room)) |b| {
            if (count == taken.len) break;
            taken[count] = .{ .at = seated(rod, b) orelse continue, .half = b.depth / 2 };
            count += 1;
        }
    }
    for (taken[0..count]) |n| for ([2]f32{ -1, 1 }) |side| {
        const flush = n.at + side * (n.half + half + 0.0005);
        if (@abs(flush - wanted) >= nearest or @abs(flush) > rod.size[1] / 2) continue;
        const free = for (taken[0..count]) |o| {
            if (@abs(o.at - flush) < o.half + half) break false;
        } else true;
        if (!free) continue;
        nearest = @abs(flush - wanted);
        at = flush;
    };
    return at;
}

/// Two gears whose axes cross at a right angle become a bevel pair.
fn pair(g: *Game, id: u32) void {
    const p = g.doc.part(id) orelse return;
    if (p.gear == .ring) return;
    for (g.doc.parts.items) |*q| {
        if (q.id == id or q.kind != .gear or q.gear == .ring or (p.gear == .bevel and q.gear == .bevel)) continue;
        if (@abs(gear.module(p.*) - gear.module(q.*)) > 0.15 * gear.module(p.*)) continue;
        var one = p.*;
        var two = q.*;
        one.gear = .bevel;
        two.gear = .bevel;
        one.angle = 0;
        two.angle = 0;
        const flip = v.axisAngle(.{ 1, 0, 0 }, std.math.pi);
        for ([4][2]bool{ .{ false, false }, .{ true, false }, .{ false, true }, .{ true, true } }) |way| {
            var a = one;
            var b = two;
            if (way[0]) a.rotation = v.mul(a.rotation, flip);
            if (way[1]) b.rotation = v.mul(b.rotation, flip);
            if (gear.fit(a, b) != .ok) continue;
            a.version +%= 1;
            b.version +%= 1;
            p.* = a;
            q.* = b;
            return g.say("Bevel gears", .{});
        }
    }
}

/// Where a shaft or a rod is coupled to a part, and which way it turns.
pub const End = struct { point: v.Vec3, axis: v.Vec3 };

pub fn output(p: Part, near: v.Vec3) ?End {
    const x = v.rotate(p.rotation, .{ 1, 0, 0 });
    const s = p.size;
    return switch (p.kind) {
        // the crankshaft shows on both sides
        .engine => blk: {
            const side: f32 = if (v.dot(v.sub(near, p.position), x) < 0) -1 else 1;
            break :blk .{ .point = v.apply(p.pose(), .{ side * (s[0] / 2 + 0.03), -0.18 * s[1], 0 }), .axis = x };
        },
        .alternator => .{ .point = v.apply(p.pose(), .{ s[0] * 0.62, 0, 0 }), .axis = x },
        else => blk: {
            if (!isRod(p.kind) and !isHub(p)) return null;
            const a = along(p);
            const side: f32 = if (v.dot(v.sub(near, p.position), a) < 0) -1 else 1;
            break :blk .{ .point = v.add(p.position, v.scale(a, side * p.size[1] / 2)), .axis = a };
        },
    };
}

/// Radians a shaft between two ends bends at the worse of them.
pub fn bend(a: End, b: End) f32 {
    const line = v.sub(b.point, a.point);
    const across = v.length(v.cross(a.axis, b.axis));
    if (v.length(line) < 0.01) return std.math.asin(@min(across, 1));
    const way = v.normalize(line);
    return std.math.asin(@min(@max(v.length(v.cross(way, a.axis)), v.length(v.cross(way, b.axis))), 1));
}

const starter = @import("starter.zig");

test "a rod in bearings turns, stays with collars, and slides out without" {
    const gpa = std.testing.allocator;
    for ([2]bool{ true, false }) |held| {
        const g = try Game.init(gpa, std.testing.io, .{ .starter = false });
        defer g.deinit();
        const flat = v.axisAngle(.{ 0, 0, 1 }, std.math.pi / 2.0);
        const across = v.yaw(std.math.pi / 2.0);
        // leaning, so that a free rod slides
        const lean = v.axisAngle(.{ 0, 0, 1 }, 0.5);
        const block = try starter.add(g, .bearing, .{ 0, 2, 0 }, .{ .pinned = true, .rotation = v.mul(lean, across) });
        const rod = try starter.add(g, .rod, .{ 0, 2, 0 }, .{ .size = .{ 0.04, 0.5, 0.04 }, .rotation = v.mul(lean, flat) });
        const reach = catalog.info(.bearing).size[2] / 2 + catalog.info(.collar).size[1] / 2;
        if (held) for ([2]f32{ -reach, reach }) |x| {
            _ = try starter.add(g, .collar, v.add(.{ 0, 2, 0 }, v.rotate(lean, .{ x, 0, 0 })), .{ .rotation = v.mul(lean, flat) });
        };
        try g.sync();
        const j = for (g.doc.joints.items) |j| {
            if (j.wrap == turn_mark) break j;
        } else return error.NoHinge;
        try std.testing.expectEqual(block, j.a);
        try std.testing.expectEqual(!held, slides(j));
        for (0..240) |_| g.clock.step(g, phys.tick);
        try std.testing.expectEqual(held, g.doc.part(rod).?.position[1] > 1.9);
    }
}
