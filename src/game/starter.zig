//! The starter world: a workbench, vehicles, a crane, gear demos, toys and a house with a garage.
const std = @import("std");
const v = @import("vec.zig");
const catalog = @import("catalog.zig");
const model = @import("model.zig");
const tools = @import("tools.zig");
const prefabs = @import("prefabs.zig");
const Game = @import("game.zig").Game;

const Spec = struct {
    size: ?v.Vec3 = null,
    material: ?catalog.Material = null,
    paint: u8 = 0,
    pinned: ?bool = null,
    rotation: ?v.Quat = null,
};

pub fn add(g: *Game, kind: catalog.Kind, position: v.Vec3, spec: Spec) !u32 {
    var p = model.Part.init(kind, position);
    if (spec.size) |s| p.size = s;
    if (spec.material) |m| p.material = m;
    if (spec.pinned) |x| p.pinned = x;
    if (spec.rotation) |r| p.rotation = r;
    p.paint = spec.paint;
    return g.doc.addPart(g.gpa, p);
}

fn weld(g: *Game, a: u32, b: u32) !void {
    try g.doc.weld(g.gpa, a, b);
}

fn connect(g: *Game, kind: model.JointKind, a: u32, a_point: v.Vec3, b: u32, b_point: v.Vec3, axis: v.Vec3) !u32 {
    return tools.connect(g, kind, .{ .part = a, .point = a_point, .normal = axis }, .{ .part = b, .point = b_point, .normal = axis });
}

const flat: v.Quat = v.identity;

pub fn build(g: *Game) !void {
    try workbench(g);
    try prefabs.cart(g, .{ 2.4, 0, -2.6 }, 0);
    try prefabs.mecha(g, .{ 6.2, 0, -1.6 }, 0);
    try prefabs.wishbone(g, .{ -4, 0, -2.4 }, 0);
    try platform(g, .{ -1.9, 0, -3.3 });
    try seesaw(g, .{ 0.2, 0, -4.4 });
    try fountain(g, .{ 2.6, 0, -5.2 });
    try spinner(g, .{ 4.2, 0, -5.0 });
    const home: v.Vec3 = .{ -7.5, 0, -8 };
    try prefabs.house(g, home, 0);
    // in the garage, nose to the door
    try prefabs.buggy(g, v.add(home, .{ 2.8, 0.06, -0.4 }), std.math.pi);
    try prefabs.crane(g, .{ -6, 0, 0.6 }, 0);
    try prefabs.gears(g, .{ -2.2, 0, -0.7 }, 1.1);
    // ramps to try the cart and the buggy on
    for ([_]f32{ 2.4, 6.4 }) |x| {
        _ = try add(g, .plate, .{ x, 0.16, -8 }, .{ .size = .{ 2, 0.06, 2.4 }, .material = .steel, .pinned = true, .rotation = v.axisAngle(.{ 1, 0, 0 }, 0.14) });
    }
}

fn workbench(g: *Game) !void {
    const top = try add(g, .block, .{ 0, 0.82, -1.7 }, .{ .size = .{ 1.8, 0.08, 0.7 }, .pinned = true });
    for ([_]f32{ -0.82, 0.82 }) |x| {
        for ([_]f32{ -1.98, -1.42 }) |z| {
            const leg = try add(g, .block, .{ x, 0.39, z }, .{ .size = .{ 0.08, 0.78, 0.08 }, .material = .steel });
            try weld(g, top, leg);
        }
    }
    _ = try add(g, .trashcan, .{ 1.3, 0.3, -1.45 }, .{ .pinned = true });
    const y = 0.86;
    _ = try add(g, .block, .{ -0.6, y + 0.1, -1.75 }, .{ .paint = 1 });
    _ = try add(g, .small_wheel, .{ -0.2, y + 0.05, -1.75 }, .{ .rotation = flat });
    _ = try add(g, .gear, .{ 0.2, y + 0.025, -1.75 }, .{ .rotation = flat, .material = .aluminium });
    _ = try add(g, .beam, .{ 0.35, y + 0.03, -1.5 }, .{ .size = .{ 0.7, 0.06, 0.06 }, .paint = 5 });
    _ = try add(g, .ball, .{ 0.65, y + 0.12, -1.8 }, .{ .size = .{ 0.24, 0.24, 0.24 }, .paint = 3 });
}

