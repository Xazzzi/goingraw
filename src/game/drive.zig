//! Motors, engines and servos: turns what they are told into motor commands on the physics joints.
const std = @import("std");
const phys = @import("../phys.zig");
const v = @import("vec.zig");
const model = @import("model.zig");
const catalog = @import("catalog.zig");
const sim_mod = @import("sim.zig");
const systems = @import("systems.zig");
const walker = @import("walker.zig");
const claw = @import("claw.zig");
const belt = @import("belt.zig");
const logic = @import("logic.zig");
const heat = @import("heat.zig");
const Game = @import("game.zig").Game;

pub const engine = struct {
    /// Nm and rad/s at the output of a shaft with ratio 1.
    pub const torque = 220.0;
    pub const top_speed = 55.0;
    /// Nm that slows the output when the throttle is shut.
    pub const drag = 6.0;
    /// Litres per second idling, and per joule of work.
    pub const idle_fuel = 0.0003;
    pub const work_fuel = 1.0 / 8.0e6;

    /// Torque at a share of the top speed.
    pub fn curve(x: f32) f32 {
        return torque * std.math.clamp(0.75 + x - x * x, 0, 1);
    }
};

/// From `bus_steer` on, the joint follows that line of the bus it is powered from.
pub const Channel = enum(u7) { auto, off, triggers, left_x, left_y, right_x, right_y, grips, gait, bus_steer, bus_throttle, bus_brake, bus_lights, bus_a, bus_b, bus_c, bus_d, bus_e, bus_f };

pub fn line(c: Channel) ?logic.Signal {
    const i = @backingInt(c);
    const first = @backingInt(Channel.bus_steer);
    return if (i < first) null else @fromBackingInt(@intCast(i - first + 1));
}
/// How Joint.control is laid out.
pub const Control = packed struct(u8) { channel: Channel = .auto, reversed: bool = false };

pub const channel_names = std.enums.directEnumArray(Channel, []const u8, 0, .{
    .auto = "auto",
    .off = "off",
    .triggers = "triggers",
    .left_x = "L stick X",
    .left_y = "L stick Y",
    .right_x = "R stick X",
    .right_y = "R stick Y",
    .grips = "grips",
    .gait = "gait (legs)",
    .bus_steer = "bus Steer",
    .bus_throttle = "bus Throttle",
    .bus_brake = "bus Brake",
    .bus_lights = "bus Lights",
    .bus_a = "bus A",
    .bus_b = "bus B",
    .bus_c = "bus C",
    .bus_d = "bus D",
    .bus_e = "bus E",
    .bus_f = "bus F",
});

/// Every value the bind tool steps through.
pub fn nextControl(value: u8) u8 {
    var c: Control = @bitCast(value);
    if (c.channel == .auto) return @bitCast(Control{ .channel = .triggers });
    if (c.channel == .off) return 0;
    if (c.channel != .bus_f) {
        c.channel = @fromBackingInt(@backingInt(c.channel) + 1);
    } else c = if (c.reversed) .{ .channel = .off } else .{ .channel = .triggers, .reversed = true };
    return @bitCast(c);
}

const Binding = struct {
    joint: u32,
    channel: Channel,
    /// Turns the input into the joint's own direction.
    sign: f32,
};

/// What the occupied seat controls; looked up again when the construction changes.
pub const Machine = struct {
    seat: u32 = 0,
    generation: u32 = 0,
    bodies: std.ArrayList(phys.Body) = .empty,
    bindings: std.ArrayList(Binding) = .empty,
    wheels: std.ArrayList(u32) = .empty,
    mass: f32 = 0,
    /// Channels the player has bound something to, and the triggers of claws.
    wired: std.EnumSet(Channel) = .empty,
    /// The left stick goes and brakes, unless the triggers or its own up and down are taken.
    stick_drives: bool = true,

    pub fn deinit(m: *Machine, gpa: std.mem.Allocator) void {
        m.bodies.deinit(gpa);
        m.bindings.deinit(gpa);
        m.wheels.deinit(gpa);
    }

    pub fn binding(m: *const Machine, joint: u32) ?Binding {
        for (m.bindings.items) |b| if (b.joint == joint) return b;
        return null;
    }
    pub fn has(m: *const Machine, body: phys.Body) bool {
        return std.mem.indexOfScalar(phys.Body, m.bodies.items, body) != null;
    }
};

