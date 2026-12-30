//! A scripted player: poses hands, presses buttons and checks what the world did.
const std = @import("std");
const phys = @import("../phys.zig");
const input = @import("../input.zig");
const v = @import("vec.zig");
const catalog = @import("catalog.zig");
const model = @import("model.zig");
const menu = @import("menu.zig");
const ui = @import("ui.zig");
const chord = @import("chord.zig");
const starter = @import("starter.zig");
const marks = @import("marks.zig");
const mirror = @import("mirror.zig");
const welds = @import("welds.zig");
const fasten = @import("fasten.zig");
const snap = @import("snap.zig");
const Game = @import("game.zig").Game;

const testing = std.testing;
const near = testing.expectApproxEqAbs;
const right = input.right;
const left = input.left;

/// Frames after which a lone trigger or grip is no longer the start of a chord.
const chord_frames: usize = @intFromFloat(chord.window / phys.tick + 2);

const Player = struct {
    game: *Game,
    in: input.Input = .{},

    fn init(options: @import("game.zig").Options) !Player {
        var p: Player = .{ .game = try Game.init(testing.allocator, testing.io, options) };
        // these tests stand back from what they work on; the reach has its own test
        p.game.arm = @import("game.zig").far_reach;
        p.game.tool_arm = @import("game.zig").far_reach;
        // the older tests hold the grip for as long as they hold a part
        p.game.settings.press_grab = false;
        p.in.hands[left] = .{ .tracked = true, .grip = .{ .position = .{ -0.3, 1.2, -0.3 } }, .aim = .{ .position = .{ -0.3, 1.2, -0.3 } } };
        p.in.hands[right] = .{ .tracked = true, .grip = .{ .position = .{ 0.3, 1.2, -0.3 } }, .aim = .{ .position = .{ 0.3, 1.2, -0.3 } } };
        return p;
    }
    fn deinit(p: *Player) void {
        p.game.deinit();
    }
    fn frames(p: *Player, n: usize) !void {
        for (0..n) |_| {
            try p.game.update(p.in);
            _ = try p.game.scene();
        }
    }
    fn seconds(p: *Player, s: f32) !void {
        try p.frames(@intFromFloat(s / phys.tick));
    }
    fn aimAt(p: *Player, hand: usize, target: v.Vec3) void {
        const h = &p.in.hands[hand];
        const pose: v.Pose = .{ .position = h.aim.position, .rotation = v.fromTo(.{ 0, 0, -1 }, v.sub(target, h.aim.position)) };
        h.aim = pose;
        h.grip = pose;
    }
    fn click(p: *Player) !void {
        p.in.hands[right].trigger = 1;
        try p.frames(2 + chord_frames);
        p.in.hands[right].trigger = 0;
        try p.frames(2);
    }
    fn clickAt(p: *Player, target: v.Vec3) !void {
        p.aimAt(right, target);
        try p.frames(1);
        try p.click();
    }
    fn choose(p: *Player, action: menu.Action) !void {
        try menu.run(p.game, action);
    }
};

/// Holds the grinder with the middle of its disc at a point, turned as given; the disc lies across x and the tool points along -z.
fn discAt(p: *Player, at: v.Vec3, turn: v.Quat) void {
    const gr = @import("grips.zig").of(.grinder);
    const offset = v.sub(@import("cut.zig").hub, gr.pose.position);
    const aim_rot = v.unit(v.mul(turn, v.conj(gr.tool_tilt)));
    const pose: v.Pose = .{ .position = v.sub(at, v.rotate(turn, offset)), .rotation = aim_rot };
    p.in.hands[right].grip = pose;
    p.in.hands[right].aim = pose;
}

/// Holds the drill with the end of its bit at a point.
fn bitAt(p: *Player, at: v.Vec3, turn: v.Quat) void {
    const hud = @import("hud.zig");
    const offset = v.sub(hud.tipOf(.drill), @import("grips.zig").of(.drill).pose.position);
    const pose: v.Pose = .{ .position = v.sub(at, v.rotate(turn, offset)), .rotation = turn };
    p.in.hands[right].grip = pose;
    p.in.hands[right].aim = pose;
}

fn hold(p: *Player, seconds: f32) !void {
    p.in.hands[right].trigger = 1;
    try p.seconds(seconds);
    p.in.hands[right].trigger = 0;
    try p.frames(2);
}

const empty: @import("game.zig").Options = .{ .starter = false };

/// A battery on the floor, wired to a part.
fn power(p: *Player, to: u32) !u32 {
    const prefabs_mod = @import("prefabs.zig");
    const at = p.game.doc.part(to).?.position;
    const id = try starter.add(p.game, .battery, .{ at[0] - 1, 0.1, at[2] }, .{});
    try p.game.sync();
    try prefabs_mod.link(p.game, .wire, id, to);
    try p.game.sync();
    return id;
}

fn block(p: *Player, position: v.Vec3) !u32 {
    const id = try starter.add(p.game, .block, position, .{});
    try p.game.sync();
    return id;
}

test "spawn places a part on the floor, where pointed" {
    var p = try Player.init(empty);
    defer p.deinit();
    try p.choose(.{ .part = .block });
    try p.clickAt(.{ 0.02, 0, -1.513 });
    try testing.expectEqual(1, p.game.doc.parts.items.len);
    const made = p.game.doc.parts.items[0];
    try near(0.1, made.position[1], 0.001);
    try near(0.02, made.position[0], 0.005);
    try near(-1.513, made.position[2], 0.005);
    try p.seconds(1);
    try near(0.1, p.game.doc.parts.items[0].position[1], 0.01);
}

test "spawning against a part snaps flush and leaves it loose" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const first = try block(&p, .{ 0, 0.1, -1.5 });
    try p.choose(.{ .part = .block });
    // the top of the first block, off centre by a centimetre
    try p.clickAt(.{ 0.01, 0.2, -1.49 });
    try testing.expectEqual(2, p.game.doc.parts.items.len);
    const second = p.game.doc.parts.items[1];
    try near(0.3, second.position[1], 0.002);
    try near(0, second.position[0], 0.002);
    try near(-1.5, second.position[2], 0.002);
    try testing.expect(!p.game.doc.welded(first, second.id));
    try testing.expectEqual(2, p.game.sim.assemblies.items.len);
}

test "a part near a face is turned flat onto it" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    _ = try block(&p, .{ 0, 0.1, -1.5 });
    const leaning: v.Pose = .{ .position = .{ 0.01, 0.31, -1.5 }, .rotation = v.axisAngle(.{ 0, 0, 1 }, 0.1) };
    const result = snap.part(p.game.snapping, p.game.doc.parts.items, &.{}, leaning, .{ 0.1, 0.1, 0.1 }, null);
    try near(0.3, result.pose.position[1], 0.002);
    try near(1, v.rotate(result.pose.rotation, .{ 0, 1, 0 })[1], 0.0001);
}

test "a drag stretches a beam" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    try p.choose(.{ .part = .beam });
    p.aimAt(right, .{ -0.5, 0, -1.5 });
    p.in.hands[right].trigger = 1;
    try p.frames(2 + chord_frames);
    p.aimAt(right, .{ 1.0, 0, -1.5 });
    try p.frames(2);
    p.in.hands[right].trigger = 0;
    try p.frames(2);
    try near(1.5, p.game.doc.parts.items[0].size[0], 0.051);
    try near(0.25, p.game.doc.parts.items[0].position[0], 0.051);
}

test "snapping warps smoothly, is exact near the mark, and depends on positions alone" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    _ = try block(&p, .{ 0, 1, -1.5 });
    const half: v.Vec3 = .{ 0.05, 0.05, 0.05 };
    var last: ?v.Vec3 = null;
    var x: f32 = 0.34;
    while (x > 0.15) : (x -= 0.001) {
        const pose: v.Pose = .{ .position = .{ x, 1 + 0.3 * (x - 0.15), -1.5 }, .rotation = v.axisAngle(.{ 0, 0, 1 }, x - 0.15) };
        const made = snap.part(p.game.snapping, p.game.doc.parts.items, &.{}, pose, half, null);
        const again = snap.part(p.game.snapping, p.game.doc.parts.items, &.{}, pose, half, null);
        try testing.expectEqual(made.pose.position, again.pose.position);
        if (last) |l| try testing.expect(v.distance(l, made.pose.position) < 0.006);
        last = made.pose.position;
    }
    const flush = snap.part(p.game.snapping, p.game.doc.parts.items, &.{}, .{ .position = .{ 0.16, 1.006, -1.5 }, .rotation = v.identity }, half, null);
    try near(0.15, flush.pose.position[0], 0.0001);
    try near(1, flush.pose.position[1], 0.0001);
    try testing.expect(flush.target != null);
}

test "grip moves a part by ray and near, and it snaps to another" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const a = try block(&p, .{ 0, 0.1, -1.5 });
    const b = try block(&p, .{ 0.8, 0.1, -1.5 });
    p.aimAt(right, .{ 0.8, 0.1, -1.5 });
    try p.frames(1);
    p.in.hands[right].squeeze = 1;
    try p.frames(1 + chord_frames);
    try testing.expect(p.game.hands[right].hold != null);
    // swing the ray so the part comes to within a few centimetres of the first
    p.aimAt(right, .{ 0.215, 0.105, -1.5 });
    try p.frames(2);
    p.in.hands[right].squeeze = 0;
    try p.frames(2);
    const moved = p.game.doc.part(b).?.*;
    try near(0.2, moved.position[0], 0.003);
    try near(0.1, moved.position[1], 0.003);
    try testing.expectEqual(2, p.game.sim.assemblies.items.len);
    try p.game.doc.weld(testing.allocator, a, b);
    try p.game.sync();

    // a near grab takes the welded pair along
    p.in.hands[right].grip = .{ .position = moved.position };
    try p.frames(1);
    p.in.hands[right].squeeze = 1;
    try p.frames(1 + chord_frames);
    p.in.hands[right].grip.position[1] += 0.8;
    try p.frames(2);
    for (p.game.doc.parts.items) |part| try near(0.9, part.position[1], 0.051);
}

test "two hands turn a part" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    p.game.snapping = .{ .grid = 0, .angle = 0, .surface = false };
    const id = try starter.add(p.game, .beam, .{ 0, 1.2, -0.6 }, .{});
    try p.game.sync();
    p.in.hands[left].grip.position = .{ -0.4, 1.2, -0.6 };
    p.in.hands[right].grip.position = .{ 0.4, 1.2, -0.6 };
    p.in.hands[left].squeeze = 1;
    try p.frames(2 + chord_frames);
    p.in.hands[right].squeeze = 1;
    try p.frames(2 + chord_frames);
    // a quarter turn about the vertical through the middle
    p.in.hands[left].grip.position = .{ 0, 1.2, -0.2 };
    p.in.hands[right].grip.position = .{ 0, 1.2, -1.0 };
    try p.frames(2);
    const along = v.rotate(p.game.doc.part(id).?.rotation, .{ 1, 0, 0 });
    try near(-1, along[2], 0.01);
}

test "weld, grind off and delete merge and split assemblies, keeping joints" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const a = try block(&p, .{ -0.2, 1, -1.5 });
    const b = try block(&p, .{ 0, 1, -1.5 });
    const c = try block(&p, .{ 0.2, 1, -1.5 });
    const d = try block(&p, .{ 0.5, 1, -1.5 });
    try p.choose(.{ .joint = .ball });
    try p.clickAt(.{ 0.2, 1, -1.4 });
    try p.clickAt(.{ 0.5, 1, -1.4 });
    // across a gap only a rod or the like joins
    try testing.expectEqual(0, p.game.doc.joints.items.len);
    try p.choose(.{ .joint = .link });
    try p.clickAt(.{ 0.2, 1, -1.4 });
    try p.clickAt(.{ 0.5, 1, -1.4 });
    try testing.expectEqual(1, p.game.doc.joints.items.len);

    try p.choose(.{ .tool = .weld });
    for ([_]f32{ -0.1, 0.1 }) |x| try p.clickAt(.{ x, 1, -1.4 });
    try testing.expect(p.game.doc.welded(a, b) and p.game.doc.welded(b, c));
    try testing.expectEqual(2, p.game.sim.assemblies.items.len);
    try near(3 * 0.008 * 600, p.game.sim.world.mass(p.game.sim.bodyOf(&p.game.doc, a)), 0.1);
    const joint = p.game.doc.joints.items[0].id;
    try testing.expect(p.game.sim.jointHandle(joint) != null);

    try p.game.deletePart(b);
    try testing.expectEqual(3, p.game.sim.assemblies.items.len);
    try testing.expect(p.game.sim.jointHandle(joint) != null);
    try p.game.undo();
    try testing.expectEqual(2, p.game.sim.assemblies.items.len);

    // the seam nearest the aim goes, one at a time
    try p.choose(.{ .tool = .cut });
    discAt(&p, .{ -0.1, 1, -1.345 }, v.identity);
    try hold(&p, 0.8);
    try testing.expect(!p.game.doc.welded(a, b) and p.game.doc.welded(b, c));
    try testing.expectEqual(3, p.game.sim.assemblies.items.len);
    discAt(&p, .{ 0.1, 1, -1.345 }, v.identity);
    try hold(&p, 0.8);
    try testing.expectEqual(4, p.game.sim.assemblies.items.len);
    try p.game.undo();
    try testing.expect(p.game.doc.welded(b, c));
    _ = d;
}

test "a hinge added with the joint tool swings when the world runs" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const post = try starter.add(p.game, .block, .{ 0, 1.5, -1.5 }, .{ .pinned = true });
    const arm = try starter.add(p.game, .beam, .{ 0.5, 1.5, -1.35 }, .{});
    try p.game.sync();
    try p.choose(.{ .joint = .hinge });
    // the front face of the post gives the axis
    try p.clickAt(.{ -0.05, 1.5, -1.4 });
    try p.clickAt(.{ 0.6, 1.5, -1.3 });
    const j = p.game.doc.joints.items[0];
    try testing.expectEqual(post, j.a);
    try near(1, @abs(j.axis[2]), 0.01);
    try p.seconds(0.5);
    try near(1.5, p.game.doc.part(arm).?.position[1], 0.001);
    try menu.run(p.game, .freeze);
    try testing.expect(!p.game.frozen);
    try p.seconds(0.4);
    try testing.expect(p.game.doc.part(arm).?.position[1] < 1.3);
}

test "a wheel turns a motor joint on when triggered" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    _ = try starter.add(p.game, .block, .{ 0, 1, -1.5 }, .{ .pinned = true });
    const wheel = try starter.add(p.game, .small_wheel, .{ 0.15, 1, -1.5 }, .{});
    try p.game.sync();
    try p.choose(.{ .joint = .motor });
    try p.clickAt(.{ 0, 1, -1.4 });
    try p.clickAt(.{ 0.15, 1, -1.35 });
    // the wheel's own axle wins over the clicked face
    try near(1, @abs(p.game.doc.joints.items[0].axis[0]), 0.01);
    _ = try power(&p, p.game.doc.parts.items[0].id);
    try p.choose(.freeze);
    try p.choose(.{ .tool = .grab });
    try p.clickAt(.{ 0.15, 1, -1.35 });
    try testing.expectEqual(1, p.game.doc.joints.items[0].drive);
    try p.seconds(1);
    const speed = p.game.sim.world.velocity(p.game.sim.bodyOf(&p.game.doc, wheel)).angular;
    try near(6, v.length(speed), 0.5);
}

test "building stays put while frozen, falls when run, and undo brings it back" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const id = try block(&p, .{ 0, 2, -1.5 });
    try p.seconds(0.5);
    try near(2, p.game.doc.part(id).?.position[1], 0.001);
    try p.game.remember();
    p.game.setFrozen(false);
    try p.seconds(1.5);
    try near(0.1, p.game.doc.part(id).?.position[1], 0.01);
    // B undoes
    p.aimAt(right, .{ 0.3, 3, -1 });
    p.in.hands[right].secondary = true;
    try p.frames(1);
    try near(2, p.game.doc.part(id).?.position[1], 0.05);
}

test "B undoes even when aimed at a part, past grabs that moved nothing" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const a = try block(&p, .{ 0, 0.1, -1.5 });
    try p.game.deletePart(try block(&p, .{ 1, 0.1, -1.5 }));
    try p.game.remember();
    p.aimAt(right, .{ 0, 0.1, -1.5 });
    try p.frames(1);
    p.in.hands[right].secondary = true;
    try p.frames(1);
    try testing.expect(p.game.doc.part(a) != null);
    try testing.expectEqual(2, p.game.doc.parts.items.len);
}

test "a mirrored base repeats placing, drilling and deleting, and one undo takes both back" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const g = p.game;
    const base = try block(&p, .{ 0, 0.1, -1.5 });
    mirror.pick(g, base);
    try p.choose(.{ .part = .block });
    try p.clickAt(.{ 0.8, 0, -1.5 });
    try p.frames(2);
    try testing.expectEqual(3, g.doc.parts.items.len);
    const made = g.doc.parts.items[1];
    const image = g.doc.parts.items[2];
    try near(-made.position[0], image.position[0], 0.001);

    try g.remember();
    g.doc.part(made.id).?.* = try solid.drill(made, 1, .{ 0.03, 0, 0 }, 0.01);
    try p.frames(2);
    const hole = g.doc.part(image.id).?.holes[0];
    try testing.expectEqual(1, g.doc.part(image.id).?.hole_count);
    try near(-0.03, v.rotate(g.doc.part(image.id).?.rotation, hole.center)[0], 0.001);

    try g.deletePart(made.id);
    try p.frames(2);
    try testing.expectEqual(1, g.doc.parts.items.len);
    try g.undo();
    try testing.expectEqual(3, g.doc.parts.items.len);
}

test "a mirrored base repeats sprayed paint, decals and belts" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const g = p.game;
    const base = try block(&p, .{ 0, 0.1, -1.5 });
    const one = try block(&p, .{ 0.8, 0.1, -1.5 });
    const two = try block(&p, .{ -0.8, 0.1, -1.5 });
    const high = try block(&p, .{ 0.8, 0.7, -1.5 });
    const other = try block(&p, .{ -0.8, 0.7, -1.5 });
    mirror.pick(g, base);

    try g.remember();
    const part = g.doc.part(one).?.*;
    _ = try paint.spray(g.gpa, &g.doc.layers, part, .{ 0.07, 0, 0.1 }, .{ 0, 0, 1 }, .{ 0, 0, -1 }, 0.03, 3, 15);
    try g.doc.layers.stick(g.gpa, .{ .part = one, .shape = 'R', .face = 4, .color = 2, .u = 0.05, .v = 0.02, .size = 0.03 });
    try p.frames(2);
    const decal = g.doc.layers.decalsOf(two)[0];
    try near(-0.05, decal.u, 0.001);
    try near(0.02, decal.v, 0.001);
    const from = g.doc.layers.coatsOf(one)[0];
    const to = g.doc.layers.coatsOf(two)[0];
    for (0..from.h) |j| for (0..from.w) |i| try testing.expectEqual(from.texels[j * from.w + i], to.texels[j * to.w + to.w - 1 - i]);

    try g.remember();
    _ = try @import("tools.zig").connect(g, .belt, .{ .part = one, .point = .{ 0.8, 0.1, -1.4 }, .normal = .{ 0, 0, 1 } }, .{ .part = high, .point = .{ 0.8, 0.7, -1.4 }, .normal = .{ 0, 0, 1 } });
    try g.sync();
    try p.frames(2);
    try testing.expectEqual(2, g.doc.joints.items.len);
    const image = g.doc.joints.items[1];
    try testing.expectEqual(two, image.a);
    try testing.expectEqual(other, image.b);
    try testing.expect(image.travel != g.doc.joints.items[0].travel);

    try g.remember();
    g.doc.removeJoint(g.doc.joints.items[0].id);
    try p.frames(2);
    try testing.expectEqual(0, g.doc.joints.items.len);
}

test "a mirrored base repeats a weld bead, and grinding it off" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const g = p.game;
    const base = try block(&p, .{ 0, 0.1, -1.5 });
    var ids: [4]u32 = undefined;
    for (&ids, [4]f32{ 0.8, 0.9, -0.8, -0.9 }) |*id, x| id.* = try starter.add(g, .block, .{ x, 0.1, -1.5 }, .{ .size = .{ 0.1, 0.1, 0.1 }, .material = .steel });
    try g.sync();
    mirror.pick(g, base);
    try g.remember();
    try welds.lay(&g.doc, g.gpa, ids[0], ids[1], .{ 0.85, 0.15, -1.53 }, .{ 0.85, 0.15, -1.47 });
    try g.sync();
    try p.frames(2);
    try testing.expectEqual(2, g.doc.beads.items.len);
    try testing.expect(g.doc.welded(ids[2], ids[3]));
    for (welds.ends(&g.doc, g.doc.beads.items[1]).?) |end| try near(-0.85, end[0], 0.001);

    try g.remember();
    g.doc.removeWeld(ids[0], ids[1]);
    try g.sync();
    try p.frames(2);
    try testing.expectEqual(0, g.doc.beads.items.len);
    try testing.expectEqual(0, g.doc.welds.items.len);
}

test "a weld that is its own mirror image takes each bead on both sides" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const g = p.game;
    const base = try block(&p, .{ 0, 0.1, -1.5 });
    const top = try starter.add(g, .block, .{ 0, 0.25, -1.5 }, .{ .size = .{ 0.1, 0.1, 0.1 }, .material = .steel });
    try g.sync();
    mirror.pick(g, base);
    try g.remember();
    try welds.lay(&g.doc, g.gpa, base, top, .{ 0.05, 0.2, -1.52 }, .{ 0.05, 0.2, -1.48 });
    try g.sync();
    try p.frames(2);
    try testing.expectEqual(2, g.doc.beads.items.len);
    for (welds.ends(&g.doc, g.doc.beads.items[1]).?) |end| try near(-0.05, end[0], 0.001);

    try g.remember();
    _ = g.doc.beads.orderedRemove(0);
    try p.frames(2);
    try testing.expectEqual(0, g.doc.beads.items.len);
}

test "a mirrored base repeats screws and bolts, turning them and taking them out" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const g = p.game;
    const base = try block(&p, .{ 0, 0.1, -1.5 });
    var ids: [4]u32 = undefined;
    for (&ids, [4][2]f32{ .{ 0.8, 0.1 }, .{ 0.8, 0.2 }, .{ -0.8, 0.1 }, .{ -0.8, 0.2 } }) |*id, at| id.* = try starter.add(g, .block, .{ at[0], at[1], -1.5 }, .{ .size = .{ 0.1, 0.1, 0.1 }, .material = .wood });
    try g.sync();
    mirror.pick(g, base);
    for ([_]f32{ 0.78, 0.82 }) |x| {
        try g.remember();
        const plan = fasten.plan(&g.doc, ids[1], .{ x, 0.25, -1.5 }, .{ 0, 1, 0 }, .bolt, 2);
        try fasten.add(&g.doc, g.gpa, plan.fits);
        try g.sync();
        try p.frames(2);
    }
    try testing.expectEqual(4, g.doc.fasteners.items.len);
    try testing.expect(g.doc.welded(ids[2], ids[3]));
    try testing.expectEqual(0, g.doc.beads.items.len);
    var mirrored_heads: usize = 0;
    for (g.doc.fasteners.items) |f| mirrored_heads += @intFromBool(fasten.head(&g.doc, f).?[0] < -0.7);
    try testing.expectEqual(2, mirrored_heads);

    try g.remember();
    g.doc.fasteners.items[0].tight = 1;
    try p.frames(2);
    var tight: usize = 0;
    for (g.doc.fasteners.items) |f| tight += f.tight;
    try testing.expectEqual(2, tight);

    try g.remember();
    try fasten.remove(&g.doc, g.gpa, 0);
    try g.sync();
    try p.frames(2);
    // one bolt each is a pivot on both sides
    try testing.expectEqual(2, g.doc.fasteners.items.len);
    try testing.expectEqual(0, g.doc.welds.items.len);
    try testing.expectEqual(2, g.doc.joints.items.len);

    try g.remember();
    try fasten.remove(&g.doc, g.gpa, 0);
    try g.sync();
    try p.frames(2);
    try testing.expectEqual(0, g.doc.fasteners.items.len);
    try testing.expectEqual(0, g.doc.joints.items.len);
}

test "cameras, marks, beads and fasteners save in any combination" {
    const gpa = testing.allocator;
    for (0..16) |mask| {
        var d: model.Doc = .{};
        defer d.deinit(gpa);
        const a = try d.addPart(gpa, model.Part.init(.block, .{ 0, 1, 0 }));
        const b = try d.addPart(gpa, model.Part.init(.block, .{ 1, 1, 0 }));
        const want: [4]usize = .{ mask & 1, mask >> 1 & 1, mask >> 2 & 1, mask >> 3 & 1 };
        if (want[0] != 0) try d.cameras.append(gpa, .{ .seat = a, .offset = .{ 1, 2, 3 } });
        if (want[1] != 0) try d.marks.append(gpa, .{ .count = 1 });
        if (want[2] != 0) try welds.lay(&d, gpa, a, b, .{ 0.5, 1, 0 }, .{ 0.5, 1.1, 0 });
        if (want[3] != 0) try d.fasteners.append(gpa, .{ .a = a, .b = b, .at = .{ 0, 0, 0 }, .axis = .{ 1, 0, 0 }, .grip = 0.05, .kind = .bolt, .size = 0 });
        const saved = try d.serialize(gpa);
        defer gpa.free(saved);

        var read: model.Doc = .{};
        defer read.deinit(gpa);
        try read.deserialize(gpa, saved);
        try testing.expectEqual(want, .{ read.cameras.items.len, read.marks.items.len, read.beads.items.len, read.fasteners.items.len });
        const again = try read.serialize(gpa);
        defer gpa.free(again);
        try testing.expectEqualSlices(u8, saved, again);
    }
}

test "radial copies stand round the base with their joints" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const g = p.game;
    const base = try block(&p, .{ 0, 0.5, -1.5 });
    mirror.pick(g, base);
    g.mirror.planes = @splat(false);
    g.mirror.radial = 4;
    try g.remember();
    const arm = try starter.add(g, .block, .{ 0.6, 0.5, -1.5 }, .{});
    try g.doc.weld(g.gpa, base, arm);
    try g.sync();
    try p.frames(2);
    try testing.expectEqual(5, g.doc.parts.items.len);
    try testing.expectEqual(4, g.doc.welds.items.len);
}

test "both grips on air scale the object shown, the ray works on it, and it returns to real size" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const g = p.game;
    const id = try block(&p, .{ 0, 1, -1.5 });
    p.aimAt(right, .{ 0, 1, -1.4 });
    try p.frames(2);
    p.aimAt(right, .{ 1, 2, -1 });
    p.in.hands[left].grip.position = .{ -0.2, 1.3, -0.5 };
    p.in.hands[right].grip.position = .{ 0.2, 1.3, -0.5 };
    try p.frames(2);
    p.in.hands[left].squeeze = 1;
    p.in.hands[right].squeeze = 1;
    try p.frames(2 + chord_frames);
    p.in.hands[left].grip.position[0] = -0.6;
    p.in.hands[right].grip.position[0] = 0.6;
    try p.frames(2);
    p.in.hands[left].squeeze = 0;
    p.in.hands[right].squeeze = 0;
    try p.frames(2);
    try near(3, g.zoom.view.factor, 0.01);
    try near(0.2, g.doc.part(id).?.size[0], 0.0001);

    // beside the real block, but on the block as shown
    p.aimAt(right, .{ 0.25, 1.2, -1.2 });
    try p.frames(2);
    try testing.expectEqual(id, g.hands[right].aim.part);
    try testing.expect(g.zoom.mapped[right]);

    p.aimAt(left, .{ -1, 3, -1 });
    p.aimAt(right, .{ 1, 3, -1 });
    p.in.hands[left].grip.position = .{ -0.6, 1.3, -0.5 };
    p.in.hands[right].grip.position = .{ 0.6, 1.3, -0.5 };
    try p.frames(1);
    p.in.hands[left].squeeze = 1;
    p.in.hands[right].squeeze = 1;
    try p.frames(2 + chord_frames);
    p.in.hands[left].grip.position[0] = -0.21;
    p.in.hands[right].grip.position[0] = 0.21;
    try p.frames(2);
    p.in.hands[left].squeeze = 0;
    p.in.hands[right].squeeze = 0;
    try p.frames(2);
    try testing.expectEqual(1, g.zoom.view.factor);
    try testing.expectEqual(0, g.zoom.focus);
}

test "pencil marks take the aim, line up placed parts, save and undo" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const g = p.game;
    const beam = try starter.add(g, .beam, .{ 0, 1, -1.5 }, .{ .size = .{ 1, 0.1, 0.1 } });
    try g.sync();
    try p.choose(.{ .tool = .pencil });
    try p.clickAt(.{ 0.23, 1, -1.45 });
    try testing.expectEqual(1, g.doc.marks.items.len);
    const mark = marks.place(&g.doc, g.doc.marks.items[0], 0);
    try near(0.23, mark[0], 0.003);

    p.aimAt(right, .{ 0.245, 1.005, -1.45 });
    try p.frames(2);
    try near(mark[0], g.hands[right].aim.point[0], 0.0001);
    const placed = snap.part(g.snapping, g.doc.parts.items, &.{}, .{ .position = .{ 0.238, 1.1, -1.5 }, .rotation = v.identity }, .{ 0.05, 0.05, 0.05 }, null);
    try near(mark[0], placed.pose.position[0], 0.0001);

    const bytes = try g.doc.serialize(g.gpa);
    defer g.gpa.free(bytes);
    var copy: model.Doc = .{};
    defer copy.deinit(g.gpa);
    try copy.deserialize(g.gpa, bytes);
    try testing.expectEqual(1, copy.marks.items.len);

    try g.undo();
    try testing.expectEqual(0, g.doc.marks.items.len);
    try testing.expect(g.doc.part(beam) != null);
}

