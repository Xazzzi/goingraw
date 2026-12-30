//! Plays the whole tutorial the way a player would: sticks, rays from a hand, grips and triggers.
const std = @import("std");
const phys = @import("../phys.zig");
const input = @import("../input.zig");
const v = @import("vec.zig");
const ring = @import("ring.zig");
const chord = @import("chord.zig");
const picker = @import("picker.zig");
const tutorial = @import("tutorial.zig");
const axle = @import("axle.zig");
const welds = @import("welds.zig");
const solid = @import("solid.zig");
const seat = @import("seat.zig");
const Session = @import("session.zig").Session;
const Game = @import("game.zig").Game;

const testing = std.testing;
const right = input.right;
const left = input.left;

/// Frames after which a lone trigger or grip is no longer the start of a chord.
const chord_frames: usize = @intFromFloat(chord.window / phys.tick + 2);

/// Hands stay in front of the chest in tracking space; only the sticks move the player.
const Player = struct {
    session: Session,
    in: input.Input = .{},
    /// Set, the hands carry and weld the parts of the cart, off by a little that follows from it.
    unsteady: ?std.Random.DefaultPrng = null,

    const rest = [2]v.Vec3{ .{ -0.3, 1.2, -0.3 }, .{ 0.3, 1.2, -0.3 } };

    fn init(save_dir: ?[]const u8) !Player {
        var p: Player = .{ .session = try Session.init(testing.allocator, testing.io, .{ .save_dir = save_dir }) };
        for (&p.in.hands, rest) |*h, chest| h.* = .{ .tracked = true, .grip = .{ .position = chest }, .aim = .{ .position = chest } };
        try p.frames(2);
        return p;
    }
    fn deinit(p: *Player) void {
        p.session.deinit();
    }
    fn game(p: *const Player) *Game {
        return p.session.game();
    }
    fn level(p: *const Player) *tutorial.Level {
        return p.game().lesson.?;
    }
    fn frames(p: *Player, n: usize) !void {
        for (0..n) |_| {
            try p.session.update(p.in);
            _ = try p.game().scene();
        }
    }
    fn seconds(p: *Player, s: f32) !void {
        try p.frames(@intFromFloat(s / phys.tick));
    }
    /// A world point in tracking space.
    fn local(p: *const Player, world: v.Vec3) v.Vec3 {
        return v.unapply(p.game().worldFromStage(), world);
    }
    fn aim(p: *Player, hand: usize, target: v.Vec3) void {
        const h = &p.in.hands[hand];
        h.grip.position = rest[hand];
        const pose: v.Pose = .{ .position = rest[hand], .rotation = v.fromTo(.{ 0, 0, -1 }, v.sub(p.local(target), rest[hand])) };
        h.aim = pose;
        h.grip = pose;
    }
    fn trigger(p: *Player, hand: usize) !void {
        p.in.hands[hand].trigger = 1;
        try p.frames(2 + chord_frames);
        p.in.hands[hand].trigger = 0;
        try p.frames(2);
    }
    /// Holds the other trigger, points the tool at an entry of the list and lets go.
    fn pick(p: *Player, wanted: picker.Entry) !void {
        p.in.hands[left].trigger = 1;
        try p.seconds(0.5);
        const list = &p.game().picker;
        try testing.expect(list.open);
        var index: u32 = 0;
        while (!std.meta.eql(picker.entry(list.kind, index), wanted)) index += 1;
        p.aim(right, list.point(index));
        try p.frames(2);
        p.in.hands[left].trigger = 0;
        try p.frames(2);
    }
    fn click(p: *Player, target: v.Vec3) !void {
        p.aim(right, target);
        try p.frames(2);
        try p.trigger(right);
    }
    fn press(p: *Player, button: *bool) !void {
        button.* = true;
        try p.frames(2);
        button.* = false;
        try p.frames(2);
    }
    /// Takes the tool from the ring, unless it is in hand already.
    fn take(p: *Player, kind: ?ring.Kind) !void {
        if (ring.held(p.game()) == kind) return;
        const hand = &p.in.hands[right];
        hand.grip.position = rest[right];
        try p.frames(1);
        hand.trigger = 1;
        hand.squeeze = 1;
        try p.frames(2 + chord_frames);
        const g = p.game();
        try testing.expect(g.ring.open);
        const facing = g.ring.geometry(g).pose.rotation;
        const group = ring.groupOf(kind);
        const out = ring.turnOf(group, ring.groups.len);
        var to: v.Vec3 = .{ 0.1 * @sin(out), 0.1 * @cos(out), 0 };
        hand.grip.position = v.add(rest[right], v.rotate(v.conj(g.worldFromStage().rotation), v.rotate(facing, to)));
        try p.frames(2);
        if (kind) |k| {
            const n = ring.groups[group].kinds.len;
            const turn = ring.itemTurn(out, std.mem.indexOfScalar(ring.Kind, ring.groups[group].kinds, k).?, n);
            to = v.add(to, .{ 0.05 * @sin(turn), 0.05 * @cos(turn), 0 });
            hand.grip.position = v.add(rest[right], v.rotate(v.conj(g.worldFromStage().rotation), v.rotate(facing, to)));
            try p.frames(2);
        }
        hand.trigger = 0;
        hand.squeeze = 0;
        try p.frames(2);
        hand.grip.position = rest[right];
        try p.frames(1);
        try testing.expectEqual(kind, ring.held(p.game()));
    }
    /// Runs the disc over the top of a beam that lies along x.
    fn saw(p: *Player, top: v.Vec3) !void {
        const hand = &p.in.hands[right];
        const back = v.inverse(p.game().worldFromStage());
        const gr = @import("grips.zig").of(.grinder);
        const offset = v.sub(@import("cut.zig").hub, gr.pose.position);
        const aim_rot = v.conj(gr.tool_tilt);
        const was = hand.*;
        for (0..600) |i| {
            const z = 0.09 - 0.18 * @as(f32, @floatFromInt(i)) / 600;
            const middle = v.add(top, .{ 0, 0.055, z });
            hand.grip = v.compose(back, .{ .position = v.sub(middle, offset), .rotation = aim_rot });
            hand.aim = hand.grip;
            hand.trigger = 1;
            try p.frames(1);
        }
        hand.* = was;
        hand.trigger = 0;
        try p.frames(3);
    }
    /// Holds the bit on a face that looks up.
    fn bore(p: *Player, mouth: v.Vec3) !void {
        const hand = &p.in.hands[right];
        const was = hand.*;
        const down = v.axisAngle(.{ 1, 0, 0 }, -std.math.pi / 2.0);
        const offset = v.sub(@import("hud.zig").tipOf(.drill), @import("grips.zig").of(.drill).pose.position);
        hand.grip = v.compose(v.inverse(p.game().worldFromStage()), .{ .position = v.sub(mouth, v.rotate(down, offset)), .rotation = down });
        hand.aim = hand.grip;
        hand.trigger = 1;
        try p.seconds(5);
        hand.* = was;
        hand.trigger = 0;
        try p.frames(3);
    }
    /// Looks at a spot and walks with the left stick until within `close` of it.
    fn walk(p: *Player, to: v.Vec3, close: f32) !void {
        const looked = p.in.head.rotation;
        for (0..1200) |_| {
            const g = p.game();
            var way = v.sub(to, g.head.position);
            way[1] = 0;
            const away = v.length(way);
            if (away < close) break;
            p.in.head.rotation = v.yaw(std.math.atan2(-way[0], -way[2]) - g.rig_yaw);
            p.in.hands[left].stick = .{ 0, std.math.clamp(away, 0.45, 1) };
            try p.frames(1);
        }
        p.in.hands[left].stick = .{ 0, 0 };
        p.in.head.rotation = looked;
        try p.frames(20);
    }
    fn at(p: *const Player, tag: tutorial.Tag) v.Vec3 {
        return p.level().part(p.game(), tag).?.position;
    }
    /// Grips the thing with the ray, swings it to the target, pushes or pulls to the distance, lets go.
    fn carry(p: *Player, grab: v.Vec3, to: v.Vec3) !void {
        const hand = &p.in.hands[right];
        p.aim(right, grab);
        try p.frames(2);
        // the trigger reaches out to what is beyond the arm
        hand.trigger = 1;
        try p.seconds(0.4);
        hand.squeeze = 1;
        try p.frames(2 + chord_frames);
        const held = &(p.game().hands[right].hold orelse return error.NothingGripped);
        const origin = p.game().hands[right].aim_pose.position;
        // the part's middle is off the ray by where it was gripped: correct the aim by what is left over
        var target = to;
        for (0..600) |_| {
            p.aim(right, target);
            const far = v.length(held.offset.position) - v.distance(origin, target);
            hand.stick[1] = if (far > 0.01) -0.5 else if (far < -0.01) 0.5 else 0;
            try p.frames(1);
            const off = v.sub(to, p.game().doc.part(held.part).?.position);
            if (v.length(off) < 0.003) break;
            if (@abs(far) < 0.1) target = v.add(target, v.scale(off, 0.05));
        }
        hand.stick[1] = 0;
        // the next press lets go
        hand.squeeze = 0;
        try p.frames(2);
        hand.squeeze = 1;
        try p.frames(2);
        hand.squeeze = 0;
        hand.trigger = 0;
        try p.frames(2);
    }
    /// Puts the left hand on the stick of the TV's lever, grips it, moves the hand down and lets go.
    fn pull(p: *Player) !void {
        const hand = &p.in.hands[left];
        const stick = v.apply(p.level().propPart(p.game(), .lever).?.pose(), .{ 0, 0, 0.1 });
        hand.grip = .{ .position = p.local(stick) };
        try p.frames(2);
        hand.squeeze = 1;
        try p.frames(2 + chord_frames);
        for (0..15) |i| {
            hand.grip.position = p.local(v.add(stick, .{ 0, -0.01 * @as(f32, @floatFromInt(i)), 0 }));
            try p.frames(1);
        }
        hand.squeeze = 0;
        try p.frames(2);
        hand.grip = .{ .position = rest[left] };
        try p.frames(2);
    }
    /// Pulls the lever for a part, then lets go of it a little off its place on the cart.
    fn fit(p: *Player, tag: tutorial.Tag) !void {
        const g = p.game();
        try p.pull();
        try testing.expectEqual(tag, p.level().waiting);
        if (p.unsteady != null) return p.fitByHand(tag);
        const part = p.level().part(g, tag).?;
        const deck = p.level().part(g, .deck);
        const frame: v.Pose = if (tag == .deck) tutorial.build else deck.?.pose();
        const pose = tutorial.onCart(tag, frame);
        const state = g.sim.states.items[g.doc.index(part.id).?];
        const axled = switch (part.kind) {
            .rod, .pulley, .collar, .small_wheel => true,
            else => false,
        };
        // an axle part is let go 1 cm off and seats itself
        const off: v.Vec3 = if (axled) .{ 0, 0.01, 0 } else .{ 0, 0, 0 };
        g.sim.place(&g.doc, state.assembly, v.compose(.{ .position = v.add(pose.position, off), .rotation = pose.rotation }, v.inverse(state.local)));
        try axle.seat(g, part.id);
        try p.frames(2);
        try testing.expectEqual(null, p.level().waiting);
    }
    fn wobble(p: *Player, size: f32) v.Vec3 {
        const random = p.unsteady.?.random();
        const way: v.Vec3 = .{ random.floatNorm(f32), random.floatNorm(f32), random.floatNorm(f32) };
        return v.scale(v.normalize(way), size);
    }
    fn moveTo(p: *Player, world: v.Pose) !void {
        const hand = &p.in.hands[right];
        const from = hand.grip;
        const to = v.compose(v.inverse(p.game().worldFromStage()), world);
        for (1..31) |i| {
            const t = @as(f32, @floatFromInt(i)) / 30;
            hand.grip.position = v.add(v.scale(from.position, 1 - t), v.scale(to.position, t));
            if (i == 15) hand.grip.rotation = to.rotation;
            hand.aim = hand.grip;
            try p.frames(1);
        }
    }
    /// Takes the part from the pad and lets go of it 1.5 cm and 5 degrees off its place.
    fn fitByHand(p: *Player, tag: tutorial.Tag) !void {
        const g = p.game();
        const tool = ring.held(g);
        try p.take(null);
        const hand = &p.in.hands[right];
        const id = p.level().part(g, tag).?.id;
        try p.moveTo(.{ .position = p.at(tag) });
        hand.squeeze = 1;
        try p.frames(2 + chord_frames);
        hand.squeeze = 0;
        try p.frames(2);
        const held = g.hands[right].hold orelse return error.NothingGripped;
        try testing.expectEqual(id, held.part);
        const place = tutorial.onCart(tag, if (tag == .deck) tutorial.build else p.level().part(g, .deck).?.pose());
        const off: v.Pose = .{ .position = v.add(place.position, p.wobble(0.015)), .rotation = v.mul(v.axisAngle(v.normalize(p.wobble(1)), std.math.degreesToRadians(5.0)), place.rotation) };
        try p.moveTo(v.compose(off, v.inverse(held.offset)));
        hand.squeeze = 1;
        try p.frames(2 + chord_frames);
        hand.squeeze = 0;
        try p.frames(2);
        try testing.expect(g.hands[right].hold == null);
        hand.grip = .{ .position = rest[right] };
        hand.aim = hand.grip;
        try p.frames(2);
        try p.take(tool);
    }
    /// Points the welder at the seam from beside the cart and draws along it.
    fn weldByHand(p: *Player, tag: tutorial.Tag) !void {
        const g = p.game();
        try p.take(.welder);
        const deck = p.level().part(g, .deck).?.pose();
        const part = p.level().part(g, tag).?.*;
        const spot = v.unapply(deck, part.position);
        const extent = v.extents(v.mul(v.conj(deck.rotation), part.rotation), part.half());
        const out: f32 = if (spot[0] > 0.1) 1 else -1;
        const up: f32 = if (spot[1] > 0) 1 else -1;
        const hand = &p.in.hands[right];
        const beads = g.doc.beads.items.len;
        for (0..61) |i| {
            const along = 1.6 * (@as(f32, @floatFromInt(i)) / 60 - 0.5) * extent[2];
            const seam: v.Vec3 = .{ spot[0] + out * extent[0], up * 0.033, spot[2] + along };
            const from = v.add(seam, if (up > 0) .{ out * 0.1, 0.25, 0 } else .{ out * 0.25, -0.12, 0 });
            const target = v.add(v.apply(deck, seam), p.wobble(0.004));
            const world = v.apply(deck, from);
            hand.aim = v.compose(v.inverse(g.worldFromStage()), .{ .position = world, .rotation = v.fromTo(.{ 0, 0, -1 }, v.sub(target, world)) });
            hand.grip = hand.aim;
            if (i > 2) hand.trigger = 1;
            try p.frames(1);
        }
        hand.trigger = 0;
        try p.frames(3);
        hand.grip = .{ .position = rest[right] };
        hand.aim = hand.grip;
        try p.frames(2);
        try testing.expectEqual(beads + 1, g.doc.beads.items.len);
    }
    fn weldOn(p: *Player, tag: tutorial.Tag) !void {
        if (p.unsteady != null) return p.weldByHand(tag);
        const g = p.game();
        const deck = p.level().part(g, .deck).?.*;
        const part = p.level().part(g, tag).?.*;
        try testing.expect(solid.touches(deck, part, 0.006));
        const side = v.rotate(part.rotation, .{ part.size[0] / 2, 0, 0 });
        try welds.lay(&g.doc, g.gpa, deck.id, part.id, welds.onSeam(deck, part, v.sub(part.position, side)), welds.onSeam(deck, part, v.add(part.position, side)));
        try g.sync();
        try p.frames(2);
    }
    /// Points at a part and holds A until the workpiece lock takes it or lets go.
    fn holdA(p: *Player, target: v.Vec3) !void {
        p.aim(right, target);
        p.in.hands[right].primary = true;
        try p.seconds(0.7);
        p.in.hands[right].primary = false;
        try p.frames(2);
    }
    /// A point of the cart, in the frame of the deck.
    fn onDeck(p: *const Player, local_point: v.Vec3) v.Vec3 {
        return v.apply(p.level().part(p.game(), .deck).?.pose(), local_point);
    }
    /// Pulls the lever for a plate and sets it down on the beam, `along` from its middle.
    fn lay(p: *Player, tag: tutorial.Tag, along: f32) !void {
        const g = p.game();
        try p.pull();
        try testing.expectEqual(tag, p.level().waiting);
        const beam = p.level().part(g, .beam).?.*;
        const state = g.sim.states.items[g.doc.index(p.level().ids.get(tag)).?];
        g.sim.place(&g.doc, state.assembly, .{ .position = v.apply(beam.pose(), .{ along, 0.06, 0 }), .rotation = beam.rotation });
        try p.frames(2);
    }
    fn drives(p: *Player) !void {
        try p.take(null);
        try p.walk(v.add(p.at(.seat), .{ 0, 0, 0.8 }), 0.15);
        try p.press(&p.in.hands[right].primary);
        try testing.expect(p.game().seated != null);
        // the cart drops onto its wheels
        try p.seconds(1);
        const start = p.level().part(p.game(), .deck).?.*;
        try testing.expect(start.position[1] < 0.3 and start.position[1] > 0.15);
        const forward = v.rotate(start.rotation, .{ 0, 0, -1 });
        p.in.hands[left].stick = .{ 0, 0.7 };
        try p.seconds(1.5);
        p.in.hands[left].stick = .{ 0, 0 };
        const now = p.level().part(p.game(), .deck).?.*;
        try testing.expect(v.dot(v.sub(now.position, start.position), forward) > 1.5);
        try testing.expect(v.rotate(now.rotation, .{ 0, 1, 0 })[1] > 0.9);
        for (std.enums.values(tutorial.Tag)) |tag| if (tutorial.supply(tag).at != null) {
            const part = p.level().part(p.game(), tag).?;
            errdefer std.debug.print("{t} came off the cart\n", .{tag});
            try testing.expect(v.distance(part.position, tutorial.onCart(tag, now.pose()).position) < 0.05);
        };
    }
    fn buildCart(p: *Player) !void {
        try p.take(null);
        try p.fit(.deck);
        try p.walk(.{ -0.7, 0, -1.2 }, 0.1);
        try p.holdA(p.onDeck(.{ -0.25, 0.025, -0.3 }));
        for (tutorial.steps) |s| {
            if (!std.mem.startsWith(u8, s.name, "Cart: ")) continue;
            if (std.mem.eql(u8, s.name, "Cart: frame")) continue;
            try p.expectStep(s.name);
            if (std.mem.eql(u8, s.name, "Cart: let go")) {
                try p.take(null);
                try p.holdA(p.onDeck(.{ -0.25, 0.025, -0.3 }));
                continue;
            }
            for (s.needs) |tag| if (p.level().part(p.game(), tag) == null) try p.fit(tag);
            for (s.goals) |goal| switch (goal) {
                .fixed => |tags| for (tags) |tag| try p.weldOn(tag),
                .joined => |j| {
                    try p.take(.cable);
                    try p.pick(.{ .joint = j.kind });
                    if (j.kind == .belt) {
                        const engine = p.onDeck(.{ -0.16, 0.1, 0.4 });
                        try p.click(engine);
                        try p.click(p.onDeck(.{ -0.325, 0.045, 0.6 }));
                        try p.click(engine);
                    } else {
                        try p.click(p.at(j.a));
                        try p.click(if (j.b == .deck) p.onDeck(.{ -0.25, 0.025, -0.3 }) else p.at(j.b));
                    }
                },
                else => {},
            };
        }
    }
    fn cardButton(p: *Player, button: tutorial.Button) !void {
        try p.click(p.game().card.point(button));
    }
    fn expectStep(p: *const Player, name: []const u8) !void {
        const now = p.level().current().name;
        if (!std.mem.eql(u8, name, now)) {
            std.debug.print("expected step {s}, at {s}: tool {t}, note \"{s}\"\n", .{ name, now, p.game().tool, p.game().message[0..p.game().message_len] });
            return error.WrongStep;
        }
    }
};

