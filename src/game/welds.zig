//! Weld beads: where they lie, what they hold, and the breaking of those that carry too much.
const std = @import("std");
const phys = @import("../phys.zig");
const v = @import("vec.zig");
const catalog = @import("catalog.zig");
const model = @import("model.zig");
const solid = @import("solid.zig");
const rest = @import("rest.zig");
const fasten = @import("fasten.zig");
const Game = @import("game.zig").Game;
const draw_mod = @import("draw.zig");
const zoom = @import("zoom.zig");
const mesh = @import("../render/scene.zig").mesh;
const Doc = model.Doc;
const Part = model.Part;

/// A line of weld from `from` to `to` in the frame of part `a`; a spot tack has both the same.
pub const Bead = extern struct { a: u32, b: u32, from: v.Vec3, to: v.Vec3 };

pub const max_beads = 4 * model.max_parts;
const throat = 0.004;
/// The length a spot tack counts as, and the shortest drag that draws a line.
pub const tack = 0.01;
/// Welds with less bead than this can give way; longer ones hold their parts as one.
const solid_length = 0.15;
/// How near to where two parts meet the welder takes hold.
pub const reach = 0.04;

pub fn between(b: Bead, x: u32, y: u32) bool {
    return (b.a == x and b.b == y) or (b.a == y and b.b == x);
}

/// Building parts stuck to each other are mortar and screws, not beads.
fn beaded(a: Part, b: Part) bool {
    return !(catalog.info(a.kind).auto_weld and catalog.info(b.kind).auto_weld);
}

/// The outline of the contact of two parts, as two opposite long edges in a's frame.
fn edges(a: Part, b: Part) [2][2]v.Vec3 {
    const center = v.unapply(a.pose(), b.position);
    const extent = v.extents(v.mul(v.conj(a.rotation), b.rotation), b.half());
    var low: v.Vec3 = undefined;
    var high: v.Vec3 = undefined;
    var flat: usize = 0;
    for (a.half(), 0..) |half, i| {
        const from = @max(-half, center[i] - extent[i]);
        const to = @min(half, center[i] + extent[i]);
        low[i] = @min(from, to);
        high[i] = @max(from, to);
        if (high[i] - low[i] < high[flat] - low[flat]) flat = i;
    }
    var x = (flat + 1) % 3;
    var y = (flat + 2) % 3;
    if (high[y] - low[y] > high[x] - low[x]) std.mem.swap(usize, &x, &y);
    var out: [2][2]v.Vec3 = undefined;
    for (&out, [2]f32{ low[y], high[y] }) |*edge, side| {
        for (edge, [2]f32{ low[x], high[x] }) |*end, along| {
            end[flat] = (low[flat] + high[flat]) / 2;
            end[x] = along;
            end[y] = side;
        }
    }
    return out;
}

/// The point where the parts meet that is nearest to `point`, in the world.
pub fn onSeam(a: Part, b: Part, point: v.Vec3) v.Vec3 {
    const at = v.unapply(a.pose(), point);
    const e = edges(a, b);
    const sides = [4][2]v.Vec3{ e[0], e[1], .{ e[0][0], e[1][0] }, .{ e[0][1], e[1][1] } };
    var best: v.Vec3 = e[0][0];
    var nearest = std.math.inf(f32);
    for (sides) |s| {
        const on = closest(s[0], s[1], at);
        if (v.distance(at, on) >= nearest) continue;
        nearest = v.distance(at, on);
        best = on;
    }
    return v.apply(a.pose(), best);
}

pub fn closest(from: v.Vec3, to: v.Vec3, point: v.Vec3) v.Vec3 {
    const along = v.sub(to, from);
    const t = std.math.clamp(v.dot(v.sub(point, from), along) / @max(v.dot(along, along), 1e-9), 0, 1);
    return v.add(from, v.scale(along, t));
}

/// The two ends of a bead in the world.
pub fn ends(d: *const Doc, b: Bead) ?[2]v.Vec3 {
    const p = d.parts.items[d.index(b.a) orelse return null];
    return .{ v.apply(p.pose(), b.from), v.apply(p.pose(), b.to) };
}

