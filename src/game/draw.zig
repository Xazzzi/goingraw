//! Fills the render.Scene: parts, joint gizmos, previews, hands, rays and text boards.
const std = @import("std");
const picker = @import("picker.zig");
const ui = @import("ui.zig");
const math = @import("../math.zig");
const scene_types = @import("../render/scene.zig");
const v = @import("vec.zig");
const terrain = @import("../terrain.zig");
const catalog = @import("catalog.zig");
const model = @import("model.zig");
const sim_mod = @import("sim.zig");
const belt_mod = @import("belt.zig");
const menu = @import("menu.zig");
const browser = @import("browser.zig");
const tools = @import("tools.zig");
const input = @import("../input.zig");
const Game = @import("game.zig").Game;
const systems = @import("systems.zig");
const hud = @import("hud.zig");
const panels = @import("panels.zig");
const solid = @import("solid.zig");
const gear = @import("gear.zig");
const gizmo = @import("gizmo.zig");
const shop = @import("shop.zig");
const cut = @import("cut.zig");
const trash = @import("trash.zig");
const mirror = @import("mirror.zig");
const zoom = @import("zoom.zig");
const marks = @import("marks.zig");
const light = @import("light.zig");
const body = @import("body.zig");
const rideview = @import("rideview.zig");
const paint = @import("paint.zig");
const palette = @import("palette.zig");
const spray = @import("spray.zig");
const tutorial = @import("tutorial.zig");

const Material = scene_types.Material;
const MeshId = scene_types.MeshId;
const mesh = scene_types.mesh;
const scanner = @import("scanner.zig");
const max_draws = 16000;

/// The left column of the help board; lines in capitals head a topic.
const help_left = [_][]const u8{
    "          VR construction yard",
    " (hide this: X, World tab, Help off)",
    "",
    "Left stick: walk, turn. Right: up/down",
    " Held part: that hand's stick turns it",
    "Grip: grab. Two hands: rotate",
    " Out of reach: hold trigger, grip",
    "Trigger: use tool, press menu",
    "TOOLS: hold right grip + trigger,",
    " move to one, let go. Middle cancels",
    "SHOP: left grip + trigger",
    " Left trigger: next mode of the tool",
    " Hold it: list; point and let go",
    "Holsters: hand to hip, grip",
    "X: menu. Y: face where you look",
    "A: build (frozen) / run",
    "B: undo. The crowbar deletes",
    "Stick click: R face, L teleport",
    "",
    "DRIVE: empty hand, trigger a seat",
    " (cart, buggy, crane, wishbone car)",
    " R trigger go, L brake/back, B handbrake",
    " L stick steers, A leaves the seat",
    " L stick click: view from outside",
    "  Both grips pull that camera",
    " Sticks move servos and pistons",
    " Wrench, Bind: what moves what",
    "MECHA: sit in it (yellow walker)",
    " L stick walks and turns",
    " R stick raises and swings the arms",
    " Grips bend elbows, triggers claw",
    " Own legs: Wrench, bind to gait",
    "",
    "Build: A freezes, pick in Assets",
    "Move: Join menu, pick base then mover",
    "Engine: Shaft from engine to a wheel",
    "Steer: Steering joint on a Knuckle",
    "Gears mesh when their teeth touch",
    "Gear on a bar with a Slider: rack",
    "Belt: pick pulleys, then the first",
    " One again: other side of the belt",
    "Wrench, Tune: strength, ratio, refill",
    "Spawn: grip turns the ghost",
    "Drag the trigger to stretch parts",
    "Shop: browse, pick, see specs",
    "BLUEPRINT: Fabricator, mode Blueprint,",
    " trigger a build to save it. Assets,",
    " Blueprints: stamp it, grip turns it",
};
const help_right = [_][]const u8{
    "",
    "",
    "",
    "WIRES AND PIPES: Join menu, pick two",
    " Wire a battery to a machine's frame",
    " Touch or trigger switches and buttons",
    " Alternator: wire it, shaft it, spin it",
    " Pipe from tank to pump to nozzle",
    "",
    "HOUSE: A to freeze, X, Home or Assets",
    " Draw room: drag corner to corner",
    " Gable/Hip roof: drag over the walls",
    " Storey: 2 or 3 draws upstairs",
    " Click a wall to cut window or door",
    " Grip turns stairs, ramps and ridges",
    " Ceiling lamp: click inside a room",
    " Look tab: paint a wall or floor",
    " Grip: moves one wall (not by the",
    "  right ray with a build tool out)",
    " Grip a window or door: lift it out",
    " Crowbar on a window or door: close",
    " Crowbar on a wall: remove that wall",
    "ASSETS: trigger picks, stick pages",
    "SPRAY CAN, DECAL GUN: palette at your",
    " left. Point the right ray at it",
    " Left trigger: fill whole part, peel",
    " Wrist turns a decal, stick sizes it",
    "Lost a part? World tab, Bring back",
    "Aim at a thing to see what it lacks",
    "GRINDER: aim mid-part to cut it,",
    " twist the wrist to set the angle",
    " Edge: hold, drag to bevel, let go",
    " Beams, plates, sheets; cut rods too",
    " Aim at a seam or nail to grind it",
    "DRILL: other trigger picks the size",
    " A bearing on a hole seats a rod",
    "SHAPE (fabricator): trigger a part",
    " or joint, drag handles or use panel",
    "TRASHCAN: drop a thing in; B undoes",
    "TUTORIAL: X, World tab, Tutorial",
};
const help_size = 34;
const help_line = 42;
const help_board_width = 1720;
/// Metres per pixel of the help board.
const help_unit = 0.0016;
const help_board_height = @as(comptime_int, @max(help_left.len, help_right.len)) * help_line + 80;

/// A kept mesh of a cut or drilled part, and where the latest frame that drew it listed it.
const Built = struct { vertices: []scene_types.Vertex, indices: []u32, frame: u32 = 0, index: u32 = 0 };

