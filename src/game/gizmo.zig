//! The shape tool: handles on the selected part or joint that change its dimensions, a panel for the
//! values without a handle, and what follows along when a part changes.
const std = @import("std");
const v = @import("vec.zig");
const ui = @import("ui.zig");
const panels = @import("panels.zig");
const menu = @import("menu.zig");
const catalog = @import("catalog.zig");
const model = @import("model.zig");
const gear = @import("gear.zig");
const solid = @import("solid.zig");
const belt = @import("belt.zig");
const sim_mod = @import("sim.zig");
const tools = @import("tools.zig");
const draw_mod = @import("draw.zig");
const scene_types = @import("../render/scene.zig");
const input = @import("../input.zig");
const game_mod = @import("game.zig");
const Game = game_mod.Game;
const HandState = game_mod.HandState;
const Part = model.Part;
const mesh = scene_types.mesh;

/// How far a handle stands off what it changes.
const standoff = 0.07;
const smallest = 0.01;
const longest = 12;
pub const panel_width = 620;
/// Metres per pixel: the panel stands about a metre off.
const panel_unit = 0.0007;
const row_height = 68;
const chip_height = 60;
const max_buttons = 40;

pub const Handle = struct {
    kind: enum { face, radial, travel, length },
    axis: u8 = 0,
    sign: f32 = 1,
    /// In the world, and the way it is dragged to make more.
    at: v.Vec3,
    out: v.Vec3,

    fn same(a: Handle, b: Handle) bool {
        return a.kind == b.kind and a.axis == b.axis and a.sign == b.sign;
    }
};

const Drag = struct { handle: Handle, from: f32, value: f32, edited: bool = false };

pub const State = struct {
    part: u32 = 0,
    joint: u32 = 0,
    /// The handle the ray is on.
    hot: ?Handle = null,
    drag: ?Drag = null,
    pose: v.Pose = .{},
    /// The panel pixel the ray is on.
    hover: ?[2]f32 = null,
};

pub const Type = enum { spur, helical, bevel, ring, rack, worm };
pub const Param = enum { x, y, z, radius, size, teeth, module, helix, starts, force, speed, travel, stiffness, damping, rest, ratio, tension, friction };
pub const Action = union(enum) { step: struct { param: Param, way: i8 }, type: Type, mesh, flip, done };
pub const Button = struct { rect: ui.Rect, label: []const u8, action: Action };

pub fn typeOf(p: Part) ?Type {
    return switch (p.kind) {
        .rack => .rack,
        .worm => .worm,
        .gear => switch (p.gear) {
            .spur => if (p.angle == 0) .spur else .helical,
            .bevel => .bevel,
            .ring => .ring,
        },
        else => null,
    };
}

fn round(p: Part) bool {
    return catalog.info(p.kind).form != .box;
}

fn selected(g: *Game) ?Part {
    const id = g.state.gizmo.part;
    return if (id == 0) null else if (g.doc.part(id)) |p| p.* else null;
}

fn chosen(g: *Game) ?model.Joint {
    const id = g.state.gizmo.joint;
    return if (id == 0) null else if (g.doc.joint(id)) |j| j.* else null;
}

fn active(g: *const Game) bool {
    return g.tool == .shape and g.seated == null and (g.state.gizmo.part != 0 or g.state.gizmo.joint != 0);
}

/// Takes a part or a joint to shape; the panel comes up beside it.
pub fn select(g: *Game, part: u32, joint: u32) void {
    const s = &g.state.gizmo;
    s.* = .{ .part = part, .joint = joint };
    var at: v.Vec3 = undefined;
    var reach: f32 = 0.1;
    if (selected(g)) |p| {
        at = p.position;
        reach = v.length(p.half());
    } else if (chosen(g)) |j| {
        const ends = sim_mod.Sim.anchors(&g.doc, j);
        at = v.scale(v.add(ends[0], ends[1]), 0.5);
    } else return;
    var way = v.sub(at, g.head.position);
    way[1] = 0;
    const far = v.length(way);
    way = if (far > 0.05) v.scale(way, 1 / far) else .{ 0, 0, -1 };
    const distance = std.math.clamp(far, 0.6, 1.1);
    // beside what is shaped, on the side towards where the head faces, so both stay in sight
    const gaze = v.rotate(g.head.rotation, .{ 0, 0, -1 });
    const side: f32 = if (v.cross(gaze, way)[1] < -0.02) 1 else -1;
    const aside = std.math.atan2(@min(reach, 1) + standoff, @max(far, 0.6)) + std.math.atan2(@as(f32, panel_width) * panel_unit / 2 + 0.03, distance);
    way = v.rotate(v.yaw(side * @min(aside, 0.65)), way);
    var spot = v.add(g.head.position, v.scale(way, distance));
    spot[1] = g.head.position[1] - 0.15;
    s.pose = menu.facing(spot, g.head.position);
}

// --- handles ---

pub fn handles(g: *Game, out: *[6]Handle) []const Handle {
    var n: usize = 0;
    if (selected(g)) |p| {
        const half = p.half();
        for (0..3) |k| for ([_]f32{ -1, 1 }) |sign| {
            const radial = round(p) and (k != 1 or catalog.info(p.kind).form == .sphere);
            var local: v.Vec3 = .{ 0, 0, 0 };
            local[k] = sign;
            const way = v.rotate(p.rotation, local);
            // four handles round a cylinder would crowd it: its two ends and two sides do
            if (radial and catalog.info(p.kind).form == .cylinder and k == 2 and sign < 0) continue;
            if (n == out.len) break;
            out[n] = .{ .kind = if (radial) .radial else .face, .axis = @intCast(k), .sign = sign, .at = v.add(p.position, v.scale(way, half[k] + standoff)), .out = way };
            n += 1;
        };
    } else if (chosen(g)) |j| {
        const ends = sim_mod.Sim.anchors(&g.doc, j);
        switch (j.kind) {
            .slider, .piston => {
                const axis = v.normalize(sim_mod.Sim.jointAxis(&g.doc, j));
                for ([_]f32{ -1, 1 }) |sign| {
                    const way = v.scale(axis, sign);
                    out[n] = .{ .kind = .travel, .sign = sign, .at = v.add(ends[0], v.scale(way, j.travel / 2 + standoff)), .out = way };
                    n += 1;
                }
            },
            .spring, .strut, .link, .rope => {
                const way = v.normalize(v.sub(ends[1], ends[0]));
                out[0] = .{ .kind = if (j.kind == .strut) .travel else .length, .at = v.add(ends[1], v.scale(way, standoff)), .out = way };
                n = 1;
            },
            else => {},
        }
    }
    return out[0..n];
}