/// Whether something of its own holds the pair: beads or fasteners.
pub fn has(d: *const Doc, a: u32, b: u32) bool {
    return beadedPair(d, a, b) or fasten.has(d, a, b);
}

pub fn beadedPair(d: *const Doc, a: u32, b: u32) bool {
    for (d.beads.items) |bead| if (between(bead, a, b)) return true;
    return false;
}

/// Adds a bead between two parts from points in the world, welding them if they were not.
pub fn lay(d: *Doc, gpa: std.mem.Allocator, a: u32, b: u32, from: v.Vec3, to: v.Vec3) !void {
    if (d.beads.items.len >= max_beads) return error.TooManyParts;
    const p = d.parts.items[d.index(a) orelse return];
    // a part welded before by other means keeps what held it
    if (d.welded(a, b) and !has(d, a, b)) try default(d, gpa, a, b);
    try d.weld(gpa, a, b);
    try d.beads.append(gpa, .{ .a = a, .b = b, .from = v.unapply(p.pose(), from), .to = v.unapply(p.pose(), to) });
}

/// A full seam along both long edges of the contact.
fn default(d: *Doc, gpa: std.mem.Allocator, a: u32, b: u32) !void {
    const p = d.parts.items[d.index(a) orelse return];
    const q = d.parts.items[d.index(b) orelse return];
    if (!beaded(p, q)) return;
    for (edges(p, q)) |e| try d.beads.append(gpa, .{ .a = a, .b = b, .from = e[0], .to = e[1] });
}

/// A bead of a part about to be cut, with its ends in the world.
pub const Carried = struct { other: u32, ends: [2]v.Vec3 };

/// Takes the beads of a part off before its shape and frame change.
pub fn lift(d: *Doc, gpa: std.mem.Allocator, id: u32) !std.ArrayList(Carried) {
    var out: std.ArrayList(Carried) = .empty;
    errdefer out.deinit(gpa);
    var i: usize = 0;
    while (i < d.beads.items.len) {
        const b = d.beads.items[i];
        if (b.a != id and b.b != id) {
            i += 1;
            continue;
        }
        if (ends(d, b)) |e| try out.append(gpa, .{ .other = if (b.a == id) b.b else b.a, .ends = e });
        _ = d.beads.orderedRemove(i);
    }
    return out;
}

/// Puts them on whichever of the two pieces is nearer and still welded to the other part.
pub fn drop(d: *Doc, gpa: std.mem.Allocator, first: u32, second: u32, carried: []const Carried) !void {
    for (carried) |c| {
        const middle = v.scale(v.add(c.ends[0], c.ends[1]), 0.5);
        var piece: u32 = 0;
        var nearest = std.math.inf(f32);
        for ([2]u32{ first, second }) |id| {
            const p = d.parts.items[d.index(id) orelse continue];
            const distance = v.boxDistance(p.pose(), p.half(), middle);
            if (distance >= nearest or !d.welded(id, c.other)) continue;
            nearest = distance;
            piece = id;
        }
        if (piece == 0) continue;
        const p = d.parts.items[d.index(piece).?];
        try d.beads.append(gpa, .{ .a = piece, .b = c.other, .from = v.unapply(p.pose(), c.ends[0]), .to = v.unapply(p.pose(), c.ends[1]) });
    }
}

/// Copies the beads between parts that `map` renames.
pub fn copy(d: *Doc, gpa: std.mem.Allocator, map: anytype) !void {
    const count = d.beads.items.len;
    for (0..count) |i| {
        const b = d.beads.items[i];
        const a = map.get(b.a) orelse continue;
        const other = map.get(b.b) orelse continue;
        try d.beads.append(gpa, .{ .a = a, .b = other, .from = b.from, .to = b.to });
    }
}

