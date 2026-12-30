//! Bolts, rivets, screws and nails. Two or more, or one rivet or screw, hold a pair as a weld; a lone bolt is a pivot.
const std = @import("std");
const phys = @import("../phys.zig");
const v = @import("vec.zig");
const zoom = @import("zoom.zig");
const catalog = @import("catalog.zig");
const model = @import("model.zig");
const solid = @import("solid.zig");
const tools = @import("tools.zig");
const welds = @import("welds.zig");
const mesh = @import("../render/scene.zig").mesh;
const Game = @import("game.zig").Game;
const HandState = @import("game.zig").HandState;
const Doc = model.Doc;

pub const Kind = enum(u8) { bolt, rivet, screw, nail };

pub const Fastener = extern struct {
    /// The part the head is on, and the one it goes into.
    a: u32,
    b: u32,
    /// The head and the direction in, in the frame of `a`.
    at: v.Vec3,
    axis: v.Vec3,
    /// From the head to where it ends.
    grip: f32,
    kind: Kind,
    size: u8 = 1,
    /// A bolt that is tightened, not only snug; a nail that is pried half out.
    tight: u8 = 0,
    pad: u8 = 0,

    pub fn valid(f: Fastener) bool {
        for (f.at ++ f.axis ++ [1]f32{f.grip}) |x| if (!std.math.isFinite(x)) return false;
        return f.size < sizes[@backingInt(f.kind)].len and f.tight < 2;
    }
};

pub const max = 4 * model.max_parts;
/// `Joint.wrap` of the hinge a lone bolt makes.
pub const pivot_mark = 128;
/// A pick this near a fastener is on it.
const snap = 0.025;

pub const Size = struct { name: []const u8, diameter: f32 };

fn row(comptime what: []const u8, comptime mm: []const f32) [mm.len]Size {
    var out: [mm.len]Size = undefined;
    for (&out, mm) |*s, d| s.* = .{ .name = std.fmt.comptimePrint(what, .{d}), .diameter = d / 1000 };
    return out;
}

/// By kind. Bolts up to M16 are for the impact gun, the rest for the wrench.
pub const sizes = [4][]const Size{
    &row("Bolt M{d}", &.{ 4, 5, 6, 8, 10, 12, 16, 20, 24, 30 }),
    &row("Rivet {d} mm", &.{ 3.2, 4, 4.8, 6.4 }),
    &row("Screw {d} mm", &.{ 3, 4, 5, 6, 8 }),
    &.{ .{ .name = "Nail 50 mm", .diameter = 0.0028 }, .{ .name = "Nail 75 mm", .diameter = 0.0034 }, .{ .name = "Nail 100 mm", .diameter = 0.0042 } },
};
const nail_lengths = [_]f32{ 0.05, 0.075, 0.1 };
/// How far a pried nail stands out.
const pried = 0.012;
const screw_lengths = [_]f32{ 0.02, 0.03, 0.04, 0.05, 0.08 };
/// Pa the fastener itself takes pulled along.
const own = [4]f32{ 400e6, 200e6, 300e6, 300e6 };

/// The sizes a tool offers, as a part of its kind's row.
pub const Range = struct { kind: Kind, first: u8, len: u8 };

pub fn range(tool: tools.Tool) Range {
    return switch (tool) {
        .big_bolt => .{ .kind = .bolt, .first = 7, .len = 3 },
        .rivet => .{ .kind = .rivet, .first = 0, .len = 4 },
        .screw => .{ .kind = .screw, .first = 0, .len = 5 },
        .nail => .{ .kind = .nail, .first = 0, .len = 3 },
        else => .{ .kind = .bolt, .first = 0, .len = 7 },
    };
}

/// Index of a tool's chosen size in `State.fastener`.
pub fn slot(tool: tools.Tool) usize {
    return @backingInt(tool) - @backingInt(tools.Tool.bolt);
}

pub fn name(f: Fastener) []const u8 {
    return sizes[@backingInt(f.kind)][f.size].name;
}

pub fn diameter(f: Fastener) f32 {
    return sizes[@backingInt(f.kind)][f.size].diameter;
}

/// Nm a lone bolt resists turning with: finger snug, or tightened twenty times that.
fn friction(f: Fastener) f32 {
    const d = diameter(f);
    return d * d * d * @as(f32, if (f.tight == 0) 1e6 else 2e7);
}

/// The thickest stack a kind goes through, and the thickest the other two take.
const bolt_grip = 0.5;
const rivet_grip = 0.06;