pub const View = struct {
    bare: [256][4]f32 = undefined,
    gpa: std.mem.Allocator = undefined,
    cache: std.AutoHashMapUnmanaged(u64, Built) = .empty,
    /// The shapes this frame draws.
    shapes: std.ArrayList(scene_types.Shape) = .empty,
    frame: u32 = 0,
    draws: std.ArrayList(scene_types.Draw) = .empty,
    canvas: ui.Canvas = .{},
    lights: [scene_types.max_lights]scene_types.Light = undefined,
    light: light.Field = .{},
    words: paint.Words = .{},
    /// The paint block of what is drawn next.
    zoom: ?zoom.View = null,
    paint_at: u32 = 0,
    /// The id of the part drawn next.
    part_id: u32 = 0,
    /// Whether what is drawn next is UI.
    layer: scene_types.Layer = .world,

    pub fn init(view: *View, gpa: std.mem.Allocator) !void {
        view.gpa = gpa;
        try view.draws.ensureTotalCapacity(gpa, max_draws);
        try view.words.init(gpa);
    }
    pub fn deinit(view: *View, gpa: std.mem.Allocator) void {
        view.draws.deinit(gpa);
        view.words.deinit(gpa);
        view.forget();
        view.cache.deinit(gpa);
        view.shapes.deinit(gpa);
        view.light.deinit(gpa);
    }

    fn forget(view: *View) void {
        var each = view.cache.valueIterator();
        while (each.next()) |b| {
            view.gpa.free(b.vertices);
            view.gpa.free(b.indices);
        }
        view.cache.clearRetainingCapacity();
    }

    /// The mesh of a cut, bevelled or drilled part; the same geometry is made once and drawn instanced.
    fn shapeOf(view: *View, p: model.Part) !MeshId {
        var hash = std.hash.Wyhash.init(0);
        hash.update(std.mem.asBytes(&p.size));
        if (gear.toothed(p.kind)) hash.update(&.{ @backingInt(p.kind), @backingInt(p.gear), @bitCast(p.angle), p.starts });
        if (gear.toothed(p.kind)) hash.update(std.mem.asBytes(&p.module));
        hash.update(std.mem.sliceAsBytes(p.cuts()));
        hash.update(std.mem.sliceAsBytes(p.chamfers()));
        hash.update(std.mem.sliceAsBytes(p.drilled()));
        const key = hash.final();
        try view.shapes.ensureUnusedCapacity(view.gpa, 1);
        const found = view.cache.getPtr(key) orelse made: {
            var vertices: std.ArrayList(scene_types.Vertex) = .empty;
            defer vertices.deinit(view.gpa);
            var indices: std.ArrayList(u32) = .empty;
            defer indices.deinit(view.gpa);
            try if (gear.toothed(p.kind)) gear.mesh(p, view.gpa, &vertices, &indices) else solid.mesh(p, view.gpa, &vertices, &indices);
            try view.cache.ensureUnusedCapacity(view.gpa, 1);
            const points = try view.gpa.dupe(scene_types.Vertex, vertices.items);
            errdefer view.gpa.free(points);
            view.cache.putAssumeCapacity(key, .{ .vertices = points, .indices = try view.gpa.dupe(u32, indices.items) });
            break :made view.cache.getPtr(key).?;
        };
        if (found.frame == view.frame) return scene_types.custom(found.index);
        found.frame = view.frame;
        found.index = @intCast(view.shapes.items.len);
        view.shapes.appendAssumeCapacity(.{ .key = key, .vertices = found.vertices, .indices = found.indices });
        return scene_types.custom(view.shapes.items.len - 1);
    }

    pub fn add(view: *View, id: MeshId, model_matrix: math.Mat4, look: Material) void {
        if (view.draws.items.len == max_draws) return;
        var placed = model_matrix;
        if (view.zoom) |z| {
            for (0..3) |i| {
                for (0..3) |k| placed[i][k] *= z.factor;
                placed[3][i] = z.pivot[i] + (placed[3][i] - z.pivot[i]) * z.factor;
            }
        }
        view.draws.appendAssumeCapacity(.{ .mesh = id, .instance = .{ .model = placed, .material = look, .paint = view.paint_at, .part = view.part_id }, .layer = view.layer });
    }

    pub fn at(view: *View, id: MeshId, pose: v.Pose, size: v.Vec3, look: Material) void {
        view.add(id, v.matrix(pose, size), look);
    }

    /// A round bar from `a` to `b`, or any mesh that lies along Y.
    pub fn bar(view: *View, id: MeshId, a: v.Vec3, b: v.Vec3, thickness: f32, look: Material) void {
        const span = v.sub(b, a);
        const length = v.length(span);
        if (length < 1e-4) return;
        view.at(id, .{ .position = v.scale(v.add(a, b), 0.5), .rotation = v.fromTo(.{ 0, 1, 0 }, span) }, .{ thickness, length, thickness }, look);
    }
};

pub fn glow(color: [3]f32, strength: f32) Material {
    return .{ .color = .{ color[0], color[1], color[2], 1 }, .roughness = 0.4, .emissive = strength };
}

pub fn lookOf(p: model.Part) Material {
    var look = catalog.material(p.material).look;
    if (p.paint != 0) {
        const c = catalog.paints[p.paint].color;
        look = .{ .color = .{ c[0], c[1], c[2], look.color[3] }, .roughness = catalog.paints[p.paint].roughness, .pattern = catalog.paints[p.paint].pattern };
    }
    return look;
}

fn tinted(look: Material, tint: [3]f32, share: f32) Material {
    var out = look;
    for (0..3) |i| out.color[i] += (tint[i] - out.color[i]) * share;
    out.emissive += share;
    return out;
}

fn local(pose: v.Pose, offset: v.Vec3) v.Pose {
    return .{ .position = v.apply(pose, offset), .rotation = pose.rotation };
}

/// The soft edge round the box of a part.
pub fn outline(view: *View, p: model.Part, color: [3]f32, fade: f32) void {
    if (fade <= 0) return;
    var edge = glow(color, 1.2);
    edge.color[3] = 0.6 * fade;
    var half = p.half();
    for (&half) |*h| h.* += 0.006;
    for (0..3) |k| for (0..4) |i| {
        var from: v.Vec3 = undefined;
        from[k] = -half[k];
        from[(k + 1) % 3] = half[(k + 1) % 3] * @as(f32, if (i & 1 == 0) -1 else 1);
        from[(k + 2) % 3] = half[(k + 2) % 3] * @as(f32, if (i & 2 == 0) -1 else 1);
        var to = from;
        to[k] = half[k];
        view.bar(mesh.cylinder, v.apply(p.pose(), from), v.apply(p.pose(), to), 0.004, edge);
    };
}

/// A bar along the bottom front of a tank that shows how full it is.
fn level(view: *View, p: model.Part, color: [3]f32) void {
    const share = p.fuel / @max(catalog.fuelCapacity(p.kind, p.size), 1e-3);
    if (share <= 0.01) return;
    const height = p.size[1] * 0.8 * @min(share, 1);
    view.at(mesh.box, local(p.pose(), .{ -p.size[0] * 0.3, -p.size[1] * 0.4 + height / 2, p.size[2] / 2 }), .{ 0.03, height, 0.012 }, glow(color, 1.2));
}

