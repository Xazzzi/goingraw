//! The tutorial: a TV that teaches from zero, a lever that brings the next part over a pad, and a driving cart as data.
const std = @import("std");
const v = @import("vec.zig");
const ui = @import("ui.zig");
const terrain = @import("../terrain.zig");
const catalog = @import("catalog.zig");
const model = @import("model.zig");
const solid = @import("solid.zig");
const ring = @import("ring.zig");
const modes = @import("modes.zig");
const logic = @import("logic.zig");
const seat = @import("seat.zig");
const tools = @import("tools.zig");
const prefabs = @import("prefabs.zig");
const locomotion = @import("locomotion.zig");
const draw_mod = @import("draw.zig");
const input = @import("../input.zig");
const scene_types = @import("../render/scene.zig");
const Game = @import("game.zig").Game;

const mesh = scene_types.mesh;

/// What the player asks of the app, see session.zig.
pub const Request = enum { none, start, restart, leave };

/// Where the walking step leads: in front of the lever.
pub const spot: v.Vec3 = .{ 1.35, 0, -2.6 };
/// Where the deck of the cart is locked, facing away from the pad, its pulley side to the player.
pub const build: v.Pose = .{ .position = .{ -0.7, 0.45, -1.9 }, .rotation = .{ 0, half_turn, 0, half_turn } };
const half_turn: f32 = std.math.sqrt1_2;
/// Height at which a part waits over the pad.
const hover_height = 1.0;

// the parts the lever gives

pub const Tag = enum {
    block,
    other_block,
    beam,
    plate,
    strap,
    deck,
    bearing_front_left,
    bearing_front_right,
    bearing_rear_left,
    bearing_rear_right,
    rod_front,
    rod_rear,
    pulley,
    nut_pulley,
    wheel_front_left,
    nut_front_left,
    wheel_front_right,
    nut_front_right,
    wheel_rear_left,
    nut_rear_left,
    wheel_rear_right,
    nut_rear_right,
    engine,
    battery,
    lever,
    seat,
};
const Ids = std.enums.EnumArray(Tag, u32);

const Supply = struct {
    kind: catalog.Kind,
    size: ?v.Vec3 = null,
    material: ?catalog.Material = null,
    paint: u8 = 0,
    /// Its place on the cart, in the frame of the deck; -Z is forwards. Practice pieces have none.
    at: ?v.Vec3 = null,
    writes: logic.Signal = .none,
};

const beam_length = 1.0;
const axle_z = 0.6;
const axle_y = -0.075;

fn onAxle(kind: catalog.Kind, x: f32, z: f32) Supply {
    return .{ .kind = kind, .at = .{ x, axle_y, z } };
}

/// Parts on an axle stand half a millimetre apart, from a bearing out to the nut at the end.
pub fn supply(tag: Tag) Supply {
    return switch (tag) {
        .block => .{ .kind = .block, .paint = 1 },
        .other_block => .{ .kind = .block, .paint = 3 },
        .beam => .{ .kind = .beam, .size = .{ beam_length, 0.1, 0.1 }, .material = .steel, .paint = 5 },
        .plate => .{ .kind = .plate, .size = .{ 0.3, 0.02, 0.1 }, .material = .steel },
        .strap => .{ .kind = .plate, .size = .{ 0.3, 0.02, 0.1 }, .material = .steel, .paint = 2 },
        .deck => .{ .kind = .plate, .size = .{ 0.6, 0.05, 1.3 }, .paint = 2, .at = .{ 0, 0, 0 } },
        .bearing_front_left => onAxle(.bearing, -0.275, -axle_z),
        .bearing_front_right => onAxle(.bearing, 0.275, -axle_z),
        .bearing_rear_left => onAxle(.bearing, -0.275, axle_z),
        .bearing_rear_right => onAxle(.bearing, 0.275, axle_z),
        .rod_front => .{ .kind = .rod, .size = .{ 0.04, 1.1, 0.04 }, .at = .{ 0, axle_y, -axle_z } },
        .rod_rear => .{ .kind = .rod, .size = .{ 0.04, 1.1, 0.04 }, .at = .{ 0, axle_y, axle_z } },
        .pulley => onAxle(.pulley, -0.3255, axle_z),
        .nut_pulley => onAxle(.collar, -0.3635, axle_z),
        .wheel_front_left => onAxle(.small_wheel, -0.3505, -axle_z),
        .nut_front_left => onAxle(.collar, -0.4135, -axle_z),
        .wheel_front_right => onAxle(.small_wheel, 0.3505, -axle_z),
        .nut_front_right => onAxle(.collar, 0.4135, -axle_z),
        .wheel_rear_left => onAxle(.small_wheel, -0.4265, axle_z),
        .nut_rear_left => onAxle(.collar, -0.4895, axle_z),
        .wheel_rear_right => onAxle(.small_wheel, 0.3505, axle_z),
        .nut_rear_right => onAxle(.collar, 0.4135, axle_z),
        .engine => .{ .kind = .engine, .size = .{ 0.32, 0.26, 0.32 }, .at = .{ 0, 0.155, 0.4 } },
        .battery => .{ .kind = .battery, .paint = 5, .at = .{ -0.1, 0.125, -0.5 } },
        .lever => .{ .kind = .lever, .at = .{ 0.2, 0.105, -0.45 }, .writes = .throttle },
        .seat => .{ .kind = .seat, .paint = 7, .at = .{ 0, 0.325, -0.05 } },
    };
}