fn steerable(kind: model.JointKind) bool {
    return switch (kind) {
        .motor, .piston, .servo, .steer, .shaft, .belt => true,
        else => false,
    };
}

/// Resolved again when the construction or the seat has changed.
pub fn current(g: *Game, seat_id: u32) !void {
    if (g.machine.seat != seat_id or g.machine.generation != g.sim.generation) try resolve(g, seat_id);
}

/// Walks the joints from the seat and gives everything that can move an input.
pub fn resolve(g: *Game, seat_id: u32) !void {
    const m = &g.machine;
    m.seat = seat_id;
    m.generation = g.sim.generation;
    m.bodies.clearRetainingCapacity();
    m.bindings.clearRetainingCapacity();
    m.wheels.clearRetainingCapacity();
    m.mass = 0;
    const seat_index = g.doc.index(seat_id) orelse return;
    const seat_part = g.doc.parts.items[seat_index];
    try m.bodies.append(g.gpa, g.sim.bodyOf(&g.doc, seat_id));
    var at: usize = 0;
    while (at < m.bodies.items.len) : (at += 1) {
        const body = m.bodies.items[at];
        if (at > 0 and anchored(g, body)) continue;
        for (g.doc.joints.items) |j| {
            if (j.a == 0 or model.jointInfo(j.kind).link) continue;
            const a = g.sim.bodyOf(&g.doc, j.a);
            const b = g.sim.bodyOf(&g.doc, j.b);
            const other = if (a == body) b else if (b == body) a else continue;
            if (!m.has(other)) try m.bodies.append(g.gpa, other);
        }
    }
    for (m.bodies.items) |body| if (!anchored(g, body)) {
        m.mass += g.sim.world.mass(body);
    };

    const right = v.rotate(seat_part.rotation, .{ 1, 0, 0 });
    const forward = v.rotate(seat_part.rotation, .{ 0, 0, -1 });
    var middle: v.Vec3 = .{ 0, 0, 0 };
    for (g.sim.joint_states.items) |c| {
        if (c.wheel == 0 or !m.has(c.b) or !(c.kind == .hinge or c.kind == .motor)) continue;
        try m.wheels.append(g.gpa, c.id);
        middle = v.add(middle, sim_mod.Sim.anchors(&g.doc, g.doc.joint(c.id).?.*)[0]);
    }
    if (m.wheels.items.len > 0) middle = v.scale(middle, 1 / @as(f32, @floatFromInt(m.wheels.items.len)));

    var used: std.EnumSet(Channel) = .empty;
    for (g.doc.joints.items) |j| {
        if (steerable(j.kind) and m.has(g.sim.bodyOf(&g.doc, j.b))) used.insert(@as(Control, @bitCast(j.control)).channel);
    }
    // the left stick walks a machine with legs
    if (used.contains(.gait)) {
        used.insert(.left_x);
        used.insert(.left_y);
    }
    m.wired = used;
    for (g.doc.parts.items) |p| if (p.kind == .claw and m.has(g.sim.bodyOf(&g.doc, p.id))) m.wired.insert(.triggers);
    m.stick_drives = !used.contains(.triggers) and !used.contains(.left_y);
    if (m.stick_drives) for (g.doc.joints.items) |j| {
        if (!steerable(j.kind) or !m.has(g.sim.bodyOf(&g.doc, j.b)) or @as(Control, @bitCast(j.control)).channel != .auto) continue;
        const wheel = if (g.sim.jointState(j.id)) |s| s.wheel > 0 and j.kind == .motor else false;
        if (wheel or j.kind == .shaft or j.kind == .belt) used.insert(.left_y);
        if (j.kind == .steer) used.insert(.left_x);
    };
    for (g.doc.joints.items) |j| {
        if (!steerable(j.kind) or !m.has(g.sim.bodyOf(&g.doc, j.b))) continue;
        const control: Control = @bitCast(j.control);
        const state = g.sim.jointState(j.id).?;
        const wheel = state.wheel > 0 and j.kind == .motor;
        var channel = control.channel;
        if (channel == .auto) channel = switch (j.kind) {
            .steer => .left_x,
            .shaft, .belt => .triggers,
            else => if (wheel) .triggers else for ([_]Channel{ .left_y, .left_x }) |free| {
                if (!used.contains(free)) break free;
            } else .off,
        };
        if (!model.transmits(j.kind) and j.kind != .steer and !wheel) used.insert(channel);
        var sign: f32 = 1;
        const axis = v.normalize(sim_mod.Sim.jointAxis(&g.doc, j));
        if (wheel) sign = rolls(axis, right);
        if (j.kind == .steer) {
            const ahead = v.dot(v.sub(sim_mod.Sim.anchors(&g.doc, j)[0], middle), forward) >= -0.05;
            sign = (if (axis[1] < 0) @as(f32, 1) else -1) * (if (ahead) @as(f32, 1) else -1);
        }
        if (control.reversed) sign = -sign;
        try m.bindings.append(g.gpa, .{ .joint = j.id, .channel = channel, .sign = sign });
    }
}

