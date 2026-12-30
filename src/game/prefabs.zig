//! Ready-made machines, built part by part the way a player would.
const std = @import("std");
const v = @import("vec.zig");
const catalog = @import("catalog.zig");
const model = @import("model.zig");
const tools = @import("tools.zig");
const starter = @import("starter.zig");
const building = @import("building.zig");
const drive = @import("drive.zig");
const Game = @import("game.zig").Game;

pub const add = starter.add;

/// Machines come first; from `table` on they are listed with the building pieces.
pub const Kind = enum { buggy, cart, crane, gears, mecha, wishbone, table, chair, bed, shelf, sofa, wardrobe, counter, house };

pub const Info = struct {
    name: []const u8,
    /// The floor it covers, for the preview.
    footprint: [2]f32,
    build: *const fn (g: *Game, at: v.Vec3, turn: f32) anyerror!void,
};

pub const list = std.enums.directEnumArray(Kind, Info, 0, .{
    .buggy = .{ .name = "Buggy", .footprint = .{ 1.7, 2.1 }, .build = buggy },
    .cart = .{ .name = "Cart", .footprint = .{ 1.4, 1.5 }, .build = cart },
    .crane = .{ .name = "Crane", .footprint = .{ 1.2, 1.2 }, .build = crane },
    .gears = .{ .name = "Gear train", .footprint = .{ 1.6, 0.6 }, .build = gears },
    .mecha = .{ .name = "Mecha", .footprint = .{ 1.6, 1.2 }, .build = mecha },
    .wishbone = .{ .name = "Wishbone car", .footprint = .{ 1.7, 2.0 }, .build = wishbone },
    .table = .{ .name = "Table", .footprint = .{ 1.2, 0.7 }, .build = table },
    .chair = .{ .name = "Chair", .footprint = .{ 0.42, 0.42 }, .build = chair },
    .bed = .{ .name = "Bed", .footprint = .{ 1, 2 }, .build = bed },
    .shelf = .{ .name = "Shelf", .footprint = .{ 0.9, 0.3 }, .build = shelf },
    .sofa = .{ .name = "Sofa", .footprint = .{ 1.8, 0.8 }, .build = sofa },
    .wardrobe = .{ .name = "Wardrobe", .footprint = .{ 1.2, 0.6 }, .build = wardrobe },
    .counter = .{ .name = "Kitchen unit", .footprint = .{ 1.8, 0.6 }, .build = counter },
    .house = .{ .name = "House+garage", .footprint = .{ 9.2, 5.2 }, .build = house },
});

pub fn info(kind: Kind) *const Info {
    return &list[@backingInt(kind)];
}

pub fn weld(g: *Game, a: u32, b: u32) !void {
    try g.doc.weld(g.gpa, a, b);
}

/// Wires or pipes two parts, from the first to the second.
pub fn link(g: *Game, kind: model.JointKind, a: u32, b: u32) !void {
    const from = g.doc.part(a).?.position;
    const to = g.doc.part(b).?.position;
    _ = try tools.connect(g, kind, .{ .part = a, .point = from, .normal = .{ 0, 1, 0 } }, .{ .part = b, .point = to, .normal = .{ 0, 1, 0 } });
}

pub fn connect(g: *Game, kind: model.JointKind, a: u32, a_point: v.Vec3, b: u32, b_point: v.Vec3, axis: v.Vec3) !*model.Joint {
    const id = try tools.connect(g, kind, .{ .part = a, .point = a_point, .normal = axis }, .{ .part = b, .point = b_point, .normal = axis });
    return g.doc.joint(id).?;
}

/// Turns and moves the parts made since `first`, which were built facing -Z at the origin.
pub fn settle(g: *Game, first: usize, at: v.Vec3, turn: f32) !void {
    const frame: v.Pose = .{ .position = at, .rotation = v.yaw(turn) };
    for (g.doc.parts.items[first..]) |*p| {
        p.setPose(v.compose(frame, p.pose()));
        p.version += 1;
    }
    try g.sync();
}

