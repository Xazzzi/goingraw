//! Parts and materials. To add a part, add a Kind and its row in `parts`; draw.zig handles the look.
const std = @import("std");
const v = @import("vec.zig");
const scene = @import("../render/scene.zig");
const pattern = scene.pattern;

pub const Material = enum(u8) { wood, steel, aluminium, rubber, concrete, brick, glass, plastic, lead, plywood, polycarbonate, drywall };

pub const MaterialInfo = struct {
    name: []const u8,
    /// kg/m3
    density: f32,
    friction: f32,
    /// Per kg.
    price: f32,
    /// Strength in MPa: typical figures, along the grain for wood, yield in compression for metals.
    compression: f32,
    tension: f32,
    look: scene.Material,
};

pub fn material(m: Material) MaterialInfo {
    return switch (m) {
        .wood => .{ .name = "Wood", .density = 600, .friction = 0.6, .price = 2, .compression = 40, .tension = 80, .look = .{ .color = .{ 0.42, 0.23, 0.1, 1 }, .roughness = 0.55, .pattern = pattern.wood } },
        .steel => .{ .name = "Steel", .density = 7850, .friction = 0.45, .price = 3, .compression = 250, .tension = 400, .look = .{ .color = .{ 0.55, 0.57, 0.6, 1 }, .metallic = 1, .roughness = 0.4, .pattern = pattern.brushed_metal } },
        .aluminium => .{ .name = "Aluminium", .density = 2700, .friction = 0.45, .price = 6, .compression = 276, .tension = 310, .look = .{ .color = .{ 0.85, 0.86, 0.88, 1 }, .metallic = 1, .roughness = 0.3, .pattern = pattern.brushed_metal } },
        .rubber => .{ .name = "Rubber", .density = 1100, .friction = 1.2, .price = 5, .compression = 30, .tension = 20, .look = .{ .color = .{ 0.025, 0.025, 0.028, 1 }, .roughness = 0.85, .pattern = pattern.rubber } },
        .concrete => .{ .name = "Concrete", .density = 2400, .friction = 0.8, .price = 0.15, .compression = 30, .tension = 3, .look = .{ .color = .{ 0.42, 0.41, 0.39, 1 }, .roughness = 0.9, .pattern = pattern.concrete } },
        .brick => .{ .name = "Brick", .density = 1900, .friction = 0.8, .price = 0.4, .compression = 20, .tension = 2, .look = .{ .color = .{ 0.4, 0.11, 0.06, 1 }, .roughness = 0.85, .pattern = pattern.brick } },
        .glass => .{ .name = "Glass", .density = 2500, .friction = 0.4, .price = 4, .compression = 1000, .tension = 45, .look = .{ .color = .{ 0.35, 0.55, 0.6, 0.22 }, .roughness = 0.04, .pattern = pattern.glass } },
        .plastic => .{ .name = "Plastic", .density = 950, .friction = 0.5, .price = 4, .compression = 25, .tension = 30, .look = .{ .color = .{ 0.75, 0.74, 0.7, 1 }, .roughness = 0.5 } },
        .lead => .{ .name = "Lead", .density = 11340, .friction = 0.5, .price = 5, .compression = 12, .tension = 17, .look = .{ .color = .{ 0.22, 0.23, 0.27, 1 }, .metallic = 1, .roughness = 0.6 } },
        .plywood => .{ .name = "Plywood", .density = 600, .friction = 0.55, .price = 1.8, .compression = 31, .tension = 31, .look = .{ .color = .{ 0.55, 0.36, 0.17, 1 }, .roughness = 0.65, .pattern = pattern.wood } },
        .polycarbonate => .{ .name = "Polycarbonate", .density = 1200, .friction = 0.4, .price = 7, .compression = 80, .tension = 65, .look = .{ .color = .{ 0.55, 0.65, 0.75, 0.3 }, .roughness = 0.1, .pattern = pattern.glass } },
        .drywall => .{ .name = "Drywall", .density = 700, .friction = 0.7, .price = 0.6, .compression = 3, .tension = 1, .look = .{ .color = .{ 0.6, 0.58, 0.53, 1 }, .roughness = 0.95 } },
    };
}

pub const Paint = struct { name: []const u8, color: [3]f32, roughness: f32 = 0.3, pattern: f32 = pattern.plain };

