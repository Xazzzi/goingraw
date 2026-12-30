//! The grinder and the drill at work: they cut only where the disc or bit really is, each stretch takes its time, and what is left undone closes up again.
const std = @import("std");
const v = @import("vec.zig");
const catalog = @import("catalog.zig");
const model = @import("model.zig");
const solid = @import("solid.zig");
const snap = @import("snap.zig");
const hud = @import("hud.zig");
const shop = @import("shop.zig");
const fasten = @import("fasten.zig");
const draw_mod = @import("draw.zig");
const scene_types = @import("../render/scene.zig");
const input = @import("../input.zig");
const game_mod = @import("game.zig");
const Game = game_mod.Game;
const HandState = game_mod.HandState;
const mesh = scene_types.mesh;

/// The disc of the grinder's model, in its frame; it lies across x.
pub const hub: v.Vec3 = .{ -0.044, 0, -0.174 };
pub const disc_radius = 0.0605;
/// How deep the disc sinks into a finished stretch.
const sink = 0.012;
/// Half the width of the disc in the surface, that deep.
const bite = 0.036;
const cells = 32;
/// Seconds on a weld or nail to grind it off.
const grind_seconds = 0.5;
/// The bit's length ahead of the chuck.
const bit_length = 0.066;
/// How far the drill may lean and still bite.
const lean = std.math.degreesToRadians(35.0);
/// Near enough to square, or to a midpoint or mark, for the laser to say so.
const square_within = std.math.degreesToRadians(1.0);
const on_within = 0.003;

/// A straight cut begun: a plane of the part's frame, and how far each stretch of its line is.
const Groove = struct {
    part: u32,
    version: u32,
    normal: v.Vec3,
    offset: f32,
    /// Away from the part, and along the line, in the plane.
    out: v.Vec3,
    along: v.Vec3,
    from: f32,
    to: f32,
    done: [cells]f32 = @splat(0),
    idle: f32 = 0,

    fn at(c: Groove, i: usize) f32 {
        return c.from + (c.to - c.from) * (@as(f32, @floatFromInt(i)) + 0.5) / cells;
    }
    /// Metres of the line cut so far.
    fn length(c: Groove) f32 {
        var sum: f32 = 0;
        for (c.done) |d| sum += d;
        return sum / cells * (c.to - c.from);
    }
};

/// A hole begun, or none when `part` is 0.
const Hole = struct {
    part: u32 = 0,
    version: u32 = 0,
    axis: u32 = 0,
    side: f32 = 1,
    center: v.Vec3 = .{ 0, 0, 0 },
    radius: f32 = 0,
    seconds: f32 = 1,
    done: f32 = 0,
    idle: f32 = 0,
};

/// For sound, vibration and particles: the tool that runs, and what it is in.
pub const Working = struct {
    drill: bool,
    at: v.Vec3,
    /// 0 while it runs free.
    load: f32 = 0,
    material: catalog.Material = .steel,
    progress: f32 = 0,
};

const Laser = struct {
    from: v.Vec3,
    direction: v.Vec3,
    at: v.Vec3,
    normal: v.Vec3,
    color: [3]f32,
};

pub const State = struct {
    grooves: [8]Groove = undefined,
    count: usize = 0,
    /// The groove the disc is in.
    active: ?usize = null,
    /// This pull of the trigger is over; it takes another to start again.
    spent: bool = false,
    grinding: f32 = 0,
    hole: Hole = .{},
    /// The tool as shown: warped to a cut begun, and never deeper than it has cut.
    shown: ?v.Pose = null,
    working: ?Working = null,
    laser: ?Laser = null,
    color: [3]f32 = red,

    fn drop(s: *State, i: usize) void {
        s.count -= 1;
        s.grooves[i] = s.grooves[s.count];
        s.active = null;
    }
    fn begin(s: *State, c: Groove) void {
        if (s.count == s.grooves.len) {
            var least: usize = 0;
            for (s.grooves, 0..) |o, i| if (o.length() < s.grooves[least].length()) {
                least = i;
            };
            s.drop(least);
        }
        s.grooves[s.count] = c;
        s.active = s.count;
        s.count += 1;
    }
};