pub fn part(view: *View, p: model.Part, look: Material, on: bool) void {
    const pose = p.pose();
    const s = p.size;
    const steel = catalog.material(.steel).look;
    var trim = if (look.color[3] < 1) look else steel;
    trim.emissive = look.emissive;
    if (p.shaped()) {
        const id = view.shapeOf(p) catch return view.at(mesh.box, pose, s, look);
        return view.at(id, pose, .{ 1, 1, 1 }, look);
    }
    switch (p.kind) {
        .trashcan => {
            var bin = look;
            if (p.paint == 0 and look.color[3] == 1) bin.color = .{ 0.03, 0.12, 0.06, 1 };
            view.at(mesh.tube, pose, s, bin);
            view.at(mesh.cylinder, local(pose, .{ 0, -s[1] / 2 + 0.01, 0 }), .{ s[0] * 0.9, 0.02, s[2] * 0.9 }, bin);
            view.at(mesh.torus, local(pose, .{ 0, s[1] / 2, 0 }), .{ s[0] * 1.18, s[0] * 0.2, s[2] * 1.18 }, trim);
        },
        .rod => view.at(mesh.cylinder, pose, s, look),
        .weight => {
            view.at(mesh.beveled_box, pose, s, look);
            view.at(mesh.torus, local(pose, .{ 0, s[1] / 2, 0 }), @splat(s[0] * 0.5), trim);
        },
        .pipe => view.at(mesh.tube, pose, s, look),
        .ball => view.at(mesh.sphere, pose, s, look),
        .wheel, .small_wheel => {
            // tyres stay black when painted
            var tyre = catalog.material(p.material).look;
            var rim = if (p.paint != 0) lookOf(p) else steel;
            if (look.color[3] < 1) {
                tyre = look;
                rim = look;
            }
            tyre.emissive = look.emissive;
            rim.emissive = look.emissive;
            view.at(mesh.wheel, pose, s, tyre);
            view.at(mesh.rim, pose, s, rim);
        },
        // the built-in mesh is the standard gear of 20 straight teeth
        .gear, .rack, .worm => {
            if (p.kind == .gear and p.gear == .spur and p.angle == 0 and gear.teeth(p) == 20) return view.at(mesh.gear, pose, s, look);
            const id = view.shapeOf(p) catch return view.at(mesh.box, pose, s, look);
            view.at(id, pose, .{ 1, 1, 1 }, look);
        },
        .pulley => {
            view.at(mesh.cylinder, pose, .{ s[0] * 0.82, s[1] * 0.6, s[2] * 0.82 }, look);
            for ([_]f32{ -0.4, 0.4 }) |y| view.at(mesh.cylinder, local(pose, .{ 0, s[1] * y, 0 }), .{ s[0] * 0.97, s[1] * 0.2, s[2] * 0.97 }, look);
            // a bar across each face shows it turn
            view.at(mesh.beveled_box, pose, .{ s[0] * 0.72, s[1] * 1.1, s[2] * 0.12 }, trim);
        },
        .window => {
            view.at(mesh.box, pose, .{ s[0], s[1], s[2] * 0.3 }, look);
            const frame: Material = .{ .color = .{ 0.7, 0.69, 0.65, 1 }, .roughness = 0.6, .emissive = look.emissive * 0.2 };
            for ([_]f32{ -1, 1 }) |side| {
                view.at(mesh.beveled_box, local(pose, .{ 0, side * (s[1] / 2 - 0.035), 0 }), .{ s[0], 0.07, s[2] }, frame);
                view.at(mesh.beveled_box, local(pose, .{ side * (s[0] / 2 - 0.035), 0, 0 }), .{ 0.07, s[1], s[2] }, frame);
            }
        },
        .door => {
            view.at(mesh.beveled_box, pose, s, look);
            // a garage door has no knob
            if (s[0] < 2) view.at(mesh.sphere, local(pose, .{ s[0] * 0.36, 0, 0 }), .{ 0.07, 0.07, s[2] + 0.08 }, trim);
        },
        .seat => {
            view.at(mesh.beveled_box, local(pose, .{ 0, -s[1] * 0.35, 0 }), .{ s[0], s[1] * 0.3, s[2] }, look);
            view.at(mesh.beveled_box, local(pose, .{ 0, s[1] * 0.15, s[2] * 0.38 }), .{ s[0], s[1] * 0.7, s[2] * 0.24 }, look);
        },
        .beam, .plate, .block, .wall, .floor, .roof, .knuckle, .step, .sheet => view.at(mesh.beveled_box, pose, s, look),
        .gable => gable(view, p, look),
        .fence => posts(view, p, look, 0.16, .{ 0.09, 0.02 }, &.{ -0.2, 0.3 }),
        .railing => posts(view, p, look, 0.5, .{ 0.035, 0.035 }, &.{0.47}),
        .hip => hip(view, p, look),
        .engine => {
            view.at(mesh.beveled_box, local(pose, .{ 0, -s[1] * 0.18, 0 }), .{ s[0], s[1] * 0.64, s[2] }, look);
            for ([_]f32{ -0.24, 0.24 }) |x| view.at(mesh.cylinder, local(pose, .{ s[0] * x, s[1] * 0.32, 0 }), .{ s[0] * 0.38, s[1] * 0.36, s[0] * 0.38 }, trim);
            var cap = glow(.{ 0.8, 0.1, 0.02 }, 0.2);
            cap.color[3] = look.color[3];
            view.at(mesh.beveled_box, local(pose, .{ 0, s[1] * 0.52, 0 }), .{ s[0] * 0.9, s[1] * 0.08, s[2] * 0.3 }, cap);
            // the crankshaft, where shafts couple
            view.at(mesh.cylinder, .{ .position = v.apply(pose, .{ 0, -0.18 * s[1], 0 }), .rotation = v.mul(pose.rotation, v.axisAngle(.{ 0, 0, 1 }, std.math.pi / 2.0)) }, .{ 0.05, s[0] + 0.06, 0.05 }, trim);
        },
        .battery => {
            view.at(mesh.beveled_box, pose, s, look);
            for ([_]f32{ -0.3, 0.3 }) |x| view.at(mesh.cylinder, local(pose, .{ s[0] * x, s[1] * 0.55, 0 }), .{ 0.03, 0.03, 0.03 }, trim);
            level(view, p, .{ 0.1, 1, 0.2 });
        },
        .switch_box => {
            view.at(mesh.beveled_box, pose, s, look);
            const tilt: f32 = if (p.state > 0.5) 0.5 else -0.5;
            const lever: v.Pose = .{ .position = v.apply(pose, .{ 0, 0, s[2] * 0.7 }), .rotation = v.mul(pose.rotation, v.axisAngle(.{ 1, 0, 0 }, tilt)) };
            view.at(mesh.beveled_box, lever, .{ s[0] * 0.25, s[1] * 0.55, s[2] * 0.6 }, if (p.state > 0.5) glow(.{ 0.1, 1, 0.2 }, 1) else trim);
        },
        .button => {
            view.at(mesh.beveled_box, pose, .{ s[0], s[1], s[2] * 0.6 }, look);
            const out: f32 = if (on) 0.25 else 0.55;
            view.at(mesh.cylinder, .{ .position = v.apply(pose, .{ 0, 0, s[2] * out }), .rotation = v.mul(pose.rotation, v.axisAngle(.{ 1, 0, 0 }, std.math.pi / 2.0)) }, .{ s[0] * 0.6, s[2] * 0.6, s[1] * 0.6 }, glow(.{ 0.9, 0.05, 0.02 }, if (on) 2 else 0.3));
        },
        .lever => {
            view.at(mesh.beveled_box, pose, .{ s[0], s[1], s[2] * 0.5 }, look);
            const tilt: f32 = 0.6 - 1.2 * p.state;
            const turn = v.mul(pose.rotation, v.axisAngle(.{ 1, 0, 0 }, tilt));
            const root = v.apply(pose, .{ 0, 0, s[2] * 0.3 });
            const tip = v.add(root, v.rotate(turn, .{ 0, 0, 0.1 }));
            view.bar(mesh.cylinder, root, tip, 0.016, trim);
            view.at(mesh.sphere, .{ .position = tip }, @splat(0.035), glow(.{ 0.9, 0.05, 0.02 }, 0.2 + p.state));
        },
        .sensor => {
            view.at(mesh.beveled_box, pose, s, look);
            view.at(mesh.sphere, local(pose, .{ 0, 0, s[2] / 2 }), .{ s[1] * 0.6, s[1] * 0.6, s[1] * 0.4 }, glow(.{ 0.1, 0.5, 1 }, 1));
        },
        .timer => {
            view.at(mesh.beveled_box, pose, s, look);
            view.at(mesh.cylinder, .{ .position = v.apply(pose, .{ 0, 0, s[2] * 0.55 }), .rotation = v.mul(pose.rotation, v.axisAngle(.{ 1, 0, 0 }, std.math.pi / 2.0)) }, .{ s[1] * 0.75, s[2] * 0.2, s[1] * 0.75 }, trim);
        },
        .port => {
            view.at(mesh.beveled_box, pose, s, look);
            view.at(mesh.torus, .{ .position = v.apply(pose, .{ 0, 0, s[2] / 2 }), .rotation = v.mul(pose.rotation, v.axisAngle(.{ 1, 0, 0 }, std.math.pi / 2.0)) }, @splat(s[0] * 0.5), glow(if (@import("logic.zig").inOf(p) != .none) .{ 0.1, 1, 0.3 } else .{ 1, 0.6, 0.05 }, 1));
        },
        .bearing => {
            view.at(mesh.beveled_box, pose, s, look);
            for ([_]f32{ -0.5, 0.5 }) |z| view.at(mesh.torus, .{ .position = v.apply(pose, .{ 0, 0, s[2] * z }), .rotation = v.mul(pose.rotation, v.axisAngle(.{ 1, 0, 0 }, std.math.pi / 2.0)) }, @splat(s[0] * 0.7), trim);
        },
        .collar => {
            view.at(mesh.cylinder, pose, s, look);
            // its screw stands out while loose
            view.at(mesh.cylinder, .{ .position = v.apply(pose, .{ 0, 0, s[2] * @as(f32, if (p.state != 0) 0.6 else 0.48) }), .rotation = v.mul(pose.rotation, v.axisAngle(.{ 1, 0, 0 }, std.math.pi / 2.0)) }, .{ s[1] * 0.6, s[2] * 0.2, s[1] * 0.6 }, trim);
        },
        .relay => {
            view.at(mesh.beveled_box, pose, s, look);
            for ([_]f32{ -0.25, 0.25 }) |x| view.at(mesh.cylinder, local(pose, .{ s[0] * x, s[1] * 0.55, 0 }), .{ 0.015, 0.02, 0.015 }, trim);
        },
        .lamp => {
            var bulb = if (on) glow(.{ 1, 0.82, 0.5 }, 9) else look;
            bulb.color[3] = if (on) 1 else @min(look.color[3], 0.5);
            view.at(mesh.sphere, pose, s, bulb);
            view.at(mesh.cylinder, local(pose, .{ 0, s[1] * 0.45, 0 }), .{ s[0] * 0.55, s[1] * 0.3, s[2] * 0.55 }, trim);
        },
        .alternator => {
            view.at(mesh.cylinder, .{ .position = pose.position, .rotation = v.mul(pose.rotation, v.axisAngle(.{ 0, 0, 1 }, std.math.pi / 2.0)) }, .{ s[1], s[0], s[2] }, look);
            view.at(mesh.gear, .{ .position = v.apply(pose, .{ s[0] * 0.55, 0, 0 }), .rotation = v.mul(pose.rotation, v.axisAngle(.{ 0, 0, 1 }, std.math.pi / 2.0)) }, .{ s[1] * 0.6, s[0] * 0.15, s[2] * 0.6 }, trim);
        },
        .water_tank => {
            var blue = look;
            if (p.paint == 0 and look.color[3] == 1) blue.color = .{ 0.04, 0.18, 0.5, 1 };
            view.at(mesh.beveled_box, pose, s, blue);
            view.at(mesh.cylinder, local(pose, .{ 0, s[1] / 2, 0 }), .{ 0.1, 0.05, 0.1 }, trim);
            level(view, p, .{ 0.2, 0.7, 1 });
        },
        .pump => {
            view.at(mesh.beveled_box, local(pose, .{ -s[0] * 0.15, 0, 0 }), .{ s[0] * 0.7, s[1], s[2] }, look);
            view.at(mesh.cylinder, .{ .position = v.apply(pose, .{ s[0] * 0.33, 0, 0 }), .rotation = v.mul(pose.rotation, v.axisAngle(.{ 0, 0, 1 }, std.math.pi / 2.0)) }, .{ s[1] * 0.9, s[0] * 0.34, s[2] * 0.9 }, if (on) glow(.{ 0.2, 0.6, 1 }, 1) else trim);
        },
        .valve => {
            view.at(mesh.cylinder, .{ .position = pose.position, .rotation = v.mul(pose.rotation, v.axisAngle(.{ 0, 0, 1 }, std.math.pi / 2.0)) }, .{ s[1] * 0.7, s[0], s[2] * 0.7 }, look);
            const turn: f32 = if (p.state > 0.5) 0 else std.math.pi / 2.0;
            const handle: v.Pose = .{ .position = v.apply(pose, .{ 0, s[1] * 0.55, 0 }), .rotation = v.mul(pose.rotation, v.yaw(turn)) };
            view.at(mesh.beveled_box, handle, .{ s[0] * 1.3, s[1] * 0.14, s[2] * 0.22 }, glow(if (p.state > 0.5) .{ 0.1, 0.8, 0.2 } else .{ 0.9, 0.1, 0.02 }, 0.8));
        },
        .nozzle => {
            view.at(mesh.cylinder, local(pose, .{ 0, -s[1] * 0.15, 0 }), .{ s[0], s[1] * 0.7, s[2] }, look);
            view.at(mesh.cone, local(pose, .{ 0, s[1] * 0.35, 0 }), .{ s[0], s[1] * 0.3, s[2] }, trim);
        },
        .claw => {
            view.at(mesh.beveled_box, local(pose, .{ 0, 0, s[2] * 0.2 }), .{ s[0], s[1], s[2] * 0.6 }, look);
            const open: f32 = if (p.state > 0.5) 0.2 else 0.52;
            for ([_]f32{ -1, 1 }) |side| {
                view.at(mesh.beveled_box, local(pose, .{ side * s[0] * open, 0, -s[2] * 0.45 }), .{ s[0] * 0.16, s[1] * 0.6, s[2] * 0.9 }, trim);
                view.at(mesh.beveled_box, local(pose, .{ side * s[0] * (open - 0.12), 0, -s[2] * 0.9 }), .{ s[0] * 0.28, s[1] * 0.6, s[2] * 0.14 }, trim);
            }
        },
        .tank => {
            var red = look;
            if (p.paint == 0 and look.color[3] == 1) red.color = .{ 0.5, 0.04, 0.02, 1 };
            view.at(mesh.beveled_box, pose, s, red);
            view.at(mesh.cylinder, local(pose, .{ s[0] * 0.3, s[1] / 2, 0 }), .{ 0.07, 0.05, 0.07 }, trim);
            level(view, p, .{ 1, 0.6, 0.05 });
        },
    }
}

