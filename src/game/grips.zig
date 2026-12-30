//! How each tool sits in the hand: palm-seated anchor poses and exact handle colliders
//! for HL: Alyx style per-finger curl-to-contact solving.
const std = @import("std");
const v = @import("vec.zig");
const ring = @import("ring.zig");
const figure = @import("figure.zig");

pub const Grip = struct {
    /// The hand's local frame relative to the tool: -Y along fingers, -Z thumb side, +X dorsal.
    pose: v.Pose = .{},
    /// Extra pitch/roll applied to the tool relative to the aim ray (e.g. tilting a hammer/crowbar up out of the fist).
    tool_tilt: v.Quat = v.identity,
    /// Radius of the handle, for fallback finger curl.
    radius: f32 = 0.018,
    /// A gun, pen, or aimed tool points where the hand aims.
    points: bool = true,
    /// Analytical handle/body colliders + trigger target in tool space for live curl-to-contact solving.
    collider: figure.GripCollider = .{},
};

fn deg(a: f32) f32 {
    return a * std.math.pi / 180.0;
}

/// Computes `tool_from_hand.position` so the right hand's palm surface (X = +0.016)
/// sits flush against a handle of half-thickness `rx` centered at `handle_tool`.
fn seatPalm(rot: v.Quat, handle_tool: v.Vec3, rx: f32, y_off: f32, z_off: f32) v.Pose {
    const h_hand: v.Vec3 = .{ 0.016 - rx, -0.014 + y_off, 0.010 + z_off };
    return .{
        .position = v.sub(handle_tool, v.rotate(rot, h_hand)),
        .rotation = rot,
    };
}

/// Pistol grip leans ~18° back from vertical (72° pitch from horizontal).
const pistol = v.axisAngle(.{ 1, 0, 0 }, deg(72.0));
/// Spray can is held high on the shoulder so the index finger arches cleanly onto the top nozzle.
const spray_rot = v.unit(v.mul(v.axisAngle(.{ 1, 0, 0 }, deg(72.0)), v.axisAngle(.{ 0, 0, 1 }, deg(-14.0))));
/// Tape measure is cradled in a palmar/spherical grasp with thumb over the top lock.
const tape_rot = v.unit(v.mul(v.axisAngle(.{ 1, 0, 0 }, deg(66.0)), v.axisAngle(.{ 0, 0, 1 }, deg(-14.0))));
/// Bar/handle tools run across the palm at a slight natural diagonal (Taylor & Schwarz p. 27).
const bar_rot = v.unit(v.mul(v.axisAngle(.{ 1, 0, 0 }, deg(14.0)), v.axisAngle(.{ 0, 0, 1 }, deg(-6.0))));
/// Overhand power grip on the angle grinder rubber body (tool_tilt rolls the disc away from the player).
const grinder_rot = v.unit(v.mul(v.axisAngle(.{ 0, 0, 1 }, deg(-105.0)), v.axisAngle(.{ 1, 0, 0 }, deg(18.0))));
/// Tripod writing grip: maps hand-space shaft axis (web -> pinch point) onto tool -Z (pencil tip).
const pencil_rot = blk: {
    const web_h: v.Vec3 = .{ 0.018, -0.012, -0.018 };
    const pinch_h: v.Vec3 = .{ -0.016, -0.068, -0.022 };
    const d_hand = v.normalize(v.sub(pinch_h, web_h));
    const base = v.fromTo(d_hand, .{ 0, 0, -1 });
    break :blk v.unit(v.mul(base, v.axisAngle(.{ 0, 0, 1 }, deg(18.0))));
};
const pencil_pose: v.Pose = .{
    .position = v.sub(.{ 0, 0, -0.065 }, v.rotate(pencil_rot, .{ -0.016, -0.068, -0.022 })),
    .rotation = pencil_rot,
};