/// Puts the ray on a handle, if it passes close enough and nothing much nearer is in the way.
pub fn aimHandle(g: *Game, h: *HandState, origin: v.Vec3, direction: v.Vec3) bool {
    const s = &g.state.gizmo;
    s.hot = null;
    if (!active(g)) return false;
    var buffer: [6]Handle = undefined;
    var best: f32 = 1;
    var reach: f32 = 0;
    for (handles(g, &buffer)) |handle| {
        const along = v.dot(v.sub(handle.at, origin), direction);
        if (along < 0 or (h.aim.what != .nothing and along > h.aim.distance + 0.25)) continue;
        const off = v.distance(handle.at, v.add(origin, v.scale(direction, along))) / @max(0.035, 0.022 * along);
        if (off < best) {
            best = off;
            reach = along;
            s.hot = handle;
        }
    }
    const hot = s.hot orelse return false;
    h.aim = .{ .what = .handle, .point = hot.at, .distance = reach };
    return true;
}

/// Distance along the line `point + t * direction` that is closest to the ray.
fn alongLine(start: v.Vec3, direction: v.Vec3, origin: v.Vec3, ray_direction: v.Vec3) f32 {
    const w = v.sub(start, origin);
    const b = v.dot(direction, ray_direction);
    const d = v.dot(direction, w);
    const e = v.dot(ray_direction, w);
    const sine = 1 - b * b;
    return if (sine < 1e-4) 0 else (b * e - d) / sine;
}

/// What one press of - or + adds, which stays useful with the grid off.
fn pressStep(g: *const Game, value: f32) f32 {
    if (g.snapping.grid > 0) return snapStep(g, value);
    return if (value < 0.03) 0.001 else if (value < 0.15) 0.01 else 0.05;
}

fn snapStep(g: *const Game, value: f32) f32 {
    const grid = g.snapping.grid;
    if (grid <= 0) return 0.001;
    return if (value < 0.03) 0.001 else if (value < 0.15) @min(grid, 0.01) else grid;
}

pub fn update(g: *Game, h: *HandState) !void {
    const s = &g.state.gizmo;
    if (s.part != 0 and g.doc.part(s.part) == null) s.* = .{};
    if (s.joint != 0 and g.doc.joint(s.joint) == null) s.* = .{};
    const origin = h.aim_pose.position;
    const way = v.rotate(h.aim_pose.rotation, .{ 0, 0, -1 });
    if (s.drag) |*d| {
        if (!h.trigger_down or (s.part == 0 and s.joint == 0)) {
            s.drag = null;
            return;
        }
        const moved = alongLine(d.handle.at, d.handle.out, origin, way) - d.from;
        if (!d.edited) {
            if (@abs(moved) < 1e-4) return;
            try g.remember();
            if (try dragTo(g, d.handle, d.value, moved)) {
                d.edited = true;
                g.pulse(input.right, 0.15, 0.006);
            } else {
                g.gpa.free(g.undos.pop().?);
            }
            return;
        }
        if (try dragTo(g, d.handle, d.value, moved)) {
            g.pulse(input.right, 0.15, 0.006);
        }
        return;
    }
    if (h.hold != null or !h.triggerPressed()) return;
    if (h.aim.what == .handle) if (s.hot) |handle| {
        const value = if (selected(g)) |p| p.size[handle.axis] else if (chosen(g)) |j| if (handle.kind == .length) j.rest else j.travel else return;
        s.drag = .{ .handle = handle, .from = alongLine(handle.at, handle.out, origin, way), .value = value };
        g.pulse(input.right, 0.4, 0.02);
        return;
    };
    switch (h.aim.what) {
        .part => select(g, h.aim.part, 0),
        .joint => select(g, 0, h.aim.joint),
        else => s.* = .{},
    }
    if (s.part != 0 or s.joint != 0) g.pulse(input.right, 0.4, 0.02);
}

/// What the handle makes of a drag of `moved` metres from where the value was `value`.
fn dragTo(g: *Game, handle: Handle, value: f32, moved: f32) !bool {
    if (selected(g)) |p| {
        const radial = handle.kind == .radial;
        var wanted = value + if (radial) 2 * moved else moved;
        if (radial) wanted = 2 * v.round(wanted / 2, snapStep(g, value / 2)) else wanted = v.round(wanted, snapStep(g, value));
        return setSize(g, p.id, handle.axis, if (radial) 0 else handle.sign, wanted);
    }
    var j = chosen(g) orelse return false;
    switch (handle.kind) {
        .length => j.rest = std.math.clamp(v.round(value + moved, snapStep(g, value)), 0.02, 20),
        .travel => {
            const both: f32 = if (j.kind == .strut) 1 else 2;
            j.travel = std.math.clamp(v.round(value + both * moved, snapStep(g, value)), 0.05, 6);
        },
        else => return false,
    }
    return setJoint(g, j);
}

// --- changing a part ---

/// The least and the most a part may measure along one of its axes.
pub fn limits(p: Part, axis: usize) [2]f32 {
    const radial = round(p) and axis != 1;
    const low: f32 = if (p.kind == .sheet and axis == 1) 0.001 else smallest;
    const high: f32 = switch (p.kind) {
        .wheel, .small_wheel, .pulley => if (radial) 2 else 1,
        .ball, .lamp => 2,
        else => longest,
    };
    var out: [2]f32 = .{ @min(low, p.size[axis]), @max(high, p.size[axis]) };
    if (p.kind == .engine or p.kind == .alternator or p.kind == .pump or p.kind == .seat) {
        const full = catalog.info(p.kind).size[axis];
        out = .{ full * 0.5, full * 2.5 };
    }
    return out;
}