pub fn pivot(j: model.Joint) bool {
    return j.kind == .hinge and j.wrap == pivot_mark;
}

fn between(f: Fastener, x: u32, y: u32) bool {
    return (f.a == x and f.b == y) or (f.a == y and f.b == x);
}

pub fn has(d: *const Doc, a: u32, b: u32) bool {
    for (d.fasteners.items) |f| if (between(f, a, b)) return true;
    return false;
}

/// Where the head is, in the world.
pub fn head(d: *const Doc, f: Fastener) ?v.Vec3 {
    const p = d.parts.items[d.index(f.a) orelse return null];
    return v.apply(p.pose(), f.at);
}

fn down(d: *const Doc, f: Fastener) f32 {
    const p = d.parts.items[d.index(f.a) orelse return 0];
    return @abs(v.rotate(p.rotation, f.axis)[1]);
}

/// Newtons it holds against a weight hanging on it: pull along it, shear across, by the weaker of it and the wood or metal round it.
pub fn capacity(d: *const Doc, f: Fastener) f32 {
    const p = d.parts.items[d.index(f.a) orelse return 0];
    const q = d.parts.items[d.index(f.b) orelse return 0];
    const k = @backingInt(f.kind);
    const across = diameter(f);
    const material = 1e6 * @min(catalog.material(p.material).tension, catalog.material(q.material).tension);
    const thin = @max(@min(thickness(p), thickness(q)), 0.002);
    const whole = own[k] * std.math.pi / 4.0 * across * across;
    const pull = @min(whole, material * switch (f.kind) {
        // a washer twice as wide as the bolt
        .bolt => std.math.pi * across * across,
        .rivet => 2 * across * thin,
        .screw => across * @min(screw_lengths[f.size] / 2, thickness(q)),
        // only friction holds it lengthwise
        .nail => 0.15 * across * @min(nail_lengths[f.size] / 2, thickness(q)),
    });
    const shear = @min(0.6 * whole, material * across * thin * 2);
    const along = down(d, f);
    const loose: f32 = if (f.kind == .bolt and f.tight == 0) 0.8 else if (f.kind == .nail and f.tight == 1) 0.4 else 1;
    return loose * (shear + (pull - shear) * along * along);
}

fn thickness(p: model.Part) f32 {
    return @min(p.size[0], p.size[1], p.size[2]);
}

/// Makes the weld or the pivot of a pair match its fasteners.
pub fn settle(d: *Doc, gpa: std.mem.Allocator, a: u32, b: u32) !void {
    var count: usize = 0;
    var only: Fastener = undefined;
    for (d.fasteners.items) |f| if (between(f, a, b)) {
        count += 1;
        only = f;
    };
    const turns = count == 1 and only.kind == .bolt and !welds.beadedPair(d, a, b);
    var found: u32 = 0;
    for (d.joints.items) |j| if (pivot(j) and ((j.a == a and j.b == b) or (j.a == b and j.b == a))) {
        found = j.id;
    };
    if (!turns) {
        if (found != 0) d.removeJoint(found);
        if (count > 0) try d.weld(gpa, a, b);
        return;
    }
    for (d.welds.items, 0..) |w, i| if ((w.a == a and w.b == b) or (w.a == b and w.b == a)) {
        _ = d.welds.swapRemove(i);
        break;
    };
    const stiff = friction(only);
    const p = d.parts.items[d.index(only.a) orelse return];
    // a loose bolt is a pin with play, more of it in a wide hole
    const room = if (solid.holeAt(p, only.at, 0.015)) |h| @max(h.radius - diameter(only) / 2, 0) else 0;
    const play: f32 = if (only.tight == 0) 0.001 + room else 0;
    const tilt = std.math.clamp(2 * play / @max(only.grip, 0.01), 0.001, 0.3);
    if (d.joint(found)) |j| {
        j.force = stiff;
        j.rest = play;
        j.speed = tilt;
        return;
    }
    const q = d.parts.items[d.index(only.b) orelse return];
    const point = v.apply(p.pose(), v.add(only.at, v.scale(only.axis, only.grip / 2)));
    _ = try d.addJoint(gpa, .{ .kind = .hinge, .wrap = pivot_mark, .a = only.a, .b = only.b, .anchor_a = v.unapply(p.pose(), point), .anchor_b = v.unapply(q.pose(), point), .axis = only.axis, .force = stiff, .rest = play, .speed = tilt });
}

