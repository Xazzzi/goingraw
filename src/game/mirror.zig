//! Repeats each build-mode edit across planes through a base part, and around its Y axis. It compares
//! the world before and after an edit, so tools need no code of their own for it.
const std = @import("std");
const v = @import("vec.zig");
const model = @import("model.zig");
const paint = @import("paint.zig");
const belt = @import("belt.zig");
const welds_mod = @import("welds.zig");
const fasten = @import("fasten.zig");
const draw_mod = @import("draw.zig");
const scene = @import("../render/scene.zig");
const Game = @import("game.zig").Game;

pub const max_radial = 12;

pub const State = struct {
    /// The part that carries the planes and the radial axis; 0 is off.
    base: u32 = 0,
    /// Planes square to the base's x, y and z.
    planes: [3]bool = @splat(false),
    radial: u8 = 1,
    /// The world as it was before the edits that are not repeated yet.
    pending: ?[]u8 = null,

    pub fn active(s: State) bool {
        return s.base != 0 and (s.radial > 1 or s.planes[0] or s.planes[1] or s.planes[2]);
    }

    pub fn drop(s: *State, gpa: std.mem.Allocator) void {
        if (s.pending) |p| gpa.free(p);
        s.pending = null;
    }
};

const axes = [3]v.Vec3{ .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 } };

/// One of the places the base repeats things to.
const Image = struct {
    origin: v.Vec3,
    frame: v.Quat,
    flips: [3]bool,
    angle: f32,

    fn odd(m: Image) bool {
        return (@intFromBool(m.flips[0]) ^ @intFromBool(m.flips[1]) ^ @intFromBool(m.flips[2])) != 0;
    }
    fn vector(m: Image, d: v.Vec3) v.Vec3 {
        var local = v.rotate(v.conj(m.frame), d);
        for (0..3) |i| if (m.flips[i]) {
            local[i] = -local[i];
        };
        return v.rotate(m.frame, v.rotate(v.axisAngle(axes[1], m.angle), local));
    }
    fn point(m: Image, p: v.Vec3) v.Vec3 {
        return v.add(m.origin, m.vector(v.sub(p, m.origin)));
    }

    /// The part's own axis that a mirrored image flips, null for a plain turn.
    fn across(m: Image, p: model.Part) ?usize {
        if (!m.odd()) return null;
        var normal: usize = 0;
        while (!m.flips[normal]) normal += 1;
        const way = v.rotate(m.frame, axes[normal]);
        var flip: usize = 0;
        for (1..3) |i| {
            if (@abs(v.dot(v.rotate(p.rotation, axes[i]), way)) > @abs(v.dot(v.rotate(p.rotation, axes[flip]), way))) flip = i;
        }
        return flip;
    }

    /// The part as seen in this image. A mirrored shape is flipped in the part's own frame too.
    fn part(m: Image, p: model.Part) model.Part {
        var out = p;
        out.position = m.point(p.position);
        var columns: [3]v.Vec3 = undefined;
        for (0..3) |i| columns[i] = v.rotate(p.rotation, axes[i]);
        if (m.across(p)) |flip| {
            columns[flip] = v.scale(columns[flip], -1);
            for (out.planes[0..out.plane_count]) |*plane| plane[flip] = -plane[flip];
            for (out.bevels[0..out.bevel_count]) |*plane| plane[flip] = -plane[flip];
            for (out.holes[0..out.hole_count]) |*hole| hole.center[flip] = -hole.center[flip];
            out.angle = -out.angle;
        }
        out.rotation = orientation(m.vector(columns[0]), m.vector(columns[1]));
        return out;
    }
};

/// The turn that takes x to `x` and y to `y`.
fn orientation(x: v.Vec3, y: v.Vec3) v.Quat {
    const first = v.fromTo(axes[0], x);
    const moved = v.rotate(first, axes[1]);
    const second = v.axisAngle(x, std.math.atan2(v.dot(v.cross(moved, y), x), v.dot(moved, y)));
    return v.unit(v.mul(second, first));
}

