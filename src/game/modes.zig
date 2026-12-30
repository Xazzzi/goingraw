//! What each hand is doing, and what the buttons that change with it do. The one place for the map.
const std = @import("std");
const v = @import("vec.zig");
const input = @import("../input.zig");
const ring = @import("ring.zig");
const seat = @import("seat.zig");
const Game = @import("game.zig").Game;

/// Listed by priority: the first that applies wins.
pub const Mode = enum { ring, running, panel, holding, tool, empty };

pub const lock_seconds = 0.5;
const tap_seconds = 0.25;
/// Over the ground, from the head to the seat.
const seat_reach = 1.2;
const forehead_reach = 0.16;
const lever_pull = 0.08;

/// The player's own, kept in `controls.json` beside the saves.
pub const Settings = struct {
    /// A grip press grabs and the next lets go; off, the part is held while the grip is.
    press_grab: bool = true,
    /// Turn of one push of the right stick, in radians; 0 turns smoothly.
    snap_turn: f32 = std.math.degreesToRadians(45.0),
    /// The controllers trade places, for a left-handed player.
    swap_hands: bool = false,

    fn path(g: *const Game, buffer: []u8) ?[]const u8 {
        return std.fmt.bufPrint(buffer, "{s}/controls.json", .{g.save_dir orelse return null}) catch null;
    }

    pub fn load(g: *Game) void {
        var buffer: [1024]u8 = undefined;
        const bytes = std.Io.Dir.cwd().readFileAlloc(g.io, path(g, &buffer) orelse return, g.gpa, .limited(4096)) catch return;
        defer g.gpa.free(bytes);
        const parsed = std.json.parseFromSlice(Settings, g.gpa, bytes, .{ .ignore_unknown_fields = true }) catch return;
        defer parsed.deinit();
        g.settings = parsed.value;
        if (!(g.settings.snap_turn >= 0 and g.settings.snap_turn <= std.math.pi)) g.settings.snap_turn = (Settings{}).snap_turn;
    }

    pub fn save(g: *Game) void {
        var buffer: [1024]u8 = undefined;
        var text: [512]u8 = undefined;
        const bytes = std.fmt.bufPrint(&text, "{f}\n", .{std.json.fmt(g.settings, .{})}) catch return;
        std.Io.Dir.cwd().createDirPath(g.io, g.save_dir orelse return) catch {};
        std.Io.Dir.cwd().writeFile(g.io, .{ .sub_path = path(g, &buffer) orelse return, .data = bytes }) catch |err| g.say("Settings not saved: {t}", .{err});
    }
};

pub const State = struct {
    /// Since when A is down, none once it has done its work.
    a_since: ?f64 = null,
    /// Where the real front is, as a turn of -Z in the tracked space.
    front: f32 = 0,
    /// The turn to where the player looks, hidden by a short fade.
    fade: ?struct { angle: f32, age: f32 = 0, done: bool = false } = null,
    /// The right stick has turned the ghost and not come back yet.
    turned: bool = false,
    /// A was held long enough to lock or unlock the workpiece; true for one frame.
    lock: bool = false,
};

/// A tool in use: its grip is ignored, and there is no ring, undo, menu or watch.
pub fn running(g: *const Game) bool {
    return g.seated == null and g.hands[input.right].trigger_down and ring.held(g) != null;
}

/// Whether the hand has its ring open.
pub fn ringOpen(g: *const Game, hand: usize) bool {
    return if (hand == input.right) g.ring.open else g.build_ring.open;
}

fn of(g: *const Game, i: usize) Mode {
    const h = &g.hands[i];
    if (if (i == input.right) g.ring.open else g.build_ring.open) return .ring;
    if (i == input.right and running(g) and h.aim.what != .menu) return .running;
    if (h.aim.what == .menu) return .panel;
    if (h.hold != null) return .holding;
    if (i == input.right and ring.held(g) != null) return .tool;
    return .empty;
}

pub fn update(g: *Game) void {
    for (&g.hands, 0..) |*h, i| h.mode = of(g, i);
}

/// The hand whose held part the right stick turns: that hand has its trigger down.
pub fn rotating(g: *const Game) ?usize {
    for ([_]usize{ input.right, input.left }) |i| {
        const h = &g.hands[i];
        if (h.hold != null and h.trigger_down and !h.hold.?.by_trigger) return i;
    }
    return null;
}

