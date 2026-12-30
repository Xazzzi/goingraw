//! Walking machines: legs are chains of servos bound to "gait"; a torso gyro keeps them upright.
const std = @import("std");
const phys = @import("../phys.zig");
const v = @import("vec.zig");
const model = @import("model.zig");
const drive = @import("drive.zig");
const systems = @import("systems.zig");
const Game = @import("game.zig").Game;

const max_walkers = 8;
const max_legs = 6;

pub const tuning = struct {
    /// Seconds per step cycle and the share of it a foot is on the ground.
    pub const period = 1.0;
    pub const stance = 0.62;
    /// Shares of the leg's length.
    pub const stride = 0.36;
    pub const crouch = 0.07;
    pub const lift = 0.11;
    /// rad/s at full stick.
    pub const turn = 0.6;
};

/// A point in the torso's side view: forward and up.
const Flat = [2]f32;

const Leg = struct {
    /// Hip, knee and ankle joint ids.
    joints: [3]u32 = @splat(0),
    /// +1 if the joint turns its far part forward about the torso's right axis.
    signs: [3]f32 = @splat(1),
    count: u8 = 0,
    /// Hip to knee and knee to foot with every servo at zero.
    thigh: Flat = .{ 0, -1 },
    shin: Flat = .{ 0, -1 },
    /// Where the hip is along the torso, to the right and ahead.
    side: f32 = 0,
    ahead: f32 = 0,
    offset: f32 = 0,
    foot: phys.Body = .world,
    /// Height of the foot's centre of mass over its sole.
    sole: f32 = 0.1,

    fn length(l: Leg) f32 {
        return @sqrt(l.thigh[0] * l.thigh[0] + l.thigh[1] * l.thigh[1]) + @sqrt(l.shin[0] * l.shin[0] + l.shin[1] * l.shin[1]);
    }
};

pub const Walker = struct {
    /// A part of the torso, to find it again after an edit.
    part: u32,
    body: phys.Body,
    /// In the torso body's frame.
    up: v.Vec3,
    forward: v.Vec3,
    legs: [max_legs]Leg = @splat(.{}),
    count: u8 = 0,
    mass: f32 = 0,
    phase: f32 = 0,
    /// 0 standing, 1 stepping.
    amount: f32 = 0,
    move: f32 = 0,
    turn: f32 = 0,
    powered: bool = false,
};

pub const Walkers = struct {
    list: [max_walkers]Walker = undefined,
    count: usize = 0,
    generation: ?u32 = null,

    pub fn find(w: *const Walkers, body: phys.Body) ?*const Walker {
        for (w.list[0..w.count]) |*walker| if (walker.body == body) return walker;
        return null;
    }
};

fn gaited(j: model.Joint) bool {
    return j.kind == .servo and @as(drive.Control, @bitCast(j.control)).channel == .gait;
}

/// The assembly a walker's legs hang from: the one with a seat, else the one with most legs.
fn torsoOf(g: *Game, start: phys.Body, seen: *[64]phys.Body, seen_count: *usize) struct { body: phys.Body, part: u32 } {
    var at: usize = seen_count.*;
    seen[seen_count.*] = start;
    seen_count.* += 1;
    var best: phys.Body = start;
    var best_score: f32 = -1;
    var best_part: u32 = 0;
    while (at < seen_count.*) : (at += 1) {
        const body = seen[at];
        var legs: f32 = 0;
        var part: u32 = 0;
        for (g.doc.joints.items) |j| {
            if (!gaited(j) or j.a == 0) continue;
            const a = g.sim.bodyOf(&g.doc, j.a);
            const b = g.sim.bodyOf(&g.doc, j.b);
            const other = if (a == body) b else if (b == body) a else continue;
            legs += 1;
            part = if (a == body) j.a else j.b;
            if (std.mem.indexOfScalar(phys.Body, seen[0..seen_count.*], other) == null and seen_count.* < seen.len) {
                seen[seen_count.*] = other;
                seen_count.* += 1;
            }
        }
        var score = legs;
        for (g.doc.parts.items) |p| if (p.kind == .seat and g.sim.bodyOf(&g.doc, p.id) == body) {
            score += 100;
            part = p.id;
        };
        if (score > best_score) {
            best_score = score;
            best = body;
            best_part = part;
        }
    }
    return .{ .body = best, .part = best_part };
}