fn images(s: State, base: model.Part, out: *[8 * max_radial]Image) []Image {
    var n: usize = 0;
    for (0..8) |mask| {
        var flips: [3]bool = undefined;
        var wanted = true;
        for (0..3) |i| {
            flips[i] = mask & (@as(usize, 1) << @intCast(i)) != 0;
            if (flips[i] and !s.planes[i]) wanted = false;
        }
        if (!wanted) continue;
        for (0..s.radial) |k| {
            if (mask == 0 and k == 0) continue;
            const turn = std.math.tau * @as(f32, @floatFromInt(k)) / @as(f32, @floatFromInt(s.radial));
            out[n] = .{ .origin = base.position, .frame = base.rotation, .flips = flips, .angle = turn };
            n += 1;
        }
    }
    return out[0..n];
}

/// The part of `doc` that already stands where `want` would.
fn matching(doc: *const model.Doc, want: model.Part) ?u32 {
    const extent = v.extents(want.rotation, want.half());
    for (doc.parts.items) |p| {
        if (p.kind != want.kind or v.distance(p.position, want.position) > 0.02) continue;
        if (v.distance(v.extents(p.rotation, p.half()), extent) < 0.02) return p.id;
    }
    return null;
}

/// The part that `id` of `doc` repeats to; the base repeats to itself.
fn twin(s: State, doc: *model.Doc, m: Image, id: u32) ?u32 {
    if (id == s.base) return id;
    const p = doc.part(id) orelse return null;
    return matching(doc, m.part(p.*));
}

fn crowded(doc: *const model.Doc, p: model.Part) bool {
    var half = p.half();
    for (&half) |*h| h.* -= @min(0.01, 0.4 * h.*);
    for (doc.parts.items) |other| if (v.boxesTouch(p.pose(), half, other.pose(), other.half(), 0)) return true;
    return false;
}

fn jointBetween(doc: *const model.Doc, kind: model.JointKind, a: u32, b: u32) ?model.Joint {
    for (doc.joints.items) |j| if (j.kind == kind and j.a == a and j.b == b) return j;
    return null;
}

fn imageJoint(m: Image, doc: *model.Doc, j: model.Joint, a: u32, b: u32) ?model.Joint {
    var out = j;
    out.a = a;
    out.b = b;
    const to_b = (doc.part(b) orelse return null).pose();
    out.anchor_b = v.unapply(to_b, m.point(v.apply((doc.part(j.b) orelse return null).pose(), j.anchor_b)));
    if (j.a == 0) {
        out.anchor_a = m.point(j.anchor_a);
        out.axis = m.vector(j.axis);
        if (m.odd()) out.axis = v.scale(out.axis, -1);
        return out;
    }
    const from = (doc.part(j.a) orelse return null).pose();
    const to = (doc.part(a) orelse return null).pose();
    out.anchor_a = v.unapply(to, m.point(v.apply(from, j.anchor_a)));
    // an axis of turning flips over in a mirror, so that a mirrored motor drives the same way
    var axis = m.vector(v.rotate(from.rotation, j.axis));
    if (m.odd()) axis = v.scale(axis, -1);
    out.axis = v.rotate(v.conj(to.rotation), axis);
    return out;
}

fn flipped(p: v.Vec3, axis: ?usize) v.Vec3 {
    var out = p;
    if (axis) |i| out[i] = -out[i];
    return out;
}

fn samePaint(a: *const paint.Layers, a_part: u32, b: *const paint.Layers, b_part: u32) bool {
    const coats = a.coatsOf(a_part);
    const others = b.coatsOf(b_part);
    if (coats.len != others.len) return false;
    for (coats, others) |x, y| if (x.face != y.face or !std.mem.eql(u8, x.texels, y.texels)) return false;
    const decals = a.decalsOf(a_part);
    const more = b.decalsOf(b_part);
    if (decals.len != more.len) return false;
    for (decals, more) |x, y| {
        var moved = y;
        moved.part = x.part;
        if (!std.meta.eql(x, moved)) return false;
    }
    return true;
}

/// The face, and the place on it, that `face` and `at` of a part land on when its `axis` is flipped.
fn mirrored(half: v.Vec3, face: u8, at: [2]f32, axis: ?usize) struct { u8, [2]f32 } {
    const to = if (axis == face / 2) face ^ 1 else face;
    return .{ to, paint.onFace(to, flipped(paint.facePoint(half, face, at), axis)) };
}