/// Drops fasteners that no longer reach both parts or whose weld or pivot is gone.
pub fn tidy(d: *Doc) void {
    var i: usize = 0;
    while (i < d.fasteners.items.len) {
        if (stands(d, d.fasteners.items[i])) i += 1 else _ = d.fasteners.orderedRemove(i);
    }
    var k: usize = 0;
    while (k < d.joints.items.len) {
        const j = d.joints.items[k];
        if (pivot(j) and (d.welded(j.a, j.b) or !has(d, j.a, j.b))) d.removeJoint(j.id) else k += 1;
    }
}

fn stands(d: *const Doc, f: Fastener) bool {
    const p = d.parts.items[d.index(f.a) orelse return false];
    const q = d.parts.items[d.index(f.b) orelse return false];
    const at = v.apply(p.pose(), f.at);
    const way = v.rotate(p.rotation, f.axis);
    if (solid.outside(p, f.at) > 0.02) return false;
    var t: f32 = 0;
    const reaches = while (t <= f.grip + 0.01) : (t += 0.01) {
        if (solid.outside(q, v.unapply(q.pose(), v.add(at, v.scale(way, t)))) < 0.02) break true;
    } else false;
    if (!reaches) return false;
    if (d.welded(f.a, f.b)) return true;
    for (d.joints.items) |j| if (pivot(j) and ((j.a == f.a and j.b == f.b) or (j.a == f.b and j.b == f.a))) return true;
    return false;
}

/// Where a fastener driven at `point` against `normal` would go, or why it would not.
pub fn plan(d: *const Doc, id: u32, point: v.Vec3, normal: v.Vec3, kind: Kind, size: u8) union(enum) { fits: Fastener, no: []const u8 } {
    const p = d.parts.items[d.index(id) orelse return .{ .no = "Aim at a part" }];
    var local = v.unapply(p.pose(), point);
    const way = v.scale(v.rotate(v.conj(p.rotation), normal), -1);
    // through the middle of a drilled hole it is aimed at
    if (solid.holeAt(p, local, 0.015)) |h| {
        for (0..3) |i| if (i != h.axis) {
            local[i] = h.center[i];
        };
    }
    const at = v.apply(p.pose(), local);
    const inward = v.scale(normal, -1);
    const reach: f32 = switch (kind) {
        .bolt => bolt_grip,
        .rivet => rivet_grip,
        .screw => screw_lengths[size],
        .nail => nail_lengths[size],
    };
    if (kind == .bolt) if (solid.holeAt(p, v.unapply(p.pose(), point), 0.015)) |h| {
        if (h.radius * 2 < sizes[0][size].diameter - 0.0005) return .{ .no = "The hole is too small for it" };
    };
    const step = 0.004;
    var last_in: f32 = 0;
    var t: f32 = step / 2.0;
    var found: ?model.Part = null;
    while (t <= reach and found == null) : (t += step) {
        const here = v.add(at, v.scale(inward, t));
        if (solid.outside(p, v.unapply(p.pose(), here)) <= 0.002) last_in = t;
        for (d.parts.items) |q| {
            if (q.id == id or solid.outside(q, v.unapply(q.pose(), here)) > 0.002) continue;
            if (t - last_in <= 0.012) found = q;
        }
    }
    const q = found orelse return .{ .no = if (kind == .bolt) "Nothing behind to bolt to" else "It does not reach a second part" };
    if ((kind == .screw or kind == .nail) and q.material != .wood and q.material != .plywood) return .{ .no = "It bites into wood only" };
    // to the far face of the second part
    var end = t;
    while (end <= bolt_grip and solid.outside(q, v.unapply(q.pose(), v.add(at, v.scale(inward, end)))) <= 0.002) end += step;
    if (kind == .rivet and end > rivet_grip + step) return .{ .no = "Too thick to rivet" };
    if (kind == .bolt and end > bolt_grip) return .{ .no = "Too thick for a bolt" };
    const grip = if (kind == .screw or kind == .nail) @min(reach, end) else end;
    return .{ .fits = .{ .a = id, .b = q.id, .at = local, .axis = way, .grip = grip, .kind = kind, .size = size } };
}

pub fn add(d: *Doc, gpa: std.mem.Allocator, f: Fastener) !void {
    if (d.fasteners.items.len >= max) return error.TooManyParts;
    try d.fasteners.append(gpa, f);
    try settle(d, gpa, f.a, f.b);
}