fn turnOf(tag: Tag) v.Quat {
    // rods stand upright by themselves; an axle lies across the cart
    const kind = supply(tag).kind;
    return catalog.info(if (kind == .rod) .pulley else kind).rotation;
}

fn make(tag: Tag, pose: v.Pose) model.Part {
    const s = supply(tag);
    var p = model.Part.init(s.kind, pose.position);
    if (s.size) |size| p.size = size;
    if (s.material) |m| p.material = m;
    p.rotation = pose.rotation;
    p.paint = s.paint;
    p.fuel = catalog.fuelCapacity(p.kind, p.size);
    logic.set(&p, s.writes, .none);
    return p;
}

pub fn onCart(tag: Tag, deck: v.Pose) v.Pose {
    return v.compose(deck, .{ .position = supply(tag).at.?, .rotation = turnOf(tag) });
}

// the steps

pub const Goal = union(enum) {
    /// Seen in the world or in what the player does. Skipping it does nothing for them.
    seen: *const fn (l: *const Level, g: *Game) bool,
    /// The workpiece lock holds the deck, or has let go of it.
    locked,
    unlocked,
    /// Welded or bolted to the deck.
    fixed: []const Tag,
    /// Rods that turn in two bearings of the deck.
    turning: []const Tag,
    /// Held fast on either rod.
    clamped: []const Tag,
    joined: struct { kind: model.JointKind, a: Tag, b: Tag },
};

pub const Step = struct {
    name: []const u8,
    /// Up to 40 letters a line.
    text: [4][]const u8,
    /// What the lever gives, in this order.
    needs: []const Tag = &.{},
    /// Marked on the ring until it is in hand.
    tool: ?ring.Kind = null,
    goals: []const Goal,
};

const basics = [_]Step{
    .{ .name = "Look around", .text = .{ "Welcome to the yard. This TV shows what", "to do next and sees when you did it.", "Turn your head to look left and right.", "" }, .goals = &.{.{ .seen = looked }} },
    .{ .name = "Move", .text = .{ "Push the left stick to walk.", "Sideways steps aside.", "", "" }, .goals = &.{.{ .seen = moved }} },
    .{ .name = "Turn", .text = .{ "Push the right stick left or right", "to turn on the spot.", "", "" }, .goals = &.{.{ .seen = turned }} },
    .{ .name = "Walk where you look", .text = .{ "Forward is where your head points.", "Look at the green ring beside this TV,", "push the left stick up and go there.", "" }, .goals = &.{.{ .seen = arrived }} },
    .{ .name = "Pull the lever", .text = .{ "Put a hand on the red lever and hold", "the grip. Move the hand down, let go.", "The part you need appears over the pad.", "Pull again if you lose or ruin it." }, .needs = &.{.block}, .goals = &.{.{ .seen = supplied }} },
    .{ .name = "Grab", .text = .{ "Put a hand on the block and press the", "grip to take it. Further away: point,", "hold the trigger, then press the grip.", "" }, .needs = &.{.block}, .goals = &.{.{ .seen = grabbed }} },
    .{ .name = "Place", .text = .{ "Hold the block just over the ground.", "It lines up by itself. Press the grip", "again to let go.", "" }, .needs = &.{.block}, .goals = &.{.{ .seen = put }} },
    .{ .name = "Snap", .text = .{ "Pull the lever for a second block.", "Bring it close to the first. It turns", "green when their faces meet: let go.", "" }, .needs = &.{ .block, .other_block }, .goals = &.{.{ .seen = snapped }} },
    .{ .name = "Tool ring", .text = .{ "Hold the grip and the trigger of your", "right hand together. Tools open round", "it: move to one and let go to take it.", "The Hand puts it away." }, .goals = &.{.{ .seen = rightRing }} },
    .{ .name = "Left ring", .text = .{ "Now hold the grip and trigger of the", "left hand: materials, parts, fasteners,", "colours and panels. Let go in the", "middle to take nothing." }, .goals = &.{.{ .seen = leftRing }} },
    .{ .name = "Cut", .text = .{ "Pull the lever and set the beam down.", "Take the angle grinder. Hold the", "trigger and glide the disc slowly over", "the beam until it parts." }, .needs = &.{.beam}, .tool = .grinder, .goals = &.{.{ .seen = sawn }} },
    .{ .name = "Drill", .text = .{ "Take the drill and hold its bit to the", "beam. Keep the trigger down until it is", "through. The right stick up or down", "changes the bit." }, .needs = &.{.beam}, .tool = .drill, .goals = &.{.{ .seen = drilled }} },
    .{ .name = "Weld", .text = .{ "Pull the lever for a plate and lay it", "on the beam. Take the welder, hold the", "trigger and draw a line along the edge", "where they meet." }, .needs = &.{ .beam, .plate }, .tool = .welder, .goals = &.{.{ .seen = beaded }} },
    .{ .name = "Bolt", .text = .{ "Lay the orange strap on the beam too.", "Take the impact gun, aim at the strap", "and hold the trigger until it is tight.", "" }, .needs = &.{ .beam, .strap }, .tool = .impact, .goals = &.{.{ .seen = bolted }} },
};