/// Gives the image `to` the coats and decals of `from`. What does not fit is left off.
fn repaint(gpa: std.mem.Allocator, layers: *paint.Layers, from: model.Part, to: u32, axis: ?usize) !void {
    layers.forget(gpa, to);
    const half = from.half();
    var n: usize = 0;
    while (n < layers.coatsOf(from.id).len) : (n += 1) {
        const c = layers.coatsOf(from.id)[n];
        const face, _ = mirrored(half, c.face, .{ 0, 0 }, axis);
        const made = layers.coat(gpa, to, face, c.w, c.h) catch |err| if (err == error.NoRoom) return else return err;
        const b = paint.basis(c.face);
        const extent = [2]f32{ @abs(v.dot(half, b.right)), @abs(v.dot(half, b.up)) };
        for (0..c.h) |j| for (0..c.w) |i| {
            const at = [2]f32{
                ((@as(f32, @floatFromInt(i)) + 0.5) / @as(f32, @floatFromInt(c.w)) * 2 - 1) * extent[0],
                ((@as(f32, @floatFromInt(j)) + 0.5) / @as(f32, @floatFromInt(c.h)) * 2 - 1) * extent[1],
            };
            _, const there = mirrored(half, c.face, at, axis);
            var cell: [2]usize = undefined;
            for (&cell, there, extent, [2]u8{ c.w, c.h }) |*out, x, e, size| {
                const share = std.math.clamp((x / e + 1) / 2, 0, 0.9999);
                out.* = @intFromFloat(share * @as(f32, @floatFromInt(size)));
            }
            made.texels[cell[1] * c.w + cell[0]] = c.texels[j * c.w + i];
        };
    }
    n = 0;
    while (n < layers.decalsOf(from.id).len) : (n += 1) {
        var d = layers.decalsOf(from.id)[n];
        const face, const at = mirrored(half, d.face, .{ d.u, d.v }, axis);
        if (axis != null) {
            // letters stay readable; a shape points the mirrored way
            if (d.shape >= paint.shapes.len) {
                d.angle = -d.angle;
            } else {
                const b = paint.basis(d.face);
                const way = v.add(v.scale(b.right, @cos(d.angle)), v.scale(b.up, @sin(d.angle)));
                const turned = paint.onFace(face, flipped(way, axis));
                d.angle = std.math.atan2(turned[1], turned[0]);
            }
        }
        d.part = to;
        d.face = face;
        d.u, d.v = at;
        layers.stick(gpa, d) catch |err| if (err == error.NoRoom) return else return err;
    }
}

/// Strings the image of a new belt over the images of its pulleys.
fn imageBelt(s: State, gpa: std.mem.Allocator, doc: *model.Doc, m: Image, joint: u32) !bool {
    const b = belt.of(doc, joint) orelse return false;
    if (b.head() != joint) return false;
    var made: belt.Belt = .{ .base = b.base };
    for (b.list()) |member| {
        const to = twin(s, doc, m, member.part) orelse return false;
        const from = (doc.part(member.part) orelse return false).pose();
        const there = (doc.part(to) orelse return false).pose();
        made.members[made.len] = .{ .part = to, .anchor = v.unapply(there, m.point(v.apply(from, member.anchor))), .back = member.back };
        made.len += 1;
    }
    // a belt that is its own image is there already
    var own = true;
    for (made.list()) |member| own = own and b.has(member.part);
    if (own or made.len < 2) return false;
    if (jointBetween(doc, .belt, made.members[0].part, made.members[1].part) != null) return false;
    _ = try belt.insert(doc, gpa, made);
    return true;
}

fn holds(comptime T: type, list: []const T, item: T) bool {
    for (list) |other| if (std.meta.eql(other, item)) return true;
    return false;
}

/// The image of a bead, on the pair it repeats to; null if that pair is not welded.
fn imageBead(s: State, doc: *model.Doc, m: Image, from: *const model.Doc, b: model.Bead) ?model.Bead {
    const e = welds_mod.ends(from, b) orelse return null;
    const x = twin(s, doc, m, b.a) orelse return null;
    const y = twin(s, doc, m, b.b) orelse return null;
    if (x == y or !doc.welded(x, y)) return null;
    const pose = (doc.part(x) orelse return null).pose();
    return .{ .a = x, .b = y, .from = v.unapply(pose, m.point(e[0])), .to = v.unapply(pose, m.point(e[1])) };
}