fn anchored(g: *Game, body: phys.Body) bool {
    for (g.sim.assemblies.items) |a| if (a.body == body) return a.anchored;
    return true;
}

/// The direction of turning that rolls a wheel forward.
fn rolls(axis: v.Vec3, right: v.Vec3) f32 {
    const across = v.dot(axis, right);
    return if (across > 0.5) -1 else 1;
}

fn input(g: *const Game, channel: Channel) f32 {
    return switch (channel) {
        .auto, .off => 0,
        .triggers => g.drive_throttle,
        .grips => g.controls.grips,
        .gait => 0,
        .bus_steer, .bus_throttle, .bus_brake, .bus_lights, .bus_a, .bus_b, .bus_c, .bus_d, .bus_e, .bus_f => 0,
        else => g.controls.axes[@backingInt(channel) - @backingInt(Channel.left_x)],
    };
}

/// Share of full throttle of an engine that was switched on by hand.
const bench_throttle = 0.4;

pub fn tick(g: *Game) void {
    for (g.sim.joint_states.items) |*c| c.command = .{};
    for (g.doc.joints.items) |*j| {
        const c = g.sim.jointState(j.id) orelse continue;
        if (line(@as(Control, @bitCast(j.control)).channel)) |s| bused(g, c, j, s) else idle(g, c, j);
    }
    pedals(g);
    if (g.seated) |seated| driven(g, seated.part) catch {};
    walker.tick(g);
    claw.tick(g);
    engines(g);
    if (g.seated != null) brakes(g);
    lockWorms(g);
    apply(g);
}

/// What a joint does without a driver.
fn idle(g: *Game, c: *sim_mod.JointState, j: *model.Joint) void {
    switch (j.kind) {
        .motor => if (systems.supply(g, j.*)) |from| {
            const way = direction(from, j.drive);
            if (way == 0) return;
            c.command = .{ .mode = .velocity, .target = j.speed * way, .force = j.force };
            drawn(g, c, from);
        },
        .piston => {
            if (systems.supply(g, j.*)) |from| {
                j.target = std.math.clamp(j.target + j.speed * direction(from, j.drive) * g.clock.dt, -j.travel / 2, j.travel / 2);
                drawn(g, c, from);
            }
            hold(c, j.*);
        },
        .servo => {
            // a button swings it between shut and its full travel
            if (systems.supply(g, j.*)) |from| if (from.signal) |on| {
                const wanted: f32 = if (on) j.travel else 0;
                j.target += std.math.clamp(wanted - j.target, -j.speed * g.clock.dt, j.speed * g.clock.dt);
                drawn(g, c, from);
            };
            hold(c, j.*);
        },
        .steer => hold(c, j.*),
        else => {},
    }
}