/// Makes the part measure `value` along its local `axis`. A `sign` of 1 or -1 moves that face and
/// keeps the other; 0 grows both ways, as radii do.
pub fn setSize(g: *Game, id: u32, axis: usize, sign: f32, value: f32) !bool {
    const before = (g.doc.part(id) orelse return false).*;
    var after = before;
    const low, const high = limits(before, axis);
    const size = std.math.clamp(value, low, high);
    const radial = round(before) and (axis != 1 or catalog.info(before.kind).form == .sphere);
    if (gear.toothed(before.kind) and before.kind != .worm and (radial or (before.kind == .rack and axis == 0))) {
        // teeth come whole
        const m = gear.module(before);
        const rim = if (gear.isRing(before)) 2 * gear.rimOf(m) else 0;
        const pitch: f32 = if (before.kind == .rack) std.math.pi * m else m;
        const fewest: f32 = if (gear.isRing(before)) 16 else gear.min_teeth;
        const n = std.math.clamp(@round((value - rim) / pitch), fewest, @as(f32, gear.max_teeth));
        after.size = gear.sized(before, @intFromFloat(n));
    } else {
        after.size[axis] = size;
        if (radial) {
            after.size[0] = size;
            after.size[2] = size;
            if (catalog.info(before.kind).form == .sphere) after.size[1] = size;
        }
    }
    if (!radial and sign != 0) {
        var shift: v.Vec3 = .{ 0, 0, 0 };
        shift[axis] = sign * (after.size[axis] - before.size[axis]) / 2;
        after.position = v.add(before.position, v.rotate(before.rotation, shift));
    }
    return reshape(g, before, after);
}

/// Where a point of the old part's frame goes: with a face it was near, or nowhere.
fn carried(before: Part, after: Part, shift: v.Vec3, spot: v.Vec3, share: f32) v.Vec3 {
    var out: v.Vec3 = .{ 0, 0, 0 };
    for (0..3) |k| {
        const old = before.size[k] / 2;
        const grown = after.size[k] / 2 - old;
        if (spot[k] > old * share + 1e-4) out[k] = shift[k] + grown;
        if (spot[k] < -old * share - 1e-4) out[k] = shift[k] - grown;
    }
    return out;
}

fn largest(a: v.Vec3) usize {
    var out: usize = 0;
    for (1..3) |i| {
        if (@abs(a[i]) > @abs(a[out])) out = i;
    }
    return out;
}

/// Moves the cuts and holes of a part with its faces, or says why its size cannot change that way.
fn recut(before: Part, after: *Part, shift: v.Vec3) ?[]const u8 {
    if (!before.shaped()) return null;
    const grown = v.sub(after.size, before.size);
    for (after.planes[0..after.plane_count]) |*plane| {
        const normal: v.Vec3 = plane[0..3].*;
        for (0..3) |k| {
            if (@abs(grown[k]) < 1e-5 or @abs(normal[k]) < 1e-4) continue;
            // only the length along a slanted end keeps its angle and its corners
            if (k != largest(normal)) return "Slanted cut: that size is fixed";
            plane[3] += @abs(normal[k]) * grown[k] / 2;
        }
    }
    // a chamfer moves with both of its faces, so its width stays
    for (after.bevels[0..after.bevel_count]) |*plane| {
        for (0..3) |k| plane[3] += @abs(plane[k]) * grown[k] / 2;
    }
    var whole = after.*;
    whole.hole_count = 0;
    for (after.holes[0..after.hole_count]) |*h| {
        var center = v.sub(v.add(h.center, carried(before, after.*, shift, h.center, 0)), shift);
        center[h.axis] = 0;
        h.center = center;
        whole = solid.drill(whole, h.axis, center, h.radius) catch return "Too small for its holes";
    }
    if (after.clipped() and !solid.sound(after.*)) return if (after.plane_count > 0) "The cut would not fit that size" else "Too small for its bevels";
    solid.refresh(after);
    return null;
}

const Neighbour = struct { id: u32, shift: v.Vec3 };

/// The parts that move as one with `start`, not counting `id`; false if one of them is anchored.
fn component(g: *Game, id: u32, start: u32, out: *std.ArrayList(u32)) !bool {
    out.clearRetainingCapacity();
    try out.append(g.gpa, start);
    var at: usize = 0;
    var free = true;
    while (at < out.items.len) : (at += 1) {
        const own = out.items[at];
        if ((g.doc.part(own) orelse continue).pinned) free = false;
        for (g.doc.welds.items) |w| {
            const other = if (w.a == own) w.b else if (w.b == own) w.a else continue;
            if (other != id and std.mem.indexOfScalar(u32, out.items, other) == null) try out.append(g.gpa, other);
        }
        for (g.doc.joints.items) |j| {
            if (j.a == 0 or model.jointInfo(j.kind).two_points) continue;
            const other = if (j.a == own) j.b else if (j.b == own) j.a else continue;
            if (other != id and std.mem.indexOfScalar(u32, out.items, other) == null) try out.append(g.gpa, other);
        }
    }
    return free;
}

