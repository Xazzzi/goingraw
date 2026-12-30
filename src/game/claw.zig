//! Claws of the seated machine: a held trigger clamps what is in front of the claw on that side.
const std = @import("std");
const phys = @import("../phys.zig");
const input = @import("../input.zig");
const v = @import("vec.zig");
const model = @import("model.zig");
const Game = @import("game.zig").Game;

const reach = 0.2;
const max_claws = 8;

pub const Claws = struct {
    held: [max_claws]struct { part: u32 = 0, joint: phys.Joint = .none } = @splat(.{}),

    pub fn find(c: *const Claws, part: u32) ?phys.Joint {
        for (c.held) |h| if (h.part == part) return h.joint;
        return null;
    }
};

/// Where a claw closes: just ahead of its jaws, which point along local -Z.
pub fn mouth(p: model.Part) v.Vec3 {
    return v.apply(p.pose(), .{ 0, 0, -p.size[2] / 2 - 0.08 });
}

fn grabbable(g: *Game, p: model.Part) ?phys.Body {
    var hits: [8]phys.Hit = undefined;
    for (g.sim.world.overlap(phys.Shape.sphere(reach).at(mouth(p)), 0, &hits)) |hit| {
        const index = g.sim.partOfHit(hit) orelse continue;
        if (g.sim.assemblyOf(index).anchored or g.machine.has(hit.body)) continue;
        return hit.body;
    }
    return null;
}

pub fn tick(g: *Game) void {
    const seat = if (g.seated) |s| g.doc.part(s.part) else null;
    for (&g.claws.held) |*h| {
        if (h.part == 0) continue;
        const p = g.doc.part(h.part);
        if (seat == null or p == null or !g.sim.world.isJointValid(h.joint)) release(g, h.part);
    }
    for (g.doc.parts.items) |*p| {
        if (p.kind != .claw) continue;
        const body = g.sim.bodyOf(&g.doc, p.id);
        const mine = seat != null and g.machine.has(body);
        var pull: f32 = 0;
        if (mine) {
            const right = v.dot(v.sub(p.position, seat.?.position), v.rotate(seat.?.rotation, .{ 1, 0, 0 })) > 0;
            pull = g.hands[if (right) input.right else input.left].now.trigger;
        }
        const closed = pull > (if (p.state > 0.5) @as(f32, 0.35) else 0.6);
        if (!closed) {
            release(g, p.id);
        } else if (g.claws.find(p.id) == null) if (grabbable(g, p.*)) |other| {
            for (&g.claws.held) |*h| {
                if (h.part != 0) continue;
                const joint = g.sim.world.fixed(body, other) catch break;
                h.* = .{ .part = p.id, .joint = joint };
                g.say("Grabbed", .{});
                g.pulse(if (pull == g.hands[input.right].now.trigger) input.right else input.left, 0.8, 0.05);
                break;
            }
        };
        p.state = @floatFromInt(@intFromBool(closed));
    }
}

fn release(g: *Game, part: u32) void {
    for (&g.claws.held) |*h| {
        if (h.part != part) continue;
        if (g.sim.world.isJointValid(h.joint)) g.sim.world.destroyJoint(h.joint);
        h.* = .{};
        g.wakeAll();
    }
}