/// Where `doc` already has this bead, run either way.
fn findBead(doc: *const model.Doc, want: model.Bead) ?usize {
    const e = welds_mod.ends(doc, want) orelse return null;
    for (doc.beads.items, 0..) |b, i| {
        if (!welds_mod.between(b, want.a, want.b)) continue;
        const o = welds_mod.ends(doc, b) orelse continue;
        for ([2][2]v.Vec3{ o, .{ o[1], o[0] } }) |w| if (v.distance(w[0], e[0]) < 0.005 and v.distance(w[1], e[1]) < 0.005) return i;
    }
    return null;
}

/// The image of a fastener, with its head and direction mirrored in the world.
fn imageFastener(s: State, doc: *model.Doc, m: Image, from: *model.Doc, f: fasten.Fastener) ?fasten.Fastener {
    const source = (from.part(f.a) orelse return null).*;
    var out = f;
    out.a = twin(s, doc, m, f.a) orelse return null;
    out.b = twin(s, doc, m, f.b) orelse return null;
    if (out.a == out.b) return null;
    const to = (doc.part(out.a) orelse return null).*;
    out.at = v.unapply(to.pose(), m.point(v.apply(source.pose(), f.at)));
    out.axis = v.rotate(v.conj(to.rotation), m.vector(v.rotate(source.rotation, f.axis)));
    return out;
}

fn findFastener(doc: *model.Doc, want: fasten.Fastener) ?usize {
    const at = v.apply((doc.part(want.a) orelse return null).pose(), want.at);
    for (doc.fasteners.items, 0..) |f, i| {
        if (f.kind != want.kind or !((f.a == want.a and f.b == want.b) or (f.a == want.b and f.b == want.a))) continue;
        const there = fasten.head(doc, f) orelse continue;
        if (v.distance(there, at) < 0.01) return i;
        // the same one driven from the other side
        if (v.distance(there, v.apply((doc.part(want.a) orelse return null).pose(), v.add(want.at, v.scale(want.axis, want.grip)))) < 0.01) return i;
    }
    return null;
}

fn sameSpot(a: fasten.Fastener, b: fasten.Fastener) bool {
    return a.a == b.a and a.b == b.b and a.kind == b.kind and v.distance(a.at, b.at) < 0.002;
}

/// Repeats the fasteners the edit drove, turned or took out.
fn imageFasteners(s: State, gpa: std.mem.Allocator, doc: *model.Doc, m: Image, before: *model.Doc, now: []const fasten.Fastener) !bool {
    var changed = false;
    gone: for (before.fasteners.items) |f| {
        for (now) |other| if (sameSpot(f, other)) continue :gone;
        const made = imageFastener(s, doc, m, before, f) orelse continue;
        try fasten.remove(doc, gpa, findFastener(doc, made) orelse continue);
        changed = true;
    }
    for (now) |f| {
        if (holds(fasten.Fastener, before.fasteners.items, f)) continue;
        const made = imageFastener(s, doc, m, doc, f) orelse continue;
        if (findFastener(doc, made)) |i| {
            const there = &doc.fasteners.items[i];
            if (there.size == made.size and there.tight == made.tight) continue;
            there.size = made.size;
            there.tight = made.tight;
            try fasten.settle(doc, gpa, made.a, made.b);
        } else try fasten.add(doc, gpa, made);
        changed = true;
    }
    return changed;
}

/// Call with the world as it is before an edit.
pub fn note(g: *Game, snapshot: []const u8) !void {
    if (!g.mirror.active() or !g.frozen or g.mirror.pending != null) return;
    g.mirror.pending = try g.gpa.dupe(u8, snapshot);
}