pub fn remove(d: *Doc, gpa: std.mem.Allocator, index: usize) !void {
    const f = d.fasteners.orderedRemove(index);
    try settle(d, gpa, f.a, f.b);
    if (!has(d, f.a, f.b) and !welds.beadedPair(d, f.a, f.b)) d.removeWeld(f.a, f.b);
}

/// The fastener a pick is on.
pub fn near(d: *const Doc, point: v.Vec3) ?usize {
    var out: ?usize = null;
    var nearest: f32 = snap;
    for (d.fasteners.items, 0..) |f, i| {
        const p = d.parts.items[d.index(f.a) orelse continue];
        const from = v.apply(p.pose(), f.at);
        const to = v.apply(p.pose(), v.add(f.at, v.scale(f.axis, f.grip)));
        for ([2]v.Vec3{ from, to }) |end| {
            if (v.distance(end, point) >= nearest) continue;
            nearest = v.distance(end, point);
            out = i;
        }
    }
    return out;
}

fn done(g: *Game, at: v.Vec3, what: []const u8, which: []const u8) !void {
    try g.sync();
    g.wakeAll();
    g.puffs.add(.{ .at = at, .color = .{ 0.8, 0.8, 0.85 }, .start = g.time });
    g.pulse(1, 0.6, 0.05);
    g.sound(.{ .kind = if (std.mem.eql(u8, what, "tight")) .clunk else if (std.mem.eql(u8, what, "set")) .rivet else .ratchet, .position = at });
    g.say("{s} {s}", .{ which, what });
}

/// A bolt being run in or out while the trigger stays down.
pub const Driving = struct {
    at: v.Vec3,
    since: f32,
    rotation: v.Quat,
    turned: f32 = 0,
    spent: bool = false,
    /// The collar on an axle that is turned instead of a bolt.
    collar: u32 = 0,
};

/// How long the impact gun hammers, and how far the wrench is turned.
const hammer = 1.0;
const swing = 1.5 * std.math.pi;

/// Ratchets on a twist of the wrist: the first real movement sets the way, turning back adds nothing.
/// Returns 1 once tightened all the way, -1 once loosened.
fn ratchet(turned: *f32, twist: f32) i8 {
    if (@abs(turned.*) < 0.3 or (twist > 0) == (turned.* > 0)) turned.* += twist;
    if (@abs(turned.*) < swing) return 0;
    const way: i8 = if (turned.* > 0) 1 else -1;
    turned.* = 0;
    return way;
}

/// Tightens or loosens the bolt at a point; a loose one loosened again comes out.
fn turn(g: *Game, at: v.Vec3, collar: u32, way: i8) !void {
    if (g.doc.part(collar)) |p| {
        const state: f32 = if (way > 0) 0 else 1;
        if (p.state == state) return;
        try g.remember();
        p.state = state;
        return done(g, at, if (way > 0) "tight" else "loosened", "Collar");
    }
    const i = near(&g.doc, at) orelse return;
    const f = g.doc.fasteners.items[i];
    if (way > 0 and f.tight == 1) return;
    try g.remember();
    if (way < 0 and f.tight == 0) {
        try remove(&g.doc, g.gpa, i);
        return done(g, at, "taken out", name(f));
    }
    g.doc.fasteners.items[i].tight = @intFromBool(way > 0);
    try settle(&g.doc, g.gpa, f.a, f.b);
    try done(g, at, if (way > 0) "tight" else "loosened", name(f));
}

fn keepDriving(g: *Game, h: *const HandState, d: *Driving) !void {
    if (g.tool == .bolt) {
        if (d.spent) return;
        g.pulse(1, 0.9, 0.012);
        if (g.time - d.since < hammer) return;
        d.spent = true;
        if (g.doc.part(d.collar)) |p| return turn(g, d.at, d.collar, if (p.state != 0) 1 else -1);
        const i = near(&g.doc, d.at) orelse return;
        return turn(g, d.at, 0, if (g.doc.fasteners.items[i].tight == 0) 1 else -1);
    }
    const moved = v.mul(v.conj(d.rotation), h.aim_pose.rotation);
    d.rotation = h.aim_pose.rotation;
    // clockwise as the holder sees it is screwing in
    const twist = std.math.wrap(-2 * std.math.atan2(moved[2], moved[3]), std.math.pi);
    const before = @floor(d.turned / 0.5);
    const way = ratchet(&d.turned, twist);
    if (@floor(d.turned / 0.5) != before) g.pulse(1, 0.5, 0.01);
    if (way != 0) try turn(g, d.at, d.collar, way);
}