/// Paint changes the look only. 0 is bare material. Add at the end: saves hold the index.
pub const paints = [_]Paint{
    .{ .name = "No paint", .color = .{ 0, 0, 0 } },
    .{ .name = "Red", .color = .{ 0.55, 0.02, 0.015 } },
    .{ .name = "Orange", .color = .{ 0.8, 0.22, 0.01 } },
    .{ .name = "Yellow", .color = .{ 0.8, 0.55, 0.02 } },
    .{ .name = "Green", .color = .{ 0.03, 0.3, 0.08 } },
    .{ .name = "Blue", .color = .{ 0.02, 0.12, 0.45 } },
    .{ .name = "White", .color = .{ 0.75, 0.74, 0.7 } },
    .{ .name = "Black", .color = .{ 0.02, 0.02, 0.022 } },
    .{ .name = "Plaster", .color = .{ 0.72, 0.66, 0.52 }, .roughness = 0.9 },
    .{ .name = "Sage", .color = .{ 0.22, 0.34, 0.22 }, .roughness = 0.85 },
    .{ .name = "Sky", .color = .{ 0.24, 0.42, 0.6 }, .roughness = 0.85 },
    .{ .name = "Tiles", .color = .{ 0.62, 0.66, 0.66 }, .roughness = 0.15, .pattern = pattern.tiles },
    .{ .name = "Planks", .color = .{ 0.4, 0.2, 0.08 }, .roughness = 0.45, .pattern = pattern.planks },
    .{ .name = "Purple", .color = .{ 0.18, 0.02, 0.35 } },
    .{ .name = "Pink", .color = .{ 0.8, 0.09, 0.3 } },
    .{ .name = "Cyan", .color = .{ 0.01, 0.4, 0.55 } },
};

/// A panel of a standard size: `size` is length, thickness and width.
pub const Sheet = struct { name: []const u8, material: Material, size: v.Vec3 };

pub const sheets = [_]Sheet{
    .{ .name = "Plywood 6mm", .material = .plywood, .size = .{ 1.22, 0.006, 0.61 } },
    .{ .name = "Plywood 12mm", .material = .plywood, .size = .{ 2.44, 0.012, 1.22 } },
    .{ .name = "Plywood 18mm", .material = .plywood, .size = .{ 1.22, 0.018, 1.22 } },
    .{ .name = "Drywall 12mm", .material = .drywall, .size = .{ 2.4, 0.0125, 1.2 } },
    .{ .name = "Steel 1mm", .material = .steel, .size = .{ 2, 0.001, 1 } },
    .{ .name = "Alu 2mm", .material = .aluminium, .size = .{ 2, 0.002, 1 } },
    .{ .name = "Polycarb 4mm", .material = .polycarbonate, .size = .{ 2.05, 0.004, 1.25 } },
    .{ .name = "Glass 6mm", .material = .glass, .size = .{ 1, 0.006, 1 } },
    .{ .name = "Rubber 3mm", .material = .rubber, .size = .{ 1, 0.003, 1 } },
};

pub const Kind = enum(u8) {
    beam,
    plate,
    block,
    rod,
    pipe,
    ball,
    wheel,
    small_wheel,
    gear,
    wall,
    floor,
    roof,
    window,
    door,
    seat,
    weight,
    engine,
    tank,
    knuckle,
    battery,
    switch_box,
    button,
    lamp,
    alternator,
    water_tank,
    pump,
    valve,
    nozzle,
    claw,
    gable,
    hip,
    step,
    fence,
    railing,
    trashcan,
    sheet,
    pulley,
    rack,
    worm,
    lever,
    sensor,
    timer,
    relay,
    port,
    bearing,
    collar,
};

/// Round parts have their axis along local Y.
pub const Form = enum { box, cylinder, sphere };

pub const Info = struct {
    name: []const u8,
    form: Form = .box,
    /// Full extents in local axes; round parts: diameter, length, diameter.
    size: v.Vec3,
    material: Material,
    /// The share of the box that is material: hollow sections and tyres weigh less than solid ones.
    fill: f32 = 1,
    /// What it costs on top of its material: the works of a mechanism.
    works: f32 = 0,
    /// The local axis that a drag with the spawn tool stretches.
    stretch: ?u2 = null,
    auto_weld: bool = true,
    /// Building parts stay where they are put.
    anchored: bool = false,
    rotation: v.Quat = v.identity,
    /// Made by a building tool only, so not listed with the parts.
    hidden: bool = false,
};

const half_turn: f32 = std.math.sqrt1_2;
const axis_x: v.Quat = .{ 0, 0, -half_turn, half_turn };