/// Gives every weld its beads, drops those whose weld is gone and puts strays back on the seam.
pub fn tidy(d: *Doc, gpa: std.mem.Allocator) !void {
    var pairs: std.AutoHashMapUnmanaged(u64, bool) = .empty;
    defer pairs.deinit(gpa);
    for (d.welds.items) |w| try pairs.put(gpa, key(w.a, w.b), false);
    var i: usize = 0;
    while (i < d.beads.items.len) {
        const b = &d.beads.items[i];
        const found = pairs.getPtr(key(b.a, b.b)) orelse {
            _ = d.beads.orderedRemove(i);
            continue;
        };
        const p = d.parts.items[d.index(b.a) orelse continue];
        const q = d.parts.items[d.index(b.b) orelse continue];
        for ([2]*v.Vec3{ &b.from, &b.to }) |end| {
            const world = v.apply(p.pose(), end.*);
            if (v.boxDistance(p.pose(), p.half(), world) < 0.02 and v.boxDistance(q.pose(), q.half(), world) < 0.02) continue;
            end.* = v.unapply(p.pose(), onSeam(p, q, world));
        }
        found.* = true;
        i += 1;
    }
    for (d.welds.items) |w| if (pairs.get(key(w.a, w.b)) == false and !fasten.has(d, w.a, w.b)) try default(d, gpa, w.a, w.b);
}

fn key(a: u32, b: u32) u64 {
    return @as(u64, @min(a, b)) << 32 | @max(a, b);
}

/// What the beads of one weld are together.
pub const Section = struct {
    length: f32 = 0,
    /// Middle of the beads, in the world.
    centre: v.Vec3 = .{ 0, 0, 0 },
    /// Newtons, and the Pa of the weaker material.
    force: f32 = 0,
    stress: f32 = 0,

    pub fn breakable(s: Section) bool {
        return s.length > 0 and s.length < solid_length;
    }
};

fn lengthOf(e: [2]v.Vec3) f32 {
    return @max(v.distance(e[0], e[1]), tack);
}

pub fn section(d: *const Doc, a: u32, b: u32) Section {
    var out: Section = .{};
    for (d.beads.items) |bead| {
        if (!between(bead, a, b)) continue;
        const e = ends(d, bead) orelse continue;
        const l = lengthOf(e);
        out.centre = v.add(out.centre, v.scale(v.add(e[0], e[1]), l / 2));
        out.length += l;
    }
    const p = d.parts.items[d.index(a) orelse return .{}];
    const q = d.parts.items[d.index(b) orelse return .{}];
    out.stress = 1e6 * @min(catalog.material(p.material).tension, catalog.material(q.material).tension);
    out.force = out.stress * throat * out.length;
    if (out.length > 0) out.centre = v.scale(out.centre, 1 / out.length);
    var centre = v.scale(out.centre, out.force);
    for (d.fasteners.items) |f| {
        if (!((f.a == a and f.b == b) or (f.a == b and f.b == a))) continue;
        const held = fasten.capacity(d, f);
        centre = v.add(centre, v.scale(fasten.head(d, f) orelse continue, held));
        out.force += held;
    }
    if (out.force > 0) out.centre = v.scale(centre, 1 / out.force);
    return out;
}

/// The torque about `axis` that the beads hold: little about a single bead's own line, much across a wide pattern.
pub fn moment(d: *const Doc, a: u32, b: u32, s: Section, axis: v.Vec3) f32 {
    var second: f32 = 0;
    var far: f32 = throat / 2.0;
    for (d.beads.items) |bead| {
        if (!between(bead, a, b)) continue;
        const e = ends(d, bead) orelse continue;
        const middle = v.sub(v.scale(v.add(e[0], e[1]), 0.5), s.centre);
        var line = v.sub(e[1], e[0]);
        if (v.length(line) < tack) line = v.scale(v.normalize(v.cross(axis, .{ 0.31, 0.87, 0.39 })), tack);
        const lever = off(middle, axis);
        const span = off(line, axis);
        const l = lengthOf(e);
        second += l * (v.dot(lever, lever) + v.dot(span, span) / 12 + throat * throat / 4.0);
        for ([2]f32{ -0.5, 0.5 }) |end| far = @max(far, v.length(v.add(lever, v.scale(span, end))) + throat / 2.0);
    }
    var pattern = s.stress * throat * second / far;
    for (d.fasteners.items) |f| {
        if (!((f.a == a and f.b == b) or (f.a == b and f.b == a))) continue;
        const at = fasten.head(d, f) orelse continue;
        pattern += fasten.capacity(d, f) * (v.length(off(v.sub(at, s.centre), axis)) + fasten.diameter(f));
    }
    return pattern;
}