const red = [3]f32{ 1, 0.03, 0.02 };
const green = [3]f32{ 0.05, 1, 0.1 };
const blue = [3]f32{ 0.1, 0.4, 1 };
const white = [3]f32{ 1, 1, 1 };

fn colorOf(square: bool, on: bool) [3]f32 {
    return if (square and on) white else if (square) green else if (on) blue else red;
}

/// Seconds a metre of cut takes.
fn pace(m: catalog.Material) f32 {
    return switch (m) {
        .steel => 20,
        .aluminium, .concrete, .brick => 15,
        .lead, .glass, .polycarbonate => 12,
        else => 10,
    };
}

/// Every frame, whatever is in hand: what is not worked on closes up, the longer cuts later.
pub fn update(g: *Game, dt: f32) void {
    const s = &g.saw;
    s.shown = null;
    s.working = null;
    s.laser = null;
    if (!g.hands[input.right].trigger_down) {
        s.spent = false;
        s.active = null;
        s.grinding = 0;
    }
    if (g.tool != .cut) s.active = null;
    var i: usize = 0;
    while (i < s.count) {
        const c = &s.grooves[i];
        const p = g.doc.part(c.part);
        if (p == null or p.?.version != c.version) {
            s.drop(i);
            continue;
        }
        c.idle += dt;
        const long = c.length();
        if (c.idle > 2 + 30 * long) {
            const back = dt / (pace(p.?.material) * (c.to - c.from) / cells) / cells * 2;
            for (&c.done) |*d| d.* = @max(0, d.* - back);
            if (c.length() == 0) {
                s.drop(i);
                continue;
            }
        }
        i += 1;
    }
    const h = &s.hole;
    if (h.part == 0) return;
    const p = g.doc.part(h.part);
    h.idle += dt;
    if (h.idle > 1) h.done -= dt / (2 * h.seconds);
    if (p == null or p.?.version != h.version or h.done < 0) h.* = .{};
}

/// The tool in the real world, also while its hand works on an object shown at another scale.
fn real(g: *const Game, kind: @import("ring.zig").Kind) struct { v.Pose, f32 } {
    const z = &g.zoom;
    if (!z.mapped[input.right]) return .{ hud.heldPose(kind, g.hands[input.right].grip, g.hands[input.right].aim_pose), 1 };
    const was = z.hands[input.right];
    return .{ hud.heldPose(kind, was.grip, was.aim), 1 / z.view.factor };
}

fn place(g: *const Game, pose: v.Pose, at: v.Vec3) v.Vec3 {
    const p = v.apply(pose, at);
    return if (g.zoom.mapped[input.right]) g.zoom.view.real(p) else p;
}

/// The face a cut along a plane would leave.
fn section(p: model.Part, normal: v.Vec3, offset: f32, out: *[64]v.Vec3) []const v.Vec3 {
    var poly = solid.of(p);
    poly.clip(normal, offset, 255);
    for (poly.faces[0..poly.len]) |*f| if (f.source == 255) {
        const n = @min(f.len, out.len);
        @memcpy(out[0..n], f.points[0..n]);
        return out[0..n];
    };
    return out[0..0];
}

const Near = struct { at: v.Vec3, out: v.Vec3, distance: f32, inside: bool };

/// The nearest point of the outline to `c`, which lies in its plane.
fn nearest(points: []const v.Vec3, normal: v.Vec3, c: v.Vec3) ?Near {
    if (points.len < 3) return null;
    var middle: v.Vec3 = .{ 0, 0, 0 };
    for (points) |p| middle = v.add(middle, v.scale(p, 1 / @as(f32, @floatFromInt(points.len))));
    var best: Near = .{ .at = undefined, .out = undefined, .distance = std.math.inf(f32), .inside = true };
    for (points, 0..) |a, i| {
        const b = points[(i + 1) % points.len];
        const edge = v.sub(b, a);
        if (v.length(edge) < 1e-5) continue;
        var out = v.normalize(v.cross(edge, normal));
        if (v.dot(out, v.sub(middle, a)) > 0) out = v.scale(out, -1);
        if (v.dot(out, v.sub(c, a)) > 0) best.inside = false;
        const t = std.math.clamp(v.dot(v.sub(c, a), edge) / v.dot(edge, edge), 0, 1);
        const at = v.add(a, v.scale(edge, t));
        const far = v.distance(at, c);
        // at a corner, the side that faces the disc
        const tie = @abs(far - best.distance) < 0.0005 and v.dot(out, v.sub(c, at)) > v.dot(best.out, v.sub(c, best.at));
        if (far >= best.distance and !tie) continue;
        best.distance = v.distance(at, c);
        best.at = at;
        best.out = out;
    }
    return best;
}

