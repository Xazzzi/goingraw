const std = @import("std");
const building = @import("game/building.zig");
const terrain = @import("terrain.zig");
const gr = @import("gr.zig");
const bmp = @import("bmp.zig");
const math = @import("math.zig");
const render = @import("render/render.zig");
const Demo = @import("render/demo.zig").Demo;
const Steadier = @import("pointer.zig").Steadier;
const Panel = @import("panel.zig").Panel;
const Stick = @import("panel.zig").Stick;
const Settings = @import("settings.zig").Settings;
const phys = @import("phys.zig");
const input_mod = @import("input.zig");
const Input = input_mod.Input;
const Game = @import("game/game.zig").Game;
const Session = @import("game/session.zig").Session;
const tutorial = @import("game/tutorial.zig");
const menu = @import("game/menu.zig");
const game_tools = @import("game/tools.zig");
const hud = @import("game/hud.zig");
const ring = @import("game/ring.zig");
const browser = @import("game/browser.zig");
const blueprint = @import("game/blueprint.zig");
const v = @import("game/vec.zig");
const model = @import("game/model.zig");
const solid = @import("game/solid.zig");
const shop = @import("game/shop.zig");
const starter = @import("game/starter.zig");
const audio_mod = @import("audio/audio.zig");
const Audio = audio_mod.Audio;
const paint = @import("game/paint.zig");
const belt = @import("game/belt.zig");
const gear = @import("game/gear.zig");
const gizmo = @import("game/gizmo.zig");

// the stream's size per eye
const eye_width = 1512;
const eye_height = 1680;
const crowd_size = 1850;
const head_height = 1.6;
const half_ipd = 0.032;

const usage = "usage: goingraw [desktop|vr|eyes|land|work|held] [--frames N] [--capture] [--prediction on|off] [--steady MM] [--panel on|off] [--window on|off] [--config FILE] [--reach METRES] [--verbose]\n";

const Options = struct {
    mode: enum { desktop, vr, eyes, land, work, held } = .desktop,
    frames: ?u32 = null,
    capture: bool = false,
    prediction: bool = true,
    /// Rays are steadied while they tremble inside a ball of this size at arm's length. 0 is off.
    steady_mm: f32 = 0,
    /// The settings panel of vr; Y shows and hides it.
    panel: bool = false,
    /// The window of vr that shows the left eye on the Mac.
    window: bool = false,
    config: ?[:0]const u8 = null,
    verbose: bool = false,
};

pub fn main(init: std.process.Init) !void {
    const options = try parse(try init.minimal.args.toSlice(init.arena.allocator()));
    switch (options.mode) {
        .desktop => try desktop(init.io, init.gpa, options),
        .vr => try vrBesideWindow(init.io, init.gpa, init.arena.allocator(), options),
        .eyes => try eyes(init.io, init.gpa),
        .land => try land(init.io, init.gpa),
        .work => try work(init.io, init.gpa),
        .held => try held(init.io, init.gpa),
    }
}

fn parse(args: []const [:0]const u8) !Options {
    var options: Options = .{};
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "desktop")) {
            options.mode = .desktop;
        } else if (std.mem.eql(u8, arg, "vr")) {
            options.mode = .vr;
        } else if (std.mem.eql(u8, arg, "eyes")) {
            options.mode = .eyes;
        } else if (std.mem.eql(u8, arg, "land")) {
            options.mode = .land;
        } else if (std.mem.eql(u8, arg, "work")) {
            options.mode = .work;
        } else if (std.mem.eql(u8, arg, "held")) {
            options.mode = .held;
        } else if (std.mem.eql(u8, arg, "--capture")) {
            options.capture = true;
        } else if (std.mem.eql(u8, arg, "--verbose")) {
            options.verbose = true;
        } else if (std.mem.eql(u8, arg, "--config") and i + 1 < args.len) {
            i += 1;
            options.config = args[i];
        } else if (std.mem.eql(u8, arg, "--prediction") and i + 1 < args.len) {
            i += 1;
            options.prediction = try parseOnOff(args[i]);
        } else if (std.mem.eql(u8, arg, "--panel") and i + 1 < args.len) {
            i += 1;
            options.panel = try parseOnOff(args[i]);
        } else if (std.mem.eql(u8, arg, "--window") and i + 1 < args.len) {
            i += 1;
            options.window = try parseOnOff(args[i]);
        } else if (std.mem.eql(u8, arg, "--steady") and i + 1 < args.len) {
            i += 1;
            options.steady_mm = std.fmt.parseFloat(f32, args[i]) catch -1;
            if (!(options.steady_mm >= 0 and options.steady_mm <= 500)) {
                std.debug.print(usage, .{});
                return error.BadArgument;
            }
        } else if (std.mem.eql(u8, arg, "--reach") and i + 1 < args.len) {
            i += 1;
            render.land.limit = try std.fmt.parseFloat(f32, args[i]);
        } else if (std.mem.eql(u8, arg, "--frames") and i + 1 < args.len) {
            i += 1;
            options.frames = try std.fmt.parseInt(u32, args[i], 10);
        } else {
            std.debug.print(usage, .{});
            return error.BadArgument;
        }
    }
    return options;
}

fn parseOnOff(arg: []const u8) !bool {
    if (std.mem.eql(u8, arg, "on")) return true;
    if (std.mem.eql(u8, arg, "off")) return false;
    std.debug.print(usage, .{});
    return error.BadArgument;
}

fn createContext(window: ?*gr.Window) !*gr.Context {
    const ctx = gr.gr_create(window) orelse return error.DeviceFailed;
    printDevice(ctx);
    return ctx;
}

fn printDevice(ctx: *const gr.Context) void {
    std.debug.print("driver: {s}, device: {s}\n", .{ gr.gr_driver_name(ctx), gr.gr_device_name(ctx) });
}

fn desktop(io: std.Io, gpa: std.mem.Allocator, options: Options) !void {
    const window = gr.gr_window_create("goingraw", 1280, 720) orelse return error.WindowFailed;
    defer gr.gr_window_destroy(window);
    const ctx = try createContext(window);
    defer gr.gr_destroy(ctx);
    var renderer = try render.Renderer.init(gpa, ctx);
    defer renderer.deinit();
    var session = try Session.init(gpa, io, .{});
    defer session.deinit();
    const audio = startAudio(io, gpa, null);
    defer if (audio) |a| a.stop();

    var frame: u32 = 0;
    while (gr.gr_window_poll(window) != 0) {
        const target = gr.gr_acquire(ctx) orelse return error.AcquireFailed;
        try session.update(.{ .dt = 1.0 / 60.0 });
        if (audio) |a| a.update(session.game().heard.slice(), session.game().head);
        const scene = try session.game().scene();
        try renderer.prepare(&scene);
        try renderer.draw(target, standing(0, symmetricFov(std.math.degreesToRadians(70.0), target)), &scene);
        frame += 1;
        const last = if (options.frames) |limit| frame >= limit else false;
        if (last and options.capture) try save(io, gpa, ctx, target, "out/desktop.bmp");
        if (gr.gr_present(ctx) == 0) return error.PresentFailed;
        if (last) break;
    }
    std.debug.print("desktop: {d} frames presented\n", .{frame});
    if (gr.gr_error_count(ctx) != 0) return error.RenderErrors;
}

var interrupted: std.atomic.Value(bool) = .init(false);

fn interrupt(_: std.posix.SIG) callconv(.c) void {
    interrupted.store(true, .monotonic);
}

/// macOS wants windows on the main thread, where dragging one can block, so the frame loop has its own.
fn vrBesideWindow(io: std.Io, gpa: std.mem.Allocator, arena: std.mem.Allocator, options: Options) !void {
    const mirror = gr.gr_mirror_create();
    defer gr.gr_mirror_destroy(mirror);
    const Loop = struct {
        result: anyerror!void = {},
        fn run(self: *@This(), window: *gr.Mirror, a: std.Io, b: std.mem.Allocator, c: std.mem.Allocator, d: Options) void {
            _ = std.c.pthread_set_qos_class_self_np(.USER_INTERACTIVE, 0);
            self.result = vr(a, b, c, d, window);
            gr.gr_mirror_stop(window);
        }
    };
    var loop: Loop = .{};
    const thread = try std.Thread.spawn(.{}, Loop.run, .{ &loop, mirror, io, gpa, arena, options });
    gr.gr_mirror_run(mirror);
    thread.join();
    return loop.result;
}

/// SIGUSR1 shows or hides the settings panel, for tests/vr.
var panel_asked: std.atomic.Value(bool) = .init(false);

fn askPanel(_: std.posix.SIG) callconv(.c) void {
    panel_asked.store(true, .monotonic);
}

