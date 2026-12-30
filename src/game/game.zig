//! The game core: takes an Input, fills a render.Scene. No GPU or OpenXR calls, so tests can play it.
const std = @import("std");
const daylight = @import("../daylight.zig");
const clock_mod = @import("clock.zig");
const phys = @import("../phys.zig");
const Highlight = @import("highlight.zig").Highlight;
const input_mod = @import("../input.zig");
const scene_types = @import("../render/scene.zig");
const v = @import("vec.zig");
const terrain = @import("../terrain.zig");
const catalog = @import("catalog.zig");
const model = @import("model.zig");
const sim_mod = @import("sim.zig");
const belt = @import("belt.zig");
const snap = @import("snap.zig");
const mirror = @import("mirror.zig");
const zoom = @import("zoom.zig");
const marks = @import("marks.zig");
const chord = @import("chord.zig");
const tools = @import("tools.zig");
const menu = @import("menu.zig");
const hud = @import("hud.zig");
const draw = @import("draw.zig");
const systems = @import("systems.zig");
const starter = @import("starter.zig");
const seat = @import("seat.zig");
const drive = @import("drive.zig");
const walk = @import("walk.zig");
const locomotion = @import("locomotion.zig");
const rideview = @import("rideview.zig");
const modes = @import("modes.zig");
const lock = @import("lock.zig");
const figure = @import("body.zig");
const building = @import("building.zig");
const walker = @import("walker.zig");
const claw = @import("claw.zig");
const ring = @import("ring.zig");
const build_ring = @import("build_ring.zig");
const browser = @import("browser.zig");
const blueprint = @import("blueprint.zig");
const solid = @import("solid.zig");
const gizmo = @import("gizmo.zig");
const shop = @import("shop.zig");
const cut = @import("cut.zig");
const trash = @import("trash.zig");
const palette = @import("palette.zig");
const spray = @import("spray.zig");
const picker = @import("picker.zig");
const tutorial = @import("tutorial.zig");
const panels = @import("panels.zig");
const ui = @import("ui.zig");
const sounds = @import("sound.zig");
const noise = @import("noise.zig");
const work = @import("work.zig");
const fx = @import("fx.zig");
const mask = @import("mask.zig");

pub const Input = input_mod.Input;
const Hand = input_mod.Hand;
const left = input_mod.left;
const right = input_mod.right;
pub const right_hand = right;

const ray_length = 25.0;
/// How far a ray takes parts: from an empty hand (the floor at your feet), and with a tool or a trigger held.
pub const arm_reach = 1.2;
/// How far a tool in the hand acts on parts and joints.
pub const tool_reach = 2.0;
pub const far_reach = 5.0;
/// The trigger held this long reaches out; a shorter pull is a click.
const reach_after = 0.2;
const near_reach = 0.07;
/// Parts whose half diagonal is under this get help from the aim, by up to the margin.
const small_part = 0.3;
const assist_margin = 0.05;
const undo_depth = 64;
pub const slots = 3;
pub const autosave_interval: f32 = 180.0;
const autosave_file = "autosave.gor";

const Autosave = struct {
    last_time: f32 = 0,
    last_hash: ?u64 = null,
    thread: ?std.Thread = null,
    busy: std.atomic.Value(bool) = .init(false),

    const Job = struct {
        gpa: std.mem.Allocator,
        io: std.Io,
        dir: []u8,
        bytes: []u8,
        busy: *std.atomic.Value(bool),
    };

    fn writeJob(job: *Job) void {
        defer {
            job.gpa.free(job.bytes);
            job.gpa.free(job.dir);
            job.busy.store(false, .release);
            job.gpa.destroy(job);
        }
        writeAtomic(job.io, job.dir, autosave_file, job.bytes) catch {};
    }

    fn reap(a: *Autosave) void {
        if (a.thread) |t| if (!a.busy.load(.acquire)) {
            t.join();
            a.thread = null;
        };
    }

    fn wait(a: *Autosave) void {
        if (a.thread) |t| {
            t.join();
            a.thread = null;
        }
    }
};

fn writeAtomic(io: std.Io, save_dir: []const u8, file_name: []const u8, bytes: []const u8) !void {
    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, save_dir);
    var dir = try cwd.openDir(io, save_dir, .{});
    defer dir.close(io);
    var tmp_buf: [64]u8 = undefined;
    const tmp = try std.fmt.bufPrint(&tmp_buf, "{s}.tmp", .{file_name});
    try dir.writeFile(io, .{ .sub_path = tmp, .data = bytes });
    try dir.rename(tmp, dir, file_name, io);
}

/// What a hand's ray points at.
pub const Aim = struct {
    what: enum { nothing, part, joint, ground, menu, handle } = .nothing,
    part: u32 = 0,
    joint: u32 = 0,
    point: v.Vec3 = .{ 0, 0, 0 },
    normal: v.Vec3 = .{ 0, 1, 0 },
    distance: f32 = ray_length,
};

/// A panel of the app's own, drawn with the game's.
pub const Overlay = struct {
    pose: v.Pose,
    width: f32,
    height: f32,
    items: []const scene_types.ui.Item,

    pub fn geometry(o: Overlay) ui.Geometry {
        return .{ .pose = o.pose, .width = o.width, .height = o.height };
    }
};

pub const HandState = struct {
    tracked: bool = false,
    grip: v.Pose = .{},
    aim_pose: v.Pose = .{},
    now: Hand = .{},
    before: Hand = .{},
    held_for: f32 = 0,
    trigger_down: bool = false,
    trigger_was: bool = false,
    grip_down: bool = false,
    grip_was: bool = false,
    aim: Aim = .{},
    hold: ?Hold = null,
    turned: bool = false,
    /// The switch or button the hand is on, 0 for none.
    touching: u32 = 0,
    chord: chord.Chord = .{},
    /// The two came together this frame.
    chorded: bool = false,
    mode: modes.Mode = .empty,
    /// The lever a gripping hand pulls.
    lever: ?struct { part: u32, from: f32, state: f32 } = null,

    pub fn triggerPressed(h: HandState) bool {
        return h.trigger_down and !h.trigger_was;
    }
    pub fn gripPressed(h: HandState) bool {
        return h.grip_down and !h.grip_was;
    }
    pub fn primaryPressed(h: HandState) bool {
        return h.now.primary and !h.before.primary;
    }
    pub fn secondaryPressed(h: HandState) bool {
        return h.now.secondary and !h.before.secondary;
    }
    pub fn clicked(h: HandState) bool {
        return h.now.stick_click and !h.before.stick_click;
    }
};

pub const Member = struct { part: u32, relative: v.Pose };

pub const Hold = struct {
    part: u32,
    /// Held by the grip pose, else by the aim ray.
    near: bool,
    /// The held part in the frame of the holding pose.
    offset: v.Pose,
    /// A ray moves a part without turning it; this is its orientation at the start.
    rotation: v.Quat = v.identity,
    /// Extra turn about the vertical, from the stick.
    spin: f32 = 0,
    /// Held while the trigger is down, as for a fresh copy.
    by_trigger: bool = false,
    since: f64 = 0,
    /// Where a building piece started: it slides along the floor from there.
    slide: ?v.Pose = null,
    target: v.Pose,
    snapped: ?u32 = null,
    members: std.ArrayList(Member) = .empty,
};

const TwoHands = struct { since: f64, mid: v.Vec3, span: v.Vec3, pose: v.Pose, rotations: [2]v.Quat };