/// How far out the outline reaches over a place on the line.
fn heightAt(points: []const v.Vec3, c: Groove, at: f32) ?f32 {
    var out: ?f32 = null;
    for (points, 0..) |a, i| {
        const b = points[(i + 1) % points.len];
        const sa = v.dot(a, c.along) - at;
        const sb = v.dot(b, c.along) - at;
        if (sa * sb > 0 or @abs(sa - sb) < 1e-6) continue;
        const h = v.dot(v.add(a, v.scale(v.sub(b, a), sa / (sa - sb))), c.out);
        if (out == null or h > out.?) out = h;
    }
    return out;
}

fn onMark(g: *const Game, p: model.Part, normal: v.Vec3, offset: f32) bool {
    for (g.snapping.marks) |mark| {
        const at = v.unapply(p.pose(), mark);
        if (solid.outside(p, at) < 0.02 and @abs(v.dot(normal, at) - offset) < on_within) return true;
    }
    return false;
}

fn largest(a: v.Vec3) usize {
    var out: usize = 0;
    for (1..3) |i| if (@abs(a[i]) > @abs(a[out])) {
        out = i;
    };
    return out;
}

/// The disc's plane in the part's frame, or why it cannot cut there. Rods and pipes only come apart square.
fn planeIn(p: model.Part, center: v.Vec3, normal: v.Vec3) shop.Cut {
    var n = v.rotate(v.conj(p.rotation), normal);
    var valid = true;
    if (catalog.info(p.kind).form == .cylinder) {
        valid = @abs(n[1]) > @cos(lean);
        if (valid) n = .{ 0, 1, 0 };
    }
    const m = largest(n);
    if (n[m] < 0) n = v.scale(n, -1);
    return .{ .part = p.id, .normal = n, .offset = v.dot(n, v.unapply(p.pose(), center)), .valid = valid };
}

fn describe(g: *Game, p: model.Part, c: *shop.Cut) void {
    if (!solid.cuttable(p.kind)) {
        c.valid = false;
        return shop.tell(g, "{s}: cannot be cut", .{catalog.info(p.kind).name});
    }
    if (!c.valid) return shop.tell(g, "Rods and pipes cut square only", .{});
    _ = solid.split(p, c.normal, c.offset) catch |err| {
        c.valid = false;
        return shop.tell(g, "{s}", .{shop.reason(err)});
    };
    const m = largest(c.normal);
    const length = (c.offset / c.normal[m] + p.size[m] / 2) * 100;
    shop.tell(g, "{d:.1} + {d:.1} cm  {d:.0} deg", .{ length, p.size[m] * 100 - length, std.math.radiansToDegrees(std.math.acos(std.math.clamp(c.normal[m], -1, 1))) });
}