/// A rear-engined buggy with strut suspension and front wheel steering.
pub fn buggy(g: *Game, at: v.Vec3, turn: f32) !void {
    const first = g.doc.parts.items.len;
    const x_axis: v.Vec3 = .{ 1, 0, 0 };
    const deck = try add(g, .plate, .{ 0, 0.36, 0 }, .{ .size = .{ 0.9, 0.05, 1.9 }, .paint = 2 });
    const welded = [_]u32{
        try add(g, .seat, .{ 0, 0.685, 0.1 }, .{ .paint = 7 }),
        try add(g, .engine, .{ 0, 0.545, 0.68 }, .{}),
        try add(g, .tank, .{ 0, 0.51, -0.68 }, .{}),
        try add(g, .beam, .{ 0, 0.7, -0.74 }, .{ .size = .{ 1.2, 0.05, 0.08 }, .material = .steel, .paint = 7 }),
        try add(g, .beam, .{ 0, 0.7, 0.74 }, .{ .size = .{ 1.2, 0.05, 0.08 }, .material = .steel, .paint = 7 }),
        try add(g, .beam, .{ 0, 0.42, -0.98 }, .{ .size = .{ 0.9, 0.07, 0.07 }, .paint = 6 }),
        try add(g, .block, .{ -0.4, 0.53, -0.74 }, .{ .size = .{ 0.05, 0.3, 0.05 }, .material = .aluminium }),
        try add(g, .block, .{ 0.4, 0.53, -0.74 }, .{ .size = .{ 0.05, 0.3, 0.05 }, .material = .aluminium }),
        try add(g, .block, .{ -0.4, 0.53, 0.74 }, .{ .size = .{ 0.05, 0.3, 0.05 }, .material = .aluminium }),
        try add(g, .block, .{ 0.4, 0.53, 0.74 }, .{ .size = .{ 0.05, 0.3, 0.05 }, .material = .aluminium }),
    };
    for (welded) |p| try weld(g, deck, p);
    const engine = welded[1];
    const battery = try add(g, .battery, .{ -0.3, 0.485, -0.3 }, .{ .paint = 5 });
    const alternator = try add(g, .alternator, .{ 0.3, 0.465, 0.45 }, .{});
    try weld(g, deck, battery);
    try weld(g, deck, alternator);
    for ([4][2]f32{ .{ -1, -1 }, .{ 1, -1 }, .{ -1, 1 }, .{ 1, 1 } }) |corner| {
        const side = corner[0];
        const z = corner[1] * 0.74;
        const front = corner[1] < 0;
        const x = side * @as(f32, if (front) 0.5 else 0.58);
        const upright = try add(g, .knuckle, .{ x, 0.26, z }, .{});
        var hub = upright;
        if (front) hub = try add(g, .knuckle, .{ side * 0.62, 0.26, z }, .{});
        const wheel = try add(g, .small_wheel, .{ side * 0.77, 0.26, z }, .{ .size = .{ 0.5, 0.16, 0.5 } });
        try g.sync();
        const strut = try connect(g, .strut, deck, .{ x, 0.7, z }, upright, .{ x, 0.26, z }, x_axis);
        strut.stiffness = 14000;
        strut.damping = 1100;
        strut.travel = 0.18;
        if (front) {
            _ = try connect(g, .steer, upright, .{ x, 0.26, z }, hub, .{ side * 0.62, 0.26, z }, .{ 0, 1, 0 });
            try link(g, .wire, battery, upright);
        }
        const centre: v.Vec3 = .{ side * 0.77, 0.26, z };
        _ = try connect(g, .hinge, hub, centre, wheel, centre, x_axis);
        if (!front) _ = try connect(g, .shaft, engine, .{ side * 0.2, 0.45, 0.68 }, wheel, centre, x_axis);
    }
    try link(g, .wire, battery, deck);
    try link(g, .wire, alternator, battery);
    try link(g, .shaft, engine, alternator);
    try link(g, .hose, welded[2], engine);
    try settle(g, first, at, turn);
}

fn bound(j: *model.Joint, channel: drive.Channel, reversed: bool) *model.Joint {
    j.control = @bitCast(drive.Control{ .channel = channel, .reversed = reversed });
    return j;
}

