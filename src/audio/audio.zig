//! Game sound on the Mac's default output.
const std = @import("std");
const v = @import("../game/vec.zig");
const sound = @import("../game/sound.zig");
const Bank = @import("bank.zig").Bank;
const Mixer = @import("mixer.zig").Mixer;

const Output = opaque {};
extern fn gr_audio_start(render: *const fn (*anyopaque, [*]f32, u32) callconv(.c) void, user: *anyopaque) ?*Output;
extern fn gr_audio_stop(output: *Output) void;

/// Somewhere else to play, which says whether it did.
pub const Sink = struct {
    take: *const fn (*anyopaque, [*]const f32, u32) callconv(.c) c_int,
    to: *anyopaque,
};

fn render(user: *anyopaque, out: [*]f32, frames: u32) callconv(.c) void {
    const audio: *Audio = @ptrCast(@alignCast(user));
    const stereo = out[0 .. frames * 2];
    audio.mixer.render(stereo);
    const sink = audio.sink orelse return;
    // the Mac is quiet while the headset plays
    if (sink.take(sink.to, out, frames) != 0) @memset(stereo, 0);
}

pub const Audio = struct {
    gpa: std.mem.Allocator,
    bank: Bank,
    mixer: Mixer,
    output: ?*Output = null,
    sink: ?Sink = null,

    /// Null when there is no sound to be had; the game goes on without.
    pub fn start(gpa: std.mem.Allocator, io: std.Io, folder: []const u8, sink: ?Sink) ?*Audio {
        const a = gpa.create(Audio) catch return null;
        a.* = .{ .gpa = gpa, .sink = sink, .bank = Bank.init(gpa, io, folder) catch {
            gpa.destroy(a);
            return null;
        }, .mixer = undefined };
        a.mixer = .{ .bank = &a.bank };
        if (a.bank.missing > 0) std.debug.print("audio: {d} recordings missing in {s}\n", .{ a.bank.missing, folder });
        a.output = gr_audio_start(render, a);
        if (a.output == null) std.debug.print("audio: no output device\n", .{});
        return a;
    }

    pub fn stop(a: *Audio) void {
        if (a.output) |o| gr_audio_stop(o);
        a.bank.deinit();
        a.gpa.destroy(a);
    }

    pub fn update(a: *Audio, events: []const sound.Event, listener: v.Pose) void {
        a.mixer.update(events, listener);
    }
};
