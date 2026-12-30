//! Belt drives: one belt over any number of pulleys, kept as one belt joint from each pulley to the next.
//! `travel` holds the belt's number, 0 for the two-pulley belt of an older save, and `wrap` the sides.
const std = @import("std");
const phys = @import("../phys.zig");
const v = @import("vec.zig");
const catalog = @import("catalog.zig");
const model = @import("model.zig");
const sim_mod = @import("sim.zig");
const Game = @import("game.zig").Game;

pub const max_pulleys = 16;
/// Pull in N that a belt carries before it slips; Tune steps through them.
pub const tensions = [_]f32{ 500, 1500, 4000, 12000 };
const default_tension = 4000;
/// The small pulley that a part which is not round is taken to have.
const device_radius = 0.05;

pub const Member = struct {
    part: u32,
    /// Where the belt was put on a part that is not round, in its frame.
    anchor: v.Vec3 = .{ 0, 0, 0 },
    /// Turns against its own axis: an idler on the back of the belt, or a crossed run.
    back: bool = false,
};

pub const Belt = struct {
    members: [max_pulleys]Member = undefined,
    len: usize = 0,
    /// Its joints, in the order of the members.
    spans: [max_pulleys]u32 = undefined,
    count: usize = 0,
    /// The fields all its joints share.
    base: model.Joint,

    pub fn list(b: *const Belt) []const Member {
        return b.members[0..b.len];
    }
    /// The joint that stands for the whole belt.
    pub fn head(b: *const Belt) u32 {
        var lowest: u32 = std.math.maxInt(u32);
        for (b.spans[0..b.count]) |id| lowest = @min(lowest, id);
        return lowest;
    }
    pub fn has(b: *const Belt, part: u32) bool {
        return b.indexOf(part) != null;
    }
    pub fn indexOf(b: *const Belt, part: u32) ?usize {
        for (b.list(), 0..) |m, i| if (m.part == part) return i;
        return null;
    }
    pub fn legacy(b: *const Belt) bool {
        return b.base.travel == 0;
    }
    pub fn tension(b: *const Belt) f32 {
        return if (b.base.force > 0) b.base.force else default_tension;
    }
    pub fn engine(b: *const Belt, doc: *const model.Doc) ?usize {
        for (b.list(), 0..) |m, i| {
            const at = doc.index(m.part) orelse continue;
            if (doc.parts.items[at].kind == .engine) return i;
        }
        return null;
    }
    fn add(b: *Belt, m: Member) void {
        if (b.len == max_pulleys or b.has(m.part)) return;
        b.members[b.len] = m;
        b.len += 1;
    }
};

pub fn round(p: model.Part) bool {
    return catalog.info(p.kind).form == .cylinder;
}

pub fn radius(p: model.Part) f32 {
    return if (round(p)) p.size[0] / 2 else device_radius;
}

/// A round part turns about its own axis; another one about whichever of its axes is nearest `towards`.
pub fn axisOf(p: model.Part, towards: v.Vec3) v.Vec3 {
    if (round(p)) return v.rotate(p.rotation, .{ 0, 1, 0 });
    const local = v.rotate(v.conj(p.rotation), towards);
    var k: usize = 0;
    for (1..3) |i| {
        if (@abs(local[i]) > @abs(local[k])) k = i;
    }
    var out: v.Vec3 = .{ 0, 0, 0 };
    out[k] = if (local[k] < 0) -1 else 1;
    return v.rotate(p.rotation, out);
}

fn centre(p: model.Part, m: Member) v.Vec3 {
    return if (round(p)) p.position else v.apply(p.pose(), m.anchor);
}

/// The axis the belt's plane is square to.
pub fn normal(doc: *const model.Doc, b: *const Belt) v.Vec3 {
    for (b.list()) |m| {
        const p = doc.parts.items[doc.index(m.part) orelse continue];
        if (round(p)) return axisOf(p, .{ 0, 1, 0 });
    }
    return v.normalize(sim_mod.Sim.jointAxis(doc, b.base));
}