/// A joint bound to a line of the bus does what the line says, driver or not.
fn bused(g: *Game, c: *sim_mod.JointState, j: *model.Joint, s: logic.Signal) void {
    const from = systems.supply(g, j.*) orelse {
        if (j.kind != .motor) hold(c, j.*);
        return;
    };
    const control: Control = @bitCast(j.control);
    const amount = logic.read(g, from.net, s) * @as(f32, if (control.reversed) -1 else 1);
    if (amount != 0) drawn(g, c, from);
    obey(g, c, j, amount, 1);
}

fn direction(from: systems.Supply, set: i8) f32 {
    if (from.signal) |on| return if (on) 1 else -1;
    return @floatFromInt(set);
}

fn drawn(g: *Game, c: *const sim_mod.JointState, from: systems.Supply) void {
    if (!g.sim.world.isJointValid(c.handle)) return;
    const watts = g.sim.world.motorForce(c.handle) * g.sim.world.jointSpeed(c.handle);
    systems.draw(g, from.net, watts);
    for (g.doc.joints.items) |j| if (j.id == c.id) heat.add(g, j.b, 0.3 * @abs(watts) * g.clock.dt);
}

pub fn hold(c: *sim_mod.JointState, j: model.Joint) void {
    var target = j.target - c.base;
    if (j.kind != .piston) target = std.math.wrap(target, std.math.pi);
    c.command = .{ .mode = .position, .target = target, .force = j.force };
}

/// Turns the two triggers into a throttle and a brake; braking at a standstill backs up.
fn pedals(g: *Game) void {
    g.drive_throttle = 0;
    g.drive_brake = 0;
    const seated = &(g.seated orelse return);
    const part = g.doc.part(seated.part) orelse return;
    const velocity = g.sim.world.velocity(g.sim.bodyOf(&g.doc, seated.part)).linear;
    g.speed = v.dot(velocity, v.rotate(part.rotation, .{ 0, 0, -1 }));
    const c = g.controls;
    if (c.brake < 0.1) seated.reversing = false;
    if (c.brake >= 0.1 and c.throttle < 0.1 and g.speed < 0.4) seated.reversing = true;
    g.drive_throttle = if (seated.reversing) -c.brake * 0.6 else c.throttle;
    g.drive_brake = if (seated.reversing) 0 else c.brake;
}

/// The bindings of the occupied seat override what the joints do by themselves.
fn driven(g: *Game, seat_id: u32) !void {
    const m = &g.machine;
    try current(g, seat_id);
    // fast cars get less lock
    const steering = 1 / (1 + @abs(g.speed) / 9);
    for (m.bindings.items) |b| {
        const j = g.doc.joint(b.joint) orelse continue;
        const c = g.sim.jointState(b.joint) orelse continue;
        if (b.channel == .gait or line(b.channel) != null) continue;
        const amount = input(g, b.channel) * b.sign;
        const from = systems.supply(g, j.*) orelse {
            if (amount != 0) g.say("No power: wire a battery to the frame", .{});
            if (j.kind != .motor) hold(c, j.*);
            continue;
        };
        if (amount != 0) drawn(g, c, from);
        if (b.channel == .triggers and j.kind == .motor) {
            c.command = if (amount == 0) .{} else .{ .mode = .velocity, .target = @abs(j.speed) * std.math.sign(amount), .force = j.force * @abs(amount) };
        } else if (b.channel != .off) obey(g, c, j, amount, steering);
    }
}