pub const Options = struct {
    /// Null turns saving off.
    save_dir: ?[]const u8 = null,
    starter: bool = true,
    frozen: bool = false,
};

pub const Game = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    save_dir: ?[]const u8,
    doc: model.Doc = .{},
    sim: sim_mod.Sim,
    hands: [2]HandState = .{ .{}, .{} },
    two: ?TwoHands = null,

    seated: ?seat.Seated = null,
    controls: seat.Controls = .{},
    machine: drive.Machine = .{},
    walkers: walker.Walkers = .{},
    claws: claw.Claws = .{},
    networks: systems.Networks = .{},
    stress: @import("stress.zig").Stress = .{},
    heat: @import("heat.zig").Heat = .{},
    rest: @import("rest.zig").Rest = .{},
    rigid: @import("welds.zig").Rigid = .{},
    /// What the handheld scanner shows.
    scan: @import("scanner.zig").Mode = .stress,
    signals: @import("logic.zig").Signals = .zero,
    /// What the driver's pedals amount to, and the speed of the seat.
    drive_throttle: f32 = 0,
    drive_brake: f32 = 0,
    speed: f32 = 0,
    /// How hard the driver's engines shake the controllers.
    rumble: f32 = 0,
    /// What the controllers should do this frame.
    haptics: [2]input_mod.Haptic = .{ .{}, .{} },
    stage_head: v.Pose = .{ .position = .{ 0, 1.6, 0 } },
    /// What should be heard this frame.
    heard: sounds.Queue = .{},
    noise: noise.State = .{},
    work: work.State = .{},
    fx: fx.State = .{},
    mask: mask.State = .{},

    rig: v.Vec3 = .{ 0, 0, 0 },
    /// Height of what the player stands on.
    feet: f32 = 0,
    rig_yaw: f32 = 0,
    foot: locomotion.State = .{},
    body: figure.Body = .{},
    ride: rideview.State = .{},
    /// Raises a seated player to standing height.
    stand: f32 = 0,
    floor: f32 = 0,
    head: v.Pose = .{ .position = .{ 0, 1.6, 0 } },
    /// Whether the player has been turned to face the workbench.
    placed: bool = false,
    /// A board of the app's own, drawn with the game's.
    overlay: ?Overlay = null,
    /// The player closed it with its X.
    overlay_closed: bool = false,
    /// The menu asked to show or hide it.
    overlay_toggled: bool = false,
    panels: panels.Panels = .{},
    watch: hud.Watch = .{},
    time: f32 = 0,
    /// Seconds the last frame took.
    dt: f32 = 0,
    /// Of the day, 0 to 24; a whole day takes 24 minutes.
    hour: f32 = daylight.morning,
    clock_running: bool = true,
    clock: clock_mod.Clock = .{},
    frozen: bool,

    tool: tools.Tool = .grab,
    highlight: Highlight = .{},
    /// How far an empty hand takes parts with no trigger held.
    arm: f32 = arm_reach,
    tool_arm: f32 = tool_reach,
    state: tools.State = .{},
    ring: ring.Ring = .{},
    build_ring: ring.Ring = .{ .side = .build },
    recent: build_ring.Recent = .{},
    /// When a panel was last pressed, to show it.
    pressed: f32 = -1,
    /// What the right ray is on, to tick when it changes.
    hovered: u32 = 0,
    snapping: snap.Settings = .{},
    modes: modes.State = .{},
    lock: lock.State = .{},
    settings: modes.Settings = .{},
    mirror: mirror.State = .{},
    zoom: zoom.State = .{},
    /// Room for the points that marks offer.
    targets: [4 * marks.max_marks]v.Vec3 = undefined,
    menu: menu.Menu = .{},
    picker: picker.Picker = .{},
    browser: browser.Browser = .{},
    palette: palette.Palette = .{},
    library: blueprint.Library = .{},
    help: bool = true,
    /// Set in the tutorial's own game.
    lesson: ?*tutorial.Level = null,
    /// The screen of its TV.
    card: tutorial.Card = .{},
    request: tutorial.Request = .none,
    /// Sawdust and the puff of the trashcan.
    puffs: shop.Puffs = .{},
    saw: cut.State = .{},

    message: [40]u8 = undefined,
    message_len: usize = 0,
    message_until: f32 = 0,

    undos: std.ArrayList([]u8) = .empty,
    autosave: Autosave = .{},
    skip: std.ArrayList(bool) = .empty,
    bodies: std.ArrayList(phys.Body) = .empty,
    ids: std.ArrayList(u32) = .empty,
    view: draw.View = .{},

    pub fn init(gpa: std.mem.Allocator, io: std.Io, options: Options) !*Game {
        const game = try gpa.create(Game);
        errdefer gpa.destroy(game);
        game.* = .{ .gpa = gpa, .io = io, .save_dir = options.save_dir, .sim = try .init(gpa), .frozen = options.frozen };
        errdefer game.deinit();
        game.noise = .init(game.sim.world);
        try game.view.init(gpa);
        try game.skip.ensureTotalCapacity(gpa, model.max_parts);
        try game.bodies.ensureTotalCapacity(gpa, model.max_parts);
        try game.ids.ensureTotalCapacity(gpa, model.max_parts);
        if (options.save_dir) |dir| game.library.load(gpa, io, dir) catch |err| game.say("Blueprints: {t}", .{err});
        if (options.starter) try game.newWorld();
        game.noteSaved();
        return game;
    }

    pub fn deinit(g: *Game) void {
        g.autosave.wait();
        const gpa = g.gpa;
        for (&g.hands) |*h| if (h.hold) |*held| held.members.deinit(gpa);
        for (g.undos.items) |u| gpa.free(u);
        g.undos.deinit(gpa);
        g.lock.deinit(gpa);
        g.mirror.drop(gpa);
        g.skip.deinit(gpa);
        g.bodies.deinit(gpa);
        g.ids.deinit(gpa);
        g.view.deinit(gpa);
        g.browser.deinit(gpa);
        g.library.deinit(gpa);
        g.machine.deinit(gpa);
        g.noise.deinit();
        g.sim.deinit();
        g.doc.deinit(gpa);
        g.heat.deinit(gpa);
        g.rigid.deinit(gpa);
        if (g.lesson) |l| gpa.destroy(l);
        gpa.destroy(g);
    }

    pub fn say(g: *Game, comptime format: []const u8, arguments: anytype) void {
        const text = std.fmt.bufPrint(&g.message, format, arguments) catch g.message[0..];
        g.message_len = text.len;
        g.message_until = g.time + 2.5;
    }

    pub fn sync(g: *Game) !void {
        try g.sim.sync(&g.doc);
    }

    pub fn newWorld(g: *Game) !void {
        seat.leave(g);
        g.dropAll();
        g.state.cancel();
        g.sim.clear();
        g.doc.clear(g.gpa);
        g.heat.above.clearRetainingCapacity();
        // back to the start, facing the workbench again
        g.feet = 0;
        g.rig = .{ 0, 0, 0 };
        g.rig_yaw = 0;
        g.foot = .{};
        g.body = .{};
        g.ride = .{};
        g.placed = false;
        try starter.build(g);
        try g.sync();
        g.sim.world.optimize();
    }

    pub fn update(g: *Game, in: Input) !void {
        const dt = std.math.clamp(in.dt, 0, 0.1);
        g.time += dt;
        g.dt = dt;
        g.autosaveTick();
        if (g.clock_running) g.hour = @mod(g.hour + dt / 60, 24);
        g.haptics = .{ .{}, .{} };
        g.heard.clear();
        const swapped = if (g.settings.swap_hands) swapSides(in) else in;
        g.readHands(swapped, dt);
        try g.move(swapped, dt);
        tutorial.place(g);
        marks.refresh(g);
        for (&g.hands, 0..) |*h, i| try zoom.aim(g, h, i);
        panels.update(g);
        const aim = g.hands[right].aim;
        g.highlight.update(if (aim.what == .joint) .{ .joint = aim.joint } else if (aim.what == .part and g.tool != .spawn) .{ .part = aim.part } else .none, dt);
        g.tick();
        figure.update(g, dt);
        rideview.place(g);
        g.browser.update(g);
        try g.chords();
        modes.update(g);
        mask.update(g);
        modes.grips(g);
        modes.adjust(g);
        try zoom.gesture(g);
        try g.buttons();
        g.touch();
        if (g.seated != null) seat.read(g);
        cut.update(g, dt);
        tools.update(g) catch |err| try g.refuse(err);
        if (g.seated == null) try g.updateHolds(dt);
        mirror.update(g) catch |err| try g.refuse(err);
        try lock.update(g);
        if (!g.frozen) g.clock.step(g, dt);
        if (!g.frozen) try trash.fallen(g);
        // switches and lamps work in build mode too
        if (g.frozen) {
            systems.power(g);
            g.networks.jet = @splat(false);
        }
        try tutorial.update(g);
        noise.listen(g);
        work.update(g);
        if (g.seated != null) {
            seat.follow(g, dt);
            g.placeHands(swapped);
            figure.update(g, 0);
            if (g.rumble > 0) for (0..2) |hand| g.pulse(hand, g.rumble, 0.02);
        }
        try zoom.end(g);
        if (g.settings.swap_hands) std.mem.swap(@TypeOf(g.haptics[0]), &g.haptics[0], &g.haptics[1]);
    }

    /// Poses, triggers and grips trade sides; sticks and face buttons stay where they are.
    fn swapSides(in: Input) Input {
        var out = in;
        for (&out.hands, 0..) |*h, i| {
            const other = in.hands[1 - i];
            h.tracked = other.tracked;
            h.grip = other.grip;
            h.aim = other.aim;
            h.trigger = other.trigger;
            h.squeeze = other.squeeze;
        }
        return out;
    }

    /// The strongest wish of the frame wins.
    pub fn pulse(g: *Game, hand: usize, amplitude: f32, seconds: f32) void {
        if (amplitude > g.haptics[hand].amplitude) g.haptics[hand] = .{ .amplitude = amplitude, .seconds = seconds };
    }

    pub fn sound(g: *Game, event: sounds.Event) void {
        g.heard.add(event);
    }

    pub fn scene(g: *Game) !scene_types.Scene {
        var out = draw.scene(g);
        out.hour = g.hour;
        out.exposure *= locomotion.brightness(g);
        return out;
    }

    pub fn worldFromStage(g: *const Game) v.Pose {
        if (g.seated) |s| return s.frame;
        return .{ .position = .{ g.rig[0], g.rig[1] + g.feet + g.stand + g.floor, g.rig[2] }, .rotation = v.yaw(g.rig_yaw) };
    }

    fn readHands(g: *Game, in: Input, dt: f32) void {
        for (&g.hands, in.hands, 0..) |*h, now, i| {
            h.before = h.now;
            h.now = now;
            h.trigger_was = h.trigger_down;
            h.grip_was = h.grip_down;
            const trigger = now.tracked and now.trigger > @as(f32, if (h.before.trigger > 0.35 and h.chord.state != .idle) 0.35 else 0.6);
            const grip = now.tracked and now.squeeze > @as(f32, if (h.before.squeeze > 0.35 and h.chord.state != .idle) 0.35 else 0.6);
            // in a seat the triggers and grips belong to the machine
            if (g.seated != null) h.chord = .{};
            const immediate = h.hold != null or (i == right and h.aim.what == .menu);
            const out: chord.Output = if (g.seated != null) .{ .trigger = trigger, .grip = grip } else h.chord.updateWith(trigger, grip, dt, immediate);
            h.trigger_down = out.trigger;
            h.grip_down = out.grip;
            h.chorded = out.began;
            h.tracked = now.tracked;
            h.held_for = if (h.trigger_down) h.held_for + dt else 0;
        }
    }

    /// Each hand's ring, while its chord is held.
    fn chords(g: *Game) !void {
        const free = !modes.running(g);
        try g.build_ring.update(g, g.hands[left].chorded and free);
        try g.ring.update(g, g.hands[right].chorded and free);
    }

    /// A tick each time the right ray comes onto another button.
    fn tick(g: *Game) void {
        const on = g.hands[right].aim.what == .menu;
        const rect: ?ui.Rect = if (!on) null else if (gizmo.hovered(g)) |r| r else if (g.picker.hover) |i| .{ .x = 0, .y = @floatFromInt(i + 1), .w = 1, .h = 1 } else if (g.card.hovered(g)) |r| r else if (g.palette.hovered(g)) |b| b.rect else if (g.menu.hovered(g)) |b| b.rect else if (g.browser.hovered(g)) |b| b.rect else null;
        const key: u32 = if (rect) |r| @as(u32, @intFromFloat(r.x)) *% 4099 +% @as(u32, @intFromFloat(r.y)) + 1 else 0;
        if (key != 0 and key != g.hovered) g.pulse(right, 0.15, 0.008);
        g.hovered = key;
    }

    /// Puts the head at the origin, looking down -Z.
    fn face(g: *Game, head: v.Pose) void {
        const forward = v.rotate(head.rotation, .{ 0, 0, -1 });
        g.rig_yaw = std.math.atan2(forward[0], -forward[2]);
        const around = v.rotate(v.yaw(g.rig_yaw), head.position);
        g.rig = .{ -around[0], 0, -around[2] };
        g.placed = true;
    }

    fn move(g: *Game, in: Input, dt: f32) !void {
        g.floor = if (in.stage) 0 else 1.6;
        if (!g.placed and (in.hands[left].tracked or in.hands[right].tracked)) {
            g.face(in.head);
            g.modes.front = locomotion.headAngle(in.head.rotation);
        }
        g.stage_head = in.head;
        if (g.seated != null) return g.sitting(in);
        locomotion.update(g, in.head, dt);
        locomotion.fade(g, in.head, dt);
        for (&g.hands, 0..) |*h, i| g.adjustHeld(h, i, dt);
        if (g.hands[left].secondaryPressed() or g.hands[right].clicked()) locomotion.faceLook(g, in.head);
        if (g.hands[left].clicked()) g.teleport(in);

        g.placeHands(in);
    }

    /// With its trigger down, the right stick turns what a hand holds, and pushes or pulls what is out of reach.
    fn adjustHeld(g: *Game, h: *HandState, index: usize, dt: f32) void {
        const x, const y = g.hands[right].now.stick;
        if (@abs(x) < 0.35) h.turned = false;
        const held = &(h.hold orelse return);
        if (modes.rotating(g) != index) {
            // a stick still over from turning must not turn the part next
            if (@abs(x) >= 0.35) h.turned = true;
            return;
        }
        if (!h.turned and @abs(x) > 0.7 and @abs(x) > @abs(y)) {
            h.turned = true;
            held.spin -= std.math.sign(x) * @max(g.snapping.angle, std.math.degreesToRadians(15.0));
        }
        if (@abs(y) > 0.2 and @abs(y) > @abs(x) and !held.near) {
            const distance = v.length(held.offset.position);
            // a light push creeps, a full one travels
            const wanted = std.math.clamp(distance * @exp(y * @abs(y) * dt * 2), 0.2, ray_length);
            if (distance > 1e-3) held.offset.position = v.scale(held.offset.position, wanted / distance);
        }
    }

    /// Jumps to the flat spot the right hand points at.
    fn teleport(g: *Game, in: Input) void {
        const aim = g.hands[right].aim;
        if ((aim.what != .ground and aim.what != .part) or aim.normal[1] < 0.7) return g.say("Point at a floor", .{});
        const around = v.rotate(v.yaw(g.rig_yaw), in.head.position);
        g.rig = .{ aim.point[0] - around[0], 0, aim.point[2] - around[2] };
        g.feet = aim.point[1];
        g.foot.speed = 0;
    }

    /// The sticks belong to the machine.
    fn sitting(g: *Game, in: Input) void {
        if (g.hands[left].clicked()) rideview.toggle(g);
        locomotion.turning(g, in.head, g.dt);
        if (g.hands[left].secondaryPressed() or g.hands[right].clicked()) locomotion.faceLook(g, in.head);
        locomotion.fade(g, in.head, g.dt);
        seat.follow(g, 0);
        g.placeHands(in);
    }

    fn placeHands(g: *Game, in: Input) void {
        const stage = g.worldFromStage();
        g.head = v.compose(stage, in.head);
        for (&g.hands, in.hands) |*hand, now| {
            hand.grip = v.compose(stage, now.grip);
            hand.aim_pose = v.compose(stage, now.aim);
        }
    }

    pub fn aimWorld(g: *Game, h: *HandState, index: usize) void {
        h.aim = .{};
        if (!h.tracked or h.hold != null) return;
        const origin = h.aim_pose.position;
        const direction = v.rotate(h.aim_pose.rotation, .{ 0, 0, -1 });
        // a ring takes its hand whole
        if (if (index == right) g.ring.open else g.build_ring.open) return;
        // a panel takes the ray, unless it is in the world behind something
        if (g.panelAim(index, origin, direction)) |distance| {
            h.aim = .{ .what = .menu, .distance = distance, .point = v.add(origin, v.scale(direction, distance)) };
            return;
        }
        // a hand on a panel is the panel's, whatever its ray is on
        if (panels.has(g, index)) {
            h.aim = .{ .what = .menu, .distance = 0, .point = origin };
            return;
        }
        if (g.sim.world.raycast(origin, v.scale(direction, ray_length), .world)) |hit| {
            h.aim = .{ .what = .ground, .point = hit.point, .normal = hit.normal, .distance = hit.distance };
            if (g.sim.partOfHit(hit)) |i| {
                h.aim.what = .part;
                h.aim.part = g.doc.parts.items[i].id;
            }
        }
        g.assist(h, origin, direction);
        marks.snapAim(g, &h.aim);
        const reach = g.reachOf(index);
        // out of reach, a part is only a surface to point at
        if (h.aim.what == .part and h.aim.distance > reach) h.aim.what = .ground;
        // shape handles win over what is behind them
        if (index == right and gizmo.aimHandle(g, h, origin, direction)) return;
        // joint gizmos show through the parts they join, for the tools that act on them
        if (g.tool != .delete and g.tool != .tune and g.tool != .grab and g.tool != .bind and g.tool != .shape) return;
        var best: f32 = 0.05;
        for (g.doc.joints.items) |j| {
            if (@import("axle.zig").derived(j)) continue;
            if (!draw.jointsShown(g) and !model.jointInfo(j.kind).two_points) continue;
            const points = sim_mod.Sim.anchors(&g.doc, j);
            var middle = if (model.jointInfo(j.kind).two_points) v.scale(v.add(points[0], points[1]), 0.5) else points[0];
            if (model.jointInfo(j.kind).link) middle = draw.path(g, j).at(0.5);
            if (j.kind == .belt) middle = belt.middle(&g.doc, j) orelse continue;
            const along = v.dot(v.sub(middle, origin), direction);
            if (along < 0 or along > @min(h.aim.distance + 0.4, reach)) continue;
            const off = v.distance(middle, v.add(origin, v.scale(direction, along)));
            if (off < best) {
                best = off;
                h.aim = .{ .what = .joint, .joint = j.id, .point = middle, .distance = along };
            }
        }
    }

    /// Whether the hand holds no tool.
    pub fn emptyHanded(g: *const Game, index: usize) bool {
        return index == left or g.tool == .grab;
    }

    pub fn reachOf(g: *const Game, index: usize) f32 {
        if (!g.emptyHanded(index)) return g.tool_arm;
        return if (g.hands[index].held_for < reach_after) g.arm else far_reach;
    }

    /// Distance to the nearest panel on the ray. Only the right hand's leaves that panel hovered.
    fn panelAim(g: *Game, index: usize, origin: v.Vec3, direction: v.Vec3) ?f32 {
        // the list of modes is drawn over the other panels
        const list = g.picker.ray(origin, direction);
        var hits = [_]?f32{
            g.palette.ray(g, origin, direction),
            g.menu.ray(origin, direction),
            g.browser.ray(g, origin, direction),
            gizmo.ray(g, origin, direction),
            tutorial.ray(g, origin, direction),
            hud.ray(g, origin, direction),
            if (panels.geometry(g, .settings)) |s| distanceTo(s, origin, direction) else null,
            panels.crossRay(g, origin, direction),
        };
        const ids = [_]?panels.Id{ .palette, .menu, .browser, .shape, null, .status, .settings, null };
        const world = g.sim.world.raycast(origin, v.scale(direction, ray_length), .world);
        if (world) |blocker| for (&hits, ids) |*hit, id| {
            if (hit.* != null and id != null and panels.placed(g, id.?) and hit.*.? > blocker.distance) hit.* = null;
        };
        var winner: ?usize = null;
        var nearest = list;
        if (list == null) for (hits, 0..) |hit, i| {
            const distance = hit orelse continue;
            if (nearest != null and distance >= nearest.?) continue;
            nearest = distance;
            winner = i;
        };
        const mine = index == right;
        if (!mine) g.picker.hover = null;
        if (!mine or winner != 0) g.palette.hover = null;
        if (!mine or winner != 1) g.menu.hover = null;
        if (!mine or winner != 2) g.browser.hover = null;
        if (!mine or winner != 3) g.state.gizmo.hover = null;
        if (!mine or winner != 4) g.card.hover = null;
        if (!mine or winner != 5) g.watch.hover = null;
        return nearest;
    }

    fn distanceTo(panel: ui.Geometry, origin: v.Vec3, direction: v.Vec3) ?f32 {
        return (panel.hit(origin, direction) orelse return null).distance;
    }

    /// A ray that just misses a small part, and hits no other, takes it.
    fn assist(g: *const Game, h: *HandState, origin: v.Vec3, direction: v.Vec3) void {
        if (h.aim.what == .part or g.tool == .spawn or g.tool == .build) return;
        var nearest = h.aim.distance + assist_margin;
        const small_sq = small_part * small_part;
        for (g.doc.parts.items) |p| {
            const half = p.half();
            const half_sq = v.dot(half, half);
            if (half_sq > small_sq) continue;
            const to_p = v.sub(p.position, origin);
            const along = v.dot(to_p, direction);
            if (along < -small_part or along > nearest + small_part) continue;
            const margin = std.math.clamp(0.02 * along, 0.01, assist_margin);
            const bound = small_part + margin;
            const perp_sq = v.dot(to_p, to_p) - along * along;
            if (perp_sq > bound * bound) continue;
            var wide = half;
            for (&wide) |*w| w.* += margin;
            const t = v.rayBox(p.pose(), wide, origin, direction) orelse continue;
            if (t >= nearest) continue;
            nearest = t;
            // the nearest point of its surface, and that face's normal
            var at = v.unapply(p.pose(), v.add(origin, v.scale(direction, @max(t, along))));
            var axis: usize = 0;
            for (1..3) |i| {
                if (@abs(at[i]) - half[i] > @abs(at[axis]) - half[axis]) axis = i;
            }
            for (&at, half) |*c, limit| c.* = std.math.clamp(c.*, -limit, limit);
            const side: f32 = if (at[axis] < 0) -1 else 1;
            at[axis] = side * half[axis];
            var out: v.Vec3 = .{ 0, 0, 0 };
            out[axis] = side;
            const point = v.apply(p.pose(), at);
            h.aim = .{ .what = .part, .part = p.id, .point = point, .normal = v.rotate(p.rotation, out), .distance = v.distance(origin, point) };
        }
    }

    fn buttons(g: *Game) !void {
        const l = &g.hands[left];
        const r = &g.hands[right];
        const busy = modes.running(g);
        if (l.primaryPressed() and !busy) {
            if (g.browser.open) g.browser.open = false else g.menu.toggle();
        }
        modes.buttonA(g);
        if (g.modes.lock) try lock.button(g);
        if (g.seated == null and r.secondaryPressed()) {
            if (g.state.busy()) {
                g.state.cancel();
                g.say("Cancelled", .{});
            } else if (!busy) try g.undo();
        }
        g.menu.place(g);
        g.palette.place(g);
    }

    pub fn setFrozen(g: *Game, frozen: bool) void {
        if (frozen) seat.leave(g);
        g.dropAll();
        g.frozen = frozen;
        g.clock = .{};
        g.sim.loose = !frozen;
        g.sync() catch {};
        for (g.sim.assemblies.items) |a| {
            if (a.anchored) continue;
            g.sim.world.setVelocity(a.body, .{});
            g.sim.world.wake(a.body);
        }
        // gears may have been moved into or out of mesh
        if (!frozen) g.sim.couple(&g.doc) catch {};
        g.say("{s}", .{if (frozen) "BUILD: physics frozen" else "RUN: physics on"});
    }

    /// An edit that does not fit is taken back whole.
    fn refuse(g: *Game, err: anyerror) !void {
        if (err != error.TooManyParts) return err;
        if (g.undos.pop()) |snapshot| {
            defer g.gpa.free(snapshot);
            try g.restore(snapshot);
        }
        g.say("World is full", .{});
    }

    /// Call before an edit of the world, which is all that undo needs to cover it.
    pub fn remember(g: *Game) !void {
        const snapshot = try g.doc.serialize(g.gpa);
        errdefer g.gpa.free(snapshot);
        try mirror.note(g, snapshot);
        if (g.undos.items.len == undo_depth) g.gpa.free(g.undos.orderedRemove(0));
        try g.undos.append(g.gpa, snapshot);
    }

    pub fn undo(g: *Game) !void {
        // a grab that moved nothing leaves a step that would change nothing
        const now = try g.doc.serialize(g.gpa);
        defer g.gpa.free(now);
        while (g.undos.pop()) |snapshot| {
            defer g.gpa.free(snapshot);
            if (std.mem.eql(u8, snapshot, now)) continue;
            try g.restore(snapshot);
            return g.say("Undone", .{});
        }
        g.say("Nothing to undo", .{});
    }

    fn restore(g: *Game, snapshot: []const u8) !void {
        seat.leave(g);
        g.dropAll();
        g.state.cancel();
        g.mirror.drop(g.gpa);
        g.snapping.marks = &.{};
        g.sim.clear();
        try g.doc.deserialize(g.gpa, snapshot);
        try g.sync();
    }

    pub fn save(g: *Game, slot: u32) !void {
        const dir = g.save_dir orelse return error.NoSaveDirectory;
        var name_buf: [32]u8 = undefined;
        const name = try std.fmt.bufPrint(&name_buf, "slot{d}.gor", .{slot});
        const bytes = try g.doc.serialize(g.gpa);
        defer g.gpa.free(bytes);
        try writeAtomic(g.io, dir, name, bytes);
        g.say("Saved to slot {d}", .{slot});
    }

    fn loadFile(g: *Game, file_name: []const u8) !enum { ok, empty, damaged } {
        const dir = g.save_dir orelse return error.NoSaveDirectory;
        var buffer: [1024]u8 = undefined;
        const path = try std.fmt.bufPrint(&buffer, "{s}/{s}", .{ dir, file_name });
        const bytes = std.Io.Dir.cwd().readFileAlloc(g.io, path, g.gpa, .limited(8 << 20)) catch return .empty;
        defer g.gpa.free(bytes);
        try g.remember();
        g.restore(bytes) catch |err| {
            if (err != error.BadSave) return err;
            try g.sync();
            return .damaged;
        };
        g.heat.above.clearRetainingCapacity();
        try g.unbury();
        g.sim.world.optimize();
        return .ok;
    }

    pub fn load(g: *Game, slot: u32) !void {
        var name_buf: [32]u8 = undefined;
        const name = try std.fmt.bufPrint(&name_buf, "slot{d}.gor", .{slot});
        switch (try g.loadFile(name)) {
            .ok => g.say("Loaded slot {d}", .{slot}),
            .empty => g.say("Slot {d} is empty", .{slot}),
            .damaged => g.say("Slot {d} is damaged", .{slot}),
        }
    }

    pub fn loadAutosave(g: *Game) !void {
        switch (try g.loadFile(autosave_file)) {
            .ok => g.say("Loaded autosave", .{}),
            .empty => g.say("No autosave yet", .{}),
            .damaged => g.say("Autosave is damaged", .{}),
        }
    }

    /// Remembers the current world hash so an untouched world does not overwrite the autosave on exit.
    fn noteSaved(g: *Game) void {
        if (g.save_dir == null or g.lesson != null) return;
        const bytes = g.doc.serialize(g.gpa) catch return;
        defer g.gpa.free(bytes);
        g.autosave.last_hash = std.hash.Wyhash.hash(0, bytes);
        g.autosave.last_time = g.time;
    }

    /// Periodically writes the player's own world off the frame loop if it has changed.
    fn autosaveTick(g: *Game) void {
        if (g.save_dir == null or g.lesson != null) return;
        g.autosave.reap();
        if (g.autosave.thread != null or g.time - g.autosave.last_time < autosave_interval) return;
        g.autosave.last_time = g.time;
        const bytes = g.doc.serialize(g.gpa) catch return;
        const hash = std.hash.Wyhash.hash(0, bytes);
        if (g.autosave.last_hash == hash) {
            g.gpa.free(bytes);
            return;
        }
        const dir_copy = g.gpa.dupe(u8, g.save_dir.?) catch {
            g.gpa.free(bytes);
            return;
        };
        const job = g.gpa.create(Autosave.Job) catch {
            g.gpa.free(dir_copy);
            g.gpa.free(bytes);
            return;
        };
        job.* = .{ .gpa = g.gpa, .io = g.io, .dir = dir_copy, .bytes = bytes, .busy = &g.autosave.busy };
        g.autosave.busy.store(true, .release);
        g.autosave.thread = std.Thread.spawn(.{}, Autosave.writeJob, .{job}) catch {
            g.autosave.busy.store(false, .release);
            g.gpa.destroy(job);
            g.gpa.free(dir_copy);
            g.gpa.free(bytes);
            return;
        };
        g.autosave.last_hash = hash;
    }

    /// Writes the player's own world synchronously on normal exit if it changed since the last autosave.
    pub fn autosaveNow(g: *Game) void {
        const dir = g.save_dir orelse return;
        if (g.lesson != null) return;
        g.autosave.wait();
        if (!g.frozen) g.sim.readBack(&g.doc, 1);
        const bytes = g.doc.serialize(g.gpa) catch return;
        defer g.gpa.free(bytes);
        const hash = std.hash.Wyhash.hash(0, bytes);
        if (g.autosave.last_hash == hash) return;
        writeAtomic(g.io, dir, autosave_file, bytes) catch return;
        g.autosave.last_hash = hash;
    }

    /// Saves from the flat yard may hold loose things where a hill now is: they are set on top of it.
    fn unbury(g: *Game) !void {
        for (g.doc.parts.items) |first| {
            if (g.sim.anchoredPart(&g.doc, first.id)) continue;
            try g.group(first.id);
            g.bodies.clearRetainingCapacity();
            for (g.ids.items) |member| g.bodies.appendAssumeCapacity(g.sim.bodyOf(&g.doc, member));
            var depth: f32 = 0;
            for (g.doc.parts.items) |p| {
                if (std.mem.indexOfScalar(phys.Body, g.bodies.items, g.sim.bodyOf(&g.doc, p.id)) == null) continue;
                const low = p.position[1] - v.extents(p.rotation, p.half())[1];
                depth = @max(depth, terrain.height(p.position[0], p.position[2]) - low);
            }
            // resting contact and a wheel in a rut are left alone
            if (depth < 0.15) continue;
            for (g.ids.items) |member| {
                const assembly = g.sim.states.items[g.doc.index(member).?].assembly;
                var pose = g.sim.world.pose(g.sim.assemblies.items[assembly].body);
                pose.position[1] += depth + 0.05;
                g.sim.place(&g.doc, assembly, pose);
            }
            try g.sim.remakeJoints(&g.doc, g.bodies.items);
        }
    }

    pub fn deletePart(g: *Game, id: u32) !void {
        try g.remember();
        g.dropAll();
        // a copy: deleting reorders the list
        const part = (g.doc.part(id) orelse return).*;
        const name = catalog.info(part.kind).name;
        const opening = building.isOpening(part);
        if (catalog.info(part.kind).anchored or part.kind == .door and opening) {
            try building.remove(g, part);
            try g.sync();
            g.wakeAll();
            return g.say("{s}", .{if (opening) "Opening closed" else name});
        }
        g.sound(.{ .kind = .remove, .surface = .of(part.material), .position = part.position });
        g.doc.removePart(g.gpa, id);
        try g.sync();
        g.wakeAll();
        g.say("Deleted {s}", .{name});
    }

    pub fn deleteJoint(g: *Game, id: u32) !void {
        try g.remember();
        const joint = g.doc.joint(id) orelse return;
        const name = model.jointInfo(joint.kind).name;
        g.sound(.{ .kind = .remove, .position = g.hands[1].aim.point });
        belt.remove(&g.doc, id);
        try g.sync();
        g.wakeAll();
        g.say("Deleted {s}", .{name});
    }

    /// Out of sight below the floor, far off, or high overhead.
    fn lost(g: *const Game, at: v.Vec3) bool {
        return at[1] < terrain.height(at[0], at[2]) - 0.5 or at[1] > g.feet + 4 or std.math.hypot(at[0] - g.head.position[0], at[2] - g.head.position[2]) > 15;
    }

    /// Sets loose things that are out of reach down in front of the player, joined parts together.
    pub fn bringBack(g: *Game) !void {
        try g.remember();
        seat.leave(g);
        g.dropAll();
        var forward = v.rotate(g.head.rotation, .{ 0, 0, -1 });
        forward[1] = 0;
        forward = v.normalize(forward);
        const side: v.Vec3 = .{ -forward[2], 0, forward[0] };
        const start = v.add(.{ g.head.position[0], g.feet, g.head.position[2] }, v.scale(forward, 1.6));
        var found: u32 = 0;
        for (0..g.doc.parts.items.len) |i| {
            const p = g.doc.parts.items[i];
            if (g.sim.assemblyOf(@intCast(i)).anchored or !g.lost(p.position)) continue;
            try g.group(p.id);
            // a group with a part still at hand stays where it is
            const near = for (g.doc.parts.items) |other| {
                const body = g.sim.bodyOf(&g.doc, other.id);
                const inside = for (g.ids.items) |member| {
                    if (g.sim.bodyOf(&g.doc, member) == body) break true;
                } else false;
                if (inside and !g.lost(other.position)) break true;
            } else false;
            if (near) continue;
            var bottom: f32 = std.math.inf(f32);
            var reach: f32 = 0.3;
            g.bodies.clearRetainingCapacity();
            for (g.ids.items) |member| g.bodies.appendAssumeCapacity(g.sim.bodyOf(&g.doc, member));
            for (g.doc.parts.items) |other| {
                if (std.mem.indexOfScalar(phys.Body, g.bodies.items, g.sim.bodyOf(&g.doc, other.id)) == null) continue;
                bottom = @min(bottom, other.position[1] - v.extents(other.rotation, other.half())[1]);
                reach = @max(reach, v.distance(other.position, p.position));
            }
            // rows across the view, each further out
            const column: f32 = @floatFromInt(found % 4);
            const row: f32 = @floatFromInt(found / 4);
            var to = v.add(start, v.add(v.scale(side, (column - 1.5) * 0.7), v.scale(forward, row * 0.8 + reach - 0.3)));
            to[1] = walk.floorAt(g, to[0], to[2], g.feet + walk.step_up) + 0.3 + p.position[1] - bottom;
            const shift = v.sub(to, p.position);
            for (g.ids.items) |member| {
                const index = g.doc.index(member).?;
                const assembly = g.sim.states.items[index].assembly;
                var pose = g.sim.world.pose(g.sim.assemblies.items[assembly].body);
                pose.position = v.add(pose.position, shift);
                g.sim.place(&g.doc, assembly, pose);
            }
            try g.sim.remakeJoints(&g.doc, g.bodies.items);
            found += 1;
        }
        if (found == 0) {
            g.gpa.free(g.undos.pop().?);
            return g.say("Nothing is out of reach", .{});
        }
        g.wakeAll();
        g.say("Brought back {d}", .{found});
    }

    pub fn wakeAll(g: *Game) void {
        for (g.sim.assemblies.items) |a| if (!a.anchored) g.sim.world.wake(a.body);
    }

    /// The parts that move together with `id`: its assembly and all that joints connect to it, without
    /// going through the world or anchored things. Fills `ids` with one part id per assembly.
    pub fn group(g: *Game, id: u32) !void {
        g.ids.clearRetainingCapacity();
        const first = g.doc.index(id) orelse return;
        try g.ids.append(g.gpa, id);
        var at: usize = 0;
        while (at < g.ids.items.len) : (at += 1) {
            const body = g.sim.bodyOf(&g.doc, g.ids.items[at]);
            for (g.doc.joints.items) |j| {
                if (j.a == 0 or model.jointInfo(j.kind).link) continue;
                const a = g.sim.bodyOf(&g.doc, j.a);
                const b = g.sim.bodyOf(&g.doc, j.b);
                const other = if (a == body) j.b else if (b == body) j.a else continue;
                // a rod or hub that nothing holds comes off by itself
                if (at == 0 and b == body and @import("axle.zig").slides(j)) continue;
                if (g.sim.anchoredPart(&g.doc, other) or g.sim.assemblyOf(first).anchored) continue;
                const other_body = g.sim.bodyOf(&g.doc, other);
                for (g.ids.items) |seen| {
                    if (g.sim.bodyOf(&g.doc, seen) == other_body) break;
                } else try g.ids.append(g.gpa, other);
            }
        }
    }

    /// Starts holding the part by the grip pose or the aim ray.
    pub fn hold(g: *Game, h: *HandState, id: u32, near: bool, by_trigger: bool) !void {
        var part = (g.doc.part(id) orelse return).*;
        if (!g.frozen and g.sim.anchoredPart(&g.doc, id)) return g.say("Anchored: Build in the X menu moves it", .{});
        // in build mode a grip takes one wall, floor or roof, or picks a window or door out of its wall
        const built = g.frozen and (catalog.info(part.kind).anchored and part.pinned or part.kind == .door and part.state != 0);
        const single = built and !g.state.whole;
        if (single and (part.kind == .window or part.kind == .door) and part.state != 0) {
            const piece = building.pieceOf(g, part);
            if (try building.closeOpening(g, part)) {
                try g.sync();
                g.state.piece = piece;
                tools.select(g, .build);
                return g.say("Click a wall to put it back", .{});
            }
        }
        if (single) {
            try building.detach(g, part);
            try g.sync();
            part = g.doc.part(id).?.*;
        }
        const holder = if (near) h.grip else h.aim_pose;
        var made: Hold = .{
            .part = id,
            .near = near,
            .offset = v.compose(v.inverse(holder), part.pose()),
            .by_trigger = by_trigger,
            .target = part.pose(),
            .rotation = part.rotation,
            .slide = if (built) part.pose() else null,
        };
        if (single) building.members(g, part, &g.ids) else try g.group(id);
        // doors go with the walls they hang on
        const count = g.ids.items.len;
        if (built) for (g.doc.joints.items) |j| {
            const other = g.doc.part(j.b) orelse continue;
            if (other.kind != .door or std.mem.indexOfScalar(u32, g.ids.items, j.b) != null) continue;
            for (g.ids.items[0..count]) |member| {
                if (g.sim.bodyOf(&g.doc, member) != g.sim.bodyOf(&g.doc, j.a)) continue;
                g.ids.appendAssumeCapacity(j.b);
                break;
            }
        };
        for (g.ids.items) |member| {
            const other = g.doc.part(member).?.*;
            try made.members.append(g.gpa, .{ .part = member, .relative = v.compose(v.inverse(part.pose()), other.pose()) });
        }
        h.hold = made;
    }

    pub fn dropAll(g: *Game) void {
        for (&g.hands) |*h| {
            if (h.hold) |*held| {
                const body = g.sim.bodyOf(&g.doc, held.part);
                if (body != .world) g.sim.world.release(body);
                held.members.deinit(g.gpa);
            }
            h.hold = null;
        }
        g.two = null;
    }

    fn holds(g: *Game, hand_index: usize, id: u32) bool {
        const held = g.hands[hand_index].hold orelse return false;
        for (held.members.items) |m| if (g.sim.bodyOf(&g.doc, m.part) == g.sim.bodyOf(&g.doc, id)) return true;
        return false;
    }

    /// The part within the hand's reach.
    pub fn touched(g: *const Game, h: HandState) ?u32 {
        var best: f32 = near_reach;
        var found: ?u32 = null;
        for (g.doc.parts.items) |p| {
            const d = v.boxDistance(p.pose(), p.half(), h.grip.position);
            // the smaller part wins where they overlap
            const score = d + 0.001 * v.length(p.size);
            if (d < near_reach and score < best) {
                best = score;
                found = p.id;
            }
        }
        return found;
    }

    /// Flips a switch or a valve, or presses a button.
    pub fn flip(g: *Game, id: u32) bool {
        const p = g.doc.part(id) orelse return false;
        const on = p.state < 0.5;
        const text = switch (p.kind) {
            .switch_box => if (on) "Switch on" else "Switch off",
            .valve => if (on) "Valve open" else "Valve shut",
            .button => "Button pressed",
            else => return @import("logic.zig").flip(g, id),
        };
        p.state = @floatFromInt(@intFromBool(on));
        g.wakeAll();
        g.sound(.{ .kind = .click, .position = p.position });
        g.say("{s}", .{text});
        return true;
    }

    /// Hands press buttons and flip switches by touching them.
    fn touch(g: *Game) void {
        for (&g.hands, 0..) |*h, i| {
            var found: u32 = 0;
            if (h.tracked and h.hold == null) for (g.doc.parts.items) |p| {
                switch (p.kind) {
                    .switch_box, .button, .lever, .sensor, .timer, .relay, .port => {},
                    else => continue,
                }
                if (v.boxDistance(p.pose(), p.half(), h.grip.position) < 0.035) found = p.id;
                // a lever is also taken by its stick
                if (p.kind == .lever and v.distance(h.grip.position, v.apply(p.pose(), .{ 0, 0, p.size[2] / 2 + 0.07 })) < 0.07) found = p.id;
            };
            const lever = if (g.doc.part(found)) |p| p.kind == .lever else false;
            if (found != 0 and found != h.touching and !lever and g.flip(found)) g.pulse(i, 0.6, 0.03);
            h.touching = found;
        }
    }

    fn startGrips(g: *Game) !void {
        for (&g.hands, 0..) |*h, i| {
            if (!h.gripPressed() or h.hold != null) continue;
            const near = g.touched(h.*);
            const other = 1 - i;
            const aimed: ?u32 = switch (h.aim.what) {
                .part => h.aim.part,
                .joint => if (g.doc.joint(h.aim.joint)) |j| j.b else null,
                else => null,
            };
            const id = near orelse aimed orelse continue;
            if (g.holds(other, id)) {
                const first = g.hands[other].hold.?;
                g.two = .{
                    .since = g.time,
                    .mid = v.scale(v.add(g.hands[0].grip.position, g.hands[1].grip.position), 0.5),
                    .span = v.sub(g.hands[1].grip.position, g.hands[0].grip.position),
                    .pose = first.target,
                    .rotations = .{ g.hands[0].grip.rotation, g.hands[1].grip.rotation },
                };
                continue;
            }
            try g.remember();
            try g.hold(h, id, near != null, false);
            if (h.hold != null) g.pulse(i, 0.4, 0.03);
        }
    }

    fn twoHandTarget(g: *const Game) v.Pose {
        const two = g.two.?;
        const mid = v.scale(v.add(g.hands[0].grip.position, g.hands[1].grip.position), 0.5);
        const span = v.sub(g.hands[1].grip.position, g.hands[0].grip.position);
        const swing = v.fromTo(two.span, span);
        // the wrists add the roll about the line between the hands
        const axis = v.normalize(span);
        var roll: f32 = 0;
        for (g.hands, two.rotations) |h, start| {
            const turned = v.mul(h.grip.rotation, v.conj(v.mul(swing, start)));
            const sine = v.dot(.{ turned[0], turned[1], turned[2] }, axis);
            var angle = 2 * std.math.atan2(sine, turned[3]);
            if (angle > std.math.pi) angle -= 2 * std.math.pi;
            if (angle < -std.math.pi) angle += 2 * std.math.pi;
            roll += angle / 2;
        }
        const turn = v.mul(v.axisAngle(axis, roll), swing);
        return .{
            .position = v.add(mid, v.rotate(turn, v.sub(two.pose.position, two.mid))),
            .rotation = v.unit(v.mul(turn, two.pose.rotation)),
        };
    }

    fn updateHolds(g: *Game, dt: f32) !void {
        _ = dt;
        // the second hand lets go: by its next press, or with its grip
        if (g.two) |two| for (&g.hands) |*h| {
            if (h.hold != null) continue;
            const off = if (!g.settings.press_grab) !h.grip_down else h.gripPressed() and two.since != g.time;
            if (!off) continue;
            h.grip_was = true;
            g.two = null;
            for (&g.hands) |*holder| if (holder.hold) |*held| {
                // carry on with one hand from where the part is
                held.near = true;
                held.spin = 0;
                held.rotation = held.target.rotation;
                held.offset = v.compose(v.inverse(holder.grip), held.target);
            };
        };
        for (&g.hands, 0..) |*h, i| {
            const held = if (h.hold) |*x| x else continue;
            const down = if (held.by_trigger) h.trigger_down else if (!g.settings.press_grab) h.grip_down else !(h.gripPressed() and held.since != g.time);
            if (!down) {
                h.grip_was = h.grip_down;
                try g.release(h, i);
                continue;
            }
        }
        try g.startGrips();
        for (&g.hands, 0..) |*h, i| {
            const held = if (h.hold) |*x| x else continue;
            const holder = if (held.near) h.grip else h.aim_pose;
            var wanted = if (g.two != null) g.twoHandTarget() else v.compose(holder, held.offset);
            if (g.two == null and !held.near) wanted.rotation = held.rotation;
            wanted.rotation = v.unit(v.mul(v.yaw(held.spin), wanted.rotation));
            const snapped = held.snapped;
            try g.moveHeld(held, wanted, if (g.two == null and !held.near) holder.position else null);
            if (held.snapped != null and held.snapped != snapped) g.pulse(i, 0.25, 0.015);
        }
    }

    /// A part held on the ray comes to rest on the surface it is about to reach, or has just passed.
    fn settle(g: *const Game, held: *const Hold, from: v.Vec3, wanted: *v.Pose) void {
        const way = v.sub(wanted.position, from);
        const far = v.length(way);
        if (far < 0.3) return;
        const ray = v.scale(way, 1 / far);
        const window = std.math.clamp(0.1 * far, 0.15, 0.6);
        const part = g.doc.parts.items[g.doc.index(held.part) orelse return];
        var nearest: f32 = std.math.inf(f32);
        var found: ?v.Vec3 = null;
        var rest: f32 = 0;
        for (g.doc.parts.items, g.skip.items) |p, moving| {
            if (moving) continue;
            const t = v.rayBox(p.pose(), p.half(), from, ray) orelse continue;
            if (t >= nearest or t < far - window) continue;
            const local = v.unapply(p.pose(), v.add(from, v.scale(ray, t)));
            const half = p.half();
            var axis: usize = 0;
            for (1..3) |i| {
                if (@abs(local[i]) - half[i] > @abs(local[axis]) - half[axis]) axis = i;
            }
            var out: v.Vec3 = .{ 0, 0, 0 };
            out[axis] = std.math.sign(local[axis]);
            const normal = v.rotate(p.rotation, out);
            // how far the held part reaches towards that face
            const turned = v.rotate(v.conj(wanted.rotation), normal);
            var reach: f32 = 0;
            for (0..3) |i| reach += @abs(turned[i]) * part.half()[i];
            if (t > far + reach + window) continue;
            nearest = t;
            found = normal;
            rest = reach;
        }
        // the floor is left to snapping, which pulls and lifts onto it already
        const n = found orelse return;
        wanted.position = v.add(v.add(from, v.scale(ray, nearest)), v.scale(n, rest));
    }

    fn moveHeld(g: *Game, held: *Hold, pointed: v.Pose, from: ?v.Vec3) !void {
        var wanted = pointed;
        const part = (g.doc.part(held.part) orelse return).*;
        g.skip.clearRetainingCapacity();
        g.skip.appendNTimesAssumeCapacity(false, g.doc.parts.items.len);
        var lowest: f32 = -std.math.inf(f32);
        // while physics runs, hands move things freely
        const snapping: snap.Settings = if (g.frozen) g.snapping else .{ .grid = 0, .angle = 0, .surface = false };
        const turn = snap.rotation(wanted.rotation, snapping.angle);
        for (held.members.items) |m| {
            const index = g.doc.index(m.part) orelse continue;
            const assembly = g.sim.assemblyOf(index).*;
            const base = v.compose(.{ .position = .{ 0, 0, 0 }, .rotation = turn }, m.relative);
            const local = g.sim.localPose(index);
            for (g.sim.order.items[assembly.first..][0..assembly.count]) |i| {
                g.skip.items[i] = true;
                const p = g.doc.parts.items[i];
                const pose = v.compose(base, v.compose(v.inverse(local), g.sim.localPose(i)));
                lowest = @max(lowest, v.extents(pose.rotation, p.half())[1] - pose.position[1]);
            }
        }
        if (from) |origin| if (g.frozen and g.snapping.surface and held.slide == null) g.settle(held, origin, &wanted);
        const result: snap.Result = if (held.slide) |start| .{ .pose = building.slide(start, wanted) } else snap.part(snapping, g.doc.parts.items, g.skip.items, wanted, part.half(), lowest);
        held.target = result.pose;
        held.snapped = result.target;
        for (held.members.items) |m| {
            const index = g.doc.index(m.part) orelse continue;
            const state = g.sim.states.items[index];
            const pose = v.compose(v.compose(held.target, m.relative), v.inverse(state.local));
            const body = g.sim.assemblies.items[state.assembly].body;
            if (g.frozen) {
                g.sim.place(&g.doc, state.assembly, pose);
            } else if (m.part == held.part) {
                const mass = g.sim.world.mass(body);
                g.sim.world.grab(body, pose, @max(mass * 60, 600), @max(mass * 30, 200));
            }
        }
    }

    fn release(g: *Game, h: *HandState, index: usize) !void {
        var held = h.hold.?;
        defer held.members.deinit(g.gpa);
        h.hold = null;
        const other = &g.hands[1 - index];
        if (g.two != null) {
            g.two = null;
            if (other.hold == null and (g.settings.press_grab or other.grip_down)) return g.hold(other, held.part, true, false);
        }
        const body = g.sim.bodyOf(&g.doc, held.part);
        if (body == .world) return;
        g.sim.world.release(body);
        if (try trash.released(g, held.part, held.members.items)) return;
        g.bodies.clearRetainingCapacity();
        for (held.members.items) |m| g.bodies.appendAssumeCapacity(g.sim.bodyOf(&g.doc, m.part));
        if (g.frozen) try g.sim.remakeJoints(&g.doc, g.bodies.items);
        if (held.slide != null) {
            g.ids.clearRetainingCapacity();
            for (held.members.items) |m| g.ids.appendAssumeCapacity(m.part);
            try building.reweld(g, g.ids.items);
            return g.sync();
        }
        try @import("axle.zig").seat(g, held.part);
    }

    pub fn welded(g: *Game) void {
        g.say("Welded", .{});
        g.pulse(right, 0.8, 0.06);
    }
};
