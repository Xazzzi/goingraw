//! The one thing outlined under the right ray: it waits before it changes, and fades.
const std = @import("std");

/// A new target must stay under the ray this long, in s.
const dwell = 0.12;
/// The outline outlasts a ray that slips off by this long.
const linger = 0.25;
const fade_time = 0.15;

pub const Target = union(enum) { none, part: u32, joint: u32 };

pub const Highlight = struct {
    shown: Target = .none,
    /// How far the outline has faded in, 0 to 1.
    fade: f32 = 0,
    next: Target = .none,
    since: f32 = 0,

    pub fn update(h: *Highlight, seen: Target, dt: f32) void {
        if (std.meta.eql(seen, h.shown)) {
            h.since = 0;
            h.next = seen;
            if (seen != .none) h.fade = @min(1, h.fade + dt / fade_time);
            return;
        }
        if (!std.meta.eql(seen, h.next)) {
            h.next = seen;
            h.since = 0;
        }
        h.since += dt;
        if (h.since < @as(f32, if (seen == .none) linger else dwell)) return;
        h.fade = @max(0, h.fade - dt / fade_time);
        if (h.shown == .none or h.fade == 0) h.shown = seen;
    }
};

test "a target must dwell, outlasts a slip, and fades out before the next" {
    var h: Highlight = .{};
    h.update(.{ .part = 1 }, 0.05);
    try std.testing.expectEqual(Target.none, h.shown);
    for (0..10) |_| h.update(.{ .part = 1 }, 0.05);
    try std.testing.expectEqual(@as(f32, 1), h.fade);
    for (0..3) |_| h.update(.none, 0.05);
    h.update(.{ .part = 2 }, 0.05);
    try std.testing.expectEqual(Target{ .part = 1 }, h.shown);
    try std.testing.expectEqual(@as(f32, 1), h.fade);
    for (0..12) |_| h.update(.{ .part = 2 }, 0.05);
    try std.testing.expectEqual(Target{ .part = 2 }, h.shown);
}