test "the tape reads a length and the angle tool an angle" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const g = p.game;
    const id = try block(&p, .{ 0, 1, -1.5 });
    try p.choose(.{ .tool = .tape });
    try p.clickAt(.{ -0.07, 1, -1.4 });
    try p.clickAt(.{ 0.07, 1, -1.4 });
    try testing.expectEqualStrings("14.0 cm", g.message[0..g.message_len]);
    try p.choose(.{ .tool = .protractor });
    try p.clickAt(.{ 0.07, 1, -1.4 });
    try p.clickAt(.{ -0.07, 1, -1.4 });
    try p.clickAt(.{ -0.07, 1.07, -1.4 });
    try testing.expectEqualStrings("90.0 deg", g.message[0..g.message_len]);
    try g.deletePart(id);
    try testing.expectEqual(0, g.doc.marks.items.len);
}

fn draw(p: *Player, from: v.Vec3, to: v.Vec3) !void {
    p.aimAt(right, from);
    p.in.hands[right].trigger = 1;
    try p.frames(2 + chord_frames);
    p.aimAt(right, to);
    try p.frames(2);
    p.in.hands[right].trigger = 0;
    try p.frames(2);
}

test "walls are drawn without a grid and close onto the ends of walls" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const g = p.game;
    try p.choose(.{ .piece = .wall });
    try draw(&p, .{ 0.13, 0, -2.07 }, .{ 2.36, 0, -2.11 });
    const first = g.doc.parts.items[0];
    // a little off square is drawn square, at the length pointed at
    try near(-2.07, first.position[2], 0.005);
    try near(2.23 + building.thickness, first.size[0], 0.01);
    try draw(&p, .{ 0.2, 0, -2.0 }, .{ 0.16, 0, -0.63 });
    const second = g.doc.parts.items[1];
    try near(0.13, second.position[0], 0.005);
    try testing.expectEqual(1, g.sim.assemblies.items.len);
}

test "a panel takes the ray from a part in front of it" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    try p.frames(1);
    p.game.menu.toggle();
    try p.frames(1);
    const target = p.game.menu.point(p.game, .{ .tab = .world }).?;
    const between = v.scale(v.add(target, p.in.hands[right].aim.position), 0.5);
    _ = try starter.add(p.game, .block, between, .{ .size = .{ 0.1, 0.1, 0.1 }, .pinned = true });
    try p.game.sync();
    p.aimAt(right, target);
    try p.frames(2);
    try testing.expectEqual(.menu, p.game.hands[right].aim.what);
    try testing.expect(p.game.menu.hovered(p.game) != null);
    p.game.menu.open = false;
    try p.frames(1);
    try testing.expectEqual(.part, p.game.hands[right].aim.what);
}

test "the menu is pressed with the ray" {
    var p = try Player.init(empty);
    defer p.deinit();
    p.in.hands[left].primary = true;
    try p.frames(2);
    try testing.expect(p.game.menu.open);
    // the Home tab, then its second entry
    try p.clickAt(p.game.menu.point(p.game, .{ .tab = .build }).?);
    try testing.expectEqual(.build, p.game.menu.page);
    try p.clickAt(p.game.menu.point(p.game, .{ .entry = .{ .piece = .wall } }).?);
    try testing.expectEqual(.build, p.game.tool);
    try testing.expectEqual(.wall, p.game.state.piece);
    try testing.expectEqual(0, p.game.doc.parts.items.len);
}

test "save and load round trip" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var path: [128]u8 = undefined;
    const dir = try std.fmt.bufPrint(&path, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    var p = try Player.init(.{ .save_dir = dir });
    defer p.deinit();
    try p.seconds(1);
    const parts = p.game.doc.parts.items.len;
    const joints = p.game.doc.joints.items.len;
    const before = try p.game.doc.serialize(testing.allocator);
    defer testing.allocator.free(before);
    try p.game.save(2);
    try p.choose(.clear);
    try testing.expectEqual(0, p.game.doc.parts.items.len);
    try p.game.load(1);
    try testing.expectEqual(0, p.game.doc.parts.items.len);
    try p.game.load(2);
    try testing.expectEqual(parts, p.game.doc.parts.items.len);
    try testing.expectEqual(joints, p.game.doc.joints.items.len);
    const after = try p.game.doc.serialize(testing.allocator);
    defer testing.allocator.free(after);
    try testing.expectEqualSlices(u8, before, after);
    try testing.expectError(error.BadSave, p.game.doc.deserialize(testing.allocator, before[0 .. before.len - 1]));
}

test "a copy takes the whole machine" {
    var p = try Player.init(.{ .frozen = true });
    defer p.deinit();
    const parts = p.game.doc.parts.items.len;
    const joints = p.game.doc.joints.items.len;
    try p.choose(.{ .tool = .copy });
    p.game.help = false;
    // the deck of the cart
    p.in.hands[right].aim.position = .{ 2.4, 2, -2.6 };
    p.in.hands[right].trigger = 0;
    p.aimAt(right, .{ 2.4, 0.3, -2.8 });
    try p.frames(1);
    p.in.hands[right].trigger = 1;
    try p.frames(2 + chord_frames);
    p.in.hands[right].trigger = 0;
    try p.frames(2);
    try testing.expectEqual(parts + 10, p.game.doc.parts.items.len);
    try testing.expectEqual(joints + 7, p.game.doc.joints.items.len);
}

test "the ray passes through the help board" {
    var p = try Player.init(empty);
    defer p.deinit();
    try testing.expect(p.game.help);
    const board = @import("draw.zig").helpGeometry();
    p.aimAt(right, board.pose.position);
    try p.frames(1);
    try testing.expect(p.game.hands[right].aim.what != .menu);
}

test "the grinder grinds at a seam and cuts elsewhere, and holds on to the seam" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const a = try block(&p, .{ -0.2, 1, -1.5 });
    const b = try block(&p, .{ 0, 1, -1.5 });
    try p.game.doc.weld(testing.allocator, a, b);
    try p.game.sync();
    try p.choose(.{ .tool = .cut });
    const state = &p.game.state;
    // 5 cm off the seam is too far to take it, not too far to keep it
    for ([_]struct { x: f32, grinds: bool }{ .{ .x = -0.05, .grinds = false }, .{ .x = -0.08, .grinds = true }, .{ .x = -0.05, .grinds = true }, .{ .x = -0.12, .grinds = true }, .{ .x = -0.03, .grinds = false } }) |step| {
        discAt(&p, .{ step.x, 1, -1.345 }, v.identity);
        try p.frames(1);
        try testing.expectEqual(step.grinds, state.grind != null);
        try testing.expectEqual(!step.grinds, state.cut != null);
    }
    p.in.hands[right].trigger = 1;
    var y: f32 = 1.1;
    while (y > 0.88) : (y -= 0.0006) {
        discAt(&p, .{ 0, y, -1.345 }, v.identity);
        try p.frames(1);
    }
    p.in.hands[right].trigger = 0;
    try p.frames(2);
    try testing.expect(p.game.doc.welded(a, b));
    try testing.expectEqual(3, p.game.doc.parts.items.len);
}

test "the grinder takes off a nail, and undo puts it back" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const id = try block(&p, .{ 0, 1, -1.5 });
    try p.choose(.{ .tool = .pin });
    try p.clickAt(.{ 0, 1, -1.4 });
    try testing.expect(p.game.doc.part(id).?.pinned);
    try p.choose(.{ .tool = .cut });
    discAt(&p, .{ 0, 1.155, -1.5 }, v.identity);
    try hold(&p, 0.8);
    try testing.expect(!p.game.doc.part(id).?.pinned);
    try testing.expect(!p.game.sim.anchoredPart(&p.game.doc, id));
    try p.game.undo();
    try testing.expect(p.game.doc.part(id).?.pinned);
}

test "paint, pin and tune act on what is pointed at" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const id = try block(&p, .{ 0, 1, -1.5 });
    try p.choose(.{ .material = .steel });
    try p.clickAt(.{ 0, 1, -1.4 });
    try near(0.008 * 7850, p.game.sim.world.mass(p.game.sim.bodyOf(&p.game.doc, id)), 0.1);
    try p.choose(.{ .paint = 2 });
    try p.clickAt(.{ 0, 1, -1.4 });
    try testing.expectEqual(2, p.game.doc.part(id).?.paint);
    try p.choose(.{ .tool = .pin });
    try p.clickAt(.{ 0, 1, -1.4 });
    try testing.expect(p.game.sim.anchoredPart(&p.game.doc, id));

    const hung = try block(&p, .{ 0, 0.3, -1.5 });
    try p.choose(.{ .joint = .spring });
    try p.clickAt(.{ 0, 0.91, -1.4 });
    try p.clickAt(.{ 0, 0.39, -1.4 });
    try testing.expectEqual(1, p.game.doc.joints.items.len);
    const before = p.game.doc.joints.items[0].stiffness;
    try p.choose(.{ .tool = .tune });
    try p.clickAt(.{ 0, 0.65, -1.4 });
    try testing.expect(p.game.doc.joints.items[0].stiffness != before);
    try testing.expect(p.game.sim.jointHandle(p.game.doc.joints.items[0].id) != null);
    _ = hung;
}

test "every part and joint kind can be made, at its smallest too, and run" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    for (std.enums.values(catalog.Kind), 0..) |kind, i| {
        const x: f32 = @floatFromInt(i);
        const small = try starter.add(p.game, kind, .{ x * 2.2, 1, -3 }, .{ .size = @splat(0.02) });
        const usual = try starter.add(p.game, kind, .{ x * 2.2, 5, -3 }, .{});
        _ = .{ small, usual };
    }
    try p.game.sync();
    const tools = @import("tools.zig");
    for (std.enums.values(model.JointKind), 0..) |kind, i| {
        const x: f32 = @floatFromInt(i);
        const a = try block(&p, .{ x * 2, 1, 3 });
        const b = try block(&p, .{ x * 2, 1.6, 3 });
        _ = try tools.connect(p.game, kind, .{ .part = a, .point = .{ x * 2, 1.1, 3 }, .normal = .{ 0, 1, 0 } }, .{ .part = b, .point = .{ x * 2, 1.5, 3 }, .normal = .{ 0, 1, 0 } });
        p.game.doc.joints.items[i].drive = 1;
    }
    try p.game.sync();
    for (p.game.doc.joints.items) |j| if (!model.transmits(j.kind) and !model.jointInfo(j.kind).link) try testing.expect(p.game.sim.jointHandle(j.id) != null);
    p.game.setFrozen(false);
    try p.seconds(2);
    for (p.game.doc.parts.items) |part| for (part.position) |c| try testing.expect(std.math.isFinite(c) and @abs(c) < 100);
}

test "the player starts facing the workbench, wherever the headset looks" {
    var p = try Player.init(empty);
    defer p.deinit();
    p.in.head = .{ .position = .{ 1, 1.6, 0.5 }, .rotation = v.yaw(2) };
    try p.frames(2);
    const forward = v.rotate(p.game.head.rotation, .{ 0, 0, -1 });
    try near(-1, forward[2], 0.001);
    try near(0, p.game.head.position[0], 0.001);
    try near(0, p.game.head.position[2], 0.001);
}

fn partNear(game: *Game, kind: catalog.Kind, point: v.Vec3) model.Part {
    var best: model.Part = undefined;
    var distance = std.math.inf(f32);
    for (game.doc.parts.items) |part| if (part.kind == kind and v.distance(part.position, point) < distance) {
        best = part;
        distance = v.distance(part.position, point);
    };
    return best;
}

extern fn clock_gettime_nsec_np(clock: c_int) u64;

test "the starter world holds together, the cart drives and a frame is cheap" {
    var p = try Player.init(.{});
    defer p.deinit();
    try p.seconds(3);
    for (p.game.doc.parts.items) |part| {
        try testing.expect(part.position[1] > -0.05 and part.position[1] < 4);
        try testing.expect(@abs(part.position[0]) < 12 and @abs(part.position[2]) < 12);
    }
    const deck = partNear(p.game, .plate, .{ 2.4, 0.27, -2.6 });
    try near(0.27, deck.position[1], 0.05);
    try testing.expect(partNear(p.game, .plate, .{ -1.9, 0.6, -3.3 }).position[1] > 0.3);
    for (p.game.doc.joints.items) |j| if (!model.transmits(j.kind) and !model.jointInfo(j.kind).link) try testing.expect(p.game.sim.jointHandle(j.id) != null);

    // switch the cart's motors on by triggering its deck
    p.in.hands[right].aim.position = .{ 2.4, 2, -1.6 };
    p.aimAt(right, v.add(deck.position, .{ 0, 0.08, -0.65 }));
    try p.frames(1);
    try p.click();
    p.aimAt(right, .{ 0, 3, 0 });
    var total: u64 = 0;
    for (0..180) |_| {
        const start = clock_gettime_nsec_np(8);
        try p.frames(1);
        total += clock_gettime_nsec_np(8) - start;
    }
    try testing.expect(partNear(p.game, .plate, deck.position).position[2] < deck.position[2] - 1);
    const mean = @as(f64, @floatFromInt(total)) / 180 / 1.0e6;
    std.debug.print("starter world: {d:.2} ms per frame of game and physics, {d} parts\n", .{ mean, p.game.doc.parts.items.len });
    try testing.expect(mean < 8);
}

fn bearing(p: *Player, base: u32, kind: catalog.Kind, position: v.Vec3, size: v.Vec3) !u32 {
    const tools = @import("tools.zig");
    const id = try starter.add(p.game, kind, position, .{ .size = size, .rotation = v.axisAngle(.{ 1, 0, 0 }, std.math.pi / 2.0) });
    try p.game.sync();
    const axis: v.Vec3 = .{ 0, 0, 1 };
    _ = try tools.connect(p.game, .hinge, .{ .part = base, .point = position, .normal = axis }, .{ .part = id, .point = position, .normal = axis });
    try p.game.sync();
    return id;
}

fn turning(p: *Player, id: u32) f32 {
    return p.game.sim.world.velocity(p.game.sim.bodyOf(&p.game.doc, id)).angular[2];
}

test "a gear slid along its turning shaft goes into mesh and drives the next" {
    var p = try Player.init(empty);
    defer p.deinit();
    const tools = @import("tools.zig");
    const g = p.game;
    const board = try starter.add(g, .block, .{ 0, 1.2, -2 }, .{ .size = .{ 1.6, 0.8, 0.05 }, .pinned = true });
    const hub = try starter.add(g, .block, .{ -0.3, 1.2, -1.93 }, .{ .size = .{ 0.04, 0.04, 0.06 } });
    const slid = try starter.add(g, .gear, .{ -0.3, 1.2, -1.87 }, .{ .size = .{ 0.2, 0.05, 0.2 } });
    try g.sync();
    const axis: v.Vec3 = .{ 0, 0, 1 };
    const motor = try tools.connect(g, .motor, .{ .part = board, .point = .{ -0.3, 1.2, -1.96 }, .normal = axis }, .{ .part = hub, .point = .{ -0.3, 1.2, -1.93 }, .normal = axis });
    const fork = try tools.connect(g, .piston, .{ .part = hub, .point = .{ -0.3, 1.2, -1.9 }, .normal = axis }, .{ .part = slid, .point = .{ -0.3, 1.2, -1.87 }, .normal = axis });
    const out = try bearing(&p, board, .gear, .{ -0.1, 1.2, -1.75 }, .{ 0.2, 0.05, 0.2 });
    _ = try power(&p, board);
    try g.sync();
    g.doc.joint(motor).?.drive = 1;
    try p.seconds(1);
    try testing.expect(@abs(turning(&p, out)) < 0.5);
    g.doc.joint(fork).?.target = 0.12;
    try p.seconds(2);
    try testing.expect(@abs(turning(&p, out)) > 3);
}

test "an engine drives a gear train at the ratio of the gears" {
    var p = try Player.init(empty);
    defer p.deinit();
    const tools = @import("tools.zig");
    const board = try starter.add(p.game, .block, .{ 0, 1.2, -2 }, .{ .size = .{ 1.6, 0.8, 0.05 }, .pinned = true });
    const small = try bearing(&p, board, .gear, .{ -0.3, 1.2, -1.9 }, .{ 0.2, 0.05, 0.2 });
    const big = try bearing(&p, board, .gear, .{ 0.0, 1.2, -1.9 }, .{ 0.4, 0.05, 0.4 });
    const last = try bearing(&p, board, .gear, .{ 0.3, 1.2, -1.9 }, .{ 0.2, 0.05, 0.2 });
    try testing.expectEqual(2, p.game.sim.couplings.items.len);
    const motor = try starter.add(p.game, .engine, .{ -0.6, 0.16, -1.5 }, .{ .pinned = true });
    try p.game.sync();
    const id = try tools.connect(p.game, .shaft, .{ .part = motor, .point = .{ -0.6, 0.3, -1.5 }, .normal = .{ 0, 1, 0 } }, .{ .part = small, .point = .{ -0.3, 1.2, -1.9 }, .normal = .{ 0, 0, 1 } });
    try p.game.sync();
    const fuel = p.game.doc.part(motor).?.fuel;
    p.game.doc.joint(id).?.drive = 1;
    try p.seconds(3);
    const drive = turning(&p, small);
    try testing.expect(drive > 10);
    try near(-drive / 2, turning(&p, big), drive * 0.02);
    try near(drive, turning(&p, last), drive * 0.02);
    try testing.expect(p.game.doc.part(motor).?.fuel < fuel);
    // an empty tank stops it
    p.game.doc.part(motor).?.fuel = 0;
    try p.seconds(0.1);
    try testing.expectEqual(.off, p.game.sim.bearingOf(p.game.sim.bodyOf(&p.game.doc, small)).?.command.mode);
}

const prefabs = @import("prefabs.zig");
const seat = @import("seat.zig");

fn kindOf(game: *Game, kind: catalog.Kind) *model.Part {
    for (game.doc.parts.items) |*part| if (part.kind == kind) return part;
    unreachable;
}

fn upness(part: model.Part) f32 {
    return v.rotate(part.rotation, .{ 0, 1, 0 })[1];
}

fn forwardOf(part: model.Part) v.Vec3 {
    return v.rotate(part.rotation, .{ 0, 0, -1 });
}

fn drivingSeat(p: *Player) !u32 {
    const id = kindOf(p.game, .seat).id;
    try seat.sit(p.game, id);
    return id;
}

test "the buggy accelerates, steers, brakes and stays upright" {
    var p = try Player.init(empty);
    defer p.deinit();
    try prefabs.buggy(p.game, .{ 0, 0, 0 }, 0);
    try p.seconds(1.5);
    const deck = kindOf(p.game, .plate);
    // at rest it sits level on its springs, clear of the ground
    try testing.expect(upness(deck.*) > 0.999);
    try testing.expect(deck.position[1] > 0.24 and deck.position[1] < 0.37);
    try testing.expect(v.length(deck.position) < 0.5);
    for (p.game.doc.joints.items) |j| if (!model.transmits(j.kind) and !model.jointInfo(j.kind).link) try testing.expect(p.game.sim.jointHandle(j.id) != null);
    const id = try drivingSeat(&p);
    const start = p.game.doc.part(id).?.position;

    var total: u64 = 0;
    p.in.hands[left].stick = .{ 0, 1 };
    for (0..480) |_| {
        const before = clock_gettime_nsec_np(8);
        try p.frames(1);
        total += clock_gettime_nsec_np(8) - before;
    }
    const mean = @as(f64, @floatFromInt(total)) / 480 / 1.0e6;
    var seated = p.game.doc.part(id).?.*;
    const fast = p.game.speed;
    std.debug.print("buggy: {d:.1} m in 4 s, {d:.1} m/s, drift {d:.2} m, up {d:.3}, {d:.2} ms per tick\n", .{ start[2] - seated.position[2], fast, seated.position[0], upness(deck.*), mean });
    try testing.expect(mean < 2);
    try testing.expect(start[2] - seated.position[2] > 10);
    try testing.expect(fast > 6);
    try testing.expect(@abs(seated.position[0]) < 1);
    try testing.expect(upness(deck.*) > 0.97);
    // the view rides along
    try testing.expect(v.distance(p.game.head.position, seated.position) < 1.5);

    // full right lock at speed
    p.in.hands[left].stick = .{ 1, 0.6 };
    try p.seconds(1.5);
    seated = p.game.doc.part(id).?.*;
    std.debug.print("buggy: heading x {d:.2} after right turn, up {d:.3}\n", .{ forwardOf(seated)[0], upness(deck.*) });
    try testing.expect(forwardOf(seated)[0] > 0.5);
    try testing.expect(upness(deck.*) > 0.93);
    p.in.hands[left].stick = .{ 0, -1 };
    var stopped_after: f32 = 0;
    const braking_from = p.game.doc.part(id).?.position;
    while (p.game.speed > 0.4 and stopped_after < 5) : (stopped_after += 0.1) try p.seconds(0.1);
    std.debug.print("buggy: stops in {d:.1} s, {d:.1} m\n", .{ stopped_after, v.distance(braking_from, p.game.doc.part(id).?.position) });
    try testing.expect(stopped_after < 3);
    try testing.expect(upness(deck.*) > 0.93);
    // held on, it backs up
    try p.seconds(2);
    try testing.expect(p.game.speed < -1);
    p.in.hands[left].stick = .{ 0, 0 };

    p.in.hands[right].primary = true;
    try p.frames(2);
    p.in.hands[right].primary = false;
    try p.frames(1);
    try testing.expect(p.game.seated == null);
}

test "the buggy takes a ramp" {
    var p = try Player.init(empty);
    defer p.deinit();
    _ = try starter.add(p.game, .plate, .{ 0, 0.16, -8 }, .{ .size = .{ 2.4, 0.06, 2.6 }, .material = .steel, .pinned = true, .rotation = v.axisAngle(.{ 1, 0, 0 }, 0.14) });
    try prefabs.buggy(p.game, .{ 0, 0, 0 }, 0);
    try p.seconds(1);
    const id = try drivingSeat(&p);
    p.in.hands[left].stick = .{ 0, 1 };
    var highest: f32 = 0;
    for (0..400) |_| {
        try p.frames(1 + chord_frames);
        highest = @max(highest, p.game.doc.part(id).?.position[1]);
    }
    p.in.hands[left].stick = .{ 0, 0 };
    try p.seconds(2);
    const at = p.game.doc.part(id).?.*;
    std.debug.print("ramp: peak {d:.2} m, lands at z {d:.1} with up {d:.3}\n", .{ highest, at.position[2], upness(at) });
    try testing.expect(highest > 0.8);
    try testing.expect(at.position[2] < -11);
    try testing.expect(upness(at) > 0.93);
}

test "a motor binds to a stick, and reversed" {
    const drive = @import("drive.zig");
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    _ = try starter.add(p.game, .seat, .{ 0, 0.3, -1.5 }, .{ .pinned = true });
    _ = try starter.add(p.game, .block, .{ 0.5, 1, -1.5 }, .{ .pinned = true });
    _ = try starter.add(p.game, .beam, .{ 0.5, 1.3, -1.5 }, .{ .size = .{ 0.4, 0.06, 0.06 } });
    try p.game.sync();
    const tools = @import("tools.zig");
    const items = p.game.doc.parts.items;
    try p.game.doc.weld(testing.allocator, items[0].id, items[1].id);
    try p.game.sync();
    const id = try tools.connect(p.game, .motor, .{ .part = items[1].id, .point = .{ 0.5, 1.15, -1.5 }, .normal = .{ 0, 1, 0 } }, .{ .part = items[2].id, .point = .{ 0.5, 1.3, -1.5 }, .normal = .{ 0, 1, 0 } });
    try p.game.sync();
    var value: u8 = 0;
    for (0..40) |_| {
        value = drive.nextControl(value);
        const c: drive.Control = @bitCast(value);
        if (c.channel == .right_x and c.reversed) break;
    }
    p.game.doc.joint(id).?.control = value;
    const block_id = items[1].id;
    const beam_id = items[2].id;
    _ = try power(&p, block_id);
    _ = try drivingSeat(&p);
    p.in.hands[right].stick = .{ 1, 0 };
    try p.seconds(0.5);
    const turning_about = p.game.sim.world.velocity(p.game.sim.bodyOf(&p.game.doc, beam_id)).angular[1];
    try near(-6, turning_about, 0.5);
}

test "the crane follows the sticks and holds when they are let go" {
    var p = try Player.init(empty);
    defer p.deinit();
    try prefabs.crane(p.game, .{ 0, 0, -3 }, 0);
    try p.seconds(2);
    const tip = p.game.doc.parts.items[6].id;
    const load = p.game.doc.parts.items[7].id;
    const rest = p.game.doc.part(tip).?.position;
    // it holds its built shape under its own weight
    try near(1.79, rest[1], 0.12);
    _ = try drivingSeat(&p);
    const looking = v.rotate(p.game.head.rotation, .{ 0, 0, -1 });

    p.in.hands[right].stick = .{ 0, 1 };
    try p.seconds(1);
    p.in.hands[right].stick = .{ 0, 0 };
    try p.seconds(1.5);
    const raised = p.game.doc.part(tip).?.position;
    try testing.expect(raised[1] > rest[1] + 0.5);
    try testing.expect(p.game.doc.part(load).?.position[1] > 1.2);

    p.in.hands[left].stick = .{ 1, 0 };
    try p.seconds(2);
    p.in.hands[left].stick = .{ 0, 0 };
    try p.seconds(1.5);
    const extended = p.game.doc.part(tip).?.position;
    try testing.expect(v.distance(extended, .{ 0, extended[1], -3 }) > v.distance(raised, .{ 0, raised[1], -3 }) + 0.2);

    p.in.hands[right].stick = .{ 1, 0 };
    try p.seconds(1.5);
    p.in.hands[right].stick = .{ 0, 0 };
    try p.seconds(2);
    const slewed = p.game.doc.part(tip).?.position;
    try testing.expect(@abs(slewed[0]) > 1);
    // the cab turned, and the view with it
    try testing.expect(v.dot(looking, v.rotate(p.game.head.rotation, .{ 0, 0, -1 })) < 0.8);
    try p.seconds(2);
    try testing.expect(v.distance(slewed, p.game.doc.part(tip).?.position) < 0.05);
}

test "every prefab places from the menu and survives running" {
    var p = try Player.init(empty);
    defer p.deinit();
    // machines only; buildings are tested below
    for (std.enums.values(prefabs.Kind)[0..4], 0..) |kind, i| {
        try p.choose(.{ .prefab = kind });
        const x = @as(f32, @floatFromInt(i)) * 5 - 8;
        p.in.hands[right].aim.position = .{ 0.3, 2.5, -0.3 };
        try p.clickAt(.{ x, 0, -6 });
    }
    try p.seconds(4);
    for (p.game.doc.parts.items) |part| {
        try testing.expect(part.position[1] > -0.05 and part.position[1] < 3);
        try testing.expect(part.position[2] < -2 and part.position[2] > -10);
    }
    for (p.game.doc.joints.items) |j| if (!model.transmits(j.kind) and !model.jointInfo(j.kind).link) try testing.expect(p.game.sim.jointHandle(j.id) != null);
    try testing.expectEqual(2, p.game.sim.couplings.items.len);
    try p.game.undo();
    try testing.expect(p.game.doc.parts.items.len > 0);
}

test "the cart drives and steers from its seat" {
    var p = try Player.init(empty);
    defer p.deinit();
    try prefabs.cart(p.game, .{ 0, 0, 0 }, 0);
    try p.seconds(1);
    const id = try drivingSeat(&p);
    p.in.hands[left].stick = .{ 0, 1 };
    try p.seconds(2);
    try testing.expect(p.game.doc.part(id).?.position[2] < -1.5);
    p.in.hands[left].stick = .{ -1, 0 };
    try p.seconds(1.5);
    try testing.expect(forwardOf(p.game.doc.part(id).?.*)[0] < -0.4);
}

test "the controllers buzz on grab and snap, and rumble with the engine" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    _ = try block(&p, .{ 0, 0.1, -1.5 });
    _ = try block(&p, .{ 0.8, 0.1, -1.5 });
    p.aimAt(right, .{ 0.8, 0.1, -1.5 });
    try p.frames(1);
    p.in.hands[right].squeeze = 1;
    // the grab is held back while a trigger could still follow
    for (0..chord_frames) |_| {
        try p.frames(1);
        if (p.game.hands[right].hold != null) break;
    }
    try testing.expect(p.game.haptics[right].amplitude > 0);
    p.aimAt(right, .{ 0.24, 0.12, -1.5 });
    var snapped: f32 = 0;
    for (0..3) |_| {
        try p.frames(1);
        snapped = @max(snapped, p.game.haptics[right].amplitude);
    }
    try testing.expect(snapped > 0);
    p.in.hands[right].squeeze = 0;
    try p.frames(2);
    try testing.expectEqual(0, p.game.haptics[right].amplitude);

    try p.choose(.clear);
    p.game.setFrozen(false);
    try prefabs.buggy(p.game, .{ 0, 0, -3 }, 0);
    try p.seconds(0.5);
    _ = try drivingSeat(&p);
    p.in.hands[left].stick = .{ 0, 1 };
    try p.frames(3 + chord_frames);
    for (p.game.haptics) |h| try testing.expect(h.amplitude > 0.1);
}

const Rig = struct { battery: u32, lever: u32, post: u32, wheel: u32, motor: u32 };

/// Battery, switch and a motor turning a wheel on a post.
fn circuit(p: *Player) !Rig {
    const post = try starter.add(p.game, .block, .{ 0, 1, -2 }, .{ .pinned = true });
    const wheel = try starter.add(p.game, .small_wheel, .{ 0.2, 1, -2 }, .{});
    const battery = try starter.add(p.game, .battery, .{ -1, 0.1, -2 }, .{});
    const lever = try starter.add(p.game, .switch_box, .{ -0.5, 0.07, -2 }, .{ .pinned = true });
    try p.game.sync();
    const motor = try @import("tools.zig").connect(p.game, .motor, .{ .part = post, .point = .{ 0, 1, -2 }, .normal = .{ 1, 0, 0 } }, .{ .part = wheel, .point = .{ 0.2, 1, -2 }, .normal = .{ 1, 0, 0 } });
    p.game.doc.joint(motor).?.drive = 1;
    try prefabs.link(p.game, .wire, battery, lever);
    try prefabs.link(p.game, .wire, lever, post);
    try p.game.sync();
    return .{ .battery = battery, .lever = lever, .post = post, .wheel = wheel, .motor = motor };
}

fn spin(p: *Player, id: u32) f32 {
    return v.length(p.game.sim.world.velocity(p.game.sim.bodyOf(&p.game.doc, id)).angular);
}