/// A two-legged walker with a cockpit, two arms and claws.
pub fn mecha(g: *Game, at: v.Vec3, turn: f32) !void {
    const first = g.doc.parts.items.len;
    const across: v.Vec3 = .{ 1, 0, 0 };
    const up: v.Vec3 = .{ 0, 1, 0 };
    const pelvis = try add(g, .plate, .{ 0, 1.46, 0 }, .{ .size = .{ 0.95, 0.12, 0.6 }, .paint = 3 });
    const cockpit = [_]u32{
        try add(g, .seat, .{ 0, 1.82, 0.02 }, .{ .paint = 7 }),
        try add(g, .block, .{ 0, 1.62, -0.29 }, .{ .size = .{ 0.62, 0.2, 0.05 }, .material = .aluminium, .paint = 3 }),
        try add(g, .beam, .{ -0.3, 2.12, 0.33 }, .{ .size = .{ 0.06, 1.2, 0.06 }, .material = .aluminium, .paint = 7 }),
        try add(g, .beam, .{ 0.3, 2.12, 0.33 }, .{ .size = .{ 0.06, 1.2, 0.06 }, .material = .aluminium, .paint = 7 }),
        try add(g, .beam, .{ 0, 2.75, 0.33 }, .{ .size = .{ 0.66, 0.06, 0.06 }, .material = .aluminium, .paint = 7 }),
    };
    for (cockpit) |p| try weld(g, pelvis, p);
    const battery = try add(g, .battery, .{ 0, 1.67, 0.4 }, .{ .size = .{ 0.55, 0.3, 0.2 }, .paint = 5 });
    try weld(g, pelvis, battery);
    for ([_]f32{ -1, 1 }) |side| {
        const x = side * 0.3;
        const thigh = try add(g, .beam, .{ x, 1.07, 0 }, .{ .size = .{ 0.16, 0.6, 0.16 }, .material = .aluminium, .paint = 3 });
        const shin = try add(g, .beam, .{ x, 0.45, 0 }, .{ .size = .{ 0.13, 0.6, 0.13 }, .material = .aluminium, .paint = 7 });
        const foot = try add(g, .block, .{ x, 0.05, -0.03 }, .{ .size = .{ 0.4, 0.1, 0.66 }, .material = .rubber });
        const post = try add(g, .beam, .{ side * 0.42, 1.76, 0.2 }, .{ .size = .{ 0.1, 0.5, 0.1 }, .material = .aluminium, .paint = 7 });
        try weld(g, pelvis, post);
        const shoulder = try add(g, .knuckle, .{ side * 0.56, 2.0, 0.15 }, .{});
        const upper = try add(g, .beam, .{ side * 0.66, 1.78, 0.15 }, .{ .size = .{ 0.1, 0.46, 0.1 }, .material = .aluminium, .paint = 3 });
        const fore = try add(g, .beam, .{ side * 0.66, 1.55, -0.12 }, .{ .size = .{ 0.09, 0.09, 0.48 }, .material = .aluminium, .paint = 7 });
        const hand = try add(g, .claw, .{ side * 0.66, 1.55, -0.45 }, .{});
        try weld(g, fore, hand);
        try g.sync();

        const hip: v.Vec3 = .{ x, 1.38, 0 };
        const knee: v.Vec3 = .{ x, 0.76, 0 };
        const ankle: v.Vec3 = .{ x, 0.13, 0 };
        for ([_]struct { a: u32, b: u32, at: v.Vec3, force: f32 }{
            .{ .a = pelvis, .b = thigh, .at = hip, .force = 3000 },
            .{ .a = thigh, .b = shin, .at = knee, .force = 3000 },
            .{ .a = shin, .b = foot, .at = ankle, .force = 2000 },
        }) |j| bound(try connect(g, .servo, j.a, j.at, j.b, j.at, across), .gait, false).force = j.force;

        const root: v.Vec3 = .{ side * 0.56, 2.0, 0.15 };
        const swing = bound(try connect(g, .servo, post, root, shoulder, root, up), .right_x, true);
        swing.travel = 0.7;
        const top: v.Vec3 = .{ side * 0.66, 2.0, 0.15 };
        const raise = bound(try connect(g, .servo, shoulder, top, upper, top, across), .right_y, false);
        raise.travel = 1.5;
        const elbow: v.Vec3 = .{ side * 0.66, 1.55, 0.15 };
        const curl = bound(try connect(g, .servo, upper, elbow, fore, elbow, across), .grips, false);
        curl.travel = 1.3;
        for ([_]*model.Joint{ g.doc.joint(swing.id).?, g.doc.joint(raise.id).?, g.doc.joint(curl.id).? }) |j| {
            j.force = 900;
            j.speed = 1.1;
        }
        try link(g, .wire, battery, shoulder);
        try link(g, .wire, battery, upper);
    }
    try link(g, .wire, battery, pelvis);
    try settle(g, first, at, turn);
}