/// The part of `x` square to the unit `axis`.
fn off(x: v.Vec3, axis: v.Vec3) v.Vec3 {
    return v.sub(x, v.scale(axis, v.dot(x, axis)));
}

/// Plain structure: nothing that drives, powers or is sat on.
fn plain(k: catalog.Kind) bool {
    return switch (k) {
        .beam, .plate, .block, .rod, .pipe, .ball, .weight, .sheet, .knuckle => true,
        else => false,
    };
}

/// Marks in `out`, by weld, those that can give way: short ones that hold on plain, unjointed structure.
/// Machine code takes a welded body for one machine, so a side with joints or works never comes loose.
pub fn breakable(d: *const Doc, gpa: std.mem.Allocator, out: *std.ArrayList(bool)) !void {
    try out.resize(gpa, d.welds.items.len);
    @memset(out.items, false);
    var side: std.ArrayList(u32) = .empty;
    defer side.deinit(gpa);
    var seen: std.AutoHashMapUnmanaged(u32, void) = .empty;
    defer seen.deinit(gpa);
    for (d.welds.items, 0..) |w, i| {
        if (!section(d, w.a, w.b).breakable()) continue;
        for ([2]u32{ w.a, w.b }, [2]u32{ w.b, w.a }) |start, stop| {
            side.clearRetainingCapacity();
            seen.clearRetainingCapacity();
            try side.append(gpa, start);
            try seen.put(gpa, start, {});
            var at: usize = 0;
            const loose = walk: while (at < side.items.len) : (at += 1) {
                const id = side.items[at];
                const p = d.parts.items[d.index(id) orelse continue];
                if (!plain(p.kind)) break :walk false;
                for (d.joints.items) |j| if (j.a == id or j.b == id) break :walk false;
                for (d.welds.items, 0..) |other, k| {
                    if (k == i or (other.a != id and other.b != id)) continue;
                    const next = if (other.a == id) other.b else other.a;
                    // held by another way too, so this one alone lets nothing go
                    if (next == stop) break :walk false;
                    if ((try seen.getOrPut(gpa, next)).found_existing) continue;
                    try side.append(gpa, next);
                }
            } else true;
            if (loose) out.items[i] = true;
        }
    }
}

/// A weld that holds two bodies together while the game runs.
pub const Held = struct { a: u32, b: u32, handle: phys.Joint, over: f32 = 0, share: f32 = 0 };

/// Breaks the welds that carry more than their beads hold.
pub fn tick(g: *Game) void {
    var i: usize = 0;
    while (i < g.sim.held.items.len) {
        const h = &g.sim.held.items[i];
        const s = section(&g.doc, h.a, h.b);
        const force = g.sim.world.jointForce(h.handle);
        const torque = g.sim.world.jointTorque(h.handle);
        const twist = v.length(torque);
        const turning: f32 = if (twist > 0.01) twist / moment(&g.doc, h.a, h.b, s, v.scale(torque, 1 / twist)) else 0;
        h.share = force / @max(s.force, 1) + turning;
        h.over = if (h.share > 1) h.over + g.clock.dt else 0;
        // a brief spike may be the solver settling
        if (h.over < 0.025 - 1e-5) {
            i += 1;
            continue;
        }
        g.sim.world.destroyJoint(h.handle);
        g.doc.removeWeld(h.a, h.b);
        _ = g.sim.held.swapRemove(i);
        g.puffs.add(.{ .at = s.centre, .color = .{ 1, 0.6, 0.2 }, .start = g.time, .glow = 4 });
        g.say("A weld broke", .{});
        g.pulse(1, 0.6, 0.06);
    }
}

