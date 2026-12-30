const std = @import("std");

/// Writes top-down 32-bit BGRA pixels.
pub fn write(io: std.Io, path: []const u8, width: u32, height: u32, pixels: []const u8) !void {
    var header: [54]u8 = @splat(0);
    header[0..2].* = "BM".*;
    put(&header, 2, @intCast(header.len + pixels.len));
    put(&header, 10, header.len);
    put(&header, 14, 40);
    put(&header, 18, width);
    put(&header, 22, 0 -% height);
    header[26] = 1;
    header[28] = 32;

    const file = try std.Io.Dir.cwd().createFile(io, path, .{});
    defer file.close(io);
    try file.writeStreamingAll(io, &header);
    try file.writeStreamingAll(io, pixels);
}

fn put(header: []u8, offset: usize, value: u32) void {
    std.mem.writeInt(u32, header[offset..][0..4], value, .little);
}