/// Renders to the headset through OpenXR until Ctrl-C; a second Ctrl-C kills the process.
fn vr(io: std.Io, gpa: std.mem.Allocator, arena: std.mem.Allocator, options: Options, mirror: *gr.Mirror) !void {
    const action: std.posix.Sigaction = .{
        .handler = .{ .handler = interrupt },
        .mask = std.posix.sigemptyset(),
        .flags = std.posix.SA.RESETHAND,
    };
    std.posix.sigaction(.INT, &action, null);
    std.posix.sigaction(.TERM, &action, null);
    std.posix.sigaction(.USR1, &.{
        .handler = .{ .handler = askPanel },
        .mask = std.posix.sigemptyset(),
        .flags = std.posix.SA.RESTART,
    }, null);

    const config = if (options.config) |path| path.ptr else null;
    const xr = gr.gr_xr_create(@intFromBool(options.prediction), @intFromBool(options.verbose), config) orelse
        return error.VrFailed;
    defer gr.gr_xr_destroy(xr);
    defer gr.gr_mirror_release(mirror);
    const ctx = gr.gr_xr_context(xr);
    printDevice(ctx);
    var renderer = try render.Renderer.init(gpa, ctx);
    defer renderer.deinit();
    const home = if (std.c.getenv("HOME")) |h| std.mem.span(h) else "/tmp";
    var session = try Session.init(gpa, io, .{ .save_dir = try std.fmt.allocPrint(arena, "{s}/Library/Application Support/goingraw", .{home}) });
    defer session.deinit();
    const audio = startAudio(io, gpa, .{ .take = gr_xr_audio, .to = xr });
    defer if (audio) |a| a.stop();
    var last_time: ?i64 = null;
    var panel_pose: ?v.Pose = null;

    var live: ?LiveFile = if (gr.gr_xr_live_settings(xr)) |path| try .open(io, arena, std.mem.span(path)) else null;
    var settings: Settings = .{ .prediction = options.prediction, .steady_mm = options.steady_mm, .window = options.window };
    if (live) |file| settings.readFile(file.original);
    var panel: Panel = .init(settings, live != null);
    panel.visible = options.panel;
    printSettings(settings);
    printPanel(panel.visible);
    if (settings.window) gr.gr_mirror_show(mirror, 1);
    const canvas = try arena.create(render.ui.Canvas);
    canvas.* = .{};
    var sticks: [2]Stick = .{ .{}, .{} };
    var steadiers: [2]Steadier = .{ .{}, .{} };
    var rate: FrameRate = .{};
    var times: FrameTimes = .{};

    var usb: UsbLink = .{};
    const usb_thread = try std.Thread.spawn(.{}, UsbLink.run, .{ &usb, io });
    defer {
        usb.stop.store(true, .monotonic);
        usb_thread.join();
    }

    var frame: u32 = 0;
    var exiting = false;
    while (true) {
        const last = if (options.frames) |limit| frame >= limit else false;
        if (!exiting and (last or interrupted.load(.monotonic))) {
            if (gr.gr_xr_request_exit(xr) == 0) return error.ExitFailed;
            exiting = true;
        }
        switch (gr.gr_xr_poll(xr)) {
            .failed => return error.VrFailed,
            .exit => break,
            .idle => {
                try std.Io.sleep(io, .fromMilliseconds(10), .awake);
                continue;
            },
            .running => {},
        }

        var state: gr.XrFrame = undefined;
        if (gr.gr_xr_begin_frame(xr, &state) == 0) return error.FrameFailed;
        const begun = std.Io.Clock.awake.now(io);
        usb.connected.store(state.should_render != 0 or state.hands[0].tracked != 0 or state.hands[1].tracked != 0, .monotonic);
        const predicted = state.hands[0].predicted != 0;
        panel.settings.prediction = predicted;
        const shown = gr.gr_mirror_shown(mirror) != 0;
        panel.settings.window = shown;
        for (state.hands, &sticks) |hand, *stick| {
            const step = stick.update(hand.stick) orelse continue;
            if (panel.visible) panel.step(step);
        }
        if (panel.settings.prediction != predicted) gr.gr_xr_set_prediction(xr, @intFromBool(!predicted));
        if (panel.settings.window != shown) gr.gr_mirror_show(mirror, @intFromBool(!shown));
        if (!std.meta.eql(panel.settings, settings)) {
            printChanges(settings, panel.settings);
            if (live) |*file| try file.update(io, panel.settings);
            settings = panel.settings;
            renderer.effects = settings.effects();
        }
        for (&state.hands, &steadiers) |*hand, *steadier| {
            if (hand.tracked != 0) {
                hand.aim.orientation = steadier.update(.fromBall(settings.steady_mm), state.time, hand.aim.orientation);
            } else steadier.reset();
        }
        rate.count(state);
        if (panel.visible and state.should_render != 0) {
            canvas.clear();
            canvas.begin(math.identity, Panel.width, Panel.height);
            panel.render(.{
                .display_hz = if (state.period > 0) 1e9 / @as(f32, @floatFromInt(state.period)) else 0,
                .fps = rate.fps,
                .gpu_ms = times.gpu_ms,
                .cpu_ms = times.cpu_ms,
                .runtime = std.mem.span(gr.gr_xr_runtime_name(xr)),
            }, canvas);
        }
        const dt: f32 = if (state.should_render != 0)
            (if (last_time) |t| @floatCast(@as(f64, @floatFromInt(state.time - t)) / std.time.ns_per_s) else 0)
        else
            0;
        last_time = if (state.should_render != 0) state.time else null;
        var input = toInput(state, dt);
        // the sticks work the panel while it is up
        if (panel.visible) for (&input.hands) |*hand| {
            hand.stick = .{ 0, 0 };
        };
        var lap = std.Io.Clock.awake.now(io);
        if (state.should_render != 0) try session.update(input);
        const update_ms = lapMs(io, &lap);
        const game = session.game();
        if (state.should_render != 0) if (audio) |a| a.update(game.heard.slice(), game.head);
        // a paused game keeps its last pulses
        if (state.should_render != 0) for (game.haptics, 0..) |pulse, hand| gr_xr_haptic(xr, @intCast(hand), pulse.amplitude, pulse.seconds);
        game.overlay = null;
        const asked = panel_asked.swap(false, .monotonic);
        if (game.overlay_toggled or asked) {
            game.overlay_toggled = false;
            panel.visible = !panel.visible;
            panel_pose = null;
            printPanel(panel.visible);
        }
        if (game.overlay_closed) {
            game.overlay_closed = false;
            panel.visible = false;
            panel_pose = null;
        }
        if (panel.visible) {
            // in front of the player, where it was when it came up
            if (panel_pose == null) {
                var forward = v.rotate(game.head.rotation, .{ 0, 0, -1 });
                forward[1] = 0;
                const at = v.add(game.head.position, v.scale(v.normalize(forward), 0.9));
                panel_pose = menu.facing(at, game.head.position);
            }
            game.overlay = .{
                .pose = panel_pose.?,
                .width = Panel.width,
                .height = Panel.height,
                .items = canvas.items[0..canvas.item_count],
            };
        }
        if (state.should_render != 0) {
            _ = lapMs(io, &lap);
            const scene = try game.scene();
            const scene_ms = lapMs(io, &lap);
            var targets: [2]*gr.Target = undefined;
            for (&targets, 0..) |*target, eye| {
                target.* = gr.gr_xr_acquire(xr, @intCast(eye)) orelse return error.AcquireFailed;
            }
            const acquire_ms = lapMs(io, &lap);
            try renderer.renderStereo(&scene, targets, state.views);
            times.stages(.{ update_ms, scene_ms, acquire_ms, lapMs(io, &lap) });
            gr.gr_mirror_frame(mirror, ctx, targets[0], state.time);
            for (0..2) |eye| {
                if (gr.gr_xr_release(xr, @intCast(eye)) == 0) return error.ReleaseFailed;
            }
            frame += 1;
            times.add(state.time, begun.durationTo(std.Io.Clock.awake.now(io)).nanoseconds, renderer.gpuTime().total());
        }
        if (gr.gr_xr_end_frame(xr) == 0) return error.FrameFailed;
    }
    std.debug.print("vr: {d} frames submitted\n", .{frame});
    times.report();
    if (gr.gr_error_count(ctx) != 0) return error.RenderErrors;
}

/// The recordings lie in the app bundle beside the executable.
fn startAudio(io: std.Io, gpa: std.mem.Allocator, sink: ?audio_mod.Sink) ?*Audio {
    var buffer: [1024]u8 = undefined;
    const n = std.process.executableDirPath(io, &buffer) catch return null;
    var path: [1100]u8 = undefined;
    const folder = std.fmt.bufPrint(&path, "{s}/../Resources/assets/sounds", .{buffer[0..n]}) catch return null;
    return Audio.start(gpa, io, folder, sink);
}

extern fn gr_xr_audio(xr: *anyopaque, stereo: [*]const f32, frames: u32) c_int;
extern fn gr_xr_haptic(xr: *gr.Xr, hand: u32, amplitude: f32, seconds: f32) void;

fn toPose(pose: gr.Pose) phys.Pose {
    return .{ .position = pose.position, .rotation = pose.orientation };
}

fn toInput(state: gr.XrFrame, dt: f32) Input {
    var input: Input = .{ .dt = dt, .head = toPose(state.head), .stage = state.stage != 0 };
    for (&input.hands, state.hands) |*out, hand| out.* = .{
        .tracked = hand.tracked != 0,
        .grip = toPose(hand.grip),
        .aim = toPose(hand.aim),
        .trigger = hand.trigger,
        .squeeze = hand.squeeze,
        .stick = hand.stick,
        .primary = hand.primary != 0,
        .secondary = hand.secondary != 0,
        .stick_click = hand.stick_click != 0,
    };
    return input;
}

/// Maps the headset's USB ports to this Mac with adb, as adbreverse.sh does, while no controller is heard.
const UsbLink = struct {
    connected: std.atomic.Value(bool) = .init(false),
    stop: std.atomic.Value(bool) = .init(false),

    fn run(self: *UsbLink, io: std.Io) void {
        const adb = find(io) orelse return std.debug.print("vr: adb not found, run adbreverse.sh by hand\n", .{});
        var idle: u32 = 0;
        while (!self.stop.load(.monotonic)) {
            if (!self.connected.load(.monotonic) and idle % 30 == 0) {
                for ([_][]const u8{ "tcp:9944", "tcp:9945", "tcp:9946", "tcp:9948" }) |port| {
                    var child = std.process.spawn(io, .{
                        .argv = &.{ adb, "reverse", port, port },
                        .stdin = .ignore,
                        .stdout = .ignore,
                        .stderr = .ignore,
                    }) catch return;
                    const term = child.wait(io) catch return;
                    // no headset on the cable
                    if (term != .exited or term.exited != 0) break;
                }
            }
            idle +%= 1;
            std.Io.sleep(io, .fromMilliseconds(100), .awake) catch return;
        }
    }

    fn find(io: std.Io) ?[]const u8 {
        if (std.c.getenv("OXRSYS_ADB_PATH")) |path| return std.mem.span(path);
        for ([_][]const u8{ "/opt/homebrew/bin/adb", "/usr/local/bin/adb" }) |path| {
            std.Io.Dir.accessAbsolute(io, path, .{}) catch continue;
            return path;
        }
        return null;
    }
};

/// The settings file that the runtime rereads, always replaced as a whole.
const LiveFile = struct {
    path: []const u8,
    new_path: []const u8,
    original: []const u8,

    fn open(io: std.Io, arena: std.mem.Allocator, path: []const u8) !LiveFile {
        return .{
            .path = path,
            .new_path = try std.mem.concat(arena, u8, &.{ path, ".new" }),
            .original = try std.Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(1 << 20)),
        };
    }

    fn update(self: *const LiveFile, io: std.Io, settings: Settings) !void {
        const dir: std.Io.Dir = .cwd();
        {
            const file = try dir.createFile(io, self.new_path, .{});
            defer file.close(io);
            var buffer: [4096]u8 = undefined;
            var writer = file.writer(io, &buffer);
            try settings.writeFile(&writer.interface, self.original);
            try writer.interface.flush();
        }
        try dir.rename(self.new_path, dir, self.path, io);
    }
};

fn lapMs(io: std.Io, last: *std.Io.Timestamp) f64 {
    const now = std.Io.Clock.awake.now(io);
    defer last.* = now;
    return @as(f64, @floatFromInt(last.durationTo(now).nanoseconds)) / std.time.ns_per_ms;
}

/// Milliseconds per rendered frame: the GPU's work, and the CPU's between the runtime's waits.
const FrameTimes = struct {
    /// Averages over the last second.
    gpu_ms: f32 = 0,
    cpu_ms: f32 = 0,
    second: Sum = .{},
    all: Sum = .{},
    since: i64 = 0,
    stage_sum: [4]f64 = @splat(0),
    stage_worst: [4]f64 = @splat(0),

    fn stages(self: *FrameTimes, ms: [4]f64) void {
        for (&self.stage_sum, &self.stage_worst, ms) |*sum, *worst, value| {
            sum.* += value;
            worst.* = @max(worst.*, value);
        }
    }

    const Sum = struct {
        gpu: f64 = 0,
        cpu: f64 = 0,
        worst_cpu: f64 = 0,
        frames: u32 = 0,

        fn add(self: *Sum, gpu: f64, cpu: f64) void {
            self.gpu += gpu;
            self.cpu += cpu;
            self.worst_cpu = @max(self.worst_cpu, cpu);
            self.frames += 1;
        }

        fn mean(self: Sum, value: f64) f64 {
            return value / @as(f64, @floatFromInt(@max(self.frames, 1)));
        }
    };

    fn add(self: *FrameTimes, time_ns: i64, cpu_ns: i96, gpu_ms: f32) void {
        const cpu_ms = @as(f64, @floatFromInt(cpu_ns)) / std.time.ns_per_ms;
        self.second.add(gpu_ms, cpu_ms);
        self.all.add(gpu_ms, cpu_ms);
        if (time_ns - self.since < std.time.ns_per_s) return;
        self.gpu_ms = @floatCast(self.second.mean(self.second.gpu));
        self.cpu_ms = @floatCast(self.second.mean(self.second.cpu));
        self.second = .{};
        self.since = time_ns;
    }

    fn report(self: FrameTimes) void {
        const all = self.all;
        std.debug.print("vr: per frame, GPU {d:.2} ms, CPU {d:.2} ms, worst CPU {d:.1} ms\n", .{
            all.mean(all.gpu), all.mean(all.cpu), all.worst_cpu,
        });
        for ([_][]const u8{ "game update", "scene", "image wait", "record and submit" }, self.stage_sum, self.stage_worst) |name, sum, worst|
            std.debug.print("vr:   {s} {d:.2} ms, worst {d:.1} ms\n", .{ name, all.mean(sum), worst });
    }
};

