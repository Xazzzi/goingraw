//! What the player does in one frame. Poses are in tracking space; buttons are "held" states.
const phys = @import("phys.zig");

pub const Hand = struct {
    tracked: bool = false,
    grip: phys.Pose = .{},
    aim: phys.Pose = .{},
    trigger: f32 = 0,
    squeeze: f32 = 0,
    /// Right and up, -1 to 1.
    stick: [2]f32 = .{ 0, 0 },
    /// X on the left, A on the right.
    primary: bool = false,
    /// Y on the left, B on the right.
    secondary: bool = false,
    stick_click: bool = false,
};

pub const left = 0;
pub const right = 1;

pub const Input = struct {
    dt: f32 = phys.tick,
    head: phys.Pose = .{ .position = .{ 0, 1.6, 0 } },
    /// Whether tracking space has its origin on the floor. If not, it starts at the head.
    stage: bool = true,
    hands: [2]Hand = .{ .{}, .{} },
};

/// A vibration the game asks of a controller this frame; amplitude 0 is none.
pub const Haptic = struct { amplitude: f32 = 0, seconds: f32 = 0 };