/// Uprights about `every` metres apart, held by rails at the given shares of the height.
fn posts(view: *View, p: model.Part, look: Material, every: f32, post: [2]f32, rails: []const f32) void {
    const pose = p.pose();
    const length, const height, const depth = p.size;
    const gaps: usize = @intFromFloat(std.math.clamp(@round(length / every), 1, 80));
    for (0..gaps + 1) |i| {
        const x = (length - post[0]) * (@as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(gaps)) - 0.5);
        view.at(mesh.beveled_box, local(pose, .{ x, 0, 0 }), .{ post[0], height, post[1] }, look);
    }
    for (rails) |y| view.at(mesh.beveled_box, local(pose, .{ 0, y * height, 0 }), .{ length, 0.06, depth * 0.7 }, look);
}

/// The underside of a roof is the ceiling of the room below it.
fn ceiling(view: *View, p: model.Part, look: Material) void {
    var plaster: Material = .{ .color = .{ 0.7, 0.68, 0.62, look.color[3] }, .roughness = 0.9 };
    plaster.emissive = look.emissive;
    view.at(mesh.box, local(p.pose(), .{ 0, -p.size[1] / 2, 0 }), .{ p.size[0] - 0.02, 0.012, p.size[2] - 0.02 }, plaster);
}

/// Brick (or `state` paint) triangles under two slopes that overhang the walls.
fn gable(view: *View, p: model.Part, look: Material) void {
    const pose = p.pose();
    const w, const h, const l = p.size;
    var fill = catalog.material(.brick).look;
    if (p.state > 0) fill = lookOf(.{ .kind = .wall, .material = .brick, .paint = @intFromFloat(p.state), .size = p.size });
    fill.color[3] = look.color[3];
    fill.emissive = look.emissive;
    view.at(mesh.prism, pose, p.size, fill);
    ceiling(view, p, look);
    const over = 0.25;
    const slope = std.math.atan2(h, w / 2);
    const length = (w / 2 + over) / @cos(slope);
    for ([_]f32{ -1, 1 }) |side| {
        const turn = v.axisAngle(.{ 0, 0, 1 }, -side * slope);
        const middle: v.Vec3 = .{ side * (w / 2 + over) / 2, h / 2 - length * @sin(slope) / 2, 0 };
        const up = v.rotate(turn, .{ 0, 0.04, 0 });
        view.at(mesh.box, .{ .position = v.apply(pose, v.add(middle, up)), .rotation = v.mul(pose.rotation, turn) }, .{ length + 0.02, 0.08, l + 2 * over }, look);
    }
}