/// The beads as little rounded ridges, and the one being drawn.
pub fn draw(g: *Game) void {
    const look: @import("../render/scene.zig").Material = .{ .color = .{ 0.62, 0.6, 0.55, 1 }, .metallic = 1, .roughness = 0.55 };
    for (g.doc.beads.items) |b| {
        const e = ends(&g.doc, b) orelse continue;
        g.view.zoom = zoom.of(g, b.a);
        ridge(g, e, look);
    }
    for (g.rigid.plainSeams(g)) |b| {
        const e = ends(&g.doc, b) orelse continue;
        g.view.zoom = zoom.of(g, b.a);
        ridge(g, e, look);
    }
    if (g.state.laying) |l| {
        g.view.zoom = zoom.of(g, l.a);
        ridge(g, .{ l.from, l.to }, draw_mod.glow(.{ 1, 0.75, 0.3 }, 5));
    }
    g.view.zoom = null;
}

fn ridge(g: *Game, e: [2]v.Vec3, look: @import("../render/scene.zig").Material) void {
    const length = v.distance(e[0], e[1]);
    if (length >= tack) g.view.bar(mesh.cylinder, e[0], e[1], 0.011, look);
    g.view.at(mesh.sphere, .{ .position = e[0] }, @splat(if (length < tack) 0.016 else 0.011), look);
    if (length >= tack) g.view.at(mesh.sphere, .{ .position = e[1] }, @splat(0.011), look);
}

/// A bead being drawn while the trigger is down.
pub const Laying = struct { a: u32, b: u32, from: v.Vec3, to: v.Vec3 };

/// The part that meets `id` nearest to `point`, and the point on their seam.
fn partner(g: *Game, id: u32, point: v.Vec3) ?struct { part: u32, at: v.Vec3 } {
    const p = g.doc.part(id) orelse return null;
    var found: u32 = 0;
    var at: v.Vec3 = undefined;
    var nearest: f32 = reach;
    for (g.doc.parts.items) |q| {
        if (q.id == id or !solid.touches(p.*, q, 0.006)) continue;
        const on = onSeam(p.*, q, point);
        if (v.distance(on, point) >= nearest) continue;
        nearest = v.distance(on, point);
        found = q.id;
        at = on;
    }
    return if (found == 0) null else .{ .part = found, .at = at };
}

/// The welder: the trigger tacks a seam, and a drag along it draws a line.
pub fn weld(g: *Game, hand: usize) !void {
    const h = &g.hands[hand];
    if (g.state.laying) |*l| {
        const a = g.doc.part(l.a);
        const b = g.doc.part(l.b);
        if (a == null or b == null) {
            g.state.laying = null;
            return;
        }
        if (h.trigger_down) {
            if (h.aim.what == .part and (h.aim.part == l.a or h.aim.part == l.b)) {
                const on = onSeam(a.?.*, b.?.*, h.aim.point);
                if (v.distance(on, h.aim.point) < 2 * reach) l.to = on;
            }
            g.pulse(hand, 0.25, 0.02);
            return;
        }
        const line = l.*;
        g.state.laying = null;
        try g.remember();
        const drawn = v.distance(line.from, line.to) >= tack;
        try lay(&g.doc, g.gpa, line.a, line.b, line.from, if (drawn) line.to else line.from);
        try g.sync();
        g.wakeAll();
        g.welded();
        g.sound(.{ .kind = .weld, .position = line.from });
        @import("fx.zig").bead(g, line.from, if (drawn) line.to else line.from);
        return;
    }
    if (!h.triggerPressed() or h.aim.what != .part) return;
    const found = partner(g, h.aim.part, h.aim.point) orelse return g.say("Aim where two parts meet", .{});
    g.state.laying = .{ .a = h.aim.part, .b = found.part, .from = found.at, .to = found.at };
}