/// The trigger of the bolt, rivet, screw and nail tools.
pub fn use(g: *Game, h: *HandState) !void {
    if (g.state.driving) |*d| {
        if (!h.trigger_down) g.state.driving = null else try keepDriving(g, h, d);
        return;
    }
    if (h.hold != null or !h.triggerPressed() or (h.aim.what != .part and h.aim.what != .joint)) return;
    const wanted = range(g.tool);
    if (wanted.kind == .bolt and h.aim.what == .part) if (g.doc.part(h.aim.part)) |p| if (p.kind == .collar) {
        g.state.driving = .{ .at = h.aim.point, .since = g.time, .rotation = h.aim_pose.rotation, .collar = p.id };
        return;
    };
    const size = g.state.fastener[slot(g.tool)];
    if (near(&g.doc, h.aim.point)) |i| {
        const f = g.doc.fasteners.items[i];
        if (f.kind != wanted.kind) return g.say("There is a {s} here", .{name(f)});
        switch (f.kind) {
            .rivet => return g.say("Drill a rivet out", .{}),
            .nail => return g.say("Pry it out with the crowbar", .{}),
            .screw => {
                try g.remember();
                try remove(&g.doc, g.gpa, i);
                return done(g, h.aim.point, "taken out", name(f));
            },
            .bolt => {
                if ((f.size >= range(.big_bolt).first) != (g.tool == .big_bolt)) return g.say("{s} takes the {s}", .{ name(f), if (g.tool == .bolt) "wrench" else "impact gun" });
                g.state.driving = .{ .at = h.aim.point, .since = g.time, .rotation = h.aim_pose.rotation };
                return;
            },
        }
    }
    if (h.aim.what != .part) return;
    switch (plan(&g.doc, h.aim.part, h.aim.point, h.aim.normal, wanted.kind, size)) {
        .no => |why| g.say("{s}", .{why}),
        .fits => |f| {
            try g.remember();
            const welded = g.doc.welded(f.a, f.b);
            try add(&g.doc, g.gpa, f);
            const turns = !g.doc.welded(f.a, f.b);
            try done(g, h.aim.point, if (turns) "in: it pivots" else if (welded and f.kind == .bolt) "in: the parts were already fixed" else "in", name(f));
            if (f.kind == .bolt) g.state.driving = .{ .at = h.aim.point, .since = g.time, .rotation = h.aim_pose.rotation };
        },
    }
}

/// The crowbar while its trigger stays down on a part or joint.
pub const Prying = struct { part: u32, joint: u32, at: v.Vec3, since: f32, half: bool = false, spent: bool = false };

/// Seconds until nails stand half out, and until the part or joint comes off.
const half_out = 0.5;
const all_out = 1.0;

/// The nail nearest to `at` that holds the part.
fn nailOf(d: *const Doc, part: u32, at: v.Vec3) ?Fastener {
    var found: ?Fastener = null;
    var nearest = std.math.inf(f32);
    for (d.fasteners.items) |f| {
        if (f.kind != .nail or (f.a != part and f.b != part)) continue;
        const away = v.distance(head(d, f) orelse continue, at);
        if (away >= nearest) continue;
        nearest = away;
        found = f;
    }
    return found;
}

pub fn pry(g: *Game, h: *HandState) !void {
    if (g.state.prying == null) {
        if (h.hold != null or !h.triggerPressed()) return;
        g.state.prying = switch (h.aim.what) {
            .part => .{ .part = h.aim.part, .joint = 0, .at = h.aim.point, .since = g.time },
            .joint => .{ .part = 0, .joint = h.aim.joint, .at = h.aim.point, .since = g.time },
            else => return,
        };
    }
    const p = &g.state.prying.?;
    if (!h.trigger_down) {
        g.state.prying = null;
        return;
    }
    if (p.spent) return;
    const spent = g.time - p.since;
    const surface: @import("sound.zig").Surface = if (g.doc.part(p.part)) |x| .of(x.material) else .steel;
    @import("work.zig").report(g, .{ .machine = .crowbar, .at = p.at, .load = std.math.clamp(spent / all_out, 0.1, 1), .surface = surface });
    const nail = nailOf(&g.doc, p.part, p.at);
    if (nail) |f| if (spent >= half_out and !p.half) {
        p.half = true;
        if (f.tight == 0) {
            try g.remember();
            try shift(g, f, p.part, pried);
        }
    };
    if (spent < all_out) return;
    p.spent = true;
    g.sound(.{ .kind = .breaking, .position = p.at });
    if (p.joint != 0) return g.deleteJoint(p.joint);
    const f = nail orelse return g.deletePart(p.part);
    try g.remember();
    var i: usize = 0;
    while (i < g.doc.fasteners.items.len) {
        const x = g.doc.fasteners.items[i];
        if (x.kind == .nail and between(x, f.a, f.b)) try remove(&g.doc, g.gpa, i) else i += 1;
    }
    try done(g, p.at, "out", "Nails");
}