/// The grinder in hand: the laser, the cut under the disc, and welds and nails it touches.
pub fn grinder(g: *Game, h: *HandState, dt: f32) !void {
    const s = &g.saw;
    const held = g.state.grind;
    g.state.cut = null;
    g.state.grind = null;
    g.puffs.len = 0;
    if (!h.tracked or h.hold != null or h.aim.what == .menu) return;
    const pose, const scale = real(g, .grinder);
    const center = place(g, pose, hub);
    const normal = v.rotate(pose.rotation, .{ 1, 0, 0 });
    const radius = disc_radius * scale;
    const running = h.trigger_down;
    if (running) s.working = .{ .drill = false, .at = center };

    // the part the disc is deepest in
    var points: [64]v.Vec3 = undefined;
    var touched: ?u32 = null;
    var deepest = radius;
    for (g.doc.parts.items) |p| {
        if (v.distance(p.position, center) > v.length(p.half()) + radius) continue;
        const n = v.rotate(v.conj(p.rotation), normal);
        const c = v.unapply(p.pose(), center);
        const near = nearest(section(p, n, v.dot(n, c), &points), n, c) orelse continue;
        const far = if (near.inside) -near.distance else near.distance;
        if (far >= deepest) continue;
        deepest = far;
        touched = p.id;
    }

    // a cut begun draws the disc into its plane, the nearer the more
    var best: ?usize = null;
    var pull: f32 = 0;
    for (s.grooves[0..s.count], 0..) |c, i| {
        if (s.active != null and s.active != i) continue;
        const p = (g.doc.part(c.part) orelse continue).*;
        const n = v.rotate(p.rotation, c.normal);
        const off = v.dot(c.normal, v.unapply(p.pose(), center)) - c.offset;
        const local = v.sub(v.unapply(p.pose(), center), v.scale(c.normal, off));
        const near = nearest(section(p, c.normal, c.offset, &points), c.normal, local) orelse continue;
        const angle = std.math.acos(std.math.clamp(@abs(v.dot(n, normal)), 0, 1));
        const reach = if (near.inside) 1 else snap.strength(near.distance - radius, 0.005, 0.05);
        const weight = reach * snap.strength(off, 0.01, 0.04) * snap.strength(angle, std.math.degreesToRadians(4.0), std.math.degreesToRadians(15.0));
        if (weight <= pull) continue;
        pull = weight;
        best = i;
    }
    if (best == null and s.active != null) {
        s.active = null;
        s.spent = true;
    }

    var shown = pose;
    if (best) |i| {
        const c = s.grooves[i];
        const p = g.doc.part(c.part).?.*;
        var n = v.rotate(p.rotation, c.normal);
        if (v.dot(n, normal) < 0) n = v.scale(n, -1);
        const about = v.cross(normal, n);
        const sine = v.length(about);
        const turn = if (sine < 1e-5) v.identity else v.axisAngle(v.scale(about, 1 / sine), std.math.asin(@min(sine, 1)) * pull);
        const off = v.dot(c.normal, v.unapply(p.pose(), center)) - c.offset;
        shown = about_: {
            const middle = v.apply(pose, hub);
            const rotation = v.unit(v.mul(turn, pose.rotation));
            const moved = v.sub(middle, v.scale(v.rotate(p.rotation, c.normal), off * pull / scale));
            break :about_ .{ .position = v.sub(moved, v.rotate(rotation, hub)), .rotation = rotation };
        };
        if (running and !s.spent and pull > 0.5) s.active = i;
        touched = c.part;
    }

    if (touched) |id| {
        const p = g.doc.part(id).?.*;
        var c = planeIn(p, center, normal);
        if (best) |i| {
            c.normal = s.grooves[i].normal;
            c.offset = s.grooves[i].offset;
            c.valid = true;
        }
        const local = v.unapply(p.pose(), center);
        const within = v.sub(local, v.scale(c.normal, v.dot(c.normal, local) - c.offset));
        const outline = section(p, c.normal, c.offset, &points);
        const near = nearest(outline, c.normal, within) orelse return;
        const contact = v.apply(p.pose(), near.at);
        const touching = near.inside or near.distance < radius;

        // welds and nails under the disc go first
        if (s.active == null) if (shop.snapped(g, p, contact, held)) |target| {
            g.state.grind = target;
            shop.describeGrind(g, target);
            if (!running or s.spent) return;
            s.working = .{ .drill = false, .at = target.at, .load = 1, .progress = s.grinding / grind_seconds };
            s.grinding += dt;
            if (s.grinding < grind_seconds) return;
            s.spent = true;
            return shop.grindOff(g, target);
        };
        describe(g, p, &c);
        g.state.cut = c;
        s.color = colorFor(g, p, c);
        if (running and !s.spent and s.active == null and touching) {
            if (!c.valid) {
                s.spent = true;
                return g.say("{s}", .{shop.note(g)});
            }
            s.begin(begun(p, c, outline, near.out));
        }
        var sunk: f32 = 0;
        if (s.active) |i| {
            const groove = &s.grooves[i];
            // a first touch on a corner does not say yet along which side the cut goes
            if (touching and !near.inside and groove.length() < 0.15 * (groove.to - groove.from) and v.dot(near.out, groove.out) < 0.7) groove.* = begun(p, c, outline, near.out);
            const at = v.dot(within, groove.along);
            const long = (groove.to - groove.from) / cells;
            const half = @max(bite * scale, long);
            var left: f32 = 0;
            for (groove.done, 0..) |d, k| if (@abs(groove.at(k) - at) < half and d < 1) {
                left += 1;
            };
            if (touching) {
                groove.idle = 0;
                for (&groove.done, 0..) |*d, k| if (@abs(groove.at(k) - at) < half) {
                    if (d.* < 1) d.* = @min(1, d.* + dt / (pace(p.material) * long * left));
                    sunk = @max(sunk, d.* * sink);
                };
                s.working = .{ .drill = false, .at = contact, .load = if (left > 0) 1 else 0.3, .material = p.material, .progress = groove.length() / (groove.to - groove.from) };
                g.pulse(input.right, if (left > 0) 0.35 else 0.12, 0.02);
            }
            // the last scraps at the ends break off by themselves
            const whole = groove.length() > 0.96 * (groove.to - groove.from) and std.mem.min(f32, &groove.done) > 0.6;
            if (whole) {
                s.drop(i);
                s.spent = true;
                s.shown = shown;
                return shop.cut(g, id, c.normal, c.offset);
            }
        }
        // it rests on the surface, or as deep as it has cut
        const out = if (best) |i| (if (i < s.count) s.grooves[i].out else near.out) else near.out;
        const depth = radius - (if (near.inside) -near.distance else near.distance);
        if (depth > sunk) shown.position = v.add(shown.position, v.scale(v.rotate(p.rotation, out), (depth - sunk) / scale));
        s.shown = shown;
        return;
    }
    if (running) s.grinding = 0;

    // nothing under the disc: the laser shows where it would cut
    const forward = v.rotate(pose.rotation, .{ 0, 0, -1 });
    const hit = g.sim.world.raycast(center, v.scale(forward, g.tool_arm), .world) orelse return;
    const p = g.doc.parts.items[g.sim.partOfHit(hit) orelse return];
    var c = planeIn(p, center, normal);
    describe(g, p, &c);
    g.state.cut = c;
    s.color = colorFor(g, p, c);
}

