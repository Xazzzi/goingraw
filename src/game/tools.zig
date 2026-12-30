//! What the tool hand's trigger does. A new mode: a Tool, its row in `tools`, a case in `press`, a tool of the ring.
const std = @import("std");
const v = @import("vec.zig");
const terrain = @import("../terrain.zig");
const catalog = @import("catalog.zig");
const model = @import("model.zig");
const snap = @import("snap.zig");
const sim_mod = @import("sim.zig");
const seat = @import("seat.zig");
const drive_mod = @import("drive.zig");
const prefabs = @import("prefabs.zig");
const building = @import("building.zig");
const ring = @import("ring.zig");
const blueprint = @import("blueprint.zig");
const solid = @import("solid.zig");
const shop = @import("shop.zig");
const axle = @import("axle.zig");
const cut = @import("cut.zig");
const spray = @import("spray.zig");
const mirror = @import("mirror.zig");
const marks = @import("marks.zig");
const picker = @import("picker.zig");
const tutorial = @import("tutorial.zig");
const belt = @import("belt.zig");
const logic = @import("logic.zig");
const gizmo = @import("gizmo.zig");
const hud = @import("hud.zig");
const input = @import("../input.zig");
const game_mod = @import("game.zig");
const Game = game_mod.Game;
const HandState = game_mod.HandState;

pub const Tool = enum { grab, spawn, shape, weld, joint, delete, pin, paint, copy, tune, bind, build, capture, cut, drill, spray, decal, peel, mirror, pencil, tape, protractor, scan, bolt, big_bolt, rivet, screw, nail, hammer, bevel };

pub const tools = std.enums.directEnumArray(Tool, struct { name: []const u8, hint: []const u8 }, 0, .{
    .grab = .{ .name = "Grab/Use", .hint = "Grip moves, trigger runs" },
    .spawn = .{ .name = "Spawn", .hint = "Trigger places, drag long" },
    .shape = .{ .name = "Shape", .hint = "Pick, then drag handles" },
    .weld = .{ .name = "Weld", .hint = "Tack or drag a seam" },
    .joint = .{ .name = "Join", .hint = "Pick base, then mover" },
    .delete = .{ .name = "Pry", .hint = "Hold on a part or joint" },
    .pin = .{ .name = "Pin", .hint = "Anchor to the world" },
    .paint = .{ .name = "Fill", .hint = "Coats a whole part" },
    .copy = .{ .name = "Copy", .hint = "Hold trigger and place" },
    .tune = .{ .name = "Tune", .hint = "Cycle joint strength" },
    .bind = .{ .name = "Bind", .hint = "Pick a motor's control" },
    .build = .{ .name = "Walls", .hint = "Drag walls, click cuts" },
    .capture = .{ .name = "Blueprint", .hint = "Trigger saves a build" },
    .cut = .{ .name = "Cut, grind", .hint = "Run, then glide the disc" },
    .drill = .{ .name = "Drill", .hint = "Hold the bit to the part" },
    .spray = .{ .name = "Spray", .hint = "Hold trigger to paint" },
    .decal = .{ .name = "Decal", .hint = "Trigger sticks it on" },
    .peel = .{ .name = "Peel", .hint = "Trigger peels a decal" },
    .mirror = .{ .name = "Mirror", .hint = "Pick the base part" },
    .pencil = .{ .name = "Pencil", .hint = "Mark, or rub a mark out" },
    .tape = .{ .name = "Tape", .hint = "Pick two points" },
    .protractor = .{ .name = "Angle tool", .hint = "End, corner, other end" },
    .scan = .{ .name = "Scanner", .hint = "Trigger: stress or heat" },
    .bolt = .{ .name = "Bolt", .hint = "Hold: tighten or take out" },
    .big_bolt = .{ .name = "Big bolt", .hint = "Hold and twist the wrist" },
    .rivet = .{ .name = "Rivet", .hint = "Trigger rivets, drill out" },
    .screw = .{ .name = "Screw", .hint = "Trigger drives or unscrews" },
    .nail = .{ .name = "Nail", .hint = "Trigger nails two parts" },
    .hammer = .{ .name = "Hammer", .hint = "Knocks pried nails back in" },
    .bevel = .{ .name = "Bevel", .hint = "Drag away from an edge" },
});

pub const Pick = struct { part: u32, point: v.Vec3, normal: v.Vec3 };
pub const Drag = struct { start: v.Vec3 };