/// A blow of the hammer sends the pried nails back in.
pub fn knock(g: *Game, h: *HandState) !void {
    if (h.aim.what != .part) return;
    g.sound(.{ .kind = .hammer, .position = h.aim.point });
    g.pulse(1, 1, 0.04);
    const f = nailOf(&g.doc, h.aim.part, h.aim.point) orelse return;
    if (f.tight == 0) return;
    try g.remember();
    try shift(g, f, h.aim.part, -pried);
}

/// Moves `part`, and all fixed to it, off its nailed partner by `gap`, or back by a negative one.
fn shift(g: *Game, f: Fastener, part: u32, gap: f32) !void {
    const d = &g.doc;
    const p = d.parts.items[d.index(f.a) orelse return];
    const out = v.scale(v.rotate(p.rotation, f.axis), -gap);
    const other = if (f.a == part) f.b else f.a;
    var side: std.ArrayList(u32) = .empty;
    defer side.deinit(g.gpa);
    for ([2][2]u32{ .{ part, other }, .{ other, part } }) |pair_of| {
        side.clearRetainingCapacity();
        try side.append(g.gpa, pair_of[0]);
        var i: usize = 0;
        const free = walk: while (i < side.items.len) : (i += 1) {
            const id = side.items[i];
            if (id == g.sim.locked or (d.part(id) orelse continue).pinned) break :walk false;
            for (d.welds.items) |w| {
                const next = if (w.a == id) w.b else if (w.b == id) w.a else continue;
                if (between(f, id, next)) continue;
                if (next == pair_of[1]) break :walk false;
                if (std.mem.indexOfScalar(u32, side.items, next) == null) try side.append(g.gpa, next);
            }
            for (d.joints.items) |j| if (@import("axle.zig").clamped(j) and (j.a == id or j.b == id)) {
                const next = if (j.a == id) j.b else j.a;
                if (std.mem.indexOfScalar(u32, side.items, next) == null) try side.append(g.gpa, next);
            };
        } else true;
        if (!free) continue;
        const way = if (pair_of[0] == f.a) out else v.scale(out, -1);
        for (side.items) |id| {
            const x = d.part(id) orelse continue;
            x.position = v.add(x.position, way);
            x.version +%= 1;
        }
        for (d.fasteners.items) |*x| if (x.kind == .nail and between(x.*, f.a, f.b)) {
            x.tight = @intFromBool(gap > 0);
        };
        try g.sync();
        g.wakeAll();
        return g.say("{s}", .{if (gap > 0) "Nails half out" else "Nails back in"});
    }
    g.say("Something else holds it", .{});
}

/// The drill takes out the rivet or screw it is put to. True if there was one.
pub fn drillOut(g: *Game, h: *HandState) !bool {
    if (h.aim.what != .part and h.aim.what != .joint) return false;
    const i = near(&g.doc, h.aim.point) orelse return false;
    const f = g.doc.fasteners.items[i];
    if (f.kind == .bolt or !h.triggerPressed()) return f.kind != .bolt;
    try g.remember();
    try remove(&g.doc, g.gpa, i);
    try done(g, h.aim.point, "drilled out", name(f));
    return true;
}

/// A fastener of a part about to be cut, with its ends in the world.
pub const Carried = struct { fastener: Fastener, head: v.Vec3, end: v.Vec3 };

pub fn lift(d: *Doc, gpa: std.mem.Allocator, id: u32) !std.ArrayList(Carried) {
    var out: std.ArrayList(Carried) = .empty;
    errdefer out.deinit(gpa);
    var i: usize = 0;
    while (i < d.fasteners.items.len) {
        const f = d.fasteners.items[i];
        const p = d.parts.items[d.index(f.a) orelse continue];
        if (f.a != id and f.b != id) {
            i += 1;
            continue;
        }
        try out.append(gpa, .{ .fastener = f, .head = v.apply(p.pose(), f.at), .end = v.apply(p.pose(), v.add(f.at, v.scale(f.axis, f.grip))) });
        _ = d.fasteners.orderedRemove(i);
    }
    return out;
}

