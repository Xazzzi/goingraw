//! What the player has about them: the tool in hand, and the watch with its panel.
const std = @import("std");
const scene_types = @import("../render/scene.zig");
const v = @import("vec.zig");
const catalog = @import("catalog.zig");
const ring = @import("ring.zig");
const menu = @import("menu.zig");
const ui = @import("ui.zig");
const tools = @import("tools.zig");
const lock = @import("lock.zig");
const panels = @import("panels.zig");
const modes = @import("modes.zig");
const shop = @import("shop.zig");
const toolmesh = @import("../render/toolmesh.zig");
const draw_mod = @import("draw.zig");
const input = @import("../input.zig");
const Game = @import("game.zig").Game;
const fasten = @import("fasten.zig");
const grips = @import("grips.zig");

const Material = scene_types.Material;
const mesh = scene_types.mesh;
const glow = draw_mod.glow;

const status_width = 500;
const status_height = 444;

const Piece = toolmesh.Piece;

fn solid(color: [3]f32, roughness: f32) Material {
    return .{ .color = .{ color[0], color[1], color[2], 1 }, .roughness = roughness };
}
fn metal(color: [3]f32, roughness: f32) Material {
    return .{ .color = .{ color[0], color[1], color[2], 1 }, .metallic = 1, .roughness = roughness };
}
fn textured(layer: f32) Material {
    return .{ .color = .{ 1, 1, 1, 1 }, .pattern = 32 + layer };
}

const steel = metal(.{ 0.56, 0.57, 0.58 }, 0.32);
const brushed: Material = .{ .color = .{ 0.62, 0.63, 0.65, 1 }, .metallic = 1, .roughness = 0.38, .pattern = scene_types.pattern.brushed_metal };
const cast = metal(.{ 0.42, 0.43, 0.45 }, 0.5);
const gunmetal = metal(.{ 0.1, 0.105, 0.115 }, 0.42);
const brass = metal(.{ 0.78, 0.55, 0.22 }, 0.28);
const copper = metal(.{ 0.85, 0.4, 0.2 }, 0.3);
const plastic = solid(.{ 0.022, 0.023, 0.027 }, 0.42);
const rubber: Material = .{ .color = .{ 0.022, 0.023, 0.026, 1 }, .roughness = 0.8, .pattern = scene_types.pattern.rubber };
const paper = solid(.{ 0.78, 0.76, 0.68 }, 0.75);
const wooden: Material = .{ .color = .{ 0.5, 0.27, 0.11, 1 }, .roughness = 0.45, .pattern = scene_types.pattern.wood };

/// Places a tool's pieces; `pose` is the palm, -Z forward.
const Kit = struct {
    view: *draw_mod.View,
    pose: v.Pose,
    scale: f32,

    fn put(k: Kit, piece: Piece, look: Material) void {
        k.at(piece, .{ 0, 0, 0 }, v.identity, .{ 1, 1, 1 }, look);
    }
    fn at(k: Kit, piece: Piece, offset: v.Vec3, turn: v.Quat, size: v.Vec3, look: Material) void {
        const pose: v.Pose = .{ .position = v.apply(k.pose, v.scale(offset, k.scale)), .rotation = v.mul(k.pose.rotation, turn) };
        k.view.at(toolmesh.id(piece), pose, v.scale(size, k.scale), look);
    }
    fn box(k: Kit, offset: v.Vec3, size: v.Vec3, look: Material) void {
        k.view.at(mesh.beveled_box, .{ .position = v.apply(k.pose, v.scale(offset, k.scale)), .rotation = k.pose.rotation }, v.scale(size, k.scale), look);
    }
    fn spark(k: Kit, offset: v.Vec3, size: f32, look: Material) void {
        k.view.at(mesh.sphere, .{ .position = v.apply(k.pose, v.scale(offset, k.scale)) }, @splat(size * k.scale), look);
    }
};