fn hip(view: *View, p: model.Part, look: Material) void {
    const pose = p.pose();
    const w, const h, const l = p.size;
    const ridge = @max(l - w, 0);
    const end = (l - ridge) / 2;
    ceiling(view, p, look);
    if (ridge > 0.01) view.at(mesh.prism, pose, .{ w, h, ridge }, look);
    for ([_]f32{ 1, -1 }) |side| {
        const turned: v.Quat = v.mul(pose.rotation, v.yaw(if (side > 0) 0 else std.math.pi));
        view.at(mesh.hip_end, .{ .position = v.apply(pose, .{ 0, 0, side * (ridge + end) / 2 }), .rotation = turned }, .{ w, h, end }, look);
    }
}

/// One-point joints are drawn and can be aimed at while building.
pub fn jointsShown(g: *const Game) bool {
    return g.seated == null and (g.frozen or g.tool == .joint or g.tool == .delete or g.tool == .tune or g.tool == .bind or g.tool == .shape);
}

fn jointColor(kind: model.JointKind) [3]f32 {
    return switch (kind) {
        .hinge => .{ 0.05, 0.6, 0.8 },
        .shaft => .{ 0.3, 0.3, 0.35 },
        .steer => .{ 0.1, 0.2, 1 },
        .servo => .{ 1, 0.05, 0.5 },
        .motor => .{ 1, 0.4, 0.02 },
        .ball => .{ 0.6, 0.15, 0.8 },
        .slider => .{ 0.1, 0.7, 0.2 },
        .piston => .{ 0.9, 0.8, 0.05 },
        .fixed => .{ 0.7, 0.7, 0.7 },
        .spring, .strut, .link, .rope => .{ 0.6, 0.05, 0.02 },
        .wire => .{ 0.9, 0.6, 0.05 },
        .hose => .{ 0.3, 0.5, 0.6 },
        .belt => .{ 0.3, 0.3, 0.35 },
    };
}

pub const Path = struct {
    points: [9]v.Vec3 = undefined,
    len: usize = 0,

    fn length(p: Path) f32 {
        var total: f32 = 0;
        for (1..p.len) |i| total += v.distance(p.points[i - 1], p.points[i]);
        return total;
    }
    /// The point a share `t` of the way along.
    pub fn at(p: Path, t: f32) v.Vec3 {
        var left = p.length() * t;
        for (1..p.len) |i| {
            const step = v.distance(p.points[i - 1], p.points[i]);
            if (left <= step and step > 0) return v.add(p.points[i - 1], v.scale(v.sub(p.points[i], p.points[i - 1]), left / step));
            left -= step;
        }
        return p.points[p.len - 1];
    }
};

/// Where a cable or pipe runs: straight along walls between anchored parts, else hanging.
pub fn path(g: *const Game, j: model.Joint) Path {
    const a, const b = sim_mod.Sim.anchors(&g.doc, j);
    var out: Path = .{};
    if (g.sim.anchoredPart(&g.doc, j.a) and g.sim.anchoredPart(&g.doc, j.b)) {
        const top = @max(a[1], b[1]);
        out.points[0..5].* = .{ a, .{ a[0], top, a[2] }, .{ b[0], top, a[2] }, .{ b[0], top, b[2] }, b };
        out.len = 5;
        return out;
    }
    const sag = @min(0.2, v.distance(a, b) * 0.08);
    for (&out.points, 0..) |*p, i| {
        const t = @as(f32, @floatFromInt(i)) / 8;
        p.* = v.add(a, v.scale(v.sub(b, a), t));
        p[1] = @max(p[1] - sag * 4 * t * (1 - t), @min(terrain.height(p[0], p[2]) + 0.02, @min(a[1], b[1])));
    }
    out.len = 9;
    return out;
}

fn cable(g: *Game, j: model.Joint, index: usize, points: [2]v.Vec3, aimed: bool) void {
    const view = &g.view;
    const n = &g.networks;
    const a, const b = points;
    const hose = j.kind == .hose;
    const fluid = if (hose) n.flow[index] else .none;
    var look: Material = .{ .color = .{ 0.015, 0.015, 0.018, 1 }, .roughness = 0.6 };
    if (hose) look = .{ .color = switch (fluid) {
        .none => .{ 0.22, 0.24, 0.26, 1 },
        .fuel => .{ 0.55, 0.3, 0.02, 1 },
        .water => .{ 0.03, 0.2, 0.55, 1 },
    }, .metallic = 0.5, .roughness = 0.35 };
    const live = !hose and n.generation == g.sim.generation and
        if (g.doc.index(j.a)) |i| n.live[i] else false;
    const live_b = live and if (g.doc.index(j.b)) |i| n.live[i] else false;
    if (live_b) look = .{ .color = .{ 0.6, 0.35, 0.02, 1 }, .emissive = 0.35, .roughness = 0.6 };
    if (aimed) look = glow(jointColor(j.kind), 3);
    const run = path(g, j);
    for (1..run.len) |i| view.bar(mesh.cylinder, run.points[i - 1], run.points[i], if (hose) 0.045 else 0.014, look);
    for (points) |p| view.at(mesh.sphere, .{ .position = p }, @splat(if (hose) 0.06 else 0.03), look);
    if (fluid == .none) return;
    // beads run the way the fluid goes
    const count: usize = @max(2, @min(10, @as(usize, @intFromFloat(v.distance(a, b) * 3))));
    for (0..count) |i| {
        const t = @mod((@as(f32, @floatFromInt(i)) + g.time * 3) / @as(f32, @floatFromInt(count)), 1.0);
        view.at(mesh.sphere, .{ .position = run.at(t) }, @splat(0.065), glow(if (fluid == .water) .{ 0.3, 0.7, 1 } else .{ 1, 0.7, 0.1 }, 1.5));
    }
}

fn jets(g: *Game) void {
    const view = &g.view;
    for (g.doc.parts.items, 0..) |p, i| {
        if (p.kind != .nozzle or !g.networks.jet[i]) continue;
        const out = v.rotate(p.rotation, .{ 0, 1, 0 });
        const mouth = v.apply(p.pose(), .{ 0, p.size[1] / 2, 0 });
        for (0..24) |k| {
            const t = @mod(@as(f32, @floatFromInt(k)) / 24.0 + g.time * 2, 1.0) * 0.5;
            const spread: f32 = @floatFromInt(k % 5);
            var at = v.add(mouth, v.scale(out, t * 7));
            at[0] += (spread - 2) * t * 0.3;
            at[2] += (@as(f32, @floatFromInt(k % 3)) - 1) * t * 0.4;
            at[1] = @max(at[1] - 4.9 * t * t, terrain.height(at[0], at[2]) + 0.02);
            view.at(mesh.sphere, .{ .position = at }, @splat(0.03 + t * 0.06), .{ .color = .{ 0.3, 0.6, 0.9, 0.55 }, .roughness = 0.1, .emissive = 0.3 });
        }
    }
}