/// The belt that the joint is a span of.
pub fn of(doc: *const model.Doc, joint: u32) ?Belt {
    const first = for (doc.joints.items) |j| {
        if (j.id == joint and j.kind == .belt) break j;
    } else return null;
    var out: Belt = .{ .base = first };
    if (first.travel == 0) {
        out.add(.{ .part = first.a, .anchor = first.anchor_a });
        out.add(.{ .part = first.b, .anchor = first.anchor_b });
        out.spans[0] = first.id;
        out.count = 1;
        // an open belt: both turn the same way round
        if (doc.index(first.a)) |a| if (doc.index(first.b)) |b| {
            const n = axisOf(doc.parts.items[a], sim_mod.Sim.jointAxis(doc, first));
            out.members[0].back = false;
            out.members[1].back = v.dot(n, axisOf(doc.parts.items[b], n)) < 0;
        };
        return out;
    }

    // back to the start of the run, or once round the loop, then forwards
    var start = first;
    back: for (0..max_pulleys) |_| {
        for (doc.joints.items) |j| {
            if (!sibling(first, j) or j.b != start.a) continue;
            if (j.id == first.id) {
                start = first;
                break :back;
            }
            start = j;
            continue :back;
        }
        break;
    }
    var span = start;
    var closed = false;
    while (out.count < max_pulleys) {
        out.add(.{ .part = span.a, .anchor = span.anchor_a, .back = span.wrap & 1 != 0 });
        out.spans[out.count] = span.id;
        out.count += 1;
        const next = for (doc.joints.items) |j| {
            if (sibling(first, j) and j.a == span.b) break j;
        } else break;
        if (next.id == start.id) {
            closed = true;
            break;
        }
        span = next;
    }
    if (!closed) {
        out.add(.{ .part = span.b, .anchor = span.anchor_b, .back = span.wrap & 2 != 0 });
    } else if (out.len == out.count) {
        // a loop starts at its oldest joint, the pulley picked first
        const oldest = std.mem.indexOfScalar(u32, out.spans[0..out.count], out.head()).?;
        std.mem.rotate(u32, out.spans[0..out.count], oldest);
        std.mem.rotate(Member, out.members[0..out.len], oldest);
    }
    return out;
}

fn sibling(a: model.Joint, b: model.Joint) bool {
    return b.kind == .belt and b.travel == a.travel;
}

/// The joint from member `i` to the next.
fn spanJoint(doc: *const model.Doc, b: *const Belt, i: usize) model.Joint {
    const from = b.members[i];
    const to = b.members[(i + 1) % b.len];
    var j = b.base;
    j.a = from.part;
    j.b = to.part;
    j.anchor_a = from.anchor;
    j.anchor_b = to.anchor;
    j.wrap = @as(u8, @intFromBool(from.back)) | @as(u8, @intFromBool(to.back)) << 1;
    const p = doc.index(from.part);
    const q = doc.index(to.part);
    if (p != null and q != null) {
        j.rest = v.distance(doc.parts.items[p.?].position, doc.parts.items[q.?].position);
        // an engine's belt keeps the gearing that was tuned
        if (b.engine(doc) == null and b.base.travel != 0) j.ratio = radius(doc.parts.items[p.?]) / radius(doc.parts.items[q.?]);
    }
    return j;
}

/// Two pulleys take one joint, more take one from each to the next.
fn spansOf(len: usize) usize {
    return if (len < 2) 0 else if (len == 2) 1 else len;
}

/// Adds the belt as new joints under a new number; returns the first.
pub fn insert(doc: *model.Doc, gpa: std.mem.Allocator, b: Belt) !u32 {
    var made = b;
    if (!b.legacy()) made.base.travel = @floatFromInt(doc.next_id);
    var first: u32 = 0;
    for (0..spansOf(made.len)) |i| {
        const id = try doc.addJoint(gpa, spanJoint(doc, &made, i));
        if (first == 0) first = id;
    }
    return first;
}

pub fn remove(doc: *model.Doc, joint: u32) void {
    const b = of(doc, joint) orelse return doc.removeJoint(joint);
    for (b.spans[0..b.count]) |id| doc.removeJoint(id);
}

/// Takes the part off every belt, which then runs on past where it was.
pub fn dropPart(doc: *model.Doc, part: u32) void {
    while (true) {
        const id = for (doc.joints.items) |j| {
            if (j.kind == .belt and (j.a == part or j.b == part)) break j.id;
        } else return;
        var b = of(doc, id).?;
        const at = b.indexOf(part) orelse return doc.removeJoint(id);
        std.mem.copyForwards(Member, b.members[at .. b.len - 1], b.members[at + 1 .. b.len]);
        b.len -= 1;
        const wanted = @min(spansOf(b.len), b.count);
        for (b.spans[0..wanted], 0..) |span, i| {
            var made = spanJoint(doc, &b, i);
            made.id = span;
            doc.joint(span).?.* = made;
        }
        for (b.spans[wanted..b.count]) |span| doc.removeJoint(span);
    }
}

/// Puts a copy of every belt on the copies of its pulleys; `map` gives the new id of a copied part.
pub fn copy(doc: *model.Doc, gpa: std.mem.Allocator, map: *const std.AutoHashMapUnmanaged(u32, u32), joints: usize) !void {
    for (0..joints) |k| {
        const b = of(doc, doc.joints.items[k].id) orelse continue;
        if (b.head() != doc.joints.items[k].id) continue;
        var made: Belt = .{ .base = b.base };
        for (b.list()) |m| if (map.get(m.part)) |part| made.add(.{ .part = part, .anchor = m.anchor, .back = m.back });
        if (made.len >= 2) _ = try insert(doc, gpa, made);
    }
}