/// Double wishbones and rack steering in front, a chain-driven axle behind.
pub fn wishbone(g: *Game, at: v.Vec3, turn: f32) !void {
    const first = g.doc.parts.items.len;
    const across: v.Vec3 = .{ 1, 0, 0 };
    const ahead: v.Vec3 = .{ 0, 0, 1 };
    const up: v.Vec3 = .{ 0, 1, 0 };
    const sideways = v.axisAngle(.{ 0, 0, 1 }, std.math.pi / 2.0);
    const front = -0.62;
    const rear = 0.62;
    const height = 0.23;
    // where the rack runs, ahead of the kingpins
    const rack_z = front - 0.15;
    const deck = try add(g, .plate, .{ 0, 0.17, 0.02 }, .{ .size = .{ 0.36, 0.05, 1.5 }, .paint = 4 });
    const frame = [_]u32{
        try add(g, .seat, .{ 0, 0.5, 0.15 }, .{ .paint = 7 }),
        try add(g, .beam, .{ 0, 0.4, front + 0.1 }, .{ .size = .{ 0.06, 0.42, 0.06 }, .material = .steel, .paint = 7 }),
        try add(g, .beam, .{ 0, 0.6, front + 0.1 }, .{ .size = .{ 0.52, 0.05, 0.05 }, .material = .steel, .paint = 7 }),
    };
    for (frame) |p| try weld(g, deck, p);
    const battery = try add(g, .battery, .{ 0, 0.29, -0.3 }, .{ .paint = 5 });
    try weld(g, deck, battery);
    const pinion = try add(g, .gear, .{ 0, 0.26, rack_z + 0.11 }, .{ .size = .{ 0.18, 0.04, 0.18 }, .material = .aluminium, .rotation = v.identity });
    const rack = try add(g, .beam, .{ 0, 0.26, rack_z }, .{ .size = .{ 0.44, 0.04, 0.04 }, .material = .steel });
    try g.sync();
    (try connect(g, .slider, deck, .{ 0, 0.26, rack_z }, rack, .{ 0, 0.26, rack_z }, across)).travel = 0.16;
    const steer = bound(try connect(g, .steer, deck, .{ 0, 0.26, rack_z + 0.11 }, pinion, .{ 0, 0.26, rack_z + 0.11 }, up), .left_x, false);
    steer.travel = 0.55;

    for ([_]f32{ -1, 1 }) |side| {
        const lower = try add(g, .beam, .{ side * 0.375, 0.14, front }, .{ .size = .{ 0.35, 0.04, 0.09 }, .material = .steel, .paint = 1 });
        const upper = try add(g, .beam, .{ side * 0.375, 0.34, front }, .{ .size = .{ 0.35, 0.03, 0.06 }, .material = .steel, .paint = 1 });
        const upright = try add(g, .knuckle, .{ side * 0.56, height, front }, .{ .size = .{ 0.06, 0.26, 0.06 } });
        const arm = try add(g, .beam, .{ side * 0.56, 0.26, front - 0.08 }, .{ .size = .{ 0.04, 0.04, 0.16 }, .material = .steel });
        try weld(g, upright, arm);
        const wheel = try add(g, .small_wheel, .{ side * 0.72, height, front }, .{ .size = .{ 0.46, 0.14, 0.46 } });
        try g.sync();
        for ([_]struct { arm: u32, y: f32 }{ .{ .arm = lower, .y = 0.14 }, .{ .arm = upper, .y = 0.34 } }) |a| {
            const inner: v.Vec3 = .{ side * 0.2, a.y, front };
            const outer: v.Vec3 = .{ side * 0.56, a.y, front };
            _ = try connect(g, .hinge, deck, inner, a.arm, inner, ahead);
            _ = try connect(g, .ball, a.arm, outer, upright, outer, across);
        }
        const centre: v.Vec3 = .{ side * 0.72, height, front };
        _ = try connect(g, .hinge, upright, centre, wheel, centre, across);
        _ = try connect(g, .link, rack, .{ side * 0.2, 0.26, rack_z }, upright, .{ side * 0.56, 0.26, rack_z }, across);
        const spring = try connect(g, .spring, deck, .{ side * 0.24, 0.6, front + 0.08 }, lower, .{ side * 0.44, 0.15, front + 0.03 }, up);
        spring.stiffness = 14000;
        spring.damping = 900;
        spring.rest += 0.04;
    }

    const axle = try add(g, .rod, .{ 0, height, rear }, .{ .size = .{ 0.05, 1.3, 0.05 }, .rotation = sideways });
    const sprocket = try add(g, .gear, .{ 0.24, height, rear }, .{ .size = .{ 0.24, 0.03, 0.24 }, .rotation = sideways });
    try weld(g, axle, sprocket);
    for ([_]f32{ -1, 1 }) |side| {
        try weld(g, axle, try add(g, .small_wheel, .{ side * 0.72, height, rear }, .{ .size = .{ 0.46, 0.14, 0.46 } }));
    }
    const drive_sprocket = try add(g, .gear, .{ 0.24, 0.3, rear - 0.28 }, .{ .size = .{ 0.12, 0.03, 0.12 }, .rotation = sideways, .paint = 2 });
    try g.sync();
    const centre: v.Vec3 = .{ 0, height, rear };
    _ = try connect(g, .hinge, deck, centre, axle, centre, across);
    const small: v.Vec3 = .{ 0.24, 0.3, rear - 0.28 };
    const motor = bound(try connect(g, .motor, deck, small, drive_sprocket, small, across), .left_y, false);
    motor.speed = 18;
    motor.force = 130;
    _ = try connect(g, .belt, drive_sprocket, small, sprocket, .{ 0.24, height, rear }, across);
    try link(g, .wire, battery, deck);
    try settle(g, first, at, turn);
}