pub const State = struct {
    kind: catalog.Kind = .beam,
    /// The spawn tool places this machine instead of a part.
    prefab: ?prefabs.Kind = null,
    /// The spawn tool stamps this blueprint instead.
    blueprint: ?u32 = null,
    /// Where its ghost is.
    stamp: ?v.Pose = null,
    /// Null takes the part's own material.
    material: ?catalog.Material = null,
    paint: u8 = 0,
    /// Whether the paint tool applies the paint, else the material.
    painting: bool = true,
    joint: model.JointKind = .wire,
    /// The sheet the spawn tool places when `kind` is a sheet.
    sheet: u8 = 0,
    spray: spray.State = .{},
    piece: building.Piece = .room,
    /// The storey walls, rooms and floors are drawn on; 0 follows the floor pointed at.
    level: u32 = 0,
    /// Whether a grip in build mode takes the whole building.
    whole: bool = false,
    /// Quarter turns and stands of the ghost.
    turn: u32 = 0,
    pick: ?Pick = null,
    /// The pulleys of the belt being strung, and which of them were turned over.
    pulleys: [belt.max_pulleys]belt.Pulley = undefined,
    pulley_count: usize = 0,
    flips: u16 = 0,
    ghost: ?model.Part = null,
    drag: ?Drag = null,
    gizmo: gizmo.State = .{},
    /// What the grinder or the drill would do.
    cut: ?shop.Cut = null,
    grind: ?shop.Grind = null,
    laying: ?@import("welds.zig").Laying = null,
    bevel: ?shop.Bevel = null,
    /// The width of the last bevel, offered for the next.
    bevel_width: f32 = 0.005,
    bore: ?shop.Bore = null,
    /// Index into shop.bits.
    bit: u8 = 2,
    measure: marks.Pending = .{},
    /// Size of the next bolt, big bolt, rivet and screw, see fasten.sizes.
    fastener: [5]u8 = .{ 3, 7, 2, 2, 1 },
    prying: ?@import("fasten.zig").Prying = null,
    /// Whether the next shaft gets universal joints.
    universal: bool = false,
    driving: ?@import("fasten.zig").Driving = null,

    pub fn busy(s: State) bool {
        return s.measure.count > 0 or s.pick != null or s.drag != null or s.pulley_count > 0 or (s.bevel != null and s.bevel.?.drag != null);
    }
    /// Forgets what is half done and keeps what was chosen.
    pub fn cancel(s: *State) void {
        s.pick = null;
        s.measure = .{};
        s.pulley_count = 0;
        s.flips = 0;
        s.drag = null;
        s.ghost = null;
        s.stamp = null;
        s.gizmo.drag = null;
        s.cut = null;
        s.laying = null;
        s.driving = null;
        s.prying = null;
        s.grind = null;
        s.bevel = null;
        s.bore = null;
        s.spray.cancel();
    }
};

pub fn select(g: *Game, tool: Tool) void {
    g.tool = tool;
    g.state.cancel();
    g.state.gizmo = .{};
    if (ring.of(tool, g.state.joint)) |k| {
        g.ring.last[@backingInt(k)] = .{ .tool = tool, .joint = g.state.joint };
    }
    const hint = if (tool == .joint and g.state.joint == .belt) "Pick pulleys, then the first" else tools[@backingInt(tool)].hint;
    g.say("{s}: {s}", .{ tools[@backingInt(tool)].name, hint });
}

pub fn update(g: *Game) !void {
    if (picker.update(g)) return;
    const pointer = &g.hands[1];
    if (pointer.triggerPressed() and pointer.aim.what == .menu) {
        if (g.card.hover != null) return tutorial.press(g);
        if (g.watch.hover != null) return hud.press(g);
        if (g.palette.hover != null) return g.palette.press(g);
        if (g.state.gizmo.hover != null) return gizmo.press(g);
        return if (g.browser.open) g.browser.press(g) else g.menu.press(g);
    }
    if (g.seated != null) {
        if (g.machine.wired.contains(.triggers) or !g.machine.stick_drives) return;
        for (&g.hands) |*hand| if (hand.triggerPressed() and hand.aim.what == .part) {
            if (g.flip(hand.aim.part)) return;
        };
        return;
    }
    const h = &g.hands[input.right];
    if (g.tool == .spawn) try spawn(g, h);
    if (g.tool == .shape) return gizmo.update(g, h);
    if (g.tool == .weld) return @import("welds.zig").weld(g, input.right);
    if (g.tool == .build) return building.update(g, h);
    if (g.tool == .cut) return cut.grinder(g, h, g.dt);
    if (g.tool == .drill) return cut.drill(g, h, g.dt);
    if (g.tool == .bevel) return shop.beveller(g, h);
    if (g.tool == .spray) return spray.spray(g, h);
    if (g.tool == .decal) return spray.decal(g, h);
    if (g.tool == .peel) return spray.peel(g, h);
    if (g.tool == .scan) return @import("scanner.zig").update(g);
    if (g.tool == .bolt or g.tool == .big_bolt or g.tool == .rivet or g.tool == .screw or g.tool == .nail) return @import("fasten.zig").use(g, h);
    if (g.tool == .delete) return @import("fasten.zig").pry(g, h);
    if (h.hold != null or !h.triggerPressed()) return;
    if (g.tool == .hammer) return @import("fasten.zig").knock(g, h);
    switch (g.tool) {
        .spawn, .shape => {},
        else => try press(g, h),
    }
}