/// The driving cart. Reorder freely: skipping, resuming and the lever follow this table.
const cart = [_]Step{
    .{ .name = "Cart: frame", .text = .{ "Now a cart from nothing. Set the deck", "at the outline, knee high. Stand close,", "point at it and hold A for a moment:", "the lock holds it while you work." }, .needs = &.{.deck}, .goals = &.{.locked} },
    .{ .name = "Cart: bearings", .text = .{ "Four ball bearings go under the deck,", "one in each corner. The hole faces the", "side. Weld a line on each: a single", "spot may break." }, .needs = &.{ .bearing_front_left, .bearing_front_right, .bearing_rear_left, .bearing_rear_right }, .tool = .welder, .goals = &.{.{ .fixed = &.{ .bearing_front_left, .bearing_front_right, .bearing_rear_left, .bearing_rear_right } }} },
    .{ .name = "Cart: axles", .text = .{ "Hold a rod in line with the holes of a", "left and a right bearing and let go.", "It slides in and turns freely.", "Two rods: front and rear." }, .needs = &.{ .rod_front, .rod_rear }, .goals = &.{.{ .turning = &.{ .rod_front, .rod_rear } }} },
    .{ .name = "Cart: pulley", .text = .{ "Push the pulley on the near end of the", "rear rod, right up to the bearing. Then", "a locking nut against it.", "" }, .needs = &.{ .pulley, .nut_pulley }, .goals = &.{.{ .clamped = &.{ .pulley, .nut_pulley } }} },
    .{ .name = "Cart: wheels", .text = .{ "A wheel on each end of the rods, and a", "locking nut against each. Nuts come", "tight. The impact gun loosens one, or", "tightens it again." }, .needs = &.{ .wheel_front_left, .nut_front_left, .wheel_front_right, .nut_front_right, .wheel_rear_left, .nut_rear_left, .wheel_rear_right, .nut_rear_right }, .goals = &.{.{ .clamped = &.{ .wheel_front_left, .nut_front_left, .wheel_front_right, .nut_front_right, .wheel_rear_left, .nut_rear_left, .wheel_rear_right, .nut_rear_right } }} },
    .{ .name = "Cart: motor", .text = .{ "Set the engine on the back of the deck,", "its shaft across the cart. Weld a line", "where it meets the deck.", "" }, .needs = &.{.engine}, .tool = .welder, .goals = &.{.{ .fixed = &.{.engine} }} },
    .{ .name = "Cart: coupling", .text = .{ "Cable spool: hold the other trigger and", "pick Belt. Trigger the engine, then the", "pulley from above, behind the wheel,", "then the engine again." }, .needs = &.{ .engine, .pulley }, .tool = .cable, .goals = &.{.{ .joined = .{ .kind = .belt, .a = .engine, .b = .pulley } }} },
    .{ .name = "Cart: battery", .text = .{ "Set the battery on the front of the", "deck and weld a line on it.", "", "" }, .needs = &.{.battery}, .tool = .welder, .goals = &.{.{ .fixed = &.{.battery} }} },
    .{ .name = "Cart: wire", .text = .{ "Cable spool: hold the other trigger and", "pick Wire. Trigger the battery, then", "the deck. All that is fixed to the deck", "has current now." }, .needs = &.{ .battery, .deck }, .tool = .cable, .goals = &.{.{ .joined = .{ .kind = .wire, .a = .battery, .b = .deck } }} },
    .{ .name = "Cart: lever", .text = .{ "The lever is a hand throttle. Set it on", "the deck beside the battery and weld", "it. Then wire the battery to the lever.", "" }, .needs = &.{.lever}, .tool = .welder, .goals = &.{ .{ .fixed = &.{.lever} }, .{ .joined = .{ .kind = .wire, .a = .battery, .b = .lever } } } },
    .{ .name = "Cart: seat", .text = .{ "Set the seat between the engine and", "the battery, facing forwards. Weld a", "line on it.", "" }, .needs = &.{.seat}, .tool = .welder, .goals = &.{.{ .fixed = &.{.seat} }} },
    .{ .name = "Cart: let go", .text = .{ "Put the tool away. Point at the deck", "and hold A again: the lock lets go.", "", "" }, .needs = &.{.deck}, .goals = &.{.unlocked} },
};

const ending = [_]Step{
    .{ .name = "Drive", .text = .{ "Stand by the seat and tap A to sit.", "Left stick up goes, down brakes and", "backs up. The lever holds the speed", "for you. Tap A to get out." }, .goals = &.{.{ .seen = driven }} },
    .{ .name = "Well done", .text = .{ "You built a cart from nothing and drove", "it. Steering is a later lesson.", "Leave when you like: your own yard is", "as you left it." }, .goals = &.{.{ .seen = never }} },
};

pub const steps = basics ++ cart ++ ending;

/// The step of that name, for a resume; the first if there is none.
pub fn find(name: []const u8) usize {
    for (steps, 0..) |s, i| if (std.mem.eql(u8, s.name, name)) return i;
    return 0;
}

