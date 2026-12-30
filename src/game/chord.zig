//! Index trigger and grip of one controller pressed together. Holds back the first of the two for
//! `window` seconds, so that neither acts when the other follows.
const std = @import("std");

pub const window = 0.09;

pub const Output = struct {
    trigger: bool = false,
    grip: bool = false,
    /// The two have just come together.
    began: bool = false,
};

pub const Chord = struct {
    state: enum { idle, pending, single, chord, draining } = .idle,
    since: f32 = 0,
    /// What is waiting.
    first_trigger: bool = false,

    /// Both are still held since they came together.
    pub fn held(c: Chord) bool {
        return c.state == .chord;
    }

    /// Takes what is physically down and gives what the game may see.
    pub fn update(c: *Chord, trigger: bool, grip: bool, dt: f32) Output {
        return c.updateWith(trigger, grip, dt, false);
    }

    /// When `immediate` is true (e.g. aiming at a panel or holding a part), the first button passes
    /// at once without waiting for the chord window.
    pub fn updateWith(c: *Chord, trigger: bool, grip: bool, dt: f32, immediate: bool) Output {
        const both = trigger and grip;
        const neither = !trigger and !grip;
        switch (c.state) {
            .idle => {
                if (both) {
                    c.state = .chord;
                    return .{ .began = true };
                }
                if (immediate) {
                    if (!neither) c.state = .single;
                    return .{ .trigger = trigger, .grip = grip };
                }
                if (!neither) c.* = .{ .state = .pending, .first_trigger = trigger };
                return .{};
            },
            .pending => {
                if (immediate) {
                    c.state = if (neither) .idle else .single;
                    return .{ .trigger = trigger, .grip = grip };
                }
                if (both) {
                    c.state = .chord;
                    return .{ .began = true };
                }
                c.since += dt;
                // let go before the window closed: a press of one frame
                if (neither or trigger != c.first_trigger) {
                    c.state = .idle;
                    return .{ .trigger = c.first_trigger, .grip = !c.first_trigger };
                }
                if (c.since < window) return .{};
                c.state = .single;
                return .{ .trigger = trigger, .grip = grip };
            },
            .single => {
                if (neither) c.state = .idle;
                return .{ .trigger = trigger, .grip = grip };
            },
            .chord, .draining => {
                c.state = if (neither) .idle else if (both and c.state == .chord) .chord else .draining;
                return .{};
            },
        }
    }
};

const testing = std.testing;

fn expect(out: Output, trigger: bool, grip: bool, began: bool) !void {
    try testing.expectEqual(Output{ .trigger = trigger, .grip = grip, .began = began }, out);
}

test "one button passes after the window, or as a press of one frame when let go sooner" {
    var c: Chord = .{};
    try expect(c.update(true, false, 0.01), false, false, false);
    try expect(c.update(true, false, window), true, false, false);
    try expect(c.update(true, false, 0.01), true, false, false);
    // the other one later is not a chord
    try expect(c.update(true, true, 0.01), true, true, false);
    try expect(c.update(false, false, 0.01), false, false, false);
    try expect(c.update(false, true, 0.01), false, false, false);
    try expect(c.update(false, false, 0.01), false, true, false);
    try expect(c.update(false, false, 0.01), false, false, false);
}

test "a chord in either order shows neither button until both are up" {
    for ([_]bool{ true, false }) |trigger_first| {
        var c: Chord = .{};
        try expect(c.update(trigger_first, !trigger_first, 0.01), false, false, false);
        try expect(c.update(true, true, 0.03), false, false, true);
        try testing.expect(c.held());
        try expect(c.update(true, true, 1), false, false, false);
        try expect(c.update(trigger_first, !trigger_first, 0.01), false, false, false);
        try testing.expect(!c.held());
        // pressing the released one again does not start another while the first is still down
        try expect(c.update(true, true, 0.01), false, false, false);
        try expect(c.update(false, false, 0.01), false, false, false);
        try expect(c.update(true, true, 0.01), false, false, true);
    }
}

test "immediate mode passes the first button on frame 0 without waiting for the window" {
    var c: Chord = .{};
    try expect(c.updateWith(true, false, 0.01, true), true, false, false);
    try expect(c.updateWith(false, false, 0.01, true), false, false, false);
    try expect(c.updateWith(false, true, 0.01, true), false, true, false);
    try expect(c.updateWith(false, false, 0.01, true), false, false, false);
    // an active chord still drains cleanly even if immediate turns on mid-chord
    try expect(c.updateWith(true, true, 0.01, false), false, false, true);
    try expect(c.updateWith(true, false, 0.01, true), false, false, false);
    try expect(c.updateWith(false, false, 0.01, true), false, false, false);
}