fn begun(p: model.Part, c: shop.Cut, outline: []const v.Vec3, out: v.Vec3) Groove {
    const along = v.normalize(v.cross(c.normal, out));
    var made: Groove = .{ .part = p.id, .version = p.version, .normal = c.normal, .offset = c.offset, .out = out, .along = along, .from = std.math.inf(f32), .to = -std.math.inf(f32) };
    for (outline) |q| {
        made.from = @min(made.from, v.dot(q, along));
        made.to = @max(made.to, v.dot(q, along));
    }
    return made;
}

fn colorFor(g: *const Game, p: model.Part, c: shop.Cut) [3]f32 {
    const m = largest(c.normal);
    const middle = @abs(c.offset / c.normal[m]) < on_within;
    return colorOf(c.normal[m] > @cos(square_within), middle or onMark(g, p, c.normal, c.offset));
}

/// The drill in hand: the laser dot and cone, and the hole under the bit.
pub fn drill(g: *Game, h: *HandState, dt: f32) !void {
    const s = &g.saw;
    g.state.bore = null;
    g.puffs.len = 0;
    if (!h.tracked or h.hold != null or h.aim.what == .menu) return;
    const pose, const scale = real(g, .drill);
    const tip = place(g, pose, hud.tipOf(.drill));
    const forward = v.rotate(pose.rotation, .{ 0, 0, -1 });
    const running = h.trigger_down;
    if (running) s.working = .{ .drill = true, .at = tip };
    // from the chuck, so that a bit pushed into a part still finds its face
    const behind = (bit_length + 0.05) * scale;
    const from = v.sub(tip, v.scale(forward, behind));
    const hit = g.sim.world.raycast(from, v.scale(forward, behind + g.tool_arm), .world) orelse return;
    s.laser = .{ .from = tip, .direction = forward, .at = hit.point, .normal = hit.normal, .color = red };
    const p = g.doc.parts.items[g.sim.partOfHit(hit) orelse return];
    const deep = behind - hit.distance;
    const touching = deep > -0.004;
    if (touching and try fasten.drillOut(g, h)) return shop.tell(g, "Drill it out", .{});
    if (!solid.drillable(p.kind)) return shop.tell(g, "{s}: cannot be drilled", .{catalog.info(p.kind).name});

    const normal = v.rotate(v.conj(p.rotation), hit.normal);
    const axis = largest(normal);
    const tilt = std.math.acos(std.math.clamp(-v.dot(forward, hit.normal), -1, 1));
    var at = v.unapply(p.pose(), hit.point);
    var middle = false;
    for (0..3) |i| if (i != axis and @abs(at[i]) < on_within) {
        middle = true;
    };
    for (g.snapping.marks) |mark| if (v.distance(mark, hit.point) < on_within) {
        middle = true;
    };
    s.laser.?.color = colorOf(tilt < square_within * 1.5, middle);
    at[axis] = 0;

    const bit = shop.bits[g.state.bit];
    const hole = &s.hole;
    var pull: f32 = 0;
    if (hole.part == p.id and hole.axis == axis and hole.radius == bit.diameter / 2) pull = snap.strength(v.distance(at, hole.center), 0.008, 0.03);
    const resumes = pull > 0.5;
    if (resumes) at = hole.center;
    var bore: shop.Bore = .{ .part = p.id, .axis = @intCast(axis), .side = std.math.sign(normal[axis]), .center = at, .radius = bit.diameter / 2, .valid = false };
    var made: ?model.Part = null;
    if (@abs(normal[axis]) < 0.99) {
        shop.tell(g, "Drill a flat side, not a slant", .{});
    } else if (tilt > lean) {
        shop.tell(g, "Hold the drill straighter", .{});
    } else if (solid.drill(p, bore.axis, at, bore.radius)) |result| {
        made = result;
        bore.valid = true;
        shop.tell(g, "{s} hole", .{bit.name});
    } else |err| shop.tell(g, "{s}", .{shop.reason(err)});
    g.state.bore = bore;

    var sunk: f32 = 0;
    if (running and touching and !s.spent) {
        var bored = made orelse {
            s.spent = true;
            return g.say("{s}", .{shop.note(g)});
        };
        if (!resumes) hole.* = .{ .part = p.id, .version = p.version, .axis = bore.axis, .side = bore.side, .center = at, .radius = bore.radius, .seconds = std.math.clamp(0.3 + p.size[axis] * pace(p.material), 0.5, 2) };
        hole.idle = 0;
        hole.done += dt / hole.seconds;
        s.working = .{ .drill = true, .at = hit.point, .load = 1, .material = p.material, .progress = hole.done };
        g.pulse(input.right, 0.35, 0.02);
        if (hole.done >= 1) {
            hole.* = .{};
            s.spent = true;
            bored.version = p.version +% 1;
            return shop.bored(g, p, bored, hit.point);
        }
        pull = 1;
    }
    if (hole.part == p.id and pull > 0) sunk = hole.done * p.size[axis];
    if (!touching) return;
    var shown = pose;
    if (deep > sunk) shown.position = v.sub(shown.position, v.scale(forward, (deep - sunk) / scale));
    if (pull > 0) {
        var to = hole.center;
        to[axis] = v.unapply(p.pose(), hit.point)[axis];
        shown.position = v.add(shown.position, v.scale(v.sub(v.apply(p.pose(), to), hit.point), pull / scale));
    }
    s.shown = shown;
}