/// Where each tool works from, in its own frame; the ray and what it sprays leave from here.
pub fn tipOf(kind: ring.Kind) v.Vec3 {
    return switch (kind) {
        .welder => .{ 0, 0.062, -0.192 },
        .grinder => .{ -0.044, 0, -0.235 },
        .drill => .{ 0, 0.06, -0.19 },
        .nailer => .{ 0, 0.05, -0.198 },
        .impact => .{ 0, 0.05, -0.172 },
        .wrench => .{ 0, 0, -0.245 },
        .cable => .{ 0, 0.062, -0.166 },
        .crowbar => .{ 0, -0.05, -0.385 },
        .trowel => .{ 0, -0.042, -0.272 },
        .fabricator => .{ 0, 0.046, -0.17 },
        .spray => .{ 0, 0.112, -0.012 },
        .decals => .{ 0, 0.042, -0.134 },
        .pencil => .{ 0, 0, -0.125 },
        .tape => .{ 0, -0.012, -0.141 },
        .protractor => .{ 0, 0, -0.175 },
        .scanner => .{ 0, 0.02, -0.085 },
        .hammer => .{ 0, -0.062, -0.24 },
    };
}

/// A tool held by its handle in a hand at `grip` that points along `aim`.
pub fn heldPose(kind: ring.Kind, grip: v.Pose, aim: v.Pose) v.Pose {
    const held = grips.of(kind);
    const base_rot = if (held.points) aim.rotation else v.unit(v.mul(grip.rotation, v.conj(held.pose.rotation)));
    const rotation = v.unit(v.mul(base_rot, held.tool_tilt));
    return .{ .position = v.sub(grip.position, v.rotate(rotation, held.pose.position)), .rotation = rotation };
}

/// The tool in the right hand, as shown.
pub fn toolPose(g: *const Game, kind: ring.Kind) v.Pose {
    if (kind == .grinder or kind == .drill) if (g.saw.shown) |pose| return pose;
    const hand = g.hands[input.right];
    return heldPose(kind, hand.grip, hand.aim_pose);
}

/// The tool shown in the right hand, if any.
pub fn shown(g: *const Game) ?ring.Kind {
    return if (g.hands[input.right].tracked and !g.ring.open) ring.held(g) else null;
}