/// Frames rendered per second of display time.
const FrameRate = struct {
    fps: f32 = 0,
    frames: u32 = 0,
    since: i64 = 0,

    fn count(self: *FrameRate, state: gr.XrFrame) void {
        const elapsed = state.time - self.since;
        if (elapsed >= std.time.ns_per_s) {
            if (elapsed < 2 * std.time.ns_per_s)
                self.fps = @as(f32, @floatFromInt(self.frames)) * std.time.ns_per_s / @as(f32, @floatFromInt(elapsed));
            self.frames = 0;
            self.since = state.time;
        }
        if (state.should_render != 0) self.frames += 1;
    }
};

fn printSettings(settings: Settings) void {
    for (std.enums.values(Panel.Row)) |row| printSetting(settings, row);
}

fn printChanges(old: Settings, new: Settings) void {
    for (std.enums.values(Panel.Row)) |row| {
        var buffers: [2][16]u8 = undefined;
        if (!std.mem.eql(u8, Panel.value(old, row, &buffers[0]), Panel.value(new, row, &buffers[1]))) printSetting(new, row);
    }
}

fn printSetting(settings: Settings, row: Panel.Row) void {
    var label: [32]u8 = undefined;
    var value: [16]u8 = undefined;
    printValue(std.ascii.lowerString(&label, row.label()), Panel.value(settings, row, &value));
}

fn printPanel(visible: bool) void {
    printValue("panel", if (visible) "shown" else "hidden");
}

fn printValue(name: []const u8, value: []const u8) void {
    var clock: [8]u8 = undefined;
    std.debug.print("vr: {s} {s} at {s}\n", .{ name, value, localTime(&clock) });
}

const Tm = extern struct { sec: c_int, min: c_int, hour: c_int, rest: [64]u8 };
extern "c" fn time(result: ?*i64) i64;
extern "c" fn localtime_r(seconds: *const i64, result: *Tm) ?*Tm;

/// As in the runtime's log.
fn localTime(buffer: *[8]u8) []const u8 {
    var now: Tm = undefined;
    if (localtime_r(&time(null), &now) == null) return "?";
    return std.fmt.bufPrint(buffer, "{d:0>2}:{d:0>2}:{d:0>2}", .{
        @as(u32, @intCast(now.hour)), @as(u32, @intCast(now.min)), @as(u32, @intCast(now.sec)),
    }) catch "?";
}

/// A view of the player standing at the origin, looking a little down.
fn standing(x: f32, fov: [4]f32) gr.View {
    const half_pitch = std.math.degreesToRadians(-14.0) / 2.0;
    return .{ .pose = .{ .orientation = .{ @sin(half_pitch), 0, 0, @cos(half_pitch) }, .position = .{ x, head_height, 0 } }, .fov = fov };
}

fn symmetricFov(fov_y: f32, target: *gr.Target) [4]f32 {
    var width: u32 = 0;
    var height: u32 = 0;
    gr.gr_target_size(target, &width, &height);
    const aspect = @as(f32, @floatFromInt(width)) / @as(f32, @floatFromInt(height));
    const y = fov_y / 2;
    const x = std.math.atan(@tan(y) * aspect);
    return .{ -x, x, y, -y };
}

/// A player standing at the start, with the menu in the left hand and the right ray on the cart.
fn onlooker() Input {
    const view = standing(0, .{ 0, 0, 0, 0 }).pose;
    var input: Input = .{ .head = toPose(view) };
    const at = [2]v.Vec3{ .{ -0.34, 1.0, -0.55 }, .{ 0.25, 1.15, -0.4 } };
    const towards = [2]v.Vec3{ .{ -0.34, 1.0, -3 }, .{ 1.6, 0.3, -2.4 } };
    for (&input.hands, at, towards) |*hand, position, target| {
        const pose: phys.Pose = .{ .position = position, .rotation = v.fromTo(.{ 0, 0, -1 }, v.sub(target, position)) };
        hand.* = .{ .tracked = true, .grip = pose, .aim = pose };
    }
    return input;
}

/// Renders both eyes to files, without a headset or OpenXR, then times the world and a crowded scene.
fn eyes(io: std.Io, gpa: std.mem.Allocator) !void {
    const ctx = try createContext(null);
    defer gr.gr_destroy(ctx);
    var renderer = try render.Renderer.init(gpa, ctx);
    defer renderer.deinit();
    var demo: Demo = .{ .gpa = gpa };
    defer demo.deinit();
    const game = try Game.init(gpa, io, .{});
    defer game.deinit();
    var input = onlooker();
    try menu.run(game, .{ .tool = .weld });
    for (0..240) |i| {
        input.hands[input_mod.left].primary = i == 1;
        try game.update(input);
        _ = try game.scene();
    }

    const targets = try eyeTargets(ctx);
    defer for (targets) |target| gr.gr_target_destroy(target);
    const fov = symmetricFov(std.math.degreesToRadians(96.0), targets[0]);
    const views = [2]gr.View{ standing(-half_ipd, fov), standing(half_ipd, fov) };

    const scene = try game.scene();
    try renderer.prepare(&scene);
    for (targets, views, [_][]const u8{ "out/left.bmp", "out/right.bmp" }) |target, view, path| {
        try renderer.draw(target, view, &scene);
        try save(io, gpa, ctx, target, path);
    }

    const World = struct {
        game: *Game,
        input: Input,
        fn next(self: *@This(), _: usize) !render.Scene {
            try self.game.update(self.input);
            return self.game.scene();
        }
    };
    var world: World = .{ .game = game, .input = input };
    try measure(io, ctx, &renderer, &world, targets, views, "starter world");
    const Crowd = struct {
        demo: *Demo,
        fn next(self: *@This(), frame: usize) !render.Scene {
            return self.demo.scene(.{ .crowd = crowd_size, .time = @as(f32, @floatFromInt(frame)) / 120 });
        }
    };
    var crowd: Crowd = .{ .demo = &demo };
    try measure(io, ctx, &renderer, &crowd, targets, views, "crowd");
    try save(io, gpa, ctx, targets[0], "out/crowd.bmp");
    renderer.effects.msaa = .x2;
    try measure(io, ctx, &renderer, &crowd, targets, views, "crowd (MSAA 2x)");
    renderer.effects.msaa = .off;
    try measure(io, ctx, &renderer, &crowd, targets, views, "crowd (MSAA off)");
    renderer.effects.msaa = .x4;
    try lookAtLand(io, gpa, ctx, &renderer, targets, fov, true);
    try lookAtPanels(io, gpa, ctx, &renderer, targets, fov);
    try lookAtBrowser(io, gpa, ctx, &renderer, game, targets, views);
    try lookAtBench(io, gpa, ctx, &renderer, targets, views);
    try lookAtPaint(io, gpa, ctx, &renderer, targets, views);
    try lookAtBelts(io, gpa, ctx, &renderer, targets, views);
    try lookAtTutorial(io, gpa, ctx, &renderer, targets, views);
    try lookAtTools(io, gpa, ctx, &renderer, targets, views);
    try lookAtGears(io, gpa, ctx, &renderer, targets, views);
    try lookInside(io, gpa, ctx, &renderer, targets, fov);
    if (gr.gr_error_count(ctx) != 0) return error.RenderErrors;
}

/// The starter house: its garage shut, lit, with the door open, and a lamp right by the wall to it.
fn lookInside(io: std.Io, gpa: std.mem.Allocator, ctx: *gr.Context, renderer: *render.Renderer, targets: [2]*gr.Target, fov: [4]f32) !void {
    const game = try Game.init(gpa, io, .{});
    defer game.deinit();
    game.help = false;
    const home: v.Vec3 = .{ -7.5, 0, -8 };
    const World = struct {
        game: *Game,
        input: Input,
        fn next(self: *@This(), _: usize) !render.Scene {
            try self.game.update(self.input);
            return self.game.scene();
        }
    };
    var input: Input = .{};
    const half = std.math.degreesToRadians(-12.0) / 2.0;
    input.head = .{ .position = .{ 0, head_height, 0 }, .rotation = .{ @sin(half), 0, 0, @cos(half) } };
    var views: [2]gr.View = undefined;
    for (&views, [_]f32{ -half_ipd, half_ipd }) |*view, x|
        view.* = .{ .pose = .{ .orientation = input.head.rotation, .position = .{ x, head_height, 0 } }, .fov = fov };

    // the doorway from the living room is bricked up, so that the garage is a shut room
    for (game.doc.parts.items) |p| {
        if (p.kind == .wall and v.distance(p.position, v.add(home, .{ 1, 2.4, -0.5 })) < 0.3) {
            _ = try building.closeOpening(game, p);
            try game.sync();
            break;
        }
    }
    var lever: u32 = 0;
    var button: u32 = 0;
    var living: u32 = 0;
    for (game.doc.parts.items) |p| {
        if (p.kind == .switch_box) lever = p.id;
        if (p.kind == .lamp and p.position[0] < home[0]) living = p.id;
    }
    // the one wired to the garage door
    for (game.doc.joints.items) |j| {
        if (j.kind == .wire and game.doc.part(j.b).?.kind == .door) button = j.a;
    }
    const Shot = struct { lit: bool, open: bool = false, near: bool = false, at: [2]f32, towards: [2]f32, path: []const u8 };
    for ([_]Shot{
        .{ .lit = false, .at = .{ -3.4, -10 }, .towards = .{ -5.5, -6 }, .path = "out/garage-shut.bmp" },
        .{ .lit = true, .at = .{ -3.4, -10 }, .towards = .{ -5.5, -6 }, .path = "out/garage-lamp.bmp" },
        .{ .lit = false, .open = true, .at = .{ -3.4, -10 }, .towards = .{ -5.5, -6 }, .path = "out/garage-open.bmp" },
        .{ .lit = false, .open = true, .at = .{ -7.3, -9.8 }, .towards = .{ -10, -6.5 }, .path = "out/room.bmp" },
        .{ .lit = true, .near = true, .at = .{ -8.6, -6.3 }, .towards = .{ -6.5, -8.5 }, .path = "out/lamp-wall.bmp" },
        .{ .lit = true, .near = true, .at = .{ -3.4, -6.3 }, .towards = .{ -6.5, -8.5 }, .path = "out/lamp-wall-behind.bmp" },
    }) |shot| {
        game.doc.part(lever).?.state = @floatFromInt(@intFromBool(shot.lit));
        game.doc.part(button).?.state = @floatFromInt(@intFromBool(shot.open));
        if (shot.near) {
            // the living room's lamp alone
            for (game.doc.parts.items) |p| if (p.kind == .lamp and p.id != living and p.position[0] > home[0]) {
                try game.deletePart(p.id);
                try game.sync();
                break;
            };
            const lamp = game.doc.part(living).?;
            lamp.position = v.add(home, .{ 0.75, 1.9, -0.9 });
            lamp.version +%= 1;
        }
        game.wakeAll();
        game.rig = .{ shot.at[0], 0, shot.at[1] };
        game.rig_yaw = std.math.atan2(-(shot.towards[0] - shot.at[0]), -(shot.towards[1] - shot.at[1]));
        game.feet = 0.06;
        var world: World = .{ .game = game, .input = input };
        for (0..600) |i| _ = try world.next(i);
        game.view.light.wait();
        const scene = try world.next(0);
        try renderer.prepare(&scene);
        try renderer.draw(targets[0], views[0], &scene);
        try save(io, gpa, ctx, targets[0], shot.path);
        try measure(io, ctx, renderer, &world, targets, views, shot.path);
    }
}