/// A slewing crane worked from its cab: two servo arms, a telescopic tip and a load on a rope.
pub fn crane(g: *Game, at: v.Vec3, turn: f32) !void {
    const first = g.doc.parts.items.len;
    const up: v.Vec3 = .{ 0, 1, 0 };
    const across: v.Vec3 = .{ 1, 0, 0 };
    const base = try add(g, .block, .{ 0, 0.15, 0 }, .{ .size = .{ 1.2, 0.3, 1.2 }, .material = .concrete, .pinned = true });
    const turret = try add(g, .plate, .{ 0, 0.36, 0 }, .{ .size = .{ 1.1, 0.06, 1.1 }, .paint = 3 });
    const cab = try add(g, .seat, .{ 0.34, 0.69, 0.2 }, .{ .paint = 7 });
    const mast = try add(g, .beam, .{ -0.2, 1.09, 0.2 }, .{ .size = .{ 0.14, 1.4, 0.14 }, .material = .steel, .paint = 3 });
    try weld(g, turret, cab);
    try weld(g, turret, mast);
    const boom = try add(g, .beam, .{ -0.07, 1.72, -0.7 }, .{ .size = .{ 0.1, 0.12, 2 }, .paint = 3 });
    const jib = try add(g, .beam, .{ 0.03, 1.72, -2.15 }, .{ .size = .{ 0.08, 0.09, 1.1 }, .paint = 2 });
    const tip = try add(g, .beam, .{ 0.03, 1.79, -2.45 }, .{ .size = .{ 0.05, 0.05, 0.9 }, .material = .aluminium });
    const load = try add(g, .block, .{ 0.03, 0.9, -2.85 }, .{ .paint = 1 });
    try g.sync();
    bound(try connect(g, .servo, base, .{ 0, 0.33, 0 }, turret, .{ 0, 0.33, 0 }, up), .right_x, false).force = 2500;
    const lift = bound(try connect(g, .servo, mast, .{ -0.13, 1.72, 0.2 }, boom, .{ -0.07, 1.72, 0.2 }, across), .right_y, false);
    lift.force = 3000;
    lift.travel = 1;
    lift.speed = 0.5;
    const reach = bound(try connect(g, .servo, boom, .{ -0.02, 1.72, -1.65 }, jib, .{ 0.03, 1.72, -1.65 }, across), .left_y, false);
    reach.force = 1200;
    reach.travel = 1.4;
    const slide = bound(try connect(g, .piston, jib, .{ 0.03, 1.79, -2.45 }, tip, .{ 0.03, 1.79, -2.45 }, .{ 0, 0, -1 }), .left_x, false);
    slide.force = 1500;
    slide.travel = 0.8;
    _ = try connect(g, .rope, tip, .{ 0.03, 1.77, -2.85 }, load, .{ 0.03, 1, -2.85 }, up);
    const battery = try add(g, .battery, .{ -0.3, 0.49, -0.3 }, .{ .paint = 5, .size = .{ 0.3, 0.2, 0.3 } });
    try weld(g, turret, battery);
    try g.sync();
    try link(g, .wire, battery, turret);
    try link(g, .wire, turret, boom);
    try link(g, .wire, boom, jib);
    try settle(g, first, at, turn);
}