/// Moves a joint by an input from -1 to 1.
fn obey(g: *const Game, c: *sim_mod.JointState, j: *model.Joint, amount: f32, steering: f32) void {
    switch (j.kind) {
        .motor => c.command = .{ .mode = .velocity, .target = @abs(j.speed) * amount, .force = j.force },
        .steer => {
            const wanted = amount * j.travel * steering;
            j.target += std.math.clamp(wanted - j.target, -j.speed * g.clock.dt, j.speed * g.clock.dt);
            hold(c, j.*);
        },
        .servo, .piston => {
            const limit = if (j.kind == .piston) j.travel / 2 else j.travel;
            j.target += j.speed * amount * g.clock.dt;
            if (j.kind == .servo and j.travel >= std.math.pi) {
                j.target = std.math.wrap(j.target, std.math.pi);
            } else j.target = std.math.clamp(j.target, -limit, limit);
            hold(c, j.*);
        },
        else => {},
    }
}

/// Brakes hold every wheel of the machine, B is the handbrake.
fn brakes(g: *Game) void {
    const amount = if (g.hands[1].now.secondary) 1 else g.drive_brake;
    if (amount < 0.05) return;
    const m = &g.machine;
    if (m.wheels.items.len == 0) return;
    for (m.wheels.items) |id| {
        const c = g.sim.jointState(id) orelse continue;
        const torque = m.mass * 9.81 * c.wheel / @as(f32, @floatFromInt(m.wheels.items.len));
        c.command = .{ .mode = .velocity, .target = 0, .force = torque * amount };
        if (g.doc.joint(id)) |j| heat.add(g, j.b, torque * amount * @abs(g.sim.world.jointSpeed(c.handle)) * g.clock.dt);
    }
}

const Output = struct { state: *sim_mod.JointState, shaft: model.Joint, limit: f32 };

/// The pulley an engine on a belt turns: a wheel if it can, on the engine's side of the belt if it can.
fn beltOutput(g: *Game, b: *const belt.Belt, engine_id: u32) ?struct { part: u32, way: f32, limit: f32 } {
    const own = b.members[b.indexOf(engine_id) orelse return null].back;
    var best: ?belt.Member = null;
    var score: u32 = 0;
    for (b.list()) |m| {
        if (m.part == engine_id) continue;
        const state = g.sim.bearingOf(g.sim.bodyOf(&g.doc, m.part)) orelse continue;
        const here = 1 + @as(u32, if (state.wheel > 0) 2 else 0) + @intFromBool(m.back == own);
        if (here <= score) continue;
        score = here;
        best = m;
    }
    const m = best orelse return null;
    const p = g.doc.part(m.part).?.*;
    return .{ .part = m.part, .way = if (m.back == own) 1 else -1, .limit = b.tension() * belt.radius(p) };
}

fn engines(g: *Game) void {
    g.rumble = 0;
    for (g.doc.parts.items) |*p| {
        if (p.kind != .engine) continue;
        var outputs: [8]Output = undefined;
        var signs: [8]f32 = @splat(1);
        var count: usize = 0;
        var throttle: f32 = 0;
        var belts: [8]u32 = undefined;
        var belted: usize = 0;
        const driver = g.seated != null and g.machine.has(g.sim.bodyOf(&g.doc, p.id));
        for (g.doc.joints.items) |j| {
            if (!model.transmits(j.kind) or (j.a != p.id and j.b != p.id) or count == outputs.len) continue;
            var other = if (j.a == p.id) j.b else j.a;
            var way: f32 = 1;
            var limit: f32 = std.math.inf(f32);
            if (j.kind == .belt) {
                const b = belt.of(&g.doc, j.id) orelse continue;
                // one output for each belt, however many of its spans reach the engine
                if (std.mem.indexOfScalar(u32, belts[0..belted], b.head()) != null or belted == belts.len) continue;
                belts[belted] = b.head();
                belted += 1;
                const turned = beltOutput(g, &b, p.id) orelse continue;
                other = turned.part;
                way = turned.way;
                limit = turned.limit;
            }
            const state = g.sim.bearingOf(g.sim.bodyOf(&g.doc, other)) orelse continue;
            if (driver) {
                const bound = g.machine.binding(j.id) orelse continue;
                if (bound.channel == .off) continue;
                const seat = g.doc.part(g.machine.seat) orelse continue;
                const right = v.rotate(seat.rotation, .{ 1, 0, 0 });
                if (state.wheel > 0) signs[count] = rolls(v.normalize(sim_mod.Sim.jointAxis(&g.doc, g.doc.joint(state.id).?.*)), right);
                if (@as(Control, @bitCast(j.control)).reversed) signs[count] = -signs[count];
                throttle = input(g, bound.channel);
                // a lever wired into the machine is a hand throttle
                if (systems.supply(g, j)) |from| {
                    const lever = logic.read(g, from.net, .throttle);
                    if (@abs(lever) > @abs(throttle)) throttle = lever;
                }
            } else if (j.drive != 0) throttle = bench_throttle * @as(f32, @floatFromInt(j.drive));
            signs[count] *= way;
            outputs[count] = .{ .state = state, .shaft = j, .limit = limit };
            count += 1;
        }
        if (count == 0 or (throttle == 0 and !driver)) continue;
        run(g, p, outputs[0..count], throttle, signs);
        if (driver) g.rumble = @max(g.rumble, 0.04 + 0.12 * @abs(throttle));
    }
}