fn press(g: *Game, h: *HandState) !void {
    var aim = h.aim;
    if (g.tool == .joint and g.state.joint == .belt) return pulley(g, aim);
    // a wire taps and joins another anywhere along it, as a pipe tees off
    if (g.tool == .joint and aim.what == .joint and (g.state.joint == .wire or g.state.joint == .hose)) if (g.doc.joint(aim.joint)) |j| if (j.kind == g.state.joint) {
        const points = @TypeOf(g.sim).anchors(&g.doc, j.*);
        aim = .{ .what = .part, .part = j.a, .point = @import("welds.zig").closest(points[0], points[1], aim.point), .normal = aim.normal };
    };
    if (aim.what == .joint) switch (g.tool) {
        .tune => return tune(g, aim.joint),
        .bind => return bind(g, aim.joint),
        .grab => return drive(g, aim.joint),
        else => {},
    };
    switch (g.tool) {
        .pencil => return marks.pencil(g),
        .tape => return marks.measure(g, 2),
        .protractor => return marks.measure(g, 3),
        else => {},
    }
    if (g.tool == .mirror) return mirror.pick(g, if (aim.what == .part) aim.part else 0);
    const id: u32 = switch (aim.what) {
        .part => aim.part,
        .ground => 0,
        else => return,
    };
    switch (g.tool) {
        .grab => if (id != 0) {
            if (g.doc.part(id).?.kind == .seat) return seat.sit(g, id);
            if (g.flip(id)) return;
            try driveNear(g, id);
        },
        .bind => if (id != 0) {
            try g.remember();
            if (logic.cycle(g, id, .in)) return;
            g.gpa.free(g.undos.pop().?);
            for (g.doc.joints.items) |j| if ((j.a == id or j.b == id) and bindable(j.kind)) return bind(g, j.id);
            g.say("Nothing to bind here", .{});
        },
        .pin => if (id != 0) try pin(g, id),
        .paint => if (id != 0) try paint(g, id),
        .copy => if (id != 0) try copy(g, h, id),
        .tune => if (id != 0) {
            try g.remember();
            if (logic.cycle(g, id, .out)) return;
            g.gpa.free(g.undos.pop().?);
            const p = g.doc.part(id).?;
            const full = catalog.fuelCapacity(p.kind, p.size);
            if (full > 0) {
                try g.remember();
                p.fuel = full;
                return g.say("Refuelled: {d:.0} l", .{full});
            }
            for (g.doc.joints.items) |j| if (j.a == id or j.b == id) return tune(g, j.id);
            g.say("No joint on this part", .{});
        },
        .joint => try joint(g, .{ .part = id, .point = aim.point, .normal = aim.normal }),
        .capture => if (id != 0) try blueprint.capture(g, id),
        .weld, .spawn, .shape, .build, .cut, .drill, .spray, .decal, .peel, .mirror, .pencil, .tape, .protractor, .scan, .bolt, .big_bolt, .rivet, .screw, .nail, .hammer, .bevel, .delete => {},
    }
}

fn pin(g: *Game, id: u32) !void {
    try g.remember();
    const index = g.doc.index(id).?;
    const assembly = g.sim.assemblyOf(index).*;
    const anchor = !assembly.anchored;
    if (anchor) {
        g.doc.parts.items[index].pinned = true;
    } else for (g.sim.order.items[assembly.first..][0..assembly.count]) |i| {
        g.doc.parts.items[i].pinned = false;
    }
    try g.sync();
    g.wakeAll();
    g.say("{s}", .{if (anchor) "Anchored" else "Released"});
}

fn paint(g: *Game, id: u32) !void {
    try g.remember();
    g.sound(.{ .kind = .spraying, .position = g.hands[1].aim.point });
    const p = g.doc.part(id).?;
    if (g.state.painting) {
        // a drawn wall or floor takes the paint as a whole
        const picked = p.*;
        for (g.doc.parts.items) |*other| {
            if (!building.sameUnit(picked, other.*) or (other.kind != picked.kind and other.kind != .wall)) continue;
            other.paint = g.state.paint;
            // a full coat covers what was sprayed; decals stay on top
            g.doc.layers.strip(g.gpa, other.id);
        }
        return;
    }
    p.material = g.state.material orelse catalog.info(p.kind).material;
    p.version += 1;
    try g.sync();
    g.say("{s}: {d:.1} kg", .{ catalog.material(p.material).name, p.mass() });
}

