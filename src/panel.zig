const std = @import("std");
const ui = @import("render/ui.zig");
const Settings = @import("settings.zig").Settings;

pub const Step = enum { up, down, left, right };

/// Turns a thumbstick into single steps: one per push, and only for a clear direction.
pub const Stick = struct {
    released: bool = true,

    pub fn update(self: *Stick, position: [2]f32) ?Step {
        const x, const y = position;
        const long = @max(@abs(x), @abs(y));
        if (long < 0.35) self.released = true;
        if (!self.released or long < 0.7 or @min(@abs(x), @abs(y)) > 0.6 * long) return null;
        self.released = false;
        if (@abs(x) > @abs(y)) return if (x > 0) .right else .left;
        return if (y > 0) .up else .down;
    }
};

pub const Info = struct {
    display_hz: f32 = 0,
    fps: f32 = 0,
    /// Averages per frame.
    gpu_ms: f32 = 0,
    cpu_ms: f32 = 0,
    runtime: []const u8 = "",
};

pub const Panel = struct {
    pub const width = 1200;
    pub const height = 1260;
    const bright: ui.Color = .{ 0.13, 0.16, 0.21, 1 };
    const dim: ui.Color = .{ 0.42, 0.45, 0.52, 1 };
    const label_color: ui.Color = .{ 0.24, 0.27, 0.34, 1 };
    const accent: ui.Color = .{ 0.96, 0.60, 0.07, 1 };

    pub const Row = enum {
        prediction,
        strength,
        braking,
        steadying,
        input_rate,
        timing,
        msaa,
        shadows,
        ssao,
        bloom,
        vignette,
        window,

        pub fn label(row: Row) []const u8 {
            return switch (row) {
                .prediction => "Controller prediction",
                .strength => "Prediction strength",
                .braking => "Turn braking",
                .steadying => "Ray steadying",
                .input_rate => "Input rate",
                .timing => "Timing lock",
                .msaa => "MSAA",
                .shadows => "Shadows",
                .ssao => "Ambient occlusion",
                .bloom => "Bloom",
                .vignette => "Vignette",
                .window => "Window on the Mac",
            };
        }

        fn needsOxrsys(row: Row) bool {
            return switch (row) {
                .strength, .braking, .input_rate, .timing => true,
                else => false,
            };
        }
    };

    visible: bool = true,
    selected: Row = .prediction,
    settings: Settings,
    /// The rate the headset was asked for, which only a restart can change.
    connected_rate: Settings.InputRate = .auto,
    /// Whether the rows that only the patched OXRSys supports are shown.
    oxrsys: bool,

    pub fn init(settings: Settings, oxrsys: bool) Panel {
        return .{
            .settings = settings,
            .connected_rate = if (settings.input_rate == .hz) settings.input_rate else .auto,
            .oxrsys = oxrsys,
        };
    }

    pub fn step(self: *Panel, direction: Step) void {
        switch (direction) {
            .up => self.select(-1),
            .down => self.select(1),
            .left => self.change(false),
            .right => self.change(true),
        }
    }

    fn shows(self: Panel, row: Row) bool {
        return self.oxrsys or !row.needsOxrsys();
    }

    fn select(self: *Panel, by: i32) void {
        var index: i32 = @backingInt(self.selected);
        while (true) {
            index += by;
            if (index < 0 or index >= std.enums.values(Row).len) return;
            const row: Row = @fromBackingInt(@intCast(index));
            if (self.shows(row)) {
                self.selected = row;
                return;
            }
        }
    }

    fn change(self: *Panel, more: bool) void {
        const settings = &self.settings;
        switch (self.selected) {
            .prediction => settings.prediction = !settings.prediction,
            .strength => settings.strength = neighbour(&.{ 0.5, 0.75, 1 }, settings.strength, more),
            .braking => settings.braking = !settings.braking,
            .steadying => settings.steady_mm = neighbour(&.{ 0, 20, 40, 60 }, settings.steady_mm, more),
            .input_rate => settings.input_rate =
                if (settings.input_rate == .with_frames) self.connected_rate else .with_frames,
            .timing => settings.timing = if (settings.timing == .headset) .mac else .headset,
            .msaa => settings.msaa = switch (settings.msaa) {
                .off => if (more) .x2 else .off,
                .x2 => if (more) .x4 else .off,
                .x4 => if (more) .x4 else .x2,
            },
            .shadows => settings.shadows = !settings.shadows,
            .ssao => settings.ssao = !settings.ssao,
            .bloom => settings.bloom = !settings.bloom,
            .vignette => settings.vignette = !settings.vignette,
            .window => settings.window = !settings.window,
        }
    }

    /// Whether the row does something with the other settings as they are.
    fn matters(self: Panel, row: Row) bool {
        return switch (row) {
            .strength, .braking => self.settings.prediction and self.settings.input_rate != .with_frames,
            else => true,
        };
    }

    pub fn value(settings: Settings, row: Row, buffer: *[16]u8) []const u8 {
        return switch (row) {
            .prediction => onOff(settings.prediction),
            .strength => print(buffer, "{d:.2}", .{settings.strength}),
            .braking => onOff(settings.braking),
            .steadying => if (settings.steady_mm > 0) print(buffer, "{d} mm", .{settings.steady_mm}) else "off",
            .input_rate => switch (settings.input_rate) {
                .auto => "auto",
                .with_frames => "per frame",
                .hz => |hz| print(buffer, "{d} Hz", .{hz}),
            },
            .timing => @tagName(settings.timing),
            .msaa => switch (settings.msaa) {
                .off => "off",
                .x2 => "2x",
                .x4 => "4x",
            },
            .shadows => onOff(settings.shadows),
            .ssao => onOff(settings.ssao),
            .bloom => onOff(settings.bloom),
            .vignette => onOff(settings.vignette),
            .window => onOff(settings.window),
        };
    }

    /// Adds its shapes to the board that the caller has begun.
    pub fn render(self: Panel, info: Info, c: *ui.Canvas) void {
        const whole: ui.Rect = .{ .x = 0, .y = 0, .w = width, .h = height };
        c.box(whole, 32, .{ 0.93, 0.945, 0.965, 0.5 });
        c.stroke(whole, 32, 3, .{ 1, 1, 1, 1 });
        c.text(.{ .at = .{ 48, 56 }, .size = 52, .color = bright, .string = "goingraw", .bold = true });
        var y: f32 = 136;
        var buffer: [16]u8 = undefined;
        for (std.enums.values(Row)) |row| {
            if (!self.shows(row)) continue;
            if (row == .msaa) {
                c.box(.{ .x = 48, .y = y - 34, .w = width - 96, .h = 2 }, 1, dim);
                y += 14;
            }
            const current = value(self.settings, row, &buffer);
            const color = if (self.matters(row)) bright else dim;
            const selected = row == self.selected;
            if (selected) c.box(.{ .x = 24, .y = y - 30, .w = width - 48, .h = 60 }, 16, .{ 1.0, 0.82, 0.48, 1 });
            c.text(.{ .at = .{ 48, y }, .size = 40, .color = color, .string = row.label(), .bold = selected });
            c.text(.{ .at = .{ width - 110, y }, .size = 40, .color = color, .string = current, .anchor = .right, .bold = true });
            if (selected) {
                c.icon(.{ width - 320, y }, 32, .left, accent);
                c.icon(.{ width - 64, y }, 32, .right, accent);
            }
            y += 64;
        }
        y += 14;
        c.box(.{ .x = 48, .y = y - 40, .w = width - 96, .h = 3 }, 1, dim);
        var fps: [16]u8 = undefined;
        var times: [16]u8 = undefined;
        const facts = [_]struct { []const u8, []const u8 }{
            .{ "Display", print(&buffer, "{d:.0} Hz", .{info.display_hz}) },
            .{ "Rendering", print(&fps, "{d:.0} fps", .{info.fps}) },
            .{ "GPU / CPU", print(&times, "{d:.1} / {d:.1} ms", .{ info.gpu_ms, info.cpu_ms }) },
            .{ "Runtime", info.runtime },
        };
        for (facts) |fact| {
            c.text(.{ .at = .{ 48, y }, .size = 36, .color = label_color, .string = fact[0] });
            c.text(.{ .at = .{ width - 110, y }, .size = 36, .color = label_color, .string = fact[1], .anchor = .right, .width = 620 });
            y += 50;
        }
        c.text(.{ .at = .{ 48, height - 42 }, .size = 34, .color = dim, .string = "Stick: pick/change      X, World: hide" });
    }
};

