//! Reads the mono 16 bit WAV files that setup leaves.
const std = @import("std");

pub fn read(gpa: std.mem.Allocator, io: std.Io, path: []const u8) ![]f32 {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(1 << 24));
    defer gpa.free(bytes);
    return decode(gpa, bytes);
}

pub fn decode(gpa: std.mem.Allocator, bytes: []const u8) ![]f32 {
    if (bytes.len < 12 or !std.mem.eql(u8, bytes[0..4], "RIFF") or !std.mem.eql(u8, bytes[8..12], "WAVE")) return error.NotWav;
    var at: usize = 12;
    var checked = false;
    while (at + 8 <= bytes.len) {
        const size = std.mem.readInt(u32, bytes[at + 4 ..][0..4], .little);
        const body = bytes[at + 8 .. @min(bytes.len, at + 8 + size)];
        if (std.mem.eql(u8, bytes[at..][0..4], "fmt ")) {
            if (body.len < 16 or std.mem.readInt(u16, body[0..2], .little) != 1 or std.mem.readInt(u16, body[2..4], .little) != 1 or
                std.mem.readInt(u32, body[4..8], .little) != 48000 or std.mem.readInt(u16, body[14..16], .little) != 16) return error.WrongFormat;
            checked = true;
        } else if (std.mem.eql(u8, bytes[at..][0..4], "data")) {
            if (!checked) return error.WrongFormat;
            const out = try gpa.alloc(f32, body.len / 2);
            for (out, 0..) |*s, i| s.* = @as(f32, @floatFromInt(std.mem.readInt(i16, body[i * 2 ..][0..2], .little))) / 32768;
            return out;
        }
        at += 8 + size + (size & 1);
    }
    return error.NoData;
}
