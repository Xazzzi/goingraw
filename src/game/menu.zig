//! The X menu: tabs and buttons, pressed with the right ray.
const std = @import("std");
const daylight = @import("../daylight.zig");
const v = @import("vec.zig");
const ui = @import("ui.zig");
const modes = @import("modes.zig");
const ring = @import("ring.zig");
const catalog = @import("catalog.zig");
const model = @import("model.zig");
const tools = @import("tools.zig");
const mirror = @import("mirror.zig");
const zoom = @import("zoom.zig");
const panels = @import("panels.zig");
const prefabs = @import("prefabs.zig");
const building = @import("building.zig");
const Game = @import("game.zig").Game;
const Follow = @import("follow.zig").Follow;
const tutorial_mod = @import("tutorial.zig");
const slots = @import("game.zig").slots;

pub const width = 852;
pub const height = 816;
const tab_width = 130;
const tab_step = 134;
const entry_width = 261;
const entry_height = 45;
const entry_step: [2]f32 = .{ entry_width + 10, entry_height + 4 };
const entries_top = 112;
const columns = 3;
const max_buttons = 48;

/// The assets tab is no page: it opens the asset browser.
pub const Page = enum { tool, assets, build, joint, look, world };

pub const Action = union(enum) {
    tool: tools.Tool,
    assets,
    part: catalog.Kind,
    /// One of `catalog.sheets`.
    sheet: u8,
    prefab: prefabs.Kind,
    piece: building.Piece,
    joint: model.JointKind,
    material: ?catalog.Material,
    paint: u8,
    freeze,
    /// Lets go of the locked workpiece.
    unlock,
    undo,
    level,
    whole,
    grid,
    angle,
    surface,
    help,
    /// The next of `hours`.
    daytime,
    clock,
    save: u8,
    load: u8,
    load_autosave,
    new_world,
    clear,
    bring_back,
    tutorial,
    skip_step,
    restart_tutorial,
    leave_tutorial,
    /// A mirror plane square to the base's x, y or z.
    mirror_plane: u2,
    radial,
    real_size,
    pause,
    speed,
    press_grab,
    snap_turn,
    swap_hands,
    height,
    /// The app's own panel of streaming and graphics settings.
    display,
};

/// What a button of the menu is.
pub const Target = union(enum) { tab: Page, entry: Action };
pub const Button = struct { rect: ui.Rect, target: Target };