fn discover(g: *Game) void {
    const w = &g.walkers;
    var old = w.list;
    const old_count = w.count;
    w.count = 0;
    w.generation = g.sim.generation;
    var seen: [64]phys.Body = undefined;
    var seen_count: usize = 0;
    for (g.doc.joints.items) |j| {
        if (!gaited(j) or j.a == 0 or w.count == max_walkers) continue;
        const start = g.sim.bodyOf(&g.doc, j.a);
        if (start == .world or std.mem.indexOfScalar(phys.Body, seen[0..seen_count], start) != null) continue;
        if (seen_count + 16 > seen.len) break;
        const torso = torsoOf(g, start, &seen, &seen_count);
        var walker = build(g, torso.body, torso.part) orelse continue;
        for (old[0..old_count]) |o| if (o.part == walker.part) {
            walker.phase = o.phase;
            walker.amount = o.amount;
            walker.move = o.move;
            walker.turn = o.turn;
        };
        w.list[w.count] = walker;
        w.count += 1;
    }
}

/// A point of a part's frame in its body's frame.
fn inBody(g: *const Game, id: u32, point: v.Vec3) v.Vec3 {
    return v.apply(g.sim.localPose(g.doc.index(id).?), point);
}

const Step = struct { joint: model.Joint, near: u32, near_point: v.Vec3, far: u32, far_point: v.Vec3, sense: f32 };

/// The next servo down a leg from `body`, not going back over `used`.
fn step(g: *Game, body: phys.Body, used: []const u32) ?Step {
    for (g.doc.joints.items) |j| {
        if (!gaited(j) or j.a == 0 or std.mem.indexOfScalar(u32, used, j.id) != null) continue;
        if (g.sim.bodyOf(&g.doc, j.a) == body) return .{ .joint = j, .near = j.a, .near_point = j.anchor_a, .far = j.b, .far_point = j.anchor_b, .sense = 1 };
        if (g.sim.bodyOf(&g.doc, j.b) == body) return .{ .joint = j, .near = j.b, .near_point = j.anchor_b, .far = j.a, .far_point = j.anchor_a, .sense = -1 };
    }
    return null;
}

