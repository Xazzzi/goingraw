//! Signals on the wire bus: what writes them, what reads them, and the parts that do both.
const std = @import("std");
const phys = @import("../phys.zig");
const v = @import("vec.zig");
const model = @import("model.zig");
const catalog = @import("catalog.zig");
const Game = @import("game.zig").Game;

/// Named lines every bus can carry. `none` is what an unset part has, so add at the end only.
pub const Signal = enum(u4) { none, steer, throttle, brake, lights, a, b, c, d, e, f };
pub const count = std.enums.values(Signal).len;
const names = [count][]const u8{ "none", "Steer", "Throttle", "Brake", "Lights", "A", "B", "C", "D", "E", "F" };

const periods = [_]f32{ 0.5, 1, 2, 5 };
const ranges = [_]f32{ 0.25, 0.5, 1, 2, 4 };

/// A part keeps what it reads and writes in its spare byte, and its setting in `angle`.
const Wiring = packed struct(u8) { out: u4 = 0, in: u4 = 0 };

pub fn outOf(p: model.Part) Signal {
    return signal(@as(Wiring, @bitCast(p.unused)).out);
}
pub fn inOf(p: model.Part) Signal {
    return signal(@as(Wiring, @bitCast(p.unused)).in);
}
fn signal(raw: u4) Signal {
    return if (raw < count) @fromBackingInt(raw) else .none;
}

fn writes(k: catalog.Kind) bool {
    return switch (k) {
        .button, .lever, .sensor, .timer, .relay, .port => true,
        else => false,
    };
}
fn reads(k: catalog.Kind) bool {
    return switch (k) {
        .lamp, .timer, .relay, .port => true,
        else => false,
    };
}

fn setting(p: model.Part, len: usize) usize {
    return @intCast(@mod(@as(i32, p.angle), @as(i32, @intCast(len))));
}

/// Steps the signal the part writes, or reads. Returns false if it has no such line.
pub fn cycle(g: *Game, id: u32, comptime line: enum { out, in }) bool {
    const p = g.doc.part(id) orelse return false;
    if (!(if (line == .out) writes(p.kind) else reads(p.kind))) return false;
    var w: Wiring = @bitCast(p.unused);
    // a port is an input or an output, not both
    if (p.kind == .port) w = if (line == .out) .{ .out = w.out } else .{ .in = w.in };
    const field = &@field(w, @tagName(line));
    field.* = @intCast((@as(usize, field.*) + 1) % count);
    p.unused = @bitCast(w);
    g.say("{s} {s}: {s}", .{ catalog.info(p.kind).name, if (line == .out) "writes" else "reads", names[field.*] });
    return true;
}

/// What touching or triggering a logic part does.
pub fn flip(g: *Game, id: u32) bool {
    const p = g.doc.part(id) orelse return false;
    switch (p.kind) {
        // off, half, full
        .lever => p.state = if (p.state >= 1) 0 else p.state + 0.5,
        .relay => p.angle = @intCast((setting(p.*, 3) + 1) % 3),
        .sensor => p.angle = @intCast((setting(p.*, ranges.len) + 1) % ranges.len),
        .timer => p.angle = @intCast((setting(p.*, periods.len) + 1) % periods.len),
        else => return false,
    }
    var buffer: [48]u8 = undefined;
    g.say("{s}", .{describe(p.*, &buffer)});
    return true;
}

fn describe(p: model.Part, buffer: []u8) []const u8 {
    const out = names[@backingInt(outOf(p))];
    const in = names[@backingInt(inOf(p))];
    return (switch (p.kind) {
        .lever => std.fmt.bufPrint(buffer, "Lever {d:.0}% to {s}", .{ p.state * 100, out }),
        .button => std.fmt.bufPrint(buffer, "Button to {s}", .{out}),
        .sensor => std.fmt.bufPrint(buffer, "Sensor {d} m to {s}", .{ ranges[setting(p, ranges.len)], out }),
        .timer => std.fmt.bufPrint(buffer, "Timer {d} s: {s} to {s}", .{ periods[setting(p, periods.len)], if (inOf(p) == .none) "blinks" else in, out }),
        .relay => std.fmt.bufPrint(buffer, "Relay: {s}{s} to {s}", .{ ([_][]const u8{ "", "not ", "minus " })[setting(p, 3)], in, out }),
        .lamp => std.fmt.bufPrint(buffer, "Lamp on {s}", .{in}),
        .port => if (inOf(p) != .none) std.fmt.bufPrint(buffer, "Port: takes {s} in", .{in}) else std.fmt.bufPrint(buffer, "Port: gives {s} out", .{out}),
        else => unreachable,
    }) catch "?";
}