fn joint(g: *Game, pick: Pick) !void {
    const info = model.jointInfo(g.state.joint);
    const first = g.state.pick orelse {
        g.state.pick = pick;
        return g.say("Now the moving part", .{});
    };
    g.state.pick = null;
    var a = first;
    var b = pick;
    // the world is always the base
    if (b.part == 0) std.mem.swap(Pick, &a, &b);
    if (b.part == 0 or a.part == b.part) return g.say("Pick two different parts", .{});
    if (info.link and a.part == 0) return g.say("Join two parts", .{});
    if (!info.link and a.part != 0 and g.sim.bodyOf(&g.doc, a.part) == g.sim.bodyOf(&g.doc, b.part))
        return g.say("Welded together: grind it off first", .{});
    // only a rod, rope, belt, wire or pipe reaches across a gap
    if (!info.two_points and !touching(g, a.part, b.part)) return g.say("They do not touch", .{});
    if (g.state.joint == .shaft) {
        const p = g.doc.part(a.part) orelse return g.say("Shafts go from part to part", .{});
        const q = g.doc.part(b.part).?;
        const from = axle.output(p.*, q.position) orelse return g.say("Pick a motor's output or an axle", .{});
        const to = axle.output(q.*, from.point) orelse return g.say("Pick a motor's output or an axle", .{});
        const bend = axle.bend(from, to);
        if (bend > universal_bend) return g.say("Too sharp an angle for a shaft", .{});
        if (bend > shaft_play and !g.state.universal) return g.say("Not in line: use a universal shaft", .{});
        a.point = from.point;
        b.point = to.point;
    }
    try g.remember();
    if (!info.two_points) shop.seatAxle(g, a, &b);
    const made = try connect(g, g.state.joint, a, b);
    if (g.state.joint == .shaft) g.doc.joint(made).?.wrap = @intFromBool(g.state.universal);
    try g.sync();
    g.wakeAll();
    g.say("{s} added", .{info.name});
    g.pulse(input.right, 0.6, 0.04);
    g.sound(.{ .kind = .nail, .position = b.point });
    if (model.transmits(g.state.joint) and g.sim.bearingOf(g.sim.bodyOf(&g.doc, a.part)) == null and g.sim.bearingOf(g.sim.bodyOf(&g.doc, b.part)) == null)
        g.say("Needs a part on a bearing", .{});
}

fn touching(g: *Game, a: u32, b: u32) bool {
    const mover = g.doc.part(b).?.*;
    if (a == 0) {
        const low = mover.position[1] - v.extents(mover.rotation, mover.half())[1];
        return low - terrain.height(mover.position[0], mover.position[2]) < touch;
    }
    return solid.touches(g.doc.part(a).?.*, mover, touch);
}
const touch = 0.004;
/// How far in radians a plain shaft may be out of line, and one with universal joints.
const shaft_play = 0.14;
const universal_bend = 0.8;

/// Picks the pulleys of a belt in order. The first again, or a trigger at nothing, closes it;
/// another one again turns it to the other side of the belt.
fn pulley(g: *Game, aim: game_mod.Aim) !void {
    const s = &g.state;
    const count = s.pulley_count;
    if (aim.what != .part) return if (count >= 2) string(g) else {};
    for (s.pulleys[0..count], 0..) |picked, i| {
        if (picked.part != aim.part) continue;
        if (i == 0) return if (count >= 2) string(g) else g.say("Pick another pulley", .{});
        s.flips ^= @as(u16, 1) << @intCast(i);
        return g.say("Other side of the belt", .{});
    }
    if (count == belt.max_pulleys) return g.say("Belt is full: pick the first", .{});
    const p = g.doc.part(aim.part).?.*;
    for (s.pulleys[0..count]) |picked| {
        const q = (g.doc.part(picked.part) orelse continue).*;
        if (belt.round(p) and belt.round(q) and @abs(v.dot(belt.axisOf(p, .{ 0, 1, 0 }), belt.axisOf(q, .{ 0, 1, 0 }))) < 0.9)
            return g.say("Pulleys must be parallel", .{});
        if (belt.round(p) and belt.round(q) and @abs(v.dot(v.sub(p.position, q.position), belt.axisOf(p, .{ 0, 1, 0 }))) > @max(@min(p.size[1], q.size[1]) / 2, 0.01))
            return g.say("Pulleys must be in one plane", .{});
    }
    s.pulleys[count] = .{ .part = aim.part, .point = aim.point, .normal = aim.normal };
    s.pulley_count += 1;
    g.pulse(input.right, 0.4, 0.02);
    g.sound(.{ .kind = .ratchet, .position = g.hands[1].aim.point });
    if (count == 0) return g.say("Now the next pulley", .{});
    g.say("{d} pulleys: next, or first to close", .{s.pulley_count});
}

fn string(g: *Game) !void {
    const s = &g.state;
    const picks = s.pulleys[0..s.pulley_count];
    defer {
        s.pulley_count = 0;
        s.flips = 0;
    }
    var bearing = false;
    for (picks) |p| {
        if (g.doc.part(p.part) == null) return g.say("A pulley is gone", .{});
        bearing = bearing or g.sim.bearingOf(g.sim.bodyOf(&g.doc, p.part)) != null;
    }
    try g.remember();
    _ = try belt.insert(&g.doc, g.gpa, belt.draft(&g.doc, picks, s.flips));
    try g.sync();
    g.wakeAll();
    g.pulse(input.right, 0.6, 0.04);
    g.sound(.{ .kind = .nail, .position = g.hands[1].aim.point });
    if (bearing) g.say("Belt on {d} pulleys", .{picks.len}) else g.say("Needs a part on a bearing", .{});
}