pub fn toolModel(g: *Game, kind: ring.Kind, pose: v.Pose, scale: f32, in_use: bool) void {
    const k: Kit = .{ .view = &g.view, .pose = pose, .scale = scale };
    switch (kind) {
        .drill => {
            k.put(.drill, textured(0));
            const bit = shop.bits[g.state.bit].diameter;
            const turned = v.axisAngle(.{ 0, 0, 1 }, if (in_use) g.time * 40 else 0);
            k.at(if (bit > 0.03) .hole_saw else .drill_bit, .{ 0, 0.06, -0.156 }, turned, .{ bit, bit, 0.066 }, steel);
        },
        .wrench => k.put(.wrench, textured(1)),
        .crowbar => k.put(.crowbar, textured(2)),
        .spray => {
            const paint = if (g.tool != .paint)
                (if (g.state.spray.color != 0) solid(catalog.paints[g.state.spray.color].color, 0.3) else brushed)
            else if (g.state.painting and g.state.paint != 0)
                solid(catalog.paints[g.state.paint].color, 0.3)
            else
                catalog.material(g.state.material orelse .wood).look;
            k.put(.can, textured(3));
            k.put(.can_band, paint);
        },
        .welder => {
            k.put(.welder_grip, plastic);
            k.put(.welder_neck, brushed);
            k.put(.welder_nozzle, copper);
            k.put(.welder_trigger, solid(.{ 0.65, 0.04, 0.02 }, 0.4));
            k.put(.welder_cable, rubber);
            if (in_use) k.spark(.{ 0, 0.062, -0.194 }, 0.022 + 0.008 * @sin(g.time * 90), glow(.{ 0.35, 0.65, 1 }, 14));
        },
        .grinder => {
            k.put(.grinder_body, solid(.{ 0.0, 0.17, 0.2 }, 0.36));
            k.put(.grinder_grip, rubber);
            k.put(.grinder_head, cast);
            k.put(.grinder_guard, gunmetal);
            const hub: v.Vec3 = .{ -0.044, 0, -0.174 };
            const turned = v.axisAngle(.{ 1, 0, 0 }, if (in_use) -g.time * 37 else 0.4);
            k.at(.grinder_disc, hub, turned, .{ 1, 1, 1 }, solid(.{ 0.075, 0.06, 0.05 }, 0.85));
            k.at(.grinder_label, hub, turned, .{ 1, 1, 1 }, solid(.{ 0.62, 0.5, 0.28 }, 0.6));
            k.at(.grinder_flange, hub, turned, .{ 1, 1, 1 }, steel);
        },
        .nailer => {
            k.put(.nailer_body, solid(.{ 0.85, 0.19, 0.0 }, 0.34));
            k.put(.nailer_black, rubber);
            k.put(.nailer_magazine, brushed);
            k.put(.nailer_nails, brass);
        },
        .impact => {
            k.put(.impact_body, solid(.{ 0.55, 0.01, 0.015 }, 0.35));
            k.put(.impact_dark, rubber);
            k.put(.impact_hammer, cast);
            // the socket fits the bolt and hammers round while in use
            const d = fasten.sizes[0][g.state.fastener[0]].diameter;
            const spin = v.axisAngle(.{ 0, 0, 1 }, if (in_use) g.time * 25 else 0);
            k.at(.impact_socket, .{ 0, 0.05, -0.145 }, spin, .{ d * 1.8, d * 1.8, 0.035 }, steel);
        },
        .hammer => {
            k.put(.hammer_handle, solid(.{ 0.42, 0.23, 0.1 }, 0.5));
            k.put(.hammer_head, steel);
        },
        .cable => {
            k.put(.reel_flanges, plastic);
            k.put(.reel_coil, if (g.state.joint == .hose) solid(.{ 0.02, 0.17, 0.6 }, 0.35) else solid(.{ 0.75, 0.2, 0.02 }, 0.35));
            k.put(.reel_frame, brushed);
            k.put(.reel_grip, rubber);
        },
        .trowel => {
            k.put(.trowel_blade, brushed);
            k.put(.trowel_neck, gunmetal);
            k.put(.trowel_handle, wooden);
        },
        .fabricator => {
            const cyan = glow(.{ 0.05, 0.7, 0.9 }, if (in_use) 5 else 1.4);
            k.put(.fab_shell, solid(.{ 0.72, 0.74, 0.77 }, 0.25));
            k.put(.fab_dark, plastic);
            k.put(.fab_metal, steel);
            k.put(.fab_glow, cyan);
        },
        .decals => {
            k.put(.decal_body, solid(.{ 0.2, 0.03, 0.38 }, 0.32));
            k.put(.decal_dark, plastic);
            k.put(.decal_roll, paper);
            k.put(.decal_face, solid(catalog.paints[g.state.spray.color].color, 0.3));
        },
        .pencil => {
            k.put(.pencil_paint, solid(.{ 0.6, 0.02, 0.01 }, 0.3));
            k.put(.pencil_wood, wooden);
            k.put(.pencil_lead, gunmetal);
        },
        .tape => {
            k.put(.tape_case, solid(.{ 0.85, 0.55, 0.0 }, 0.3));
            k.put(.tape_grip, rubber);
            k.put(.tape_metal, steel);
            k.put(.tape_blade, solid(.{ 0.9, 0.7, 0.02 }, 0.25));
        },
        .protractor => {
            k.put(.angle_arms, solid(.{ 0.55, 0.015, 0.01 }, 0.28));
            k.put(.angle_knuckle, brushed);
            k.put(.angle_display, glow(.{ 0.25, 0.7, 0.35 }, 1.2));
        },
        // a box with a lit screen
        .scanner => {
            k.box(.{ 0, 0.02, -0.06 }, .{ 0.1, 0.075, 0.05 }, solid(.{ 0.85, 0.55, 0.02 }, 0.4));
            k.box(.{ 0, -0.045, -0.04 }, .{ 0.035, 0.07, 0.04 }, rubber);
            k.box(.{ 0, 0.025, -0.032 }, .{ 0.084, 0.055, 0.004 }, glow(.{ 0.05, 0.02, 0.15 }, 1.5));
        },
    }
}

fn watchBody(g: *Game) void {
    const face = watchPose(g) orelse return;
    const case: v.Pose = v.compose(face, .{ .position = .{ 0, 0, -0.0055 } });
    g.view.at(mesh.beveled_box, case, .{ watch_width * watch_unit + 0.006, watch_height * watch_unit + 0.006, 0.009 }, gunmetal);
    const hand_pose = v.compose(g.hands[input.left].grip, .{ .rotation = @import("body.zig").empty_grip });
    const strap: v.Pose = .{ .position = v.apply(hand_pose, .{ -0.024, on_wrist.position[1], on_wrist.position[2] }), .rotation = hand_pose.rotation };
    g.view.at(mesh.torus, strap, .{ 0.066, 0.12, 0.066 }, rubber);
}