pub const Menu = struct {
    open: bool = false,
    page: Page = .tool,
    pose: v.Pose = .{},
    scale: f32 = 1,
    follow: Follow = .{},
    /// The pixel the ray is on.
    hover: ?[2]f32 = null,
    /// Destructive entries act on the second press.
    armed: ?Action = null,

    pub fn toggle(m: *Menu) void {
        m.open = !m.open;
        m.hover = null;
        m.armed = null;
    }

    /// Ahead and to the left, floating with the body; it holds still while the ray is on it.
    pub fn place(m: *Menu, g: *const Game) void {
        if (!m.open) {
            m.follow.set = false;
            return;
        }
        if (m.hover == null or !m.follow.set or m.follow.turning or m.follow.walking or m.follow.rising) m.follow.update(g.stage_head, g.dt);
        const spot = g.panels.spots.get(.menu);
        m.pose = spot.pose orelse m.follow.pose(g.worldFromStage(), 0.42, 1.0, 0.25);
        m.scale = spot.scale;
    }

    pub fn geometry(m: *const Menu) ui.Geometry {
        return .{ .pose = m.pose, .width = width, .height = height, .unit = 0.00083 * m.scale };
    }

    /// Distance to the menu along a ray from the front; remembers the pixel.
    pub fn ray(m: *Menu, origin: v.Vec3, direction: v.Vec3) ?f32 {
        m.hover = null;
        if (!m.open) return null;
        const hit = m.geometry().hit(origin, direction) orelse return null;
        m.hover = hit.at;
        return hit.distance;
    }

    fn buttons(m: *const Menu, g: *const Game, out: *[max_buttons]Button) []const Button {
        var count: usize = 0;
        for (std.enums.values(Page), 0..) |page, i| {
            out[count] = .{ .rect = .{ .x = ui.margin + tab_step * @as(f32, @floatFromInt(i)), .y = ui.margin, .w = tab_width, .h = 64 }, .target = .{ .tab = page } };
            count += 1;
        }
        var index: u32 = 0;
        while (entry(g, m.page, index)) |action| : (index += 1) {
            if (count == max_buttons) break;
            const column: f32 = @floatFromInt(index % columns);
            const row: f32 = @floatFromInt(index / columns);
            out[count] = .{ .rect = .{ .x = ui.margin + column * entry_step[0], .y = entries_top + row * entry_step[1], .w = entry_width, .h = entry_height }, .target = .{ .entry = action } };
            count += 1;
        }
        return out[0..count];
    }

    pub fn hovered(m: *const Menu, g: *const Game) ?Button {
        const at = m.hover orelse return null;
        var buffer: [max_buttons]Button = undefined;
        for (m.buttons(g, &buffer)) |b| if (b.rect.has(at)) return b;
        return null;
    }

    /// The world point of the middle of a button.
    pub fn point(m: *const Menu, g: *const Game, target: Target) ?v.Vec3 {
        var buffer: [max_buttons]Button = undefined;
        for (m.buttons(g, &buffer)) |b| {
            if (std.meta.eql(b.target, target)) return m.geometry().world(b.rect.centre(), 0);
        }
        return null;
    }

    pub fn press(m: *Menu, g: *Game) !void {
        const button = m.hovered(g) orelse return;
        g.pressed = g.time;
        g.pulse(1, 0.35, 0.015);
        switch (button.target) {
            .tab => |page| {
                if (page == .assets) try run(g, .assets) else m.page = page;
                m.armed = null;
            },
            .entry => |action| {
                const destructive = action == .new_world or action == .clear;
                if (destructive and !(m.armed != null and std.meta.eql(m.armed.?, action))) {
                    m.armed = action;
                    return g.say("Press again to confirm", .{});
                }
                m.armed = null;
                try run(g, action);
            },
        }
    }

    pub fn render(m: *const Menu, g: *const Game, c: *ui.Canvas) void {
        m.geometry().begin(c);
        panels.layer(g, .menu, c);
        ui.background(c, width, height);
        const over = m.hovered(g);
        const down = ui.pressing(g);
        var buffer: [max_buttons]Button = undefined;
        for (m.buttons(g, &buffer)) |b| {
            const hover = over != null and std.meta.eql(over.?.target, b.target);
            switch (b.target) {
                .tab => |page| {
                    const names = [_][]const u8{ "Tool", "Asset", "Home", "Join", "Look", "World" };
                    ui.labelled(c, b.rect, names[@backingInt(page)], 32, .{ .selected = page == m.page, .hover = hover, .down = down });
                },
                .entry => |action| {
                    const armed = m.armed != null and std.meta.eql(m.armed.?, action);
                    const color = ui.button(c, b.rect, .{ .selected = current(g, action), .hover = hover, .down = down, .danger = armed });
                    var label_buffer: [32]u8 = undefined;
                    var left: f32 = 14;
                    const middle = b.rect.centre()[1];
                    switch (action) {
                        .tool => |t| {
                            c.icon(.{ b.rect.x + 30, middle }, 34, ring.iconOf(ring.of(t, g.state.joint)), color);
                            left = 56;
                        },
                        .paint => |p| if (p > 0) {
                            c.box(.{ .x = b.rect.x + 12, .y = middle - 16, .w = 32, .h = 32 }, 9, ui.paintColor(p));
                            left = 54;
                        },
                        else => {},
                    }
                    c.text(.{ .at = .{ b.rect.x + left, middle }, .size = 32, .color = color, .string = name(g, action, &label_buffer), .width = b.rect.w - left - 8 });
                },
            }
        }
        const foot = height - 36;
        c.text(.{ .at = .{ ui.margin + 8, foot }, .size = 32, .color = ui.muted, .string = tools.tools[@backingInt(g.tool)].hint, .width = width - 280 });
        c.icon(.{ width - 196, foot }, 34, .coin, ui.accent);
        c.print(.{ .at = .{ width - ui.margin - 8, foot }, .size = 36, .color = ui.ink, .string = "", .bold = true, .anchor = .right, .width = 150 }, "${d:.0}", .{g.doc.cost()});
    }
};