pub const parts = std.enums.directEnumArray(Kind, Info, 0, .{
    .beam = .{ .name = "Beam", .size = .{ 1, 0.1, 0.1 }, .material = .wood, .stretch = 0 },
    .plate = .{ .name = "Plate", .size = .{ 1, 0.03, 0.6 }, .material = .aluminium, .stretch = 0, .fill = 0.6 },
    .block = .{ .name = "Block", .size = .{ 0.2, 0.2, 0.2 }, .material = .wood },
    .rod = .{ .name = "Rod", .form = .cylinder, .size = .{ 0.04, 1, 0.04 }, .material = .steel, .stretch = 1 },
    .pipe = .{ .name = "Pipe", .form = .cylinder, .size = .{ 0.1, 1, 0.1 }, .material = .steel, .stretch = 1, .fill = 0.25 },
    .ball = .{ .name = "Ball", .form = .sphere, .size = .{ 0.3, 0.3, 0.3 }, .material = .plastic, .fill = 0.15, .auto_weld = false },
    .wheel = .{ .name = "Wheel", .form = .cylinder, .size = .{ 0.6, 0.18, 0.6 }, .material = .rubber, .fill = 0.35, .auto_weld = false, .rotation = axis_x, .works = 40 },
    .small_wheel = .{ .name = "Small wheel", .form = .cylinder, .size = .{ 0.3, 0.1, 0.3 }, .material = .rubber, .fill = 0.4, .auto_weld = false, .rotation = axis_x, .works = 20 },
    .gear = .{ .name = "Gear", .form = .cylinder, .size = .{ 0.3, 0.05, 0.3 }, .material = .steel, .fill = 0.6, .auto_weld = false, .rotation = axis_x, .works = 15 },
    .wall = .{ .name = "Wall", .size = .{ 2, 2.6, 0.16 }, .material = .brick, .stretch = 0, .fill = 0.8, .anchored = true },
    .floor = .{ .name = "Floor", .size = .{ 2, 0.1, 2 }, .material = .concrete, .stretch = 0, .anchored = true },
    .roof = .{ .name = "Roof", .size = .{ 2, 0.08, 2 }, .material = .wood, .stretch = 0, .fill = 0.5, .anchored = true },
    .window = .{ .name = "Window", .size = .{ 1.2, 1.2, 0.04 }, .material = .glass, .stretch = 0, .anchored = true, .works = 40 },
    .door = .{ .name = "Door", .size = .{ 0.9, 2.1, 0.05 }, .material = .wood, .fill = 0.6, .auto_weld = false, .works = 60 },
    .seat = .{ .name = "Seat", .size = .{ 0.45, 0.6, 0.45 }, .material = .plastic, .fill = 0.08, .works = 60 },
    .weight = .{ .name = "Weight", .size = .{ 0.2, 0.2, 0.2 }, .material = .lead },
    .engine = .{ .name = "Engine", .size = .{ 0.4, 0.32, 0.4 }, .material = .steel, .fill = 0.1, .works = 900 },
    .tank = .{ .name = "Fuel tank", .size = .{ 0.4, 0.25, 0.3 }, .material = .plastic, .fill = 0.3, .stretch = 0, .works = 40 },
    .knuckle = .{ .name = "Knuckle", .size = .{ 0.08, 0.16, 0.08 }, .material = .steel, .auto_weld = false, .works = 30 },
    .battery = .{ .name = "Battery", .size = .{ 0.3, 0.2, 0.18 }, .material = .plastic, .works = 150 },
    .switch_box = .{ .name = "Switch", .size = .{ 0.1, 0.14, 0.05 }, .material = .plastic, .works = 8 },
    .button = .{ .name = "Button", .size = .{ 0.1, 0.1, 0.05 }, .material = .plastic, .works = 8 },
    .lamp = .{ .name = "Lamp", .form = .sphere, .size = .{ 0.18, 0.18, 0.18 }, .material = .glass, .fill = 0.05, .works = 12 },
    .alternator = .{ .name = "Alternator", .size = .{ 0.18, 0.16, 0.18 }, .material = .steel, .fill = 0.3, .works = 180 },
    .water_tank = .{ .name = "Water tank", .size = .{ 0.5, 0.5, 0.4 }, .material = .plastic, .fill = 0.1, .stretch = 0, .works = 40 },
    .pump = .{ .name = "Pump", .size = .{ 0.22, 0.16, 0.16 }, .material = .steel, .fill = 0.2, .works = 90 },
    .valve = .{ .name = "Valve", .size = .{ 0.12, 0.12, 0.12 }, .material = .steel, .fill = 0.3, .works = 25 },
    .nozzle = .{ .name = "Nozzle", .form = .cylinder, .size = .{ 0.1, 0.22, 0.1 }, .material = .aluminium, .fill = 0.4, .works = 30 },
    .claw = .{ .name = "Claw", .size = .{ 0.2, 0.12, 0.2 }, .material = .steel, .fill = 0.25, .works = 220 },
    // sloped roofs: across the ridge, rise, along the ridge
    .gable = .{ .name = "Gable roof", .size = .{ 4, 1.4, 5 }, .material = .wood, .fill = 0.2, .anchored = true, .hidden = true },
    .hip = .{ .name = "Hip roof", .size = .{ 4, 1.4, 5 }, .material = .wood, .fill = 0.2, .anchored = true, .hidden = true },
    .step = .{ .name = "Stair step", .size = .{ 1, 0.2, 0.27 }, .material = .concrete, .anchored = true, .hidden = true },
    .fence = .{ .name = "Fence", .size = .{ 2, 1, 0.08 }, .material = .wood, .fill = 0.4, .anchored = true, .hidden = true },
    .railing = .{ .name = "Railing", .size = .{ 2, 1, 0.06 }, .material = .steel, .fill = 0.1, .anchored = true, .hidden = true },
    // what is dropped into it is deleted, see trash.zig
    .trashcan = .{ .name = "Trashcan", .size = .{ 0.45, 0.6, 0.45 }, .material = .steel, .fill = 0.02, .auto_weld = false },
    // sized and made of what `sheets` says
    .sheet = .{ .name = "Sheet", .size = .{ 1.22, 0.012, 0.61 }, .material = .plywood, .hidden = true },
    // carries a belt, see belt.zig
    .pulley = .{ .name = "Pulley", .form = .cylinder, .size = .{ 0.24, 0.05, 0.24 }, .material = .aluminium, .fill = 0.6, .auto_weld = false, .rotation = axis_x, .works = 12 },
    // toothed, see gear.zig: a bar with teeth on top, and a screw that drives a gear
    .rack = .{ .name = "Rack", .size = .{ 0.6, 0.05, 0.05 }, .material = .steel, .fill = 0.8, .auto_weld = false, .works = 15 },
    // logic parts write and read the bus, see logic.zig
    .lever = .{ .name = "Lever", .size = .{ 0.1, 0.16, 0.06 }, .material = .plastic, .works = 10 },
    .sensor = .{ .name = "Sensor", .size = .{ 0.1, 0.08, 0.06 }, .material = .aluminium, .works = 25 },
    .timer = .{ .name = "Timer", .size = .{ 0.12, 0.1, 0.05 }, .material = .plastic, .works = 20 },
    .relay = .{ .name = "Relay", .size = .{ 0.1, 0.08, 0.05 }, .material = .plastic, .works = 15 },
    // a declared input or output of a blueprint, see logic.zig
    .port = .{ .name = "Port", .size = .{ 0.08, 0.08, 0.04 }, .material = .plastic, .works = 4 },
    .worm = .{ .name = "Worm", .form = .cylinder, .size = .{ 0.09, 0.2, 0.09 }, .material = .steel, .fill = 0.7, .auto_weld = false, .rotation = axis_x, .works = 25 },
    // carry and hold axles, see axle.zig: a block with a ball bearing along z, and a ring clamped on a rod
    .bearing = .{ .name = "Ball bearing", .size = .{ 0.1, 0.1, 0.05 }, .material = .steel, .fill = 0.6, .rotation = .{ 0, half_turn, 0, half_turn }, .works = 12 },
    .collar = .{ .name = "Collar nut", .form = .cylinder, .size = .{ 0.07, 0.025, 0.07 }, .material = .steel, .fill = 0.6, .auto_weld = false, .rotation = axis_x, .works = 3 },
});

pub fn info(k: Kind) *const Info {
    return &parts[@backingInt(k)];
}

/// Litres or watt-hours a part holds: an engine has a small tank of its own.
pub fn fuelCapacity(k: Kind, size: v.Vec3) f32 {
    return switch (k) {
        .engine => 2,
        .tank, .water_tank => size[0] * size[1] * size[2] * 800,
        .battery => size[0] * size[1] * size[2] * 20000,
        else => 0,
    };
}

/// Output against the catalog's size: an engine's torque, fuel use and works go by it.
pub fn power(k: Kind, size: v.Vec3) f32 {
    const full = info(k).size;
    return (size[0] * size[1] * size[2]) / (full[0] * full[1] * full[2]);
}

pub fn mass(k: Kind, m: Material, size: v.Vec3) f32 {
    const p = info(k);
    const volume = switch (p.form) {
        .box => size[0] * size[1] * size[2],
        .cylinder => std.math.pi / 4.0 * size[0] * size[0] * size[1],
        .sphere => std.math.pi / 6.0 * size[0] * size[0] * size[0],
    };
    return volume * material(m).density * p.fill;
}

pub fn price(k: Kind, m: Material, size: v.Vec3) f32 {
    return info(k).works + mass(k, m, size) * material(m).price;
}