fn build(g: *Game, torso: phys.Body, part: u32) ?Walker {
    const index = g.doc.index(part) orelse return null;
    if (g.sim.assemblyOf(index).anchored) return null;
    const local = g.sim.localPose(index);
    const torso_pose = g.sim.world.pose(torso);
    var walker: Walker = .{ .part = part, .body = torso, .up = v.rotate(local.rotation, .{ 0, 1, 0 }), .forward = v.rotate(local.rotation, .{ 0, 0, -1 }), .mass = g.sim.world.mass(torso) };
    // without a seat the first hip's axis says which way is sideways
    const seated = g.doc.parts.items[index].kind == .seat;
    if (!seated) if (step(g, torso, &.{})) |first| {
        const j = first.joint;
        const axis = v.rotate(g.sim.localPose(g.doc.index(j.a).?).rotation, j.axis);
        const side = if (first.sense > 0) axis else v.rotate(v.conj(torso_pose.rotation), v.rotate(g.sim.world.pose(g.sim.bodyOf(&g.doc, j.a)).rotation, axis));
        walker.forward = v.normalize(v.cross(walker.up, side));
    };
    const right = v.normalize(v.cross(walker.forward, walker.up));
    const flat = struct {
        fn of(value: v.Vec3, forward: v.Vec3, up: v.Vec3) Flat {
            return .{ v.dot(value, forward), v.dot(value, up) };
        }
    }.of;

    var used: [max_legs * 3 + 1]u32 = undefined;
    var used_count: usize = 0;
    while (walker.count < max_legs and used_count < used.len) {
        const hip = step(g, torso, used[0..used_count]) orelse break;
        var leg: Leg = .{};
        var next = hip;
        var body = torso;
        // the far body against the torso with all servos at zero
        var rest = v.identity;
        var points: [3]v.Vec3 = undefined;
        // where the last joint holds `body`, in its frame
        var from: v.Vec3 = undefined;
        while (used_count < used.len) {
            const j = next.joint;
            used[used_count] = j.id;
            used_count += 1;
            const far = g.sim.bodyOf(&g.doc, next.far);
            const near_local = g.sim.localPose(g.doc.index(j.a).?).rotation;
            const near_body = g.sim.bodyOf(&g.doc, j.a);
            const near_rotation = g.sim.world.pose(body).rotation;
            const axis = v.rotate(g.sim.world.pose(near_body).rotation, v.rotate(near_local, j.axis));
            const axis_near = v.rotate(v.conj(near_rotation), axis);
            const in_torso = v.rotate(rest, axis_near);
            const relative = v.mul(v.conj(near_rotation), g.sim.world.pose(far).rotation);
            const zero = v.unit(v.mul(v.axisAngle(axis_near, -j.offset * next.sense), relative));
            const along = v.dot(v.normalize(in_torso), right);
            if (@abs(along) < 0.7) break;

            const near = inBody(g, next.near, next.near_point);
            points[leg.count] = if (leg.count == 0) near else v.add(points[leg.count - 1], v.rotate(rest, v.sub(near, from)));
            leg.joints[leg.count] = j.id;
            leg.signs[leg.count] = next.sense * std.math.sign(along);
            leg.count += 1;
            rest = v.unit(v.mul(rest, zero));
            body = far;
            from = inBody(g, next.far, next.far_point);
            if (leg.count == 3) break;
            next = step(g, body, used[0..used_count]) orelse break;
        }
        if (leg.count == 0) continue;

        // the last body is the foot when there is an ankle, else it is the shin
        var bottom: v.Vec3 = .{ 0, std.math.inf(f32), 0 };
        for (g.doc.parts.items) |p| {
            if (g.sim.bodyOf(&g.doc, p.id) != body) continue;
            const low = p.position[1] - v.extents(p.rotation, p.half())[1];
            if (low < bottom[1]) bottom = .{ p.position[0], low, p.position[2] };
        }
        if (!std.math.isFinite(bottom[1])) continue;
        leg.foot = body;
        leg.sole = @max(g.sim.world.centerOfMass(body)[1] - bottom[1], 0.02);
        const end = if (leg.count == 3) points[2] else v.add(points[leg.count - 1], v.rotate(rest, v.sub(v.rotate(v.conj(g.sim.world.pose(body).rotation), v.sub(bottom, g.sim.world.pose(body).position)), from)));
        const knee = if (leg.count >= 2) points[1] else v.scale(v.add(points[0], end), 0.5);
        leg.thigh = flat(v.sub(knee, points[0]), walker.forward, walker.up);
        leg.shin = flat(v.sub(end, knee), walker.forward, walker.up);
        const centre = v.rotate(v.conj(torso_pose.rotation), v.sub(g.sim.world.centerOfMass(torso), torso_pose.position));
        leg.side = v.dot(v.sub(points[0], centre), right);
        leg.ahead = v.dot(v.sub(points[0], centre), walker.forward);
        walker.legs[walker.count] = leg;
        walker.count += 1;
    }
    if (walker.count == 0) return null;

    var ahead: f32 = 0;
    for (walker.legs[0..walker.count]) |leg| ahead += leg.ahead / @as(f32, @floatFromInt(walker.count));
    for (walker.legs[0..walker.count]) |*leg| {
        const right_side: f32 = if (leg.side > 0) 0.5 else 0;
        const front: f32 = if (leg.ahead > ahead + 0.1) 0.5 else 0;
        leg.offset = @mod(right_side + front, 1);
    }
    // all that hangs from the torso
    var bodies: [64]phys.Body = undefined;
    var count: usize = 1;
    bodies[0] = torso;
    var at: usize = 1;
    var head: usize = 0;
    while (head < count) : (head += 1) {
        for (g.doc.joints.items) |j| {
            if (j.a == 0 or model.jointInfo(j.kind).link) continue;
            const a = g.sim.bodyOf(&g.doc, j.a);
            const b = g.sim.bodyOf(&g.doc, j.b);
            const other = if (a == bodies[head]) b else if (b == bodies[head]) a else continue;
            if (std.mem.indexOfScalar(phys.Body, bodies[0..count], other) != null or count == bodies.len) continue;
            bodies[count] = other;
            count += 1;
        }
    }
    while (at < count) : (at += 1) walker.mass += g.sim.world.mass(bodies[at]);
    return walker;
}

fn angle(p: Flat) f32 {
    return std.math.atan2(p[0], -p[1]);
}

/// Servo angles, in the torso's sense, that put the foot at `target` from the hip.
pub fn solve(thigh: Flat, shin: Flat, target: Flat) [3]f32 {
    // servos built on top of each other make segments of no length
    const l1 = @max(std.math.hypot(thigh[0], thigh[1]), 0.02);
    const l2 = @max(std.math.hypot(shin[0], shin[1]), 0.02);
    const reach = std.math.clamp(std.math.hypot(target[0], target[1]), @abs(l1 - l2) + 0.01, (l1 + l2) * 0.995);
    // knees bend forward unless the leg was built the other way
    const way: f32 = if (angle(thigh) - angle(shin) < -0.05) -1 else 1;
    const bend = way * std.math.acos(std.math.clamp((reach * reach - l1 * l1 - l2 * l2) / (2 * l1 * l2), -1, 1));
    const upper = angle(target) + std.math.atan2(l2 * @sin(bend), l1 + l2 * @cos(bend));
    const hip = upper - angle(thigh);
    const knee = (upper - bend) - angle(shin) - hip;
    return .{ hip, knee, -(hip + knee) };
}

fn approach(value: f32, to: f32, most: f32) f32 {
    return value + std.math.clamp(to - value, -most, most);
}

pub fn tick(g: *Game) void {
    if (g.walkers.generation != g.sim.generation) discover(g);
    for (g.walkers.list[0..g.walkers.count]) |*walker| walk(g, walker);
}