test "a motor needs current, and a switch cuts it" {
    var p = try Player.init(empty);
    defer p.deinit();
    const c = try circuit(&p);
    try p.seconds(0.5);
    try near(0, spin(&p, c.wheel), 0.1);
    // touching the switch with a hand flips it
    p.in.hands[right].grip.position = .{ -0.5, 0.07, -2 };
    try p.frames(2);
    try testing.expectEqual(1, p.game.doc.part(c.lever).?.state);
    const full = p.game.doc.part(c.battery).?.fuel;
    try p.seconds(1);
    try near(6, spin(&p, c.wheel), 0.5);
    try testing.expect(p.game.doc.part(c.battery).?.fuel < full);
    // a flat battery stops it
    p.game.doc.part(c.battery).?.fuel = 0;
    try p.seconds(1);
    try testing.expectEqual(.off, p.game.sim.jointState(c.motor).?.command.mode);
}

test "a button turns a motor round, and a wire lights a lamp" {
    var p = try Player.init(empty);
    defer p.deinit();
    const c = try circuit(&p);
    p.game.doc.part(c.lever).?.state = 1;
    const button = try starter.add(p.game, .button, .{ -0.5, 0.05, -2.5 }, .{ .pinned = true });
    const lamp = try starter.add(p.game, .lamp, .{ -0.5, 0.09, -3 }, .{});
    try p.game.sync();
    try prefabs.link(p.game, .wire, c.lever, button);
    try prefabs.link(p.game, .wire, button, lamp);
    try p.game.sync();
    try p.seconds(1);
    try testing.expect(p.game.networks.live[p.game.doc.index(lamp).?]);
    const wheel = p.game.sim.bodyOf(&p.game.doc, c.wheel);
    try near(-6, p.game.sim.world.velocity(wheel).angular[0], 0.5);
    try testing.expect(p.game.flip(button));
    try p.seconds(1);
    try near(6, p.game.sim.world.velocity(wheel).angular[0], 0.5);
}

test "a shaft turns an alternator, which charges the battery" {
    var p = try Player.init(empty);
    defer p.deinit();
    const engine = try starter.add(p.game, .engine, .{ 0, 0.16, -2 }, .{ .pinned = true });
    const alternator = try starter.add(p.game, .alternator, .{ 0.5, 0.08, -2 }, .{ .pinned = true });
    const battery = try starter.add(p.game, .battery, .{ 1, 0.1, -2 }, .{ .pinned = true });
    try p.game.sync();
    try prefabs.link(p.game, .shaft, engine, alternator);
    try prefabs.link(p.game, .wire, alternator, battery);
    try p.game.sync();
    p.game.doc.part(battery).?.fuel = 100;
    try p.seconds(1);
    try near(100, p.game.doc.part(battery).?.fuel, 1e-3);
    for (p.game.doc.joints.items) |*j| if (j.kind == .shaft) {
        j.drive = 1;
    };
    try p.seconds(2);
    try testing.expect(p.game.doc.part(battery).?.fuel > 100.2);
    try testing.expect(p.game.doc.part(engine).?.fuel < 2);
}

test "pipes feed an engine, and a valve shuts them" {
    var p = try Player.init(empty);
    defer p.deinit();
    const tank = try starter.add(p.game, .tank, .{ 0, 0.125, -2 }, .{ .pinned = true });
    const valve = try starter.add(p.game, .valve, .{ 0.5, 0.06, -2 }, .{ .pinned = true });
    const engine = try starter.add(p.game, .engine, .{ 1, 0.16, -2 }, .{ .pinned = true });
    try p.game.sync();
    try prefabs.link(p.game, .hose, tank, valve);
    try prefabs.link(p.game, .hose, valve, engine);
    try p.game.sync();
    const systems = @import("systems.zig");
    try testing.expectEqual(tank, systems.fuelSource(p.game, p.game.doc.part(engine).?).?.id);
    try testing.expect(p.game.flip(valve));
    try testing.expectEqual(engine, systems.fuelSource(p.game, p.game.doc.part(engine).?).?.id);
}

test "a powered pump moves water, and a nozzle pushes back" {
    var p = try Player.init(empty);
    defer p.deinit();
    const full = try starter.add(p.game, .water_tank, .{ 0, 0.25, -2 }, .{ .pinned = true });
    const pump = try starter.add(p.game, .pump, .{ 0.6, 0.08, -2 }, .{ .pinned = true });
    const other = try starter.add(p.game, .water_tank, .{ 1.2, 0.25, -2 }, .{ .pinned = true });
    const battery = try starter.add(p.game, .battery, .{ 0.6, 0.1, -1.5 }, .{ .pinned = true });
    try p.game.sync();
    p.game.doc.part(other).?.fuel = 0;
    try prefabs.link(p.game, .hose, full, pump);
    try prefabs.link(p.game, .hose, pump, other);
    try p.game.sync();
    try p.seconds(1);
    try near(0, p.game.doc.part(other).?.fuel, 1e-3);
    try prefabs.link(p.game, .wire, battery, pump);
    try p.game.sync();
    try p.seconds(1);
    try near(2, p.game.doc.part(other).?.fuel, 0.1);

    // swap the second tank for a loose nozzle pointing down, which takes off
    p.game.doc.removePart(testing.allocator, other);
    const nozzle = try starter.add(p.game, .nozzle, .{ 1.2, 0.5, -2 }, .{ .rotation = v.axisAngle(.{ 1, 0, 0 }, std.math.pi) });
    try p.game.sync();
    try prefabs.link(p.game, .hose, pump, nozzle);
    try p.game.sync();
    try p.seconds(0.3);
    try testing.expect(p.game.networks.jet[p.game.doc.index(nozzle).?]);
    try testing.expect(p.game.doc.part(nozzle).?.position[1] > 0.6);
}

const building = @import("building.zig");
const walk = @import("walk.zig");
const locomotion = @import("locomotion.zig");
const body = @import("body.zig");
const rideview = @import("rideview.zig");

test "walls, floors and openings are built with the build tool" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    p.in.hands[right].aim.position = .{ 0.3, 2.4, -0.3 };
    try p.choose(.{ .piece = .wall });
    p.aimAt(right, .{ -2, 0, -3 });
    p.in.hands[right].trigger = 1;
    try p.frames(2 + chord_frames);
    p.aimAt(right, .{ 2, 0, -3 });
    try p.frames(2);
    p.in.hands[right].trigger = 0;
    try p.frames(2);
    try testing.expectEqual(1, p.game.doc.parts.items.len);
    const wall = p.game.doc.parts.items[0];
    try near(4.16, wall.size[0], 0.01);
    try near(1.3, wall.position[1], 0.01);
    try testing.expect(p.game.sim.anchoredPart(&p.game.doc, wall.id));

    try p.choose(.{ .piece = .window });
    try p.clickAt(.{ 0, 1.5, -2.92 });
    // two sides, sill, lintel and glass in one body
    try testing.expectEqual(5, p.game.doc.parts.items.len);
    try testing.expectEqual(1, p.game.sim.assemblies.items.len);
    try p.game.undo();
    try testing.expectEqual(1, p.game.doc.parts.items.len);
}

test "the player stops at a wall, walks through a doorway and climbs stairs" {
    var p = try Player.init(.{ .starter = false });
    defer p.deinit();
    _ = try p.game.doc.addPart(testing.allocator, building.wallPart(.{ -2, 0, -1.5 }, .{ 2, 0, -1.5 }, 0.16).?);
    try p.game.sync();
    p.in.hands[left].stick = .{ 0, 1 };
    try p.seconds(2);
    try near(-1.5 + 0.08 + walk.radius, p.game.head.position[2], 0.03);

    try testing.expect(try building.cut(p.game, p.game.doc.parts.items[0].id, .{ 0, 1, -1.5 }, .doorway, 1));
    try p.game.sync();
    try p.seconds(1);
    try testing.expect(p.game.head.position[2] < -2.5);

    try building.stairs(p.game, .{ 0, 0, -3.5 }, 0, false);
    try p.game.sync();
    var highest: f32 = 0;
    for (0..360) |_| {
        try p.frames(1);
        highest = @max(highest, p.game.feet);
    }
    try near(2.66, highest, 0.05);
}

test "the player walks up a ramp and teleports" {
    var p = try Player.init(.{ .starter = false });
    defer p.deinit();
    try building.ramp(p.game, .{ 0, 0, -2.5 }, 0);
    try p.game.sync();
    p.in.hands[left].stick = .{ 0, 1 };
    try p.seconds(1.6);
    try testing.expect(p.game.feet > 0.6);
    p.in.hands[left].stick = .{ 0, 0 };
    p.in.hands[right].aim.position = .{ 0.3, 2.5, -0.3 };
    // a spot on the floor to the side, in tracking space
    p.aimAt(right, .{ 3, 0, 1 });
    try p.frames(1);
    const spot = p.game.hands[right].aim.point;
    p.in.hands[left].stick_click = true;
    try p.frames(30);
    try near(spot[0], p.game.head.position[0], 0.01);
    try near(spot[2], p.game.head.position[2], 0.01);
    try near(0, p.game.feet, 0.01);
}

test "a hinged door swings and a button opens the garage door" {
    var p = try Player.init(empty);
    defer p.deinit();
    try prefabs.house(p.game, .{ 0, 0, -6 }, 0);
    try p.seconds(2);
    var door: model.Part = undefined;
    var panel: model.Part = undefined;
    for (p.game.doc.parts.items) |part| {
        if (part.kind != .door) continue;
        if (part.size[0] > 2) panel = part else door = part;
    }
    // at rest both stay shut
    try near(-3.5, p.game.doc.part(door.id).?.position[2], 0.05);
    try near(-3.5, p.game.doc.part(panel.id).?.position[2], 0.05);
    for (p.game.doc.joints.items) |j| if (!model.jointInfo(j.kind).link) try testing.expect(p.game.sim.jointHandle(j.id) != null);
    try testing.expect(p.game.networks.live[p.game.doc.index(kindOf(p.game, .lamp).id).?]);

    p.game.sim.world.addImpulse(p.game.sim.bodyOf(&p.game.doc, door.id), .{ 0, 0, -60 }, door.position);
    try p.seconds(1);
    try testing.expect(p.game.doc.part(door.id).?.position[2] < -3.7);

    const button = kindOf(p.game, .button).id;
    try testing.expect(p.game.flip(button));
    try p.seconds(4);
    const open = p.game.doc.part(panel.id).?.*;
    // tilted up and into the garage, clear of the doorway
    try testing.expect(open.position[1] > 2);
    try testing.expect(open.position[2] < -4);
    try testing.expect(walk.blocked(p.game, open.position[0], -3.5, 0.06) == null);
    try testing.expect(p.game.flip(button));
    try p.seconds(4);
    try near(-3.5, p.game.doc.part(panel.id).?.position[2], 0.1);

    const bytes = try p.game.doc.serialize(testing.allocator);
    defer testing.allocator.free(bytes);
    var copy: model.Doc = .{};
    defer copy.deinit(testing.allocator);
    try copy.deserialize(testing.allocator, bytes);
    try testing.expectEqual(p.game.doc.parts.items.len, copy.parts.items.len);
    try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(p.game.doc.joints.items), std.mem.sliceAsBytes(copy.joints.items));
    std.debug.print("house: {d} parts\n", .{p.game.doc.parts.items.len});
}

test "the starter world's garage keeps its car and the workbench stays clear" {
    var p = try Player.init(.{});
    defer p.deinit();
    try p.seconds(3);
    var total: u64 = 0;
    for (0..240) |_| {
        const start = clock_gettime_nsec_np(8);
        try p.game.update(p.in);
        total += clock_gettime_nsec_np(8) - start;
    }
    try testing.expect(@as(f64, @floatFromInt(total)) / 240 / 1.0e6 < 2);
    try testing.expect(walk.blocked(p.game, 0, 0, 0) == null);
    // the buggy rests on the garage floor, behind the shut door
    var found = false;
    for (p.game.doc.parts.items) |part| if (part.kind == .engine and part.position[0] < -3 and part.position[2] < -6) {
        found = true;
    };
    try testing.expect(found);
}

/// One random thing a clumsy player does.
fn mischief(p: *Player, random: std.Random) !void {
    const g = p.game;
    const hand = &p.in.hands[random.uintLessThan(usize, 2)];
    const parts = g.doc.parts.items;
    var target: v.Vec3 = .{ random.float(f32) * 12 - 6, random.float(f32) * 2, random.float(f32) * 12 - 8 };
    if (parts.len > 0 and random.boolean()) target = parts[random.uintLessThan(usize, parts.len)].position;
    switch (random.uintLessThan(u32, 20)) {
        0, 1, 2, 3 => {
            const at = v.unapply(g.worldFromStage(), target);
            hand.aim.rotation = v.fromTo(.{ 0, 0, -1 }, v.sub(at, hand.aim.position));
            hand.grip.rotation = hand.aim.rotation;
        },
        4 => if (random.boolean()) {
            hand.grip.position = v.unapply(g.worldFromStage(), target);
        } else {
            const both: f32 = if (hand.trigger > 0) 0 else 1;
            hand.trigger = both;
            hand.squeeze = both;
        },
        5 => hand.grip.position = .{ random.float(f32) - 0.5, random.float(f32) * 2, random.float(f32) - 0.7 },
        6, 7, 8 => hand.trigger = if (hand.trigger > 0) 0 else 1,
        9, 10 => hand.squeeze = if (hand.squeeze > 0) 0 else 1,
        11 => hand.primary = !hand.primary,
        12 => hand.secondary = !hand.secondary,
        13 => hand.stick_click = !hand.stick_click,
        14 => hand.stick = if (random.boolean()) .{ 0, 0 } else .{ random.float(f32) * 2 - 1, random.float(f32) * 2 - 1 },
        15 => hand.tracked = random.uintLessThan(u32, 8) != 0,
        16 => p.in.head = .{ .position = .{ random.float(f32) - 0.5, 0.9 + random.float(f32), random.float(f32) - 0.5 }, .rotation = v.yaw(random.float(f32) * 6) },
        17 => try menu.run(g, .{ .tool = random.enumValue(@import("tools.zig").Tool) }),
        18 => switch (random.uintLessThan(u32, 8)) {
            0 => try menu.run(g, .{ .part = random.enumValue(catalog.Kind) }),
            1 => try menu.run(g, .{ .joint = random.enumValue(model.JointKind) }),
            2 => try menu.run(g, .{ .prefab = random.enumValue(@import("prefabs.zig").Kind) }),
            3 => try menu.run(g, .{ .piece = random.enumValue(@import("building.zig").Piece) }),
            4 => try menu.run(g, .{ .paint = random.uintLessThan(u8, catalog.paints.len) }),
            5 => try menu.run(g, .{ .material = random.enumValue(catalog.Material) }),
            6 => try menu.run(g, ([_]menu.Action{ .grid, .angle, .surface, .help, .freeze, .undo, .level, .whole, .bring_back, .daytime, .clock })[random.uintLessThan(usize, 11)]),
            else => switch (random.uintLessThan(u32, 12)) {
                0 => try menu.run(g, .{ .save = 1 + random.uintLessThan(u8, 3) }),
                1 => try menu.run(g, .{ .load = 1 + random.uintLessThan(u8, 3) }),
                2 => try menu.run(g, .new_world),
                3 => try menu.run(g, .clear),
                4, 5 => if (g.library.items.items.len > 0) {
                    try g.browser.pick(g, .{ .blueprint = g.library.items.items[random.uintLessThan(usize, g.library.items.items.len)].number });
                },
                6 => if (parts.len > 0) try @import("blueprint.zig").capture(g, parts[random.uintLessThan(usize, parts.len)].id),
                else => {},
            },
        },
        // sit down somewhere
        else => for (parts) |part| if (part.kind == .seat and random.boolean()) {
            @import("seat.zig").sit(g, part.id) catch {};
            break;
        },
    }
}

test "random presses for many frames neither crash nor lose the numbers" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var path: [128]u8 = undefined;
    const dir = try std.fmt.bufPrint(&path, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    const seeds = if (std.c.getenv("FUZZ_SEEDS")) |s| try std.fmt.parseInt(u64, std.mem.span(s), 10) else 2;
    for (0..seeds) |seed| {
        errdefer std.debug.print("seed {d}\n", .{seed});
        var prng = std.Random.DefaultPrng.init(seed);
        const random = prng.random();
        var p = try Player.init(.{ .save_dir = dir });
        defer p.deinit();
        for (0..6000) |frame| {
            if (frame % 4 == 0) try mischief(&p, random);
            try p.game.update(p.in);
            _ = try p.game.scene();
            for (p.game.doc.parts.items) |part| for (part.position ++ part.rotation) |c| try testing.expect(std.math.isFinite(c));
            for (p.game.head.position) |c| try testing.expect(std.math.isFinite(c));
        }
    }
}

test "a full world refuses more, whole, and carries on" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    for (0..model.max_parts - 3) |i| {
        _ = try starter.add(p.game, .block, .{ @floatFromInt(i % 64), 0.1, -10 - @as(f32, @floatFromInt(i / 64)) }, .{ .pinned = true });
    }
    try p.game.sync();
    const full = p.game.doc.parts.items.len;
    try p.choose(.{ .prefab = .house });
    try p.clickAt(.{ 0, 0, -4 });
    try testing.expectEqual(full, p.game.doc.parts.items.len);
    try testing.expectEqualStrings("World is full", p.game.message[0..p.game.message_len]);
    try p.choose(.{ .part = .block });
    for (0..5) |i| try p.clickAt(.{ @floatFromInt(i), 0, -3 });
    try testing.expectEqual(model.max_parts, p.game.doc.parts.items.len);
    try p.choose(.{ .tool = .copy });
    try p.clickAt(.{ 0, 0.1, -3 });
    try testing.expectEqual(model.max_parts, p.game.doc.parts.items.len);
}

test "a two-wheel cart built by hand from parts drives from its seat" {
    var p = try Player.init(empty);
    defer p.deinit();
    const tap = struct {
        fn a(q: *Player) !void {
            try menu.run(q.game, .freeze);
            try q.frames(1);
        }
    }.a;
    p.in.hands[right].aim.position = .{ 0.3, 1.6, -0.3 };
    try tap(&p);
    try testing.expect(p.game.frozen);
    try p.choose(.{ .part = .plate });
    try p.clickAt(.{ 0, 0, -1.6 });
    // lift it to axle height
    p.in.hands[right].grip = .{ .position = p.game.doc.parts.items[0].position };
    try p.choose(.{ .tool = .grab });
    try p.frames(1);
    p.in.hands[right].squeeze = 1;
    try p.frames(2 + chord_frames);
    p.in.hands[right].grip.position[1] += 0.14;
    try p.frames(2);
    p.in.hands[right].squeeze = 0;
    try p.frames(2);
    const plate = p.game.doc.parts.items[0];
    p.in.hands[right].aim.position = .{ 0.3, 1.6, -0.3 };
    try p.choose(.{ .part = .small_wheel });
    // at each end face, from the side
    for ([_]f32{ -1, 1 }) |side| {
        p.in.hands[right].aim.position = .{ 1.2 * side, 0.3, -1.3 };
        try p.clickAt(.{ 0.5 * side, plate.position[1], -1.6 });
    }
    p.in.hands[right].aim.position = .{ 0.3, 1.6, -0.3 };
    try p.choose(.{ .part = .battery });
    try p.clickAt(.{ -0.25, plate.position[1] + 0.015, -1.6 });
    try p.choose(.{ .part = .seat });
    try p.clickAt(.{ 0.2, plate.position[1] + 0.015, -1.55 });
    try testing.expectEqual(5, p.game.doc.parts.items.len);
    try testing.expectEqual(5, p.game.sim.assemblies.items.len);
    for (p.game.doc.parts.items[3..]) |on| try p.game.doc.weld(testing.allocator, plate.id, on.id);
    try p.game.sync();
    try testing.expectEqual(3, p.game.sim.assemblies.items.len);

    const wheels = [2]model.Part{ p.game.doc.parts.items[1], p.game.doc.parts.items[2] };
    try p.choose(.{ .joint = .motor });
    for (wheels) |wheel| {
        try p.clickAt(.{ -0.1, plate.position[1] + 0.015, -1.33 });
        try p.clickAt(wheel.position);
    }
    try testing.expectEqual(2, p.game.doc.joints.items.len);
    try p.choose(.{ .joint = .wire });
    try p.clickAt(p.game.doc.parts.items[3].position);
    try p.clickAt(.{ -0.4, plate.position[1] + 0.015, -1.4 });
    try testing.expectEqual(3, p.game.doc.joints.items.len);
    try testing.expectEqual(p.game.doc.parts.items[0].id, p.game.doc.joints.items[2].b);

    try tap(&p);
    try p.seconds(1);
    try p.choose(.{ .tool = .grab });
    try p.clickAt(p.game.doc.parts.items[4].position);
    try testing.expect(p.game.seated != null);
    const start = p.game.doc.parts.items[0].position;
    p.in.hands[left].stick = .{ 0, 1 };
    try p.seconds(2);
    p.in.hands[right].trigger = 0;
    const moved = v.distance(p.game.doc.parts.items[0].position, start);
    std.debug.print("hand-built cart: {d:.2} m in 2 s, plate at {any}\n", .{ moved, p.game.doc.parts.items[0].position });
    try testing.expect(moved > 0.5);
    try tap(&p);
    try testing.expect(p.game.seated == null);
}

test "starting over brings the player home, and the save from before is still there" {
    var p = try Player.init(.{});
    defer p.deinit();
    try p.seconds(0.5);
    p.in.hands[left].stick = .{ 0, -1 };
    try p.seconds(2);
    p.in.hands[left].stick = .{ 0, 0 };
    try testing.expect(p.game.head.position[2] > 2);
    try p.choose(.new_world);
    try p.frames(2);
    try near(0, p.game.head.position[0], 0.01);
    try near(0, p.game.head.position[2], 0.01);
}

test "a machine or a copy placed onto another is not thrown apart" {
    var p = try Player.init(.{});
    defer p.deinit();
    try p.seconds(1);
    p.in.hands[right].aim.position = .{ 2.4, 2, -1 };
    const cart = partNear(p.game, .plate, .{ 2.4, 0.27, -2.6 }).position;
    try p.choose(.{ .prefab = .cart });
    try p.clickAt(cart);
    try p.choose(.{ .tool = .copy });
    p.aimAt(right, .{ -1.9, 0.6, -3.3 });
    try p.frames(1);
    try p.click();
    var top: f32 = 0;
    for (0..360) |_| {
        try p.frames(1);
        for (p.game.sim.assemblies.items) |a| if (!a.anchored) {
            top = @max(top, v.length(p.game.sim.world.velocity(a.body).linear));
        };
    }
    std.debug.print("placed on top: fastest {d:.1} m/s\n", .{top});
    try testing.expect(top < 8);
}

fn pilot(p: *Player) !u32 {
    try prefabs.mecha(p.game, .{ 0, 0, -3 }, 0);
    try p.seconds(1);
    const id = kindOf(p.game, .seat).id;
    try seat.sit(p.game, id);
    return id;
}

fn standing(p: *Player, id: u32) !void {
    const part = p.game.doc.part(id).?.*;
    try testing.expect(upness(part) > 0.97);
    try testing.expect(part.position[1] > 1.6 and part.position[1] < 2.2);
}

test "the mecha walks, turns, walks back and stands for minutes after being left" {
    var p = try Player.init(empty);
    defer p.deinit();
    const id = try pilot(&p);
    const start = p.game.doc.part(id).?.position;
    p.in.hands[left].stick = .{ 0, 1 };
    try p.seconds(10);
    const there = p.game.doc.part(id).?.position;
    try testing.expect(start[2] - there[2] > 4.5);
    try near(start[0], there[0], 0.5);
    try standing(&p, id);
    // about half a turn
    p.in.hands[left].stick = .{ 1, 0 };
    while (forwardOf(p.game.doc.part(id).?.*)[2] < 0.9) {
        try p.seconds(0.25);
        try standing(&p, id);
        try testing.expect(p.game.time < 40);
    }
    p.in.hands[left].stick = .{ 0, 1 };
    try p.seconds(6);
    try testing.expect(p.game.doc.part(id).?.position[2] - there[2] > 2);
    p.in.hands[left].stick = .{ 0, -1 };
    try p.seconds(4);
    try standing(&p, id);
    p.in.hands[left].stick = .{ -0.7, 0.7 };
    try p.seconds(5);
    try standing(&p, id);
    // let go mid-stride and leave
    p.in.hands[left].stick = .{ 0, 0 };
    p.in.hands[right].primary = true;
    try p.frames(2);
    p.in.hands[right].primary = false;
    try p.frames(1);
    try testing.expect(p.game.seated == null);
    try p.seconds(5);
    const stood = p.game.doc.part(id).?.position;
    try p.seconds(180);
    try standing(&p, id);
    try testing.expect(v.distance(stood, p.game.doc.part(id).?.position) < 0.1);
}

test "the mecha walks up a ramp and over its top" {
    var p = try Player.init(empty);
    defer p.deinit();
    _ = try starter.add(p.game, .plate, .{ 0, 0.16, -6 }, .{ .size = .{ 3, 0.06, 2.4 }, .material = .steel, .pinned = true, .rotation = v.axisAngle(.{ 1, 0, 0 }, 0.14) });
    const id = try pilot(&p);
    p.in.hands[left].stick = .{ 0, 1 };
    var highest: f32 = 0;
    for (0..40) |_| {
        try p.seconds(0.5);
        const part = p.game.doc.part(id).?.*;
        highest = @max(highest, part.position[1]);
        try testing.expect(upness(part) > 0.95);
    }
    const end = p.game.doc.part(id).?.position;
    try testing.expect(highest > 1.95);
    try testing.expect(end[2] < -8);
    try standing(&p, id);
}

test "the mecha's arms follow the sticks and its claws lift a block" {
    var p = try Player.init(empty);
    defer p.deinit();
    const id = try pilot(&p);
    const hand = kindOf(p.game, .claw).*;
    const load = try starter.add(p.game, .block, .{ 0, 0, 0 }, .{ .material = .aluminium });
    var at = @import("claw.zig").mouth(hand);
    at[1] -= 0.02;
    p.game.doc.part(load).?.position = at;
    try p.game.sync();
    const side: usize = if (hand.position[0] > 0) right else left;
    p.in.hands[side].trigger = 1;
    try p.frames(3 + chord_frames);
    try testing.expect(p.game.claws.find(hand.id) != null);
    p.in.hands[right].stick = .{ 0, 1 };
    try p.seconds(1);
    p.in.hands[right].stick = .{ 0, 0 };
    try p.seconds(1);
    try testing.expect(p.game.doc.part(load).?.position[1] > at[1] + 0.3);
    try standing(&p, id);
    // carrying it, the mecha still walks
    p.in.hands[left].stick = .{ 0, 1 };
    try p.seconds(5);
    p.in.hands[left].stick = .{ 0, 0 };
    try standing(&p, id);
    try testing.expect(p.game.doc.part(load).?.position[2] < at[2] - 2);
    p.in.hands[side].trigger = 0;
    try p.seconds(2);
    try testing.expect(p.game.claws.find(hand.id) == null);
    try testing.expect(p.game.doc.part(load).?.position[1] < 0.5);
    try standing(&p, id);
}

test "a saved walker walks again after loading" {
    var p = try Player.init(empty);
    defer p.deinit();
    var id = try pilot(&p);
    p.in.hands[left].stick = .{ 0, 1 };
    try p.seconds(2.3);
    const bytes = try p.game.doc.serialize(testing.allocator);
    defer testing.allocator.free(bytes);
    seat.leave(p.game);
    p.game.sim.clear();
    try p.game.doc.deserialize(testing.allocator, bytes);
    try p.game.sync();
    id = kindOf(p.game, .seat).id;
    try seat.sit(p.game, id);
    const start = p.game.doc.part(id).?.position;
    try p.seconds(6);
    try testing.expect(v.distance(start, p.game.doc.part(id).?.position) > 2.5);
    try standing(&p, id);
}

/// Legs put together like a player would: servo joints, then the bind tool until it says gait.
fn legged(p: *Player, rows: []const f32) !u32 {
    const g = p.game;
    const tools = @import("tools.zig");
    const deck = try starter.add(g, .plate, .{ 0, 0.9, -3 }, .{ .size = .{ 0.8, 0.08, 1.2 } });
    const driver = try starter.add(g, .seat, .{ 0, 1.24, -3 }, .{});
    try prefabs.weld(g, deck, driver);
    _ = try power(p, deck);
    for (rows) |z| for ([_]f32{ -0.3, 0.3 }) |x| {
        const thigh = try starter.add(g, .beam, .{ x, 0.66, z }, .{ .size = .{ 0.08, 0.4, 0.08 } });
        const shin = try starter.add(g, .beam, .{ x, 0.26, z }, .{ .size = .{ 0.08, 0.4, 0.08 } });
        const foot = try starter.add(g, .block, .{ x, 0.03, z }, .{ .size = .{ 0.26, 0.06, if (rows.len > 1) 0.26 else 0.5 }, .material = .rubber });
        try prefabs.weld(g, shin, foot);
        try g.sync();
        for ([_]struct { a: u32, b: u32, y: f32 }{ .{ .a = deck, .b = thigh, .y = 0.86 }, .{ .a = thigh, .b = shin, .y = 0.46 } }) |j| {
            const at: v.Vec3 = .{ x, j.y, z };
            const id = try tools.connect(g, .servo, .{ .part = j.a, .point = at, .normal = .{ 1, 0, 0 } }, .{ .part = j.b, .point = at, .normal = .{ 1, 0, 0 } });
            try g.sync();
            try p.choose(.{ .tool = .bind });
            const made = g.doc.joint(id).?;
            const drive = @import("drive.zig");
            while (@as(drive.Control, @bitCast(made.control)).channel != .gait) made.control = drive.nextControl(made.control);
        }
    };
    try g.sync();
    return driver;
}