fn eyeTargets(ctx: *gr.Context) ![2]*gr.Target {
    var targets: [2]*gr.Target = undefined;
    for (&targets) |*target| target.* = gr.gr_target_create(ctx, eye_width, eye_height) orelse return error.TargetFailed;
    return targets;
}

/// Only the pictures of the land, to work on its looks.
fn land(io: std.Io, gpa: std.mem.Allocator) !void {
    const ctx = try createContext(null);
    defer gr.gr_destroy(ctx);
    var renderer = try render.Renderer.init(gpa, ctx);
    defer renderer.deinit();
    const targets = try eyeTargets(ctx);
    defer for (targets) |target| gr.gr_target_destroy(target);
    const fov = symmetricFov(std.math.degreesToRadians(96.0), targets[0]);
    try lookAtLand(io, gpa, ctx, &renderer, targets, fov, false);
    if (gr.gr_error_count(ctx) != 0) return error.RenderErrors;
}

/// Only the pictures of tools at work.
fn work(io: std.Io, gpa: std.mem.Allocator) !void {
    const ctx = try createContext(null);
    defer gr.gr_destroy(ctx);
    var renderer = try render.Renderer.init(gpa, ctx);
    defer renderer.deinit();
    const targets = try eyeTargets(ctx);
    defer for (targets) |target| gr.gr_target_destroy(target);
    const fov = symmetricFov(std.math.degreesToRadians(96.0), targets[0]);
    try lookAtWork(io, gpa, ctx, &renderer, targets, fov);
    if (gr.gr_error_count(ctx) != 0) return error.RenderErrors;
}

/// Every tool (and empty hand) in the right hand from the player's POV.
fn held(io: std.Io, gpa: std.mem.Allocator) !void {
    const ctx = try createContext(null);
    defer gr.gr_destroy(ctx);
    var renderer = try render.Renderer.init(gpa, ctx);
    defer renderer.deinit();
    const target = gr.gr_target_create(ctx, 1200, 1200) orelse return error.TargetFailed;
    defer gr.gr_target_destroy(target);
    const game = try Game.init(gpa, io, .{ .starter = false, .frozen = true });
    defer game.deinit();
    game.help = false;
    try std.Io.Dir.cwd().createDirPath(io, "out/pov");
    const kinds = [_]?ring.Kind{null} ++ blk: {
        const vals = std.enums.values(ring.Kind);
        var out: [vals.len]?ring.Kind = undefined;
        for (vals, 0..) |k, idx| out[idx] = k;
        break :blk out;
    };
    const half = std.math.degreesToRadians(-24.0) / 2.0;
    for (kinds) |kind| {
        ring.take(game, kind);
        var input = onlooker();
        input.head = .{ .position = .{ 0, 1.55, 0 }, .rotation = .{ @sin(half), 0, 0, @cos(half) } };
        const hand = &input.hands[input_mod.right];
        hand.grip.position = .{ 0.17, 1.24, -0.42 };
        hand.aim.position = v.add(hand.grip.position, .{ 0, 0.03, -0.03 });
        hand.aim.rotation = v.fromTo(.{ 0, 0, -1 }, .{ -0.3, -0.12, -1 });
        for (0..3) |_| {
            try game.update(input);
            _ = try game.scene();
        }
        const scene = try game.scene();
        try renderer.prepare(&scene);
        var view = standing(0, symmetricFov(std.math.degreesToRadians(74.0), target));
        view.pose = .{ .position = input.head.position, .orientation = input.head.rotation };
        try renderer.draw(target, view, &scene);
        var path_buf: [64]u8 = undefined;
        const name = if (kind) |k| @tagName(k) else "empty";
        const path = try std.fmt.bufPrint(&path_buf, "out/pov/{s}.bmp", .{name});
        try save(io, gpa, ctx, target, path);
    }
    if (gr.gr_error_count(ctx) != 0) return error.RenderErrors;
}

/// Each tool half way through its work on two touching blocks, as the player sees it.
fn lookAtWork(io: std.Io, gpa: std.mem.Allocator, ctx: *gr.Context, renderer: *render.Renderer, targets: [2]*gr.Target, fov: [4]f32) !void {
    const Shot = struct { tool: game_tools.Tool, material: @import("game/catalog.zig").Material = .steel, mask: f32 = 0, frames: usize = 40, after: usize = 0, away: bool = false, path: []const u8 };
    for ([_]Shot{
        .{ .tool = .cut, .path = "out/work-grind-steel.bmp" },
        .{ .tool = .cut, .material = .wood, .path = "out/work-grind-wood.bmp" },
        .{ .tool = .drill, .material = .wood, .path = "out/work-drill.bmp" },
        .{ .tool = .spray, .path = "out/work-spray.bmp" },
        .{ .tool = .weld, .path = "out/work-weld-bare.bmp" },
        .{ .tool = .weld, .away = true, .path = "out/work-weld-away.bmp" },
        .{ .tool = .weld, .mask = 1, .path = "out/work-weld-mask.bmp" },
        .{ .tool = .weld, .mask = 1, .frames = 0, .path = "out/work-mask-idle.bmp" },
        .{ .tool = .weld, .after = 90, .path = "out/work-weld-cooling.bmp" },
    }) |shot| {
        const game = try Game.init(gpa, io, .{ .starter = false, .frozen = true });
        defer game.deinit();
        game.help = false;
        for ([_]f32{ -0.125, 0.125 }) |x| {
            _ = try starter.add(game, .block, .{ x, 0.9, -0.75 }, .{ .size = @splat(0.25), .material = shot.material });
        }
        try game.sync();
        try menu.run(game, .{ .tool = shot.tool });
        var input = onlooker();
        const half = std.math.degreesToRadians(@as(f32, if (shot.away) 25 else -40)) / 2.0;
        input.head = .{ .position = .{ 0, 1.55, 0 }, .rotation = .{ @sin(half), 0, 0, @cos(half) } };
        const hand = &input.hands[input_mod.right];
        for (0..2) |_| try game.update(input);
        game.mask.pull = shot.mask;
        for (0..shot.frames + shot.after) |i| {
            // along the seam on top, or across it for the others
            const along = @as(f32, @floatFromInt(@min(i, shot.frames))) / 40 * 0.16;
            const target: v.Vec3 = .{ if (shot.tool == .weld) 0.004 else 0.06, 1.025, -0.83 + along };
            hand.grip.position = .{ 0.2, 1.25, -0.5 };
            hand.grip.rotation = v.fromTo(.{ 0, 0, -1 }, v.sub(target, hand.grip.position));
            if (shot.tool == .cut) {
                // the disc dips into the top and glides away from the player
                hand.grip.rotation = v.axisAngle(.{ 1, 0, 0 }, -0.4);
                hand.grip.position = v.sub(.{ 0.06, 1.055, -0.65 - along }, v.rotate(hand.grip.rotation, @import("game/cut.zig").hub));
            } else if (shot.tool == .drill) {
                hand.grip.rotation = v.axisAngle(.{ 1, 0, 0 }, -std.math.pi / 2.0);
                const tip = v.sub(hud.tipOf(.drill), @import("game/grips.zig").of(.drill).pose.position);
                hand.grip.position = v.sub(.{ 0.08, 1.02, -0.75 }, v.rotate(hand.grip.rotation, tip));
            }
            hand.aim = hand.grip;
            hand.trigger = if (i > 2 and i < shot.frames) 1 else 0;
            try game.update(input);
            _ = try game.scene();
        }
        if (shot.after == 0 and shot.frames > 0) try game.update(input);
        const World = struct {
            game: *Game,
            input: Input,
            fn next(self: *@This(), _: usize) !render.Scene {
                try self.game.update(self.input);
                return self.game.scene();
            }
        };
        var world: World = .{ .game = game, .input = input };
        const scene = try game.scene();
        var views: [2]gr.View = undefined;
        for (&views, [_]f32{ -half_ipd, half_ipd }) |*view, x|
            view.* = .{ .pose = .{ .orientation = input.head.rotation, .position = .{ x, 1.55, 0 } }, .fov = fov };
        try renderer.prepare(&scene);
        try renderer.draw(targets[0], views[0], &scene);
        try save(io, gpa, ctx, targets[0], shot.path);
        try measure(io, ctx, renderer, &world, targets, views, shot.path);
    }
}

/// The land from several spots; then, if asked, the physics cost.
fn lookAtLand(io: std.Io, gpa: std.mem.Allocator, ctx: *gr.Context, renderer: *render.Renderer, targets: [2]*gr.Target, fov: [4]f32, physics: bool) !void {
    const game = try Game.init(gpa, io, .{});
    defer game.deinit();
    game.help = false;
    const spots = [_]struct { at: [2]f32, towards: [2]f32, pitch: f32, hour: f32 = 7.4, eye: f32 = head_height, path: []const u8 }{
        .{ .at = .{ 0, 0 }, .towards = .{ 0, -10 }, .pitch = -8, .path = "out/start.bmp" },
        .{ .at = .{ 36, -44 }, .towards = .{ -1, -4 }, .pitch = -14, .path = "out/hill.bmp" },
        .{ .at = .{ 8, 17 }, .towards = .{ 56, -4 }, .pitch = -14, .path = "out/track.bmp" },
        .{ .at = .{ -70, -20 }, .towards = .{ -140, -90 }, .pitch = -20, .path = "out/wild.bmp" },
        .{ .at = .{ 0, 0 }, .towards = .{ 36, -44 }, .pitch = 4, .path = "out/sun.bmp" },
        .{ .at = .{ -40, -60 }, .towards = .{ 30, -50 }, .pitch = -12, .path = "out/meadow.bmp" },
        .{ .at = .{ -24, -96 }, .towards = .{ -200, -40 }, .pitch = -2, .path = "out/vista.bmp" },
        .{ .at = .{ -24, -96 }, .towards = .{ -200, -40 }, .pitch = -2, .hour = 13, .path = "out/noon.bmp" },
        .{ .at = .{ -24, -96 }, .towards = .{ -110, -46 }, .pitch = 4, .hour = 19, .path = "out/dusk.bmp" },
        .{ .at = .{ 0, 0 }, .towards = .{ 0, -10 }, .pitch = -8, .hour = 0.5, .path = "out/night.bmp" },
        // the morning sun through the old blossom tree on the hill, from a little above the ground
        .{ .at = .{ 17.4, -21.5 }, .towards = .{ 25.8, -26.9 }, .pitch = 6, .eye = 3.2, .path = "out/hero.bmp" },
        .{ .at = .{ 208, -36 }, .towards = .{ 224, -52 }, .pitch = 0, .hour = 9, .path = "out/wood.bmp" },
    };
    const World = struct {
        game: *Game,
        input: Input,
        fn next(self: *@This(), _: usize) !render.Scene {
            try self.game.update(self.input);
            return self.game.scene();
        }
    };
    for (spots) |spot| {
        var input: Input = .{};
        const yaw = std.math.atan2(-(spot.towards[0] - spot.at[0]), -(spot.towards[1] - spot.at[1]));
        const half = std.math.degreesToRadians(spot.pitch) / 2.0;
        input.head = .{ .position = .{ 0, spot.eye, 0 }, .rotation = .{ @sin(half), 0, 0, @cos(half) } };
        game.rig = .{ spot.at[0], 0, spot.at[1] };
        game.rig_yaw = yaw;
        game.feet = terrain.height(spot.at[0], spot.at[1]);
        game.hour = spot.hour;
        game.clock_running = false;
        for (0..3) |_| try game.update(input);
        var views: [2]gr.View = undefined;
        for (&views, [_]f32{ -half_ipd, half_ipd }) |*view, x|
            view.* = .{ .pose = .{ .orientation = input.head.rotation, .position = .{ x, spot.eye, 0 } }, .fov = fov };
        const scene = try game.scene();
        try renderer.prepare(&scene);
        try renderer.draw(targets[0], views[0], &scene);
        try save(io, gpa, ctx, targets[0], spot.path);
        var world: World = .{ .game = game, .input = input };
        try measure(io, ctx, renderer, &world, targets, views, spot.path);
    }
    try timeClock(io, gpa, ctx, renderer, game, targets, fov);
    if (!physics) return;
    const ticks = 1200;
    var worst: f64 = 0;
    var total: f64 = 0;
    for (0..ticks) |_| {
        const before = std.Io.Clock.awake.now(io);
        game.wakeAll();
        game.sim.world.step();
        const ms = @as(f64, @floatFromInt(before.durationTo(std.Io.Clock.awake.now(io)).nanoseconds)) / 1e6;
        total += ms;
        worst = @max(worst, ms);
    }
    std.debug.print("physics on the land, all awake: {d:.3} ms per tick, worst {d:.3} ms\n", .{ total / ticks, worst });
}