/// Moves welded and jointed parts with the faces they sit on, and returns what each neighbour did.
fn follow(g: *Game, before: Part, after: Part, shift: v.Vec3) !void {
    var near: std.ArrayList(Neighbour) = .empty;
    defer near.deinit(g.gpa);
    const half = before.half();
    for (g.doc.welds.items) |w| {
        const other = if (w.a == before.id) w.b else if (w.b == before.id) w.a else continue;
        const q = g.doc.part(other) orelse continue;
        var contact = v.unapply(before.pose(), q.position);
        for (&contact, half) |*c, limit| c.* = std.math.clamp(c.*, -limit, limit);
        try near.append(g.gpa, .{ .id = other, .shift = carried(before, after, shift, contact, 0.5) });
    }
    for (g.doc.joints.items) |j| {
        if (model.jointInfo(j.kind).two_points) continue;
        if (j.a == before.id) try near.append(g.gpa, .{ .id = j.b, .shift = carried(before, after, shift, j.anchor_a, 0.5) });
        if (j.b == before.id and j.a != 0) try near.append(g.gpa, .{ .id = j.a, .shift = carried(before, after, shift, j.anchor_b, 0.5) });
    }

    var group: std.ArrayList(u32) = .empty;
    defer group.deinit(g.gpa);
    var done: std.ArrayList(u32) = .empty;
    defer done.deinit(g.gpa);
    var moved: std.ArrayList(u32) = .empty;
    defer moved.deinit(g.gpa);
    for (near.items) |n| {
        if (std.mem.indexOfScalar(u32, done.items, n.id) != null) continue;
        var free = try component(g, before.id, n.id, &group);
        try done.appendSlice(g.gpa, group.items);
        if (v.length(n.shift) < 1e-5) continue;
        // a frame that reaches both ends stays as it is
        for (near.items) |other| {
            if (std.mem.indexOfScalar(u32, group.items, other.id) != null and v.distance(other.shift, n.shift) > 0.001) free = false;
        }
        if (!free) continue;
        const world = v.rotate(before.rotation, n.shift);
        for (group.items) |member| {
            const p = g.doc.part(member) orelse continue;
            p.position = v.add(p.position, world);
            p.version +%= 1;
            try moved.append(g.gpa, member);
        }
        for (g.doc.joints.items) |*j| {
            if (j.a == 0 and std.mem.indexOfScalar(u32, group.items, j.b) != null) j.anchor_a = v.add(j.anchor_a, world);
        }
    }

    // the part's own anchors: with their face, unless what they hold has to stay behind
    for (g.doc.joints.items) |*j| {
        const points = sim_mod.Sim.anchors(&g.doc, j.*);
        const two = model.jointInfo(j.kind).two_points;
        for ([2]u32{ j.a, j.b }, [2]u32{ j.b, j.a }, [2]*v.Vec3{ &j.anchor_a, &j.anchor_b }) |end, other, anchor| {
            if (end != before.id) continue;
            var by = carried(before, after, shift, anchor.*, 0.5);
            if (!two and std.mem.indexOfScalar(u32, moved.items, other) == null) by = .{ 0, 0, 0 };
            anchor.* = v.sub(v.add(anchor.*, by), shift);
        }
        // links and ropes keep the slack they had
        if (j.kind == .link or j.kind == .rope) {
            var now = j.*;
            if (j.a == before.id) now.a = 0;
            if (j.b == before.id) now.b = 0;
            if (j.a == before.id) now.anchor_a = v.apply(after.pose(), j.anchor_a);
            if (j.b == before.id) now.anchor_b = v.apply(after.pose(), j.anchor_b);
            const ends = sim_mod.Sim.anchors(&g.doc, now);
            j.rest = @max(j.rest + v.distance(ends[0], ends[1]) - v.distance(points[0], points[1]), 0.02);
        }
    }
}

fn welds(g: *const Game, id: u32) bool {
    for (g.doc.welds.items) |w| if (w.a == id or w.b == id) return true;
    return false;
}

/// The one gear, rack or worm that meshes with the part.
fn onlyPartner(g: *const Game, p: Part) ?Part {
    var out: ?Part = null;
    for (g.doc.parts.items) |q| {
        if (q.id == p.id or !gear.toothed(q.kind) or gear.fit(p, q) != .ok) continue;
        if (out != null) return null;
        out = q;
    }
    return out;
}

/// Moves a part and the bearings that carry it, without turning it.
fn slide(g: *Game, id: u32, by: v.Vec3) void {
    const p = g.doc.part(id) orelse return;
    p.position = v.add(p.position, by);
    p.version +%= 1;
    for (g.doc.joints.items) |*j| {
        if (j.b != id or model.jointInfo(j.kind).two_points) continue;
        if (g.doc.part(j.a)) |base| {
            j.anchor_a = v.add(j.anchor_a, v.rotate(v.conj(base.rotation), by));
        } else j.anchor_a = v.add(j.anchor_a, by);
    }
}

/// Puts the changed part in place of the old one; welded and jointed parts follow their faces.
fn reshape(g: *Game, before: Part, made: Part) !bool {
    var after = made;
    if (std.meta.eql(before.size, after.size) and before.module == after.module) return false;
    const shift = v.rotate(v.conj(before.rotation), v.sub(after.position, before.position));
    if (recut(before, &after, shift)) |why| {
        g.say("{s}", .{why});
        return false;
    }
    const holds = catalog.fuelCapacity(before.kind, before.size);
    if (holds > 0) after.fuel = before.fuel / holds * catalog.fuelCapacity(after.kind, after.size);
    after.version +%= 1;
    gear.refresh(&after);
    // a meshed gear stays meshed if nothing but its bearing holds it
    var keep: ?Part = null;
    if (gear.toothed(before.kind) and !welds(g, before.id)) keep = onlyPartner(g, before);
    try follow(g, before, after, shift);
    g.doc.part(before.id).?.* = after;
    if (keep) |q| if (gear.seated(after, q)) |at| {
        if (v.distance(at.position, after.position) < 0.5) slide(g, after.id, v.sub(at.position, after.position));
    };
    try g.sync();
    g.wakeAll();
    g.say("{d:.2} x {d:.2} x {d:.2} m", .{ after.size[0], after.size[1], after.size[2] });
    return true;
}

fn replace(g: *Game, after: Part) !void {
    var made = after;
    made.version +%= 1;
    gear.refresh(&made);
    g.doc.part(made.id).?.* = made;
    try g.sync();
    g.wakeAll();
}

/// Turns a gear into another type, keeping its tooth size.
fn setType(g: *Game, to: Type) !void {
    const before = selected(g) orelse return;
    const from = typeOf(before) orelse return;
    if (from == to) return;
    try g.remember();
    var p = before;
    const n: u32 = if (from == .worm or from == .rack) 20 else gear.teeth(before);
    p.module = gear.module(before);
    p.kind = switch (to) {
        .rack => .rack,
        .worm => .worm,
        else => .gear,
    };
    p.gear = switch (to) {
        .bevel => .bevel,
        .ring => .ring,
        else => .spur,
    };
    if (to == .helical) p.angle = if (before.angle == 0) 20 else before.angle;
    if (to == .spur or to == .bevel) p.angle = 0;
    p.starts = 1;
    const width: f32 = if (from == .rack) before.size[2] else if (from == .worm) 0.05 else before.size[1];
    const wheel_turn = catalog.info(.gear).rotation;
    switch (to) {
        .rack => {
            p.size = .{ 0, 0.05, width };
            p.size = gear.sized(p, n);
            // teeth up, its length across what was the gear's axis
            var side = gear.axis(before);
            side[1] = 0;
            const flat = v.length(side) > 0.3;
            p.rotation = if (flat) v.yaw(std.math.atan2(side[0], side[2])) else v.identity;
        },
        .worm => {
            p.size = .{ 6 * p.module, 0.2, 6 * p.module };
        },
        else => {
            p.size = .{ 0, width, 0 };
            // a ring has to hold a pinion
            p.size = gear.sized(p, if (to == .ring) @max(2 * n, 40) else if (from == .ring) @max(n / 2, gear.min_teeth) else n);
        },
    }
    if (from == .rack) p.rotation = wheel_turn;
    try replace(g, p);
    g.say("{s}", .{type_names[@backingInt(to)]});
}