fn walk(g: *Game, w: *Walker) void {
    const dt = g.clock.dt;
    var move: f32 = 0;
    var turn: f32 = 0;
    const driven = g.seated != null and g.machine.has(w.body);
    if (driven) {
        move = g.controls.axes[1];
        turn = g.controls.axes[0];
    }

    var power: ?systems.Supply = null;
    for (w.legs[0..w.count]) |leg| {
        const j = g.doc.joint(leg.joints[0]) orelse return;
        power = power orelse systems.supply(g, j.*);
    }
    w.powered = power != null;
    if (power == null) {
        if (driven and (move != 0 or turn != 0)) g.say("No power: wire a battery to the frame", .{});
        return;
    }

    w.move = approach(w.move, move, 2 * dt);
    w.turn = approach(w.turn, turn, 3 * dt);
    const stepping = @abs(w.move) > 0.05 or @abs(w.turn) > 0.05;
    w.amount = approach(w.amount, if (stepping) 1 else 0, 3 * dt);
    if (w.amount > 0) w.phase = @mod(w.phase + dt / tuning.period, 1) else w.phase = 0;

    var length: f32 = 0;
    for (w.legs[0..w.count]) |leg| length += leg.length() / @as(f32, @floatFromInt(w.count));

    for (w.legs[0..w.count]) |leg| {
        const way = std.math.clamp(w.move - std.math.sign(leg.side) * w.turn, -1, 1);
        const stride = way * tuning.stride * leg.length();
        const p = @mod(w.phase + leg.offset, 1);
        var ahead: f32 = 0;
        var lift: f32 = 0;
        if (p < tuning.stance) {
            ahead = stride * (0.5 - p / tuning.stance);
        } else {
            const u = (p - tuning.stance) / (1 - tuning.stance);
            ahead = stride * (u * u * (3 - 2 * u) - 0.5);
            lift = tuning.lift * leg.length() * @sin(std.math.pi * u);
        }
        const target: Flat = .{ leg.thigh[0] + leg.shin[0] + ahead * w.amount, leg.thigh[1] + leg.shin[1] + (tuning.crouch * leg.length() + lift * w.amount) };
        var angles = solve(leg.thigh, leg.shin, target);
        if (leg.count == 1) angles[0] = std.math.atan2(ahead * w.amount, leg.length());
        for (leg.joints[0..leg.count], leg.signs[0..leg.count], angles[0..leg.count]) |id, sign, wanted| {
            const j = g.doc.joint(id) orelse continue;
            const c = g.sim.jointState(id) orelse continue;
            j.target = approach(j.target, wanted * sign, 4 * dt);
            drive.hold(c, j.*);
            // strong enough to carry the whole machine on one leg
            c.command.force = @max(j.force, w.mass * 9.81 * length * 0.4);
            if (g.sim.world.isJointValid(c.handle)) systems.draw(g, power.?.net, 0.2 * g.sim.world.motorForce(c.handle) * g.sim.world.jointSpeed(c.handle));
        }
    }
    balance(g, w, length);
}

/// The gyro: holds the torso level and helps it keep the speed asked for.
fn balance(g: *Game, w: *const Walker, length: f32) void {
    const world = &g.sim.world;
    const pose = world.pose(w.body);
    const up = v.rotate(pose.rotation, w.up);
    // beyond this it has fallen over and stays down
    if (up[1] < 0.55) return;
    const velocity = world.velocity(w.body);

    var grounded = false;
    for (w.legs[0..w.count]) |leg| {
        const from = world.centerOfMass(leg.foot);
        if (world.raycast(from, .{ 0, -(leg.sole + 0.12), 0 }, leg.foot) != null) {
            grounded = true;
            break;
        }
    }
    const strength = w.mass * 9.81 * length;
    var torque = v.scale(v.cross(up, .{ 0, 1, 0 }), strength * 4);
    const damping = w.mass * 3;
    torque[0] -= velocity.angular[0] * damping;
    torque[2] -= velocity.angular[2] * damping;
    if (grounded) {
        torque[1] = std.math.clamp((-w.turn * tuning.turn - velocity.angular[1]) * w.mass * 8, -strength, strength);

        var forward = v.rotate(pose.rotation, w.forward);
        forward[1] = 0;
        forward = v.normalize(forward);
        const speed = w.move * tuning.stride * length / (tuning.stance * tuning.period);
        var force = v.scale(v.sub(v.scale(forward, speed), .{ velocity.linear[0], 0, velocity.linear[2] }), w.mass * 4);
        const most = w.mass * 9.81 * 0.12;
        if (v.length(force) > most) force = v.scale(v.normalize(force), most);
        world.addForce(w.body, force, null);
    }
    world.addTorque(w.body, torque);
}