/// Adds a joint between two picked points; a.part may be 0, the world.
pub fn connect(g: *Game, kind: model.JointKind, a: Pick, b: Pick) !u32 {
    if (kind == .belt) {
        const picks = [_]belt.Pulley{ .{ .part = a.part, .point = a.point, .normal = a.normal }, .{ .part = b.part, .point = b.point, .normal = b.normal } };
        return belt.insert(&g.doc, g.gpa, belt.draft(&g.doc, &picks, 0));
    }
    const info = model.jointInfo(kind);
    const base: ?model.Part = if (g.doc.part(a.part)) |p| p.* else null;
    const mover = g.doc.part(b.part).?.*;
    var made: model.Joint = .{
        .kind = kind,
        .a = a.part,
        .b = b.part,
        .anchor_a = a.point,
        .anchor_b = b.point,
        .speed = info.speed,
        .force = info.force,
        .travel = info.travel,
        .stiffness = info.stiffness,
        .damping = info.damping,
    };
    var axis = a.normal;
    if (info.two_points) {
        made.rest = v.distance(a.point, b.point);
        if (kind == .strut) made.travel = @min(info.travel, made.rest);
        if (kind == .spring or kind == .strut) {
            // stiff enough that four of them carry the heavier side with 5 cm of sag
            var mass: f32 = 0;
            for ([_]u32{ a.part, b.part }) |id| {
                if (id != 0 and !g.sim.anchoredPart(&g.doc, id)) mass = @max(mass, g.sim.world.mass(g.sim.bodyOf(&g.doc, id)));
            }
            made.stiffness = @max(mass * 9.81 / (4 * 0.05), 400);
            made.damping = @max(0.8 * @sqrt(made.stiffness * mass / 4), 30);
        }
    } else {
        // wheels, gears and rods turn about their own middle, unless a drilled hole was picked
        var point = a.point;
        const hole = shop.holePicked(g, b) orelse shop.holePicked(g, a);
        if (hole) |found| {
            point = found.point;
            axis = found.axis;
        } else for ([_]?model.Part{ mover, base }) |candidate| {
            const p = candidate orelse continue;
            if (catalog.info(p.kind).form != .cylinder) continue;
            point = p.position;
            if (kind != .slider and kind != .piston) axis = v.rotate(p.rotation, .{ 0, 1, 0 });
            break;
        }
        if (kind == .steer) {
            point = mover.position;
            axis = .{ 0, 1, 0 };
        }
        made.anchor_a = point;
        made.anchor_b = point;
    }
    if (base) |p| {
        made.anchor_a = v.unapply(p.pose(), made.anchor_a);
        axis = v.rotate(v.conj(p.rotation), axis);
    }
    made.axis = v.normalize(axis);
    made.anchor_b = v.unapply(mover.pose(), made.anchor_b);
    return g.doc.addJoint(g.gpa, made);
}

fn drive(g: *Game, id: u32) !void {
    const j = g.doc.joint(id) orelse return;
    if (!switchable(j.kind)) return g.say("{s}", .{model.jointInfo(j.kind).name});
    j.drive = switch (j.drive) {
        0 => 1,
        1 => -1,
        else => 0,
    };
    spread(g, j.*);
    g.wakeAll();
    g.say("{s} {s}", .{ model.jointInfo(j.kind).name, if (j.drive == 0) "stopped" else if (j.drive > 0) "forward" else "reverse" });
}

fn switchable(kind: model.JointKind) bool {
    return kind == .motor or kind == .piston or model.transmits(kind);
}

/// Switches all motors and engines of the machine the part belongs to.
fn driveNear(g: *Game, id: u32) !void {
    try g.group(id);
    var next: ?i8 = null;
    for (g.doc.joints.items) |*j| {
        if (!switchable(j.kind)) continue;
        const body = g.sim.bodyOf(&g.doc, j.b);
        const base = if (j.a == 0) body else g.sim.bodyOf(&g.doc, j.a);
        for (g.ids.items) |member| {
            const mine = g.sim.bodyOf(&g.doc, member);
            if (mine != body and mine != base) continue;
            if (next == null) next = if (j.drive == 0) 1 else if (j.drive == 1) -1 else 0;
            j.drive = next.?;
            break;
        }
    }
    const state = next orelse return;
    g.wakeAll();
    g.say("Motors {s}", .{if (state == 0) "stopped" else if (state > 0) "forward" else "reverse"});
}

/// Gives the other spans of a belt what was set on this one.
pub fn spread(g: *Game, from: model.Joint) void {
    if (from.kind != .belt) return;
    const b = belt.of(&g.doc, from.id) orelse return;
    for (b.spans[0..b.count]) |id| {
        const j = g.doc.joint(id) orelse continue;
        j.drive = from.drive;
        j.control = from.control;
        j.force = from.force;
        if (b.engine(&g.doc) != null) j.ratio = from.ratio;
    }
}

fn bindable(kind: model.JointKind) bool {
    return switchable(kind) or kind == .servo or kind == .steer;
}

