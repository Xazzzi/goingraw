//! Where a panel that floats with the body is: it follows the head lazily, in tracking space.
const std = @import("std");
const v = @import("vec.zig");
const menu = @import("menu.zig");

/// The head may turn and move this far before the panel follows.
const slack_yaw = 0.95;
const slack_move = 0.25;
const slack_height = 0.2;
/// How fast it then catches up, in 1/s.
const rate = 4.0;

pub const Follow = struct {
    set: bool = false,
    position: v.Vec3 = .{ 0, 0, 0 },
    yaw: f32 = 0,
    turning: bool = false,
    walking: bool = false,
    rising: bool = false,

    /// `head` is in tracking space, so walking and turning with the sticks carry the panel.
    pub fn update(f: *Follow, head: v.Pose, dt: f32) void {
        // the head's right stays level however far it looks down
        const right = v.rotate(head.rotation, .{ 1, 0, 0 });
        const yaw = std.math.atan2(-right[2], right[0]);
        if (!f.set) {
            f.* = .{ .set = true, .position = head.position, .yaw = yaw };
            return;
        }
        const share = 1 - @exp(-rate * dt);
        const turn = std.math.wrap(yaw - f.yaw, std.math.pi);
        if (@abs(turn) > slack_yaw) f.turning = true;
        if (f.turning) f.yaw += turn * share;
        if (@abs(turn) < 0.15) f.turning = false;

        const dx = head.position[0] - f.position[0];
        const dz = head.position[2] - f.position[2];
        const off = std.math.hypot(dx, dz);
        if (off > slack_move) f.walking = true;
        if (f.walking) {
            f.position[0] += dx * share;
            f.position[2] += dz * share;
        }
        if (off < 0.03) f.walking = false;

        const dy = head.position[1] - f.position[1];
        if (@abs(dy) > slack_height) f.rising = true;
        if (f.rising) f.position[1] += dy * share;
        if (@abs(dy) < 0.03) f.rising = false;
    }

    /// A panel `aside` radians to the left of ahead and `drop` below the eyes, turned to them.
    pub fn pose(f: Follow, world_from_stage: v.Pose, aside: f32, distance: f32, drop: f32) v.Pose {
        const ahead = v.rotate(v.yaw(f.yaw + aside), .{ 0, 0, -distance });
        const at = v.add(f.position, .{ ahead[0], -drop, ahead[2] });
        return menu.facing(v.apply(world_from_stage, at), v.apply(world_from_stage, f.position));
    }
};