test "legs built from parts walk when bound to gait" {
    for ([_][]const f32{ &.{-3}, &.{ -3.45, -2.55 } }) |rows| {
        var p = try Player.init(empty);
        defer p.deinit();
        const id = try legged(&p, rows);
        try p.seconds(1);
        try seat.sit(p.game, id);
        const start = p.game.doc.part(id).?.position;
        p.in.hands[left].stick = .{ 0, 1 };
        try p.seconds(8);
        const end = p.game.doc.part(id).?.position;
        std.debug.print("built walker, {d} legs: {d:.2} m in 8 s, up {d:.3}\n", .{ rows.len * 2, start[2] - end[2], upness(p.game.doc.part(id).?.*) });
        try testing.expect(start[2] - end[2] > 1.5);
        try testing.expect(upness(p.game.doc.part(id).?.*) > 0.97);
    }
}

fn yawOf(part: model.Part) f32 {
    const axle = v.rotate(part.rotation, .{ 0, 1, 0 });
    const way: f32 = if (axle[0] < 0) -1 else 1;
    return std.math.atan2(way * axle[2], way * axle[0]);
}

test "the wishbone car holds its stance, drives on its chain, and steers by rack and pinion" {
    var p = try Player.init(empty);
    defer p.deinit();
    try prefabs.wishbone(p.game, .{ 0, 0, -3 }, 0);
    try p.seconds(3);
    const g = p.game;
    const id = kindOf(g, .seat).id;
    var wheels: [4]u32 = undefined;
    var n: usize = 0;
    for (g.doc.parts.items) |part| if (part.kind == .small_wheel) {
        wheels[n] = part.id;
        n += 1;
    };
    for (wheels) |w| try near(0.23, g.doc.part(w).?.position[1], 0.03);
    const ride = g.doc.part(id).?.position[1];
    std.debug.print("wishbone: seat rides at {d:.3}\n", .{ride});
    try near(0.5, ride, 0.07);
    try seat.sit(g, id);
    const start = g.doc.part(id).?.position;
    p.in.hands[left].stick = .{ 0, 1 };
    try p.seconds(3);
    const end = g.doc.part(id).?.position;
    std.debug.print("wishbone: {d:.2} m in 3 s, drift {d:.2}, up {d:.3}, front wheel yaw {d:.3}\n", .{ start[2] - end[2], end[0] - start[0], upness(g.doc.part(id).?.*), yawOf(g.doc.part(wheels[0]).?.*) });
    try testing.expect(start[2] - end[2] > 2.5);
    try near(start[0], end[0], 0.4);
    p.in.hands[left].stick = .{ 1, 1 };
    try p.seconds(3);
    const ahead = forwardOf(g.doc.part(id).?.*);
    std.debug.print("wishbone: heading after right turn {d:.2} {d:.2}, up {d:.3}\n", .{ ahead[0], ahead[2], upness(g.doc.part(id).?.*) });
    try testing.expect(ahead[0] > 0.45);
    try testing.expect(upness(g.doc.part(id).?.*) > 0.97);
    for (wheels) |w| try testing.expect(v.distance(g.doc.part(w).?.position, g.doc.part(id).?.position) < 1.3);
}

test "a gear drives a rack, and a belt takes its ratio from its pulleys" {
    var p = try Player.init(empty);
    defer p.deinit();
    const g = p.game;
    const board = try starter.add(g, .block, .{ 0, 1, -2 }, .{ .size = .{ 1.6, 0.6, 0.05 }, .pinned = true });
    const facing = v.axisAngle(.{ 1, 0, 0 }, std.math.pi / 2.0);
    const pinion = try starter.add(g, .gear, .{ -0.4, 1, -1.9 }, .{ .size = .{ 0.2, 0.05, 0.2 }, .rotation = facing });
    const bar = try starter.add(g, .beam, .{ -0.4, 1.12, -1.9 }, .{ .size = .{ 0.5, 0.04, 0.04 } });
    const big = try starter.add(g, .gear, .{ 0.4, 1, -1.9 }, .{ .size = .{ 0.3, 0.05, 0.3 }, .rotation = facing });
    const small = try starter.add(g, .gear, .{ 0.8, 1, -1.9 }, .{ .size = .{ 0.15, 0.05, 0.15 }, .rotation = facing });
    try g.sync();
    const front: v.Vec3 = .{ 0, 0, 1 };
    const slide = try prefabs.connect(g, .slider, board, .{ -0.4, 1.12, -1.9 }, bar, .{ -0.4, 1.12, -1.9 }, .{ 1, 0, 0 });
    slide.travel = 1;
    const motor = try prefabs.connect(g, .motor, board, .{ -0.4, 1, -1.9 }, pinion, .{ -0.4, 1, -1.9 }, front);
    motor.drive = 1;
    motor.speed = 1;
    _ = try prefabs.connect(g, .hinge, board, .{ 0.4, 1, -1.9 }, big, .{ 0.4, 1, -1.9 }, front);
    _ = try prefabs.connect(g, .hinge, board, .{ 0.8, 1, -1.9 }, small, .{ 0.8, 1, -1.9 }, front);
    const chain = try prefabs.connect(g, .belt, big, .{ 0.4, 1, -1.9 }, small, .{ 0.8, 1, -1.9 }, front);
    try near(2, chain.ratio, 0.001);
    _ = try power(&p, board);
    try g.sync();
    try p.seconds(1.5);
    // anticlockwise from the front carries what lies on top to the left
    try near(-0.4 - 0.15, g.doc.part(bar).?.position[0], 0.03);
}

test "one wishbone wheel rides up a bump while the car stays level" {
    var p = try Player.init(empty);
    defer p.deinit();
    const g = p.game;
    _ = try starter.add(g, .block, .{ -0.72, 0.04, -3.62 }, .{ .size = .{ 0.3, 0.08, 0.5 }, .pinned = true });
    try prefabs.wishbone(g, .{ 0, 0, -3 }, 0);
    // set down clear of the block, then dropped onto it
    for (g.sim.assemblies.items, 0..) |a, i| {
        if (a.anchored) continue;
        var pose = g.sim.world.pose(a.body);
        pose.position[1] += 0.12;
        g.sim.place(&g.doc, @intCast(i), pose);
    }
    try p.seconds(3);
    var left_front: f32 = 0;
    var right_front: f32 = 0;
    for (g.doc.parts.items) |part| if (part.kind == .small_wheel and part.position[2] < -3.3) {
        if (part.position[0] < 0) left_front = part.position[1] else right_front = part.position[1];
    };
    const up = upness(kindOf(g, .seat).*);
    std.debug.print("wishbone on a bump: wheels {d:.3} and {d:.3}, up {d:.4}\n", .{ left_front, right_front, up });
    try testing.expect(left_front - right_front > 0.05);
    try testing.expect(up > 0.995);
}

test "the starter world's mecha crosses its ramp, and a wall does not tip it over" {
    var p = try Player.init(.{});
    defer p.deinit();
    const g = p.game;
    try p.seconds(1);
    var id: u32 = 0;
    for (g.doc.parts.items) |part| if (part.kind == .seat and part.position[1] > 1.5) {
        id = part.id;
    };
    try seat.sit(g, id);
    p.in.hands[left].stick = .{ 0, 1 };
    for (0..40) |_| {
        try p.seconds(0.5);
        try testing.expect(upness(g.doc.part(id).?.*) > 0.95);
    }
    const past = g.doc.part(id).?.position;
    std.debug.print("starter mecha: {d:.2} {d:.2} {d:.2} after 20 s\n", .{ past[0], past[1], past[2] });
    try testing.expect(past[2] < -9.5);
    _ = try starter.add(g, .wall, .{ past[0], 1.3, past[2] - 1.5 }, .{ .size = .{ 3, 2.6, 0.16 } });
    try g.sync();
    for (0..20) |_| {
        try p.seconds(0.5);
        try testing.expect(upness(g.doc.part(id).?.*) > 0.92);
    }
    try testing.expect(g.doc.part(id).?.position[2] > past[2] - 1.5);
}

test "a gable or hip roof drawn over walls rests on them with the ridge along the longer side" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    for ([_]f32{ -5, -3 }) |z| _ = try p.game.doc.addPart(testing.allocator, building.wallPart(.{ -2, 0, z }, .{ 2, 0, z }, 0.16).?);
    try p.game.sync();
    p.in.hands[right].aim.position = .{ 0.3, 8, -0.3 };
    for ([_]@import("building.zig").Piece{ .gable, .hip }) |piece| {
        try p.choose(.{ .piece = piece });
        p.aimAt(right, .{ -2, 0, -5 });
        p.in.hands[right].trigger = 1;
        try p.frames(2 + chord_frames);
        p.aimAt(right, .{ 2, 0, -3 });
        try p.frames(2);
        p.in.hands[right].trigger = 0;
        try p.frames(2);
        const roof = p.game.doc.parts.items[p.game.doc.parts.items.len - 1];
        try testing.expectEqual(if (piece == .gable) catalog.Kind.gable else .hip, roof.kind);
        try near(2.6, roof.position[1] - roof.size[1] / 2, 0.01);
        const ridge = v.rotate(roof.rotation, .{ 0, 0, 1 });
        try near(1, @abs(ridge[0]), 0.01);
        try testing.expectEqual(1, p.game.sim.assemblies.items.len);
        // the hull is the slope, not the box around it
        const eave = v.apply(roof.pose(), .{ roof.size[0] * 0.4, roof.size[1] / 2 + 1, 0 });
        const hit = p.game.sim.world.raycast(eave, .{ 0, -3, 0 }, .world).?;
        try testing.expect(hit.point[1] < roof.position[1]);
        try p.game.undo();
    }
}

fn drag(p: *Player, from: v.Vec3, to: v.Vec3) !void {
    p.aimAt(right, from);
    p.in.hands[right].trigger = 1;
    try p.frames(2 + chord_frames);
    p.aimAt(right, to);
    try p.frames(2);
    p.in.hands[right].trigger = 0;
    try p.frames(2);
}

fn count(game: *Game, kind: catalog.Kind) usize {
    var n: usize = 0;
    for (game.doc.parts.items) |part| {
        if (part.kind == kind) n += 1;
    }
    return n;
}

test "a room is one drag, shares a wall with its neighbour, and takes a storey on top" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    p.in.hands[right].aim.position = .{ 0.3, 9, -0.3 };
    try p.choose(.{ .piece = .room });
    try drag(&p, .{ -2, 0, -6 }, .{ 1, 0, -3 });
    try testing.expectEqual(4, count(p.game, .wall));
    try testing.expectEqual(1, count(p.game, .floor));
    try testing.expectEqual(1, p.game.sim.assemblies.items.len);
    try drag(&p, .{ 1, 0, -6 }, .{ 3, 0, -3 });
    try testing.expectEqual(7, count(p.game, .wall));
    try testing.expectEqual(2, count(p.game, .floor));
    try testing.expectEqual(1, p.game.sim.assemblies.items.len);

    try p.choose(.level);
    try p.choose(.{ .piece = .room });
    try drag(&p, .{ -2, 0, -6 }, .{ 1, 0, -3 });
    try testing.expectEqual(11, count(p.game, .wall));
    try testing.expectEqual(3, count(p.game, .floor));
    const top = p.game.doc.parts.items[p.game.doc.parts.items.len - 1];
    try near(2.66 + 0.06 + 2.6, top.position[1] + top.size[1] / 2, 0.01);
    try testing.expectEqual(1, p.game.sim.assemblies.items.len);
    try p.game.undo();
    try testing.expectEqual(7, count(p.game, .wall));
}

/// Walks the way the stick says, keeping the highest the feet got.
fn walkFor(p: *Player, stick: [2]f32, seconds: f32) !f32 {
    p.in.hands[left].stick = stick;
    var highest: f32 = 0;
    for (0..@intFromFloat(seconds / phys.tick)) |_| {
        try p.frames(1);
        highest = @max(highest, p.game.feet);
    }
    p.in.hands[left].stick = .{ 0, 0 };
    return highest;
}

test "stairs open the floor above, and lead onto it, straight or bent" {
    for ([_]bool{ false, true }) |bend| {
        var p = try Player.init(.{ .starter = false });
        defer p.deinit();
        try testing.expect(try building.room(p.game, .{ -2, 0, -7 }, .{ 2.5, 0, -1 }));
        // a doorway to come in by
        try testing.expect(try building.cut(p.game, building.wallAt(p.game, .{ 0, 1, -1 }).?, .{ 0, 1, -1 }, .doorway, 1));
        try building.stairs(p.game, .{ 0, 0.06, -2 }, 0, bend);
        const upper = building.storey;
        try testing.expect(try building.room(p.game, .{ -2, upper, -7 }, .{ 2.5, upper, -1 }));
        try building.stairwells(p.game);
        try p.game.sync();
        try testing.expect(count(p.game, .floor) > 2);
        try testing.expectEqual(1, p.game.sim.assemblies.items.len);
        var top = try walkFor(&p, .{ 0, 1 }, if (bend) 1.95 else 3.2);
        if (bend) {
            // come to a stop, so the new look sets the way at once
            try p.seconds(0.2);
            p.in.head.rotation = v.yaw(-std.math.pi / 2.0);
            top = try walkFor(&p, .{ 0, 1 }, 1.75);
        }
        try near(2.72, top, 0.02);
        try near(2.72, p.game.feet, 0.02);
    }
}

test "paint covers a drawn wall with its openings, and only that wall" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    try testing.expect(try building.room(p.game, .{ -2, 0, -6 }, .{ 1, 0, -3 }));
    try testing.expect(try building.cut(p.game, building.wallAt(p.game, .{ 0, 1, -3 }).?, .{ 0, 1, -3 }, .window, 1));
    try p.game.sync();
    p.in.hands[right].aim.position = .{ 0.3, 1.5, -0.3 };
    try p.choose(.{ .paint = 9 });
    try p.clickAt(.{ -1.5, 1, -2.92 });
    var painted: usize = 0;
    for (p.game.doc.parts.items) |part| {
        if (part.paint != 9) continue;
        try near(-3, part.position[2], 0.01);
        painted += 1;
    }
    try testing.expectEqual(4, painted);
}

test "one wall or opening is deleted or moved without the rest of the house" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    try prefabs.house(p.game, .{ 0, 0, -6 }, 0);
    try p.frames(2);
    const walls = count(p.game, .wall);
    const windows = count(p.game, .window);
    const buttons = count(p.game, .button);

    // a window fills in, and so does the garage door with its buttons
    try p.game.deletePart(kindOf(p.game, .window).id);
    try testing.expectEqual(windows - 1, count(p.game, .window));
    try testing.expectEqual(walls - 3, count(p.game, .wall));
    var garage: model.Part = undefined;
    for (p.game.doc.parts.items) |part| if (part.kind == .door and part.size[0] > 2) {
        garage = part;
    };
    try p.game.deletePart(garage.id);
    try testing.expectEqual(1, count(p.game, .door));
    try testing.expectEqual(buttons - 2, count(p.game, .button));
    try testing.expectEqual(walls - 5, count(p.game, .wall));
    try p.game.undo();
    try p.game.undo();
    try testing.expectEqual(walls, count(p.game, .wall));

    // a full-height piece takes its wall with it, and no other
    const side = p.game.doc.part(building.wallAt(p.game, .{ -4, 0.5, -7.5 }).?).?.*;
    const before = p.game.doc.parts.items.len;
    try p.game.deletePart(side.id);
    try testing.expect(p.game.doc.parts.items.len < before and count(p.game, .wall) >= walls - 5);
    try testing.expect(count(p.game, .floor) == 2);
    try p.game.undo();

    // a grip moves the one wall
    const floor_at = kindOf(p.game, .floor).position;
    const wall = p.game.doc.part(building.wallAt(p.game, .{ -4, 0.5, -7.5 }).?).?.*;
    p.in.hands[left].grip.position = wall.position;
    try p.frames(1);
    p.in.hands[left].squeeze = 1;
    try p.frames(2 + chord_frames);
    p.in.hands[left].grip.position[0] -= 1;
    try p.frames(2);
    p.in.hands[left].squeeze = 0;
    try p.frames(2);
    try near(wall.position[0] - 1, p.game.doc.part(wall.id).?.position[0], 0.01);
    try near(wall.position[1], p.game.doc.part(wall.id).?.position[1], 0.001);
    try near(floor_at[0], kindOf(p.game, .floor).position[0], 0.001);
}

test "a fence dragged along the ground stops the player, and the furniture stands" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    p.in.hands[right].aim.position = .{ 0.3, 6, -0.3 };
    try p.choose(.{ .piece = .fence });
    try drag(&p, .{ -2, 0, -1.5 }, .{ 2, 0, -1.5 });
    try testing.expectEqual(.fence, p.game.doc.parts.items[0].kind);
    try near(4, p.game.doc.parts.items[0].size[0], 0.01);
    p.in.hands[left].stick = .{ 0, 1 };
    try p.seconds(2);
    try testing.expect(p.game.head.position[2] > -1.4);
    p.in.hands[left].stick = .{ 0, 0 };
    const prefabs_mod = @import("prefabs.zig");
    for ([_]prefabs_mod.Kind{ .sofa, .wardrobe, .counter }, 0..) |kind, i| {
        try prefabs_mod.info(kind).build(p.game, .{ @as(f32, @floatFromInt(i)) * 3 - 3, 0, -5 }, 0);
    }
    p.game.setFrozen(false);
    try p.seconds(2);
    for (p.game.doc.parts.items[1..]) |part| try testing.expect(part.position[1] > -0.01 and part.position[2] < -4);
    try testing.expectEqual(4, p.game.sim.assemblies.items.len);
}

test "a ceiling lamp comes with a wall switch and current, and two share the battery" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    try testing.expect(try building.room(p.game, .{ -2, 0, -6 }, .{ 2, 0, -3 }));
    try p.game.sync();
    try testing.expect(try building.ceilingLamp(p.game, -1, 0.06, -4.5));
    try testing.expect(try building.ceilingLamp(p.game, 1, 0.06, -4.5));
    try p.game.sync();
    try p.frames(2);
    try testing.expectEqual(1, count(p.game, .battery));
    try testing.expectEqual(2, count(p.game, .switch_box));
    for (p.game.doc.parts.items, 0..) |part, i| {
        if (part.kind == .lamp) try testing.expect(p.game.networks.live[i]);
    }
    try testing.expect(p.game.flip(kindOf(p.game, .switch_box).id));
    try p.frames(2);
    var lit: usize = 0;
    for (p.game.doc.parts.items, 0..) |part, i| {
        if (part.kind == .lamp and p.game.networks.live[i]) lit += 1;
    }
    try testing.expectEqual(1, lit);
}

test "bring back fetches loose things that are out of reach, and leaves the rest" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const gone = try block(&p, .{ 40, 0.1, 3 });
    const under = try block(&p, .{ 1, -20, -1 });
    const here = try block(&p, .{ 1, 0.1, -2 });
    try p.frames(1);
    try p.choose(.bring_back);
    for ([_]u32{ gone, under }) |id| {
        const at = p.game.doc.part(id).?.position;
        try testing.expect(std.math.hypot(at[0], at[2]) < 3 and at[1] > 0);
    }
    try near(1, p.game.doc.part(here).?.position[0], 0.001);
    p.game.setFrozen(false);
    try p.seconds(2);
    try near(0.1, p.game.doc.part(gone).?.position[1], 0.02);
}

test "aiming at a consumer tells what it lacks" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const systems_mod = @import("systems.zig");
    const lamp = try starter.add(p.game, .lamp, .{ 0, 1, -2 }, .{ .pinned = true });
    const engine = try starter.add(p.game, .engine, .{ 1, 0.2, -2 }, .{});
    try p.game.sync();
    var buffer: [48]u8 = undefined;
    try p.frames(1);
    try testing.expectEqualStrings("Lamp: no wire to a battery", systems_mod.status(p.game, lamp, &buffer).?);
    _ = try power(&p, lamp);
    try p.frames(1);
    try testing.expectEqualStrings("Lamp on", systems_mod.status(p.game, lamp, &buffer).?);
    p.game.doc.part(engine).?.fuel = 0;
    try testing.expectEqualStrings("Engine: no fuel, Tune to refill", systems_mod.status(p.game, engine, &buffer).?);
}

test "a copied room has walls of its own, and a two-storey house in the yard stays cheap" {
    var p = try Player.init(.{ .frozen = true });
    defer p.deinit();
    for ([_]f32{ 0, building.storey }) |y| try testing.expect(try building.room(p.game, .{ -2, y, -16 }, .{ 4, y, -11 }));
    try building.stairs(p.game, .{ 0, 0.06, -12 }, 0, false);
    _ = try building.place(p.game, building.roofPart(.gable, .{ -2, 0, -16 }, .{ 4, 0, -11 }, 2 * building.storey, false).?);
    try p.game.sync();
    p.game.setFrozen(false);
    try p.seconds(2);
    var total: u64 = 0;
    for (0..240) |_| {
        const start = clock_gettime_nsec_np(8);
        try p.game.update(p.in);
        total += clock_gettime_nsec_np(8) - start;
    }
    const ms = @as(f64, @floatFromInt(total)) / 240 / 1.0e6;
    std.debug.print("two-storey house in the yard: {d:.2} ms per frame\n", .{ms});
    try testing.expect(ms < 2);

    var alone = try Player.init(.{ .starter = false, .frozen = true });
    defer alone.deinit();
    try testing.expect(try building.room(alone.game, .{ -2, 0, -6 }, .{ 1, 0, -3 }));
    try alone.game.sync();
    const made = alone.game.doc.parts.items.len;
    alone.in.hands[right].aim.position = .{ 0.3, 1.5, -0.3 };
    try alone.choose(.{ .tool = .copy });
    try alone.clickAt(.{ -1.5, 1, -2.92 });
    try testing.expectEqual(2 * made, alone.game.doc.parts.items.len);
    const twin = alone.game.doc.parts.items[made + 1];
    try alone.game.deletePart(twin.id);
    try testing.expectEqual(2 * made - 1, alone.game.doc.parts.items.len);
}

test "a leg whose servos sit on top of each other is solved without a crash" {
    const walker = @import("walker.zig");
    for (walker.solve(.{ 0, 0 }, .{ 0, -0.4 }, .{ 0, -0.5 })) |angle_| try testing.expect(std.math.isFinite(angle_));
}

const ring = @import("ring.zig");

/// Holds the right chord, moves the hand to the slot and lets go.
fn takeTool(p: *Player, kind: ?ring.Kind) !void {
    const hand = &p.in.hands[right];
    const rest = hand.grip.position;
    hand.trigger = 1;
    hand.squeeze = 1;
    try p.frames(2 + chord_frames);
    try testing.expect(p.game.ring.open);
    const facing = p.game.ring.geometry(p.game).pose.rotation;
    const group = ring.groupOf(kind);
    const out = ring.turnOf(group, ring.groups.len);
    var to: v.Vec3 = .{ 0.1 * @sin(out), 0.1 * @cos(out), 0 };
    hand.grip.position = v.add(rest, v.rotate(v.conj(p.game.worldFromStage().rotation), v.rotate(facing, to)));
    try p.frames(2);
    if (kind) |k| {
        const n = ring.groups[group].kinds.len;
        const turn = ring.itemTurn(out, std.mem.indexOfScalar(ring.Kind, ring.groups[group].kinds, k).?, n);
        to = v.add(to, .{ 0.05 * @sin(turn), 0.05 * @cos(turn), 0 });
        hand.grip.position = v.add(rest, v.rotate(v.conj(p.game.worldFromStage().rotation), v.rotate(facing, to)));
        try p.frames(2);
    }
    hand.trigger = 0;
    hand.squeeze = 0;
    try p.frames(2);
    hand.grip.position = rest;
    try p.frames(1);
}

fn trigger(p: *Player, hand: usize) !void {
    p.in.hands[hand].trigger = 1;
    try p.frames(2 + chord_frames);
    p.in.hands[hand].trigger = 0;
    try p.frames(2);
}

test "the right chord shows the ring, and letting go takes what the hand moved to" {
    var p = try Player.init(empty);
    defer p.deinit();
    for (std.enums.values(ring.Kind)) |kind| {
        try takeTool(&p, kind);
        try testing.expectEqual(kind, ring.held(p.game));
        try testing.expect(!p.game.ring.open);
    }
    try takeTool(&p, null);
    try testing.expectEqual(null, ring.held(p.game));
}

test "letting go in the middle changes nothing, a tap swaps back, and the sticks keep working" {
    var p = try Player.init(empty);
    defer p.deinit();
    try takeTool(&p, .grinder);
    try takeTool(&p, .welder);
    const hand = &p.in.hands[right];
    hand.trigger = 1;
    hand.squeeze = 1;
    try p.frames(2 + chord_frames);
    try p.seconds(0.5);
    try testing.expectEqual(null, p.game.ring.hover);
    hand.trigger = 0;
    hand.squeeze = 0;
    try p.frames(2);
    try testing.expectEqual(.weld, p.game.tool);

    for ([_]ring.Kind{ .grinder, .welder }) |kind| {
        hand.trigger = 1;
        hand.squeeze = 1;
        try p.frames(2 + chord_frames);
        hand.trigger = 0;
        hand.squeeze = 0;
        try p.frames(2);
        try testing.expectEqual(kind, ring.held(p.game));
    }

    const at = p.game.rig;
    hand.trigger = 1;
    hand.squeeze = 1;
    try p.frames(2 + chord_frames);
    p.in.hands[left].stick = .{ 0, 1 };
    try p.frames(30);
    try testing.expect(v.distance(p.game.rig, at) > 0.05);
    try testing.expect(p.game.ring.open);
    try testing.expectEqual(null, p.game.ring.hover);
}

test "moving into a group opens it with Back towards where the hand came from" {
    var p = try Player.init(empty);
    defer p.deinit();
    const hand = &p.in.hands[right];
    const rest = hand.grip.position;
    hand.trigger = 1;
    hand.squeeze = 1;
    try p.frames(2 + chord_frames);
    const facing = p.game.ring.geometry(p.game).pose.rotation;
    hand.grip.position = v.add(rest, v.rotate(facing, .{ 0, 0.1, 0 }));
    try p.frames(2);
    try testing.expectEqual(ring.groupOf(.welder), p.game.ring.group.?);
    try testing.expectEqual(null, p.game.ring.hover);
    hand.grip.position = v.add(rest, v.rotate(facing, .{ 0, 0.05, 0 }));
    try p.frames(2);
    try testing.expectEqual(0, p.game.ring.hover.?);
    hand.grip.position = v.add(rest, v.rotate(facing, .{ 0, 0.01, 0 }));
    try p.frames(2);
    try testing.expectEqual(null, p.game.ring.group);
}

test "the left ring picks a material and a fastener size" {
    var p = try Player.init(empty);
    defer p.deinit();
    const hand = &p.in.hands[left];
    const rest = hand.grip.position;
    // Materials is at the top, and steel two past Back and Own
    for ([_]struct { group: usize, item: usize, n: usize }{ .{ .group = 0, .item = 2, .n = 13 }, .{ .group = 3, .item = 2, .n = 7 } }) |want| {
        hand.trigger = 1;
        hand.squeeze = 1;
        try p.frames(2 + chord_frames);
        const facing = p.game.build_ring.geometry(p.game).pose.rotation;
        const out = ring.turnOf(want.group, 6);
        var to: v.Vec3 = .{ 0.1 * @sin(out), 0.1 * @cos(out), 0 };
        hand.grip.position = v.add(rest, v.rotate(facing, to));
        try p.frames(2);
        const turn = ring.itemTurn(out, want.item, want.n);
        to = v.add(to, .{ 0.05 * @sin(turn), 0.05 * @cos(turn), 0 });
        hand.grip.position = v.add(rest, v.rotate(facing, to));
        try p.frames(2);
        hand.trigger = 0;
        hand.squeeze = 0;
        try p.frames(2);
        hand.grip.position = rest;
        try p.frames(2);
    }
    try testing.expectEqual(.steel, p.game.state.material.?);
    try testing.expectEqual(.bolt, p.game.tool);
    try testing.expectEqual(2, p.game.state.fastener[0]);
}

test "the ring comes along while the sticks walk and turn" {
    var p = try Player.init(empty);
    defer p.deinit();
    const hand = &p.in.hands[right];
    const yaw = p.game.rig_yaw;
    hand.trigger = 1;
    hand.squeeze = 1;
    try p.frames(2 + chord_frames);
    hand.stick = .{ 1, 0 };
    p.in.hands[left].stick = .{ 0, 1 };
    const from = p.game.head.position;
    const ahead = v.unapply(p.game.head, p.game.ring.geometry(p.game).pose.position);
    try p.seconds(0.4);
    try testing.expect(p.game.ring.open);
    try testing.expectEqual(null, p.game.ring.hover);
    try near(yaw - p.game.settings.snap_turn, p.game.rig_yaw, 1e-4);
    try testing.expect(v.distance(from, p.game.head.position) > 0.5);
    // it comes along
    try near(0, v.distance(ahead, v.unapply(p.game.head, p.game.ring.geometry(p.game).pose.position)), 1e-3);
    // one of the two let go is enough
    hand.squeeze = 0;
    try p.frames(2);
    try testing.expect(!p.game.ring.open);
}

test "a chord fires no tool and grabs no part, whichever button comes first" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    try p.choose(.{ .part = .block });
    const made = try block(&p, .{ 0, 0.1, -1.5 });
    const hand = &p.in.hands[right];
    for ([_]bool{ true, false }) |trigger_first| {
        p.aimAt(right, .{ 0, 0.1, -1.5 });
        try p.frames(2);
        if (trigger_first) hand.trigger = 1 else hand.squeeze = 1;
        try p.frames(5);
        hand.trigger = 1;
        hand.squeeze = 1;
        try p.frames(48);
        try testing.expect(p.game.ring.open);
        try testing.expect(p.game.hands[right].hold == null);
        hand.trigger = 0;
        try p.frames(5);
        hand.squeeze = 0;
        try p.frames(5);
        try testing.expectEqual(1, p.game.doc.parts.items.len);
        try near(0.1, p.game.doc.part(made).?.position[1], 1e-4);
        try testing.expectEqual(.spawn, p.game.tool);
    }
}

test "a tap of the left chord opens the asset browser and shuts it" {
    var p = try Player.init(empty);
    defer p.deinit();
    const hand = &p.in.hands[left];
    for ([_]bool{ true, false }) |open| {
        hand.squeeze = 1;
        try p.frames(3);
        hand.trigger = 1;
        try p.frames(5);
        try testing.expect(p.game.hands[left].hold == null);
        try testing.expect(!p.game.picker.open and p.game.picker.since == null);
        hand.trigger = 0;
        hand.squeeze = 0;
        try p.frames(2);
        try testing.expectEqual(open, p.game.browser.open);
    }
}