pub fn of(kind: ring.Kind) Grip {
    return switch (kind) {
        .drill => .{
            .pose = seatPalm(pistol, .{ 0.002, -0.025, 0.015 }, 0.018, 0, 0),
            .radius = 0.019,
            .collider = .{
                .shapes = .{
                    .{ .capsule = .{ .a = .{ 0.002, 0.025, 0.005 }, .b = .{ 0.002, -0.075, 0.028 }, .r = 0.019 } },
                    .{ .box = .{ .center = .{ 0.002, 0.055, -0.02 }, .half = .{ 0.024, 0.028, 0.07 }, .r = 0.004 } },
                    null,
                    null,
                },
                .trigger_pos = .{ 0.002, -0.004, -0.024 },
                .style = .pistol,
            },
        },
        .nailer => .{
            .pose = seatPalm(pistol, .{ 0, -0.026, 0.004 }, 0.016, 0, 0),
            .radius = 0.018,
            .collider = .{
                .shapes = .{
                    .{ .capsule = .{ .a = .{ 0, 0.016, -0.012 }, .b = .{ 0, -0.066, 0.016 }, .r = 0.017 } },
                    .{ .box = .{ .center = .{ 0, 0.062, -0.04 }, .half = .{ 0.036, 0.038, 0.06 }, .r = 0.004 } },
                    null,
                    null,
                },
                .trigger_pos = .{ 0, 0.004, -0.033 },
                .style = .pistol,
            },
        },
        .impact => .{
            .pose = seatPalm(pistol, .{ 0, -0.030, 0.004 }, 0.016, 0, 0),
            .radius = 0.018,
            .collider = .{
                .shapes = .{
                    .{ .capsule = .{ .a = .{ 0, 0.014, -0.012 }, .b = .{ 0, -0.072, 0.016 }, .r = 0.017 } },
                    .{ .box = .{ .center = .{ 0, 0.050, -0.03 }, .half = .{ 0.032, 0.034, 0.055 }, .r = 0.004 } },
                    null,
                    null,
                },
                .trigger_pos = .{ 0, 0.000, -0.030 },
                .style = .pistol,
            },
        },
        .welder => .{
            .pose = seatPalm(pistol, .{ 0, -0.018, 0.004 }, 0.016, 0, 0),
            .radius = 0.017,
            .collider = .{
                .shapes = .{
                    .{ .capsule = .{ .a = .{ 0, 0.035, -0.020 }, .b = .{ 0, -0.070, 0.024 }, .r = 0.017 } },
                    .{ .capsule = .{ .a = .{ 0, 0.046, 0.015 }, .b = .{ 0, 0.046, -0.055 }, .r = 0.020 } },
                    null,
                    null,
                },
                .trigger_pos = .{ 0, 0.008, -0.026 },
                .style = .pistol,
            },
        },
        .fabricator => .{
            .pose = seatPalm(pistol, .{ 0, -0.020, 0.004 }, 0.016, 0, 0),
            .radius = 0.017,
            .collider = .{
                .shapes = .{
                    .{ .capsule = .{ .a = .{ 0, 0.028, -0.016 }, .b = .{ 0, -0.068, 0.018 }, .r = 0.017 } },
                    .{ .box = .{ .center = .{ 0, 0.047, -0.015 }, .half = .{ 0.027, 0.030, 0.055 }, .r = 0.004 } },
                    null,
                    null,
                },
                .trigger_pos = .{ 0, 0.006, -0.030 },
                .style = .pistol,
            },
        },
        .decals => .{
            .pose = seatPalm(pistol, .{ 0, -0.024, 0.004 }, 0.016, 0, 0),
            .radius = 0.017,
            .collider = .{
                .shapes = .{
                    .{ .capsule = .{ .a = .{ 0, 0.024, -0.014 }, .b = .{ 0, -0.072, 0.016 }, .r = 0.017 } },
                    .{ .box = .{ .center = .{ 0, 0.042, -0.015 }, .half = .{ 0.022, 0.025, 0.055 }, .r = 0.004 } },
                    null,
                    null,
                },
                .trigger_pos = .{ 0, 0.004, -0.030 },
                .style = .pistol,
            },
        },
        .cable => .{
            .pose = seatPalm(pistol, .{ 0, -0.050, 0.004 }, 0.015, 0, 0),
            .radius = 0.015,
            .collider = .{
                .shapes = .{
                    .{ .capsule = .{ .a = .{ 0, -0.012, -0.006 }, .b = .{ 0, -0.078, 0.006 }, .r = 0.015 } },
                    null,
                    null,
                    null,
                },
                .style = .power,
            },
        },
        .scanner => .{
            .pose = seatPalm(v.axisAngle(.{ 1, 0, 0 }, deg(74.0)), .{ 0, -0.050, -0.030 }, 0.017, 0, 0),
            .radius = 0.018,
            .collider = .{
                .shapes = .{
                    .{ .box = .{ .center = .{ 0, -0.045, -0.040 }, .half = .{ 0.0175, 0.035, 0.020 }, .r = 0.003 } },
                    .{ .box = .{ .center = .{ 0, 0.020, -0.060 }, .half = .{ 0.050, 0.0375, 0.025 }, .r = 0.003 } },
                    null,
                    null,
                },
                .trigger_pos = .{ 0, -0.028, -0.062 },
                .style = .pistol,
            },
        },
        .spray => .{
            .pose = seatPalm(spray_rot, .{ 0, 0.056, 0.008 }, 0.038, -0.006, 0),
            .radius = 0.038,
            .collider = .{
                .shapes = .{
                    .{ .capsule = .{ .a = .{ 0, -0.095, 0 }, .b = .{ 0, 0.088, 0 }, .r = 0.038 } },
                    null,
                    null,
                    null,
                },
                .trigger_pos = .{ 0, 0.114, 0.002 },
                .style = .spray,
            },
        },
        .tape => .{
            .pose = seatPalm(tape_rot, .{ 0, 0.016, 0.008 }, 0.018, 0, 0),
            .radius = 0.026,
            .collider = .{
                .shapes = .{
                    .{ .box = .{ .center = .{ 0, 0.018, -0.004 }, .half = .{ 0.018, 0.034, 0.038 }, .r = 0.006 } },
                    null,
                    null,
                    null,
                },
                .style = .power,
            },
        },
        .pencil => .{
            .pose = pencil_pose,
            .radius = 0.006,
            .collider = .{
                .shapes = .{
                    .{ .capsule = .{ .a = .{ 0, 0, -0.115 }, .b = .{ 0, 0, 0.085 }, .r = 0.0065 } },
                    null,
                    null,
                    null,
                },
                .style = .pencil,
            },
        },
        .hammer => .{
            .pose = seatPalm(bar_rot, .{ 0, 0, 0.005 }, 0.013, 0, 0),
            .tool_tilt = v.axisAngle(.{ 1, 0, 0 }, deg(48.0)),
            .radius = 0.014,
            .collider = .{
                .shapes = .{
                    .{ .capsule = .{ .a = .{ 0, 0, 0.07 }, .b = .{ 0, 0, -0.25 }, .r = 0.0135 } },
                    null,
                    null,
                    null,
                },
                .style = .power,
            },
        },
        .wrench => .{
            .pose = seatPalm(bar_rot, .{ 0, 0, 0.005 }, 0.010, 0, 0),
            .tool_tilt = v.axisAngle(.{ 1, 0, 0 }, deg(44.0)),
            .radius = 0.011,
            .collider = .{
                .shapes = .{
                    .{ .box = .{ .center = .{ 0, 0, -0.04 }, .half = .{ 0.009, 0.012, 0.13 }, .r = 0.002 } },
                    null,
                    null,
                    null,
                },
                .style = .power,
            },
        },
        .crowbar => .{
            .pose = seatPalm(bar_rot, .{ -0.004, 0, -0.010 }, 0.010, 0, 0),
            .tool_tilt = v.axisAngle(.{ 1, 0, 0 }, deg(42.0)),
            .radius = 0.011,
            .collider = .{
                .shapes = .{
                    .{ .capsule = .{ .a = .{ -0.004, 0, 0.14 }, .b = .{ -0.004, 0, -0.28 }, .r = 0.010 } },
                    null,
                    null,
                    null,
                },
                .style = .power,
            },
        },
        .trowel => .{
            .pose = seatPalm(bar_rot, .{ 0, 0, 0.012 }, 0.016, 0, 0),
            .tool_tilt = v.axisAngle(.{ 1, 0, 0 }, deg(36.0)),
            .radius = 0.016,
            .collider = .{
                .shapes = .{
                    .{ .capsule = .{ .a = .{ 0, 0, 0.062 }, .b = .{ 0, 0, -0.045 }, .r = 0.0165 } },
                    null,
                    null,
                    null,
                },
                .style = .power,
            },
        },
        .protractor => .{
            .pose = seatPalm(bar_rot, .{ 0.006, 0, 0.042 }, 0.010, 0, 0),
            .tool_tilt = v.axisAngle(.{ 1, 0, 0 }, deg(40.0)),
            .radius = 0.012,
            .collider = .{
                .shapes = .{
                    .{ .box = .{ .center = .{ 0.006, 0, -0.045 }, .half = .{ 0.007, 0.012, 0.13 }, .r = 0.002 } },
                    null,
                    null,
                    null,
                },
                .style = .power,
            },
        },
        // Angle grinder: rolled +105° so the guard shields the player and the spinning disc faces down/away.
        .grinder => .{
            .pose = seatPalm(grinder_rot, .{ 0, 0.002, 0.015 }, 0.020, 0, 0),
            .tool_tilt = v.axisAngle(.{ 0, 0, 1 }, deg(105.0)),
            .radius = 0.021,
            .collider = .{
                .shapes = .{
                    .{ .capsule = .{ .a = .{ 0, 0.004, -0.036 }, .b = .{ 0, 0, 0.072 }, .r = 0.021 } },
                    .{ .box = .{ .center = .{ 0, -0.002, 0.116 }, .half = .{ 0.034, 0.040, 0.026 }, .r = 0.004 } },
                    null,
                    null,
                },
                .style = .power,
            },
        },
    };
}