pub fn draw(g: *Game) void {
    watchBody(g);
    if (shown(g)) |kind| toolModel(g, kind, toolPose(g, kind), 1, g.hands[input.right].trigger_down);
}

/// The watch on the left wrist, and the panel that looking at it brings out.
pub const Watch = struct {
    /// Where the panel popped out, in stage space; null while it is away.
    popped: ?v.Pose = null,
    /// Seconds the watch has been looked at, under 0 once it has answered.
    looked: f32 = 0,
    /// The pixel of the panel the ray is on.
    hover: ?[2]f32 = null,
};

const look_time = 1.0 / 3.0;
const watch_unit = 0.0002;
const watch_width = 230;
const watch_height = 170;
/// On the back of the wrist, in the left hand's frame, its long side along the arm.
const on_wrist: v.Pose = .{ .position = .{ -0.044, 0.064, 0.008 }, .rotation = .{ 0.5, -0.5, -0.5, 0.5 } };

/// The face of the watch: +Z out of it.
pub fn watchPose(g: *const Game) ?v.Pose {
    const wrist = g.hands[input.left];
    return if (wrist.tracked) v.compose(v.compose(wrist.grip, .{ .rotation = @import("body.zig").empty_grip }), on_wrist) else null;
}

fn busy(g: *const Game) bool {
    return g.hands[input.left].hold != null or g.ring.open or g.build_ring.open or g.panels.holding(input.left) or modes.running(g);
}

fn watched(g: *const Game) bool {
    const face = watchPose(g) orelse return false;
    if (g.seated != null or busy(g)) return false;
    const to_head = v.sub(g.head.position, face.position);
    const far = v.length(to_head);
    if (far > 0.7 or far < 0.05) return false;
    const towards = v.scale(to_head, 1 / far);
    const gaze = v.rotate(g.head.rotation, .{ 0, 0, -1 });
    return v.dot(v.rotate(face.rotation, .{ 0, 0, 1 }), towards) > 0.77 and v.dot(gaze, towards) < -0.92;
}

/// Looking at the watch for a moment brings the panel out, from wherever it is.
pub fn watch(g: *Game) void {
    const w = &g.watch;
    if (!watched(g)) {
        w.looked = 0;
        return;
    }
    if (w.looked < 0) return;
    w.looked += g.dt;
    if (w.looked < look_time) return;
    w.looked = -1;
    const face = watchPose(g).?;
    const at = v.add(face.position, .{ 0, 0.07 + @as(f32, status_height) * ui.unit / 2, 0 });
    w.popped = v.compose(v.inverse(g.worldFromStage()), menu.facing(at, g.head.position));
    g.panels.spots.getPtr(.status).pose = null;
    g.pulse(input.left, 0.5, 0.04);
}

fn statusHeight(g: *const Game) f32 {
    return if (g.lesson != null) status_height + 56 else status_height;
}

/// Where the status panel is, if it is up.
pub fn statusGeometry(g: *const Game) ?ui.Geometry {
    const popped = g.watch.popped orelse return null;
    if (g.seated != null and g.panels.spots.get(.status).pose == null) return null;
    return panels.apply(g, .status, .{ .pose = v.compose(g.worldFromStage(), popped), .width = status_width, .height = statusHeight(g) });
}

const freeze_button: ui.Rect = .{ .x = 22, .y = 292, .w = status_width - 44, .h = 64 };
const lock_button: ui.Rect = .{ .x = 22, .y = 364, .w = status_width - 44, .h = 64 };

/// Distance to the status panel along a ray; remembers the pixel.
pub fn ray(g: *Game, origin: v.Vec3, direction: v.Vec3) ?f32 {
    g.watch.hover = null;
    const hit = (statusGeometry(g) orelse return null).hit(origin, direction) orelse return null;
    g.watch.hover = hit.at;
    return hit.distance;
}

/// The world point of the middle of the freeze button.
pub fn freezePoint(g: *const Game) ?v.Vec3 {
    return (statusGeometry(g) orelse return null).world(freeze_button.centre(), 0);
}