/// Splits the torque of one engine evenly over its outputs, which makes an open differential.
pub fn run(g: *Game, p: *model.Part, outputs: []const Output, throttle: f32, signs: [8]f32) void {
    const tank = systems.fuelSource(g, p) orelse return;
    var turning: f32 = 0;
    var active: usize = 0;
    for (outputs) |o| {
        const ratio = @abs(o.shaft.ratio);
        if (ratio < 1e-4) continue;
        turning += @abs(g.sim.world.jointSpeed(o.state.handle)) / ratio;
        active += 1;
    }
    if (active == 0) return;
    turning /= @floatFromInt(active);
    const x = turning / engine.top_speed;
    const open = @abs(throttle);
    const size = catalog.power(.engine, p.size);
    const share = size * engine.curve(x) * open * heat.vigour(g, p.id) / @as(f32, @floatFromInt(active));
    // as much goes into the block as half of what reaches the shafts, and a little at idle
    const work = size * engine.curve(x) * open * turning;
    heat.add(g, p.id, (0.5 * work + 300 * size) * g.clock.dt);
    for (outputs, signs[0..outputs.len]) |o, sign| {
        const ratio = @abs(o.shaft.ratio);
        if (ratio < 1e-4) continue;
        const dir = sign * std.math.sign(o.shaft.ratio) * std.math.sign(throttle);
        o.state.command = if (open > 0.02)
            .{ .mode = .velocity, .target = engine.top_speed * ratio * dir, .force = @min(share / ratio, o.limit) }
        else
            .{ .mode = .velocity, .target = 0, .force = size * engine.drag / ratio };
    }
    const power = size * engine.curve(x) * open * turning;
    tank.fuel = @max(tank.fuel - (size * engine.idle_fuel + power * engine.work_fuel) * g.clock.dt, 0);
}

/// A worm that nothing drives stays put, however its wheel pushes.
fn lockWorms(g: *Game) void {
    for (g.sim.couplings.items) |c| {
        if (c.worm == 0) continue;
        const state = g.sim.jointState(c.worm) orelse continue;
        if (state.command.mode != .off) continue;
        const turned = for (g.sim.couplings.items) |other| {
            if (other.worm != c.worm and (other.a == state.b or other.b == state.b)) break true;
        } else false;
        if (!turned) state.command = .{ .mode = .velocity, .target = 0, .force = 5000 };
    }
}

fn apply(g: *Game) void {
    for (g.sim.joint_states.items) |*c| {
        switch (c.kind) {
            .hinge, .motor, .piston, .servo, .steer => {},
            else => continue,
        }
        if (!g.sim.world.isJointValid(c.handle)) continue;
        // telling a motor something wakes its bodies, so only say what is new
        if (c.applied) |a| if (std.meta.eql(a, c.command)) continue;
        g.sim.world.setMotor(c.handle, c.command.mode, c.command.target, c.command.force);
        c.applied = c.command;
    }
}