/// Puts each on the nearer of the two pieces.
pub fn drop(d: *Doc, gpa: std.mem.Allocator, old: u32, second: u32, carried: []const Carried) !void {
    for (carried) |c| {
        var f = c.fastener;
        const point = if (f.a == old) c.head else c.end;
        var piece = old;
        var nearest = std.math.inf(f32);
        for ([2]u32{ old, second }) |id| {
            const p = d.parts.items[d.index(id) orelse continue];
            const distance = v.boxDistance(p.pose(), p.half(), point);
            if (distance >= nearest) continue;
            nearest = distance;
            piece = id;
        }
        const was = d.parts.items[d.index(f.a) orelse continue];
        const way = v.rotate(was.rotation, f.axis);
        if (f.a == old) {
            f.a = piece;
            const p = d.parts.items[d.index(piece).?];
            f.at = v.unapply(p.pose(), c.head);
            f.axis = v.rotate(v.conj(p.rotation), way);
        } else {
            f.b = piece;
            const p = d.parts.items[d.index(f.a).?];
            f.at = v.unapply(p.pose(), c.head);
        }
        try d.fasteners.append(gpa, f);
        try settle(d, gpa, f.a, f.b);
    }
}

/// Copies the fasteners between parts that `map` renames.
pub fn copy(d: *Doc, gpa: std.mem.Allocator, map: anytype) !void {
    const count = d.fasteners.items.len;
    for (0..count) |i| {
        var f = d.fasteners.items[i];
        f.a = map.get(f.a) orelse continue;
        f.b = map.get(f.b) orelse continue;
        try d.fasteners.append(gpa, f);
    }
}

/// Share of its strength a fastened pair uses, for the scanner.
fn share(g: *Game, f: Fastener) f32 {
    if (!g.doc.welded(f.a, f.b)) {
        for (g.doc.joints.items) |j| if (pivot(j) and ((j.a == f.a and j.b == f.b) or (j.a == f.b and j.b == f.a))) {
            const state = g.sim.jointState(j.id) orelse return 0;
            if (!g.sim.world.isJointValid(state.handle)) return 0;
            return g.sim.world.jointForce(state.handle) / @max(capacity(&g.doc, f), 1);
        };
        return 0;
    }
    for (g.sim.held.items) |h| if (between(f, h.a, h.b)) return h.share;
    for (g.rigid.sides.items) |s| if (between(f, s.a, s.b)) return s.share;
    return 0;
}

pub fn draw(g: *Game) void {
    for (g.doc.fasteners.items) |f| {
        const p = g.doc.parts.items[g.doc.index(f.a) orelse continue];
        g.view.zoom = zoom.of(g, f.a);
        const from = v.apply(p.pose(), f.at);
        const way = v.rotate(p.rotation, f.axis);
        const facing = v.fromTo(.{ 0, 1, 0 }, way);
        const across = diameter(f);
        var look: @import("../render/scene.zig").Material = switch (f.kind) {
            .bolt => .{ .color = .{ 0.55, 0.55, 0.58, 1 }, .metallic = 1, .roughness = 0.4 },
            .rivet => .{ .color = .{ 0.75, 0.76, 0.78, 1 }, .metallic = 1, .roughness = 0.25 },
            .screw => .{ .color = .{ 0.55, 0.42, 0.18, 1 }, .metallic = 1, .roughness = 0.45 },
            .nail => .{ .color = .{ 0.5, 0.5, 0.52, 1 }, .metallic = 1, .roughness = 0.5 },
        };
        if (g.tool == .scan and g.scan == .stress) {
            const x = std.math.clamp(share(g, f), 0, 1);
            look = .{ .color = .{ x, 1 - x, 0.1, 1 }, .emissive = 2 };
        }
        const high: f32 = if (f.kind == .bolt) across * 0.6 else across * 0.3;
        g.view.at(if (f.kind == .rivet) mesh.sphere else mesh.cylinder, .{ .position = v.add(from, v.scale(way, -high / 4)), .rotation = facing }, .{ across * 1.7, high, across * 1.7 }, look);
        const to = v.add(from, v.scale(way, f.grip));
        if (f.kind == .nail) g.view.bar(mesh.cylinder, from, to, across, look) else if (f.kind != .screw) g.view.at(if (f.kind == .rivet) mesh.sphere else mesh.cylinder, .{ .position = v.add(to, v.scale(way, high / 4)), .rotation = facing }, .{ across * 1.5, high, across * 1.5 }, look);
        // the slot of a screw, turned by the drill
        if (f.kind == .screw) g.view.at(mesh.box, .{ .position = v.add(from, v.scale(way, -high * 0.8)), .rotation = facing }, .{ across * 1.1, 0.001, across * 0.25 }, .{ .color = .{ 0.05, 0.04, 0.02, 1 } });
    }
    g.view.zoom = null;
}