/// A damper body and its rod inside a coil, with an eye at each end.
fn coilover(view: *View, ends: [2]v.Vec3, width: f32, coil: Material) void {
    const metal = catalog.material(.steel).look;
    const middle = v.add(ends[0], v.scale(v.sub(ends[1], ends[0]), 0.55));
    view.bar(mesh.cylinder, ends[0], middle, width * 0.45, catalog.material(.aluminium).look);
    view.bar(mesh.cylinder, middle, ends[1], width * 0.22, metal);
    view.bar(mesh.spring, ends[0], ends[1], width, coil);
    for (ends) |end| view.at(mesh.sphere, .{ .position = end }, @splat(width * 0.5), metal);
}

/// The band of a belt round its pulleys, with links that travel as it runs.
fn belt(view: *View, run: belt_mod.Path, travelled: f32, look: Material) void {
    for (0..run.len) |i| {
        view.bar(mesh.cylinder, run.spans[i][0], run.spans[i][1], 0.016, look);
        const arc = run.arcs[i];
        const pieces: usize = @intFromFloat(@ceil(run.wrap(i) / 0.35));
        for (0..pieces) |k| {
            const step = arc.sweep / @as(f32, @floatFromInt(pieces));
            const from = arc.start + step * @as(f32, @floatFromInt(k));
            view.bar(mesh.cylinder, run.on(i, from), run.on(i, from + step), 0.016, look);
        }
    }
    const length = run.length();
    const links: usize = @intFromFloat(std.math.clamp(length / 0.09, 2, 96));
    const pitch = length / @as(f32, @floatFromInt(links));
    for (0..links) |i| view.at(mesh.beveled_box, .{ .position = run.at(travelled + pitch * @as(f32, @floatFromInt(i))) }, @splat(0.026), catalog.material(.steel).look);
}

/// A belt is drawn whole, by the joint that stands for it.
fn strung(g: *Game, id: u32, aimed: u32) void {
    const b = belt_mod.of(&g.doc, id) orelse return;
    if (b.head() != id) return;
    const state = g.sim.jointState(id);
    var look = catalog.material(.rubber).look;
    if (state) |s| if (s.slip > 0) {
        look = glow(.{ 1, 0.25, 0.02 }, 0.8);
    };
    if (std.mem.indexOfScalar(u32, b.spans[0..b.count], aimed) != null) look = glow(jointColor(.belt), 3);
    belt(&g.view, belt_mod.path(&g.doc, &b), if (state) |s| s.run else 0, look);
}

fn joint(g: *Game, index: usize, j: model.Joint, aimed: bool) void {
    const view = &g.view;
    const points = sim_mod.Sim.anchors(&g.doc, j);
    const lit: f32 = if (aimed) 3 else 0.7;
    const look = glow(jointColor(j.kind), lit);
    const metal = catalog.material(.steel).look;
    // a bolt's pivot shows as the bolt
    if (@import("fasten.zig").pivot(j) or @import("axle.zig").derived(j)) return;
    switch (j.kind) {
        .wire, .hose => cable(g, j, index, points, aimed),
        .spring, .strut => coilover(view, points, if (j.kind == .strut) 0.13 else 0.09, if (aimed) look else .{ .color = .{ 0.55, 0.03, 0.02, 1 }, .metallic = 0.6, .roughness = 0.35 }),
        .belt => strung(g, j.id, if (g.hands[input.right].aim.what == .joint) g.hands[input.right].aim.joint else 0),
        .link => {
            view.bar(mesh.cylinder, points[0], points[1], 0.03, if (aimed) look else metal);
            for (points) |p| view.at(mesh.sphere, .{ .position = p }, @splat(0.055), metal);
        },
        .shaft => {
            view.bar(mesh.cylinder, points[0], points[1], 0.035, if (aimed) look else metal);
            // the ends turn with what drives them
            var spin: f32 = 0;
            if (g.sim.bearingOf(g.sim.bodyOf(&g.doc, j.b))) |c| spin = if (g.doc.joint(c.id)) |x| x.offset else 0;
            const along = v.fromTo(.{ 0, 1, 0 }, v.sub(points[1], points[0]));
            for (points) |p| view.at(mesh.beveled_box, .{ .position = p, .rotation = v.mul(along, v.yaw(spin)) }, .{ 0.07, 0.05, 0.07 }, look);
            // universal joints
            if (j.wrap == 1) for (points) |p| view.at(mesh.torus, .{ .position = p, .rotation = v.mul(along, v.yaw(spin)) }, @splat(0.11), metal);
        },
        .rope => view.bar(mesh.cylinder, points[0], points[1], 0.015, if (aimed) look else catalog.material(.rubber).look),
        else => {
            if (!jointsShown(g)) return;
            const axis = v.normalize(sim_mod.Sim.jointAxis(&g.doc, j));
            // long enough to poke out of what it joins
            var length: f32 = 0.24;
            if (g.doc.part(j.b)) |p| length = @max(length, 2 * v.dot(v.extents(p.rotation, p.half()), .{ @abs(axis[0]), @abs(axis[1]), @abs(axis[2]) }) + 0.1);
            if (j.kind == .slider or j.kind == .piston) length = @max(j.travel, 0.2);
            const half = v.scale(axis, length / 2);
            if (j.kind != .ball and j.kind != .fixed) view.bar(mesh.cylinder, v.sub(points[0], half), v.add(points[0], half), 0.022, look);
            const turned = v.mul(v.fromTo(.{ 0, 1, 0 }, axis), v.yaw(j.offset));
            switch (j.kind) {
                .hinge, .motor, .steer, .servo => view.at(mesh.torus, .{ .position = v.add(points[0], half), .rotation = turned }, @splat(0.09), look),
                .fixed => view.at(mesh.beveled_box, .{ .position = points[0] }, @splat(0.06), look),
                else => view.at(mesh.sphere, .{ .position = points[0] }, @splat(0.07), look),
            }
            if (j.kind == .motor or j.kind == .piston) view.at(mesh.cone, .{ .position = v.add(points[0], v.scale(half, 1.25)), .rotation = v.fromTo(.{ 0, 1, 0 }, v.scale(axis, if (j.drive < 0) -1 else 1)) }, .{ 0.05, 0.07, 0.05 }, glow(jointColor(j.kind), if (j.drive == 0) 0.2 else 2));
        },
    }
}