/// The lines an assembly's ports declare, as inputs or outputs.
pub fn ports(parts: []const model.Part, comptime line: enum { in, out }, buffer: []u8) []const u8 {
    var found: std.StaticBitSet(count) = .empty;
    for (parts) |p| {
        if (p.kind == .port) found.set(@backingInt(if (line == .in) inOf(p) else outOf(p)));
    }
    var out = std.Io.Writer.fixed(buffer);
    for (1..count) |i| {
        if (found.isSet(i)) out.print("{s}{s}", .{ if (out.end > 0) ", " else "", names[i] }) catch break;
    }
    return out.buffered();
}

/// The bus's values by network, this tick's and the last one's.
pub const Signals = struct {
    now: [model.max_parts][count]f32 = undefined,
    before: [model.max_parts][count]f32 = undefined,

    pub const zero: Signals = .{ .now = @splat(@splat(0)), .before = @splat(@splat(0)) };
};

fn write(values: *[count]f32, s: Signal, value: f32) void {
    if (s == .none) return;
    // the strongest writer wins
    if (@abs(value) > @abs(values[@backingInt(s)])) values[@backingInt(s)] = value;
}

/// Reads the last tick's lines and writes this tick's. `dt` is 0 while the world is frozen.
pub fn run(g: *Game, dt: f32) void {
    const n = &g.networks;
    const s = &g.signals;
    const parts = g.doc.parts.items;
    @memcpy(s.before[0..parts.len], s.now[0..parts.len]);
    @memset(s.now[0..parts.len], @splat(0));
    for (parts, 0..) |*p, i| {
        if (!n.wired[i]) continue;
        const r = n.find(@intCast(i));
        const in = s.before[r][@backingInt(inOf(p.*))];
        const out: f32 = switch (p.kind) {
            .button => @floatFromInt(@intFromBool(p.state > 0.5)),
            .lever => p.state,
            .sensor => sense(g, p.*),
            .relay => switch (setting(p.*, 3)) {
                0 => in,
                1 => @floatFromInt(@intFromBool(@abs(in) <= 0.5)),
                else => -in,
            },
            // counts in `fuel`: blinks by itself, or comes on once its input has held long enough
            .timer => timed: {
                const period = periods[setting(p.*, periods.len)];
                if (inOf(p.*) == .none) {
                    p.fuel = @mod(p.fuel + dt, 2 * period);
                    break :timed @floatFromInt(@intFromBool(p.fuel >= period));
                }
                p.fuel = if (@abs(in) > 0.5) @min(p.fuel + dt, period) else 0;
                break :timed @floatFromInt(@intFromBool(p.fuel >= period));
            },
            .seat => {
                if (g.seated) |seated| if (seated.part == p.id) {
                    write(&s.now[r], .steer, g.controls.axes[0]);
                    write(&s.now[r], .throttle, g.drive_throttle);
                    write(&s.now[r], .brake, g.drive_brake);
                };
                continue;
            },
            else => continue,
        };
        write(&s.now[r], outOf(p.*), out);
    }
    for (parts, 0..) |p, i| {
        if (p.kind != .lamp or inOf(p) == .none or !n.live[i]) continue;
        const r = n.find(@intCast(i));
        if (s.now[r][@backingInt(inOf(p))] > 0.5) continue;
        n.live[i] = false;
        n.demand[r] -= @import("systems.zig").lamp_watts;
    }
}