test "the other trigger steps through the modes of the tool" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    try takeTool(&p, .spray);
    try testing.expectEqual(.spray, p.game.tool);
    try trigger(&p, left);
    try testing.expectEqual(.paint, p.game.tool);
}

test "each tool keeps the mode it was left in" {
    var p = try Player.init(empty);
    defer p.deinit();
    try p.choose(.{ .joint = .motor });
    try testing.expectEqual(.fabricator, ring.held(p.game).?);
    try takeTool(&p, .cable);
    try testing.expectEqual(.wire, p.game.state.joint);
    try trigger(&p, left);
    try testing.expectEqual(.hose, p.game.state.joint);
    try takeTool(&p, .fabricator);
    try testing.expectEqual(.motor, p.game.state.joint);
    try takeTool(&p, .cable);
    try testing.expectEqual(.hose, p.game.state.joint);
    // undo does not change the tool in the hand
    try p.game.remember();
    try p.game.undo();
    try testing.expectEqual(.cable, ring.held(p.game).?);
}

test "a grip on a panel takes the panel, not the part behind it" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    p.game.help = false;
    const behind = try block(&p, .{ 0.3, 1.2, -2 });
    p.game.menu.toggle();
    try p.frames(3);
    p.aimAt(right, p.game.menu.geometry().world(.{ 20, 500 }, 0));
    try p.frames(2);
    try testing.expectEqual(.panel, p.game.hands[right].mode);
    p.in.hands[right].squeeze = 1;
    try p.frames(2 + chord_frames);
    try testing.expect(p.game.panels.holding(right));
    try testing.expectEqual(null, p.game.hands[right].hold);
    p.in.hands[right].squeeze = 0;
    try p.frames(2);
    try testing.expect(!p.game.panels.holding(right));
    try testing.expect(p.game.panels.spots.get(.menu).pose != null);
    try testing.expect(p.game.doc.part(behind) != null);
}

test "the status panel adds up what the world costs" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    try testing.expectEqual(0, p.game.doc.cost());
    const a = try block(&p, .{ 0, 1, -1.5 });
    // 4.8 kg of wood at 2 a kilogram
    try near(9.6, p.game.doc.cost(), 0.01);
    const b = try block(&p, .{ 0.5, 1, -1.5 });
    _ = try @import("tools.zig").connect(p.game, .motor, .{ .part = a, .point = .{ 0.1, 1, -1.5 }, .normal = .{ 1, 0, 0 } }, .{ .part = b, .point = .{ 0.4, 1, -1.5 }, .normal = .{ 1, 0, 0 } });
    try near(2 * 9.6 + 120, p.game.doc.cost(), 0.01);
    try p.frames(1);
    const scene = try p.game.scene();
    try testing.expect(ui.Canvas.shows(scene.items, "$139"));
}

const browser = @import("browser.zig");

/// Triggers a button of the open asset browser.
fn browse(p: *Player, target: browser.Target) !void {
    try p.clickAt(p.game.browser.point(p.game, target));
}

fn card(p: *Player, slot: usize) !void {
    try browse(p, .{ .card = slot });
}

fn tab(p: *Player, category: browser.Category) !void {
    try browse(p, .{ .tab = category });
}

fn expectShown(p: *Player, wanted: []const []const u8) !void {
    const scene = try p.game.scene();
    for (wanted) |string| try testing.expect(ui.Canvas.shows(scene.items, string));
}

test "the menu opens the asset browser, and X or Close shuts it" {
    var p = try Player.init(empty);
    defer p.deinit();
    p.in.hands[left].primary = true;
    try p.frames(2);
    p.in.hands[left].primary = false;
    try p.clickAt(p.game.menu.point(p.game, .{ .tab = .assets }).?);
    try testing.expect(p.game.browser.open);
    try testing.expect(!p.game.menu.open);
    p.in.hands[left].primary = true;
    try p.frames(2);
    p.in.hands[left].primary = false;
    try p.frames(2);
    try testing.expect(!p.game.browser.open);
    try testing.expect(!p.game.menu.open);
    try p.choose(.assets);
    try p.frames(1);
    try browse(&p, .close);
    try testing.expect(!p.game.browser.open);
}

test "a material and a part picked in the browser are what the fabricator makes" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    try p.choose(.assets);
    try p.frames(1);
    // Own material, wood, steel
    try card(&p, 2);
    try testing.expectEqual(.steel, p.game.state.material.?);
    try testing.expectEqual(.spawn, p.game.tool);
    try expectShown(&p, &.{ "7850 kg/m3", "250 MPa", "400 MPa", "Material: Steel" });
    try tab(&p, .parts);
    try card(&p, 2);
    try testing.expectEqual(.block, p.game.state.kind);
    try testing.expectEqual(.steel, p.game.state.material.?);
    // 0.008 m3 of steel at $3 a kilogram
    try expectShown(&p, &.{ "62.8 kg", "$188" });
    // the trigger on the panel places nothing
    try testing.expectEqual(0, p.game.doc.parts.items.len);
    try browse(&p, .close);
    try p.clickAt(.{ 0, 0, -1.5 });
    try testing.expectEqual(1, p.game.doc.parts.items.len);
    try testing.expectEqual(.steel, p.game.doc.parts.items[0].material);
}

test "the browser pages by its buttons and by the right stick, which then does not raise the view" {
    var p = try Player.init(empty);
    defer p.deinit();
    try p.choose(.assets);
    try p.frames(1);
    try tab(&p, .parts);
    const pages = browser.pages(&p.game.library, .parts);
    try testing.expect(pages > 2);
    try browse(&p, .next);
    try testing.expectEqual(1, p.game.browser.page);
    try browse(&p, .previous);
    try browse(&p, .previous);
    try testing.expectEqual(pages - 1, p.game.browser.page);
    p.in.hands[right].stick = .{ 0, -1 };
    try p.frames(30);
    try testing.expectEqual(0, p.game.browser.page);
    try testing.expectEqual(0, p.game.rig[1]);
    p.in.hands[right].stick = .{ 0, 0 };
    try p.frames(2);
    p.in.hands[right].stick = .{ 0, -1 };
    try p.frames(2);
    try testing.expectEqual(1, p.game.browser.page);
}

test "a machine and a building piece are picked for the fabricator and the trowel, at their real price" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    try p.choose(.assets);
    try p.frames(1);
    try tab(&p, .machines);
    try card(&p, 1);
    try testing.expectEqual(.cart, p.game.state.prefab.?);
    try testing.expectEqual(.spawn, p.game.tool);
    var parts: [3]model.Part = undefined;
    const price = p.game.browser.sample(p.game, .{ .prefab = .cart }, &parts).price;
    try @import("prefabs.zig").cart(p.game, .{ 0, 0, -4 }, 0);
    try near(p.game.doc.cost(), price, 0.5);
    try tab(&p, .building);
    try card(&p, 1);
    try testing.expectEqual(.wall, p.game.state.piece);
    try testing.expectEqual(.build, p.game.tool);
}

test "every entry of the browser has a preview in front of its panel, a price and figures" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    try p.choose(.assets);
    try p.frames(1);
    const b = &p.game.browser;
    for (std.enums.values(browser.Category)) |category| {
        b.category = category;
        for (0..browser.count(&p.game.library, category)) |i| {
            const item = browser.entry(&p.game.library, category, i).?;
            try testing.expect(browser.name(&p.game.library, item).len < 16);
            var parts: [3]model.Part = undefined;
            const s = b.sample(p.game, item, &parts);
            try testing.expect(s.parts.len > 0 and std.math.isFinite(s.price) and s.price >= 0 and (s.mass > 0 or s.fitting));
            b.page = i / browser.per_page;
            b.picked = item;
            const scene = try p.game.scene();
            try testing.expect(scene.draws.len < 4000);
            const at = b.pose(p.game);
            // the models stay within the panel, a little in front of it
            for (scene.draws) |d| {
                const local = v.unapply(at, d.instance.model[3][0..3].*);
                if (local[2] < 0 or local[2] > 0.25 or @abs(local[1]) > 0.5) continue;
                try testing.expect(@abs(local[0]) < browser.half_width);
            }
        }
    }
}

const blueprint = @import("blueprint.zig");

/// A save directory of its own, removed afterwards.
const Saves = struct {
    tmp: testing.TmpDir,
    buffer: [128]u8 = undefined,

    fn options(s: *Saves) !@import("game.zig").Options {
        return .{ .save_dir = try std.fmt.bufPrint(&s.buffer, ".zig-cache/tmp/{s}", .{s.tmp.sub_path}), .starter = false, .frozen = true };
    }
};

fn seatOf(g: *Game) u32 {
    for (g.doc.parts.items) |p| if (p.kind == .seat) return p.id;
    return 0;
}

fn jointKinds(joints: []const model.Joint) [model.joints.len]u32 {
    var out: [model.joints.len]u32 = @splat(0);
    for (joints) |j| out[@backingInt(j.kind)] += 1;
    return out;
}

test "a captured machine comes back from disk with its joints, wires and paint" {
    var saves: Saves = .{ .tmp = testing.tmpDir(.{}) };
    defer saves.tmp.cleanup();
    const options = try saves.options();
    var p = try Player.init(options);
    defer p.deinit();
    try @import("prefabs.zig").buggy(p.game, .{ 0, 0, -4 }, 0);
    // a thing of its own stays out
    _ = try block(&p, .{ 5, 0.1, -4 });
    try p.frames(1);
    const parts = p.game.doc.parts.items.len - 1;
    try blueprint.capture(p.game, seatOf(p.game));
    const made = p.game.library.items.items[0];
    try testing.expectEqualStrings("Vehicle 1", made.name);
    try testing.expectEqual(parts, made.parts.len);
    try testing.expectEqual(p.game.doc.welds.items.len, made.welds.len);
    try testing.expectEqualSlices(u32, &jointKinds(p.game.doc.joints.items), &jointKinds(made.joints));
    try near(p.game.doc.cost() - 9.6, made.price, 0.1);

    var again = try Player.init(options);
    defer again.deinit();
    try testing.expectEqual(1, again.game.library.items.items.len);
    const read = again.game.library.items.items[0];
    try testing.expectEqualStrings(made.name, read.name);
    try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(made.parts), std.mem.sliceAsBytes(read.parts));
    try testing.expectEqualSlices(model.Weld, made.welds, read.welds);
    try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(made.joints), std.mem.sliceAsBytes(read.joints));
    try near(made.mass, read.mass, 0.001);
}

test "stamped copies are independent, and what is stamped runs" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const g = p.game;
    try @import("prefabs.zig").cart(g, .{ 0, 0, -4 }, 0);
    try p.frames(1);
    try blueprint.capture(g, seatOf(g));
    const made = &g.library.items.items[0];
    const n = made.parts.len;
    const original = g.doc.parts.items.len;
    try blueprint.stamp(g, made, .{ 4, 0, -4 }, 0);
    try blueprint.stamp(g, made, .{ 8, 0, -4 }, std.math.pi / 2.0);
    try testing.expectEqual(original + 2 * n, g.doc.parts.items.len);
    try testing.expectEqual(made.welds.len * 3, g.doc.welds.items.len);
    try testing.expectEqual(made.joints.len * 3, g.doc.joints.items.len);
    for (g.doc.parts.items, 0..) |a, i| for (g.doc.parts.items[i + 1 ..]) |b| try testing.expect(a.id != b.id);
    // no weld or joint crosses from one copy to another
    for (g.doc.welds.items) |w| try testing.expectEqual(g.doc.index(w.a).? / n, g.doc.index(w.b).? / n);
    for (g.doc.joints.items) |j| if (j.a != 0) try testing.expectEqual(g.doc.index(j.a).? / n, g.doc.index(j.b).? / n);

    const second = g.doc.parts.items[original].position;
    g.doc.removePart(testing.allocator, g.doc.parts.items[original + n].id);
    try g.sync();
    try testing.expectEqual(second, g.doc.parts.items[original].position);
    try testing.expectEqual(n, made.parts.len);

    g.setFrozen(false);
    try p.seconds(2);
    for (g.doc.parts.items[0 .. original + n]) |part| try testing.expect(part.position[1] > -0.05 and part.position[1] < 2.5);
}

test "a captured room is stamped turned, as a building of its own" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const g = p.game;
    _ = try building.room(g, .{ 0, 0, -6 }, .{ 3, 0, -3 });
    try building.stairs(g, .{ 1.5, 0, -4 }, 0, false);
    try g.sync();
    const walls = for (g.doc.parts.items) |part| {
        if (part.kind == .wall) break part.id;
    } else 0;
    try blueprint.capture(g, walls);
    const made = &g.library.items.items[0];
    try testing.expect(made.fixed);
    const n = g.doc.parts.items.len;
    // the stairs do not touch the walls through a joint, but the floor welds them
    try testing.expectEqual(n, made.parts.len);
    try blueprint.stamp(g, made, .{ 10, 0, -4 }, std.math.pi / 2.0);
    for (g.doc.parts.items[n..]) |twin| {
        if (!building.grouped(twin.kind) or twin.state == 0) continue;
        const owner = g.doc.index(@intFromFloat(twin.state)).?;
        try testing.expect(owner >= n);
    }
    const flight = for (g.doc.parts.items[n..]) |twin| {
        if (twin.kind == .step) break twin;
    } else return error.NoStairs;
    try testing.expect(g.doc.index(@intFromFloat(flight.state)) != null);
    try testing.expect(g.sim.anchoredPart(&g.doc, flight.id));
}

test "the fabricator saves a blueprint, the browser stamps it again and again, and deletes it on the second press" {
    var saves: Saves = .{ .tmp = testing.tmpDir(.{}) };
    defer saves.tmp.cleanup();
    const options = try saves.options();
    var p = try Player.init(options);
    defer p.deinit();
    const g = p.game;
    _ = try block(&p, .{ 0, 0.1, -1.5 });
    try takeTool(&p, .fabricator);
    for (0..3) |_| try trigger(&p, left);
    try testing.expectEqual(.capture, g.tool);
    try p.clickAt(.{ 0, 0.1, -1.4 });
    try testing.expectEqual(1, g.library.items.items.len);
    try testing.expectEqualStrings("Block 1", g.library.items.items[0].name);

    try p.choose(.assets);
    try p.frames(1);
    try testing.expectEqual(.blueprints, g.browser.category);
    try card(&p, 0);
    try testing.expectEqual(.spawn, g.tool);
    try testing.expectEqual(g.library.items.items[0].number, g.state.blueprint.?);
    try expectShown(&p, &.{ "Block 1", "$10", "Parts", "Delete" });
    try browse(&p, .close);

    try p.clickAt(.{ 1, 0, -2 });
    try testing.expect(g.state.stamp != null);
    try p.clickAt(.{ -1, 0, -2 });
    try testing.expectEqual(3, g.doc.parts.items.len);
    // a ghost over a block is raised onto it
    p.aimAt(right, .{ 1, 0, -2 });
    try p.frames(1);
    try testing.expect(g.state.stamp.?.position[1] >= 0.1);
    try g.undo();
    try testing.expectEqual(2, g.doc.parts.items.len);

    try p.choose(.assets);
    try p.frames(1);
    try browse(&p, .delete);
    try testing.expectEqual(1, g.library.items.items.len);
    try browse(&p, .delete);
    try testing.expectEqual(0, g.library.items.items.len);
    try testing.expectEqual(null, g.state.blueprint);
    try testing.expectEqual(.grab, g.tool);
    var again = try Player.init(options);
    defer again.deinit();
    try testing.expectEqual(0, again.game.library.items.items.len);
}

test "blueprint files may hold new fields, and damaged or newer ones are left alone" {
    var saves: Saves = .{ .tmp = testing.tmpDir(.{}) };
    defer saves.tmp.cleanup();
    const options = try saves.options();
    try saves.tmp.dir.createDirPath(testing.io, "blueprints");
    const part = "{\"id\":1,\"kind\":\"block\",\"material\":\"wood\",\"size\":[0.2,0.2,0.2],\"position\":[0,0.1,0],\"cuts\":[1,2]}";
    const files = [_][2][]const u8{
        .{ "blueprints/3.json", "{\"version\":1,\"name\":\"Old\",\"stickers\":{},\"parts\":[" ++ part ++ "]}" },
        .{ "blueprints/4.json", "{\"version\":7,\"name\":\"Newer\",\"parts\":[" ++ part ++ "]}" },
        .{ "blueprints/7.json", "{\"version\":1," },
        .{ "blueprints/8.json", "{\"version\":1,\"name\":\"Bad weld\",\"parts\":[" ++ part ++ "],\"welds\":[{\"a\":1,\"b\":9}]}" },
    };
    for (files) |f| try saves.tmp.dir.writeFile(testing.io, .{ .sub_path = f[0], .data = f[1] });
    var p = try Player.init(options);
    defer p.deinit();
    const g = p.game;
    try testing.expectEqual(1, g.library.items.items.len);
    try testing.expectEqualStrings("Old", g.library.items.items[0].name);
    _ = try block(&p, .{ 0, 0.1, -1.5 });
    try blueprint.capture(g, g.doc.parts.items[0].id);
    // past every number in use, so that no file is overwritten
    try testing.expectEqual(9, g.library.items.items[0].number);
}

const solid = @import("solid.zig");
const shop = @import("shop.zig");

fn volumes(parts: []const model.Part) f32 {
    var out: f32 = 0;
    for (parts) |p| out += p.share * p.size[0] * p.size[1] * p.size[2];
    return out;
}

fn tilted(degrees: f32) v.Vec3 {
    const a = std.math.degreesToRadians(degrees);
    return .{ @cos(a), 0, @sin(a) };
}

test "angled cuts leave pieces whose volumes, masses and prices add up" {
    var p = model.Part.init(.beam, .{ 1, 2, 3 });
    p.size = .{ 2, 0.05, 0.1 };
    p.rotation = v.yaw(0.7);
    const made = try solid.split(p, tilted(45), 0.3);
    const a, const b = made.pieces;
    try near(volumes(&.{p}), volumes(&.{ a, b }), 1e-6);
    try near(p.mass(), a.mass() + b.mass(), 1e-4);
    try near(p.price(), a.price() + b.price(), 1e-3);
    // the slant runs the whole width: 10 cm at 45 degrees is 10 cm along
    try near(1.474, a.size[0], 0.001);
    try near(0.626, b.size[0], 0.001);
    for (made.pieces) |piece| {
        try testing.expectEqual(1, piece.plane_count);
        try testing.expect(piece.share < 1);
    }
    // the middle of the cut stays where it was in the world
    const cut_point = v.apply(p.pose(), .{ 0.3 * std.math.sqrt2, 0, 0 });
    for (made.pieces) |piece| try near(0, solid.outside(piece, v.unapply(piece.pose(), cut_point)), 1e-4);

    // a square cut leaves two plain boxes
    const square = try solid.split(p, .{ 1, 0, 0 }, 0.25);
    for (square.pieces) |piece| try testing.expect(!piece.shaped() and piece.share == 1);
    try near(1.25, square.pieces[0].size[0], 1e-5);
    try near(0.75, square.pieces[1].size[0], 1e-5);
    try testing.expectError(error.Misses, solid.split(p, .{ 1, 0, 0 }, 1.5));

    var rod = model.Part.init(.rod, .{ 0, 1, 0 });
    const halves = try solid.split(rod, .{ 0, 1, 0 }, 0.2);
    try near(rod.mass(), halves.pieces[0].mass() + halves.pieces[1].mass(), 1e-4);
    try near(0.7, halves.pieces[0].size[1], 1e-5);
    try testing.expectError(error.Slanted, solid.split(rod, tilted(30), 0));
}

test "a hole takes its volume away, stays clear of edges and cuts, and goes with its piece" {
    var p = model.Part.init(.beam, .{ 0, 1, 0 });
    const bored = try solid.drill(p, 1, .{ 0.3, 0, 0 }, 0.021);
    try near(p.mass() * (1 - std.math.pi * 0.021 * 0.021 * 0.1 / 0.01), bored.mass(), 1e-4);
    try testing.expectError(error.NearEdge, solid.drill(p, 1, .{ 0.3, 0, 0.04 }, 0.021));
    try testing.expectError(error.Overlaps, solid.drill(bored, 1, .{ 0.32, 0, 0 }, 0.021));
    try testing.expectError(error.Overlaps, solid.drill(bored, 2, .{ 0.3, 0, 0 }, 0.012));
    try testing.expectError(error.CrossesHole, solid.split(bored, .{ 1, 0, 0 }, 0.3));
    const made = try solid.split(bored, tilted(30), -0.1);
    try testing.expectEqual(0, made.pieces[0].hole_count);
    try testing.expectEqual(1, made.pieces[1].hole_count);
    try near(volumes(&.{bored}), volumes(&made.pieces), 1e-6);
    // the hole stays where it was drilled
    const piece = made.pieces[1];
    try near(0.3, v.apply(piece.pose(), piece.holes[0].center)[0], 1e-4);
    p = piece;

    // the mesh closes around the hole: its volume is the part's
    const two = try solid.drill(try solid.drill(model.Part.init(.plate, .{ 0, 0, 0 }), 1, .{ -0.2, 0, 0.1 }, 0.05), 1, .{ 0.1, 0, -0.05 }, 0.08);
    for ([_]model.Part{ p, two, made.pieces[0] }) |part| {
        var vertices: std.ArrayList(@import("../render/scene.zig").Vertex) = .empty;
        defer vertices.deinit(testing.allocator);
        var indices: std.ArrayList(u32) = .empty;
        defer indices.deinit(testing.allocator);
        try solid.mesh(part, testing.allocator, &vertices, &indices);
        var six: f32 = 0;
        var i: usize = 0;
        while (i < indices.items.len) : (i += 3) {
            const a = vertices.items[indices.items[i]].position;
            const b = vertices.items[indices.items[i + 1]].position;
            const c = vertices.items[indices.items[i + 2]].position;
            six += v.dot(a, v.cross(b, c));
        }
        var expected = part.share * part.size[0] * part.size[1] * part.size[2];
        // the holes of the mesh have 24 sides, so take away less than round ones
        for (part.drilled()) |h| expected += std.math.pi * h.radius * h.radius * part.size[h.axis] * (1 - @sin(std.math.tau / 24.0) / (std.math.tau / 24.0));
        try near(expected, six / 6, expected * 2e-3);
    }
}

test "welds, joints and wires go to the piece they are on" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const g = p.game;
    const beam = try starter.add(g, .beam, .{ 0, 1, 0 }, .{ .size = .{ 2, 0.1, 0.1 } });
    const low = try starter.add(g, .block, .{ -0.9, 0.85, 0 }, .{});
    const high = try starter.add(g, .block, .{ 0.9, 0.85, 0 }, .{});
    const post = try starter.add(g, .block, .{ 0.7, 1.15, 0 }, .{ .size = .{ 0.1, 0.2, 0.1 } });
    const lamp = try starter.add(g, .lamp, .{ -0.5, 1.5, 0 }, .{});
    try g.doc.weld(g.gpa, beam, low);
    try g.doc.weld(g.gpa, beam, high);
    try g.sync();
    const tools = @import("tools.zig");
    const hinge = try tools.connect(g, .hinge, .{ .part = beam, .point = .{ 0.7, 1.05, 0 }, .normal = .{ 0, 1, 0 } }, .{ .part = post, .point = .{ 0.7, 1.05, 0 }, .normal = .{ 0, 1, 0 } });
    try @import("prefabs.zig").link(g, .wire, beam, lamp);
    g.doc.joints.items[1].anchor_a = .{ -0.5, 0.05, 0 };
    try g.sync();
    try shop.cut(g, beam, .{ 1, 0, 0 }, 0.2);
    try testing.expectEqual(6, g.doc.parts.items.len);
    const other = g.doc.parts.items[5].id;
    // the longer piece keeps the id
    try near(1.2, g.doc.part(beam).?.size[0], 1e-5);
    try testing.expect(g.doc.welded(beam, low) and !g.doc.welded(beam, high));
    try testing.expect(g.doc.welded(other, high) and !g.doc.welded(other, low));
    try testing.expectEqual(other, g.doc.joint(hinge).?.a);
    for (g.doc.joints.items) |j| if (j.kind == .wire) try testing.expectEqual(beam, j.a);
    const anchors = @import("sim.zig").Sim.anchors(&g.doc, g.doc.joint(hinge).?.*);
    try near(0.7, anchors[0][0], 1e-4);
    try near(1.05, anchors[0][1], 1e-4);
    try testing.expect(g.sim.bodyOf(&g.doc, beam) != g.sim.bodyOf(&g.doc, other));
    try testing.expect(g.sim.jointHandle(hinge) != null);
    try g.undo();
    try testing.expectEqual(5, g.doc.parts.items.len);
    try testing.expectEqual(beam, g.doc.joint(hinge).?.a);
}

test "cut and drilled parts survive save, copy, blueprints and old save files" {
    var saves: Saves = .{ .tmp = testing.tmpDir(.{}) };
    defer saves.tmp.cleanup();
    const options = try saves.options();
    var p = try Player.init(options);
    defer p.deinit();
    const g = p.game;
    const beam = try starter.add(g, .beam, .{ 0, 0.05, -2 }, .{});
    try g.sync();
    try shop.cut(g, beam, tilted(30), 0.1);
    g.doc.part(beam).?.* = try solid.drill(g.doc.part(beam).?.*, 1, .{ 0, 0, 0 }, 0.021);
    try g.sync();
    const bytes = try g.doc.serialize(testing.allocator);
    defer testing.allocator.free(bytes);
    try g.save(1);
    try g.newWorld();
    try g.load(1);
    const again = try g.doc.serialize(testing.allocator);
    defer testing.allocator.free(again);
    try testing.expectEqualSlices(u8, bytes, again);

    const mass = g.doc.part(beam).?.mass();
    try blueprint.capture(g, beam);
    var other = try Player.init(options);
    defer other.deinit();
    const read = other.game.library.items.items[0];
    try testing.expectEqual(2, read.parts[0].plane_count + read.parts[0].hole_count);
    try near(mass, read.mass, 1e-4);
    try blueprint.stamp(other.game, &other.game.library.items.items[0], .{ 3, 0, 0 }, 1);
    try near(mass, other.game.doc.parts.items[0].mass(), 1e-4);

    try p.choose(.{ .tool = .copy });
    p.in.hands[right].trigger = 1;
    p.aimAt(right, g.doc.part(beam).?.position);
    try p.frames(2 + chord_frames);
    p.in.hands[right].trigger = 0;
    try p.frames(2);
    try near(mass, g.doc.parts.items[g.doc.parts.items.len - 1].mass(), 1e-4);

    // a save of the format before the cuts: parts without the new fields
    var old: std.ArrayList(u8) = .empty;
    defer old.deinit(testing.allocator);
    const block_ = model.Part.init(.block, .{ 0, 1, 0 });
    var header = [6]u32{ @bitCast(@as([4]u8, "GORW".*)), 3, 2, 1, 0, 0 };
    header[2] = 2;
    try old.appendSlice(testing.allocator, std.mem.asBytes(&header));
    var numbered = block_;
    numbered.id = 1;
    try old.appendSlice(testing.allocator, std.mem.asBytes(&numbered)[0..@offsetOf(model.Part, "share")]);
    try g.doc.deserialize(g.gpa, old.items);
    g.sim.clear();
    try g.sync();
    try testing.expectEqualSlices(u8, std.mem.asBytes(&numbered), std.mem.sliceAsBytes(g.doc.parts.items));
}

/// Runs the disc along a beam's top from front to back, 10 cm, in the given time.
fn glide(p: *Player, x: f32, turn: v.Quat, seconds: f32) !void {
    const steps: usize = @intFromFloat(seconds * 90);
    p.in.hands[right].trigger = 1;
    for (0..steps) |i| {
        const share = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(steps));
        discAt(p, .{ x, 1.105, -0.94 - 0.12 * share }, turn);
        try p.frames(1);
    }
}

test "a cut takes its time along the line, keeps the angle it began at, and is no straighter than the hand" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const g = p.game;
    const beam = try starter.add(g, .beam, .{ 0, 1, -1 }, .{ .size = .{ 1, 0.1, 0.1 } });
    _ = try starter.add(g, .wheel, .{ 1, 1, -1 }, .{});
    try g.sync();
    try p.choose(.{ .tool = .cut });
    const crooked = v.axisAngle(.{ 0, 1, 0 }, std.math.degreesToRadians(3.0));
    try glide(&p, 0.2, crooked, 0.5);
    try testing.expectEqual(2, g.doc.parts.items.len);
    try testing.expectEqual(1, g.saw.count);
    try testing.expect(g.saw.working.?.load > 0);
    try glide(&p, 0.2, crooked, 1.5);
    try testing.expectEqual(3, g.doc.parts.items.len);
    try near(@cos(std.math.degreesToRadians(3.0)), @abs(g.doc.part(beam).?.planes[0][0]), 1e-4);
    p.in.hands[right].trigger = 0;
    try p.frames(2);

    discAt(&p, .{ 1, 1 + g.doc.parts.items[1].half()[1], -1 }, v.identity);
    try hold(&p, 0.5);
    try testing.expectEqualStrings("Wheel: cannot be cut", shop.note(g));
}

test "an unfinished cut takes the disc back, and closes up if left" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const g = p.game;
    _ = try starter.add(g, .beam, .{ 0, 1, -1 }, .{ .size = .{ 1, 0.1, 0.1 } });
    try g.sync();
    try p.choose(.{ .tool = .cut });
    try glide(&p, 0.2, v.identity, 0.6);
    p.in.hands[right].trigger = 0;
    try p.frames(2);
    // a little off, the disc is shown nearer the cut than the hand holds it
    discAt(&p, .{ 0.22, 1.105, -1 }, v.identity);
    try p.frames(2);
    const shown = v.apply(g.saw.shown.?, @import("cut.zig").hub);
    try testing.expect(shown[0] > 0.2 - 1e-4 and shown[0] < 0.2195);
    // and it goes on with the same cut
    try glide(&p, 0.205, v.identity, 2);
    try testing.expectEqual(2, g.doc.parts.items.len);
    p.in.hands[right].trigger = 0;
    try p.frames(2);
    try testing.expectEqual(0, g.saw.count);

    try glide(&p, -0.2, v.identity, 0.4);
    p.in.hands[right].trigger = 0;
    discAt(&p, .{ 0, 2, 0 }, v.identity);
    try p.frames(2);
    try testing.expectEqual(1, g.saw.count);
    try p.seconds(8);
    try testing.expectEqual(0, g.saw.count);
    try testing.expectEqual(2, g.doc.parts.items.len);
}