fn previews(g: *Game) void {
    const view = &g.view;
    const h = g.hands[input.right];
    const s = g.state;
    if (s.ghost) |ghost| {
        var look = lookOf(ghost);
        look.color[3] = 0.4;
        look.emissive = 0.6;
        look.pattern = 0;
        part(view, ghost, look, false);
    }
    if (g.tool == .spawn) if (s.stamp) |frame| if (s.blueprint) |number| if (g.library.find(number)) |made| {
        for (made.preview) |p| {
            var ghost = p;
            ghost.setPose(v.compose(frame, p.pose()));
            var look = lookOf(ghost);
            look.color[3] = 0.4;
            look.emissive = 0.6;
            look.pattern = 0;
            view.paint_at = view.words.add(&made.layers, ghost, ghost.pose(), 1, null);
            part(view, ghost, look, false);
            view.paint_at = 0;
        }
    };
    if (g.tool != .joint and g.tool != .weld) return;
    const marker = glow(.{ 1, 0.9, 0.1 }, 3);
    if (g.tool == .joint and s.joint == .belt) return draft(g, marker);
    if (s.pick) |pick| view.at(mesh.sphere, .{ .position = pick.point }, @splat(0.05), marker);
    if (h.aim.what != .part and h.aim.what != .ground) return;
    if (g.tool != .joint) return;
    view.at(mesh.sphere, .{ .position = h.aim.point }, @splat(0.035), marker);
    if (model.jointInfo(s.joint).two_points) {
        if (s.pick) |pick| view.bar(mesh.cylinder, pick.point, h.aim.point, 0.012, marker);
        return;
    }
    // the axis the joint would get
    var at = h.aim.point;
    var axis = if (s.pick) |pick| pick.normal else h.aim.normal;
    if (h.aim.what == .part) if (g.doc.part(h.aim.part)) |p| if (catalog.info(p.kind).form == .cylinder) {
        at = p.position;
        axis = v.rotate(p.rotation, .{ 0, 1, 0 });
    };
    view.bar(mesh.cylinder, v.sub(at, v.scale(axis, 0.3)), v.add(at, v.scale(axis, 0.3)), 0.012, marker);
}

/// The belt as it would be with the pulley pointed at.
fn draft(g: *Game, marker: Material) void {
    var s = g.state;
    const h = g.hands[input.right];
    var count = s.pulley_count;
    for (s.pulleys[0..count]) |p| {
        if (g.doc.index(p.part) == null) return;
        g.view.at(mesh.sphere, .{ .position = p.point }, @splat(0.05), marker);
    }
    if (h.aim.what != .part) {
        if (count < 2) return;
    } else {
        g.view.at(mesh.sphere, .{ .position = h.aim.point }, @splat(0.035), marker);
        const known = for (s.pulleys[0..count]) |p| {
            if (p.part == h.aim.part) break true;
        } else false;
        if (!known and count < s.pulleys.len) {
            s.pulleys[count] = .{ .part = h.aim.part, .point = h.aim.point, .normal = h.aim.normal };
            count += 1;
        }
    }
    if (count < 2) return;
    const b = belt_mod.draft(&g.doc, s.pulleys[0..count], s.flips);
    belt(&g.view, belt_mod.path(&g.doc, &b), 0, marker);
}

fn hands(g: *Game) void {
    const view = &g.view;
    const tints = [2]v.Vec3{ .{ 0, 0.35, 1 }, .{ 1, 0.22, 0 } };
    for (g.hands, tints, 0..) |h, tint, i| {
        if (!h.tracked) continue;
        const pointing = i == 1;
        const tool = if (pointing) hud.shown(g) else null;
        // the pointing hands have a whole ray: the right one and the one with the tool
        if (h.hold != null or (!pointing and h.aim.what == .nothing) or (pointing and g.ring.open)) continue;
        if (g.seated != null and h.aim.what != .menu) continue;
        // these have their lasers
        if (pointing and h.aim.what != .menu and (g.tool == .cut or g.tool == .drill)) continue;
        const direction = v.rotate(h.aim_pose.rotation, .{ 0, 0, -1 });
        // an empty hand shows its reach, not all that lies behind it
        const short = g.emptyHanded(i) and (h.aim.what == .nothing or h.aim.what == .ground);
        const length = if (short) @min(g.reachOf(i), h.aim.distance) else if (h.aim.what == .nothing) 1.0 else h.aim.distance;
        const end = v.add(h.aim_pose.position, v.scale(direction, length));
        view.layer = if (h.aim.what == .menu) .pointer else .world;
        defer view.layer = .world;
        // the left ray only shows what the grip would take
        const reach = if (pointing or h.held_for > 0.2) length else @min(length, 0.4);
        const from = if (tool) |kind| v.apply(hud.toolPose(g, kind), hud.tipOf(kind)) else h.aim_pose.position;
        const stop = v.add(h.aim_pose.position, v.scale(direction, reach));
        // none when what is aimed at is nearer than the tip
        if (v.dot(v.sub(stop, from), direction) > 0) view.bar(mesh.cylinder, from, stop, 0.003, glow(tint, 1.5));
        if (h.aim.what != .nothing and pointing and !short) view.at(mesh.sphere, .{ .position = end }, @splat(0.008 + 0.004 * length), glow(.{ 1, 1, 1 }, 2));
    }
}

fn dashboard(g: *Game, buffer: []u8) []const u8 {
    var fuel: f32 = 0;
    var full: f32 = 0;
    var charge: f32 = 0;
    var cells: f32 = 0;
    for (g.doc.parts.items) |p| if (p.kind == .battery and g.machine.has(g.sim.bodyOf(&g.doc, p.id))) {
        charge += p.fuel;
        cells += catalog.fuelCapacity(p.kind, p.size);
    };
    const power: u32 = if (cells == 0) 0 else @intFromFloat(@round(100 * charge / cells));
    for (g.doc.parts.items) |p| if (p.kind == .engine or p.kind == .tank) {
        if (!g.machine.has(g.sim.bodyOf(&g.doc, p.id))) continue;
        fuel += p.fuel;
        full += catalog.fuelCapacity(p.kind, p.size);
    };
    const speed = @round(@abs(g.speed) * 3.6);
    if (full == 0) return std.fmt.bufPrint(buffer, "{d} km/h  batt {d}%", .{ speed, power }) catch "?";
    return std.fmt.bufPrint(buffer, "{d} km/h  fuel {d}%  batt {d}%", .{ speed, @round(100 * fuel / full), power }) catch "?";
}

pub fn helpGeometry() ui.Geometry {
    return .{ .pose = menu.facing(.{ -1.55, 2.1, -2.6 }, .{ 0, 1.6, 0 }), .width = help_board_width, .height = help_board_height, .unit = help_unit };
}

fn helpBoard(g: *const Game, c: *ui.Canvas) void {
    panels.apply(g, .help, helpGeometry()).begin(c);
    panels.layer(g, .help, c);
    ui.background(c, help_board_width, help_board_height);
    for ([_][]const []const u8{ &help_left, &help_right }, 0..) |lines, side| {
        const x: f32 = 48 + @as(f32, @floatFromInt(side)) * (help_board_width / 2);
        for (lines, 0..) |string, row| {
            const trimmed = std.mem.trimStart(u8, string, " ");
            if (trimmed.len == 0) continue;
            const colon = std.mem.indexOfScalar(u8, string, ':') orelse 0;
            const topic = colon > 2 and for (string[0..colon]) |letter| {
                if (std.ascii.isLower(letter)) break false;
            } else true;
            const indent: f32 = if (string[0] == ' ') 24 else 0;
            c.text(.{ .at = .{ x + indent, 56 + help_line * @as(f32, @floatFromInt(row)) }, .size = help_size, .color = if (topic or row == 0) ui.accent_down else ui.ink, .string = trimmed, .bold = topic or row == 0, .width = help_board_width / 2 - 72 - indent });
        }
    }
}