/// The welds that stay rigid, and what hangs on each: the parts on either side of it.
pub const Rigid = struct {
    generation: ?u32 = null,
    wait: f32 = 0,
    sides: std.ArrayList(Side) = .empty,
    members: std.ArrayList(u32) = .empty,
    /// Seams to draw for the welds that came without beads, as those of a ready-made machine.
    seams: std.ArrayList(Bead) = .empty,
    seen: ?u32 = null,

    fn plainSeams(r: *Rigid, g: *Game) []const Bead {
        if (r.seen == g.sim.generation) return r.seams.items;
        r.seen = g.sim.generation;
        r.seams.clearRetainingCapacity();
        const d = &g.doc;
        for (d.welds.items) |w| {
            const p = d.parts.items[d.index(w.a) orelse continue];
            const q = d.parts.items[d.index(w.b) orelse continue];
            if ((catalog.info(p.kind).anchored and catalog.info(q.kind).anchored) or has(d, w.a, w.b)) continue;
            for (edges(p, q)) |e| r.seams.append(g.gpa, .{ .a = w.a, .b = w.b, .from = e[0], .to = e[1] }) catch return r.seams.items;
        }
        return r.seams.items;
    }

    pub const Side = struct { a: u32, b: u32, first: [2]u32, len: [2]u32, over: u8 = 0, share: f32 = 0 };

    pub fn deinit(r: *Rigid, gpa: std.mem.Allocator) void {
        r.sides.deinit(gpa);
        r.seams.deinit(gpa);
        r.members.deinit(gpa);
    }

    /// Finds the welds that are the only thing holding two groups together.
    fn refresh(r: *Rigid, g: *Game) !void {
        const gpa = g.gpa;
        const d = &g.doc;
        r.sides.clearRetainingCapacity();
        r.members.clearRetainingCapacity();
        var near: std.AutoHashMapUnmanaged(u32, std.ArrayList(u32)) = .empty;
        defer {
            var it = near.valueIterator();
            while (it.next()) |list| list.deinit(gpa);
            near.deinit(gpa);
        }
        for (d.welds.items) |x| for ([2][2]u32{ .{ x.a, x.b }, .{ x.b, x.a } }) |e| {
            const found = try near.getOrPutValue(gpa, e[0], .empty);
            try found.value_ptr.append(gpa, e[1]);
        };
        var seen: std.AutoHashMapUnmanaged(u32, void) = .empty;
        defer seen.deinit(gpa);
        for (d.welds.items) |x| {
            // short welds on plain structure are real joints already, see `breakable`
            if (!has(d, x.a, x.b) or g.sim.bodyOf(d, x.a) != g.sim.bodyOf(d, x.b)) continue;
            var side: Side = .{ .a = x.a, .b = x.b, .first = undefined, .len = undefined };
            const mark = r.members.items.len;
            const alone = for ([2]u32{ x.a, x.b }, [2]u32{ x.b, x.a }, 0..) |start, stop, k| {
                seen.clearRetainingCapacity();
                side.first[k] = @intCast(r.members.items.len);
                try r.members.append(gpa, start);
                try seen.put(gpa, start, {});
                var at: usize = side.first[k];
                const joined = walk: while (at < r.members.items.len) : (at += 1) {
                    const id = r.members.items[at];
                    for (near.get(id).?.items) |next| {
                        if (id == start and next == stop) continue;
                        if (next == stop) break :walk true;
                        if ((try seen.getOrPut(gpa, next)).found_existing) continue;
                        try r.members.append(gpa, next);
                    }
                } else false;
                if (joined) break false;
                side.len[k] = @intCast(r.members.items.len - side.first[k]);
            } else true;
            if (alone) try r.sides.append(gpa, side) else r.members.items.len = mark;
        }
    }
};

/// Ticks between looks at the rigid welds.
const look_every = 6;