/// Moves the selected gear into mesh with the nearest one that can take it.
fn seat(g: *Game) !void {
    const p = selected(g) orelse return;
    var best: ?Part = null;
    var near: f32 = 2;
    for (g.doc.parts.items) |q| {
        if (q.id == p.id or !gear.toothed(q.kind)) continue;
        const at = gear.seated(p, q) orelse continue;
        const far = v.distance(at.position, p.position);
        if (far < near) {
            near = far;
            best = at;
        }
    }
    const at = best orelse return g.say("No gear near that it fits", .{});
    try g.remember();
    var made = at;
    // what holds it comes along
    const by = v.sub(made.position, p.position);
    made.position = p.position;
    gear.refresh(&made);
    made.version +%= 1;
    g.doc.part(p.id).?.* = made;
    slide(g, p.id, by);
    try g.sync();
    g.wakeAll();
    g.say("Meshed", .{});
}

fn flip(g: *Game) !void {
    var p = selected(g) orelse return;
    try g.remember();
    p.rotation = v.unit(v.mul(p.rotation, v.axisAngle(.{ 1, 0, 0 }, std.math.pi)));
    try replace(g, p);
    g.say("Flipped", .{});
}

// --- changing a joint ---

fn setJoint(g: *Game, made: model.Joint) !bool {
    const j = g.doc.joint(made.id) orelse return false;
    if (std.meta.eql(j.*, made)) return false;
    j.* = made;
    tools.spread(g, made);
    // made anew with the new values
    for (g.sim.joint_states.items) |*c| if (c.id == made.id and g.sim.world.isJointValid(c.handle)) g.sim.world.destroyJoint(c.handle);
    try g.sync();
    g.wakeAll();
    return true;
}

/// A quarter more or less, to two figures.
fn geometric(value: f32, way: f32, low: f32, high: f32) f32 {
    const next = @max(value, low) * if (way > 0) @as(f32, 1.25) else 0.8;
    const figure = std.math.pow(f32, 10, @floor(std.math.log10(next)) - 1);
    return std.math.clamp(@round(next / figure) * figure, low, high);
}

fn stepJoint(g: *Game, param: Param, way: f32) !void {
    var j = chosen(g) orelse return;
    const degrees = std.math.degreesToRadians(1.0);
    switch (param) {
        .force => j.force = geometric(j.force, way, 10, 50000),
        .friction => j.force = std.math.clamp(j.force + 5 * way, 0, 500),
        .speed => j.speed = geometric(j.speed, way, 0.05, 60),
        .stiffness => j.stiffness = geometric(j.stiffness, way, 100, 200000),
        .damping => j.damping = geometric(j.damping, way, 10, 20000),
        .rest => j.rest = std.math.clamp(v.round(j.rest + 0.02 * way, 0.01), 0.02, 20),
        .ratio => j.ratio = if (way > 0) @min(j.ratio * 2, 8) else @max(j.ratio / 2, 0.125),
        .tension => {
            const b = belt.of(&g.doc, j.id) orelse return;
            var at: usize = 0;
            for (belt.tensions, 0..) |t, i| {
                if (t <= b.tension()) at = i;
            }
            j.force = belt.tensions[if (way > 0) @min(at + 1, belt.tensions.len - 1) else at -| 1];
        },
        .travel => switch (j.kind) {
            .slider, .piston, .strut => j.travel = std.math.clamp(v.round(j.travel + 0.1 * way, 0.05), 0.05, 6),
            .steer => j.travel = std.math.clamp(j.travel + 5 * degrees * way, 5 * degrees, 60 * degrees),
            .servo => j.travel = std.math.clamp(j.travel + 15 * degrees * way, 15 * degrees, std.math.pi),
            // 0 swings freely
            .hinge => j.travel = std.math.clamp(j.travel + 15 * degrees * way, 0, 165 * degrees),
            else => return,
        },
        else => return,
    }
    if (std.meta.eql(j, chosen(g).?)) return;
    try g.remember();
    _ = try setJoint(g, j);
}

/// Which way up a local axis of the part points: 1, -1, or 0 for level.
fn upward(p: Part, axis: usize) f32 {
    var local: v.Vec3 = .{ 0, 0, 0 };
    local[axis] = 1;
    const y = v.rotate(p.rotation, local)[1];
    return if (@abs(y) > 0.7) std.math.sign(y) else 0;
}