/// An electric cart: two driven rear wheels, two steered front ones.
pub fn cart(g: *Game, at: v.Vec3, turn: f32) !void {
    const first = g.doc.parts.items.len;
    const x_axis: v.Vec3 = .{ 1, 0, 0 };
    const deck = try add(g, .plate, .{ 0, 0.27, 0 }, .{ .size = .{ 0.8, 0.06, 1.4 }, .paint = 1 });
    const driver = try add(g, .seat, .{ 0, 0.6, 0.3 }, .{ .paint = 7 });
    const nose = try add(g, .beam, .{ 0, 0.35, -0.65 }, .{ .size = .{ 0.8, 0.1, 0.1 }, .paint = 6 });
    try weld(g, deck, driver);
    try weld(g, deck, nose);
    const battery = try add(g, .battery, .{ 0, 0.4, -0.25 }, .{ .paint = 5 });
    try weld(g, deck, battery);
    for ([4][2]f32{ .{ -1, -1 }, .{ 1, -1 }, .{ -1, 1 }, .{ 1, 1 } }) |corner| {
        const front = corner[1] < 0;
        const x = corner[0] * @as(f32, if (front) 0.6 else 0.52);
        const centre: v.Vec3 = .{ x, 0.2, corner[1] * 0.5 };
        const hub_at: v.Vec3 = .{ corner[0] * 0.44, 0.2, centre[2] };
        const hub = if (front) try add(g, .knuckle, hub_at, .{}) else deck;
        const wheel = try add(g, .small_wheel, centre, .{ .size = .{ 0.4, 0.12, 0.4 } });
        try g.sync();
        if (front) _ = try connect(g, .steer, deck, hub_at, hub, hub_at, .{ 0, 1, 0 });
        const bearing = try connect(g, if (front) .hinge else .motor, hub, centre, wheel, centre, x_axis);
        if (!front) {
            // positive drive runs towards the nose
            bearing.speed = -8;
            bearing.force = 60;
        }
    }
    try link(g, .wire, battery, deck);
    try settle(g, first, at, turn);
}

/// A motor turning a gear train, and an engine shafted to a flywheel; trigger the flywheel to start it.
pub fn gears(g: *Game, at: v.Vec3, turn: f32) !void {
    const first = g.doc.parts.items.len;
    const front: v.Vec3 = .{ 0, 0, 1 };
    const facing = v.axisAngle(.{ 1, 0, 0 }, std.math.pi / 2.0);
    const board = try add(g, .block, .{ 0, 1.1, 0 }, .{ .size = .{ 1.5, 0.8, 0.05 }, .pinned = true });
    for ([_]f32{ -0.7, 0.7 }) |x| try weld(g, board, try add(g, .block, .{ x, 0.35, 0 }, .{ .size = .{ 0.07, 0.7, 0.07 }, .material = .steel }));
    var wheels: [3]u32 = undefined;
    const sizes = [3]f32{ 0.24, 0.48, 0.16 };
    const places = [3]f32{ -0.45, -0.09, 0.23 };
    const paints = [3]u8{ 1, 3, 5 };
    for (&wheels, sizes, places, paints) |*gear, size, x, paint| {
        gear.* = try add(g, .gear, .{ x, 1.15, 0.07 }, .{ .size = .{ size, 0.05, size }, .rotation = facing, .paint = paint });
    }
    const flywheel = try add(g, .small_wheel, .{ 0.55, 1.15, 0.1 }, .{ .rotation = facing, .paint = 2 });
    const motor = try add(g, .engine, .{ 0.5, 0.16, 0.25 }, .{ .pinned = true });
    const tank = try add(g, .tank, .{ 0.1, 0.125, 0.25 }, .{});
    try weld(g, motor, tank);
    const battery = try add(g, .battery, .{ -0.5, 0.8, 0.12 }, .{ .paint = 5 });
    try weld(g, board, battery);
    try g.sync();
    for (wheels, places, 0..) |gear, x, i| {
        const centre: v.Vec3 = .{ x, 1.15, 0.07 };
        const bearing = try connect(g, if (i == 0) .motor else .hinge, board, centre, gear, centre, front);
        if (i == 0) {
            bearing.drive = 1;
            bearing.speed = 2;
        }
    }
    const hub: v.Vec3 = .{ 0.55, 1.15, 0.1 };
    _ = try connect(g, .hinge, board, hub, flywheel, hub, front);
    _ = try connect(g, .shaft, motor, .{ 0.5, 0.32, 0.25 }, flywheel, .{ 0.55, 1.15, 0.2 }, front);
    try link(g, .wire, battery, board);
    try link(g, .hose, tank, motor);
    try settle(g, first, at, turn);
}