/// Breaks rigid welds too: the load through one is estimated from what hangs on the lighter loaded side.
pub fn strain(g: *Game) void {
    const r = &g.rigid;
    if (r.generation != g.sim.generation) {
        r.generation = g.sim.generation;
        r.refresh(g) catch return;
    }
    r.wait += g.clock.dt;
    if (r.wait < 0.05 - 1e-5) return;
    r.wait = 0;
    for (r.sides.items) |*side| {
        const body = g.sim.bodyOf(&g.doc, side.a);
        if (body == .world or !g.doc.welded(side.a, side.b)) continue;
        const k = g.sim.assembly_by_body.get(body) orelse continue;
        const anchored = g.sim.assemblies.items[k].anchored;
        // on a standing structure only its own weight hangs, on a moving one the knocks too
        const felt: f32 = if (anchored) 9.81 else g.stress.felt[k];
        const s = section(&g.doc, side.a, side.b);
        var share = std.math.inf(f32);
        var centre = s.centre;
        for (0..2) |half| {
            var force: f32 = 0;
            var lever: v.Vec3 = .{ 0, 0, 0 };
            var twist: f32 = 0;
            var held = false;
            // what lies on its partner is borne by it, and only a knock of over 2 g lifts it off
            const other = g.doc.part(if (half == 0) side.b else side.a) orelse continue;
            const borne = for (r.members.items[side.first[half]..][0..side.len[half]]) |id| {
                if (g.doc.part(id)) |p| if (rest.on(p.*, other.*)) break true;
            } else false;
            const pull_of = if (borne) @max(felt - 2 * 9.81, 0) else felt;
            for (r.members.items[side.first[half]..][0..side.len[half]]) |id| {
                const i = g.doc.index(id) orelse continue;
                const p = g.doc.parts.items[i];
                held = held or p.pinned;
                const weight = p.mass() * pull_of + if (borne) 0 else g.rest.force[i];
                force += weight;
                lever = v.add(lever, v.scale(v.sub(p.position, s.centre), weight));
                for (g.doc.joints.items) |j| {
                    if (model.jointInfo(j.kind).link or (j.a != id and j.b != id)) continue;
                    const state = g.sim.jointState(j.id) orelse continue;
                    if (!g.sim.world.isJointValid(state.handle)) continue;
                    const pull = g.sim.world.jointForce(state.handle);
                    const at = @TypeOf(g.sim).anchors(&g.doc, j)[if (j.a == id) 0 else 1];
                    force += pull;
                    twist += pull * v.distance(at, s.centre);
                }
            }
            // a pinned side is held by the world, so the other one says what the weld carries
            if (held) continue;
            if (force <= 0) {
                share = 0;
                continue;
            }
            const out = v.scale(lever, 1 / force);
            // weight turns about the level axis square to its arm
            var axis = v.cross(out, .{ 0, 1, 0 });
            const across = v.length(axis);
            axis = if (across > 1e-4) v.scale(axis, 1 / across) else .{ 1, 0, 0 };
            const turning = force * across + twist;
            const used = force / @max(s.force, 1) + turning / @max(moment(&g.doc, side.a, side.b, s, axis), 0.1);
            if (used < share) {
                share = used;
                centre = s.centre;
            }
        }
        side.share = if (share < std.math.inf(f32)) share else 0;
        side.over = if (side.share > 1) side.over + 1 else 0;
        if (side.over < 2) continue;
        g.doc.removeWeld(side.a, side.b);
        g.sync() catch {};
        g.wakeAll();
        g.puffs.add(.{ .at = centre, .color = .{ 1, 0.6, 0.2 }, .start = g.time, .glow = 4 });
        g.say("A weld broke", .{});
        g.pulse(1, 0.6, 0.06);
        return;
    }
}

const starter = @import("starter.zig");

/// A steel arm held out from a pinned post by one weld of the given length.
fn arm(g: *Game, bead: f32) ![2]u32 {
    const post = try starter.add(g, .block, .{ 0, 2, 0 }, .{ .size = .{ 0.1, 0.1, 0.1 }, .material = .steel });
    g.doc.part(post).?.pinned = true;
    const beam = try starter.add(g, .block, .{ 0.55, 2, 0 }, .{ .size = .{ 1.0, 0.05, 0.05 }, .material = .steel });
    try lay(&g.doc, g.gpa, post, beam, .{ 0.05, 2.025, -bead / 2 }, .{ 0.05, 2.025, bead / 2 });
    g.frozen = false;
    g.sim.loose = true;
    try g.sync();
    return .{ post, beam };
}

test "a tack gives way under a long arm, a full seam holds it" {
    const gpa = std.testing.allocator;
    for ([2]f32{ 0, 0.3 }, [2]bool{ false, true }) |bead, holds| {
        const g = try Game.init(gpa, std.testing.io, .{ .starter = false });
        defer g.deinit();
        const ids = try arm(g, bead);
        for (0..240) |_| g.clock.step(g, phys.tick);
        try std.testing.expectEqual(holds, g.doc.welded(ids[0], ids[1]));
        try std.testing.expectEqual(holds, g.doc.part(ids[1]).?.position[1] > 1.9);
    }
}

