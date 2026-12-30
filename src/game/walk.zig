//! The player on foot: stopped by anchored things and shut doors, stepping up floors, stairs and ramps.
const std = @import("std");
const v = @import("vec.zig");
const terrain = @import("../terrain.zig");
const model = @import("model.zig");
const Game = @import("game.zig").Game;

pub const radius = 0.2;
/// The highest ledge a step takes.
pub const step_up = 0.45;
/// Heights above the feet at which the body is tested.
const samples = [_]f32{ step_up + radius, 0.95, 1.25, 1.55 };

fn solid(g: *const Game, i: usize, p: model.Part) bool {
    return p.kind == .door or g.sim.assemblyOf(@intCast(i)).anchored;
}

/// The solid part that a player standing at x, z would be inside.
pub fn blocked(g: *const Game, x: f32, z: f32, feet: f32) ?model.Part {
    for (g.doc.parts.items, 0..) |p, i| {
        if (!solid(g, i, p)) continue;
        const dx = p.position[0] - x;
        const dz = p.position[2] - z;
        const half_sq = 0.25 * (p.size[0] * p.size[0] + p.size[1] * p.size[1] + p.size[2] * p.size[2]);
        const dx2 = dx * dx;
        const dz2 = dz * dz;
        // Conservative bound: (half + radius)^2 <= 2*(half^2 + radius^2)
        if (dx2 + dz2 > 2 * (half_sq + radius * radius)) continue;
        for (samples) |height| {
            if (v.boxDistance(p.pose(), p.half(), .{ x, feet + height, z }) < radius) return p;
        }
    }
    return null;
}

/// Height of the highest anchored surface under x, z that is not above `from`, else the land.
pub fn floorAt(g: *const Game, x: f32, z: f32, from: f32) f32 {
    var best = terrain.height(x, z);
    for (g.doc.parts.items, 0..) |p, i| {
        if (!g.sim.assemblyOf(@intCast(i)).anchored) continue;
        const dx = p.position[0] - x;
        const dz = p.position[2] - z;
        const half_sq = 0.25 * (p.size[0] * p.size[0] + p.size[1] * p.size[1] + p.size[2] * p.size[2]);
        if (dx * dx + dz * dz > half_sq) continue;
        if (v.rayBox(p.pose(), p.half(), .{ x, from, z }, .{ 0, -1, 0 })) |distance| best = @max(best, from - distance);
    }
    return best;
}

/// Whether a player standing at x, z would be inside a tree or a boulder.
pub fn inObstacle(x: f32, z: f32, feet: f32) bool {
    for (terrain.obstacles()) |o| {
        const dx = x - o.position[0];
        const dz = z - o.position[2];
        const r = o.radius + radius;
        if (dx * dx + dz * dz >= r * r) continue;
        const top = o.position[1] + if (o.kind == .boulder) o.radius else o.height;
        if (feet + step_up < top) return true;
    }
    return false;
}

/// Moves the player by `delta`, sliding along what is in the way, and settles the feet.
pub fn move(g: *Game, head: v.Vec3, delta: v.Vec3, dt: f32) void {
    var at: v.Vec3 = head;
    const stuck = blocked(g, at[0], at[2], g.feet) != null;
    for ([_]usize{ 0, 2 }) |axis| {
        if (delta[axis] == 0) continue;
        var next = at;
        next[axis] += delta[axis];
        if (inObstacle(next[0], next[2], g.feet) and !inObstacle(at[0], at[2], g.feet)) continue;
        if (!stuck) if (blocked(g, next[0], next[2], g.feet)) |hit| {
            if (hit.kind == .door and !g.frozen) push(g, hit, v.normalize(delta), dt);
            continue;
        };
        at = next;
    }
    g.rig = v.add(g.rig, v.sub(at, head));
    const floor = floorAt(g, at[0], at[2], g.feet + step_up);
    g.feet = if (floor > g.feet) @min(floor, g.feet + 3 * dt) else @max(floor, g.feet - 5 * dt);
}

/// Walking into a hinged door swings it.
fn push(g: *Game, door: model.Part, direction: v.Vec3, dt: f32) void {
    const body = g.sim.bodyOf(&g.doc, door.id);
    if (body == .world) return;
    g.sim.world.addImpulse(body, v.scale(direction, 90 * dt * g.clock.rate()), door.position);
}