pub fn table(g: *Game, at: v.Vec3, turn: f32) !void {
    const first = g.doc.parts.items.len;
    const top = try add(g, .block, .{ 0, 0.74, 0 }, .{ .size = .{ 1.2, 0.04, 0.7 } });
    for ([_]f32{ -0.55, 0.55 }) |x| for ([_]f32{ -0.3, 0.3 }) |z| {
        try weld(g, top, try add(g, .block, .{ x, 0.36, z }, .{ .size = .{ 0.05, 0.72, 0.05 } }));
    };
    try settle(g, first, at, turn);
}

pub fn chair(g: *Game, at: v.Vec3, turn: f32) !void {
    const first = g.doc.parts.items.len;
    const base = try add(g, .block, .{ 0, 0.45, 0 }, .{ .size = .{ 0.42, 0.04, 0.42 }, .paint = 4 });
    for ([_]f32{ -0.18, 0.18 }) |x| for ([_]f32{ -0.18, 0.18 }) |z| {
        try weld(g, base, try add(g, .block, .{ x, 0.215, z }, .{ .size = .{ 0.04, 0.43, 0.04 } }));
    };
    try weld(g, base, try add(g, .block, .{ 0, 0.71, -0.19 }, .{ .size = .{ 0.42, 0.48, 0.04 }, .paint = 4 }));
    try settle(g, first, at, turn);
}

pub fn bed(g: *Game, at: v.Vec3, turn: f32) !void {
    const first = g.doc.parts.items.len;
    const frame = try add(g, .block, .{ 0, 0.15, 0 }, .{ .size = .{ 1, 0.3, 2 } });
    try weld(g, frame, try add(g, .block, .{ 0, 0.38, 0 }, .{ .size = .{ 0.96, 0.16, 1.96 }, .material = .plastic, .paint = 5 }));
    try weld(g, frame, try add(g, .block, .{ 0, 0.51, -0.75 }, .{ .size = .{ 0.6, 0.1, 0.35 }, .material = .plastic, .paint = 6 }));
    try settle(g, first, at, turn);
}

pub fn shelf(g: *Game, at: v.Vec3, turn: f32) !void {
    const first = g.doc.parts.items.len;
    const side = try add(g, .block, .{ -0.43, 0.8, 0 }, .{ .size = .{ 0.04, 1.6, 0.3 } });
    try weld(g, side, try add(g, .block, .{ 0.43, 0.8, 0 }, .{ .size = .{ 0.04, 1.6, 0.3 } }));
    for ([_]f32{ 0.1, 0.55, 1.0, 1.45 }) |y| try weld(g, side, try add(g, .block, .{ 0, y, 0 }, .{ .size = .{ 0.82, 0.03, 0.3 } }));
    try settle(g, first, at, turn);
}

pub fn sofa(g: *Game, at: v.Vec3, turn: f32) !void {
    const first = g.doc.parts.items.len;
    const base = try add(g, .block, .{ 0, 0.2, 0 }, .{ .size = .{ 1.8, 0.4, 0.8 }, .material = .plastic, .paint = 5 });
    try weld(g, base, try add(g, .block, .{ 0, 0.62, -0.3 }, .{ .size = .{ 1.8, 0.44, 0.2 }, .material = .plastic, .paint = 5 }));
    for ([_]f32{ -0.82, 0.82 }) |x| try weld(g, base, try add(g, .block, .{ x, 0.5, 0.1 }, .{ .size = .{ 0.16, 0.2, 0.6 }, .material = .plastic, .paint = 5 }));
    try settle(g, first, at, turn);
}

pub fn wardrobe(g: *Game, at: v.Vec3, turn: f32) !void {
    const first = g.doc.parts.items.len;
    const body = try add(g, .block, .{ 0, 1, 0 }, .{ .size = .{ 1.2, 2, 0.56 } });
    for ([_]f32{ -0.3, 0.3 }) |x| {
        try weld(g, body, try add(g, .block, .{ x, 1, 0.29 }, .{ .size = .{ 0.57, 1.9, 0.02 }, .paint = 6 }));
        try weld(g, body, try add(g, .block, .{ x * 0.2, 1.05, 0.315 }, .{ .size = .{ 0.02, 0.2, 0.03 }, .material = .steel }));
    }
    try settle(g, first, at, turn);
}

