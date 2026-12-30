//! A showcase of meshes and materials, and the controllers of `vr`.
const std = @import("std");
const gr = @import("../gr.zig");
const math = @import("../math.zig");
const scene_types = @import("scene.zig");
const Scene = scene_types.Scene;
const Material = scene_types.Material;
const MeshId = scene_types.MeshId;
const mesh = scene_types.mesh;
const pattern = scene_types.pattern;
const Vec3 = [3]f32;

const hand_tints = [2]Vec3{ .{ 0, 0.35, 1 }, .{ 1, 0.22, 0 } };
const tau = 2.0 * std.math.pi;

const Axis = enum { x, y, z };

fn turn(axis: Axis, angle: f32) math.Mat4 {
    const c = @cos(angle);
    const s = @sin(angle);
    return switch (axis) {
        .x => .{ .{ 1, 0, 0, 0 }, .{ 0, c, s, 0 }, .{ 0, -s, c, 0 }, .{ 0, 0, 0, 1 } },
        .y => .{ .{ c, 0, -s, 0 }, .{ 0, 1, 0, 0 }, .{ s, 0, c, 0 }, .{ 0, 0, 0, 1 } },
        .z => .{ .{ c, s, 0, 0 }, .{ -s, c, 0, 0 }, .{ 0, 0, 1, 0 }, .{ 0, 0, 0, 1 } },
    };
}

fn place(position: Vec3, rotation: math.Mat4, size: Vec3) math.Mat4 {
    return math.mul(math.translate(position), math.mul(rotation, math.scale(size)));
}

const wood: Material = .{ .color = .{ 0.42, 0.23, 0.1, 1 }, .roughness = 0.55, .pattern = pattern.wood };
const steel: Material = .{ .color = .{ 0.62, 0.63, 0.65, 1 }, .metallic = 1, .roughness = 0.38, .pattern = pattern.brushed_metal };
const chrome: Material = .{ .color = .{ 0.9, 0.9, 0.92, 1 }, .metallic = 1, .roughness = 0.06 };
const brass: Material = .{ .color = .{ 0.9, 0.62, 0.24, 1 }, .metallic = 1, .roughness = 0.28 };
const rubber: Material = .{ .color = .{ 0.025, 0.025, 0.028, 1 }, .roughness = 0.85, .pattern = pattern.rubber };
const concrete: Material = .{ .color = .{ 0.42, 0.41, 0.39, 1 }, .roughness = 0.9, .pattern = pattern.concrete };
const brick: Material = .{ .color = .{ 0.4, 0.11, 0.06, 1 }, .roughness = 0.85, .pattern = pattern.brick };
const glass: Material = .{ .color = .{ 0.35, 0.55, 0.6, 0.22 }, .roughness = 0.04, .pattern = pattern.glass };
const red: Material = .{ .color = .{ 0.55, 0.02, 0.015, 1 }, .roughness = 0.22 };
const blue: Material = .{ .color = .{ 0.02, 0.12, 0.45, 1 }, .roughness = 0.35 };
const white: Material = .{ .color = .{ 0.75, 0.74, 0.7, 1 }, .roughness = 0.7 };

pub const Options = struct {
    time: f32 = 0,
    /// In stage space.
    hands: [2]gr.Hand = .{ .{}, .{} },
    world_from_stage: math.Mat4 = math.identity,
    /// Extra small parts, for measuring.
    crowd: u32 = 0,
};