/// A line above the right hand: what a tool says, a message, or what the aimed thing lacks.
fn noteBoard(g: *Game, c: *ui.Canvas) void {
    const h = g.hands[1];
    var dash: [48]u8 = undefined;
    const aimed: ?[]const u8 = if (g.seated != null) null else switch (h.aim.what) {
        .part => if (g.tool == .scan) scanner.status(g, h.aim.part, &dash) else systems.status(g, h.aim.part, &dash),
        .joint => @import("logic.zig").busStatus(g, h.aim.joint, &dash),
        else => null,
    };
    const live = shop.note(g);
    const note: []const u8 = if (live.len > 0 and (g.state.cut != null or g.state.grind != null or g.state.bevel != null or g.state.bore != null)) live else if (g.time < g.message_until) g.message[0..g.message_len] else if (g.seated != null) dashboard(g, &dash) else if (live.len > 0) live else aimed orelse g.clock.label();
    if (!h.tracked or note.len == 0 or g.ring.open) return;
    const geometry: ui.Geometry = .{ .pose = menu.facing(v.add(h.grip.position, .{ 0, 0.17, 0 }), g.head.position), .width = 1200, .height = 72 };
    geometry.begin(c);
    c.text(.{ .at = .{ 600, 36 }, .size = 32, .color = ui.ink, .string = note, .anchor = .center, .bold = g.frozen, .width = 1150, .backdrop = ui.glass });
}

fn boards(g: *Game) []const scene_types.ui.Board {
    const c = &g.view.canvas;
    c.clear();
    if (g.help) helpBoard(g, c);
    if (g.menu.open) g.menu.render(g, c);
    if (g.browser.open) g.browser.render(g, c);
    gizmo.render(g, c);
    noteBoard(g, c);
    marks.render(g, c);
    if (palette.Palette.visible(g)) g.palette.render(g, c);
    hud.render(g, c);
    tutorial.render(g, c);
    if (g.overlay) |o| {
        panels.apply(g, .settings, o.geometry()).begin(c);
        panels.layer(g, .settings, c);
        for (o.items) |item| c.add(item);
    }
    panels.render(g, c);
    picker.render(g, c);
    if (g.build_ring.open) g.build_ring.render(g, c);
    if (g.ring.open) g.ring.render(g, c);
    return c.boards[0..c.board_count];
}

/// Lamps and pumps with current, and buttons a hand presses.
fn active(g: *const Game, p: model.Part) bool {
    if (p.kind == .button) return for (g.hands) |h| {
        if (h.touching == p.id) break true;
    } else false;
    if (p.kind != .lamp and p.kind != .pump) return false;
    const i = g.doc.index(p.id) orelse return false;
    return g.networks.live[i];
}

/// The lit lamps nearest to the head.
fn lamps(g: *Game) []scene_types.Light {
    const view = &g.view;
    var far: [scene_types.max_lights]f32 = undefined;
    var count: usize = 0;
    for (g.doc.parts.items) |p| {
        if (p.kind != .lamp or !active(g, p)) continue;
        const d = v.distance(p.position, g.head.position);
        var at = count;
        if (count < far.len) count += 1 else {
            at = 0;
            for (far, 0..) |other, i| {
                if (other > far[at]) at = i;
            }
            if (d >= far[at]) continue;
        }
        far[at] = d;
        view.lights[at] = .{ .position = p.position, .radius = 25 * p.size[0], .color = .{ 14, 10, 5.5 }, .shadow = @floatFromInt(@intFromBool(g.sim.anchoredPart(&g.doc, p.id))) };
    }
    return view.lights[0..count];
}

/// What the floors and footings cover, so that grass does not grow through them.
fn floors(g: *Game) []const [4]f32 {
    const view = &g.view;
    var count: usize = 0;
    for (g.doc.parts.items) |p| {
        if (p.kind != .floor or count == view.bare.len) continue;
        const e = v.extents(p.rotation, p.half());
        view.bare[count] = .{ p.position[0] - e[0], p.position[2] - e[2], p.position[0] + e[0], p.position[2] + e[2] };
        count += 1;
    }
    return view.bare[0..count];
}

pub fn scene(g: *Game) scene_types.Scene {
    const view = &g.view;
    view.draws.clearRetainingCapacity();
    view.words.begin();
    // shapes that are gone are dropped now and then
    if (view.cache.count() > 2 * view.shapes.items.len + 256) view.forget();
    view.shapes.clearRetainingCapacity();
    view.frame +%= 1;

    for (g.doc.parts.items) |p| {
        var look = lookOf(p);
        if (g.state.pick) |pick| if (pick.part == p.id) {
            look = tinted(look, .{ 1, 0.8, 0 }, 0.5);
        };
        for (g.hands) |h| if (h.hold) |held| if (held.part == p.id) {
            look = tinted(look, if (held.snapped != null) .{ 0.2, 1, 0.3 } else .{ 1, 1, 1 }, 0.25);
        };
        if (p.id == tutorial.glowing(g)) look = tinted(look, .{ 0.15, 1, 0.55 }, 0.15 + 0.1 * @sin(g.time * 4));
        if (scanner.tint(g, g.doc.index(p.id).?)) |c| {
            look = .{ .color = .{ c[0], c[1], c[2], 1 }, .roughness = 1, .emissive = 1 };
        }
        const mark = if (g.state.spray.mark) |m| (if (m.part == p.id) m else null) else null;
        view.zoom = zoom.of(g, p.id);
        const shown: v.Pose = .{ .position = if (view.zoom) |z| z.shown(p.position) else p.position, .rotation = p.rotation };
        view.paint_at = view.words.add(&g.doc.layers, p, shown, if (view.zoom) |z| z.factor else 1, mark);
        view.part_id = p.id;
        part(view, p, look, active(g, p));
        view.part_id = 0;
        view.paint_at = 0;
        if (std.meta.eql(g.highlight.shown, .{ .part = p.id })) outline(view, p, .{ 0.8, 0.93, 1 }, g.highlight.fade);
        if (p.pinned and (g.tool == .pin or g.tool == .cut)) view.at(mesh.cone, .{ .position = v.add(p.position, .{ 0, v.extents(p.rotation, p.half())[1] + 0.12, 0 }), .rotation = .{ 1, 0, 0, 0 } }, .{ 0.08, 0.14, 0.08 }, glow(.{ 1, 0.05, 0.02 }, 2));
    }
    for (g.doc.joints.items, 0..) |j, i| {
        view.zoom = zoom.of(g, j.b);
        joint(g, i, j, std.meta.eql(g.highlight.shown, .{ .joint = j.id }));
    }
    view.zoom = null;
    @import("welds.zig").draw(g);
    @import("fasten.zig").draw(g);
    @import("lock.zig").draw(g);
    jets(g);
    // what the tools show belongs to the object they work on
    if (g.zoom.mapped[1] and g.zoom.focus != 0) view.zoom = g.zoom.view;
    previews(g);
    shop.draw(g);
    cut.draw(g);
    trash.draw(g);
    mirror.draw(g);
    marks.draw(g);
    spray.draw(g);
    @import("fx.zig").draw(g);
    @import("mask.zig").draw(g);
    gizmo.draw(g);
    view.zoom = null;
    tutorial.draw(g);
    hands(g);
    body.draw(g);
    rideview.draw(g);
    hud.draw(g);
    if (g.browser.open) g.browser.draw3d(g);

    const stage = g.worldFromStage();
    const shown = boards(g);
    const lit = lamps(g);
    // without its memory the grid is left out and the lamps shine unshadowed
    const lights = view.light.update(g, lit) catch lit;
    return .{
        .draws = view.draws.items,
        .shapes = view.shapes.items,
        .paint = if (view.words.used()) view.words.list.items else &.{},
        .boards = shown,
        .items = view.canvas.items[0..view.canvas.item_count],
        .lights = lights,
        .light_grid = view.light.shown,
        .focus = .{ g.head.position[0], g.feet, g.head.position[2] },
        .eye = g.head.position,
        .look = v.rotate(g.head.rotation, .{ 0, 0, -1 }),
        .bare = floors(g),
        .time = g.time,
        .world_from_stage = v.matrix(stage, .{ 1, 1, 1 }),
    };
}