fn onOff(on: bool) []const u8 {
    return if (on) "on" else "off";
}

fn print(buffer: *[16]u8, comptime format: []const u8, arguments: anytype) []const u8 {
    return std.fmt.bufPrint(buffer, format, arguments) catch "?";
}

/// The next option above or below current, which need not be one of them. Stops at the ends.
fn neighbour(options: []const f32, current: f32, more: bool) f32 {
    if (more) {
        for (options) |option| if (option > current) return option;
    } else {
        var i = options.len;
        while (i > 0) : (i -= 1) if (options[i - 1] < current) return options[i - 1];
    }
    return current;
}

test "a stick gives one step per push" {
    var stick: Stick = .{};
    try std.testing.expectEqual(null, stick.update(.{ 0.5, 0 }));
    try std.testing.expectEqual(.right, stick.update(.{ 0.8, 0.1 }));
    try std.testing.expectEqual(null, stick.update(.{ 1, 0 }));
    try std.testing.expectEqual(null, stick.update(.{ 0.5, 0 }));
    try std.testing.expectEqual(null, stick.update(.{ 0.9, 0 }));
    try std.testing.expectEqual(null, stick.update(.{ 0.1, 0 }));
    try std.testing.expectEqual(null, stick.update(.{ 0.7, 0.7 }));
    try std.testing.expectEqual(.down, stick.update(.{ 0.1, -0.9 }));
}