/// A dusk run through in a few seconds, for what a moving sun costs.
fn timeClock(io: std.Io, gpa: std.mem.Allocator, ctx: *gr.Context, renderer: *render.Renderer, game: *Game, targets: [2]*gr.Target, fov: [4]f32) !void {
    var views: [2]gr.View = undefined;
    for (&views, [_]f32{ -half_ipd, half_ipd }) |*view, x| view.* = standing(x, fov);
    const frames = 1440;
    var worst: render.GpuTime = .{};
    var refreshes: [frames]f32 = undefined;
    var shadow_total: f32 = 0;
    var total: f32 = 0;
    game.clock_running = false;
    for (0..frames + 8) |i| {
        // an hour a second at 120 fps
        game.hour = 17 + @as(f32, @floatFromInt(i)) / 120;
        const scene = try game.scene();
        try renderer.prepare(&scene);
        for (targets, views) |target, view| try renderer.draw(target, view, &scene);
        gr.gr_wait_idle(ctx);
        // the first frames refresh all at once
        if (i < 8) continue;
        const gpu = renderer.gpuTime();
        refreshes[i - 8] = gpu.shadow_ms;
        worst.shadow_ms = @max(worst.shadow_ms, gpu.shadow_ms);
        worst.views_ms = @max(worst.views_ms, gpu.views_ms);
        shadow_total += gpu.shadow_ms;
        total += gpu.total();
    }
    std.mem.sort(f32, &refreshes, {}, std.sort.asc(f32));
    std.debug.print("17:00 to 05:00 at an hour a second: average frame {d:.2} ms of it refresh {d:.2}; refresh in 99 of 100 frames {d:.2}, worst {d:.2}; worst views {d:.2}\n", .{ total / frames, shadow_total / frames, refreshes[frames * 99 / 100], worst.shadow_ms, worst.views_ms });
    try save(io, gpa, ctx, targets[0], "out/clock.bmp");
}

/// The asset browser open on each kind of entry, the right ray on a card.
fn lookAtBrowser(io: std.Io, gpa: std.mem.Allocator, ctx: *gr.Context, renderer: *render.Renderer, game: *Game, targets: [2]*gr.Target, views: [2]gr.View) !void {
    var input = onlooker();
    try game.update(input);
    // a few blueprints of the starter world: each vehicle by its seat, and the house
    var seats: [3]u32 = undefined;
    var seat_count: usize = 0;
    var wall: u32 = 0;
    for (game.doc.parts.items) |p| {
        if (p.kind == .wall) wall = p.id;
        if (p.kind == .seat and seat_count < seats.len) {
            seats[seat_count] = p.id;
            seat_count += 1;
        }
    }
    if (wall != 0) try blueprint.capture(game, wall);
    for (seats[0..seat_count]) |id| try blueprint.capture(game, id);
    const before = std.Io.Clock.awake.now(io);
    try menu.run(game, .assets);
    std.debug.print("browser first opened in {d:.1} ms\n", .{@as(f64, @floatFromInt(before.durationTo(std.Io.Clock.awake.now(io)).nanoseconds)) / 1e6});
    const shown = [_]struct { category: browser.Category, slot: usize, path: []const u8 }{
        .{ .category = .materials, .slot = 2, .path = "out/browser.bmp" },
        .{ .category = .parts, .slot = 4, .path = "out/browser-parts.bmp" },
        .{ .category = .machines, .slot = 0, .path = "out/browser-machines.bmp" },
        .{ .category = .building, .slot = 8, .path = "out/browser-build.bmp" },
        .{ .category = .blueprints, .slot = 0, .path = "out/browser-blueprints.bmp" },
    };
    for (shown) |s| {
        game.browser.category = s.category;
        const hand = &input.hands[input_mod.right];
        const target = game.browser.point(game, .{ .card = s.slot });
        const aim = v.fromTo(.{ 0, 0, -1 }, v.sub(target, v.apply(game.worldFromStage(), hand.aim.position)));
        hand.aim.rotation = v.mul(v.conj(game.worldFromStage().rotation), aim);
        for (0..2) |_| try game.update(input);
        const scene = try game.scene();
        try renderer.prepare(&scene);
        try renderer.draw(targets[0], views[0], &scene);
        try save(io, gpa, ctx, targets[0], s.path);
    }
    const Open = struct {
        game: *Game,
        input: Input,
        fn next(self: *@This(), _: usize) !render.Scene {
            try self.game.update(self.input);
            return self.game.scene();
        }
    };
    var open: Open = .{ .game = game, .input = input };
    try measure(io, ctx, renderer, &open, targets, views, "browser open");

    // the ghost of the newest blueprint, the ray on the floor ahead
    try game.browser.pick(game, .{ .blueprint = game.library.items.items[0].number });
    game.browser.open = false;
    const hand = &input.hands[input_mod.right];
    const aim = v.fromTo(.{ 0, 0, -1 }, v.sub(.{ -1.7, 0, -2.2 }, v.apply(game.worldFromStage(), hand.aim.position)));
    hand.aim.rotation = v.mul(v.conj(game.worldFromStage().rotation), aim);
    for (0..2) |_| try game.update(input);
    const scene = try game.scene();
    try renderer.prepare(&scene);
    try renderer.draw(targets[0], views[0], &scene);
    try save(io, gpa, ctx, targets[0], "out/blueprint-ghost.bmp");
}

/// Angled cuts, holes, the trashcan and the grinder's preview close up, then a yard full of cut parts.
fn lookAtBench(io: std.Io, gpa: std.mem.Allocator, ctx: *gr.Context, renderer: *render.Renderer, targets: [2]*gr.Target, views: [2]gr.View) !void {
    const game = try Game.init(gpa, io, .{ .starter = false, .frozen = true });
    defer game.deinit();
    game.help = false;
    _ = try starter.add(game, .block, .{ 0, 0.8, -1 }, .{ .size = .{ 1.8, 0.06, 0.8 }, .material = .concrete, .pinned = true });
    const beam = try starter.add(game, .beam, .{ -0.3, 0.88, -0.85 }, .{ .size = .{ 0.9, 0.1, 0.1 } });
    const plate = try starter.add(game, .plate, .{ 0.25, 0.845, -1.15 }, .{ .size = .{ 0.7, 0.03, 0.4 } });
    const block = try starter.add(game, .block, .{ -0.55, 0.93, -1.2 }, .{});
    _ = try starter.add(game, .trashcan, .{ 0.62, 0.99, -0.95 }, .{ .size = .{ 0.22, 0.32, 0.22 } });
    const whole = try starter.add(game, .beam, .{ 0.2, 0.88, -0.75 }, .{ .size = .{ 0.6, 0.1, 0.1 } });
    try game.sync();
    const slant = v.normalize(.{ 1, 0, 1 });
    try shop.cut(game, beam, slant, 0.1);
    game.doc.parts.items[game.doc.parts.items.len - 1].position[0] += 0.07;
    try shop.cut(game, block, v.normalize(.{ 1, 1, 0.4 }), 0.03);
    game.doc.parts.items[game.doc.parts.items.len - 1].position[1] += 0.08;
    var drilled = game.doc.part(plate).?.*;
    drilled = try solid.drill(drilled, 1, .{ -0.2, 0, 0 }, 0.05);
    drilled = try solid.drill(drilled, 1, .{ 0, 0, 0.05 }, 0.021);
    drilled = try solid.drill(drilled, 1, .{ 0.2, 0, -0.06 }, 0.08);
    game.doc.part(plate).?.* = drilled;
    game.doc.part(beam).?.* = try solid.drill(game.doc.part(beam).?.*, 1, .{ 0, 0, 0 }, 0.021);
    for (game.doc.parts.items) |*p| p.version += 1;
    try game.sync();
    try menu.run(game, .{ .tool = .cut });
    var input = onlooker();
    const half_pitch = std.math.degreesToRadians(-38.0) / 2.0;
    input.head.rotation = .{ @sin(half_pitch), 0, 0, @cos(half_pitch) };
    input.head.position = .{ 0, 1.55, -0.25 };
    input.hands[input_mod.left].grip.position = .{ -0.6, 0.9, -0.3 };
    for (0..2) |_| try game.update(input);
    // the grinder held so that the cut is a mitre
    const hand = &input.hands[input_mod.right];
    hand.aim.position = .{ 0.65, 1.35, -0.4 };
    hand.grip.position = hand.aim.position;
    const at = game.doc.part(whole).?.position;
    const towards = v.sub(v.add(at, .{ -0.05, 0.05, 0 }), v.apply(game.worldFromStage(), hand.aim.position));
    hand.aim.rotation = v.mul(v.conj(game.worldFromStage().rotation), v.fromTo(.{ 0, 0, -1 }, towards));
    for (0..3) |_| try game.update(input);
    const scene = try game.scene();
    try renderer.prepare(&scene);
    var view = standing(0, symmetricFov(std.math.degreesToRadians(65.0), targets[0]));
    view.pose = .{ .position = input.head.position, .orientation = input.head.rotation };
    try renderer.draw(targets[0], view, &scene);
    try save(io, gpa, ctx, targets[0], "out/cuts.bmp");

    // chamfers on a painted beam, a steel block and a sheet, and the grinder dragging one more
    try game.newWorld();
    game.doc.clear(gpa);
    const bar = try starter.add(game, .beam, .{ -0.12, 1, -0.85 }, .{ .size = .{ 0.4, 0.1, 0.1 }, .pinned = true });
    const cube = try starter.add(game, .block, .{ 0.25, 1, -0.9 }, .{ .size = .{ 0.16, 0.16, 0.16 }, .material = .steel, .pinned = true });
    const thin = try starter.add(game, .plate, .{ 0.02, 0.87, -0.72 }, .{ .size = .{ 0.4, 0.012, 0.16 }, .pinned = true });
    game.doc.part(bar).?.paint = 3;
    try game.sync();
    for ([_]struct { u32, v.Vec3, v.Vec3, f32 }{
        .{ bar, .{ 0, 0.05, 0.05 }, .{ 0, 1, 0 }, 0.02 },
        .{ bar, .{ 0.2, 0.05, 0 }, .{ 0, 1, 0 }, 0.02 },
        .{ cube, .{ 0, 0.08, 0.08 }, .{ 0, 1, 0 }, 0.03 },
        .{ cube, .{ 0.08, 0.08, 0 }, .{ 0, 1, 0 }, 0.03 },
        .{ cube, .{ 0.08, 0, 0.08 }, .{ 0, 0, 1 }, 0.03 },
        .{ cube, .{ 0, 0.08, 0.05 }, .{ 0, 1, 0 }, 0.01 },
        .{ thin, .{ 0, 0.006, 0.08 }, .{ 0, 1, 0 }, 0.008 },
    }) |b| {
        const edge = solid.edgeAt(game.doc.part(b[0]).?.*, b[1], b[2], null) orelse return error.NoEdge;
        try shop.bevel(game, b[0], edge, b[3]);
    }
    input.head.position = .{ 0.12, 1.32, -0.42 };
    hand.aim.position = .{ 0.36, 1.2, -0.45 };
    hand.grip.position = hand.aim.position;
    for (0..2) |_| try game.update(input);
    const rim = v.sub(.{ -0.12, 1.05, -0.89 }, v.apply(game.worldFromStage(), hand.aim.position));
    hand.aim.rotation = v.mul(v.conj(game.worldFromStage().rotation), v.fromTo(.{ 0, 0, -1 }, rim));
    for (0..2) |_| try game.update(input);
    hand.trigger = 1;
    game.message_until = 0;
    for (0..90) |_| try game.update(input);
    const bevelled = try game.scene();
    try renderer.prepare(&bevelled);
    view.pose = .{ .position = input.head.position, .orientation = input.head.rotation };
    try renderer.draw(targets[0], view, &bevelled);
    try save(io, gpa, ctx, targets[0], "out/bevel.bmp");

    try game.newWorld();
    for (0..300) |i| {
        const x = @as(f32, @floatFromInt(i % 20)) * 0.3 - 3;
        const z = -3 - @as(f32, @floatFromInt(i / 20)) * 0.3;
        const id = try starter.add(game, .beam, .{ x, 0.6, z }, .{ .size = .{ 0.25, 0.08, 0.08 } });
        const p = game.doc.part(id).?;
        // every one of its own shape, the worst case for batching
        const step = @as(f32, @floatFromInt(i)) * 0.0001;
        p.* = try solid.drill(p.*, 1, .{ -0.05 + step, 0, 0 }, 0.02);
        p.* = (try solid.split(p.*, slant, 0.05)).pieces[0];
    }
    try game.sync();
    const Yard = struct {
        game: *Game,
        input: Input,
        fn next(self: *@This(), _: usize) !render.Scene {
            try self.game.update(self.input);
            return self.game.scene();
        }
    };
    var yard: Yard = .{ .game = game, .input = onlooker() };
    try measure(io, ctx, renderer, &yard, targets, views, "300 cut and drilled parts");
}