pub fn counter(g: *Game, at: v.Vec3, turn: f32) !void {
    const first = g.doc.parts.items.len;
    const body = try add(g, .block, .{ 0, 0.44, 0 }, .{ .size = .{ 1.8, 0.88, 0.56 }, .paint = 6 });
    try weld(g, body, try add(g, .block, .{ 0, 0.9, 0 }, .{ .size = .{ 1.82, 0.04, 0.6 }, .material = .concrete }));
    try weld(g, body, try add(g, .block, .{ -0.45, 0.925, 0 }, .{ .size = .{ 0.5, 0.01, 0.4 }, .material = .steel }));
    try weld(g, body, try add(g, .block, .{ -0.45, 1.04, -0.23 }, .{ .size = .{ 0.04, 0.22, 0.04 }, .material = .steel }));
    try weld(g, body, try add(g, .block, .{ 0.45, 0.93, 0 }, .{ .size = .{ 0.55, 0.02, 0.45 }, .material = .glass, .paint = 7 }));
    try settle(g, first, at, turn);
}

/// A room and a garage, facing +Z: doors, windows, lamps on a switch, furniture and a motor door.
pub fn house(g: *Game, at: v.Vec3, turn: f32) !void {
    const first = g.doc.parts.items.len;
    const floor = 0.06;
    for ([_][4]f32{ .{ -4, -2.5, 1, 2.5 }, .{ 1, -2.5, 4.6, 2.5 } }) |room| {
        _ = try add(g, .floor, .{ (room[0] + room[2]) / 2, floor / 2.0, (room[1] + room[3]) / 2 }, .{ .size = .{ room[2] - room[0], floor, room[3] - room[1] } });
    }
    // across the front and back, then the walls between them
    const across = [_][2]f32{ .{ -4.08, 1 }, .{ 1, 4.68 } };
    for ([_]f32{ -2.5, 2.5 }) |z| for (across) |run| {
        _ = try g.doc.addPart(g.gpa, building.wallPart(.{ run[0], floor, z }, .{ run[1], floor, z }, 0).?);
    };
    for ([_]f32{ -4, 1, 4.6 }) |x| {
        _ = try g.doc.addPart(g.gpa, building.wallPart(.{ x, floor, -2.42 }, .{ x, floor, 2.42 }, 0).?);
    }
    for ([_][2]f32{ .{ -4.1, 1 }, .{ 1, 4.7 } }) |span| {
        var roof = building.slabPart(.roof, .{ span[0], 0, -2.7 }, .{ span[1], 0, 2.7 }, floor + building.wall_height).?;
        roof.paint = 7;
        _ = try g.doc.addPart(g.gpa, roof);
    }
    // each wall is one piece to move, paint or delete
    for (g.doc.parts.items[first..]) |*part| if (part.kind == .wall or part.kind == .floor) {
        part.state = @floatFromInt(part.id);
    };
    try building.weldStatic(g, first);

    const Cut = struct { point: v.Vec3, piece: building.Piece, inward: f32 };
    for ([_]Cut{
        .{ .point = .{ -0.2, 1, 2.5 }, .piece = .door, .inward = -1 },
        .{ .point = .{ -2.5, 1.5, 2.5 }, .piece = .window, .inward = -1 },
        .{ .point = .{ -2, 1.5, -2.5 }, .piece = .window, .inward = 1 },
        // walls along Z have their local Z along world X
        .{ .point = .{ -4, 1.5, 0 }, .piece = .window, .inward = 1 },
        .{ .point = .{ 1, 1, -0.5 }, .piece = .doorway, .inward = 1 },
        .{ .point = .{ 2.8, 1, 2.5 }, .piece = .garage, .inward = -1 },
    }) |c| _ = try building.cut(g, building.wallAt(g, c.point).?, c.point, c.piece, c.inward);

    const fittings = g.doc.parts.items.len;
    const living = try add(g, .lamp, .{ -1.5, 2.57, 0 }, .{ .pinned = true });
    const garage = try add(g, .lamp, .{ 2.8, 2.57, 0 }, .{ .pinned = true });
    const lever = try add(g, .switch_box, .{ 0.55, 1.26, 2.395 }, .{ .pinned = true, .rotation = v.yaw(std.math.pi) });
    const battery = try add(g, .battery, .{ 4.2, 2.4, -2.32 }, .{ .pinned = true, .paint = 5 });
    g.doc.part(lever).?.state = 1;
    try building.weldStatic(g, fittings);
    try g.sync();
    try link(g, .wire, battery, lever);
    try link(g, .wire, lever, living);
    try link(g, .wire, lever, garage);

    // furniture stands loose, so it can be moved about
    try bed(g, .{ -3.35, floor, -1.3 }, 0);
    try table(g, .{ -1.5, floor, -1.5 }, 0);
    try chair(g, .{ -1.5, floor, -0.85 }, std.math.pi);
    try shelf(g, .{ 0.73, floor, 1.4 }, -std.math.pi / 2.0);
    try settle(g, first, at, turn);
}