pub fn press(g: *Game) !void {
    const at = g.watch.hover orelse return;
    const unlock = g.sim.locked != 0 and lock_button.has(at);
    if (!unlock and !freeze_button.has(at)) return;
    g.pressed = g.time;
    g.pulse(input.right, 0.35, 0.015);
    if (unlock) return lock.release(g);
    g.setFrozen(!g.frozen);
}

fn watchFace(g: *const Game, c: *ui.Canvas) void {
    const face = watchPose(g) orelse return;
    const geometry: ui.Geometry = .{ .pose = face, .width = watch_width, .height = watch_height, .unit = watch_unit };
    geometry.begin(c);
    c.inWorld();
    c.box(.{ .x = 0, .y = 0, .w = watch_width, .h = watch_height }, 30, .{ 0.93, 0.945, 0.965, 1 });
    const hour: u32 = @intFromFloat(g.hour);
    const minute: u32 = @intFromFloat(@mod(g.hour, 1) * 60);
    c.print(.{ .at = .{ watch_width / 2, 58 }, .size = 76, .color = ui.ink, .string = "", .bold = true, .anchor = .center, .width = watch_width - 16 }, "{d:0>2}:{d:0>2}", .{ hour, minute });
    c.print(.{ .at = .{ watch_width / 2, 126 }, .size = 50, .color = ui.ink, .string = "", .anchor = .center, .width = watch_width - 16 }, "${d:.0}", .{g.doc.cost()});
}

/// The watch, and the panel while it is out.
pub fn render(g: *const Game, c: *ui.Canvas) void {
    watchFace(g, c);
    const geometry = statusGeometry(g) orelse return;
    geometry.begin(c);
    panels.layer(g, .status, c);
    ui.background(c, status_width, geometry.height);
    const kind = ring.held(g);
    c.box(.{ .x = 22, .y = 30, .w = 84, .h = 84 }, 42, ui.accent);
    c.icon(.{ 64, 72 }, 56, ring.iconOf(kind), ui.white);
    c.text(.{ .at = .{ 126, 54 }, .size = 38, .color = ui.ink, .string = if (kind) |k| ring.info(k).name else "Empty hand", .bold = true, .width = status_width - 140 });
    c.text(.{ .at = .{ 126, 96 }, .size = 32, .color = ui.muted, .string = ring.modeName(g), .width = status_width - 140 });
    c.box(.{ .x = 22, .y = 130, .w = status_width - 44, .h = 2 }, 1, ui.line);
    c.icon(.{ 44, 164 }, 34, .coin, ui.accent);
    c.text(.{ .at = .{ 72, 164 }, .size = 32, .color = ui.muted, .string = "Materials" });
    c.print(.{ .at = .{ status_width - 24, 164 }, .size = 36, .color = ui.ink, .string = "", .bold = true, .anchor = .right }, "${d:.0}", .{g.doc.cost()});
    c.print(.{ .at = .{ 24, 210 }, .size = 32, .color = ui.muted, .string = "", .width = status_width - 48 }, "Parts {d}, joints {d}", .{ g.doc.parts.items.len, g.doc.joints.items.len });
    c.text(.{ .at = .{ 24, 256 }, .size = 32, .color = ui.muted, .string = tools.tools[@backingInt(g.tool)].hint, .width = status_width - 48 });
    const over = if (g.watch.hover) |at| freeze_button.has(at) else false;
    ui.labelled(c, freeze_button, if (g.frozen) "Frozen: run physics" else "Running: freeze", 34, .{ .selected = g.frozen, .hover = over, .down = ui.pressing(g) });
    if (g.sim.locked != 0) {
        const on = if (g.watch.hover) |at| lock_button.has(at) else false;
        ui.labelled(c, lock_button, "Workpiece locked: release", 34, .{ .selected = true, .hover = on, .down = ui.pressing(g) });
    } else c.text(.{ .at = .{ 24, 396 }, .size = 32, .color = ui.muted, .string = "Hold A on a part to lock it", .width = status_width - 48 });
    if (g.lesson) |l| {
        c.box(.{ .x = 16, .y = status_height - 4, .w = status_width - 32, .h = 48 }, ui.round, ui.accent_soft);
        c.print(.{ .at = .{ 30, status_height + 20 }, .size = 32, .color = ui.ink, .string = "", .bold = true, .width = status_width - 60 }, "Next: {s}", .{l.current().name});
    }
}
