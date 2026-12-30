const std = @import("std");
const scene = @import("render/scene.zig");

/// What the panel can change. The defaults are the OXRSys ones.
pub const Settings = struct {
    prediction: bool = true,
    strength: f32 = 1,
    braking: bool = true,
    steady_mm: f32 = 0,
    input_rate: InputRate = .auto,
    timing: Timing = .headset,
    // Live graphics settings (applied directly to Renderer.effects).
    msaa: scene.Msaa = .x4,
    shadows: bool = true,
    ssao: bool = true,
    bloom: bool = true,
    vignette: bool = true,
    /// The window on the Mac that shows the left eye.
    window: bool = false,

    pub const Timing = enum { headset, mac };
    pub const InputRate = union(enum) { auto, with_frames, hz: u16 };

    pub fn effects(self: Settings) scene.Effects {
        return .{
            .msaa = self.msaa,
            .shadows = self.shadows,
            .ssao = self.ssao,
            .bloom = self.bloom,
            .vignette = self.vignette,
        };
    }

    /// Reads the four OXRSys settings as OXRSys does: the last valid value counts.
    pub fn readFile(self: *Settings, text: []const u8) void {
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |raw| {
            const line = trim(raw);
            if (line.len == 0 or line[0] == '#' or line[0] == '[') continue;
            const equals = std.mem.indexOfScalar(u8, line, '=') orelse continue;
            const key = trim(line[0..equals]);
            const value = trim(line[equals + 1 ..]);
            if (std.mem.eql(u8, key, "prediction_strength")) {
                const strength = std.fmt.parseFloat(f32, uncommented(value)) catch continue;
                if (strength >= 0 and strength <= 1) self.strength = strength;
            } else if (std.mem.eql(u8, key, "prediction_braking")) {
                self.braking = parseBool(uncommented(value));
            } else if (std.mem.eql(u8, key, "input_rate")) {
                self.input_rate = parseRate(value) orelse continue;
            } else if (std.mem.eql(u8, key, "frame_timing")) {
                self.timing = std.meta.stringToEnum(Timing, unquoted(uncommented(value))) orelse continue;
            }
        }
    }

    /// The file's own text with these settings after it, where they win.
    pub fn writeFile(self: Settings, writer: *std.Io.Writer, text: []const u8) !void {
        try writer.print("{s}\n\n# Set in goingraw's panel\n[streaming]\nprediction_strength = {d:.2}\n", .{ text, self.strength });
        try writer.print("prediction_braking = {}\nframe_timing = \"{t}\"\n", .{ self.braking, self.timing });
        switch (self.input_rate) {
            .auto => try writer.writeAll("input_rate = \"auto\"\n"),
            .with_frames => try writer.writeAll("input_rate = 0\n"),
            .hz => |hz| try writer.print("input_rate = {d}\n", .{hz}),
        }
    }
};

fn trim(text: []const u8) []const u8 {
    return std.mem.trim(u8, text, " \t\r");
}

fn uncommented(value: []const u8) []const u8 {
    return trim(value[0 .. std.mem.indexOfScalar(u8, value, '#') orelse value.len]);
}

fn unquoted(value: []const u8) []const u8 {
    return if (value.len >= 2 and value[0] == '"' and value[value.len - 1] == '"') value[1 .. value.len - 1] else value;
}

fn parseBool(value: []const u8) bool {
    for ([_][]const u8{ "true", "1", "yes" }) |on| {
        if (std.ascii.eqlIgnoreCase(value, on)) return true;
    }
    return false;
}

fn parseRate(value: []const u8) ?Settings.InputRate {
    if (std.mem.eql(u8, unquoted(value), "auto")) return .auto;
    const hz = std.fmt.parseInt(u16, uncommented(value), 10) catch return null;
    if (hz == 0) return .with_frames;
    return if (hz >= 50 and hz <= 1000 and hz % 10 == 0) .{ .hz = hz } else null;
}

test "reads the last valid values" {
    var settings: Settings = .{};
    settings.readFile(
        \\[streaming]
        \\prediction_strength = 0.75 # calmer
        \\  prediction_braking = no
        \\#input_rate = 0
        \\input_rate = 480
        \\input_rate = 7
        \\frame_timing = "mac"
        \\frame_timing = "moon"
        \\bitrate_mbps = 50
    );
    try std.testing.expectEqual(0.75, settings.strength);
    try std.testing.expect(!settings.braking);
    try std.testing.expectEqual(480, settings.input_rate.hz);
    try std.testing.expectEqual(.mac, settings.timing);
}

test "reads back what it writes, and keeps the rest of the file" {
    const file = "[streaming]\nbitrate_mbps = 50\ninput_rate = \"auto\"\nprediction_strength = 1.0";
    for ([_]Settings.InputRate{ .auto, .with_frames, .{ .hz = 480 } }) |rate| {
        const changed: Settings = .{ .strength = 0.5, .braking = false, .input_rate = rate, .timing = .mac };
        var buffer: [512]u8 = undefined;
        var writer: std.Io.Writer = .fixed(&buffer);
        try changed.writeFile(&writer, file);
        try std.testing.expectStringStartsWith(writer.buffered(), file ++ "\n");
        var read: Settings = .{};
        read.readFile(writer.buffered());
        try std.testing.expectEqual(changed, read);
    }
}