fn bind(g: *Game, id: u32) !void {
    const j = g.doc.joint(id) orelse return;
    if (!bindable(j.kind)) return g.say("Nothing to bind here", .{});
    try g.remember();
    g.sound(.{ .kind = .ratchet, .position = g.hands[1].aim.point });
    j.control = drive_mod.nextControl(j.control);
    // only a servo can be a leg
    if (j.kind != .servo and @as(drive_mod.Control, @bitCast(j.control)).channel == .gait) j.control = drive_mod.nextControl(j.control);
    spread(g, j.*);
    g.machine.seat = 0;
    g.walkers.generation = null;
    const control: drive_mod.Control = @bitCast(j.control);
    g.say("{s}: {s}{s}", .{ model.jointInfo(j.kind).name, drive_mod.channel_names[@backingInt(control.channel)], if (control.reversed) " reversed" else "" });
}

fn cycle(value: f32, options: []const f32) f32 {
    for (options) |o| if (o > value * 1.01) return o;
    return options[0];
}

fn tune(g: *Game, id: u32) !void {
    const j = g.doc.joint(id) orelse return;
    switch (j.kind) {
        .shaft, .belt, .steer, .servo, .motor, .piston, .spring, .strut, .slider => {},
        else => return g.say("Nothing to tune", .{}),
    }
    try g.remember();
    g.sound(.{ .kind = .ratchet, .position = g.hands[1].aim.point });
    switch (j.kind) {
        .shaft, .belt => {
            const run = if (j.kind == .belt) belt.of(&g.doc, id) else null;
            // the pulleys set the ratio of a belt, so only how hard it grips is left to tune
            if (run) |b| if (!b.legacy() and b.engine(&g.doc) == null) {
                j.force = cycle(b.tension(), &belt.tensions);
                spread(g, j.*);
                g.say("Belt pulls {d:.0} N", .{j.force});
                return g.sync();
            };
            j.ratio = cycle(j.ratio, &.{ 0.25, 0.5, 1, 2, 4 });
            spread(g, j.*);
            g.say("Gear ratio {d}", .{j.ratio});
        },
        .steer => {
            j.travel = cycle(j.travel, &.{ 0.25, 0.4, 0.55, 0.75 });
            g.say("Steering {d:.0} deg", .{std.math.radiansToDegrees(j.travel)});
        },
        .servo => {
            j.speed = cycle(j.speed, &.{ 0.25, 0.8, 1.6, 3 });
            g.say("Servo {d:.2} rad/s", .{j.speed});
        },
        .motor => {
            j.speed = cycle(j.speed, &.{ 2, 6, 12, 25 });
            g.say("Motor {d:.0} rad/s", .{j.speed});
        },
        .piston => {
            j.speed = cycle(j.speed, &.{ 0.1, 0.25, 0.6, 1.2 });
            g.say("Piston {d:.2} m/s", .{j.speed});
        },
        .spring, .strut => {
            const before = j.stiffness;
            j.stiffness = cycle(j.stiffness, &.{ 500, 1500, 4000, 10000, 25000, 60000 });
            j.damping *= @sqrt(j.stiffness / before);
            g.say("Stiffness {d:.0} N/m", .{j.stiffness});
        },
        .slider => {
            j.travel = cycle(j.travel, &.{ 0.3, 0.6, 1.2, 2.4 });
            g.say("Travel {d:.1} m", .{j.travel});
        },
        else => return g.say("Nothing to tune", .{}),
    }
    // made anew with the new values
    for (g.sim.joint_states.items) |*c| if (c.id == id and g.sim.world.isJointValid(c.handle)) g.sim.world.destroyJoint(c.handle);
    try g.sync();
    g.wakeAll();
}