fn inCart(step: usize) bool {
    return step >= basics.len and step < basics.len + cart.len;
}

// the level

/// The TV, its stand, the lever on its post and the pad; parts like any other, put back when harmed.
const Prop = enum { tv, foot, post, lever, pad };
const Props = std.enums.EnumArray(Prop, u32);

fn prop(which: Prop) model.Part {
    const Shape = struct { kind: catalog.Kind = .block, at: v.Vec3, size: ?v.Vec3 = null, material: ?catalog.Material = null, paint: u8 = 7 };
    const s: Shape = switch (which) {
        .tv => .{ .at = .{ 0, 1.6, -3.4 }, .size = .{ 2.0, 1.16, 0.08 }, .material = .plastic },
        .foot => .{ .at = .{ 0, 0.51, -3.4 }, .size = .{ 0.5, 1.02, 0.08 }, .material = .steel },
        .post => .{ .at = .{ 1.35, 0.47, -3.3 }, .size = .{ 0.14, 0.94, 0.14 }, .material = .steel },
        .lever => .{ .kind = .lever, .at = .{ 1.35, 0.97, -3.3 }, .paint = 3 },
        .pad => .{ .at = .{ 2.2, 0.02, -2.7 }, .size = .{ 0.8, 0.04, 0.8 }, .material = .steel, .paint = 3 },
    };
    var p = model.Part.init(s.kind, s.at);
    if (s.size) |size| p.size = size;
    if (s.material) |m| p.material = m;
    p.paint = s.paint;
    p.pinned = true;
    // the stick stands up, and leans to the player when pulled down
    if (which == .lever) p.rotation = v.mul(v.yaw(std.math.pi), v.axisAngle(.{ 1, 0, 0 }, -std.math.pi / 2.0));
    return p;
}

/// How the world was when the step began.
const Mark = struct { look: f32 = 0, yaw: f32 = 0, at: v.Vec3 = .{ 0, 0, 0 }, deck: v.Vec3 = .{ 0, 0, 0 }, holes: usize = 0, beads: usize = 0, bolts: usize = 0 };

pub const Level = struct {
    step: usize = 0,
    ids: Ids = .initFill(0),
    props: Props = .initFill(0),
    mark: Mark = .{},
    /// The step whose start was noted.
    entered: ?usize = null,
    /// What waits over the pad.
    waiting: ?Tag = null,
    /// The lever is down and has given its part.
    pulled: bool = false,

    pub fn current(l: *const Level) *const Step {
        return &steps[l.step];
    }
    pub fn finished(l: *const Level) bool {
        return l.step == steps.len - 1;
    }
    /// An undone part's id may be another part's by now, so the kind is checked.
    pub fn part(l: *const Level, g: *const Game, tag: Tag) ?*model.Part {
        const p = &g.doc.parts.items[g.doc.index(l.ids.get(tag)) orelse return null];
        return if (p.kind == supply(tag).kind) p else null;
    }
    pub fn propPart(l: *const Level, g: *const Game, which: Prop) ?*model.Part {
        return &g.doc.parts.items[g.doc.index(l.props.get(which)) orelse return null];
    }
};

/// Sets up an empty frozen world for the lesson, as it is when step `at` begins.
pub fn begin(g: *Game, at: usize) !void {
    const l = g.lesson.?;
    g.help = false;
    g.frozen = true;
    l.step = @min(at, steps.len - 1);
    try standUp(l, g);
    if (l.step > basics.len) try rebuild(l, g, @min(l.step, basics.len + cart.len) - 1);
    try g.sync();
}

fn harmed(l: *const Level, g: *const Game) bool {
    for (std.enums.values(Prop)) |which| {
        const p = l.propPart(g, which) orelse return true;
        const whole = prop(which);
        if (p.kind != whole.kind or !std.meta.eql(p.size, whole.size) or p.shaped()) return true;
    }
    return false;
}

fn standUp(l: *Level, g: *Game) !void {
    if (!harmed(l, g)) return;
    g.dropAll();
    for (&g.hands) |*h| h.lever = null;
    for (std.enums.values(Prop)) |which| {
        if (l.props.get(which) != 0) g.doc.removePart(g.gpa, l.props.get(which));
        l.props.set(which, try g.doc.addPart(g.gpa, prop(which)));
    }
    for ([_]Prop{ .foot, .post, .lever }) |which| try g.doc.weld(g.gpa, l.props.get(.tv), l.props.get(which));
    try g.sync();
}

/// Skips the step, doing for the player what the cart needs of it.
pub fn advance(g: *Game) !void {
    const l = g.lesson.?;
    if (l.finished()) return;
    if (inCart(l.step) and !met(l, g)) try rebuild(l, g, l.step);
    try next(l, g);
}

fn next(l: *Level, g: *Game) !void {
    l.step += 1;
    l.entered = null;
    // the practice pieces make room for the cart
    if (l.step == basics.len) {
        g.dropAll();
        var i: usize = 0;
        while (i < g.doc.parts.items.len) {
            const p = g.doc.parts.items[i];
            const practice = p.kind == .beam or for ([_]Tag{ .block, .other_block, .plate, .strap }) |tag| {
                if (l.ids.get(tag) == p.id) break true;
            } else false;
            if (practice) g.doc.removePart(g.gpa, p.id) else i += 1;
        }
        try g.sync();
    }
}