const starter = @import("starter.zig");

/// A pinned post with a plate against its side, not welded.
fn pair(g: *Game, material: catalog.Material) ![2]u32 {
    const post = try starter.add(g, .block, .{ 0, 2, 0 }, .{ .size = .{ 0.1, 0.4, 0.1 }, .material = material });
    g.doc.part(post).?.pinned = true;
    const arm = try starter.add(g, .block, .{ 0.2, 2, 0.06 }, .{ .size = .{ 0.5, 0.06, 0.02 }, .material = material });
    try g.sync();
    return .{ post, arm };
}

fn run(g: *Game) void {
    g.frozen = false;
    g.sim.loose = true;
    g.sync() catch unreachable;
    for (0..120) |_| g.clock.step(g, phys.tick);
}

fn drive(g: *Game, ids: [2]u32, x: f32, kind: Kind) !void {
    const made = plan(&g.doc, ids[1], .{ x, 2, 0.07 }, .{ 0, 0, 1 }, kind, 1);
    try std.testing.expectEqual(ids[0], made.fits.b);
    try add(&g.doc, g.gpa, made.fits);
    try g.sync();
}

test "a lone bolt lets a part swing and a second one holds it" {
    const gpa = std.testing.allocator;
    for ([2]usize{ 1, 2 }) |bolts| {
        const g = try Game.init(gpa, std.testing.io, .{ .starter = false });
        defer g.deinit();
        const ids = try pair(g, .wood);
        for (0..bolts) |i| try drive(g, ids, ([2]f32{ -0.02, 0.03 })[i], .bolt);
        run(g);
        const hung = g.doc.part(ids[1]).?.position[1];
        try std.testing.expectEqual(bolts == 2, hung > 1.95);
        try std.testing.expectEqual(bolts == 2, g.doc.welded(ids[0], ids[1]));
    }
}

test "fasteners survive a save and leave with their pair" {
    const gpa = std.testing.allocator;
    const g = try Game.init(gpa, std.testing.io, .{ .starter = false });
    defer g.deinit();
    const ids = try pair(g, .wood);
    try drive(g, ids, 0, .screw);
    try std.testing.expect(g.doc.welded(ids[0], ids[1]));
    try std.testing.expectEqual(@as(usize, 0), g.doc.beads.items.len);
    const saved = try g.doc.serialize(gpa);
    defer gpa.free(saved);
    try g.doc.deserialize(gpa, saved);
    try std.testing.expectEqual(@as(usize, 1), g.doc.fasteners.items.len);
    try remove(&g.doc, gpa, 0);
    try std.testing.expect(!g.doc.welded(ids[0], ids[1]));
    const steel = plan(&g.doc, ids[1], .{ 0, 2, 0.07 }, .{ 0, 0, 1 }, .rivet, 1);
    try std.testing.expect(steel == .no);
}

test "the wrench ratchets one way, and big bolts are stronger" {
    var turned: f32 = 0;
    for (0..4) |_| try std.testing.expectEqual(0, ratchet(&turned, 1.0));
    try std.testing.expectEqual(0, ratchet(&turned, -3.0));
    try std.testing.expectEqual(1, ratchet(&turned, 1.0));
    const gpa = std.testing.allocator;
    const g = try Game.init(gpa, std.testing.io, .{ .starter = false });
    defer g.deinit();
    const ids = try pair(g, .steel);
    var made = plan(&g.doc, ids[1], .{ 0, 2, 0.07 }, .{ 0, 0, 1 }, .bolt, 0).fits;
    const small = capacity(&g.doc, made);
    made.size = 9;
    try std.testing.expect(capacity(&g.doc, made) > 10 * small);
}