/// Repeats the edits made since `note`, once the hands are done with them.
pub fn update(g: *Game) !void {
    const bytes = g.mirror.pending orelse return;
    for (g.hands) |h| if (h.hold != null or h.trigger_down) return;
    g.mirror.pending = null;
    defer g.gpa.free(bytes);
    if (!g.frozen or !g.mirror.active()) return;
    var before: model.Doc = .{};
    defer before.deinit(g.gpa);
    try before.deserialize(g.gpa, bytes);
    if (try repeat(g, &before)) {
        g.sim.clear();
        try g.sync();
    }
}

fn repeat(g: *Game, before: *model.Doc) !bool {
    const s = g.mirror;
    const doc = &g.doc;
    const base = (doc.part(s.base) orelse return false).*;
    // moving the base moves the planes, not the things
    const was_base = before.part(s.base) orelse return false;
    if (!std.meta.eql(was_base.position, base.position) or !std.meta.eql(was_base.rotation, base.rotation)) return false;

    // what the edit itself did, gathered before the images add to it
    const gpa = g.gpa;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const parts = try a.dupe(model.Part, doc.parts.items);
    const welds = try a.dupe(model.Weld, doc.welds.items);
    const joints = try a.dupe(model.Joint, doc.joints.items);
    const beads = try a.dupe(model.Bead, doc.beads.items);
    const fasteners = try a.dupe(fasten.Fastener, doc.fasteners.items);
    var changed = false;
    var buffer: [8 * max_radial]Image = undefined;
    for (images(s, base, &buffer), 1..) |m, number| {
        for (parts) |p| {
            if (p.id == s.base) continue;
            if (before.part(p.id)) |old| {
                if (std.meta.eql(old.*, p)) continue;
                const other = matching(before, m.part(old.*)) orelse continue;
                const now = doc.part(other) orelse continue;
                // a counterpart the edit moved as well is left alone
                if (other == p.id or other == s.base or !std.meta.eql(now.*, before.part(other).?.*)) continue;
                var made = m.part(p);
                made.id = other;
                made.state = now.state;
                made.version = now.version +% 1;
                now.* = made;
                changed = true;
            } else {
                var made = m.part(p);
                if (matching(doc, made) != null or crowded(doc, made)) continue;
                // walls and floors of an image are pieces of their own
                if (made.state != 0 and (made.kind == .wall or made.kind == .floor)) made.state += @floatFromInt(number * 65536);
                _ = try doc.addPart(gpa, made);
                changed = true;
            }
        }
        for (before.parts.items) |old| {
            if (old.id == s.base or doc.part(old.id) != null) continue;
            const other = matching(before, m.part(old)) orelse continue;
            if (other == s.base or doc.part(other) == null) continue;
            doc.removePart(gpa, other);
            changed = true;
        }
        // ahead of the welds: unwelding an image would take all of its fasteners with it
        if (try imageFasteners(s, gpa, doc, m, before, fasteners)) changed = true;
        for (welds) |w| {
            if (before.welded(w.a, w.b)) continue;
            const x = twin(s, doc, m, w.a) orelse continue;
            const y = twin(s, doc, m, w.b) orelse continue;
            if (x == y or doc.welded(x, y)) continue;
            try doc.weld(gpa, x, y);
            changed = true;
        }
        for (before.beads.items) |bead| {
            if (holds(model.Bead, beads, bead)) continue;
            const made = imageBead(s, doc, m, before, bead) orelse continue;
            _ = doc.beads.orderedRemove(findBead(doc, made) orelse continue);
            changed = true;
        }
        for (beads) |bead| {
            if (holds(model.Bead, before.beads.items, bead)) continue;
            const made = imageBead(s, doc, m, doc, bead) orelse continue;
            if (findBead(doc, made) != null or doc.beads.items.len >= welds_mod.max_beads) continue;
            try doc.beads.append(gpa, made);
            changed = true;
        }
        for (before.welds.items) |w| {
            if (doc.welded(w.a, w.b) or doc.part(w.a) == null or doc.part(w.b) == null) continue;
            const x = twin(s, doc, m, w.a) orelse continue;
            const y = twin(s, doc, m, w.b) orelse continue;
            if (!doc.welded(x, y)) continue;
            doc.removeWeld(x, y);
            changed = true;
        }
        for (parts) |p| {
            if (p.id == s.base) continue;
            const old = before.part(p.id);
            if (if (old != null) samePaint(&doc.layers, p.id, &before.layers, p.id) else !doc.layers.painted(p.id)) continue;
            const to = twin(s, doc, m, p.id) orelse continue;
            if (to == p.id or to == s.base) continue;
            // paint the edit itself put on the image is left alone
            if (before.part(to) != null and !samePaint(&doc.layers, to, &before.layers, to)) continue;
            try repaint(gpa, &doc.layers, p, to, m.across(p));
            changed = true;
        }
        for (joints) |j| {
            if (@import("axle.zig").derived(j)) continue;
            if (j.kind == .belt and before.joint(j.id) == null) {
                if (try imageBelt(s, gpa, doc, m, j.id)) changed = true;
                continue;
            }
            const x = if (j.a == 0) 0 else twin(s, doc, m, j.a) orelse continue;
            const y = twin(s, doc, m, j.b) orelse continue;
            if (x == j.a and y == j.b) continue;
            const made = imageJoint(m, doc, j, x, y) orelse continue;
            const old = before.joint(j.id);
            if (old != null and std.meta.eql(old.?.*, j)) continue;
            if (jointBetween(doc, j.kind, x, y)) |there| {
                if (old == null) continue;
                const to = doc.joint(there.id).?;
                inline for (.{ "drive", "control", "speed", "force", "stiffness", "damping", "rest", "travel", "ratio", "target" }) |field| {
                    // a belt's travel is its number
                    if (j.kind != .belt or !std.mem.eql(u8, field, "travel")) @field(to, field) = @field(j, field);
                }
            } else if (old == null) {
                _ = try doc.addJoint(gpa, made);
            } else continue;
            changed = true;
        }
        for (before.joints.items) |j| {
            if (doc.joint(j.id) != null or @import("axle.zig").derived(j)) continue;
            if (doc.part(j.b) == null or (j.a != 0 and doc.part(j.a) == null)) continue;
            const x = if (j.a == 0) 0 else twin(s, doc, m, j.a) orelse continue;
            const y = twin(s, doc, m, j.b) orelse continue;
            if (x == j.a and y == j.b) continue;
            const there = jointBetween(doc, j.kind, x, y) orelse continue;
            if (j.kind == .belt) belt.remove(doc, there.id) else doc.removeJoint(there.id);
            changed = true;
        }
    }
    return changed;
}