/// A deck on a strut and four springs' worth of stiffness, to load with weights.
fn platform(g: *Game, at: v.Vec3) !void {
    const base = try add(g, .floor, v.add(at, .{ 0, 0.04, 0 }), .{ .size = .{ 1.2, 0.08, 1.2 }, .material = .steel });
    const deck = try add(g, .plate, v.add(at, .{ 0, 0.6, 0 }), .{ .size = .{ 1.1, 0.05, 1.1 }, .paint = 3 });
    _ = try add(g, .weight, v.add(at, .{ 0.9, 0.1, 0.3 }), .{ .size = .{ 0.2, 0.2, 0.2 } });
    try g.sync();
    const id = try connect(g, .strut, base, v.add(at, .{ 0, 0.08, 0 }), deck, v.add(at, .{ 0, 0.575, 0 }), .{ 0, 1, 0 });
    const strut = g.doc.joint(id).?;
    strut.stiffness = 4000;
    strut.damping = 250;
    strut.travel = 0.4;
}

fn seesaw(g: *Game, at: v.Vec3) !void {
    const post = try add(g, .block, v.add(at, .{ 0, 0.2, 0 }), .{ .size = .{ 0.2, 0.4, 0.5 }, .material = .concrete, .pinned = true });
    const plank = try add(g, .beam, v.add(at, .{ 0, 0.44, 0 }), .{ .size = .{ 2.6, 0.06, 0.4 }, .paint = 4 });
    _ = try add(g, .block, v.add(at, .{ -1.1, 0.57, 0 }), .{ .size = .{ 0.2, 0.2, 0.2 }, .paint = 2 });
    _ = try add(g, .ball, v.add(at, .{ 1.7, 0.2, 0.5 }), .{ .size = .{ 0.36, 0.36, 0.36 }, .paint = 5 });
    try g.sync();
    const middle = v.add(at, .{ 0, 0.44, 0 });
    _ = try connect(g, .hinge, post, middle, plank, middle, .{ 0, 0, 1 });
}

/// A water tank, a pump on a switch, a valve and a nozzle on a swinging arm.
fn fountain(g: *Game, at: v.Vec3) !void {
    const tank = try add(g, .water_tank, v.add(at, .{ -0.6, 0.25, 0 }), .{});
    const pump = try add(g, .pump, v.add(at, .{ 0, 0.08, 0 }), .{ .pinned = true });
    const valve = try add(g, .valve, v.add(at, .{ 0.35, 0.06, 0 }), .{ .pinned = true });
    const post = try add(g, .block, v.add(at, .{ 0.75, 0.36, 0 }), .{ .size = .{ 0.08, 0.72, 0.08 }, .material = .steel, .pinned = true });
    const nozzle = try add(g, .nozzle, v.add(at, .{ 0.75, 0.83, 0 }), .{ .rotation = v.axisAngle(.{ 1, 0, 0 }, 0.5) });
    const battery = try add(g, .battery, v.add(at, .{ 0, 0.1, 0.45 }), .{ .paint = 5 });
    const lever = try add(g, .switch_box, v.add(at, .{ 0.4, 0.07, 0.45 }), .{ .pinned = true });
    try g.sync();
    const top = v.add(at, .{ 0.75, 0.72, 0 });
    const swing = try connect(g, .hinge, post, top, nozzle, top, .{ 1, 0, 0 });
    // stiff enough to lean back under the jet and no further
    g.doc.joint(swing).?.travel = 0.5;
    g.doc.joint(swing).?.force = 40;
    try prefabs.link(g, .hose, tank, pump);
    try prefabs.link(g, .hose, pump, valve);
    try prefabs.link(g, .hose, valve, nozzle);
    try prefabs.link(g, .wire, battery, lever);
    try prefabs.link(g, .wire, lever, pump);
}

fn spinner(g: *Game, at: v.Vec3) !void {
    const post = try add(g, .beam, v.add(at, .{ 0, 0.9, 0 }), .{ .size = .{ 0.12, 1.8, 0.12 }, .material = .steel, .pinned = true });
    const blade = try add(g, .beam, v.add(at, .{ 0, 1.7, 0.13 }), .{ .size = .{ 1.4, 0.1, 0.05 }, .paint = 1 });
    const other = try add(g, .beam, v.add(at, .{ 0, 1.7, 0.13 }), .{ .size = .{ 0.1, 1.4, 0.05 }, .paint = 6 });
    try weld(g, blade, other);
    try g.sync();
    const hub = v.add(at, .{ 0, 1.7, 0.13 });
    const id = try connect(g, .motor, post, hub, blade, hub, .{ 0, 0, 1 });
    g.doc.joint(id).?.drive = 1;
    g.doc.joint(id).?.speed = 1.5;
    const battery = try add(g, .battery, v.add(at, .{ 0, 0.1, 0.15 }), .{ .paint = 5, .pinned = true });
    const lever = try add(g, .switch_box, v.add(at, .{ 0, 1.1, 0.09 }), .{ .pinned = true });
    g.doc.part(lever).?.state = 1;
    try weld(g, post, lever);
    try prefabs.link(g, .wire, battery, lever);
    try prefabs.link(g, .wire, lever, post);
}