/// One press of - or + in the panel.
pub fn step(g: *Game, param: Param, way: i8) !void {
    const by: f32 = @floatFromInt(way);
    var p = selected(g) orelse return stepJoint(g, param, by);
    const before = p;
    switch (param) {
        .x, .y, .z, .radius => {
            const axis: usize = switch (param) {
                .y => 1,
                .z => 2,
                else => 0,
            };
            const value = if (param == .radius) p.size[0] / 2 else p.size[axis];
            const size = v.round(value + by * pressStep(g, value + 0.001), if (g.snapping.grid > 0) pressStep(g, value) else 0.001);
            try g.remember();
            // what stands keeps its foot where it is
            const done = try setSize(g, p.id, axis, if (param == .radius) 0 else upward(p, axis), if (param == .radius) 2 * size else size);
            if (!done) g.gpa.free(g.undos.pop().?);
            return;
        },
        .size => {
            const full = catalog.info(p.kind).size;
            const scale = std.math.clamp(@round(p.size[0] / full[0] * 10 + by) / 10, 0.5, 2.5);
            p.size = v.scale(full, scale);
            const axis: usize = 1;
            p.position = v.add(p.position, v.rotate(p.rotation, .{ 0, upward(p, axis) * (p.size[1] - before.size[1]) / 2, 0 }));
        },
        .teeth => {
            const fewest: f32 = if (gear.isRing(p)) 16 else gear.min_teeth;
            const n = std.math.clamp(@as(f32, @floatFromInt(gear.teeth(p))) + by, fewest, gear.max_teeth);
            p.size = gear.sized(p, @intFromFloat(n));
        },
        .module => {
            var at: usize = 0;
            for (gear.modules, 0..) |m, i| {
                if (m <= gear.module(p) + 1e-4) at = i;
            }
            const n = gear.teeth(p);
            p.module = gear.modules[if (way > 0) @min(at + 1, gear.modules.len - 1) else at -| 1];
            if (p.kind == .worm) {
                p.size = .{ 6 * p.module, p.size[1], 6 * p.module };
            } else p.size = gear.sized(p, n);
        },
        .helix => {
            const angle = std.math.clamp(@as(i32, p.angle) + 5 * @as(i32, way), -gear.max_helix, gear.max_helix);
            p.angle = @intCast(angle);
        },
        .starts => p.starts = @intCast(std.math.clamp(@as(i32, p.starts) + way, 1, 4)),
        else => return,
    }
    if (std.meta.eql(before, p)) return;
    try g.remember();
    // these change the teeth but not the box
    if (param == .helix or param == .starts) return replace(g, p);
    if (!try reshape(g, before, p)) g.gpa.free(g.undos.pop().?);
}

// --- the panel ---

const type_names = [_][]const u8{ "Spur", "Helical", "Bevel", "Ring", "Rack", "Worm" };

const Row = struct { param: Param, label: []const u8, text: [20]u8 = undefined, len: usize = 0 };

const Rows = struct {
    all: [8]Row = undefined,
    len: usize = 0,

    fn add(r: *Rows, param: Param, label: []const u8, comptime format: []const u8, arguments: anytype) void {
        var row: Row = .{ .param = param, .label = label };
        row.len = if (std.fmt.bufPrint(&row.text, format, arguments)) |written| written.len else |_| 0;
        r.all[r.len] = row;
        r.len += 1;
    }
};

fn rows(g: *Game) Rows {
    var out: Rows = .{};
    const centimetres = struct {
        fn add(r: *Rows, param: Param, label: []const u8, metres: f32) void {
            if (metres < 0.03) r.add(param, label, "{d:.0} mm", .{metres * 1000}) else r.add(param, label, "{d:.1} cm", .{metres * 100});
        }
    }.add;
    if (selected(g)) |p| {
        const form = catalog.info(p.kind).form;
        if (gear.toothed(p.kind)) {
            out.add(if (p.kind == .worm) .starts else .teeth, if (p.kind == .worm) "Threads" else "Teeth", "{d}", .{gear.teeth(p)});
            out.add(.module, "Tooth size", "{d:.0} mm", .{gear.module(p) * 1000});
            if (p.kind == .worm) {
                centimetres(&out, .radius, "Radius", p.size[0] / 2);
                centimetres(&out, .y, "Length", p.size[1]);
            } else if (p.kind == .rack) {
                centimetres(&out, .y, "Height", p.size[1]);
                centimetres(&out, .z, "Width", p.size[2]);
            } else centimetres(&out, .y, "Width", p.size[1]);
            if (p.kind != .worm and p.gear != .bevel) out.add(.helix, "Helix", "{d} deg", .{p.angle});
        } else if (form == .box) {
            centimetres(&out, .x, "Length", p.size[0]);
            centimetres(&out, .y, if (p.kind == .sheet) "Thickness" else "Height", p.size[1]);
            centimetres(&out, .z, "Depth", p.size[2]);
        } else {
            centimetres(&out, .radius, "Radius", p.size[0] / 2);
            const wide = p.kind == .wheel or p.kind == .small_wheel or p.kind == .pulley;
            if (form == .cylinder) centimetres(&out, .y, if (wide) "Width" else "Length", p.size[1]);
        }
        if (p.kind == .engine) out.add(.size, "Engine size", "{d:.0}%", .{100 * p.size[0] / catalog.info(p.kind).size[0]});
    } else if (chosen(g)) |j| {
        const deg = std.math.radiansToDegrees(j.travel);
        switch (j.kind) {
            .motor => {
                out.add(.force, "Torque", "{d:.0} Nm", .{j.force});
                out.add(.speed, "Speed", "{d:.1} rad/s", .{j.speed});
            },
            .piston => {
                out.add(.force, "Force", "{d:.0} N", .{j.force});
                out.add(.speed, "Speed", "{d:.2} m/s", .{j.speed});
                out.add(.travel, "Travel", "{d:.0} cm", .{j.travel * 100});
            },
            .servo, .steer => {
                out.add(.force, "Strength", "{d:.0} Nm", .{j.force});
                out.add(.speed, "Speed", "{d:.2} rad/s", .{j.speed});
                out.add(.travel, "Range", "{d:.0} deg", .{deg});
            },
            .hinge => {
                if (j.travel > 0) out.add(.travel, "Limit", "{d:.0} deg", .{deg}) else out.add(.travel, "Limit", "free", .{});
                out.add(.friction, "Friction", "{d:.0} Nm", .{j.force});
            },
            .slider => out.add(.travel, "Travel", "{d:.0} cm", .{j.travel * 100}),
            .spring, .strut => {
                out.add(.stiffness, "Stiffness", "{d:.0} N/m", .{j.stiffness});
                out.add(.damping, "Damping", "{d:.0}", .{j.damping});
                if (j.kind == .strut) out.add(.travel, "Travel", "{d:.0} cm", .{j.travel * 100}) else out.add(.rest, "Rest length", "{d:.0} cm", .{j.rest * 100});
            },
            .link, .rope => out.add(.rest, "Length", "{d:.0} cm", .{j.rest * 100}),
            .shaft => out.add(.ratio, "Ratio", "{d}", .{j.ratio}),
            .belt => if (belt.of(&g.doc, j.id)) |b| {
                out.add(.tension, "Pull", "{d:.0} N", .{b.tension()});
                if (b.legacy() or b.engine(&g.doc) != null) out.add(.ratio, "Ratio", "{d}", .{j.ratio});
            },
            .ball, .fixed, .wire, .hose => {},
        }
    }
    return out;
}