/// Sheets with sprayed paint and decals, the spray can at work with its palette, then a painted yard.
fn lookAtPaint(io: std.Io, gpa: std.mem.Allocator, ctx: *gr.Context, renderer: *render.Renderer, targets: [2]*gr.Target, views: [2]gr.View) !void {
    const game = try Game.init(gpa, io, .{ .starter = false, .frozen = true });
    defer game.deinit();
    game.help = false;
    const upright = v.axisAngle(.{ 1, 0, 0 }, std.math.pi / 2.0);
    var boards: [3]u32 = undefined;
    for (&boards, [_]usize{ 1, 3, 5 }, [_]f32{ -1.45, 0.02, 1.25 }, [_]f32{ 1.3, 1.3, 1.3 }) |*id, sheet, x, y| {
        var p = model.Part.sheet(sheet, .{ x, y, -2.1 });
        p.size = .{ 1.3, p.size[1], 1.1 };
        p.rotation = upright;
        p.pinned = true;
        id.* = try game.doc.addPart(gpa, p);
    }
    _ = try starter.add(game, .pipe, .{ -0.45, 0.85, -1.35 }, .{ .size = .{ 0.16, 0.5, 0.16 }, .pinned = true });
    var glass = model.Part.sheet(6, .{ 0.75, 0.75, -1.5 });
    glass.size = .{ 0.5, glass.size[1], 0.4 };
    glass.rotation = upright;
    glass.pinned = true;
    const pane = try game.doc.addPart(gpa, glass);
    try game.sync();
    // the sheet stood on edge shows its top face: across is x, up is -z
    const face = 2;
    const decals = [_]struct { board: u32, shape: u8, color: u8, u: f32, v: f32, angle: f32 = 0, size: f32 }{
        .{ .board = 0, .shape = 0, .color = 6, .u = -0.4, .v = 0.1, .size = 0.22 },
        .{ .board = 0, .shape = 1, .color = 5, .u = 0.05, .v = 0.3, .angle = -0.6, .size = 0.17 },
        .{ .board = 0, .shape = 2, .color = 3, .u = 0.42, .v = 0.3, .size = 0.17 },
        .{ .board = 0, .shape = 3, .color = 2, .u = -0.05, .v = -0.25, .size = 0.28 },
        .{ .board = 0, .shape = 4, .color = 3, .u = 0.43, .v = -0.3, .size = 0.18 },
        .{ .board = 1, .shape = 5, .color = 7, .u = -0.4, .v = 0.3, .size = 0.18 },
        .{ .board = 1, .shape = 6, .color = 1, .u = 0, .v = 0.3, .size = 0.18 },
        .{ .board = 1, .shape = 'G', .color = 7, .u = -0.3, .v = -0.2, .size = 0.2 },
        .{ .board = 1, .shape = '4', .color = 14, .u = 0.05, .v = -0.2, .angle = 0.3, .size = 0.2 },
        .{ .board = 1, .shape = '2', .color = 5, .u = 0.35, .v = -0.2, .size = 0.2 },
    };
    for (decals) |d| try game.doc.layers.stick(gpa, .{ .part = boards[d.board], .shape = d.shape, .face = face, .color = d.color, .u = d.u, .v = d.v, .angle = d.angle, .size = d.size });
    // strokes of the can across the metal, the pipe and the pane
    const metal = game.doc.part(boards[2]).?.*;
    for (0..60) |i| {
        const t = @as(f32, @floatFromInt(i)) / 59;
        const at: v.Vec3 = .{ -0.5 + t, 0, 0.3 * @sin(t * 7) };
        for ([_]struct { u8, f32 }{ .{ 1, -0.12 }, .{ 15, 0.14 } }) |line| {
            _ = try paint.spray(gpa, &game.doc.layers, metal, v.add(at, .{ 0, metal.size[1] / 2, line[1] }), .{ 0, 1, 0 }, .{ 0, -1, 0 }, 0.09, line[0], 9);
        }
    }
    const pipe = game.doc.parts.items[3];
    _ = try paint.spray(gpa, &game.doc.layers, pipe, .{ 0.04, 0.05, 0.07 }, .{ 0.5, 0, 1 }, .{ -0.3, 0, -1 }, 0.16, 4, 15);
    _ = try paint.spray(gpa, &game.doc.layers, game.doc.part(pane).?.*, .{ 0, 0.002, 0 }, .{ 0, 1, 0 }, .{ 0, -1, 0 }, 0.18, 13, 15);

    var input = onlooker();
    input.head.position = .{ 0, 1.5, 0 };
    input.hands[input_mod.left].grip.position = .{ -0.34, 1.0, -0.55 };
    try menu.run(game, .{ .tool = .spray });
    const hand = &input.hands[input_mod.right];
    hand.aim.position = .{ 0.28, 1.15, -0.5 };
    hand.grip.position = hand.aim.position;
    for (0..2) |_| try game.update(input);
    const towards = v.sub(.{ 1.05, 1.0, -2.09 }, v.apply(game.worldFromStage(), hand.aim.position));
    hand.aim.rotation = v.mul(v.conj(game.worldFromStage().rotation), v.fromTo(.{ 0, 0, -1 }, towards));
    hand.trigger = 1;
    for (0..40) |_| {
        try game.update(input);
        _ = try game.scene();
    }
    const scene = try game.scene();
    try renderer.prepare(&scene);
    var view = standing(0, symmetricFov(std.math.degreesToRadians(80.0), targets[0]));
    view.pose = .{ .position = input.head.position, .orientation = input.head.rotation };
    try renderer.draw(targets[0], view, &scene);
    try save(io, gpa, ctx, targets[0], "out/paint.bmp");

    // the decal gun, its ghost on the middle board
    hand.trigger = 0;
    try menu.run(game, .{ .tool = .decal });
    game.state.spray.shape = 2;
    game.state.spray.color = 1;
    const spot = v.sub(.{ 0.3, 0.95, -2.09 }, v.apply(game.worldFromStage(), hand.aim.position));
    hand.aim.rotation = v.mul(v.conj(game.worldFromStage().rotation), v.fromTo(.{ 0, 0, -1 }, spot));
    for (0..3) |_| try game.update(input);
    const stuck = try game.scene();
    try renderer.prepare(&stuck);
    try renderer.draw(targets[0], view, &stuck);
    try save(io, gpa, ctx, targets[0], "out/decal.bmp");

    // the worst case: walls all about with every texel used
    try game.newWorld();
    var i: usize = 0;
    while (game.doc.layers.texels + 40000 < paint.max_texels) : (i += 1) {
        const x = @as(f32, @floatFromInt(i % 5)) * 2 - 4;
        const z = -2 - @as(f32, @floatFromInt(i / 5)) * 1.2;
        const id = try starter.add(game, .block, .{ x, 1.2, z }, .{ .size = .{ 1.9, 1.9, 0.05 }, .pinned = true });
        const p = game.doc.part(id).?.*;
        _ = try paint.spray(gpa, &game.doc.layers, p, .{ 0, 0, 0.025 }, .{ 0, 0, 1 }, .{ 0, 0, -1 }, 1.2, @intCast(1 + i % 7), 15);
        for (0..paint.decals_per_part) |d| {
            game.doc.layers.stick(gpa, .{ .part = id, .shape = @intCast(d % 7), .face = 4, .color = 7, .u = -0.7 + @as(f32, @floatFromInt(d % 4)) * 0.45, .v = -0.7 + @as(f32, @floatFromInt(d / 4)) * 0.45, .size = 0.2 }) catch break;
        }
    }
    try game.sync();
    const Yard = struct {
        game: *Game,
        input: Input,
        fn next(self: *@This(), _: usize) !render.Scene {
            try self.game.update(self.input);
            return self.game.scene();
        }
    };
    var yard: Yard = .{ .game = game, .input = onlooker() };
    try measure(io, ctx, renderer, &yard, targets, views, "painted yard, paint buffer full");
    try save(io, gpa, ctx, targets[0], "out/paint-yard.bmp");
}