pub fn update(g: *Game) !void {
    const l = g.lesson orelse return;
    if (!g.placed) return;
    try standUp(l, g);
    try pullLever(l, g);
    hover(l, g);
    if (l.entered != l.step) {
        l.entered = l.step;
        l.mark = .{
            .look = locomotion.headAngle(g.stage_head.rotation),
            .yaw = g.rig_yaw,
            .at = g.head.position,
            .deck = if (l.part(g, .deck)) |d| d.position else build.position,
            .holes = holes(g),
            .beads = g.doc.beads.items.len,
            .bolts = bolts(g),
        };
    }
    if (!met(l, g)) return;
    const name = l.current().name;
    if (l.propPart(g, .tv)) |tv| g.puffs.add(.{ .at = v.apply(tv.pose(), .{ 0, 0.7, 0 }), .color = .{ 0.1, 0.9, 0.3 }, .start = g.time });
    try next(l, g);
    g.say("Done: {s}", .{name});
    for (0..2) |hand| g.pulse(hand, 0.5, 0.08);
}

// the lever and the pad

fn pullLever(l: *Level, g: *Game) !void {
    const p = l.propPart(g, .lever) orelse return;
    const gripped = for (g.hands) |h| {
        if (h.lever) |lever| if (lever.part == p.id) break true;
    } else false;
    if (!gripped) {
        p.state = 0;
        l.pulled = false;
    } else if (p.state >= 1 and !l.pulled) {
        l.pulled = true;
        try give(l, g);
    }
}

fn holding(g: *const Game) bool {
    return g.hands[0].hold != null or g.hands[1].hold != null;
}

fn held(g: *const Game, id: u32) bool {
    for (g.hands) |h| if (h.hold) |hold| for (hold.members.items) |m| {
        if (m.part == id) return true;
    };
    return false;
}

fn loose(g: *const Game, id: u32) bool {
    if (g.sim.locked == id) return false;
    for (g.doc.welds.items) |w| if (w.a == id or w.b == id) return false;
    for (g.doc.joints.items) |j| if (j.a == id or j.b == id) return false;
    return true;
}

/// Gone, out of reach, or cut or drilled where it should be whole.
fn missing(l: *const Level, g: *const Game, tag: Tag) bool {
    const p = l.part(g, tag) orelse return true;
    const sunk = p.position[1] < terrain.height(p.position[0], p.position[2]) - 0.5;
    if (sunk or (loose(g, p.id) and !held(g, p.id) and v.distance(p.position, padPose(l, g).position) > 8)) return true;
    // the beam is there to be worked on
    if (tag == .beam) return false;
    const whole = make(tag, .{});
    if (supply(tag).at == null) return !std.meta.eql(p.size, whole.size);
    return p.shaped() or !std.meta.eql(p.size, whole.size) or p.material != whole.material;
}

/// What the lever gives next: a cart part of an earlier step that is gone, then what this step needs.
fn wanted(l: *const Level, g: *const Game) ?struct { tag: Tag, step: usize } {
    if (l.step >= basics.len) for (steps[basics.len..@min(l.step, basics.len + cart.len)], basics.len..) |s, i| {
        for (s.needs) |tag| if (missing(l, g, tag)) return .{ .tag = tag, .step = i };
    };
    for (l.current().needs) |tag| if (missing(l, g, tag)) return .{ .tag = tag, .step = l.step };
    return null;
}

fn give(l: *Level, g: *Game) !void {
    if (l.waiting) |tag| return g.say("Take it first: {s}", .{catalog.info(supply(tag).kind).name});
    var tag: Tag = undefined;
    if (wanted(l, g)) |w| {
        tag = w.tag;
        // a lost part takes the lesson back to where it was fitted
        if (w.step < l.step) {
            l.step = w.step;
            l.entered = null;
        }
    } else {
        // nothing is gone, so the last one that is not fitted yet is made anew
        var last: ?Tag = null;
        for (l.current().needs) |t| if (l.part(g, t)) |p| {
            if (loose(g, p.id)) last = t;
        };
        tag = last orelse return g.say("Nothing is missing", .{});
    }
    g.dropAll();
    try g.remember();
    if (l.part(g, tag)) |old| g.doc.removePart(g.gpa, old.id);
    const pose = waitPose(l, g, tag);
    l.ids.set(tag, try g.doc.addPart(g.gpa, make(tag, pose)));
    l.waiting = tag;
    try g.sync();
    g.sound(.{ .kind = .click, .position = pose.position });
    g.say("On the pad: {s}", .{catalog.info(supply(tag).kind).name});
}

fn padPose(l: *const Level, g: *const Game) v.Pose {
    return (if (l.propPart(g, .pad)) |p| p.* else prop(.pad)).pose();
}

/// Over the pad, turned as it goes on the cart.
fn waitPose(l: *const Level, g: *const Game, tag: Tag) v.Pose {
    const at = v.add(padPose(l, g).position, .{ 0, hover_height, 0 });
    return .{ .position = at, .rotation = if (supply(tag).at == null) turnOf(tag) else v.unit(v.mul(frame(l, g).rotation, turnOf(tag))) };
}