test "a tack holds a small part" {
    const gpa = std.testing.allocator;
    const g = try Game.init(gpa, std.testing.io, .{ .starter = false });
    defer g.deinit();
    const post = try starter.add(g, .block, .{ 0, 2, 0 }, .{ .size = .{ 0.1, 0.1, 0.1 }, .material = .steel });
    g.doc.part(post).?.pinned = true;
    const small = try starter.add(g, .block, .{ 0.1, 2, 0 }, .{ .size = .{ 0.1, 0.05, 0.05 }, .material = .steel });
    try lay(&g.doc, gpa, post, small, .{ 0.05, 2.025, 0 }, .{ 0.05, 2.025, 0 });
    g.frozen = false;
    g.sim.loose = true;
    try g.sync();
    for (0..240) |_| g.clock.step(g, phys.tick);
    try std.testing.expect(g.doc.welded(post, small));
    try std.testing.expect(g.doc.part(small).?.position[1] > 1.98);
}

test "beads survive a save, and welds from before them get seams" {
    const gpa = std.testing.allocator;
    var d: Doc = .{};
    defer d.deinit(gpa);
    const a = try d.addPart(gpa, Part.init(.block, .{ 0, 1, 0 }));
    var other = Part.init(.block, .{ 0, 1, 0 });
    other.position[0] = other.size[0];
    const b = try d.addPart(gpa, other);
    try d.weld(gpa, a, b);
    const old = try d.serialize(gpa);
    defer gpa.free(old);
    try d.deserialize(gpa, old);
    try tidy(&d, gpa);
    // building blocks take no beads; anything else does
    d.part(a).?.kind = .wheel;
    try tidy(&d, gpa);
    try std.testing.expectEqual(@as(usize, 2), d.beads.items.len);
    const saved = try d.serialize(gpa);
    defer gpa.free(saved);
    d.clear(gpa);
    try d.deserialize(gpa, saved);
    try std.testing.expectEqual(@as(usize, 2), d.beads.items.len);
    d.removeWeld(a, b);
    try std.testing.expectEqual(@as(usize, 0), d.beads.items.len);
}

test "a long weld gives way too, also where the far side carries a wheel" {
    const gpa = std.testing.allocator;
    for ([2]f32{ 1, 400 }, [2]bool{ true, false }) |load, holds| {
        const g = try Game.init(gpa, std.testing.io, .{ .starter = false });
        defer g.deinit();
        const post = try starter.add(g, .block, .{ 0, 2, 0 }, .{ .size = .{ 0.2, 0.2, 0.2 }, .material = .wood });
        g.doc.part(post).?.pinned = true;
        const beam = try starter.add(g, .block, .{ 0.6, 2, 0 }, .{ .size = .{ 1.0, 0.1, 0.1 }, .material = .wood });
        const wheel = try starter.add(g, .small_wheel, .{ 1.2, 2, 0 }, .{});
        g.doc.part(wheel).?.size = .{ 0.2, 0.1, 0.2 };
        try g.sync();
        _ = try @import("tools.zig").connect(g, .hinge, .{ .part = beam, .point = .{ 1.1, 2, 0 }, .normal = .{ 1, 0, 0 } }, .{ .part = wheel, .point = .{ 1.2, 2, 0 }, .normal = .{ 1, 0, 0 } });
        // 18 cm of bead: longer than what comes loose as a joint of its own
        try lay(&g.doc, gpa, post, beam, .{ 0.1, 2.05, -0.045 }, .{ 0.1, 2.05, 0.045 });
        try lay(&g.doc, gpa, post, beam, .{ 0.1, 1.95, -0.045 }, .{ 0.1, 1.95, 0.045 });
        g.doc.part(beam).?.material = if (load > 100) .lead else .wood;
        if (load > 100) g.doc.part(beam).?.size = .{ 1.0, 0.4, 0.4 };
        try g.sync();
        for (0..60) |_| g.clock.step(g, phys.tick);
        try std.testing.expectEqual(holds, g.doc.welded(post, beam));
    }
}