test "a hole let go early closes again, and a drill held askew does not bite" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const g = p.game;
    const post = try block(&p, .{ 0, 1, -1.5 });
    try p.choose(.{ .tool = .drill });
    bitAt(&p, .{ 0, 1, -1.4 }, v.identity);
    try p.frames(2);
    try testing.expectEqual([3]f32{ 1, 1, 1 }, g.saw.laser.?.color);
    try hold(&p, 0.4);
    try testing.expect(g.saw.hole.done > 0);
    try p.seconds(4);
    try testing.expectEqual(0, g.saw.hole.part);
    bitAt(&p, .{ 0, 1, -1.4 }, v.axisAngle(.{ 0, 1, 0 }, std.math.degreesToRadians(45.0)));
    try hold(&p, 3);
    try testing.expectEqual(0, g.doc.part(post).?.hole_count);
}

test "the drill bores where it points, and a rod joined at the hole goes through it" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const g = p.game;
    const post = try starter.add(g, .block, .{ 0, 1, -1.5 }, .{ .pinned = true });
    const rod = try starter.add(g, .rod, .{ 0.12, 1, -1.5 }, .{ .size = .{ 0.04, 0.4, 0.04 } });
    try g.sync();
    try p.choose(.{ .tool = .drill });
    const mass = g.doc.part(post).?.mass();
    bitAt(&p, .{ 0, 1, -1.4 }, v.identity);
    try hold(&p, 2.2);
    const made = g.doc.part(post).?.*;
    try testing.expectEqual(1, made.hole_count);
    try testing.expectEqual(2, made.holes[0].axis);
    try testing.expect(made.mass() < mass);
    p.in.hands[right].aim.position = .{ 0.12, 1.2, -0.6 };
    try p.choose(.{ .joint = .hinge });
    try p.clickAt(.{ 0.01, 1, -1.4 });
    try p.clickAt(.{ 0.12, 1, -1.48 });
    const j = g.doc.joints.items[0];
    try near(1, @abs(j.axis[2]), 1e-4);
    const axle = g.doc.part(rod).?.*;
    try near(0, axle.position[0], 1e-4);
    try near(1, axle.position[1], 1e-4);
    try near(1, @abs(v.rotate(axle.rotation, .{ 0, 1, 0 })[2]), 1e-4);
    try testing.expect(g.sim.jointHandle(j.id) != null);
    g.setFrozen(false);
    try p.seconds(1);
    try near(1, g.doc.part(rod).?.position[1], 0.01);
}

test "repeated random cuts and holes keep the volume and the physics sound" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const g = p.game;
    _ = try starter.add(g, .block, .{ 0, 1, 0 }, .{ .size = .{ 1.2, 0.4, 0.8 } });
    try g.sync();
    var prng = std.Random.DefaultPrng.init(7);
    const random = prng.random();
    var total: f32 = 1.2 * 0.4 * 0.8;
    var cuts: u32 = 0;
    var bevels: u32 = 0;
    for (0..1500) |_| {
        if (g.doc.parts.items.len > 150) break;
        const part = g.doc.parts.items[random.uintLessThan(usize, g.doc.parts.items.len)];
        const half = part.half();
        if (random.uintLessThan(u32, 4) == 0) {
            const point = v.scale(half, 0.999);
            var near_edge = point;
            near_edge[random.uintLessThan(usize, 3)] *= random.float(f32) * 2 - 1;
            var normal: v.Vec3 = .{ 0, 0, 0 };
            normal[random.uintLessThan(usize, 3)] = 1;
            if (solid.edgeAt(part, near_edge, normal, null)) |edge| if (solid.bevel(part, edge, 0.002 + random.float(f32) * 0.02)) |bevelled| {
                total -= volumes(&.{part}) - volumes(&.{bevelled});
                g.doc.part(part.id).?.* = bevelled;
                g.doc.part(part.id).?.version += 1;
                bevels += 1;
                try g.sync();
                continue;
            } else |_| {};
        }
        if (random.uintLessThan(u32, 4) == 0) {
            const axis = random.uintLessThan(u32, 3);
            var at: v.Vec3 = undefined;
            for (0..3) |i| at[i] = (random.float(f32) * 2 - 1) * half[i];
            const bored = solid.drill(part, axis, at, 0.006 + random.float(f32) * 0.03) catch continue;
            total -= volumes(&.{part}) - volumes(&.{bored});
            g.doc.part(part.id).?.* = bored;
            g.doc.part(part.id).?.version += 1;
            try g.sync();
            continue;
        }
        var normal: v.Vec3 = undefined;
        for (&normal) |*c| c.* = random.float(f32) * 2 - 1;
        // some square cuts among the slanted ones
        if (random.boolean()) {
            normal = .{ 0, 0, 0 };
            normal[random.uintLessThan(usize, 3)] = 1;
        }
        normal = v.normalize(normal);
        const reach = v.dot(.{ @abs(normal[0]), @abs(normal[1]), @abs(normal[2]) }, half);
        const before = g.doc.parts.items.len;
        try shop.cut(g, part.id, normal, (random.float(f32) * 2 - 1) * reach);
        if (g.doc.parts.items.len > before) cuts += 1;
    }
    try testing.expect(cuts > 40 and bevels > 10);
    try near(total, volumes(g.doc.parts.items), total * 2e-3);
    for (g.doc.parts.items) |part| {
        try testing.expect(part.share > 0 and part.share <= 1);
        for (part.size) |s| try testing.expect(s >= solid.thinnest - 1e-4);
    }
    _ = try g.scene();
    g.setFrozen(false);
    try p.seconds(2);
    for (g.doc.parts.items) |part| for (part.position) |c| try testing.expect(std.math.isFinite(c) and @abs(c) < 100);
    std.debug.print("fuzzed cuts: {d} cuts, {d} bevels, {d} parts\n", .{ cuts, bevels, g.doc.parts.items.len });
}

test "the trashcan takes what is let go over it or falls in, and undo gives it back" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const g = p.game;
    _ = try starter.add(g, .trashcan, .{ 0.8, 0.3, -1.5 }, .{});
    const id = try block(&p, .{ 0, 0.1, -1.5 });
    p.in.hands[right].grip.position = .{ 0, 0.1, -1.5 };
    try p.frames(1);
    p.in.hands[right].squeeze = 1;
    try p.frames(1 + chord_frames);
    p.in.hands[right].grip.position = .{ 0.8, 0.85, -1.5 };
    try p.frames(2);
    p.in.hands[right].squeeze = 0;
    try p.frames(2);
    try testing.expectEqual(1, g.doc.parts.items.len);
    try g.undo();
    try testing.expectEqual(2, g.doc.parts.items.len);
    try near(0, g.doc.part(id).?.position[0], 1e-3);

    // dropped from above while physics runs
    g.doc.part(id).?.position = .{ 0.8, 1.2, -1.5 };
    g.doc.part(id).?.version += 1;
    try g.sync();
    g.setFrozen(false);
    try p.seconds(1);
    try testing.expectEqual(1, g.doc.parts.items.len);
    try g.undo();
    try testing.expectEqual(2, g.doc.parts.items.len);
    try p.seconds(1);
    // it came back beside the can, not into it
    try testing.expectEqual(2, g.doc.parts.items.len);
    try testing.expect(g.doc.part(id).?.position[0] > 1.0);
}

const paint = @import("paint.zig");
const palette = @import("palette.zig");

/// Sprays at a point for a while, then lets the trigger go.
fn sprayAt(p: *Player, target: v.Vec3, time: f32) !void {
    p.aimAt(right, target);
    try p.frames(1);
    p.in.hands[right].trigger = 1;
    try p.seconds(time);
    p.in.hands[right].trigger = 0;
    try p.frames(2);
}

/// The colour and coverage sprayed on the face of a part at a point of its frame.
fn texelOf(g: *Game, id: u32, face: u8, point: v.Vec3) u8 {
    const half = g.doc.part(id).?.half();
    const at = paint.onFace(face, point);
    const b = paint.basis(face);
    for (g.doc.layers.coatsOf(id)) |c| if (c.face == face) {
        const x = at[0] / @abs(v.dot(half, b.right)) / 2 + 0.5;
        const y = at[1] / @abs(v.dot(half, b.up)) / 2 + 0.5;
        const i: usize = @intFromFloat(std.math.clamp(x * @as(f32, @floatFromInt(c.w)), 0, @as(f32, @floatFromInt(c.w - 1))));
        const j: usize = @intFromFloat(std.math.clamp(y * @as(f32, @floatFromInt(c.h)), 0, @as(f32, @floatFromInt(c.h - 1))));
        return c.texels[j * c.w + i];
    };
    return 0;
}

const near_face = 4;

/// A wide board that faces the player, sprayed red around its left end.
fn sprayedBoard(p: *Player) !u32 {
    const id = try starter.add(p.game, .block, .{ 0, 1.2, -1.2 }, .{ .size = .{ 1, 0.4, 0.04 } });
    try p.game.sync();
    try p.choose(.{ .tool = .spray });
    try sprayAt(p, .{ -0.3, 1.2, -1.18 }, 0.3);
    return id;
}

test "the spray can paints where it points, part of a part, and undo takes a pull back" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const id = try sprayedBoard(&p);
    try testing.expectEqual(1 << 4 | 15, texelOf(p.game, id, near_face, .{ -0.3, 0, 0.02 }));
    try testing.expectEqual(0, texelOf(p.game, id, near_face, .{ 0.3, 0, 0.02 }));
    try testing.expectEqual(0, p.game.doc.part(id).?.paint);
    try testing.expectEqual(1, p.game.undos.items.len);
    // another colour goes over it
    p.game.state.spray.color = 5;
    try sprayAt(&p, .{ -0.3, 1.2, -1.18 }, 0.3);
    try testing.expectEqual(5 << 4 | 15, texelOf(p.game, id, near_face, .{ -0.3, 0, 0.02 }));
    try p.game.undo();
    try testing.expectEqual(1 << 4 | 15, texelOf(p.game, id, near_face, .{ -0.3, 0, 0.02 }));
    try p.game.undo();
    try testing.expectEqual(0, p.game.doc.layers.coats.items.len);
    try testing.expectEqual(0, p.game.doc.layers.texels);
}

test "the fill mode coats the whole part and covers what was sprayed" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const id = try sprayedBoard(&p);
    try p.choose(.{ .paint = 4 });
    // choosing a colour in the menu keeps the can spraying
    try testing.expectEqual(.spray, p.game.tool);
    try p.choose(.{ .tool = .paint });
    try p.clickAt(.{ 0, 1.2, -1.18 });
    try testing.expectEqual(4, p.game.doc.part(id).?.paint);
    try testing.expectEqual(0, p.game.doc.layers.coats.items.len);
}

test "a decal is stuck on with the wrist's turn, sized and peeled off" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const id = try starter.add(p.game, .block, .{ 0, 1.2, -1.2 }, .{ .size = .{ 1, 0.4, 0.04 } });
    try p.game.sync();
    try p.choose(.{ .tool = .decal });
    p.game.state.spray.shape = 'A';
    p.aimAt(right, .{ 0.1, 1.25, -1.18 });
    try p.frames(2);
    try testing.expect(p.game.state.spray.mark != null);
    const size = p.game.state.spray.size;
    const height = p.game.rig[1];
    p.in.hands[right].stick = .{ 0, 1 };
    try p.frames(30);
    p.in.hands[right].stick = .{ 0, 0 };
    try testing.expect(p.game.state.spray.size > size * 1.2);
    try testing.expectEqual(height, p.game.rig[1]);
    try p.click();
    const made = p.game.doc.layers.decalsOf(id);
    try testing.expectEqual(1, made.len);
    try testing.expectEqual(near_face, made[0].face);
    try near(0.1, made[0].u, 0.01);
    try near(0.05, made[0].v, 0.01);
    try near(0, made[0].angle, 0.01);
    const scene = try p.game.scene();
    try testing.expect(scene.paint.len > 64);
    try p.choose(.{ .tool = .peel });
    try p.clickAt(.{ -0.45, 1.2, -1.18 });
    try testing.expectEqual(1, p.game.doc.layers.decals.items.len);
    try p.clickAt(.{ 0.1, 1.25, -1.18 });
    try testing.expectEqual(0, p.game.doc.layers.decals.items.len);
    try p.game.undo();
    try testing.expectEqual(1, p.game.doc.layers.decals.items.len);
}

test "paint and decals go with their piece when a part is cut, and with a copy and a deletion" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const id = try sprayedBoard(&p);
    // one decal to the right, one across where the cut will go
    for ([_]f32{ 0.35, 0 }) |u| try p.game.doc.layers.stick(testing.allocator, .{ .part = id, .shape = 2, .face = near_face, .color = 7, .u = u, .v = 0, .size = 0.08 });
    try shop.cut(p.game, id, .{ 1, 0, 0 }, 0);
    const other = p.game.doc.parts.items[1].id;
    const left_piece: u32 = if (p.game.doc.part(id).?.position[0] < 0) id else other;
    const right_piece: u32 = if (left_piece == id) other else id;
    // the dab was 0.3 left of the middle, so 0.05 right of the left piece's middle
    try testing.expectEqual(1 << 4 | 15, texelOf(p.game, left_piece, near_face, .{ -0.05, 0, 0.02 }));
    try testing.expectEqual(0, p.game.doc.layers.coatsOf(right_piece).len);
    // the new end faces are bare
    for (p.game.doc.layers.coats.items) |c| try testing.expect(c.face == near_face);
    try testing.expectEqual(1, p.game.doc.layers.decalsOf(left_piece).len);
    try testing.expectEqual(2, p.game.doc.layers.decalsOf(right_piece).len);
    try near(0.25, p.game.doc.layers.decalsOf(left_piece)[0].u, 0.01);

    const before = p.game.doc.layers.texels;
    try p.choose(.{ .tool = .copy });
    p.aimAt(right, p.game.doc.part(left_piece).?.position);
    try p.frames(1);
    try p.click();
    try testing.expectEqual(3, p.game.doc.parts.items.len);
    const copied = p.game.doc.parts.items[2].id;
    try testing.expectEqual(1, p.game.doc.layers.decalsOf(copied).len);
    try testing.expect(p.game.doc.layers.texels > before);
    try p.game.deletePart(copied);
    try testing.expectEqual(before, p.game.doc.layers.texels);
    try testing.expectEqual(3, p.game.doc.layers.decals.items.len);
}

test "paint survives the save, a cut opening and a blueprint, and old saves still load" {
    var saves: Saves = .{ .tmp = testing.tmpDir(.{}) };
    defer saves.tmp.cleanup();
    const options = try saves.options();
    var p = try Player.init(options);
    defer p.deinit();
    const id = try sprayedBoard(&p);
    try p.game.doc.layers.stick(testing.allocator, .{ .part = id, .shape = 'G', .face = near_face, .color = 7, .u = 0.2, .v = 0, .size = 0.08 });
    const texels = p.game.doc.layers.texels;
    const red = texelOf(p.game, id, near_face, .{ -0.3, 0, 0.02 });
    try p.game.save(1);
    p.game.doc.layers.clear(testing.allocator);
    try p.game.load(1);
    try testing.expectEqual(texels, p.game.doc.layers.texels);
    try testing.expectEqual(red, texelOf(p.game, id, near_face, .{ -0.3, 0, 0.02 }));
    try testing.expectEqual(1, p.game.doc.layers.decalsOf(id).len);

    try blueprint.capture(p.game, id);
    try p.game.library.load(testing.allocator, testing.io, options.save_dir.?);
    for (p.game.library.items.items) |made| {
        try testing.expectEqual(texels, made.layers.texels);
        try testing.expectEqual(1, made.layers.decals.items.len);
    }
    try blueprint.stamp(p.game, &p.game.library.items.items[0], .{ 2, 0, -1 }, 0);
    const stamped = p.game.doc.parts.items[1].id;
    try testing.expectEqual(red, texelOf(p.game, stamped, near_face, .{ -0.3, 0, 0.02 }));
    try testing.expectEqual(1, p.game.doc.layers.decalsOf(stamped).len);

    // a doorway through a painted wall keeps the paint on the pieces beside it
    const wall = try building.place(p.game, building.wallPart(.{ -2, 0, -4 }, .{ 2, 0, -4 }, 0).?);
    try p.game.sync();
    const w = p.game.doc.part(wall).?.*;
    const face: u8 = near_face;
    _ = try paint.spray(testing.allocator, &p.game.doc.layers, w, .{ -1.5, 0, w.size[2] / 2 }, .{ 0, 0, 1 }, .{ 0, 0, -1 }, 0.3, 2, 15);
    _ = try building.cut(p.game, wall, .{ 0.5, 1, -4 }, .doorway, 1);
    var kept: u32 = 0;
    for (p.game.doc.parts.items) |part| {
        if (part.kind != .wall) continue;
        const local = v.unapply(part.pose(), v.apply(w.pose(), .{ -1.5, 0, w.size[2] / 2 }));
        if (@abs(local[0]) < part.size[0] / 2 and @abs(local[1]) < part.size[1] / 2) kept = part.id;
    }
    const at = v.unapply(p.game.doc.part(kept).?.pose(), v.apply(w.pose(), .{ -1.5, 0, w.size[2] / 2 }));
    try testing.expectEqual(2 << 4 | 15, texelOf(p.game, kept, face, at));
    try testing.expect(try building.closeOpening(p.game, p.game.doc.part(kept).?.*));
    const whole = p.game.doc.parts.items[p.game.doc.parts.items.len - 1];
    try testing.expectEqual(2 << 4 | 15, texelOf(p.game, whole.id, face, v.unapply(whole.pose(), v.apply(w.pose(), .{ -1.5, 0, w.size[2] / 2 }))));

    // format 4 had no paint: header, then parts, welds and joints
    var old: model.Doc = .{};
    defer old.deinit(testing.allocator);
    _ = try old.addPart(testing.allocator, model.Part.init(.block, .{ 0, 1, 0 }));
    const bytes = try old.serialize(testing.allocator);
    defer testing.allocator.free(bytes);
    var four: std.ArrayList(u8) = .empty;
    defer four.deinit(testing.allocator);
    try four.appendSlice(testing.allocator, bytes[0..24]);
    // one part, which also ended before the tooth figures
    const part_end = 32 + @offsetOf(model.Part, "module");
    try four.appendSlice(testing.allocator, bytes[32..part_end]);
    try four.appendSlice(testing.allocator, bytes[32 + @sizeOf(model.Part) ..]);
    four.items[4] = 4;
    var loaded: model.Doc = .{};
    defer loaded.deinit(testing.allocator);
    try loaded.deserialize(testing.allocator, four.items);
    try testing.expectEqual(1, loaded.parts.items.len);
    // a damaged canvas is refused and leaves the document alone
    const now = try p.game.doc.serialize(testing.allocator);
    defer testing.allocator.free(now);
    try testing.expectError(error.BadSave, loaded.deserialize(testing.allocator, now[0 .. now.len - 1]));
    try testing.expectEqual(1, loaded.parts.items.len);
}

test "sheets come from the browser in standard sizes, lie still, and take the grinder, drill, welder and nailgun" {
    var p = try Player.init(empty);
    defer p.deinit();
    for (catalog.sheets, 0..) |s, i| {
        const part = model.Part.sheet(i, .{ @as(f32, @floatFromInt(i % 3)) * 3 - 3, 0.3, -3 - @as(f32, @floatFromInt(i / 3)) * 2 });
        try testing.expect(part.mass() > 0 and part.price() > 0);
        try testing.expectEqual(s.size, part.size);
        _ = try p.game.doc.addPart(testing.allocator, part);
    }
    try p.game.sync();
    try p.seconds(3);
    for (p.game.doc.parts.items) |part| try near(part.size[1] / 2, part.position[1], 0.012);

    try p.choose(.{ .sheet = 4 });
    try p.clickAt(.{ 0, 0, -1.2 });
    const made = p.game.doc.parts.items[catalog.sheets.len];
    try testing.expectEqual(.sheet, made.kind);
    try testing.expectEqual(catalog.Material.steel, made.material);
    try testing.expectEqual(catalog.sheets[4].size, made.size);

    // the thinnest of them cut square, at a slant, and drilled
    try shop.cut(p.game, made.id, .{ 1, 0, 0 }, 0.3);
    try testing.expectEqual(catalog.sheets.len + 2, p.game.doc.parts.items.len);
    try shop.cut(p.game, made.id, v.normalize(.{ 1, 0, 1 }), 0);
    try testing.expectEqual(catalog.sheets.len + 3, p.game.doc.parts.items.len);
    const piece = p.game.doc.part(made.id).?;
    piece.* = try solid.drill(piece.*, 1, .{ 0, 0, 0 }, 0.02);
    piece.version += 1;
    try p.game.sync();
    try p.seconds(1);
    for (p.game.doc.parts.items) |part| {
        try testing.expect(std.math.isFinite(part.position[1]) and part.position[1] > -0.02);
    }
    // welded and nailed
    const a = p.game.doc.parts.items[0].id;
    const b = try p.game.doc.addPart(testing.allocator, model.Part.sheet(0, v.add(p.game.doc.parts.items[0].position, .{ 0, 0.006, 0 })));
    try p.game.sync();
    try p.game.doc.weld(testing.allocator, a, b);
    try p.game.sync();
    try testing.expect(p.game.doc.welded(a, b));
    try p.choose(.{ .tool = .pin });
    try p.clickAt(p.game.doc.part(made.id).?.position);
    try testing.expect(p.game.doc.part(made.id).?.pinned);
}

test "the palette picks the colour, the nozzle and the decal with the ray" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    try p.choose(.{ .tool = .spray });
    try p.frames(2);
    try paletteAt(&p, .{ .color = 3 });
    try testing.expectEqual(3, p.game.state.spray.color);
    try paletteAt(&p, .{ .nozzle = 2 });
    try testing.expectEqual(2, p.game.state.spray.nozzle);
    try paletteAt(&p, .{ .tool = .paint });
    try testing.expectEqual(.paint, p.game.tool);
    try paletteAt(&p, .{ .color = 5 });
    try testing.expectEqual(5, p.game.state.paint);
    try p.choose(.{ .tool = .decal });
    try p.frames(2);
    try paletteAt(&p, .{ .shape = 2 });
    try testing.expectEqual(2, p.game.state.spray.shape);
    try paletteAt(&p, .{ .shape = 'A' });
    try testing.expectEqual('A', p.game.state.spray.shape);
    const scene = try p.game.scene();
    try testing.expect(scene.boards.len > 0);
}

/// Presses a button of the palette with the right ray.
fn paletteAt(p: *Player, action: palette.Action) !void {
    try p.clickAt(p.game.palette.point(p.game, action).?);
}

const terrain = @import("../terrain.zig");

test "the player walks up a hill, stands on it, and is stopped by a tree" {
    var p = try Player.init(empty);
    defer p.deinit();
    try p.frames(1);
    const g = p.game;
    g.rig = .{ 14, 0, -44 };
    try p.seconds(1);
    p.in.head.rotation = v.yaw(-std.math.pi / 2.0);
    p.in.hands[left].stick = .{ 0, 1 };
    var highest: f32 = 0;
    for (0..8 * 120) |_| {
        try p.frames(1);
        highest = @max(highest, g.feet);
        try near(terrain.height(g.head.position[0], g.head.position[2]), g.feet, 0.3);
    }
    try testing.expect(highest > 4);
    p.in.hands[left].stick = .{ 0, 0 };
    try p.seconds(1);
    try near(terrain.height(g.head.position[0], g.head.position[2]), g.feet, 0.001);

    const tree = for (terrain.obstacles()) |o| {
        if (o.kind != .boulder) break o;
    } else unreachable;
    g.rig = .{ tree.position[0] - 2, 0, tree.position[2] };
    g.feet = terrain.height(g.rig[0], g.rig[2]);
    p.in.hands[left].stick = .{ 0, 1 };
    try p.seconds(3);
    try testing.expect(g.head.position[0] < tree.position[0]);
}

test "a part set on a hill rests there, and the ray finds the slope" {
    var p = try Player.init(empty);
    defer p.deinit();
    try p.frames(1);
    p.game.rig = .{ 22, 0, -44 };
    try p.seconds(2);
    try p.choose(.{ .part = .block });
    const x = 24.5;
    try p.clickAt(.{ x, terrain.height(x, -44), -44 });
    try testing.expectEqual(1, p.game.doc.parts.items.len);
    try p.seconds(2);
    const at = p.game.doc.parts.items[0].position;
    try testing.expect(at[1] > 2);
    try near(terrain.height(at[0], at[2]) + 0.1, at[1], 0.12);
}

test "the buggy drives off the plot and stays on the land" {
    var p = try Player.init(empty);
    defer p.deinit();
    try prefabs.buggy(p.game, .{ 0, 0, 17 }, -std.math.pi / 2.0);
    try p.seconds(2);
    const g = p.game;
    const id = kindOf(g, .seat).id;
    const ride = g.doc.part(id).?.position[1];
    try seat.sit(g, id);
    p.in.hands[left].stick = .{ 0, 1 };
    try p.seconds(9);
    const end = g.doc.part(id).?.position;
    std.debug.print("off the plot: to {d:.1} {d:.2} {d:.1}\n", .{ end[0], end[1], end[2] });
    try testing.expect(std.math.hypot(end[0] - terrain.plot_centre[0], end[2] - terrain.plot_centre[1]) > terrain.plot_radius + 10);
    try near(terrain.height(end[0], end[2]) + ride, end[1], 0.4);
    try testing.expect(upness(g.doc.part(id).?.*) > 0.9);
}

test "a save from the flat yard loads: the plot as it was, what a hill now covers on top of it" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var path: [128]u8 = undefined;
    const dir = try std.fmt.bufPrint(&path, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    var p = try Player.init(.{ .starter = false, .save_dir = dir, .frozen = true });
    defer p.deinit();
    const home = try block(&p, .{ 0, 0.1, -1.5 });
    const buried = try block(&p, .{ 36, 0.1, -44 });
    try p.game.save(1);
    try p.game.load(1);
    try near(0.1, p.game.doc.part(home).?.position[1], 0.001);
    try near(terrain.height(36, -44) + 0.15, p.game.doc.part(buried).?.position[1], 0.3);
}

test "a part held on the ray settles on the face it comes to" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const g = p.game;
    _ = try starter.add(g, .block, .{ 0, 1.2, -2.5 }, .{ .size = .{ 1.5, 1.5, 0.2 }, .pinned = true });
    const small = try block(&p, .{ 0, 1.2, -2.15 });
    p.in.hands[right].aim.position = .{ 0, 1.2, -0.3 };
    p.aimAt(right, .{ 0, 1.2, -2.15 });
    try p.frames(2);
    p.in.hands[right].squeeze = 1;
    try p.frames(3 + chord_frames);
    // pointed a little short of the wall, it lies against it
    const held = g.doc.part(small).?;
    try near(-2.4 + held.half()[2], held.position[2], 1e-3);
}

test "a ray that just misses a small part takes it" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const g = p.game;
    const button = try starter.add(g, .button, .{ 0, 1.2, -2 }, .{ .pinned = true });
    try g.sync();
    const half = g.doc.part(button).?.half();
    p.aimAt(right, .{ half[0] + 0.025, 1.2, -2 });
    try p.frames(2);
    try testing.expectEqual(button, g.hands[right].aim.part);
    p.aimAt(right, .{ half[0] + 0.2, 1.2, -2 });
    try p.frames(2);
    try testing.expect(g.hands[right].aim.what != .part);
}

test "holding the other trigger lists the modes, and a short pull steps them" {
    var p = try Player.init(empty);
    defer p.deinit();
    const g = p.game;
    try takeTool(&p, .cable);
    try trigger(&p, left);
    try testing.expectEqual(.hose, g.state.joint);
    p.in.hands[left].trigger = 1;
    try p.seconds(0.5);
    try testing.expect(g.picker.open);
    const picker_mod = @import("picker.zig");
    var index: u32 = 0;
    while (!std.meta.eql(picker_mod.entry(.cable, index), .{ .joint = .shaft })) index += 1;
    p.aimAt(right, g.picker.point(index));
    try p.frames(2);
    p.in.hands[left].trigger = 0;
    try p.frames(2);
    try testing.expectEqual(.joint, g.tool);
    try testing.expectEqual(.shaft, g.state.joint);
    // letting go without moving keeps the mode
    p.aimAt(right, .{ 0, 1, -2 });
    p.in.hands[left].trigger = 1;
    try p.seconds(0.5);
    p.in.hands[left].trigger = 0;
    try p.frames(2);
    try testing.expectEqual(.shaft, g.state.joint);
    try testing.expect(!g.picker.open);
}

const belts = @import("belt.zig");

/// A board with four pulleys on bearings, the last inside the triangle of the others.
fn pulleys(p: *Player) !struct { board: u32, ids: [4]u32 } {
    const board = try starter.add(p.game, .block, .{ 0, 1.3, -2 }, .{ .size = .{ 1.6, 1.2, 0.05 }, .pinned = true });
    const at = [4]v.Vec3{ .{ -0.5, 1, -1.9 }, .{ 0.5, 1, -1.9 }, .{ 0.5, 1.6, -1.9 }, .{ 0, 1.15, -1.9 } };
    const across = [4]f32{ 0.24, 0.12, 0.36, 0.12 };
    var ids: [4]u32 = undefined;
    for (&ids, at, across) |*id, position, d| id.* = try bearing(p, board, .pulley, position, .{ d, 0.05, d });
    return .{ .board = board, .ids = ids };
}