/// Keeps the part in the air until a hand takes it.
fn hover(l: *Level, g: *Game) void {
    const tag = l.waiting orelse return;
    const p = l.part(g, tag) orelse {
        l.waiting = null;
        return;
    };
    const pose = waitPose(l, g, tag);
    if (held(g, p.id) or !loose(g, p.id) or v.distance(p.position, pose.position) > 0.1) {
        l.waiting = null;
        return;
    }
    if (g.frozen) return;
    const state = g.sim.states.items[g.doc.index(p.id).?];
    g.sim.place(&g.doc, state.assembly, v.compose(pose, v.inverse(state.local)));
    g.sim.world.setVelocity(g.sim.assemblies.items[state.assembly].body, .{});
}

// what counts as done

fn met(l: *const Level, g: *Game) bool {
    for (l.current().goals) |goal| if (!reached(l, g, goal)) return false;
    return true;
}

fn together(l: *const Level, g: *const Game, a: Tag, b: Tag) bool {
    const p = l.part(g, a) orelse return false;
    const q = l.part(g, b) orelse return false;
    return g.sim.bodyOf(&g.doc, p.id) == g.sim.bodyOf(&g.doc, q.id);
}

fn reached(l: *const Level, g: *Game, goal: Goal) bool {
    switch (goal) {
        .seen => |check| return check(l, g),
        .locked, .unlocked => {
            const deck = l.part(g, .deck) orelse return false;
            const locked = g.doc.part(g.sim.locked) != null and g.sim.bodyOf(&g.doc, g.sim.locked) == g.sim.bodyOf(&g.doc, deck.id);
            if (goal == .unlocked) return !locked;
            // room for the wheels under it
            return locked and deck.position[1] > 0.28;
        },
        .fixed => |tags| for (tags) |tag| {
            if (!together(l, g, .deck, tag)) return false;
        },
        .turning => |tags| for (tags) |tag| {
            if (together(l, g, .deck, tag) or !inBearings(l, g, tag)) return false;
        },
        .clamped => |tags| for (tags) |tag| {
            if (!together(l, g, .rod_front, tag) and !together(l, g, .rod_rear, tag)) return false;
        },
        .joined => |j| return joined(l, g, j.kind, j.a, j.b),
    }
    return true;
}

fn joined(l: *const Level, g: *const Game, kind: model.JointKind, a: Tag, b: Tag) bool {
    const p = l.part(g, a) orelse return false;
    const q = l.part(g, b) orelse return false;
    for (g.doc.joints.items) |j| {
        if (j.kind == kind and ((j.a == p.id and j.b == q.id) or (j.a == q.id and j.b == p.id))) return true;
    }
    return false;
}

/// Whether the rod runs through two of the deck's bearings and not only hangs in one.
fn inBearings(l: *const Level, g: *const Game, tag: Tag) bool {
    const rod = l.part(g, tag) orelse return false;
    var count: usize = 0;
    for ([_]Tag{ .bearing_front_left, .bearing_front_right, .bearing_rear_left, .bearing_rear_right }) |b| {
        const at = v.unapply(rod.pose(), (l.part(g, b) orelse continue).position);
        count += @intFromBool(@abs(at[1]) < rod.size[1] / 2 and std.math.hypot(at[0], at[2]) < 0.01);
    }
    const body = g.sim.bodyOf(&g.doc, rod.id);
    return count >= 2 and g.sim.bodyOf(&g.doc, l.ids.get(.deck)) != body and for (g.doc.joints.items) |j| {
        if (j.kind == .hinge and (j.a == rod.id or j.b == rod.id)) break true;
    } else false;
}

fn looked(l: *const Level, g: *Game) bool {
    return @abs(std.math.wrap(locomotion.headAngle(g.stage_head.rotation) - l.mark.look, std.math.pi)) > 0.5;
}

fn over(a: v.Vec3, b: v.Vec3) f32 {
    return std.math.hypot(a[0] - b[0], a[2] - b[2]);
}

fn moved(l: *const Level, g: *Game) bool {
    return over(g.head.position, l.mark.at) > 0.5 and g.foot.speed > 0;
}

fn turned(l: *const Level, g: *Game) bool {
    return @abs(std.math.wrap(g.rig_yaw - l.mark.yaw, std.math.pi)) > 0.2;
}

fn arrived(_: *const Level, g: *Game) bool {
    return over(g.head.position, spot) < 0.45;
}

fn supplied(l: *const Level, g: *Game) bool {
    return l.part(g, .block) != null;
}

fn grabbed(l: *const Level, g: *Game) bool {
    return held(g, (l.part(g, .block) orelse return false).id);
}

fn put(l: *const Level, g: *Game) bool {
    const p = l.part(g, .block) orelse return false;
    const low = p.position[1] - v.extents(p.rotation, p.half())[1];
    return !held(g, p.id) and low - terrain.height(p.position[0], p.position[2]) < 0.05;
}