pub const Pulley = struct { part: u32, point: v.Vec3, normal: v.Vec3 };

/// A new belt over the pulleys in order. A pulley the path turns the other way at rides on the back;
/// `flips` has a bit for each pulley the player turned over.
pub fn draft(doc: *const model.Doc, picks: []const Pulley, flips: u16) Belt {
    var b: Belt = .{ .base = .{ .kind = .belt, .a = picks[0].part, .b = 0, .anchor_a = .{ 0, 0, 0 }, .anchor_b = .{ 0, 0, 0 }, .force = default_tension, .travel = 1 } };
    const first = doc.parts.items[doc.index(picks[0].part).?];
    b.base.axis = v.normalize(v.rotate(v.conj(first.rotation), picks[0].normal));
    for (picks) |pick| {
        const p = doc.parts.items[doc.index(pick.part) orelse continue];
        b.add(.{ .part = pick.part, .anchor = if (round(p)) .{ 0, 0, 0 } else v.unapply(p.pose(), pick.point) });
    }

    const n = normal(doc, &b);
    const x, const y = basis(n);
    var at: [max_pulleys][2]f32 = undefined;
    for (b.list(), at[0..b.len]) |m, *flat| {
        const c = centre(doc.parts.items[doc.index(m.part).?], m);
        flat.* = .{ v.dot(c, x), v.dot(c, y) };
    }
    var area: f32 = 0;
    for (0..b.len) |i| {
        const next = (i + 1) % b.len;
        area += (at[i][0] - at[0][0]) * (at[next][1] - at[0][1]) - (at[next][0] - at[0][0]) * (at[i][1] - at[0][1]);
    }
    const way: f32 = if (area < 0) -1 else 1;
    for (b.members[0..b.len], 0..) |*m, i| {
        const before = at[(i + b.len - 1) % b.len];
        const here = at[i];
        const next = at[(i + 1) % b.len];
        const turn = (here[0] - before[0]) * (next[1] - here[1]) - (here[1] - before[1]) * (next[0] - here[0]);
        var side: f32 = if (@abs(turn) > 1e-4) std.math.copysign(@as(f32, 1), turn) else way;
        if (flips & (@as(u16, 1) << @intCast(i)) != 0) side = -side;
        const p = doc.parts.items[doc.index(m.part).?];
        m.back = side * v.dot(n, axisOf(p, n)) < 0;
    }
    return b;
}

fn basis(n: v.Vec3) [2]v.Vec3 {
    const up: v.Vec3 = if (@abs(n[1]) < 0.9) .{ 0, 1, 0 } else .{ 1, 0, 0 };
    const x = v.normalize(v.cross(up, n));
    return .{ x, v.cross(n, x) };
}

/// Where the belt runs: from each pulley a straight span to the next, then an arc round that one.
pub const Path = struct {
    pub const Arc = struct { centre: v.Vec3, radius: f32, start: f32, sweep: f32 };

    len: usize = 0,
    /// span[i] leaves arc[i] and ends on arc[i + 1].
    spans: [max_pulleys][2]v.Vec3 = undefined,
    arcs: [max_pulleys]Arc = undefined,
    x: v.Vec3 = .{ 1, 0, 0 },
    y: v.Vec3 = .{ 0, 1, 0 },

    pub fn on(p: *const Path, i: usize, angle: f32) v.Vec3 {
        const arc = p.arcs[i];
        return v.add(arc.centre, v.add(v.scale(p.x, arc.radius * @cos(angle)), v.scale(p.y, arc.radius * @sin(angle))));
    }
    pub fn wrap(p: *const Path, i: usize) f32 {
        return @abs(p.arcs[i].sweep);
    }
    pub fn length(p: *const Path) f32 {
        var total: f32 = 0;
        for (0..p.len) |i| total += v.distance(p.spans[i][0], p.spans[i][1]) + p.arcs[i].radius * p.wrap(i);
        return total;
    }
    /// The point `distance` along the belt from where it leaves the first pulley.
    pub fn at(p: *const Path, distance: f32) v.Vec3 {
        var left = @mod(distance, @max(p.length(), 1e-3));
        for (0..p.len) |i| {
            const from, const to = p.spans[i];
            const straight = v.distance(from, to);
            if (left <= straight and straight > 0) return v.add(from, v.scale(v.sub(to, from), left / straight));
            left -= straight;
            const next = (i + 1) % p.len;
            const arc = p.arcs[next];
            const curve = arc.radius * p.wrap(next);
            if (left <= curve and curve > 0) return p.on(next, arc.start + arc.sweep * left / curve);
            left -= curve;
        }
        return p.spans[0][0];
    }
};

