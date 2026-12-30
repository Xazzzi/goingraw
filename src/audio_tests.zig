const std = @import("std");
const bank = @import("audio/bank.zig");
const wav = @import("audio/wav.zig");
const Mixer = @import("audio/mixer.zig").Mixer;
const sound = @import("game/sound.zig");

fn loudness(m: *Mixer, side: usize) f32 {
    var out: [9600]f32 = undefined;
    m.render(&out);
    var sum: f32 = 0;
    for (0..out.len / 2) |i| sum += @abs(out[i * 2 + side]);
    return sum;
}

test "every tool sound plays, from its side, and lasting ones stop" {
    const gpa = std.testing.allocator;
    var b = try bank.Bank.init(gpa, std.testing.io, "no such folder");
    defer b.deinit();
    var m: Mixer = .{ .bank = &b };
    m.update(&.{.{ .kind = .cut, .surface = .wood, .position = .{ 2, 0, 0 } }}, .{});
    const left = loudness(&m, 0);
    m.update(&.{.{ .kind = .cut, .surface = .wood, .position = .{ 2, 0, 0 } }}, .{});
    try std.testing.expect(left > 0 and loudness(&m, 1) > left * 1.5);

    var quiet: Mixer = .{ .bank = &b };
    quiet.update(&.{.{ .kind = .engine, .position = .{ 0, 0, -1 } }}, .{});
    try std.testing.expect(loudness(&quiet, 0) > 0);
    for (0..3) |_| _ = loudness(&quiet, 0);
    try std.testing.expectEqual(0, loudness(&quiet, 0));
}

test "wood and metal are cut with different sounds" {
    var b = try bank.Bank.init(std.testing.allocator, std.testing.io, "no such folder");
    defer b.deinit();
    try std.testing.expect(b.choose(.cut, .wood, 0).?.samples.ptr != b.choose(.cut, .steel, 0).?.samples.ptr);
}

test "a WAV file is read back" {
    const file = "RIFF\x28\x00\x00\x00WAVEfmt \x10\x00\x00\x00\x01\x00\x01\x00\x80\xbb\x00\x00\x00\x77\x01\x00\x02\x00\x10\x00data\x04\x00\x00\x00\x00\x40\x00\xc0";
    const samples = try wav.decode(std.testing.allocator, file);
    defer std.testing.allocator.free(samples);
    try std.testing.expectEqualSlices(f32, &.{ 0.5, -0.5 }, samples);
}

test "every synthesised kind of sound has one for every surface" {
    var b = try bank.Bank.init(std.testing.allocator, std.testing.io, "no such folder");
    defer b.deinit();
    for (std.enums.values(sound.Kind)) |kind| switch (kind) {
        .impact, .breaking, .footstep, .grab, .place, .remove, .click, .nail => {},
        else => for (std.enums.values(sound.Surface)) |surface| try std.testing.expect(b.choose(kind, surface, 0) != null),
    };
}