fn snapped(l: *const Level, g: *Game) bool {
    const p = l.part(g, .block) orelse return false;
    const q = l.part(g, .other_block) orelse return false;
    return !holding(g) and solid.touches(p.*, q.*, 0.006);
}

fn rightRing(_: *const Level, g: *Game) bool {
    return modes.ringOpen(g, input.right);
}

fn leftRing(_: *const Level, g: *Game) bool {
    return modes.ringOpen(g, input.left);
}

fn sawn(_: *const Level, g: *Game) bool {
    for (g.doc.parts.items) |p| if (p.kind == .beam and (p.plane_count > 0 or p.size[0] < beam_length - 0.001)) return true;
    return false;
}

fn holes(g: *const Game) usize {
    var n: usize = 0;
    for (g.doc.parts.items) |p| n += p.hole_count;
    return n;
}

fn bolts(g: *const Game) usize {
    var n: usize = 0;
    for (g.doc.fasteners.items) |f| n += @intFromBool(f.kind == .bolt and f.tight == 1);
    return n;
}

fn drilled(l: *const Level, g: *Game) bool {
    return holes(g) > l.mark.holes;
}

fn beaded(l: *const Level, g: *Game) bool {
    return g.doc.beads.items.len > l.mark.beads;
}

fn bolted(l: *const Level, g: *Game) bool {
    return bolts(g) > l.mark.bolts;
}

fn driven(l: *const Level, g: *Game) bool {
    const deck = l.part(g, .deck) orelse return false;
    return g.seated != null and over(deck.position, l.mark.deck) > 1.5;
}

fn never(_: *const Level, _: *Game) bool {
    return false;
}

// the cart as it should be

/// Where the deck is once it is locked, level; before that, where it should go.
fn frame(l: *const Level, g: *const Game) v.Pose {
    const deck = l.part(g, .deck) orelse return build;
    if (loose(g, deck.id)) return build;
    return .{ .position = deck.position, .rotation = v.yaw(seat.heading(deck.rotation)) };
}

/// Makes the cart anew as the steps up to `last` leave it.
fn rebuild(l: *Level, g: *Game, last: usize) !void {
    const at = frame(l, g);
    seat.leave(g);
    g.dropAll();
    g.state.cancel();
    g.sim.locked = 0;
    l.waiting = null;
    for (std.enums.values(Tag)) |tag| {
        if (supply(tag).at == null) continue;
        if (l.part(g, tag)) |p| g.doc.removePart(g.gpa, p.id);
        l.ids.set(tag, 0);
    }
    const made = steps[basics.len .. last + 1];
    for (made) |s| for (s.needs) |tag| {
        if (l.ids.get(tag) == 0) l.ids.set(tag, try g.doc.addPart(g.gpa, make(tag, onCart(tag, at))));
    };
    for (made) |s| for (s.goals) |goal| switch (goal) {
        .fixed => |tags| for (tags) |tag| try g.doc.weld(g.gpa, l.ids.get(.deck), l.ids.get(tag)),
        .locked => g.sim.locked = l.ids.get(.deck),
        .unlocked => g.sim.locked = 0,
        else => {},
    };
    try g.sync();
    for (made) |s| for (s.goals) |goal| switch (goal) {
        .joined => |j| if (j.kind == .belt) try stringBelt(l, g, j.a, j.b) else try prefabs.link(g, j.kind, l.ids.get(j.a), l.ids.get(j.b)),
        else => {},
    };
    try g.sync();
    g.wakeAll();
    for (g.undos.items) |u| g.gpa.free(u);
    g.undos.clearRetainingCapacity();
}

fn stringBelt(l: *const Level, g: *Game, a: Tag, b: Tag) !void {
    const p = l.part(g, a).?.*;
    const q = l.part(g, b).?.*;
    const across = v.rotate(q.rotation, .{ 0, 1, 0 });
    const side = v.dot(v.sub(q.position, p.position), across);
    _ = try tools.connect(g, .belt, .{ .part = p.id, .point = v.add(p.position, v.scale(across, side)), .normal = across }, .{ .part = q.id, .point = q.position, .normal = across });
}

// the screen

pub const card_width = 960;
pub const card_height = 540;
const screen_width = 1.92;
pub const Button = enum { skip, restart, leave };
const Placed = struct { x: f32, w: f32, label: []const u8 };
const button_top = 436;
const buttons = std.enums.directEnumArray(Button, Placed, 0, .{
    .skip = .{ .x = 40, .w = 270, .label = "Skip step" },
    .restart = .{ .x = 345, .w = 270, .label = "Start again" },
    .leave = .{ .x = 650, .w = 270, .label = "Leave" },
});

fn rectOf(button: Button) ui.Rect {
    const b = buttons[@backingInt(button)];
    return .{ .x = b.x, .y = button_top, .w = b.w, .h = 72 };
}

pub const Card = struct {
    pose: v.Pose = .{},
    /// The button the ray is on.
    hover: ?Button = null,

    pub fn geometry(c: *const Card) ui.Geometry {
        return .{ .pose = c.pose, .width = card_width, .height = card_height, .unit = screen_width / @as(f32, card_width) };
    }
    /// The world point of the middle of a button.
    pub fn point(c: *const Card, button: Button) v.Vec3 {
        return c.geometry().world(rectOf(button).centre(), 0);
    }
    pub fn hovered(c: *const Card, _: *const Game) ?ui.Rect {
        return if (c.hover) |b| rectOf(b) else null;
    }
};