pub fn path(doc: *const model.Doc, b: *const Belt) Path {
    var out: Path = .{};
    const n = normal(doc, b);
    out.x, out.y = basis(n);
    var flat: [max_pulleys][2]f32 = undefined;
    // radius, with the sign of the way the belt goes round
    var signed: [max_pulleys]f32 = undefined;
    for (b.list()) |m| {
        const p = doc.parts.items[doc.index(m.part) orelse return .{}];
        const c = centre(p, m);
        flat[out.len] = .{ v.dot(c, out.x), v.dot(c, out.y) };
        const side: f32 = if (v.dot(axisOf(p, n), n) < 0) -1 else 1;
        signed[out.len] = radius(p) * side * @as(f32, if (m.back) -1 else 1);
        out.arcs[out.len] = .{ .centre = c, .radius = radius(p), .start = 0, .sweep = 0 };
        out.len += 1;
    }
    var arrive: [max_pulleys]f32 = undefined;
    var leave: [max_pulleys]f32 = undefined;
    for (0..out.len) |i| {
        const j = (i + 1) % out.len;
        const d = [2]f32{ flat[j][0] - flat[i][0], flat[j][1] - flat[i][1] };
        const apart = @max(std.math.hypot(d[0], d[1]), 1e-4);
        const heading = std.math.atan2(d[1], d[0]) - std.math.asin(std.math.clamp((signed[j] - signed[i]) / apart, -1, 1));
        // the tangent point is a quarter turn to the side of the run
        leave[i] = heading - std.math.copysign(@as(f32, std.math.pi / 2.0), signed[i]);
        arrive[j] = heading - std.math.copysign(@as(f32, std.math.pi / 2.0), signed[j]);
    }
    for (0..out.len) |i| {
        const side = std.math.copysign(@as(f32, 1), signed[i]);
        var turn = @mod(side * (leave[i] - arrive[i]), 2 * std.math.pi);
        // a pulley the run only grazes is not wrapped the whole way round
        if (turn > 2 * std.math.pi - 0.05) turn = 0;
        out.arcs[i].start = arrive[i];
        out.arcs[i].sweep = side * turn;
    }
    for (0..out.len) |i| out.spans[i] = .{ out.on(i, leave[i]), out.on((i + 1) % out.len, arrive[(i + 1) % out.len]) };
    return out;
}

/// The middle of the run that leaves the joint's first pulley, for the ray to aim at.
pub fn middle(doc: *const model.Doc, joint: model.Joint) ?v.Vec3 {
    const b = of(doc, joint.id) orelse return null;
    const run = path(doc, &b);
    const i = b.indexOf(joint.a) orelse return null;
    if (i >= run.len) return null;
    return v.scale(v.add(run.spans[i][0], run.spans[i][1]), 0.5);
}

/// Pull the belt can pass between two pulleys: less when it barely wraps one.
pub fn grip(b: *const Belt, wrap_a: f32, wrap_b: f32) f32 {
    return b.tension() * std.math.clamp(@min(wrap_a, wrap_b) / std.math.pi, 0.15, 1);
}

/// +1 or -1: how the bearing's turning shows as the pulley's, about its own axis.
pub fn sense(p: model.Part, n: v.Vec3, bearing_axis: v.Vec3) f32 {
    return if (v.dot(axisOf(p, n), bearing_axis) < 0) -1 else 1;
}

/// Speed of the belt along its path, from the fastest pulley on a bearing.
pub fn speed(g: *Game, b: *const Belt) f32 {
    const n = normal(&g.doc, b);
    var best: f32 = 0;
    for (b.list()) |m| {
        const p = g.doc.parts.items[g.doc.index(m.part) orelse continue];
        const bearing = g.sim.bearingOf(g.sim.bodyOf(&g.doc, m.part)) orelse continue;
        const axis = v.normalize(sim_mod.Sim.jointAxis(&g.doc, (g.doc.joint(bearing.id) orelse continue).*));
        const u = g.sim.world.jointSpeed(bearing.handle) * sense(p, n, axis) * radius(p) * @as(f32, if (m.back) -1 else 1);
        if (@abs(u) > @abs(best)) best = u;
    }
    return best;
}

/// After a physics tick: moves the drawn belts on and notes which ones slip.
pub fn tick(g: *Game) void {
    for (g.sim.joint_states.items) |*state| {
        if (state.kind != .belt) continue;
        const b = of(&g.doc, state.id) orelse continue;
        if (b.head() != state.id) continue;
        state.run = @mod(state.run + speed(g, &b) * g.clock.dt, 1024);
        state.slip = @max(state.slip - g.clock.dt, 0);
        for (g.sim.couplings.items) |c| {
            if (c.belt != state.id or !g.sim.world.isJointValid(c.handle)) continue;
            if (g.sim.world.jointForce(c.handle) > 0.98 * c.limit) state.slip = 0.3;
        }
    }
}