const Saves = struct {
    tmp: testing.TmpDir,
    path: [128]u8 = undefined,
    len: usize = 0,

    fn init() !Saves {
        var s: Saves = .{ .tmp = testing.tmpDir(.{}) };
        s.len = (try std.fmt.bufPrint(&s.path, ".zig-cache/tmp/{s}", .{s.tmp.sub_path})).len;
        return s;
    }
    fn dir(s: *const Saves) []const u8 {
        return s.path[0..s.len];
    }
};

test "the whole tutorial is played through, the cart is built part by part and drives" {
    var saves = try Saves.init();
    defer saves.tmp.cleanup();
    var p = try Player.init(saves.dir());
    defer p.deinit();
    // the first start goes straight to the TV
    try testing.expect(p.session.learning);
    const props = p.game().doc.parts.items.len;

    try p.expectStep("Look around");
    p.in.head.rotation = v.yaw(0.8);
    try p.frames(2);
    p.in.head.rotation = v.identity;

    try p.expectStep("Move");
    p.in.hands[left].stick = .{ 0, 1 };
    try p.seconds(0.5);
    p.in.hands[left].stick = .{ 0, 0 };
    try p.frames(2);

    try p.expectStep("Turn");
    p.in.hands[right].stick = .{ 1, 0 };
    try p.frames(4);
    p.in.hands[right].stick = .{ 0, 0 };
    try p.frames(2);

    try p.expectStep("Walk where you look");
    try p.walk(tutorial.spot, 0.2);

    try p.expectStep("Pull the lever");
    try testing.expectEqual(props, p.game().doc.parts.items.len);
    try p.pull();
    try testing.expectEqual(props + 1, p.game().doc.parts.items.len);
    try p.expectStep("Grab");
    // it waits until it is taken, and a second pull gives no other
    try p.pull();
    try testing.expectEqual(props + 1, p.game().doc.parts.items.len);
    const ground: v.Vec3 = .{ 0.4, 0.1, -1.9 };
    try p.carry(p.at(.block), ground);

    try p.expectStep("Snap");
    try p.pull();
    try p.carry(p.at(.other_block), v.add(p.at(.block), .{ 0.2, 0, 0 }));

    try p.expectStep("Tool ring");
    try p.take(.grinder);

    try p.expectStep("Left ring");
    p.in.hands[left].trigger = 1;
    p.in.hands[left].squeeze = 1;
    try p.seconds(0.5);
    p.in.hands[left].trigger = 0;
    p.in.hands[left].squeeze = 0;
    try p.frames(2);

    try p.expectStep("Cut");
    try p.pull();
    try p.saw(v.add(p.at(.beam), .{ 0.2, 0.05, 0 }));

    try p.expectStep("Drill");
    try p.take(.drill);
    try p.bore(v.add(p.at(.beam), .{ 0, 0.05, 0 }));

    try p.expectStep("Weld");
    try p.lay(.plate, 0.18);
    try p.take(.welder);
    try p.click(v.add(p.at(.plate), .{ 0, 0, 0.05 }));

    try p.expectStep("Bolt");
    try p.lay(.strap, -0.18);
    try p.take(.impact);
    p.aim(right, v.add(p.at(.strap), .{ 0, 0.01, 0 }));
    try p.frames(2);
    p.in.hands[right].trigger = 1;
    try p.seconds(1.5);
    p.in.hands[right].trigger = 0;
    try p.frames(2);

    try p.expectStep("Cart: frame");
    try testing.expectEqual(props, p.game().doc.parts.items.len);
    try p.buildCart();

    try p.expectStep("Drive");
    try p.drives();
    try p.expectStep("Well done");
    try testing.expect(p.session.progress.done);
    p.game().request = .leave;
    try p.frames(2);
    try testing.expect(!p.session.learning);
}