const Layout = struct {
    buttons: [max_buttons]Button = undefined,
    len: usize = 0,
    rows: Rows = .{},
    /// Where the first row starts.
    top: f32 = 128,
    height: f32 = 0,

    fn add(l: *Layout, x: f32, y: f32, w: f32, h: f32, label: []const u8, action: Action) void {
        l.buttons[l.len] = .{ .rect = .{ .x = x, .y = y, .w = w, .h = h }, .label = label, .action = action };
        l.len += 1;
    }
};

fn layout(g: *Game) Layout {
    var l: Layout = .{ .rows = rows(g) };
    const p = selected(g);
    const toothed = if (p) |x| gear.toothed(x.kind) else false;
    if (toothed) {
        for (type_names, 0..) |label, i| {
            const column: f32 = @floatFromInt(i % 3);
            const line: f32 = @floatFromInt(i / 3);
            l.add(24 + column * 172, l.top + line * (chip_height + 8), 168, chip_height, label, .{ .type = @fromBackingInt(@intCast(i)) });
        }
        l.top += 2 * (chip_height + 8) + 8;
    }
    var y = l.top;
    for (l.rows.all[0..l.rows.len]) |row| {
        l.add(230, y + 4, 72, row_height - 10, "-", .{ .step = .{ .param = row.param, .way = -1 } });
        l.add(464, y + 4, 72, row_height - 10, "+", .{ .step = .{ .param = row.param, .way = 1 } });
        y += row_height;
    }
    y += 8;
    if (toothed) {
        l.add(24, y, 168, chip_height, "Mesh", .mesh);
        l.add(196, y, 168, chip_height, "Flip", .flip);
    }
    l.add(368, y, 168, chip_height, "Done", .done);
    l.height = y + chip_height + 60;
    return l;
}

fn geometry(g: *const Game, height: f32) ui.Geometry {
    return panels.apply(g, .shape, .{ .pose = g.state.gizmo.pose, .width = panel_width, .height = height, .unit = panel_unit });
}

fn shown(g: *const Game) bool {
    return active(g) and (g.panels.spots.get(.shape).pose != null or (!g.menu.open and !g.browser.open));
}

pub fn panelGeometry(g: *Game) ?ui.Geometry {
    return if (shown(g)) geometry(g, layout(g).height) else null;
}

/// Distance to the panel along a ray; remembers the pixel.
pub fn ray(g: *Game, origin: v.Vec3, direction: v.Vec3) ?f32 {
    g.state.gizmo.hover = null;
    if (!shown(g) or g.state.gizmo.drag != null) return null;
    const hit = geometry(g, layout(g).height).hit(origin, direction) orelse return null;
    g.state.gizmo.hover = hit.at;
    return hit.distance;
}

fn under(g: *Game, l: *const Layout) ?Button {
    const at = g.state.gizmo.hover orelse return null;
    for (l.buttons[0..l.len]) |b| if (b.rect.has(at)) return b;
    return null;
}

pub fn hovered(g: *Game) ?ui.Rect {
    if (g.state.gizmo.hover == null) return null;
    const l = layout(g);
    return (under(g, &l) orelse return null).rect;
}

/// The world point of the middle of a button.
pub fn point(g: *Game, action: Action) ?v.Vec3 {
    const l = layout(g);
    for (l.buttons[0..l.len]) |b| {
        if (std.meta.eql(b.action, action)) return geometry(g, l.height).world(b.rect.centre(), 0);
    }
    return null;
}

pub fn press(g: *Game) !void {
    const l = layout(g);
    const button = under(g, &l) orelse return;
    g.pressed = g.time;
    g.pulse(input.right, 0.3, 0.015);
    switch (button.action) {
        .step => |s| try step(g, s.param, s.way),
        .type => |t| try setType(g, t),
        .mesh => try seat(g),
        .flip => try flip(g),
        .done => g.state.gizmo = .{},
    }
}

/// How a gear stands with its neighbours, in a line.
pub fn meshNote(g: *const Game, p: Part, buffer: []u8) []const u8 {
    var count: u32 = 0;
    var why: []const u8 = "Meshes with nothing";
    for (g.doc.parts.items) |q| {
        if (q.id == p.id or !gear.toothed(q.kind)) continue;
        if (q.kind == .rack or p.kind == .rack) {
            const pinion, const bar = if (p.kind == .rack) .{ q, p } else .{ p, q };
            if (pinion.kind != .gear) continue;
            const radial = sim_mod.Sim.rim(pinion, bar) orelse continue;
            if (gear.suitsRack(pinion, bar, radial)) count += 1 else why = "Rack: tooth size, helix or face wrong";
            continue;
        }
        switch (gear.fit(p, q)) {
            .ok => count += 1,
            .wrong => |reason| why = reason,
            .apart => {},
        }
    }
    if (count == 0) return why;
    return std.fmt.bufPrint(buffer, "Meshes with {d}", .{count}) catch why;
}