/// One belt over three pulleys and an idler on its back, a crossed one, and a third being strung.
fn lookAtBelts(io: std.Io, gpa: std.mem.Allocator, ctx: *gr.Context, renderer: *render.Renderer, targets: [2]*gr.Target, views: [2]gr.View) !void {
    const game = try Game.init(gpa, io, .{ .starter = false, .frozen = true });
    defer game.deinit();
    game.help = false;
    const facing = v.axisAngle(.{ 1, 0, 0 }, std.math.pi / 2.0);
    const front: v.Vec3 = .{ 0, 0, 1 };
    const board = try starter.add(game, .block, .{ 0, 1.3, -2 }, .{ .size = .{ 2.4, 1.3, 0.05 }, .pinned = true });
    const wheels = [_]struct { x: f32, y: f32, d: f32 }{
        .{ .x = -0.95, .y = 1.0, .d = 0.3 }, .{ .x = -0.15, .y = 0.95, .d = 0.16 }, .{ .x = -0.2, .y = 1.65, .d = 0.44 }, .{ .x = -0.6, .y = 1.2, .d = 0.14 },
        .{ .x = 0.35, .y = 1.6, .d = 0.3 },  .{ .x = 0.9, .y = 1.6, .d = 0.18 },   .{ .x = 0.35, .y = 1.05, .d = 0.2 },  .{ .x = 0.9, .y = 1.0, .d = 0.28 },
    };
    var picks: [wheels.len]belt.Pulley = undefined;
    for (wheels, &picks) |w, *pick| {
        const at: v.Vec3 = .{ w.x, w.y, -1.9 };
        const id = try starter.add(game, .pulley, at, .{ .size = .{ w.d, 0.05, w.d }, .rotation = facing });
        try game.sync();
        _ = try game_tools.connect(game, .hinge, .{ .part = board, .point = at, .normal = front }, .{ .part = id, .point = at, .normal = front });
        pick.* = .{ .part = id, .point = at, .normal = front };
    }
    _ = try belt.insert(&game.doc, gpa, belt.draft(&game.doc, picks[0..4], 0));
    _ = try belt.insert(&game.doc, gpa, belt.draft(&game.doc, picks[4..6], 2));
    try game.sync();
    var input = onlooker();
    input.head.position = .{ 0, 1.4, -0.35 };
    input.head.rotation = .{ 0, 0, 0, 1 };
    try menu.run(game, .{ .joint = .belt });
    game.state.pulleys[0] = picks[6];
    game.state.pulley_count = 1;
    const hand = &input.hands[input_mod.right];
    hand.aim.position = .{ 0.45, 1.1, -0.6 };
    hand.grip.position = hand.aim.position;
    for (0..2) |_| try game.update(input);
    const towards = v.sub(.{ 0.9, 1.0, -1.875 }, v.apply(game.worldFromStage(), hand.aim.position));
    hand.aim.rotation = v.mul(v.conj(game.worldFromStage().rotation), v.fromTo(.{ 0, 0, -1 }, towards));
    for (0..3) |_| try game.update(input);
    var view = standing(0, symmetricFov(std.math.degreesToRadians(75.0), targets[0]));
    view.pose = .{ .position = input.head.position, .orientation = input.head.rotation };
    const World = struct {
        game: *Game,
        input: Input,
        fn next(self: *@This(), _: usize) !render.Scene {
            try self.game.update(self.input);
            return self.game.scene();
        }
    };
    var world: World = .{ .game = game, .input = input };
    const scene = try world.next(0);
    try renderer.prepare(&scene);
    try renderer.draw(targets[0], view, &scene);
    try save(io, gpa, ctx, targets[0], "out/belts.bmp");
    try measure(io, ctx, renderer, &world, targets, views, "belts");
}

/// Each kind of gear, then the shape tool on a helical gear and on a beam.
fn lookAtGears(io: std.Io, gpa: std.mem.Allocator, ctx: *gr.Context, renderer: *render.Renderer, targets: [2]*gr.Target, views: [2]gr.View) !void {
    const game = try Game.init(gpa, io, .{ .starter = false, .frozen = true });
    defer game.deinit();
    game.help = false;
    const facing = v.axisAngle(.{ 1, 0, 0 }, std.math.pi / 2.0);
    const askew = v.mul(v.axisAngle(.{ 0, 1, 0 }, 0.5), v.axisAngle(.{ 1, 0, 0 }, 1.1));
    const wheels = [_]struct { x: f32, d: f32, form: model.Gear, angle: i8 }{
        .{ .x = -0.75, .d = 0.3, .form = .spur, .angle = 0 },
        .{ .x = -0.35, .d = 0.3, .form = .spur, .angle = 25 },
        .{ .x = 0.05, .d = 0.3, .form = .bevel, .angle = 0 },
        .{ .x = 0.5, .d = 0.405, .form = .ring, .angle = 0 },
    };
    var ids: [wheels.len]u32 = undefined;
    for (wheels, &ids) |w, *id| {
        id.* = try starter.add(game, .gear, .{ w.x, 1.35, -1.4 }, .{ .size = .{ w.d, 0.08, w.d }, .rotation = if (w.form == .bevel) askew else facing });
        const p = game.doc.part(id.*).?;
        p.gear = w.form;
        p.angle = w.angle;
        gear.refresh(p);
    }
    _ = try starter.add(game, .rack, .{ -0.35, 0.95, -1.4 }, .{ .size = .{ 0.6, 0.06, 0.06 } });
    _ = try starter.add(game, .worm, .{ 0.3, 0.95, -1.4 }, .{ .size = .{ 0.09, 0.3, 0.09 }, .rotation = v.axisAngle(.{ 0, 0, 1 }, std.math.pi / 2.0) });
    const beam = try starter.add(game, .beam, .{ 0.3, 0.75, -1.4 }, .{});
    try game.sync();
    var input = onlooker();
    input.head = .{ .position = .{ 0, 1.4, -0.35 } };
    for (0..3) |_| try game.update(input);
    var view = standing(0, symmetricFov(std.math.degreesToRadians(85.0), targets[0]));
    view.pose = .{ .position = input.head.position, .orientation = input.head.rotation };
    const World = struct {
        game: *Game,
        input: Input,
        fn next(self: *@This(), _: usize) !render.Scene {
            try self.game.update(self.input);
            return self.game.scene();
        }
    };
    var world: World = .{ .game = game, .input = input };
    const shots = [_]struct { id: u32, path: []const u8 }{
        .{ .id = 0, .path = "out/gears.bmp" },
        .{ .id = ids[1], .path = "out/gizmo-gear.bmp" },
        .{ .id = beam, .path = "out/gizmo-beam.bmp" },
    };
    for (shots) |shot| {
        if (shot.id != 0) {
            try menu.run(game, .{ .tool = .shape });
            gizmo.select(game, shot.id, 0);
            var buffer: [6]gizmo.Handle = undefined;
            const handle = gizmo.handles(game, &buffer)[0];
            const hand = &world.input.hands[input_mod.right];
            hand.aim.position = .{ 0.2, 1.1, -0.6 };
            hand.grip.position = hand.aim.position;
            for (0..2) |_| try game.update(world.input);
            const towards = v.sub(handle.at, v.apply(game.worldFromStage(), hand.aim.position));
            hand.aim.rotation = v.mul(v.conj(game.worldFromStage().rotation), v.fromTo(.{ 0, 0, -1 }, towards));
            for (0..3) |_| try game.update(world.input);
        }
        const scene = try world.next(0);
        try renderer.prepare(&scene);
        try renderer.draw(targets[0], view, &scene);
        try save(io, gpa, ctx, targets[0], shot.path);
        try measure(io, ctx, renderer, &world, targets, views, shot.path);
    }
}

/// Steps of the tutorial on its TV, with the marker.
fn lookAtTutorial(io: std.Io, gpa: std.mem.Allocator, ctx: *gr.Context, renderer: *render.Renderer, targets: [2]*gr.Target, views: [2]gr.View) !void {
    const World = struct {
        game: *Game,
        input: Input,
        fn next(self: *@This(), _: usize) !render.Scene {
            try self.game.update(self.input);
            return self.game.scene();
        }
    };
    const shots = [_]struct { step: usize, path: []const u8 }{
        .{ .step = 5, .path = "out/tutorial-grab.bmp" },
        .{ .step = 18, .path = "out/tutorial.bmp" },
    };
    for (shots) |shot| {
        const game = try Game.init(gpa, io, .{ .starter = false, .frozen = true });
        defer game.deinit();
        game.lesson = try gpa.create(tutorial.Level);
        game.lesson.?.* = .{};
        try tutorial.begin(game, shot.step);
        var input = onlooker();
        const half_pitch = std.math.degreesToRadians(-24.0) / 2.0;
        input.head.rotation = .{ @sin(half_pitch), 0, 0, @cos(half_pitch) };
        for (0..3) |_| try game.update(input);
        const scene = try game.scene();
        try renderer.prepare(&scene);
        var view = standing(0, symmetricFov(std.math.degreesToRadians(80.0), targets[0]));
        view.pose = .{ .position = input.head.position, .orientation = input.head.rotation };
        try renderer.draw(targets[0], view, &scene);
        try save(io, gpa, ctx, targets[0], shot.path);
        var world: World = .{ .game = game, .input = input };
        try measure(io, ctx, renderer, &world, targets, views, shot.path);
    }
}