/// The lasers, and the cuts and holes begun.
pub fn draw(g: *Game) void {
    const view = &g.view;
    const s = &g.saw;
    const dark: scene_types.Material = .{ .color = .{ 0.012, 0.01, 0.009, 1 }, .roughness = 0.95 };
    var points: [64]v.Vec3 = undefined;
    for (s.grooves[0..s.count]) |c| {
        const p = (g.doc.part(c.part) orelse continue).*;
        const outline = section(p, c.normal, c.offset, &points);
        const turn = v.mul(p.rotation, frame(c.along, c.out));
        for (c.done, 0..) |d, i| {
            if (d < 0.02) continue;
            const high = heightAt(outline, c, c.at(i)) orelse continue;
            const at = v.add(v.add(v.scale(c.normal, c.offset), v.scale(c.along, c.at(i))), v.scale(c.out, high));
            view.at(mesh.box, .{ .position = v.apply(p.pose(), at), .rotation = turn }, .{ (c.to - c.from) / cells + 0.0005, 0.0012, 0.001 + 0.003 * d }, dark);
        }
    }
    if (s.hole.part != 0) if (g.doc.part(s.hole.part)) |p| {
        var at = s.hole.center;
        at[s.hole.axis] = s.hole.side * p.size[s.hole.axis] / 2;
        var out: v.Vec3 = .{ 0, 0, 0 };
        out[s.hole.axis] = 1;
        const wide = 2 * s.hole.radius * @min(1, 0.4 + 2 * s.hole.done);
        view.at(mesh.cylinder, .{ .position = v.apply(p.pose(), at), .rotation = v.mul(p.rotation, v.fromTo(.{ 0, 1, 0 }, out)) }, .{ wide, 0.0015, wide }, dark);
    };
    if (g.tool == .cut) if (g.state.cut) |c| if (g.doc.part(c.part)) |p| {
        const look = draw_mod.glow(s.color, 4);
        const eye = v.unapply(p.pose(), place(g, real(g, .grinder)[0], hub));
        const outline = section(p.*, c.normal, c.offset, &points);
        for (outline, 0..) |a, i| {
            // only the sides the light falls on
            const b = outline[(i + 1) % outline.len];
            const lit = nearest(outline, c.normal, v.scale(v.add(a, b), 0.5)) orelse continue;
            if (v.dot(lit.out, v.sub(eye, a)) <= 0) continue;
            const off = v.scale(lit.out, 0.0008);
            view.bar(mesh.cylinder, v.apply(p.pose(), v.add(a, off)), v.apply(p.pose(), v.add(b, off)), 0.0022, look);
        }
    };
    if (g.tool == .drill) if (s.laser) |l| {
        const look = draw_mod.glow(l.color, 4);
        const lift = v.scale(l.normal, 0.0008);
        view.at(mesh.sphere, .{ .position = v.add(l.at, lift) }, @splat(0.005), look);
        // a cone of light a little wider than the bit, cut by the surface it lands on
        const side = v.normalize(v.cross(l.direction, if (@abs(l.direction[1]) < 0.9) .{ 0, 1, 0 } else .{ 1, 0, 0 }));
        const up = v.cross(side, l.direction);
        const wide = shop.bits[g.state.bit].diameter / 2;
        const segments = 24;
        var last: ?v.Vec3 = null;
        for (0..segments + 1) |i| {
            const a = std.math.tau * @as(f32, @floatFromInt(i)) / segments;
            const across = v.add(v.scale(side, @cos(a)), v.scale(up, @sin(a)));
            const from = v.add(l.from, v.scale(across, wide));
            const way = v.add(l.direction, v.scale(across, 0.06));
            const slope = v.dot(way, l.normal);
            const t = if (slope < -0.05) v.dot(v.sub(l.at, from), l.normal) / slope else -1;
            const at: ?v.Vec3 = if (t >= -0.2 and t < 6) v.add(v.add(from, v.scale(way, t)), lift) else null;
            if (last != null and at != null) view.bar(mesh.cylinder, last.?, at.?, 0.0018, look);
            last = at;
        }
    };
}

/// The turn that takes x to `x` and z to `z`.
fn frame(x: v.Vec3, z: v.Vec3) v.Quat {
    const first = v.fromTo(.{ 1, 0, 0 }, x);
    const moved = v.rotate(first, .{ 0, 0, 1 });
    return v.unit(v.mul(v.axisAngle(x, std.math.atan2(v.dot(v.cross(moved, z), x), v.dot(moved, z))), first));
}