fn stringBelt(p: *Player, ids: []const u32, flips: u16) !u32 {
    var picks: [belts.max_pulleys]belts.Pulley = undefined;
    for (ids, picks[0..ids.len]) |id, *pick| pick.* = .{ .part = id, .point = p.game.doc.part(id).?.position, .normal = .{ 0, 0, 1 } };
    const joint = try belts.insert(&p.game.doc, p.game.gpa, belts.draft(&p.game.doc, picks[0..ids.len], flips));
    try p.game.sync();
    return joint;
}

/// Turns the first pulley with a motor.
fn motorize(p: *Player, board: u32, id: u32, speed: f32) !void {
    for (p.game.doc.joints.items) |*j| if (j.b == id and j.kind == .hinge) {
        j.kind = .motor;
        j.drive = 1;
        j.speed = speed;
        j.force = 250;
        p.game.sim.world.destroyJoint(p.game.sim.jointState(j.id).?.handle);
    };
    _ = try power(p, board);
}

fn beltJoints(doc: *const model.Doc) usize {
    var n: usize = 0;
    for (doc.joints.items) |j| n += @intFromBool(j.kind == .belt);
    return n;
}

test "one belt turns four pulleys by their radii, the inner one backwards, and survives losing them" {
    var p = try Player.init(empty);
    defer p.deinit();
    const g = p.game;
    const made = try pulleys(&p);
    const ids = made.ids;
    const first = try stringBelt(&p, &ids, 0);
    try testing.expectEqual(4, beltJoints(&g.doc));
    var b = belts.of(&g.doc, first).?;
    try testing.expectEqual(4, b.len);
    for (b.list(), [_]bool{ false, false, false, true }) |m, back| try testing.expectEqual(back, m.back);
    try motorize(&p, made.board, ids[0], 4);
    try p.seconds(2);
    try near(4, turning(&p, ids[0]), 0.1);
    try near(8, turning(&p, ids[1]), 0.2);
    try near(4.0 / 1.5, turning(&p, ids[2]), 0.1);
    try near(-8, turning(&p, ids[3]), 0.2);
    try testing.expect(g.sim.jointState(first).?.run > 0.5);
    try testing.expectEqual(0, g.sim.jointState(first).?.slip);

    try g.deletePart(ids[3]);
    try testing.expectEqual(3, beltJoints(&g.doc));
    try p.seconds(1);
    try near(8, turning(&p, ids[1]), 0.2);
    try near(4.0 / 1.5, turning(&p, ids[2]), 0.1);
    try g.deletePart(ids[1]);
    try testing.expectEqual(1, beltJoints(&g.doc));
    try p.seconds(1);
    try near(4.0 / 1.5, turning(&p, ids[2]), 0.1);
    try g.undo();
    try testing.expectEqual(3, beltJoints(&g.doc));
    try g.deletePart(ids[0]);
    try g.deletePart(ids[1]);
    try testing.expectEqual(0, beltJoints(&g.doc));
    try g.undo();
    try g.undo();
    try g.undo();
    try testing.expectEqual(4, beltJoints(&g.doc));

    // one delete takes the whole belt
    for (g.doc.joints.items) |j| if (j.kind == .belt) {
        try g.deleteJoint(j.id);
        break;
    };
    try testing.expectEqual(0, beltJoints(&g.doc));
    try g.undo();
    b = belts.of(&g.doc, for (g.doc.joints.items) |j| {
        if (j.kind == .belt) break j.id;
    } else unreachable).?;
    try testing.expectEqual(4, b.len);
}

test "a crossed belt reverses, a weak one slips, and tune grips harder" {
    var p = try Player.init(empty);
    defer p.deinit();
    const g = p.game;
    const board = try starter.add(g, .block, .{ 0, 1.3, -2 }, .{ .size = .{ 1.6, 1.2, 0.05 }, .pinned = true });
    const big = try bearing(&p, board, .pulley, .{ -0.4, 1.2, -1.9 }, .{ 0.24, 0.05, 0.24 });
    const small = try bearing(&p, board, .pulley, .{ 0.4, 1.2, -1.9 }, .{ 0.12, 0.05, 0.12 });
    const id = try stringBelt(&p, &.{ big, small }, 2);
    try testing.expectEqual(1, beltJoints(&g.doc));
    try motorize(&p, board, big, 4);
    try p.seconds(1);
    try near(-8, turning(&p, small), 0.2);

    // a brake on the driven pulley that the weakest belt cannot overcome
    for (g.doc.joints.items) |*j| if (j.b == small and j.kind == .hinge) {
        j.force = 60;
        g.sim.world.destroyJoint(g.sim.jointState(j.id).?.handle);
    };
    g.doc.joint(id).?.force = belts.tensions[0];
    try g.sync();
    try p.seconds(1);
    try near(4, turning(&p, big), 0.2);
    try testing.expect(@abs(turning(&p, small)) < 1);
    try testing.expect(g.sim.jointState(id).?.slip > 0);
    g.doc.joint(id).?.force = belts.tensions[belts.tensions.len - 1];
    try g.sync();
    try p.seconds(1);
    try near(-8, turning(&p, small), 0.3);
}

test "belts keep their pulleys through saving, copying and blueprints, and old belts load as before" {
    var p = try Player.init(empty);
    defer p.deinit();
    const g = p.game;
    const made = try pulleys(&p);
    _ = try stringBelt(&p, &made.ids, 0);

    const bytes = try g.doc.serialize(g.gpa);
    defer g.gpa.free(bytes);
    var other: model.Doc = .{};
    defer other.deinit(g.gpa);
    try other.deserialize(g.gpa, bytes);
    try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(g.doc.joints.items), std.mem.sliceAsBytes(other.joints.items));

    try blueprint.capture(g, made.ids[0]);
    const print = g.library.items.items[0];
    try blueprint.stamp(g, &print, .{ 4, 0, -2 }, 0);
    try testing.expectEqual(8, beltJoints(&g.doc));
    try testing.expectEqual(6, g.sim.couplings.items.len);
    var numbers: [2]f32 = .{ 0, 0 };
    for (g.doc.joints.items) |j| if (j.kind == .belt) {
        if (numbers[0] == 0) numbers[0] = j.travel else if (j.travel != numbers[0]) numbers[1] = j.travel;
    };
    try testing.expect(numbers[1] != 0);
    for (g.doc.joints.items) |j| if (j.kind == .belt) {
        try testing.expectEqual(4, belts.of(&g.doc, j.id).?.len);
    };

    // the copy leaves out the board, which is anchored, and keeps the belt on its pulleys
    g.doc.part(made.board).?.pinned = false;
    try g.sync();
    try menu.run(g, .{ .tool = .copy });
    const before = g.doc.parts.items.len;
    try p.clickAt(.{ -0.5, 1, -1.9 });
    try testing.expect(g.doc.parts.items.len > before);
    try testing.expectEqual(12, beltJoints(&g.doc));
    try testing.expectEqual(9, g.sim.couplings.items.len);

    // a belt of an older save: one joint between two gears, with the ratio that was set
    g.doc.clear(g.gpa);
    g.sim.clear();
    const board = try starter.add(g, .block, .{ 0, 1.3, -2 }, .{ .size = .{ 1.6, 1.2, 0.05 }, .pinned = true });
    const a = try bearing(&p, board, .gear, .{ -0.4, 1.2, -1.9 }, .{ 0.2, 0.05, 0.2 });
    const b = try bearing(&p, board, .gear, .{ 0.4, 1.2, -1.9 }, .{ 0.2, 0.05, 0.2 });
    _ = try g.doc.addJoint(g.gpa, .{ .kind = .belt, .a = a, .b = b, .anchor_a = .{ 0, 0, 0 }, .anchor_b = .{ 0, 0, 0 }, .ratio = 4, .rest = 0.8 });
    try g.sync();
    try motorize(&p, board, a, 2);
    g.frozen = false;
    try p.seconds(1);
    try near(8, turning(&p, b), 0.2);
}

test "pulleys are picked in order with the wrench, and an engine on the belt turns them all" {
    var p = try Player.init(empty);
    defer p.deinit();
    const g = p.game;
    const made = try pulleys(&p);
    const ids = made.ids;
    try menu.run(g, .{ .joint = .belt });
    for ([_]u32{ ids[0], ids[1], ids[2] }) |id| try p.clickAt(g.doc.part(id).?.position);
    try testing.expectEqual(3, g.state.pulley_count);
    // another one again goes over to the other side
    try p.clickAt(g.doc.part(ids[2]).?.position);
    try testing.expectEqual(4, g.state.flips);
    try p.clickAt(g.doc.part(ids[2]).?.position);
    try p.clickAt(g.doc.part(ids[0]).?.position);
    try testing.expectEqual(3, beltJoints(&g.doc));
    try testing.expectEqual(0, g.state.pulley_count);

    // a trigger at nothing confirms too
    for (g.doc.joints.items) |j| if (j.kind == .belt) {
        belts.remove(&g.doc, j.id);
        break;
    };
    const motor = try starter.add(g, .engine, .{ 0, 0.16, -1.9 }, .{ .pinned = true });
    try g.sync();
    for ([_]u32{ motor, ids[1], ids[2], ids[0] }) |id| try p.clickAt(g.doc.part(id).?.position);
    try p.clickAt(.{ 0, 4, -1 });
    try testing.expectEqual(4, beltJoints(&g.doc));
    for (g.doc.joints.items) |*j| if (j.kind == .belt) {
        j.drive = 1;
    };
    try p.seconds(3);
    const speed = turning(&p, ids[0]);
    try testing.expect(speed > 10);
    try near(speed * 2, turning(&p, ids[1]), speed * 0.05);
    try near(speed / 1.5, turning(&p, ids[2]), speed * 0.05);
}

const gear = @import("gear.zig");
const gizmo = @import("gizmo.zig");

/// Changes the teeth of a part the way the panel would leave it.
fn cutTeeth(p: *Player, id: u32, kind: gear.Form, angle: i8) !void {
    const part = p.game.doc.part(id).?;
    part.gear = kind;
    part.angle = angle;
    part.version += 1;
    gear.refresh(part);
    try p.game.sync();
}

/// A gear on a hinge through a pinned board that stands clear behind it, turning about `axis`.
fn wheelOn(p: *Player, board: u32, position: v.Vec3, size: v.Vec3, axis: v.Vec3) !u32 {
    const tools = @import("tools.zig");
    const id = try starter.add(p.game, .gear, position, .{ .size = size, .rotation = v.fromTo(.{ 0, 1, 0 }, axis) });
    try p.game.sync();
    _ = try tools.connect(p.game, .hinge, .{ .part = board, .point = position, .normal = axis }, .{ .part = id, .point = position, .normal = axis });
    try p.game.sync();
    return id;
}

fn spinOf(p: *Player, id: u32) f32 {
    const rate = p.game.sim.world.velocity(p.game.sim.bodyOf(&p.game.doc, id)).angular;
    return v.dot(rate, gear.axis(p.game.doc.part(id).?.*));
}

fn standingBoard(p: *Player) !u32 {
    const id = try starter.add(p.game, .block, .{ 0, 1.2, -3 }, .{ .size = .{ 1.6, 0.8, 0.05 }, .pinned = true });
    try p.game.sync();
    return id;
}

test "a shape handle drags one face, keeps the other and undoes in one step" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const g = p.game;
    g.help = false;
    const id = try block(&p, .{ 0, 1, -1.5 });
    try p.choose(.{ .tool = .shape });
    p.in.hands[right].aim.position = .{ 0.2, 1.2, -0.3 };
    try p.clickAt(.{ 0, 1, -1.4 });
    try testing.expectEqual(id, g.state.gizmo.part);
    var buffer: [6]gizmo.Handle = undefined;
    const handle = for (gizmo.handles(g, &buffer)) |h| {
        if (h.kind == .face and h.axis == 0 and h.sign > 0) break h;
    } else return error.NoHandle;
    p.aimAt(right, handle.at);
    try p.frames(1);
    p.in.hands[right].trigger = 1;
    try p.frames(2 + chord_frames);
    p.aimAt(right, v.add(handle.at, .{ 0.3, 0, 0 }));
    try p.frames(2);
    p.in.hands[right].trigger = 0;
    try p.frames(2);
    var made = g.doc.part(id).?.*;
    try near(0.5, made.size[0], 0.051);
    try near(-0.1, made.position[0] - made.size[0] / 2, 0.001);
    try near(made.mass(), g.sim.world.mass(g.sim.bodyOf(&g.doc, id)), 0.1);
    try g.undo();
    made = g.doc.part(id).?.*;
    try near(0.2, made.size[0], 0.001);
    try near(0, made.position[0], 0.001);
}

test "gears of each type turn at their ratios and the right way round" {
    var p = try Player.init(empty);
    defer p.deinit();
    const g = p.game;
    const front: v.Vec3 = .{ 0, 0, 1 };
    const board = try standingBoard(&p);
    // helical pair, 20 and 10 teeth of 15 mm
    const a = try wheelOn(&p, board, .{ -0.5, 1.2, -2.9 }, .{ 0.3, 0.05, 0.3 }, front);
    const b = try wheelOn(&p, board, .{ -0.275, 1.2, -2.9 }, .{ 0.15, 0.05, 0.15 }, front);
    try cutTeeth(&p, a, .spur, 20);
    // the same hand does not mesh
    try cutTeeth(&p, b, .spur, 20);
    try testing.expectEqual(0, g.sim.couplings.items.len);
    try testing.expect(gear.fit(g.doc.part(a).?.*, g.doc.part(b).?.*) == .wrong);
    try cutTeeth(&p, b, .spur, -20);
    try testing.expectEqual(1, g.sim.couplings.items.len);

    // a 40 tooth ring round a 16 tooth pinion
    const hoop = try wheelOn(&p, board, .{ 0.4, 1.2, -2.9 }, .{ 0.645, 0.05, 0.645 }, front);
    try cutTeeth(&p, hoop, .ring, 0);
    const inside = try wheelOn(&p, board, .{ 0.58, 1.2, -2.9 }, .{ 0.24, 0.05, 0.24 }, front);
    try testing.expectEqual(40, gear.teeth(g.doc.part(hoop).?.*));
    try testing.expectEqual(2, g.sim.couplings.items.len);
    try motorize(&p, board, a, 2);
    try motorize(&p, board, inside, 3);
    try p.seconds(2);
    try near(-2 * spinOf(&p, a), spinOf(&p, b), 0.1);
    try near(0.4 * spinOf(&p, inside), spinOf(&p, hoop), 0.05);
    try testing.expect(spinOf(&p, hoop) > 1);
    // the ring is hollow where the ray passes through its middle
    const hit = g.sim.world.raycast(.{ 0.4, 1.2, -2 }, .{ 0, 0, -2 }, .world).?;
    try testing.expectEqual(board, g.doc.parts.items[g.sim.partOfHit(hit).?].id);
}

test "bevel gears turn a corner" {
    var p = try Player.init(empty);
    defer p.deinit();
    const g = p.game;
    const board = try standingBoard(&p);
    const up: v.Vec3 = .{ 0, 1, 0 };
    const east: v.Vec3 = .{ 1, 0, 0 };
    const flat = try wheelOn(&p, board, .{ 0, 1.1, -2.6 }, .{ 0.3, 0.05, 0.3 }, up);
    const side = try wheelOn(&p, board, .{ -0.15, 1.175, -2.6 }, .{ 0.15, 0.05, 0.15 }, east);
    try cutTeeth(&p, flat, .bevel, 0);
    try cutTeeth(&p, side, .bevel, 0);
    try testing.expectEqual(1, g.sim.couplings.items.len);
    try motorize(&p, board, flat, 2);
    try p.seconds(2);
    try near(2, spinOf(&p, flat), 0.1);
    try near(-4, spinOf(&p, side), 0.2);
}

test "a worm drives its wheel slowly and holds it when nothing drives the worm" {
    var p = try Player.init(empty);
    defer p.deinit();
    const g = p.game;
    const front: v.Vec3 = .{ 0, 0, 1 };
    const east: v.Vec3 = .{ 1, 0, 0 };
    const board = try standingBoard(&p);
    const wheel = try wheelOn(&p, board, .{ 0, 1.0, -2.9 }, .{ 0.3, 0.05, 0.3 }, front);
    const screw = try starter.add(g, .worm, .{ 0, 1.195, -2.9 }, .{ .rotation = v.fromTo(.{ 0, 1, 0 }, east) });
    try g.sync();
    _ = try @import("tools.zig").connect(g, .hinge, .{ .part = board, .point = .{ 0.1, 1.195, -2.9 }, .normal = east }, .{ .part = screw, .point = .{ 0.1, 1.195, -2.9 }, .normal = east });
    try g.sync();
    try testing.expectEqual(1, g.sim.couplings.items.len);
    // held against its own weight and a shove
    g.sim.world.setVelocity(g.sim.bodyOf(&g.doc, wheel), .{ .angular = .{ 0, 0, 3 } });
    try p.seconds(1);
    try near(0, spinOf(&p, wheel), 0.05);
    try motorize(&p, board, screw, 10);
    try p.seconds(2);
    try near(10, spinOf(&p, screw), 0.3);
    try near(10.0 / 20.0, spinOf(&p, wheel), 0.05);
}

test "a toothed rack takes only a pinion of its tooth size" {
    var p = try Player.init(empty);
    defer p.deinit();
    const g = p.game;
    const board = try standingBoard(&p);
    const front: v.Vec3 = .{ 0, 0, 1 };
    const pinion = try wheelOn(&p, board, .{ 0, 1, -2.9 }, .{ 0.21, 0.05, 0.21 }, front);
    const bar = try starter.add(g, .rack, .{ 0, 1.13, -2.9 }, .{ .rotation = v.axisAngle(front, std.math.pi) });
    try g.sync();
    const slide = try prefabs.connect(g, .slider, board, .{ 0, 1.13, -2.9 }, bar, .{ 0, 1.13, -2.9 }, .{ 1, 0, 0 });
    slide.travel = 1;
    try motorize(&p, board, pinion, 1);
    try p.seconds(1.5);
    try near(-0.15, g.doc.part(bar).?.position[0], 0.03);
    g.doc.part(bar).?.module = 0.025;
    g.doc.part(bar).?.version += 1;
    try g.sync();
    const at = g.doc.part(bar).?.position[0];
    try p.seconds(1);
    try near(at, g.doc.part(bar).?.position[0], 0.02);
}

test "the panel changes teeth and type, and meshes a gear with its neighbour" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const g = p.game;
    g.help = false;
    const front: v.Vec3 = .{ 0, 0, 1 };
    const board = try standingBoard(&p);
    const a = try wheelOn(&p, board, .{ -0.3, 1.2, -2.9 }, .{ 0.3, 0.05, 0.3 }, front);
    const b = try wheelOn(&p, board, .{ 0.3, 1.2, -2.9 }, .{ 0.15, 0.05, 0.15 }, front);
    try p.choose(.{ .tool = .shape });
    g.head = .{ .position = .{ 0, 1.6, 0 } };
    gizmo.select(g, b, 0);
    try gizmo.step(g, .teeth, 1);
    try testing.expectEqual(11, gear.teeth(g.doc.part(b).?.*));
    try near(0.165, g.doc.part(b).?.size[0], 0.001);
    // press the Mesh button with the ray
    const button = gizmo.point(g, .mesh).?;
    p.in.hands[right].aim.position = .{ 0.2, 1.4, -0.3 };
    try p.clickAt(button);
    try near(0.15 + 0.0825, v.distance(g.doc.part(a).?.position, g.doc.part(b).?.position), 0.002);
    try testing.expectEqual(1, g.sim.couplings.items.len);
    // a tooth more stays in mesh
    try gizmo.step(g, .teeth, 1);
    try near(0.15 + 0.09, v.distance(g.doc.part(a).?.position, g.doc.part(b).?.position), 0.002);
    try testing.expectEqual(1, g.sim.couplings.items.len);
    const hoop = gizmo.point(g, .{ .type = .ring }).?;
    try p.clickAt(hoop);
    try testing.expectEqual(.ring, g.doc.part(b).?.gear);
    try testing.expectEqual(40, gear.teeth(g.doc.part(b).?.*));
    try g.undo();
    try testing.expectEqual(.spur, g.doc.part(b).?.gear);
    try testing.expectEqual(12, gear.teeth(g.doc.part(b).?.*));
    try gizmo.step(g, .module, 1);
    try near(0.025, gear.module(g.doc.part(b).?.*), 0.0001);
    try testing.expectEqual(0, g.sim.couplings.items.len);
}

test "tooth figures survive saving, old saves, blueprints and copies" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const g = p.game;
    const id = try starter.add(g, .gear, .{ 0, 0.5, -1.5 }, .{});
    const screw = try starter.add(g, .worm, .{ 0.6, 0.5, -1.5 }, .{});
    g.doc.part(id).?.module = 0.025;
    g.doc.part(id).?.gear = .bevel;
    g.doc.part(screw).?.starts = 3;
    g.doc.part(screw).?.angle = -5;
    try g.sync();
    const bytes = try g.doc.serialize(testing.allocator);
    defer testing.allocator.free(bytes);
    g.doc.clear(g.gpa);
    try g.doc.deserialize(testing.allocator, bytes);
    try testing.expectEqual(.bevel, g.doc.part(id).?.gear);
    try near(0.025, g.doc.part(id).?.module, 0.0001);
    try testing.expectEqual(3, g.doc.part(screw).?.starts);
    try testing.expectEqual(-5, g.doc.part(screw).?.angle);
    g.sim.clear();
    try g.sync();

    try p.choose(.{ .tool = .copy });
    g.help = false;
    try p.clickAt(.{ 0, 0.5, -1.5 });
    const made = g.doc.parts.items[g.doc.parts.items.len - 1];
    try testing.expectEqual(.bevel, made.gear);
    try near(0.025, made.module, 0.0001);

    try blueprint.capture(g, id);
    const stamped = g.doc.parts.items.len;
    try blueprint.stamp(g, &g.library.items.items[0], .{ 3, 0, -3 }, 0);
    try testing.expectEqual(.bevel, g.doc.parts.items[stamped].gear);
}

test "a save from before tooth figures loads with plain gears" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const g = p.game;
    const id = try starter.add(g, .gear, .{ 0, 0.5, -1.5 }, .{});
    const bytes = try g.doc.serialize(testing.allocator);
    defer testing.allocator.free(bytes);
    // format 5 is the same without the last bytes of each part
    const tail = @sizeOf(model.Part) - @offsetOf(model.Part, "module");
    const start = std.mem.indexOf(u8, bytes, std.mem.asBytes(g.doc.part(id).?)).?;
    var old: std.ArrayList(u8) = .empty;
    defer old.deinit(testing.allocator);
    try old.appendSlice(testing.allocator, bytes[0 .. start + @sizeOf(model.Part) - tail]);
    try old.appendSlice(testing.allocator, bytes[start + @sizeOf(model.Part) ..]);
    std.mem.writeInt(u32, old.items[4..8], 5, .little);
    g.doc.clear(g.gpa);
    try g.doc.deserialize(testing.allocator, old.items);
    try testing.expectEqual(.spur, g.doc.part(id).?.gear);
    try testing.expectEqual(20, gear.teeth(g.doc.part(id).?.*));
}

test "welded and jointed parts follow the face they sit on" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const g = p.game;
    const base = try starter.add(g, .beam, .{ 0, 1, -2 }, .{ .size = .{ 1, 0.1, 0.1 } });
    const cap = try starter.add(g, .block, .{ 0.6, 1, -2 }, .{});
    const far = try starter.add(g, .block, .{ -0.6, 1, -2 }, .{});
    const wheel = try starter.add(g, .wheel, .{ 0.4, 1, -1.85 }, .{});
    try g.sync();
    _ = try g.doc.weld(g.gpa, base, cap);
    _ = try g.doc.weld(g.gpa, base, far);
    const hinge = try prefabs.connect(g, .hinge, base, .{ 0.4, 1, -1.95 }, wheel, .{ 0.4, 1, -1.85 }, .{ 0, 0, 1 });
    try g.sync();
    try testing.expect(try gizmo.setSize(g, base, 0, 1, 1.5));
    try near(0.25, g.doc.part(base).?.position[0], 0.001);
    try near(1.1, g.doc.part(cap).?.position[0], 0.001);
    try near(-0.6, g.doc.part(far).?.position[0], 0.001);
    try near(0.9, g.doc.part(wheel).?.position[0], 0.001);
    const ends = @import("sim.zig").Sim.anchors(&g.doc, g.doc.joint(hinge.id).?.*);
    try near(0.9, ends[0][0], 0.001);
    try near(0.9, ends[1][0], 0.001);
    try p.seconds(0.2);
    try near(0.9, g.doc.part(wheel).?.position[0], 0.01);
}

test "a cut part changes length, keeps its holes and refuses a slanted cross section" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const g = p.game;
    const id = try starter.add(g, .beam, .{ 0, 1, -2 }, .{ .size = .{ 1, 0.1, 0.1 } });
    var part = g.doc.part(id).?.*;
    part = try solid.drill(part, 2, .{ 0.3, 0, 0 }, 0.02);
    // a mitre across the far end
    part.planes[0] = .{ std.math.sqrt1_2, std.math.sqrt1_2, 0, 0.45 * std.math.sqrt1_2 };
    part.plane_count = 1;
    solid.refresh(&part);
    g.doc.part(id).?.* = part;
    g.doc.part(id).?.version += 1;
    try g.sync();
    const mass = part.mass();
    try testing.expect(!try gizmo.setSize(g, id, 1, 1, 0.2));
    try testing.expect(try gizmo.setSize(g, id, 0, 1, 1.4));
    const made = g.doc.part(id).?.*;
    try near(1.4, made.size[0], 0.001);
    try testing.expectEqual(1, made.hole_count);
    // the hole stays as far from the end it was nearest
    try near(0.5 - 0.3, 0.7 - made.holes[0].center[0], 0.001);
    try near(mass + 0.4 * 0.1 * 0.1 * 600, made.mass(), 0.3);
}

/// The edge of a beam along its length, seen from the top face: +y and +z.
fn longEdge(p: model.Part) !solid.Edge {
    return solid.edgeAt(p, .{ 0, p.size[1] / 2, p.size[2] / 2 - 0.001 }, .{ 0, 1, 0 }, null) orelse error.NoEdge;
}

fn meshVolume(part: model.Part) !f32 {
    var vertices: std.ArrayList(@import("../render/scene.zig").Vertex) = .empty;
    defer vertices.deinit(testing.allocator);
    var indices: std.ArrayList(u32) = .empty;
    defer indices.deinit(testing.allocator);
    try solid.mesh(part, testing.allocator, &vertices, &indices);
    var six: f32 = 0;
    var i: usize = 0;
    while (i < indices.items.len) : (i += 3) {
        const a = vertices.items[indices.items[i]].position;
        const b = vertices.items[indices.items[i + 1]].position;
        const c = vertices.items[indices.items[i + 2]].position;
        six += v.dot(a, v.cross(b, c));
    }
    return six / 6;
}

test "bevels take off a 45 degree prism, stack, and are refused where they do not fit" {
    var p = model.Part.init(.beam, .{ 0, 1, 0 });
    p.size = .{ 1, 0.1, 0.1 };
    const one = try solid.bevel(p, try longEdge(p), 0.01);
    try near(45, (try longEdge(p)).slope(), 0.01);
    try near(p.mass() * (1 - 0.5 * 0.01 * 0.01 / 0.01), one.mass(), 1e-5);
    try testing.expect(one.price() < p.price() and one.shaped());
    try testing.expectEqual(p.size, one.size);
    try near(one.share * 0.01, try meshVolume(one), 1e-7);

    // the edge left beside the chamfer takes one of its own
    const again = solid.edgeAt(one, .{ 0, 0.05, 0.0399 }, .{ 0, 1, 0 }, null).?;
    try near(22.5, again.slope(), 0.01);
    const two = try solid.bevel(one, again, 0.004);
    try testing.expectEqual(2, two.bevel_count);
    try testing.expect(two.mass() < one.mass());

    // an edge across an end, and one already bevelled twice keeps the box
    const end = solid.edgeAt(two, .{ 0.499, 0.05, 0 }, .{ 0, 1, 0 }, null).?;
    const three = try solid.bevel(two, end, 0.02);
    try near(three.share * 0.01, try meshVolume(three), 1e-7);
    try testing.expectError(error.TooWide, solid.bevel(p, try longEdge(p), 0.1));
    const bored = try solid.drill(p, 1, .{ 0, 0, 0 }, 0.021);
    try testing.expectError(error.NearHole, solid.bevel(bored, try longEdge(bored), 0.03));
    try testing.expectError(error.NearEdge, solid.drill(try solid.bevel(p, try longEdge(p), 0.03), 1, .{ 0, 0, 0 }, 0.021));
    try testing.expectError(error.NotBox, solid.bevel(model.Part.init(.rod, .{ 0, 0, 0 }), try longEdge(p), 0.005));

    // a cut takes the bevel to both pieces
    const made = try solid.split(one, .{ 1, 0, 0 }, 0.2);
    for (made.pieces) |piece| try testing.expectEqual(1, piece.bevel_count);
    try near(volumes(&.{one}), volumes(&made.pieces), 1e-7);
    // and the edge of a slanted end can be bevelled
    const piece = (try solid.split(p, tilted(30), 0.2)).pieces[0];
    var slanted: ?solid.Edge = null;
    const top: v.Vec3 = .{ (piece.planes[0][3] - 0.001) / piece.planes[0][0], 0.05, 0 };
    slanted = solid.edgeAt(piece, top, .{ 0, 1, 0 }, null);
    const trimmed = try solid.bevel(piece, slanted.?, 0.008);
    try testing.expect(trimmed.mass() < piece.mass());
    try near(trimmed.share * trimmed.size[0] * 0.01, try meshVolume(trimmed), 1e-7);
}