/// The shop, the ring of tools, the wrist and a hint card, each close to as the headset would show it.
fn lookAtPanels(io: std.Io, gpa: std.mem.Allocator, ctx: *gr.Context, renderer: *render.Renderer, targets: [2]*gr.Target, fov: [4]f32) !void {
    const World = struct {
        game: *Game,
        input: Input,
        fn next(self: *@This(), _: usize) !render.Scene {
            try self.game.update(self.input);
            return self.game.scene();
        }

        fn frames(self: *@This(), n: usize) !void {
            for (0..n) |i| _ = try self.next(i);
        }
        fn look(self: *@This(), pitch: f32) void {
            const half = std.math.degreesToRadians(pitch) / 2.0;
            self.input.head.rotation = .{ @sin(half), 0, 0, @cos(half) };
        }
        fn aim(self: *@This(), hand: usize, target: v.Vec3) void {
            const h = &self.input.hands[hand];
            const to = v.sub(target, v.apply(self.game.worldFromStage(), h.aim.position));
            h.aim.rotation = v.mul(v.conj(self.game.worldFromStage().rotation), v.fromTo(.{ 0, 0, -1 }, to));
        }
    };
    const Shot = struct {
        fn take(i: std.Io, a: std.mem.Allocator, c: *gr.Context, r: *render.Renderer, world: *World, both: [2]*gr.Target, angle: [4]f32, path: []const u8) !void {
            const scene = try world.next(0);
            try r.prepare(&scene);
            var view = standing(0, angle);
            view.pose = .{ .position = world.input.head.position, .orientation = world.input.head.rotation };
            try r.draw(both[0], view, &scene);
            try save(i, a, c, both[0], path);
        }
    };
    const game = try Game.init(gpa, io, .{});
    defer game.deinit();
    game.help = false;
    var world: World = .{ .game = game, .input = onlooker() };
    try world.frames(3);
    const hands = &world.input.hands;
    const narrow = symmetricFov(std.math.degreesToRadians(70.0), targets[0]);

    // the shop by the left chord, the right ray on a card
    hands[input_mod.left].trigger = 1;
    hands[input_mod.left].squeeze = 1;
    try world.frames(2);
    hands[input_mod.left].trigger = 0;
    hands[input_mod.left].squeeze = 0;
    game.browser.category = .parts;
    world.look(-10);
    world.aim(input_mod.right, game.browser.point(game, .{ .card = 4 }));
    try world.frames(2);
    try Shot.take(io, gpa, ctx, renderer, &world, targets, narrow, "out/shop.bmp");
    const views = [2]gr.View{ standing(-half_ipd, fov), standing(half_ipd, fov) };
    try measure(io, ctx, renderer, &world, targets, views, "shop open");

    // a slab and a post through the shop, which must stay whole over them
    const pose = game.browser.geometry(game).pose;
    const slab = try starter.add(game, .block, v.apply(pose, .{ -0.2, -0.12, 0 }), .{ .size = .{ 0.3, 0.1, 0.5 }, .paint = 3, .pinned = true });
    const post = try starter.add(game, .beam, v.apply(pose, .{ 0.16, 0, 0.12 }), .{ .size = .{ 0.06, 0.7, 0.06 }, .paint = 6, .pinned = true });
    const dark = try starter.add(game, .block, v.apply(pose, .{ 0.02, 0.02, -0.08 }), .{ .size = .{ 0.24, 0.3, 0.05 }, .paint = 7, .pinned = true });
    try game.sync();
    try world.frames(2);
    try Shot.take(io, gpa, ctx, renderer, &world, targets, narrow, "out/through.bmp");
    try game.deletePart(slab);
    try game.deletePart(post);
    try game.deletePart(dark);
    try game.sync();
    game.browser.open = false;

    // the ring by the right chord, the hand moved to Join
    hands[input_mod.right].grip.position = .{ 0.12, 1.22, -0.45 };
    hands[input_mod.right].aim.position = hands[input_mod.right].grip.position;
    world.look(-22);
    hands[input_mod.right].trigger = 1;
    hands[input_mod.right].squeeze = 1;
    try world.frames(2);
    hands[input_mod.right].grip.position = v.add(hands[input_mod.right].grip.position, .{ 0, 0.105, 0 });
    try world.frames(2);
    // on past the middle of the opened group to a tool in it
    hands[input_mod.right].grip.position = v.add(hands[input_mod.right].grip.position, .{ 0.05, 0.02, 0 });
    try world.frames(2);
    try Shot.take(io, gpa, ctx, renderer, &world, targets, narrow, "out/ring.bmp");
    try measure(io, ctx, renderer, &world, targets, views, "ring open");
    hands[input_mod.right].trigger = 0;
    hands[input_mod.right].squeeze = 0;
    try world.frames(3);

    // the left hand's ring with the materials open
    const resting = hands[input_mod.left];
    hands[input_mod.left].grip.position = .{ -0.02, 1.22, -0.45 };
    hands[input_mod.left].trigger = 1;
    hands[input_mod.left].squeeze = 1;
    try world.frames(2);
    try Shot.take(io, gpa, ctx, renderer, &world, targets, narrow, "out/build-ring.bmp");
    hands[input_mod.left].grip.position = v.add(hands[input_mod.left].grip.position, .{ 0, 0.105, 0 });
    try world.frames(2);
    try Shot.take(io, gpa, ctx, renderer, &world, targets, narrow, "out/build-ring-open.bmp");
    hands[input_mod.left] = resting;
    try world.frames(3);

    // the wrist, with the tool just taken
    hands[input_mod.left].grip.position = .{ -0.14, 1.2, -0.42 };
    world.look(-20);
    world.aim(input_mod.right, .{ 1.5, 0.5, -2 });
    try world.frames(3);
    try Shot.take(io, gpa, ctx, renderer, &world, targets, narrow, "out/status.bmp");

    // the menu and the list of modes
    hands[input_mod.left].primary = true;
    try world.frames(2);
    hands[input_mod.left].primary = false;
    game.menu.page = .look;
    try world.frames(2);
    world.aim(input_mod.right, game.menu.point(game, .{ .entry = .{ .paint = 4 } }).?);
    try world.frames(2);
    try Shot.take(io, gpa, ctx, renderer, &world, targets, narrow, "out/menu.bmp");
    game.menu.open = false;

    // the list of modes, from a held left trigger
    world.look(-16);
    hands[input_mod.left].grip.position = .{ -0.14, 1.2, -0.42 };
    hands[input_mod.left].aim.position = hands[input_mod.left].grip.position;
    game.tool = .weld;
    world.aim(input_mod.right, .{ 0.05, 1.25, -2 });
    try world.frames(2);
    hands[input_mod.left].trigger = 1;
    try world.frames(90);
    try Shot.take(io, gpa, ctx, renderer, &world, targets, narrow, "out/modes.bmp");
    hands[input_mod.left].trigger = 0;
    try world.frames(3);

    // the settings panel, as the app lays it over the game
    const canvas = try gpa.create(render.ui.Canvas);
    defer gpa.destroy(canvas);
    canvas.* = .{};
    canvas.begin(math.identity, Panel.width, Panel.height);
    const panel: Panel = .init(.{}, true);
    panel.render(.{ .display_hz = 120, .fps = 120, .gpu_ms = 2.9, .cpu_ms = 0.6, .runtime = "Offscreen" }, canvas);
    world.look(0);
    game.overlay = .{
        .pose = .{ .position = v.add(world.input.head.position, .{ 0, 0, -0.9 }) },
        .width = Panel.width,
        .height = Panel.height,
        .items = canvas.items[0..canvas.item_count],
    };
    try world.frames(1);
    try Shot.take(io, gpa, ctx, renderer, &world, targets, narrow, "out/settings.bmp");
    game.overlay = null;

    // a step of the tutorial on its TV
    const lesson = try Game.init(gpa, io, .{ .starter = false, .frozen = true });
    defer lesson.deinit();
    lesson.lesson = try gpa.create(tutorial.Level);
    lesson.lesson.?.* = .{};
    try tutorial.begin(lesson, 3);
    var class: World = .{ .game = lesson, .input = onlooker() };
    class.look(-14);
    try class.frames(3);
    class.aim(input_mod.right, lesson.card.point(.skip));
    try class.frames(2);
    try Shot.take(io, gpa, ctx, renderer, &class, targets, symmetricFov(std.math.degreesToRadians(60.0), targets[0]), "out/card.bmp");
}

/// Every tool close up, from the side and from over the shoulder, then tools in the hand.
fn lookAtTools(io: std.Io, gpa: std.mem.Allocator, ctx: *gr.Context, renderer: *render.Renderer, targets: [2]*gr.Target, views: [2]gr.View) !void {
    const game = try Game.init(gpa, io, .{ .starter = false, .frozen = true });
    defer game.deinit();
    game.help = false;
    const target = gr.gr_target_create(ctx, 2400, 2400) orelse return error.TargetFailed;
    defer gr.gr_target_destroy(target);
    var input = onlooker();
    input.head = .{ .position = .{ 0, 1.6, 0 } };
    for (&input.hands) |*hand| hand.tracked = false;
    try game.update(input);
    const sheets = [_]struct { turn: v.Quat, path: []const u8 }{
        .{ .turn = v.yaw(std.math.pi / 2.0), .path = "out/tools-side.bmp" },
        .{ .turn = v.mul(v.axisAngle(.{ 1, 0, 0 }, 0.5), v.yaw(0.65)), .path = "out/tools-back.bmp" },
        .{ .turn = v.mul(v.axisAngle(.{ 1, 0, 0 }, std.math.pi / 2.0), v.yaw(0.5)), .path = "out/tools-top.bmp" },
    };
    for (sheets) |sheet| {
        var scene = try game.scene();
        game.view.at(render.scene_types.mesh.box, .{ .position = .{ 0, 1.6, -1.9 } }, .{ 4, 4, 0.02 }, .{ .color = .{ 0.16, 0.17, 0.19, 1 }, .roughness = 0.9 });
        for (std.enums.values(ring.Kind), 0..) |kind, i| {
            const column: f32 = @floatFromInt(i % 4);
            const row: f32 = @floatFromInt(i / 4);
            // the middle of the tool goes to the middle of its cell
            const middle = v.scale(hud.tipOf(kind), 0.4);
            const scale: f32 = if (kind == .crowbar) 0.75 else 1;
            const cell: v.Vec3 = .{ (column - 1.5) * 0.36, 1.62 + (1.5 - row) * 0.37, -1.3 };
            const at = v.sub(cell, v.rotate(sheet.turn, v.scale(middle, scale)));
            hud.toolModel(game, kind, .{ .position = at, .rotation = sheet.turn }, scale, false);
        }
        scene.draws = game.view.draws.items;
        try renderer.prepare(&scene);
        var view = standing(0, symmetricFov(std.math.degreesToRadians(62.0), target));
        view.pose = .{ .position = input.head.position };
        try renderer.draw(target, view, &scene);
        try save(io, gpa, ctx, target, sheet.path);
    }

    // in the right hand, as the player sees it
    const shots = [_]struct { tool: game_tools.Tool, trigger: f32 = 0, path: []const u8 }{
        .{ .tool = .drill, .path = "out/held.bmp" },
        .{ .tool = .weld, .trigger = 1, .path = "out/held-welder.bmp" },
        .{ .tool = .cut, .path = "out/held-grinder.bmp" },
        .{ .tool = .pencil, .path = "out/held-pencil.bmp" },
        .{ .tool = .tape, .path = "out/held-tape.bmp" },
        .{ .tool = .protractor, .path = "out/held-angle.bmp" },
    };
    for (shots) |shot| {
        try menu.run(game, .{ .tool = shot.tool });
        input = onlooker();
        const half = std.math.degreesToRadians(-24.0) / 2.0;
        input.head = .{ .position = .{ 0, 1.55, 0 }, .rotation = .{ @sin(half), 0, 0, @cos(half) } };
        const hand = &input.hands[input_mod.right];
        hand.grip.position = .{ 0.17, 1.24, -0.42 };
        hand.aim.position = v.add(hand.grip.position, .{ 0, 0.03, -0.03 });
        hand.aim.rotation = v.fromTo(.{ 0, 0, -1 }, .{ -0.3, -0.12, -1 });
        for (0..2) |_| try game.update(input);
        hand.trigger = shot.trigger;
        // past the wait for a chord
        for (0..20) |_| {
            try game.update(input);
            _ = try game.scene();
        }
        const scene = try game.scene();
        try renderer.prepare(&scene);
        var view = standing(0, symmetricFov(std.math.degreesToRadians(70.0), target));
        view.pose = .{ .position = input.head.position, .orientation = input.head.rotation };
        try renderer.draw(target, view, &scene);
        try save(io, gpa, ctx, target, shot.path);
        const World = struct {
            game: *Game,
            input: Input,
            fn next(self: *@This(), _: usize) !render.Scene {
                try self.game.update(self.input);
                return self.game.scene();
            }
        };
        var world: World = .{ .game = game, .input = input };
        try measure(io, ctx, renderer, &world, targets, views, shot.path);
    }
}

/// One stereo frame at a time, waiting for the GPU, so the wall time bounds the GPU time.
fn measure(io: std.Io, ctx: *gr.Context, renderer: *render.Renderer, source: anytype, targets: [2]*gr.Target, views: [2]gr.View, name: []const u8) !void {
    const warmup = 20;
    const frames = 100;
    var shadow: f64 = 0;
    var both: f64 = 0;
    var wall: f64 = 0;
    var cpu: f64 = 0;
    var parts: [6]f64 = @splat(0);
    var instances: usize = 0;
    for (0..warmup + frames) |frame| {
        const before = std.Io.Clock.awake.now(io);
        const scene = try source.next(frame);
        instances = scene.draws.len;
        const start = std.Io.Clock.awake.now(io);
        try renderer.renderStereo(&scene, targets, views);
        gr.gr_wait_idle(ctx);
        if (frame < warmup) continue;
        cpu += @floatFromInt(before.durationTo(start).nanoseconds);
        wall += @floatFromInt(start.durationTo(std.Io.Clock.awake.now(io)).nanoseconds);
        const gpu = renderer.gpuTime();
        shadow += gpu.shadow_ms;
        both += gpu.views_ms;
        for (&parts, gpu.parts) |*sum, ms| sum.* += ms;
    }
    for (&parts) |*sum| sum.* /= frames;
    std.debug.print("  sky {d:.2}, near shadow {d:.2}, world {d:.2}, ssao {d:.2}, bloom {d:.2}, composite {d:.2} ms\n", .{ parts[0], parts[1], parts[2], parts[3], parts[4], parts[5] });
    std.debug.print("{s}: {d} instances, two eyes {d}x{d}: scene {d:.2} ms, shadow map {d:.2} ms, views {d:.2} ms; submit to idle {d:.2} ms\n", .{
        name, instances, eye_width, eye_height, cpu / frames / 1e6, shadow / frames, both / frames, wall / frames / 1e6,
    });
}

fn save(io: std.Io, gpa: std.mem.Allocator, ctx: *gr.Context, target: *gr.Target, path: []const u8) !void {
    var width: u32 = 0;
    var height: u32 = 0;
    gr.gr_target_size(target, &width, &height);
    const pixels = try gpa.alloc(u8, @as(usize, width) * height * 4);
    defer gpa.free(pixels);
    if (gr.gr_read(ctx, target, pixels.ptr) == 0) return error.ReadFailed;
    try std.Io.Dir.cwd().createDirPath(io, "out");
    try bmp.write(io, path, width, height, pixels);
    std.debug.print("wrote {s} ({d}x{d})\n", .{ path, width, height });
}