/// Copies the welded and jointed machine and holds the copy while the trigger is down.
fn copy(g: *Game, h: *HandState, id: u32) !void {
    try g.group(id);
    try g.remember();
    g.sound(.{ .kind = .beep, .position = g.hands[1].aim.point });
    const gpa = g.gpa;
    var map: std.AutoHashMapUnmanaged(u32, u32) = .empty;
    defer map.deinit(gpa);
    var renumbered: std.AutoHashMapUnmanaged(u32, u32) = .empty;
    defer renumbered.deinit(gpa);
    const count = g.doc.parts.items.len;
    // the copy starts clear above the original
    var bottom: f32 = std.math.inf(f32);
    var top: f32 = -std.math.inf(f32);
    for (g.doc.parts.items) |p| {
        const body = g.sim.bodyOf(&g.doc, p.id);
        for (g.ids.items) |member| if (g.sim.bodyOf(&g.doc, member) == body) {
            const reach = v.extents(p.rotation, p.half())[1];
            bottom = @min(bottom, p.position[1] - reach);
            top = @max(top, p.position[1] + reach);
        };
    }
    const lift = @max(top - bottom + 0.05, 0.3);
    for (0..count) |i| {
        const p = g.doc.parts.items[i];
        const body = g.sim.bodyOf(&g.doc, p.id);
        for (g.ids.items) |member| {
            if (g.sim.bodyOf(&g.doc, member) != body) continue;
            var twin = p;
            twin.pinned = p.pinned and catalog.info(p.kind).anchored;
            twin.position = v.add(p.position, .{ 0, lift, 0 });
            // the copy's walls and floors are pieces of their own
            if (building.grouped(p.kind) and p.state != 0) {
                const number = try renumbered.getOrPutValue(gpa, @intFromFloat(p.state), g.doc.next_id);
                twin.state = @floatFromInt(number.value_ptr.*);
            }
            const made = try g.doc.addPart(gpa, twin);
            try map.put(gpa, p.id, made);
            try g.doc.layers.copy(gpa, p.id, made);
            break;
        }
    }
    var old = renumbered.iterator();
    while (old.next()) |entry| {
        const first = map.get(entry.key_ptr.*) orelse continue;
        for (g.doc.parts.items[count..]) |*twin| {
            if (building.grouped(twin.kind) and twin.state == @as(f32, @floatFromInt(entry.value_ptr.*))) twin.state = @floatFromInt(first);
        }
    }
    for (0..g.doc.welds.items.len) |i| {
        const w = g.doc.welds.items[i];
        if (map.get(w.a)) |a| if (map.get(w.b)) |b| try g.doc.weld(gpa, a, b);
    }
    try @import("welds.zig").copy(&g.doc, gpa, map);
    try @import("fasten.zig").copy(&g.doc, gpa, map);
    const joints = g.doc.joints.items.len;
    for (0..joints) |i| {
        var j = g.doc.joints.items[i];
        if (j.kind == .belt) continue;
        j.b = map.get(j.b) orelse continue;
        if (j.a != 0) j.a = map.get(j.a) orelse continue;
        if (j.a == 0) j.anchor_a[1] += lift;
        _ = try g.doc.addJoint(gpa, j);
    }
    try belt.copy(&g.doc, gpa, &map, joints);
    try g.sync();
    try g.hold(h, map.get(id).?, false, true);
}

/// The ghost's orientation: flat, turned, standing up, standing across.
fn ghostRotation(kind: catalog.Kind, turn: u32) v.Quat {
    const base = catalog.info(kind).rotation;
    const quarter = std.math.pi / 2.0;
    return switch (turn) {
        0 => base,
        1 => v.mul(v.yaw(quarter), base),
        2 => v.mul(v.axisAngle(.{ 0, 0, 1 }, quarter), base),
        else => v.mul(v.axisAngle(.{ 1, 0, 0 }, quarter), base),
    };
}

fn spawnPoint(h: *HandState) v.Vec3 {
    if (h.aim.what == .part or h.aim.what == .ground) return h.aim.point;
    return v.add(h.aim_pose.position, v.rotate(h.aim_pose.rotation, .{ 0, 0, -1.5 }));
}

fn spawn(g: *Game, h: *HandState) !void {
    const s = &g.state;
    s.ghost = null;
    s.stamp = null;
    if (!h.tracked or h.hold != null or h.aim.what == .menu) {
        s.drag = null;
        return;
    }
    if (s.blueprint) |number| return spawnBlueprint(g, h, number);
    if (s.prefab) |kind| return spawnPrefab(g, h, kind);
    var ghost = model.Part.init(s.kind, .{ 0, 0, 0 });
    ghost.material = s.material orelse ghost.material;
    if (s.kind == .sheet) ghost = model.Part.sheet(s.sheet, .{ 0, 0, 0 });
    ghost.paint = s.paint;
    ghost.rotation = ghostRotation(s.kind, s.turn);
    // switches and buttons face out of the wall they are put on
    if ((s.kind == .switch_box or s.kind == .button) and h.aim.what == .part and @abs(h.aim.normal[1]) < 0.5)
        ghost.rotation = v.yaw(std.math.atan2(h.aim.normal[0], h.aim.normal[2]));
    const info = catalog.info(s.kind);

    const point = spawnPoint(h);
    const normal: v.Vec3 = if (h.aim.what == .part or h.aim.what == .ground) h.aim.normal else .{ 0, 1, 0 };
    // against the face that is pointed at
    const local = v.rotate(v.conj(ghost.rotation), normal);
    var out: f32 = 0;
    for (0..3) |i| out += @abs(local[i]) * ghost.half()[i];
    ghost.position = v.add(point, v.scale(normal, out));

    var stretched = false;
    if (s.drag) |d| if (info.stretch) |axis| {
        var span = v.sub(point, d.start);
        const upright = @abs(span[1]) > 1.2 * std.math.hypot(span[0], span[2]);
        if (upright) span = .{ 0, span[1], 0 } else span[1] = 0;
        const length = v.round(v.length(span), g.snapping.grid);
        if (length > 0.25) {
            stretched = true;
            var along: v.Vec3 = .{ 0, 0, 0 };
            along[axis] = 1;
            var direction = v.normalize(span);
            if (!upright and g.snapping.angle > 0) {
                const heading = v.round(std.math.atan2(direction[2], direction[0]), g.snapping.angle);
                direction = .{ @cos(heading), 0, @sin(heading) };
            }
            ghost.rotation = if (upright) v.fromTo(along, direction) else if (axis == 0) v.yaw(std.math.atan2(-direction[2], direction[0])) else v.fromTo(along, direction);
            ghost.size[axis] = length;
            ghost.position = v.add(d.start, v.scale(direction, length / 2));
            const side = v.extents(ghost.rotation, ghost.half());
            if (!upright) ghost.position[1] = d.start[1] + side[1];
        }
    };
    if (!stretched) {
        const result = snap.part(g.snapping, g.doc.parts.items, &.{}, ghost.pose(), ghost.half(), null);
        ghost.setPose(result.pose);
    } else {
        const e = v.extents(ghost.rotation, ghost.half());
        const ground = terrain.highestUnder(ghost.position[0], ghost.position[2], 0, e[0], e[2]);
        ghost.position[1] = @max(ghost.position[1], ground + e[1]);
    }
    s.ghost = ghost;

    if (h.triggerPressed()) s.drag = .{ .start = point };
    if (s.drag != null and !h.trigger_down) {
        s.drag = null;
        try place(g, ghost);
    }
}