pub const Demo = struct {
    gpa: std.mem.Allocator,
    draws: std.ArrayList(scene_types.Draw) = .empty,

    pub fn deinit(self: *Demo) void {
        self.draws.deinit(self.gpa);
    }

    fn add(self: *Demo, id: MeshId, model: math.Mat4, material: Material) !void {
        try self.draws.append(self.gpa, .{ .mesh = id, .instance = .{ .model = model, .material = material } });
    }

    fn box(self: *Demo, position: Vec3, size: Vec3, material: Material) !void {
        try self.add(mesh.beveled_box, place(position, math.identity, size), material);
    }

    pub fn scene(self: *Demo, options: Options) !Scene {
        self.draws.clearRetainingCapacity();
        const t = options.time;
        try self.bench(t);
        try self.house();
        try self.car(.{ 2.3, 0, -3.6 }, -0.65);
        try self.crowdOf(options.crowd, t);
        try self.hands(options);

        return .{
            .draws = self.draws.items,
            .focus = .{ 0, 0, -3 },
            .eye = math.mul(options.world_from_stage, math.translate(.{ 0, 1.6, 0 }))[3][0..3].*,
            .time = t,
            .world_from_stage = options.world_from_stage,
        };
    }

    /// A workbench with one of each mesh and a row of material samples.
    fn bench(self: *Demo, t: f32) !void {
        try self.box(.{ 0, 0.78, -2.2 }, .{ 2.6, 0.07, 0.75 }, wood);
        for ([_]f32{ -1.22, 1.22 }) |x| {
            for ([_]f32{ -2.5, -1.9 }) |z| try self.box(.{ x, 0.372, z }, .{ 0.08, 0.745, 0.08 }, steel);
        }
        const top = 0.815;
        try self.box(.{ -1.08, top + 0.09, -2.3 }, .{ 0.18, 0.18, 0.18 }, red);
        try self.add(mesh.cylinder, place(.{ -0.83, top + 0.1, -2.3 }, math.identity, .{ 0.16, 0.2, 0.16 }), brass);
        try self.add(mesh.capsule, place(.{ -0.62, top + 0.13, -2.3 }, math.identity, .{ 0.26, 0.26, 0.26 }), blue);
        try self.add(mesh.cone, place(.{ -0.41, top + 0.11, -2.3 }, math.identity, .{ 0.18, 0.22, 0.18 }), white);
        try self.add(mesh.torus, place(.{ -0.16, top + 0.13, -2.3 }, turn(.x, 1.35), .{ 0.25, 0.25, 0.25 }), chrome);
        const wheel_turn = math.mul(turn(.y, 1.15), turn(.z, tau / 4.0));
        const wheel_at = place(.{ 0.17, top + 0.18, -2.32 }, wheel_turn, .{ 0.36, 0.15, 0.36 });
        try self.add(mesh.wheel, wheel_at, rubber);
        try self.add(mesh.rim, wheel_at, steel);
        try self.add(mesh.gear, place(.{ 0.49, top + 0.14, -2.3 }, math.mul(turn(.x, tau / 4.0), turn(.y, t * 0.6)), .{ 0.28, 0.06, 0.28 }), brass);
        try self.add(mesh.spring, place(.{ 0.74, top + 0.15, -2.3 }, math.identity, .{ 0.14, 0.3 + 0.04 * @sin(t * 3), 0.14 }), red);
        try self.add(mesh.tube, place(.{ 0.96, top + 0.075, -2.28 }, turn(.z, tau / 4.0), .{ 0.15, 0.24, 0.15 }), steel);
        try self.add(mesh.sphere, place(.{ 1.18, top + 0.08, -2.3 }, math.identity, .{ 0.16, 0.16, 0.16 }), .{ .color = .{ 1, 0.55, 0.15, 1 }, .emissive = 6 });
        // metals in front, then plastics, smooth to rough
        for (0..7) |i| {
            const x = @as(f32, @floatFromInt(i)) * 0.15 - 0.45;
            const roughness = @as(f32, @floatFromInt(i)) / 6.0 * 0.9 + 0.05;
            try self.add(mesh.sphere, place(.{ x, top + 0.055, -1.96 }, math.identity, .{ 0.11, 0.11, 0.11 }), .{ .color = .{ 0.95, 0.66, 0.54, 1 }, .metallic = 1, .roughness = roughness });
            try self.add(mesh.sphere, place(.{ x, top + 0.035, -2.12 }, math.identity, .{ 0.07, 0.07, 0.07 }), .{ .color = .{ 0.03, 0.3, 0.12, 1 }, .roughness = roughness });
        }
    }

    /// Two walls of a small house with a window, a floor and a roof beam.
    fn house(self: *Demo) !void {
        try self.box(.{ 0, 0.02, -5.4 }, .{ 6, 0.04, 2.4 }, concrete);
        // back wall around a window
        try self.box(.{ -2.1, 1.5, -6.4 }, .{ 1.8, 3, 0.2 }, brick);
        try self.box(.{ 1.5, 1.5, -6.4 }, .{ 3, 3, 0.2 }, brick);
        try self.box(.{ -0.6, 0.45, -6.4 }, .{ 1.2, 0.9, 0.2 }, brick);
        try self.box(.{ -0.6, 2.6, -6.4 }, .{ 1.2, 0.8, 0.2 }, brick);
        try self.add(mesh.box, place(.{ -0.6, 1.55, -6.4 }, math.identity, .{ 1.2, 1.3, 0.02 }), glass);
        for ([_]f32{ 0.9, 2.2 }) |y| try self.box(.{ -0.6, y, -6.36 }, .{ 1.28, 0.07, 0.14 }, white);
        try self.box(.{ -3.1, 1.5, -5.4 }, .{ 0.2, 3, 2.2 }, white);
        for ([_]f32{ -3, 3 }) |x| try self.box(.{ x, 1.5, -4.35 }, .{ 0.14, 3, 0.14 }, wood);
        try self.box(.{ 0, 3.07, -4.35 }, .{ 6.3, 0.14, 0.16 }, wood);
        try self.add(mesh.beveled_box, place(.{ 0, 3.45, -5.5 }, turn(.x, 0.3), .{ 6.6, 0.08, 2.5 }), .{ .color = .{ 0.16, 0.05, 0.035, 1 }, .roughness = 0.75, .pattern = pattern.brick });
        try self.box(.{ 1.7, 1.5, -6.27 }, .{ 0.5, 0.06, 0.04 }, .{ .color = .{ 0.6, 0.8, 1, 1 }, .emissive = 5 });
    }

    fn car(self: *Demo, at: Vec3, yaw: f32) !void {
        const body = math.mul(math.translate(at), turn(.y, yaw));
        const parts = [_]struct { Vec3, Vec3, Material }{
            .{ .{ 0, 0.42, 0 }, .{ 1.7, 0.2, 0.85 }, red },
            .{ .{ -0.15, 0.66, 0 }, .{ 0.75, 0.3, 0.78 }, red },
            .{ .{ 0.25, 0.68, 0 }, .{ 0.08, 0.22, 0.72 }, glass },
            .{ .{ 0.88, 0.4, 0 }, .{ 0.08, 0.1, 0.8 }, chrome },
        };
        for (parts) |part| try self.add(mesh.beveled_box, math.mul(body, place(part[0], math.identity, part[1])), part[2]);
        for ([_]f32{ -0.55, 0.6 }) |x| {
            for ([_]f32{ -0.5, 0.5 }) |z| {
                const wheel_at = math.mul(body, place(.{ x, 0.28, z }, turn(.x, tau / 4.0), .{ 0.56, 0.2, 0.56 }));
                try self.add(mesh.wheel, wheel_at, rubber);
                try self.add(mesh.rim, wheel_at, chrome);
            }
        }
    }

    fn crowdOf(self: *Demo, count: u32, t: f32) !void {
        const kinds = [_]MeshId{ mesh.beveled_box, mesh.cylinder, mesh.sphere, mesh.gear, mesh.torus, mesh.capsule };
        const materials = [_]Material{ wood, steel, brass, red, blue, concrete };
        for (0..count) |i| {
            const column: f32 = @floatFromInt(i % 50);
            const row: f32 = @floatFromInt(i / 50);
            const position = Vec3{ (column - 24.5) * 0.15, 0.07 + 0.004 * row, -2.6 - row * 0.1 };
            const id = if (i % 97 == 0) mesh.wheel else kinds[i % kinds.len];
            try self.add(id, place(position, turn(.y, t + column), .{ 0.11, 0.11, 0.11 }), materials[(i / 3) % materials.len]);
        }
    }

    fn hands(self: *Demo, options: Options) !void {
        for (options.hands, hand_tints) |hand, tint| {
            if (hand.tracked == 0) continue;
            const brightness = 0.4 + 0.6 * hand.trigger;
            const grip = math.mul(options.world_from_stage, math.fromPose(hand.grip));
            const aim = math.mul(options.world_from_stage, math.fromPose(hand.aim));
            const color = [4]f32{ tint[0], tint[1], tint[2], 1 };
            try self.add(mesh.beveled_box, math.mul(grip, math.scale(.{ 0.05, 0.05, 0.12 })), .{ .color = color, .roughness = 0.35, .emissive = brightness });
            const ray_color: [4]f32 = if (hand.predicted != 0) color else .{ 1, 1, 1, 1 };
            try self.add(mesh.box, rayBox(grip, aim), .{ .color = ray_color, .emissive = 2 * brightness });
        }
    }
};

/// Starts in the controller box and ends 1 m along the aim pose, whose origin can lie outside the box.
fn rayBox(grip: math.Mat4, aim: math.Mat4) math.Mat4 {
    const Vec4 = @Vector(4, f32);
    const start: Vec4 = grip[3];
    const end = @as(Vec4, aim[3]) - @as(Vec4, aim[2]);
    const half: Vec4 = @splat(0.5);
    const thickness: Vec4 = @splat(0.004);
    var centre = (start + end) * half;
    centre[3] = 1;
    return .{ @as(Vec4, aim[0]) * thickness, @as(Vec4, aim[1]) * thickness, start - end, centre };
}