/// A free hand that grips at the forehead, for the welding mask. Takes the press.
pub fn forehead(g: *Game) ?usize {
    const at = v.apply(g.head, .{ 0, 0.08, -0.08 });
    for (&g.hands, 0..) |*h, i| {
        if (!h.gripPressed() or h.mode != .empty or v.distance(h.grip.position, at) > forehead_reach) continue;
        h.grip_was = true;
        return i;
    }
    return null;
}

/// The right stick up or down changes the tool's size, or turns what it places a quarter.
pub fn adjust(g: *Game) void {
    const y = g.hands[input.right].now.stick[1];
    const x = g.hands[input.right].now.stick[0];
    if (@abs(y) < 0.35) g.modes.turned = false;
    if (g.modes.turned or g.hands[input.right].mode != .tool ) return;
    if (@abs(y) < 0.7 or @abs(y) <= @abs(x)) return;
    g.modes.turned = true;
    if (ring.adjust(g, y > 0) or (g.tool != .spawn and g.tool != .build)) return;
    g.state.turn = @intCast((@as(u32, g.state.turn) + @as(u32, if (y > 0) 1 else 3)) % 4);
}

/// A lever by itself is carried like any part.
fn mounted(g: *const Game, id: u32) bool {
    const index = g.doc.index(id) orelse return false;
    return g.sim.anchoredPart(&g.doc, id) or g.sim.assemblies.items[g.sim.states.items[index].assembly].count > 1;
}

/// Grips on a mounted lever pull it by moving the hand; a grip with a tool in hand puts the tool away.
pub fn grips(g: *Game) void {
    for (&g.hands, 0..) |*h, i| {
        if (h.lever) |*l| {
            const p = g.doc.part(l.part);
            if (p == null or !h.grip_down) {
                h.lever = null;
            } else {
                h.grip_was = true;
                const local = v.unapply(p.?.pose(), h.grip.position);
                const state = std.math.clamp(l.state + @round((l.from - local[2]) / lever_pull) * 0.5, 0, 1);
                if (state != p.?.state) {
                    p.?.state = state;
                    g.pulse(i, 0.5, 0.02);
                    g.sound(.{ .kind = .ratchet, .position = h.grip.position });
                    g.say("Lever {d:.0}%", .{state * 100});
                }
            }
            continue;
        }
        if (!h.gripPressed()) continue;
        if (h.hold == null and h.touching != 0) if (g.doc.part(h.touching)) |p| if (p.kind == .lever and mounted(g, p.id)) {
            h.lever = .{ .part = p.id, .from = v.unapply(p.pose(), h.grip.position)[2], .state = p.state };
            h.grip_was = true;
            g.pulse(i, 0.4, 0.03);
            continue;
        };
        if (h.mode == .running) h.grip_was = true;
        if (h.mode == .tool and g.seated == null) {
            h.grip_was = true;
            ring.take(g, null);
            g.pulse(i, 0.4, 0.03);
        }
    }
}

/// A: a tap sits down or gets off, held it locks the workpiece.
pub fn buttonA(g: *Game) void {
    const s = &g.modes;
    const r = &g.hands[input.right];
    s.lock = false;
    if (r.primaryPressed()) s.a_since = g.time;
    const since = s.a_since orelse return;
    if (r.now.primary) {
        if (g.time - since < lock_seconds) return;
        s.a_since = null;
        s.lock = true;
        g.pulse(input.right, 0.7, 0.05);
        return;
    }
    s.a_since = null;
    if (g.seated != null) return seat.leave(g);
    if (seatAt(g)) |id| seat.sit(g, id) catch |err| g.say("Cannot sit: {t}", .{err});
}

/// The seat a hand points at, else the nearest within reach.
fn seatAt(g: *const Game) ?u32 {
    for ([_]usize{ input.right, input.left }) |i| {
        const aim = g.hands[i].aim;
        if (aim.what != .part) continue;
        if (g.doc.index(aim.part)) |at| if (g.doc.parts.items[at].kind == .seat) return aim.part;
    }
    var best: ?u32 = null;
    var near: f32 = seat_reach;
    for (g.doc.parts.items) |p| {
        if (p.kind != .seat) continue;
        if (@abs(p.position[1] - g.feet) > 2) continue;
        const away = std.math.hypot(p.position[0] - g.head.position[0], p.position[2] - g.head.position[2]);
        if (away >= near) continue;
        near = away;
        best = p.id;
    }
    return best;
}

/// A ring let go at once and without a choice swaps to the tool held before.
pub fn quickTap(g: *const Game, opened: f64) bool {
    return g.time - opened < tap_seconds;
}