pub fn facing(at: v.Vec3, towards: v.Vec3) v.Pose {
    const d = v.sub(towards, at);
    const heading = std.math.atan2(d[0], d[2]);
    const pitch = std.math.atan2(d[1], std.math.hypot(d[0], d[2]));
    return .{ .position = at, .rotation = v.mul(v.yaw(heading), v.axisAngle(.{ 1, 0, 0 }, -pitch)) };
}

fn entry(g: *const Game, page: Page, index: u32) ?Action {
    switch (page) {
        .tool => {
            const all = std.enums.values(tools.Tool);
            if (index < all.len) return .{ .tool = all[index] };
            return switch (index - all.len) {
                0 => .undo,
                1 => .freeze,
                2...4 => .{ .mirror_plane = @intCast(index - all.len - 2) },
                5 => .radial,
                6 => .real_size,
                7 => .pause,
                8 => .speed,
                else => null,
            };
        },
        .assets => return null,
        .joint => {
            const all = std.enums.values(model.JointKind);
            return if (index < all.len) .{ .joint = all[index] } else null;
        },
        .look => {
            const materials = std.enums.values(catalog.Material);
            if (index == 0) return .{ .material = null };
            if (index <= materials.len) return .{ .material = materials[index - 1] };
            const paint = index - materials.len - 1;
            return if (paint < catalog.paints.len) .{ .paint = @intCast(paint) } else null;
        },
        .build => {
            const pieces = std.enums.values(building.Piece);
            if (index < pieces.len) return .{ .piece = pieces[index] };
            const i = index - pieces.len;
            return if (i == 0) .level else if (i == 1) .whole else null;
        },
        .world => {
            // the tutorial saves nothing and has its own ways out
            if (g.lesson != null) {
                const own = [_]Action{ .skip_step, .restart_tutorial, .leave_tutorial, .grid, .angle, .surface, .help, .daytime, .clock, .freeze, .press_grab, .snap_turn, .swap_hands, .height, .display, .unlock };
                return if (index < own.len) own[index] else null;
            }
            if (index < 2 * slots) return if (index % 2 == 0) .{ .save = @intCast(index / 2 + 1) } else .{ .load = @intCast(index / 2 + 1) };
            const rest = [_]Action{ .load_autosave, .grid, .angle, .surface, .help, .daytime, .clock, .freeze, .new_world, .clear, .bring_back, .tutorial, .press_grab, .snap_turn, .swap_hands, .height, .display, .unlock };
            const i = index - 2 * slots;
            return if (i < rest.len) rest[i] else null;
        },
    }
}