/// 1 if something is within range of the sensor's face.
fn sense(g: *Game, p: model.Part) f32 {
    const way = v.rotate(p.rotation, .{ 0, 0, 1 });
    const face = v.add(p.position, v.scale(way, p.size[2] / 2 + 0.005));
    return if (g.sim.world.raycast(face, v.scale(way, ranges[setting(p, ranges.len)]), g.sim.bodyOf(&g.doc, p.id)) != null) 1 else 0;
}

/// What the bus of a wired part carries under `s`.
pub fn read(g: *Game, network: u16, s: Signal) f32 {
    return g.signals.now[network][@backingInt(s)];
}

/// What a logic part, or the bus of a wire, has to say for itself.
pub fn status(g: *Game, id: u32, buffer: []u8) ?[]const u8 {
    const p = g.doc.part(id) orelse return null;
    if (p.kind == .lamp and inOf(p.*) == .none) return null;
    if (!writes(p.kind) and !reads(p.kind)) return null;
    return describe(p.*, buffer);
}

pub fn busStatus(g: *Game, joint: u32, buffer: []u8) ?[]const u8 {
    const j = g.doc.joint(joint) orelse return null;
    if (j.kind != .wire or g.networks.generation != g.sim.generation) return null;
    const i = g.doc.index(j.b) orelse return null;
    const values = g.signals.now[g.networks.find(@intCast(i))];
    var out = std.Io.Writer.fixed(buffer);
    out.writeAll("Bus:") catch {};
    var any = false;
    for (values[1..], names[1..]) |value, name| {
        if (value == 0) continue;
        any = true;
        out.print(" {s} {d:.1}", .{ name, value }) catch break;
    }
    if (!any) out.writeAll(" quiet") catch {};
    return out.buffered();
}

const starter = @import("starter.zig");
const prefabs = @import("prefabs.zig");

/// The lines a part writes and reads.
pub fn set(p: *model.Part, out: Signal, in: Signal) void {
    p.unused = @bitCast(Wiring{ .out = @backingInt(out), .in = @backingInt(in) });
}

test "ports declare what goes in and what comes out" {
    var parts = [_]model.Part{ .init(.port, .{ 0, 0, 0 }), .init(.port, .{ 0, 0, 0 }), .init(.port, .{ 0, 0, 0 }) };
    set(&parts[0], .none, .brake);
    set(&parts[1], .none, .throttle);
    set(&parts[2], .a, .none);
    var buffer: [64]u8 = undefined;
    try std.testing.expectEqualStrings("Throttle, Brake", ports(&parts, .in, &buffer));
    try std.testing.expectEqualStrings("A", ports(&parts, .out, &buffer));
}

test "a lever lights the lamps that read its line, through a relay, and no others" {
    const gpa = std.testing.allocator;
    const g = try Game.init(gpa, std.testing.io, .{ .starter = false, .frozen = true });
    defer g.deinit();
    var ids: [5]u32 = undefined;
    for ([_]catalog.Kind{ .battery, .lever, .relay, .lamp, .lamp }, &ids, 0..) |kind, *id, i| {
        id.* = try starter.add(g, kind, .{ @as(f32, @floatFromInt(i)), 1, 0 }, .{});
    }
    set(g.doc.part(ids[1]).?, .a, .none);
    set(g.doc.part(ids[2]).?, .lights, .a);
    set(g.doc.part(ids[3]).?, .none, .lights);
    set(g.doc.part(ids[4]).?, .none, .brake);
    try g.sync();
    for (ids[1..]) |id| try prefabs.link(g, .wire, ids[0], id);
    try g.sync();
    const power = @import("systems.zig").power;
    for (0..3) |_| power(g);
    try std.testing.expect(!g.networks.live[g.doc.index(ids[3]).?]);
    g.doc.part(ids[1]).?.state = 1;
    for (0..3) |_| power(g);
    try std.testing.expect(g.networks.live[g.doc.index(ids[3]).?]);
    try std.testing.expect(!g.networks.live[g.doc.index(ids[4]).?]);
}