test "rows and values" {
    var panel: Panel = .init(.{ .strength = 0.6 }, true);
    panel.step(.up);
    try std.testing.expectEqual(.prediction, panel.selected);
    panel.step(.down);
    panel.step(.right);
    try std.testing.expectEqual(0.75, panel.settings.strength);
    panel.step(.right);
    panel.step(.right);
    try std.testing.expectEqual(1, panel.settings.strength);
    for (0..4) |_| panel.step(.down);
    try std.testing.expectEqual(.timing, panel.selected);
    panel.step(.left);
    try std.testing.expectEqual(.mac, panel.settings.timing);
    panel.step(.down);
    try std.testing.expectEqual(.msaa, panel.selected);
    panel.step(.left);
    try std.testing.expectEqual(.x2, panel.settings.msaa);
    panel.step(.left);
    try std.testing.expectEqual(.off, panel.settings.msaa);
}

test "a fixed input rate comes back" {
    var panel: Panel = .init(.{ .input_rate = .{ .hz = 480 } }, true);
    panel.selected = .input_rate;
    panel.step(.right);
    try std.testing.expectEqual(.with_frames, panel.settings.input_rate);
    panel.step(.right);
    try std.testing.expectEqual(480, panel.settings.input_rate.hz);
}

test "another runtime has only the rows it supports" {
    var panel: Panel = .init(.{}, false);
    panel.step(.down);
    try std.testing.expectEqual(.steadying, panel.selected);
    panel.step(.down);
    try std.testing.expectEqual(.msaa, panel.selected);
    var canvas: ui.Canvas = .{};
    try std.testing.expect(!ui.Canvas.shows(rendered(panel, .{}, &canvas), "strength"));
    try std.testing.expect(ui.Canvas.shows(rendered(panel, .{}, &canvas), "MSAA"));
}

test "shows values and facts" {
    const panel: Panel = .init(.{ .strength = 0.75, .steady_mm = 40 }, true);
    var canvas: ui.Canvas = .{};
    const items = rendered(panel, .{ .display_hz = 119.98, .fps = 119.6, .gpu_ms = 1.94, .cpu_ms = 0.62, .runtime = "A runtime" }, &canvas);
    for ([_][]const u8{ "0.75", "40 mm", "120 Hz", "120 fps", "1.9 / 0.6 ms", "A runtime", "on" }) |expected| {
        try std.testing.expect(ui.Canvas.shows(items, expected));
    }
}

fn rendered(panel: Panel, info: Info, canvas: *ui.Canvas) []const ui.Item {
    canvas.begin(@splat(@splat(0)), Panel.width, Panel.height);
    panel.render(info, canvas);
    return canvas.items[0..canvas.item_count];
}