fn name(g: *const Game, action: Action, buffer: []u8) []const u8 {
    const print = struct {
        fn f(b: []u8, comptime format: []const u8, arguments: anytype) []const u8 {
            return std.fmt.bufPrint(b, format, arguments) catch "?";
        }
    }.f;
    return switch (action) {
        .tool => |t| tools.tools[@backingInt(t)].name,
        .assets => "Assets",
        .part => |k| catalog.info(k).name,
        .sheet => |i| catalog.sheets[i].name,
        .joint => |k| model.jointInfo(k).name,
        .prefab => |k| prefabs.info(k).name,
        .piece => |k| building.names[@backingInt(k)],
        .material => |m| if (m) |some| catalog.material(some).name else "Own material",
        .paint => |p| catalog.paints[p].name,
        .freeze => if (g.frozen) "Run" else "Build",
        .unlock => "Release workpiece",
        .undo => "Undo (B)",
        .whole => if (g.state.whole) "Move: house" else "Move: piece",
        .level => if (g.state.level == 0) "Storey: auto" else print(buffer, "Storey: {d}", .{g.state.level + 1}),
        .grid => if (g.snapping.grid > 0) print(buffer, "Grid {d} cm", .{@round(g.snapping.grid * 100)}) else "Grid off",
        .angle => if (g.snapping.angle > 0) print(buffer, "Angle {d}", .{@round(std.math.radiansToDegrees(g.snapping.angle))}) else "Angle off",
        .surface => if (g.snapping.surface) "Faces on" else "Faces off",
        .help => if (g.help) "Help on" else "Help off",
        .daytime => print(buffer, "Time {d:0>2}:{d:0>2}", .{ @as(u32, @intFromFloat(g.hour)), @as(u32, @intFromFloat(@mod(g.hour, 1) * 60)) }),
        .clock => if (g.clock_running) "Clock on" else "Clock off",
        .save => |s| print(buffer, "Save {d}", .{s}),
        .load => |s| print(buffer, "Load {d}", .{s}),
        .load_autosave => "Load autosave",
        .bring_back => "Bring back",
        .new_world => "Starter",
        .clear => "Empty world",
        .tutorial => "Tutorial",
        .press_grab => if (g.settings.press_grab) "Grab: press" else "Grab: hold",
        .snap_turn => if (g.settings.snap_turn > 0) print(buffer, "Turn {d} deg", .{@round(std.math.radiansToDegrees(g.settings.snap_turn))}) else "Turn smoothly",
        .swap_hands => if (g.settings.swap_hands) "Tools: left" else "Tools: right",
        .height => if (g.stand == 0) "Raise me" else "Own height",
        .display => "Display settings",
        .skip_step => "Skip step",
        .restart_tutorial => "Start again",
        .leave_tutorial => "Leave tutorial",
        .mirror_plane => |i| print(buffer, "Mirror {c} {s}", .{ "XYZ"[i], if (g.mirror.planes[i]) "on" else "off" }),
        .real_size => if (g.zoom.focus == 0) "Real size" else print(buffer, "Shown {d}%: reset", .{@round(g.zoom.view.factor * 100)}),
        .radial => if (g.mirror.radial > 1) print(buffer, "Radial {d}", .{g.mirror.radial}) else "Radial off",
        .pause => if (g.clock.paused) "Resume" else "Pause",
        .speed => print(buffer, "Speed {d}%", .{@as(u32, switch (g.clock.speed) {
            0 => 100,
            1 => 50,
            2 => 25,
            3 => 10,
        })}),
    };
}

fn current(g: *const Game, action: Action) bool {
    return switch (action) {
        .tool => |t| g.tool == t,
        .display => g.overlay != null,
        .pause => g.clock.paused,
        .speed => g.clock.speed != 0,
        .part => |k| g.tool == .spawn and g.state.prefab == null and g.state.blueprint == null and g.state.kind == k,
        .sheet => |i| g.tool == .spawn and g.state.prefab == null and g.state.blueprint == null and g.state.kind == .sheet and g.state.sheet == i,
        .prefab => |k| g.tool == .spawn and g.state.prefab == k,
        .piece => |k| g.tool == .build and g.state.piece == k,
        .joint => |k| g.tool == .joint and g.state.joint == k,
        .material => |m| g.state.material == m,
        .paint => |p| g.state.paint == p,
        .mirror_plane => |i| g.mirror.planes[i],
        .radial => g.mirror.radial > 1,
        else => false,
    };
}

/// Morning, noon, dusk and night.
const hours = [_]f32{ daylight.morning, 13, 19, 23.5 };

fn next(value: f32, options: []const f32) f32 {
    for (options, 0..) |o, i| if (@abs(o - value) < 1e-4) return options[(i + 1) % options.len];
    return options[0];
}