/// Places a whole machine where the ray points, facing away from the player.
fn spawnPrefab(g: *Game, h: *HandState, kind: prefabs.Kind) !void {
    const info = prefabs.info(kind);
    var at = standPoint(g, h);
    const turn = standTurn(g, at, 15);
    // a machine set down into another would be thrown apart, so it goes on top
    at[1] = @max(at[1], terrain.highestUnder(at[0], at[2], turn, info.footprint[0] / 2, info.footprint[1] / 2));
    const limit = at[1] + 6;
    if (kind != .house) while (at[1] < limit and occupied(g, at, turn, .{ info.footprint[0], 1, info.footprint[1] })) {
        at[1] += 0.2;
    };
    var ghost = model.Part.init(.floor, v.add(at, .{ 0, 0.02, 0 }));
    ghost.size = .{ info.footprint[0], 0.04, info.footprint[1] };
    ghost.rotation = v.yaw(turn);
    ghost.paint = 5;
    g.state.ghost = ghost;
    if (!h.triggerPressed()) return;
    try g.remember();
    try info.build(g, at, turn);
    g.wakeAll();
    g.pulse(input.right, 0.6, 0.05);
    g.sound(.{ .kind = .place, .surface = .wood, .position = at });
    g.say("{s} placed", .{info.name});
}

/// Shows the blueprint where the ray points, turned as it was captured against the player.
fn spawnBlueprint(g: *Game, h: *HandState, number: u32) !void {
    const made = g.library.find(number) orelse return;
    var at = standPoint(g, h);
    // building parts keep to the eighth turns that walls are drawn in
    const turn = standTurn(g, at, if (made.fixed) 45 else 15);
    at[1] = @max(at[1], terrain.highestUnder(at[0], at[2], turn, made.extent[0] / 2, made.extent[2] / 2));
    if (!made.fixed) {
        const limit = at[1] + 6;
        while (at[1] < limit and occupied(g, at, turn, made.extent)) at[1] += 0.2;
    }
    g.state.stamp = .{ .position = at, .rotation = v.yaw(turn) };
    if (!h.triggerPressed()) return;
    try g.remember();
    try blueprint.stamp(g, made, at, turn);
    g.wakeAll();
    g.pulse(input.right, 0.6, 0.05);
    g.sound(.{ .kind = .place, .surface = .wood, .position = at });
    g.say("{s} placed", .{made.name});
}

fn standPoint(g: *const Game, h: *HandState) v.Vec3 {
    var at = spawnPoint(h);
    at[0] = v.round(at[0], g.snapping.grid);
    at[2] = v.round(at[2], g.snapping.grid);
    at[1] = @max(at[1], terrain.height(at[0], at[2]));
    return at;
}

/// Facing away from the player in steps, plus the quarter turns the grip has added.
fn standTurn(g: *const Game, at: v.Vec3, step: f32) f32 {
    const away = v.sub(at, g.head.position);
    return v.round(std.math.atan2(-away[0], -away[2]), std.math.degreesToRadians(step)) + @as(f32, @floatFromInt(g.state.turn)) * std.math.pi / 2.0;
}

fn occupied(g: *const Game, at: v.Vec3, turn: f32, extent: v.Vec3) bool {
    const half: v.Vec3 = .{ extent[0] / 2, @max(extent[1] / 2, 0.05), extent[2] / 2 };
    const space: v.Pose = .{ .position = v.add(at, .{ 0, 0.08 + half[1], 0 }), .rotation = v.yaw(turn) };
    for (g.doc.parts.items) |p| if (v.boxesTouch(space, half, p.pose(), p.half(), 0)) return true;
    return false;
}

/// Puts a new part into the world.
pub fn place(g: *Game, part: model.Part) !void {
    try g.remember();
    var made = part;
    made.fuel = catalog.fuelCapacity(made.kind, made.size);
    const id = try g.doc.addPart(g.gpa, made);
    try g.sync();
    try axle.seat(g, id);
    g.say("{s}: {d:.1} kg", .{ catalog.info(part.kind).name, part.mass() });
    g.wakeAll();
}