test "aiming at an edge previews a bevel, the drag sets its width, and welds, joints and paint stay" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const g = p.game;
    const beam = try starter.add(g, .beam, .{ 0, 1, -1.5 }, .{ .size = .{ 1, 0.1, 0.1 } });
    const under = try starter.add(g, .block, .{ -0.4, 0.85, -1.5 }, .{});
    const post = try starter.add(g, .block, .{ 0.3, 1.15, -1.5 }, .{ .size = .{ 0.1, 0.2, 0.1 } });
    try g.doc.weld(g.gpa, beam, under);
    try g.sync();
    const tools = @import("tools.zig");
    const hinge = try tools.connect(g, .hinge, .{ .part = beam, .point = .{ 0.3, 1.05, -1.5 }, .normal = .{ 0, 1, 0 } }, .{ .part = post, .point = .{ 0.3, 1.05, -1.5 }, .normal = .{ 0, 1, 0 } });
    try g.doc.layers.stick(g.gpa, .{ .part = beam, .shape = 2, .face = 3, .color = 3, .u = 0, .v = 0, .size = 0.04 });
    _ = try paint.spray(g.gpa, &g.doc.layers, g.doc.part(beam).?.*, .{ -0.2, 0.05, 0 }, .{ 0, 1, 0 }, .{ 0, -1, 0 }, 0.05, 2, 15);
    try g.sync();
    const whole = g.doc.part(beam).?.*;
    try p.choose(.{ .tool = .bevel });

    // only the rim of a face bevels
    p.aimAt(right, .{ 0, 1.05, -1.5 });
    try p.frames(1);
    try testing.expect(g.state.bevel == null);
    p.aimAt(right, .{ 0, 1.05, -1.458 });
    try p.frames(1);
    try testing.expect(g.state.bevel.?.valid);
    try testing.expectEqualStrings("Bevel 5 mm x 45 deg", shop.note(g));

    p.in.hands[right].trigger = 1;
    try p.frames(2 + chord_frames);
    try testing.expect(g.state.busy());
    try testing.expectEqual(0, g.doc.part(beam).?.bevel_count);
    // 15 mm further from the edge
    p.aimAt(right, .{ 0, 1.05, -1.473 });
    try p.frames(2);
    try near(0.02, g.state.bevel.?.width, 1e-6);
    p.in.hands[right].trigger = 0;
    try p.frames(2);
    const made = g.doc.part(beam).?.*;
    try testing.expectEqual(1, made.bevel_count);
    try near(whole.mass() * (1 - 0.5 * 0.02 * 0.02 / 0.01), made.mass(), 1e-4);
    try testing.expectEqual(3, g.doc.parts.items.len);
    try testing.expect(g.doc.welded(beam, under) and g.doc.joint(hinge) != null and g.sim.jointHandle(hinge) != null);
    try testing.expectEqual(1, g.doc.layers.decalsOf(beam).len);
    try testing.expectEqual(1, g.doc.layers.coatsOf(beam).len);
    try near(made.mass() + g.doc.part(under).?.mass(), g.sim.world.mass(g.sim.bodyOf(&g.doc, beam)), 0.01);
    try testing.expectEqualStrings("Bevelled 20 mm: 5.88 kg", g.message[0..g.message_len]);
    try g.undo();
    try testing.expectEqual(0, g.doc.part(beam).?.bevel_count);

    // B lets go of a drag without grinding
    p.aimAt(right, .{ 0, 1.05, -1.458 });
    try p.frames(1);
    p.in.hands[right].trigger = 1;
    try p.frames(2 + chord_frames);
    p.in.hands[right].secondary = true;
    try p.frames(2);
    p.in.hands[right].secondary = false;
    p.in.hands[right].trigger = 0;
    try p.frames(2);
    try testing.expectEqual(0, g.doc.part(beam).?.bevel_count);
    try testing.expectEqual(3, g.doc.parts.items.len);
}

test "thin sheets bevel on their rims alone, and rods say they cannot be bevelled" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const g = p.game;
    var sheet = model.Part.sheet(0, .{ 0, 1, -1.5 });
    sheet.size = .{ 1, 0.006, 0.5 };
    const id = try g.doc.addPart(g.gpa, sheet);
    try g.sync();
    try p.choose(.{ .tool = .bevel });
    // the thin side and the middle of the panel
    for ([_]v.Vec3{ .{ 0, 1, -1.25 }, .{ 0, 1.003, -1.5 }, .{ 0, 1.003, -1.3 } }) |at| {
        p.aimAt(right, at);
        try p.frames(1);
        try testing.expect(g.state.bevel == null);
    }
    p.aimAt(right, .{ 0, 1.003, -1.256 });
    try p.frames(1);
    try testing.expect(g.state.bevel.?.valid);
    try p.click();
    try testing.expectEqual(1, g.doc.part(id).?.bevel_count);
    // the other rim of the same side has only 1 mm left to give
    const other = solid.edgeAt(g.doc.part(id).?.*, .{ 0, -0.003, 0.249 }, .{ 0, -1, 0 }, null).?;
    try testing.expectError(error.TooWide, solid.bevel(g.doc.part(id).?.*, other, 0.005));

    const rod = try starter.add(g, .rod, .{ 0.6, 1, -1.2 }, .{});
    try g.sync();
    p.aimAt(right, .{ 0.6, 1.5, -1.2 });
    p.in.hands[right].aim.position = .{ 0.6, 2, -0.8 };
    p.aimAt(right, .{ 0.6, 1 + g.doc.part(rod).?.size[1] / 2, -1.2 });
    try p.frames(1);
    try testing.expectEqualStrings("Rod: cannot be bevelled", shop.note(g));
}

test "bevels survive resize, save, copy, blueprints and saves made before them" {
    var saves: Saves = .{ .tmp = testing.tmpDir(.{}) };
    defer saves.tmp.cleanup();
    const options = try saves.options();
    var p = try Player.init(options);
    defer p.deinit();
    const g = p.game;
    try g.newWorld();
    g.doc.clear(g.gpa);
    const beam = try starter.add(g, .beam, .{ 0, 0.05, -2 }, .{});
    try g.sync();
    try shop.bevel(g, beam, try longEdge(g.doc.part(beam).?.*), 0.015);
    const removed = 0.5 * 0.015 * 0.015;
    const size = g.doc.part(beam).?.size;
    try testing.expect(try gizmo.setSize(g, beam, 2, 1, 0.2));
    var made = g.doc.part(beam).?.*;
    try near(1 - removed / (size[1] * 0.2), made.share, 1e-5);

    try g.save(1);
    try g.newWorld();
    try g.load(1);
    try testing.expectEqual(1, g.doc.part(beam).?.bevel_count);
    try near(made.mass(), g.doc.part(beam).?.mass(), 1e-5);

    try blueprint.capture(g, beam);
    var other = try Player.init(options);
    defer other.deinit();
    const read = other.game.library.items.items[0];
    try testing.expectEqual(1, read.parts[0].bevel_count);
    try blueprint.stamp(other.game, &other.game.library.items.items[0], .{ 3, 0, 0 }, 1);
    try near(made.mass(), other.game.doc.parts.items[other.game.doc.parts.items.len - 1].mass(), 1e-4);

    try p.choose(.{ .tool = .copy });
    p.in.hands[right].trigger = 1;
    p.aimAt(right, g.doc.part(beam).?.position);
    try p.frames(2 + chord_frames);
    p.in.hands[right].trigger = 0;
    try p.frames(2);
    try testing.expectEqual(1, g.doc.parts.items[g.doc.parts.items.len - 1].bevel_count);

    // a format 6 save: the same parts without the fields that came after `unused`
    var old = try Player.init(.{ .starter = false, .frozen = true });
    defer old.deinit();
    g.doc.clear(g.gpa);
    made = model.Part.init(.beam, .{ 0, 1, 0 });
    _ = try g.doc.addPart(g.gpa, made);
    const bytes = try g.doc.serialize(testing.allocator);
    defer testing.allocator.free(bytes);
    const header = 24 + 8;
    const short = @offsetOf(model.Part, "bevel_count");
    var six: std.ArrayList(u8) = .empty;
    defer six.deinit(testing.allocator);
    try six.appendSlice(testing.allocator, bytes[0 .. header + short]);
    try six.appendSlice(testing.allocator, bytes[header + @sizeOf(model.Part) ..]);
    six.items[4] = 6;
    try old.game.doc.deserialize(testing.allocator, six.items);
    try testing.expectEqual(0, old.game.doc.parts.items[0].bevel_count);
    try testing.expectEqual(made.size, old.game.doc.parts.items[0].size);
}

test "a shut room is dark, a doorway lets the sky in and a lamp's light stops at walls" {
    var p = try Player.init(empty);
    defer p.deinit();
    const g = p.game;
    try testing.expect(try building.room(g, .{ -2, 0, -6 }, .{ 2, 0, -2 }));
    _ = try building.place(g, building.slabPart(.roof, .{ -2.1, 0, -6.1 }, .{ 2.1, 0, -1.9 }, building.storey).?);
    const lamp: v.Vec3 = .{ 1.75, 1.5, -4 };
    const id = try starter.add(g, .lamp, lamp, .{ .pinned = true });
    _ = try power(&p, id);
    try p.frames(2);
    const field = &g.view.light;
    field.wait();
    const middle: v.Vec3 = .{ 0, 1, -4 };
    try testing.expect(field.sky(middle).? < 0.02);
    try testing.expect(field.sky(.{ 0, 1, 0 }).? > 0.98);
    try testing.expect(field.sky(.{ 2.5, 1, -4 }).? > 0.9);
    try testing.expect(field.reaches(lamp, middle).?);
    try testing.expect(!field.reaches(lamp, .{ 2.5, 1.5, -4 }).?);

    try testing.expect(try building.cut(g, building.wallAt(g, .{ 0, 1, -2 }).?, .{ 0, 1, -2 }, .doorway, -1));
    try g.sync();
    try p.frames(2);
    field.wait();
    try testing.expect(field.settled());
    try testing.expect(field.sky(.{ 0, 1, -2.5 }).? > 0.4);
    try testing.expect(field.sky(.{ 0, 1, -2.5 }).? > field.sky(.{ -1.5, 1, -5.5 }).?);
}

test "the menu floats with the body: hands and small head motion leave it, turning and walking bring it" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const g = p.game;
    try p.frames(1);
    g.menu.toggle();
    try p.frames(1);
    const first = g.menu.pose.position;
    try testing.expect(first[0] < -0.2 and first[2] < -0.4 and first[1] < p.in.head.position[1]);
    p.in.hands[left].grip.position = .{ -0.6, 0.7, 0.2 };
    p.in.head = .{ .position = v.add(p.in.head.position, .{ 0.1, -0.05, 0.05 }), .rotation = v.yaw(0.5) };
    try p.seconds(1);
    try testing.expect(v.distance(first, g.menu.pose.position) < 0.01);
    p.in.head.rotation = v.yaw(-1.6);
    try p.seconds(2);
    try testing.expect(g.menu.pose.position[0] > 0.2);
    p.in.head.position[0] += 1;
    try p.seconds(2);
    try testing.expect(g.menu.pose.position[0] > 1.2);
}

test "a tool reaches less far than the trigger does" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const g = p.game;
    g.tool_arm = @import("game.zig").tool_reach;
    g.tool = .delete;
    _ = try block(&p, .{ 0.3, 1.2, -1.5 });
    p.aimAt(right, .{ 0.3, 1.2, -1.5 });
    try p.seconds(0.3);
    try testing.expectEqual(.part, g.hands[right].aim.what);
    _ = try block(&p, .{ -1, 1.2, -3 });
    p.aimAt(right, .{ -1, 1.2, -3 });
    p.in.hands[right].trigger = 1;
    try p.seconds(0.8);
    try testing.expect(g.hands[right].aim.what != .part);
}

test "an empty hand takes a part within arm's reach, and farther only with the trigger held" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const g = p.game;
    g.arm = @import("game.zig").arm_reach;
    const id = try block(&p, .{ 0.3, 1.2, -3 });
    p.aimAt(right, .{ 0.3, 1.2, -3 });
    try p.seconds(0.5);
    try testing.expect(g.hands[right].aim.what != .part);
    try testing.expectEqual(.none, g.highlight.shown);
    p.in.hands[right].trigger = 1;
    try p.seconds(0.8);
    try testing.expectEqual(.part, g.hands[right].aim.what);
    try testing.expect(g.highlight.shown.part == id);
    p.in.hands[right].squeeze = 1;
    try p.seconds(0.3);
    try testing.expectEqual(id, g.hands[right].hold.?.part);
}

test "the menu steps through the day and stops the clock" {
    var p = try Player.init(.{});
    defer p.deinit();
    const g = p.game;
    g.hour = 7.4;
    for ([_]f32{ 13, 19, 23.5, 7.4 }) |hour| {
        try menu.run(g, .daytime);
        try testing.expectApproxEqAbs(hour, g.hour, 1e-3);
    }
    try menu.run(g, .clock);
    try p.seconds(0.5);
    try testing.expectApproxEqAbs(@as(f32, 7.4), g.hour, 1e-3);
}

test "walking follows the head at once, and the left stick steps aside" {
    var p = try Player.init(.{ .starter = false });
    defer p.deinit();
    const g = p.game;
    p.in.hands[left].stick = .{ 0, 1 };
    try p.seconds(0.5);
    const from = g.head.position;
    p.in.head.rotation = v.yaw(-std.math.pi / 2.0);
    try p.seconds(0.5);
    try testing.expect(g.head.position[0] > from[0] + 0.9);
    try near(from[2], g.head.position[2], 0.05);
    p.in.head.rotation = v.yaw(0);
    p.in.hands[left].stick = .{ -1, 0 };
    const aside = g.head.position;
    try p.seconds(0.5);
    try testing.expect(g.head.position[0] < aside[0] - 0.9);
    try near(aside[2], g.head.position[2], 0.05);
    // let go, it stands still from the next frame
    p.in.hands[left].stick = .{ 0, 0 };
    try p.frames(1);
    const stood = g.head.position;
    try p.seconds(0.3);
    try near(0, v.distance(stood, g.head.position), 1e-4);
}

test "the right stick turns in steps or smoothly, exactly about the head" {
    var p = try Player.init(.{ .starter = false });
    defer p.deinit();
    const g = p.game;
    // off the middle of the tracked space, where a wrong pivot would show
    p.in.head = .{ .position = .{ 0.7, 1.6, -0.9 }, .rotation = v.yaw(0.4) };
    try p.seconds(0.3);
    const stood = g.head.position;
    const yaw = g.rig_yaw;
    p.in.hands[right].stick = .{ 1, 0.4 };
    try p.seconds(0.5);
    try near(-g.settings.snap_turn, g.rig_yaw - yaw, 1e-4);
    try near(0, v.distance(stood, g.head.position), 1e-3);
    p.in.hands[right].stick = .{ 0, 0 };
    try p.frames(2);
    // the weaker axis does nothing
    p.in.hands[right].stick = .{ 0.75, 0.9 };
    try p.frames(5);
    try near(-g.settings.snap_turn, g.rig_yaw - yaw, 1e-4);
    g.settings.snap_turn = 0;
    p.in.hands[right].stick = .{ -1, 0 };
    for (0..60) |_| {
        try p.frames(1);
        try near(0, v.distance(stood, g.head.position), 1e-3);
    }
    try testing.expect(g.rig_yaw > yaw);
}

test "Y and the right stick's click bring what is looked at to the real front" {
    for ([_]bool{ true, false }) |by_y| {
        var p = try Player.init(.{ .starter = false });
        defer p.deinit();
        const g = p.game;
        p.in.head.rotation = v.yaw(0.2);
        try p.frames(2);
        const front = p.in.head.rotation;
        p.in.head.rotation = v.yaw(1.3);
        try p.frames(2);
        const looked = v.rotate(g.head.rotation, .{ 0, 0, -1 });
        const stood = g.head.position;
        const button = if (by_y) &p.in.hands[left].secondary else &p.in.hands[right].stick_click;
        button.* = true;
        try p.frames(1);
        button.* = false;
        p.in.head.rotation = front;
        try p.seconds(0.05);
        try testing.expect((try g.scene()).exposure < 0.3);
        try p.seconds(0.1);
        try near(1, (try g.scene()).exposure, 1e-5);
        try near(0, v.distance(looked, v.rotate(g.head.rotation, .{ 0, 0, -1 })), 1e-3);
        try near(0, v.distance(stood, g.head.position), 1e-3);
    }
}

test "one grip press takes a part, the next lets it go, and the trigger lets the right stick turn it" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const g = p.game;
    g.settings.press_grab = true;
    g.snapping = .{ .grid = 0, .angle = 0, .surface = false };
    const id = try block(&p, .{ 0.3, 1.2, -1 });
    p.aimAt(right, .{ 0.3, 1.2, -1 });
    try p.frames(1);
    for ([_]f32{ 1, 0 }) |squeeze| {
        p.in.hands[right].squeeze = squeeze;
        try p.frames(2 + chord_frames);
        try testing.expectEqual(id, g.hands[right].hold.?.part);
        try testing.expectEqual(.holding, g.hands[right].mode);
    }
    const yaw = g.rig_yaw;
    p.in.hands[right].trigger = 1;
    try p.frames(2 + chord_frames);
    p.in.hands[right].stick = .{ 1, 0 };
    try p.frames(3);
    try near(yaw, g.rig_yaw, 1e-5);
    try testing.expect(g.hands[right].hold.?.spin != 0);
    // let go of the trigger, the stick still over does not turn the player
    p.in.hands[right].trigger = 0;
    try p.frames(3);
    try near(yaw, g.rig_yaw, 1e-5);
    p.in.hands[right].stick = .{ 0, 0 };
    try p.frames(2);
    p.in.hands[right].stick = .{ 1, 0 };
    try p.frames(2);
    try testing.expect(g.rig_yaw < yaw);
    p.in.hands[right].squeeze = 1;
    try p.frames(2 + chord_frames);
    try testing.expect(g.hands[right].hold == null);
    // the press that let go does not take it again
    try p.frames(5);
    try testing.expect(g.hands[right].hold == null);
}

test "a grip puts the tool away, but not while it runs, and a quick tap brings it back" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const g = p.game;
    p.aimAt(right, .{ 0.3, 3, -3 });
    ring.take(g, .welder);
    try p.frames(2);
    try testing.expectEqual(.tool, g.hands[right].mode);
    p.in.hands[right].trigger = 1;
    try p.frames(2 + chord_frames);
    try testing.expectEqual(.running, g.hands[right].mode);
    p.in.hands[right].squeeze = 1;
    p.in.hands[left].primary = true;
    try p.frames(3);
    try testing.expectEqual(.welder, ring.held(g).?);
    try testing.expect(!g.menu.open and !g.ring.open);
    p.in.hands[left].primary = false;
    p.in.hands[right].trigger = 0;
    p.in.hands[right].squeeze = 0;
    try p.frames(3);
    p.in.hands[right].squeeze = 1;
    try p.frames(2 + chord_frames);
    try testing.expectEqual(null, ring.held(g));
    p.in.hands[right].squeeze = 0;
    try p.frames(3);
    for ([_]?ring.Kind{ .welder, null }) |expected| {
        p.in.hands[right].squeeze = 1;
        p.in.hands[right].trigger = 1;
        try p.frames(3);
        p.in.hands[right].squeeze = 0;
        p.in.hands[right].trigger = 0;
        try p.frames(3);
        try testing.expectEqual(expected, ring.held(g));
    }
}

test "A sits and gets off with a tap, and held it asks for the lock once" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const g = p.game;
    _ = try starter.add(g, .seat, .{ 0, 0.3, -1 }, .{ .pinned = true });
    try g.sync();
    p.in.hands[right].primary = true;
    var asked: usize = 0;
    for (0..80) |_| {
        try p.frames(1);
        if (g.modes.lock) asked += 1;
    }
    p.in.hands[right].primary = false;
    try p.frames(2);
    try testing.expectEqual(1, asked);
    try testing.expect(g.seated == null and g.frozen);
    for ([_]bool{ true, false }) |sits| {
        p.in.hands[right].primary = true;
        try p.frames(4);
        p.in.hands[right].primary = false;
        try p.frames(2);
        try testing.expectEqual(sits, g.seated != null);
    }
}

test "a lever follows the hand that grips it" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const g = p.game;
    const id = try starter.add(g, .lever, .{ 0.3, 1.2, -0.6 }, .{ .pinned = true });
    try g.sync();
    p.in.hands[right].grip.position = .{ 0.3, 1.2, -0.6 };
    try p.frames(3);
    try near(0, g.doc.part(id).?.state, 1e-5);
    p.in.hands[right].squeeze = 1;
    try p.frames(2 + chord_frames);
    p.in.hands[right].grip.position[2] -= 0.09;
    try p.frames(2);
    try near(0.5, g.doc.part(id).?.state, 1e-5);
    p.in.hands[right].grip.position[2] -= 0.09;
    try p.frames(2);
    try near(1, g.doc.part(id).?.state, 1e-5);
    p.in.hands[right].squeeze = 0;
    try p.frames(2);
    p.in.hands[right].grip.position[2] += 0.3;
    try p.frames(2);
    try near(1, g.doc.part(id).?.state, 1e-5);
}

test "swapped hands put the tool in the left controller and leave the sticks" {
    var p = try Player.init(.{ .starter = false });
    defer p.deinit();
    p.game.settings.swap_hands = true;
    p.in.hands[left].grip.position = .{ -0.4, 1.1, -0.5 };
    p.in.hands[left].stick = .{ 0, 1 };
    const from = p.game.head.position[2];
    try p.seconds(0.5);
    try testing.expect(p.game.hands[right].grip.position[0] < 0);
    try testing.expect(p.game.head.position[2] < from - 0.5);
}

test "the grip at a hip holsters the tool, draws it again and swaps" {
    var p = try Player.init(.{ .starter = false });
    defer p.deinit();
    try p.seconds(0.5);
    const g = p.game;
    ring.take(g, .drill);
    // the hand goes to the hip, in tracking space, which is world space here but for the floor
    const hip = v.compose(v.inverse(g.worldFromStage()), .{ .position = body.holsterAt(&g.body, left) }).position;
    const rest = p.in.hands[left].grip.position;
    const Gesture = struct {
        fn at(q: *Player, spot: v.Vec3, back: v.Vec3) !void {
            q.in.hands[left].grip.position = spot;
            try q.frames(2);
            q.in.hands[left].squeeze = 1;
            try q.seconds(0.2);
            q.in.hands[left].squeeze = 0;
            q.in.hands[left].grip.position = back;
            try q.frames(20);
        }
    };
    try Gesture.at(&p, hip, rest);
    try testing.expectEqual(null, ring.held(g));
    try testing.expectEqual(.drill, g.body.holsters[left]);
    try Gesture.at(&p, hip, rest);
    try testing.expectEqual(.drill, ring.held(g));
    try testing.expectEqual(null, g.body.holsters[left]);
    try Gesture.at(&p, hip, rest);
    ring.take(g, .welder);
    try p.frames(2);
    try Gesture.at(&p, hip, rest);
    try testing.expectEqual(.drill, ring.held(g));
    try testing.expectEqual(.welder, g.body.holsters[left]);
}

test "an arm keeps its lengths and stretches when the hand is out of reach" {
    const elbow = body.joint(.{ 0, 0, 0 }, .{ 0.4, 0, 0 }, 0.28, 0.27, .{ 0, -1, 0 });
    try near(0.28, v.length(elbow), 0.001);
    try near(0.27, v.distance(elbow, .{ 0.4, 0, 0 }), 0.001);
    try testing.expect(elbow[1] < 0);
    try near(0.5, body.joint(.{ 0, 0, 0 }, .{ 1, 0, 0 }, 0.2, 0.2, .{ 0, -1, 0 })[0], 0.001);
}

test "the view goes outside the machine, stays level, and its place is pulled and saved" {
    var p = try Player.init(empty);
    defer p.deinit();
    try prefabs.crane(p.game, .{ 0, 0, -3 }, 0);
    try p.seconds(2);
    _ = try drivingSeat(&p);
    const g = p.game;
    try p.frames(2);
    const inside = g.head.position;
    p.in.hands[left].stick_click = true;
    try p.frames(2);
    p.in.hands[left].stick_click = false;
    try p.seconds(1);
    try near(rideview.default_offset[2], std.math.hypot(g.head.position[0] - inside[0], g.head.position[2] - inside[2]), 0.3);
    try near(1, v.rotate(g.worldFromStage().rotation, .{ 0, 1, 0 })[1], 0.0001);

    for (&p.in.hands) |*h| h.squeeze = 1;
    try p.frames(2);
    for (&p.in.hands) |*h| h.grip.position[2] += 0.3;
    try p.frames(2);
    for (&p.in.hands) |*h| h.squeeze = 0;
    try p.frames(2);
    const pulled = rideview.offsetOf(g, g.seated.?.part);
    try near(rideview.default_offset[2] - 0.9, pulled[2], 0.01);

    const bytes = try g.doc.serialize(testing.allocator);
    defer testing.allocator.free(bytes);
    g.doc.cameras.clearRetainingCapacity();
    try g.doc.deserialize(testing.allocator, bytes);
    try near(pulled[2], rideview.offsetOf(g, g.seated.?.part)[2], 0.001);
}

test "the outside camera stays within its range" {
    try near(8, v.length(rideview.clamp(.{ 0, 1, 30 })), 0.001);
    try near(1.2, v.length(rideview.clamp(.{ 0, 0, 0.2 })), 0.001);
}

test "with the wrench, the grip drags a seat's camera marker" {
    var p = try Player.init(empty);
    defer p.deinit();
    try prefabs.crane(p.game, .{ 0, 0, -3 }, 0);
    try p.seconds(2);
    const g = p.game;
    const id = kindOf(g, .seat).id;
    ring.take(g, .wrench);
    g.ride.seat = id;
    const at = v.add(v.apply(g.doc.part(id).?.pose(), seat.eye), rideview.default_offset);
    p.in.hands[right].grip.position = v.compose(v.inverse(g.worldFromStage()), .{ .position = at }).position;
    p.in.hands[right].aim.position = p.in.hands[right].grip.position;
    try p.frames(2);
    p.in.hands[right].squeeze = 1;
    try p.seconds(0.2);
    p.in.hands[right].aim.position[0] += 0.5;
    try p.frames(2);
    p.in.hands[right].squeeze = 0;
    try p.frames(2);
    try near(0.5, rideview.offsetOf(g, id)[0], 0.05);
}

fn hears(g: *const Game, kind: @import("sound.zig").Kind) bool {
    for (g.heard.slice()) |e| {
        if (e.kind == kind) return true;
    }
    return false;
}

test "a grinder spins up, grinds only while it touches, and spins down" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const id = try block(&p, .{ 0, 1, -1 });
    p.game.tool = .cut;
    discAt(&p, .{ 0.02, 2, -1 }, v.identity);
    p.in.hands[right].trigger = 1;
    try p.frames(chord_frames + 2);
    try testing.expect(hears(p.game, .motor) and !hears(p.game, .grinding));
    discAt(&p, .{ 0.02, 1.03 + p.game.doc.part(id).?.half()[1], -1 }, v.identity);
    try p.frames(2);
    try testing.expect(hears(p.game, .grinding));
    p.in.hands[right].trigger = 0;
    try p.frames(1);
    try testing.expect(hears(p.game, .spin_down) and !hears(p.game, .motor));
}

test "a drill sounds and sheds chips while its bit is in the part" {
    var p = try Player.init(.{ .starter = false, .frozen = true });
    defer p.deinit();
    const id = try block(&p, .{ 0, 1, -1 });
    p.game.tool = .drill;
    const front = -1 + p.game.doc.part(id).?.half()[2];
    bitAt(&p, .{ 0, 1, front - 0.005 }, v.identity);
    p.in.hands[right].trigger = 1;
    try p.frames(chord_frames + 6);
    try testing.expect(hears(p.game, .drilling));
    var flying: usize = 0;
    for (p.game.fx.all) |particle| flying += @intFromBool(particle.age < particle.life);
    try testing.expect(flying > 0);
}

test "a free hand pulls the welding mask down from the forehead and pushes it up" {
    var p = try Player.init(empty);
    defer p.deinit();
    p.game.tool = .weld;
    try p.frames(2);
    for ([_]bool{ true, false }) |down| {
        const from: v.Vec3 = if (down) .{ 0, 0.1, -0.1 } else .{ 0, -0.02, -0.2 };
        const to: v.Vec3 = if (down) .{ 0, -0.02, -0.2 } else .{ 0, 0.1, -0.1 };
        p.in.hands[left].grip.position = v.apply(p.in.head, from);
        try p.frames(2);
        p.in.hands[left].squeeze = 1;
        try p.frames(chord_frames + 2);
        p.in.hands[left].grip.position = v.apply(p.in.head, to);
        try p.frames(2);
        p.in.hands[left].squeeze = 0;
        try p.frames(2);
        try testing.expectEqual(down, p.game.mask.down());
    }
}

test "the controls settings survive a restart" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer testing.allocator.free(dir);
    var p = try Player.init(.{ .starter = false, .save_dir = dir });
    defer p.deinit();
    p.game.settings = .{};
    for ([_]menu.Action{ .press_grab, .snap_turn, .swap_hands }) |action| try menu.run(p.game, action);
    const chosen = p.game.settings;
    try testing.expect(!chosen.press_grab and chosen.swap_hands);
    try near(std.math.degreesToRadians(90.0), chosen.snap_turn, 1e-5);
    p.game.settings = .{};
    @import("modes.zig").Settings.load(p.game);
    try testing.expectEqual(chosen, p.game.settings);
}

test "in a cart the right stick turns the view about the head, and the left one drives" {
    var p = try Player.init(empty);
    defer p.deinit();
    const g = p.game;
    try prefabs.cart(g, .{ 0, 0, 0 }, 0);
    try p.seconds(1);
    _ = try drivingSeat(&p);
    p.in.head.position = v.add(p.in.head.position, .{ 0.2, 0, 0.15 });
    try p.frames(5);
    const stood = g.head.position;
    const looked = v.rotate(g.head.rotation, .{ 0, 0, -1 });
    p.in.hands[right].stick = .{ -1, 0 };
    try p.frames(3);
    try near(0, v.distance(stood, g.head.position), 0.01);
    try near(@cos(g.settings.snap_turn), v.dot(looked, v.rotate(g.head.rotation, .{ 0, 0, -1 })), 0.01);
    try testing.expect(g.machine.stick_drives);
}

test "the World page asks the app for its settings panel" {
    var p = try Player.init(.{ .starter = false });
    defer p.deinit();
    const g = p.game;
    g.menu.open = true;
    g.menu.page = .world;
    try p.frames(1);
    try testing.expect(g.menu.point(g, .{ .entry = .display }) != null);
    try menu.run(g, .display);
    try testing.expect(g.overlay_toggled);
}