pub fn run(g: *Game, action: Action) !void {
    switch (action) {
        .tool => |t| tools.select(g, t),
        .assets => try g.browser.show(g),
        .part => |k| {
            g.recent.add(k);
            g.state.kind = k;
            g.state.prefab = null;
            g.state.blueprint = null;
            tools.select(g, .spawn);
        },
        .sheet => |i| {
            g.state.sheet = i;
            try run(g, .{ .part = .sheet });
        },
        .prefab => |k| {
            g.state.prefab = k;
            g.state.blueprint = null;
            g.state.turn = 0;
            tools.select(g, .spawn);
        },
        .piece => |k| {
            g.state.piece = k;
            g.state.turn = 0;
            tools.select(g, .build);
        },
        .joint => |k| {
            g.state.joint = k;
            g.state.universal = false;
            tools.select(g, .joint);
        },
        .material => |m| {
            g.state.material = m;
            g.state.painting = false;
            if (g.tool != .spawn) tools.select(g, .paint);
        },
        .paint => |p| {
            g.state.paint = p;
            g.state.painting = true;
            g.state.spray.color = p;
            if (g.tool != .spawn and g.tool != .spray) tools.select(g, .paint);
        },
        .freeze => g.setFrozen(!g.frozen),
        .unlock => try @import("lock.zig").release(g),
        .undo => try g.undo(),
        .whole => g.state.whole = !g.state.whole,
        .level => {
            g.state.level = (g.state.level + 1) % building.storeys;
            if (g.tool != .build) tools.select(g, .build);
        },
        .grid => g.snapping.grid = next(g.snapping.grid, &.{ 0, 0.01, 0.05, 0.1, 0.25 }),
        .angle => g.snapping.angle = std.math.degreesToRadians(next(std.math.radiansToDegrees(g.snapping.angle), &.{ 0, 5, 15, 45 })),
        .surface => g.snapping.surface = !g.snapping.surface,
        .help => g.help = !g.help,
        .daytime => g.hour = for (hours) |hour| {
            if (hour > g.hour + 0.05) break hour;
        } else hours[0],
        .clock => g.clock_running = !g.clock_running,
        .save => |s| g.save(s) catch |err| g.say("Save failed: {t}", .{err}),
        .load => |s| g.load(s) catch |err| g.say("Load failed: {t}", .{err}),
        .load_autosave => g.loadAutosave() catch |err| g.say("Load failed: {t}", .{err}),
        .bring_back => try g.bringBack(),
        .tutorial => g.request = .start,
        .press_grab => {
            g.dropAll();
            g.settings.press_grab = !g.settings.press_grab;
            modes.Settings.save(g);
        },
        .snap_turn => {
            g.settings.snap_turn = std.math.degreesToRadians(next(std.math.radiansToDegrees(g.settings.snap_turn), &.{ 0, 30, 45, 90 }));
            modes.Settings.save(g);
        },
        .swap_hands => {
            g.dropAll();
            g.settings.swap_hands = !g.settings.swap_hands;
            modes.Settings.save(g);
        },
        // for playing seated
        .height => g.stand = if (g.stand == 0) @max(1.65 - g.stage_head.position[1] - g.floor, 0) else 0,
        .display => g.overlay_toggled = true,
        .restart_tutorial => g.request = .restart,
        .leave_tutorial => g.request = .leave,
        .pause => if (!g.frozen) {
            g.clock.paused = !g.clock.paused;
        } else g.say("Press Run first", .{}),
        .speed => g.clock.slower(),
        .skip_step => if (g.lesson != null) try tutorial_mod.advance(g),
        .mirror_plane => |i| {
            g.mirror.drop(g.gpa);
            g.mirror.planes[i] = !g.mirror.planes[i];
            if (g.mirror.base == 0) tools.select(g, .mirror);
        },
        .real_size => zoom.reset(g),
        .radial => {
            g.mirror.drop(g.gpa);
            g.mirror.radial = g.mirror.radial % mirror.max_radial + 1;
            if (g.mirror.base == 0) tools.select(g, .mirror);
        },
        .new_world => {
            g.mirror.base = 0;
            try g.remember();
            try g.newWorld();
        },
        .clear => {
            g.mirror.base = 0;
            try g.remember();
            g.dropAll();
            g.sim.clear();
            g.doc.clear(g.gpa);
            try g.sync();
        },
    }
}