test "the cart is built by unsteady hands and drives" {
    for (0..5) |seed| {
        errdefer std.debug.print("with seed {d}\n", .{seed});
        var p = try Player.init(null);
        defer p.deinit();
        p.unsteady = .init(seed);
        p.session.world.request = .start;
        try p.frames(3);
        while (!std.mem.eql(u8, p.level().current().name, "Cart: frame")) try tutorial.advance(p.game());
        try p.frames(2);
        try p.buildCart();
        try p.expectStep("Drive");
        try p.drives();
    }
}

test "every step can be skipped, and the cart still drives at the end" {
    var p = try Player.init(null);
    defer p.deinit();
    // with nowhere to keep progress the player starts in the yard
    try testing.expect(!p.session.learning);
    p.session.world.request = .start;
    try p.frames(3);
    while (!std.mem.eql(u8, p.level().current().name, "Drive")) {
        const step = p.level().step;
        try p.cardButton(.skip);
        try p.frames(2);
        try testing.expectEqual(step + 1, p.level().step);
    }
    try p.drives();
    try p.expectStep("Well done");
}

test "a pulled lever on the cart drives it" {
    var p = try Player.init(null);
    defer p.deinit();
    p.session.world.request = .start;
    try p.frames(3);
    while (!std.mem.eql(u8, p.level().current().name, "Drive")) try tutorial.advance(p.game());
    try p.frames(2);
    try seat.sit(p.game(), p.level().ids.get(.seat));
    try p.seconds(1);
    const start = p.at(.deck);
    p.level().part(p.game(), .lever).?.state = 0.5;
    try p.seconds(1.5);
    try testing.expect(v.distance(start, p.at(.deck)) > 0.5);
}