fn offered(l: *const Level, button: Button) bool {
    return button != .skip or !l.finished();
}

/// The screen is on the front of the TV, wherever that is.
pub fn place(g: *Game) void {
    const l = g.lesson orelse return;
    const tv = l.propPart(g, .tv) orelse return;
    g.card.pose = v.compose(tv.pose(), .{ .position = .{ 0, 0, tv.size[2] / 2 + 0.004 } });
}

/// Distance to the screen along a ray, unless something is in front of it.
pub fn ray(g: *Game, origin: v.Vec3, direction: v.Vec3) ?f32 {
    const c = &g.card;
    c.hover = null;
    const l = g.lesson orelse return null;
    // the right trigger drives
    if (g.seated != null) return null;
    const hit = c.geometry().hit(origin, direction) orelse return null;
    if (g.sim.world.raycast(origin, v.scale(direction, hit.distance), .world)) |blocker| if (blocker.distance < hit.distance) return null;
    for (std.enums.values(Button)) |button| {
        if (offered(l, button) and rectOf(button).grown(16).has(hit.at)) c.hover = button;
    }
    return hit.distance;
}

pub fn press(g: *Game) !void {
    const button = g.card.hover orelse return;
    g.pressed = g.time;
    g.pulse(input.right, 0.4, 0.02);
    switch (button) {
        .restart => g.request = .restart,
        .leave => g.request = .leave,
        .skip => try advance(g),
    }
}

pub fn render(g: *const Game, c: *ui.Canvas) void {
    const l = g.lesson orelse return;
    const card = &g.card;
    card.geometry().begin(c);
    c.inWorld();
    ui.background(c, card_width, card_height);
    var left: f32 = 40;
    if (!l.finished()) {
        c.box(.{ .x = 40, .y = 28, .w = 120, .h = 56 }, 28, ui.accent);
        c.print(.{ .at = .{ 100, 56 }, .size = 34, .color = ui.white, .string = "", .bold = true, .anchor = .center, .width = 116 }, "{d}/{d}", .{ l.step + 1, steps.len - 1 });
        left = 184;
        const done = @as(f32, @floatFromInt(l.step)) / (steps.len - 1);
        c.box(.{ .x = 40, .y = 102, .w = card_width - 80, .h = 8 }, 4, ui.line);
        c.box(.{ .x = 40, .y = 102, .w = (card_width - 80) * done, .h = 8 }, 4, ui.accent);
    }
    c.text(.{ .at = .{ left, 56 }, .size = 50, .color = ui.ink, .string = l.current().name, .bold = true, .width = card_width - left - 40 });
    for (l.current().text, 0..) |string, i| c.text(.{ .at = .{ 40, 160 + 62 * @as(f32, @floatFromInt(i)) }, .size = 44, .color = ui.ink, .string = string, .width = card_width - 80 });
    for (std.enums.values(Button)) |button| {
        if (!offered(l, button)) continue;
        ui.labelled(c, rectOf(button), buttons[@backingInt(button)].label, 38, .{ .hover = card.hover == button, .down = ui.pressing(g) });
    }
}

/// The part to make glow: what waits on the pad, else the lever while something is to be had from it.
pub fn glowing(g: *const Game) u32 {
    const l = g.lesson orelse return 0;
    if (l.waiting) |tag| return l.ids.get(tag);
    return if (wanted(l, g) != null) l.props.get(.lever) else 0;
}

/// An arrow over what glows, the ring on the pad, the ring to walk to and outlines of where cart parts go.
pub fn draw(g: *Game) void {
    const l = g.lesson orelse return;
    const view = &g.view;
    const look = draw_mod.glow(.{ 0.15, 1, 0.55 }, 1.6);
    view.at(mesh.torus, .{ .position = v.add(padPose(l, g).position, .{ 0, 0.03, 0 }) }, .{ 0.7, 0.04, 0.7 }, look);
    if (g.seated != null or l.finished()) return;
    if (g.doc.part(glowing(g))) |p| {
        const above = v.extents(p.rotation, p.half())[1] + 0.25 + 0.025 * @sin(g.time * 3);
        view.at(mesh.cone, .{ .position = v.add(p.position, .{ 0, above, 0 }), .rotation = .{ 1, 0, 0, 0 } }, .{ 0.05, 0.08, 0.05 }, look);
    }
    for (l.current().goals) |goal| if (goal == .seen and goal.seen == &arrived)
        view.at(mesh.torus, .{ .position = v.add(spot, .{ 0, 0.02, 0 }) }, .{ 0.8, 0.05, 0.8 }, look);
    if (!inCart(l.step)) return;
    var faint = look;
    faint.color[3] = 0.25;
    faint.emissive = 0.8;
    const at = frame(l, g);
    for (l.current().needs) |tag| {
        const fitted = if (l.part(g, tag)) |p| !loose(g, p.id) else false;
        if (!fitted) draw_mod.part(view, make(tag, onCart(tag, at)), faint, false);
    }
}