/// A trigger with the mirror tool: a part becomes the base, anything else turns mirroring off.
pub fn pick(g: *Game, id: u32) void {
    g.mirror.drop(g.gpa);
    g.mirror.base = id;
    if (id == 0) return g.say("Mirror off", .{});
    if (!g.mirror.active()) g.mirror.planes[0] = true;
    g.say("Mirror base: planes in the menu", .{});
}

/// Frames for the planes and spokes for the radial copies.
pub fn draw(g: *Game) void {
    if (!g.mirror.active()) return;
    const base = (g.doc.part(g.mirror.base) orelse return).*;
    const look = draw_mod.glow(.{ 0.2, 0.7, 1 }, 1.5);
    const size = v.length(base.half()) + 0.6;
    for (0..3) |n| {
        if (!g.mirror.planes[n]) continue;
        const i = (n + 1) % 3;
        const j = (n + 2) % 3;
        for ([_][2]usize{ .{ i, j }, .{ j, i } }) |pair| for ([_]f32{ -1, 1 }) |side| {
            var at: v.Vec3 = .{ 0, 0, 0 };
            at[pair[1]] = side * size;
            var bar: v.Vec3 = @splat(0.004);
            bar[pair[0]] = 2 * size;
            g.view.at(scene.mesh.box, .{ .position = v.apply(base.pose(), at), .rotation = base.rotation }, bar, look);
        };
    }
    if (g.mirror.radial < 2) return;
    for (0..g.mirror.radial) |k| {
        const turn = v.axisAngle(axes[1], std.math.tau * @as(f32, @floatFromInt(k)) / @as(f32, @floatFromInt(g.mirror.radial)));
        const pose = v.compose(base.pose(), .{ .position = v.rotate(turn, .{ size / 2, 0, 0 }), .rotation = turn });
        g.view.at(scene.mesh.box, pose, .{ size, 0.004, 0.004 }, look);
    }
}