test "the tutorial is resumed at its step, and can be left and started again" {
    var saves = try Saves.init();
    defer saves.tmp.cleanup();
    {
        var p = try Player.init(saves.dir());
        defer p.deinit();
        while (!std.mem.eql(u8, p.level().current().name, "Cart: pulley")) {
            try p.cardButton(.skip);
            try p.frames(2);
        }
        try p.cardButton(.leave);
        try testing.expect(!p.session.learning);
        p.game().request = .start;
        try p.frames(2);
        try p.expectStep("Cart: pulley");
    }
    {
        // not left, so the next start is at the TV again
        var p = try Player.init(saves.dir());
        defer p.deinit();
        try testing.expect(p.session.learning);
        try p.expectStep("Cart: pulley");
        try testing.expect(p.level().part(p.game(), .rod_rear) != null);
        try testing.expectEqual(null, p.level().part(p.game(), .pulley));
        try p.cardButton(.restart);
        try p.frames(2);
        try p.expectStep("Look around");
        try testing.expectEqual(null, p.level().part(p.game(), .deck));
        try p.cardButton(.leave);
    }
    var p = try Player.init(saves.dir());
    defer p.deinit();
    try testing.expect(!p.session.learning);
}

test "the lever replaces a lost part and a ruined one, and the TV mends itself" {
    var p = try Player.init(null);
    defer p.deinit();
    p.session.world.request = .start;
    try p.frames(3);
    while (!std.mem.eql(u8, p.level().current().name, "Cart: pulley")) try tutorial.advance(p.game());
    try p.frames(2);
    const g = p.game();
    // a cut rod is ruined, which takes the lesson back to the axles
    const rod = p.level().part(g, .rod_front).?;
    rod.size[1] = 0.4;
    rod.version +%= 1;
    try g.sync();
    try p.pull();
    try testing.expectEqual(.rod_front, p.level().waiting);
    try testing.expectEqual(1.1, p.level().part(g, .rod_front).?.size[1]);
    try p.expectStep("Cart: axles");
    try g.deletePart(p.level().ids.get(.rod_front));
    try g.deletePart(p.level().ids.get(.bearing_rear_left));
    try p.frames(2);
    try p.pull();
    try testing.expectEqual(.bearing_rear_left, p.level().waiting);
    try p.expectStep("Cart: bearings");
    try g.deletePart(p.level().props.get(.tv));
    try p.frames(2);
    try testing.expect(p.level().propPart(g, .tv) != null);
}