pub fn render(g: *Game, c: *ui.Canvas) void {
    if (!shown(g)) return;
    const l = layout(g);
    const surface = geometry(g, l.height);
    surface.begin(c);
    panels.layer(g, .shape, c);
    ui.background(c, panel_width, l.height);
    c.icon(.{ 44, 46 }, 40, .fabricator, ui.accent);
    var note: [64]u8 = undefined;
    const p = selected(g);
    const title = if (p) |x| catalog.info(x.kind).name else if (chosen(g)) |j| model.jointInfo(j.kind).name else return;
    c.text(.{ .at = .{ 76, 46 }, .size = 36, .color = ui.ink, .string = title, .bold = true, .width = 280 });
    if (p) |x| {
        c.print(.{ .at = .{ panel_width - ui.margin, 46 }, .size = 32, .color = ui.muted, .string = "", .anchor = .right, .width = 230 }, "{d:.1} kg  ${d:.0}", .{ x.mass(), x.price() });
        const line: []const u8 = if (gear.toothed(x.kind))
            meshNote(g, x, &note)
        else if (x.kind == .engine)
            std.fmt.bufPrint(&note, "{d:.0} Nm", .{220 * catalog.power(x.kind, x.size)}) catch ""
        else if (x.plane_count > 0 or x.hole_count > 0)
            "Cut or drilled: some sizes are fixed"
        else
            "Drag a handle, or step here";
        c.text(.{ .at = .{ 28, 96 }, .size = 32, .color = ui.muted, .string = line, .width = panel_width - 56 });
    } else c.text(.{ .at = .{ 28, 96 }, .size = 32, .color = ui.muted, .string = if (l.rows.len == 0) "Nothing to set here" else "Set it here or drag a handle", .width = panel_width - 56 });
    var y = l.top;
    for (l.rows.all[0..l.rows.len]) |*row| {
        c.text(.{ .at = .{ 28, y + row_height / 2 }, .size = 32, .color = ui.ink, .string = row.label, .width = 190 });
        c.text(.{ .at = .{ 383, y + row_height / 2 }, .size = 34, .color = ui.ink, .string = row.text[0..row.len], .bold = true, .anchor = .center, .width = 164 });
        y += row_height;
    }
    const over = under(g, &l);
    const down = ui.pressing(g);
    const current: ?Type = if (p) |x| typeOf(x) else null;
    for (l.buttons[0..l.len]) |b| {
        const hover = over != null and std.meta.eql(over.?.action, b.action);
        ui.labelled(c, b.rect, b.label, 32, .{ .selected = b.action == .type and current == b.action.type, .hover = hover, .down = down });
    }
    c.text(.{ .at = .{ panel_width / 2, l.height - 30 }, .size = 32, .color = ui.muted, .string = "Trigger another part to shape it", .anchor = .center });
    readout(g, c);
}

/// The figure of the handle held or pointed at, beside it.
fn readout(g: *Game, c: *ui.Canvas) void {
    const s = g.state.gizmo;
    const handle = if (s.drag) |d| d.handle else s.hot orelse return;
    var buffer: [6]Handle = undefined;
    const at = for (handles(g, &buffer)) |now| {
        if (now.same(handle)) break now.at;
    } else return;
    var text: [64]u8 = undefined;
    const line = describe(g, handle, &text);
    const board: ui.Geometry = .{ .pose = menu.facing(v.add(at, .{ 0, 0.08, 0 }), g.head.position), .width = 800, .height = 72, .unit = panel_unit };
    board.begin(c);
    c.onTop();
    c.text(.{ .at = .{ 400, 36 }, .size = 36, .color = ui.ink, .string = line, .anchor = .center, .bold = true, .width = 750, .backdrop = ui.glass });
}

/// What a handle shows: the dimension, how far the drag took it, and the part's mass and price.
pub fn describe(g: *Game, handle: Handle, buffer: []u8) []const u8 {
    const drag = g.state.gizmo.drag;
    if (selected(g)) |p| {
        const half: f32 = if (handle.kind == .radial) 0.5 else 1;
        const value = p.size[handle.axis] * half;
        const delta = if (drag) |d| (p.size[handle.axis] - d.value) * half else 0;
        const label = if (handle.kind == .radial) "R" else ([_][]const u8{ "L", "H", "D" })[handle.axis];
        const axis = if (round(p) and handle.axis == 1) "L" else label;
        if (gear.toothed(p.kind) and (handle.kind == .radial or (p.kind == .rack and handle.axis == 0)))
            return std.fmt.bufPrint(buffer, "{d} teeth  {s} {d:.1} cm  {d:.1} kg", .{ gear.teeth(p), axis, value * 100, p.mass() }) catch "?";
        const sign: []const u8 = if (delta < 0) "" else "+";
        return std.fmt.bufPrint(buffer, "{s} {d:.1} cm ({s}{d:.1})  {d:.1} kg  ${d:.0}", .{ axis, value * 100, sign, delta * 100, p.mass(), p.price() }) catch "?";
    }
    const j = chosen(g) orelse return "";
    const length = if (handle.kind == .length) j.rest else j.travel;
    return std.fmt.bufPrint(buffer, "{s} {d:.0} cm", .{ if (handle.kind == .length) "Length" else "Travel", length * 100 }) catch "?";
}

/// The outline of what is shaped and its handles.
pub fn draw(g: *Game) void {
    if (!active(g)) return;
    const view = &g.view;
    const s = g.state.gizmo;
    if (selected(g)) |p| {
        const half = p.half();
        const edge = draw_mod.glow(.{ 1, 0.65, 0.1 }, 1.5);
        for (0..3) |k| for (0..4) |i| {
            var from: v.Vec3 = undefined;
            from[k] = -half[k];
            from[(k + 1) % 3] = half[(k + 1) % 3] * @as(f32, if (i & 1 == 0) -1 else 1);
            from[(k + 2) % 3] = half[(k + 2) % 3] * @as(f32, if (i & 2 == 0) -1 else 1);
            var to = from;
            to[k] = half[k];
            view.bar(mesh.cylinder, v.apply(p.pose(), from), v.apply(p.pose(), to), 0.0025, edge);
        };
    }
    var buffer: [6]Handle = undefined;
    for (handles(g, &buffer)) |handle| {
        const hot = if (s.drag) |d| handle.same(d.handle) else if (s.hot) |other| handle.same(other) else false;
        const colors = [3][3]f32{ .{ 0.95, 0.12, 0.08 }, .{ 0.15, 0.85, 0.2 }, .{ 0.1, 0.35, 1 } };
        const color: [3]f32 = if (handle.kind == .travel or handle.kind == .length) .{ 1, 0.8, 0.05 } else colors[handle.axis];
        const look = draw_mod.glow(color, if (hot) 3 else 0.9);
        const size: f32 = if (hot) 0.045 else 0.032;
        view.bar(mesh.cylinder, v.sub(handle.at, v.scale(handle.out, standoff)), handle.at, 0.006, look);
        view.at(mesh.cone, .{ .position = v.add(handle.at, v.scale(handle.out, size / 2)), .rotation = v.fromTo(.{ 0, 1, 0 }, handle.out) }, .{ size, size * 1.4, size }, look);
        view.at(mesh.sphere, .{ .position = handle.at }, @splat(size * 0.8), look);
    }
}
