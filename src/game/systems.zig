//! Wiring and piping: what has current, what flows, and what that does before every physics tick.
const std = @import("std");
const phys = @import("../phys.zig");
const v = @import("vec.zig");
const model = @import("model.zig");
const drive = @import("drive.zig");
const belt = @import("belt.zig");
const logic = @import("logic.zig");
const Game = @import("game.zig").Game;

pub const System = *const fn (game: *Game) void;
pub const all = [_]System{ remesh, power, fluids, drive.tick, belt.tick, settle, @import("welds.zig").tick, @import("welds.zig").strain, @import("rest.zig").tick, @import("stress.zig").tick, @import("heat.zig").tick, @import("axle.zig").tick };

const max = model.max_parts;
const max_links = 1024;
const none = std.math.maxInt(u16);

pub const lamp_watts = 20;
const motor_watts = 15;
pub const pump_watts = 80;
/// Watts per rad/s of the shaft that turns an alternator.
const alternator_watts = 30;
pub const alternator_limit = 600;
/// Litres per second through a pump, and the speed of the water out of a nozzle.
pub const pump_rate = 2.0;
const jet_speed = 60.0;

/// What a part that uses or gives power or fluid has to say for itself.
pub fn status(g: *Game, id: u32, buffer: []u8) ?[]const u8 {
    const i = g.doc.index(id) orelse return null;
    const p = g.doc.parts.items[i];
    const n = &g.networks;
    if (n.generation != g.sim.generation) return null;
    if (logic.status(g, id, buffer)) |text| return text;
    const wired = n.wired[i];
    const live = n.live[i];
    const capacity = @import("catalog.zig").fuelCapacity(p.kind, p.size);
    const text: []const u8 = switch (p.kind) {
        .lamp => if (live) "Lamp on" else if (wired) "Lamp: no power, check switch" else "Lamp: no wire to a battery",
        .switch_box => if (!wired) "Switch: not wired" else if (p.state > 0.5) "Switch is on" else "Switch is off",
        .button => if (wired) "Button" else "Button: not wired",
        .valve => if (p.state > 0.5) "Valve is open" else "Valve is shut",
        .pump => if (!live and shaftSpeed(g, p.id, true) < 3)
            "Pump: no power"
        else if (search(g, @intCast(i), .upstream, {}, holds) == null)
            "Pump: pipe a full tank to it"
        else
            "Pump running",
        .nozzle => if (n.jet[i]) "Nozzle spraying" else "Nozzle: needs tank > pump > nozzle",
        .engine => if (search(g, @intCast(i), .both, {}, fuelTank) == null and p.fuel <= 0)
            "Engine: no fuel, Tune to refill"
        else
            return std.fmt.bufPrint(buffer, "Engine: {d:.1} l of its own", .{p.fuel}) catch null,
        .alternator => if (!wired) "Alternator: not wired" else if (shaftSpeed(g, p.id, true) < 0.1) "Alternator: shaft it and spin it" else "Alternator charging",
        .battery, .tank, .water_tank => if (p.fuel <= 0)
            "Empty: Tune tool refills"
        else
            return std.fmt.bufPrint(buffer, "{s}: {d:.0}%", .{ if (p.kind == .battery) "Battery" else "Tank", 100 * p.fuel / capacity }) catch null,
        else => return motorStatus(g, id),
    };
    return text;
}

/// A part moved by electricity that gets none says so.
fn motorStatus(g: *Game, id: u32) ?[]const u8 {
    for (g.doc.joints.items) |j| {
        if (j.a != id and j.b != id) continue;
        switch (j.kind) {
            .motor, .piston, .servo, .steer => if (supply(g, j) == null) return "Motor: no power, wire a battery",
            else => {},
        }
    }
    return null;
}

pub const Fluid = enum(u8) { none, fuel, water };

const Link = struct { a: u16, b: u16, joint: u16 };
const HoseEdge = struct { to: u16, hose: u16, forward: bool };

/// Rebuilt from the document every tick; only the link ends are cached.
pub const Networks = struct {
    generation: ?u32 = null,
    wires: [max_links]Link = undefined,
    wire_count: usize = 0,
    hoses: [max_links]Link = undefined,
    hose_count: usize = 0,
    // CSR adjacency list for O(deg) pipe BFS instead of O(hose_count) per popped node
    hose_offset: [max + 1]u16 = @splat(0),
    hose_edges: [max_links * 2]HoseEdge = undefined,
    hose_parts: usize = 0,

    // by part index
    root: [max]u16 = undefined,
    wired: [max]bool = @splat(false),
    live: [max]bool = @splat(false),
    /// Whether a nozzle sprays.
    jet: [max]bool = @splat(false),

    // by the root of an electric network
    source: [max]bool = undefined,
    button: [max]?bool = undefined,
    supply: [max]f32 = undefined,
    demand: [max]f32 = undefined,
    batteries_drain: [max]u16 = undefined,
    batteries_charge: [max]u16 = undefined,

    // by joint index
    flow: [max]Fluid = @splat(.none),

    came: [max]u16 = undefined,
    visited: [max]u32 = @splat(0),
    visit_stamp: u32 = 0,
    queue: [max]u16 = undefined,

    fn refresh(n: *Networks, g: *Game) void {
        if (n.generation == g.sim.generation) return;
        n.generation = g.sim.generation;
        n.wire_count = 0;
        n.hose_count = 0;
        const part_count = g.doc.parts.items.len;
        n.hose_parts = part_count;
        @memset(n.hose_offset[0 .. part_count + 1], 0);
        for (g.doc.joints.items, 0..) |j, i| {
            if (j.kind != .wire and j.kind != .hose) continue;
            const link: Link = .{
                .a = @intCast(g.doc.index(j.a) orelse continue),
                .b = @intCast(g.doc.index(j.b) orelse continue),
                .joint = @intCast(i),
            };
            if (j.kind == .wire and n.wire_count < max_links) {
                n.wires[n.wire_count] = link;
                n.wire_count += 1;
            } else if (j.kind == .hose and n.hose_count < max_links) {
                n.hoses[n.hose_count] = link;
                n.hose_count += 1;
                n.hose_offset[link.a + 1] += 1;
                n.hose_offset[link.b + 1] += 1;
            }
        }
        // prefix sum for CSR offsets
        for (1..part_count + 1) |i| n.hose_offset[i] += n.hose_offset[i - 1];
        var cursor: [max]u16 = undefined;
        @memcpy(cursor[0..part_count], n.hose_offset[0..part_count]);
        for (n.hoses[0..n.hose_count], 0..) |h, idx| {
            n.hose_edges[cursor[h.a]] = .{ .to = h.b, .hose = @intCast(idx), .forward = true };
            cursor[h.a] += 1;
            n.hose_edges[cursor[h.b]] = .{ .to = h.a, .hose = @intCast(idx), .forward = false };
            cursor[h.b] += 1;
        }
    }

    pub fn find(n: *Networks, i: u16) u16 {
        var k = i;
        while (n.root[k] != k) {
            n.root[k] = n.root[n.root[k]];
            k = n.root[k];
        }
        return k;
    }
};

fn conducts(p: model.Part) bool {
    return p.kind != .switch_box or p.state > 0.5;
}

/// Parts that can be what a motor takes its current from.
fn terminal(p: model.Part) bool {
    return switch (p.kind) {
        .battery, .switch_box, .button, .alternator, .lever, .sensor, .timer, .relay, .port => false,
        else => true,
    };
}

/// Speed of the shaft that drives a part, and the engine at its other end if one does.
fn shaftSpeed(g: *Game, id: u32, readonly: bool) f32 {
    var best: f32 = 0;
    for (g.doc.joints.items) |j| {
        if (!model.transmits(j.kind) or (j.a != id and j.b != id)) continue;
        var other = g.doc.part(if (j.a == id) j.b else j.a) orelse continue;
        // on a belt of several pulleys, an engine counts wherever it is
        var run: ?belt.Belt = null;
        if (j.kind == .belt) if (belt.of(&g.doc, j.id)) |b| if (!b.legacy()) {
            run = b;
            if (b.engine(&g.doc)) |i| other = g.doc.part(b.members[i].part).?;
        };
        if (other.kind == .engine) {
            const driven = g.seated != null and g.machine.has(g.sim.bodyOf(&g.doc, other.id));
            if (j.drive == 0 and !driven) continue;
            if (readonly) {
                const start: u16 = @intCast(g.doc.index(other.id) orelse continue);
                if (search(g, start, .both, {}, fuelTank) == null and other.fuel <= 0) continue;
            } else {
                const tank = fuelSource(g, other) orelse continue;
                if (!g.frozen) tank.fuel = @max(tank.fuel - drive.engine.idle_fuel * g.clock.dt, 0);
            }
            best = @max(best, 20 * @abs(j.ratio));
        } else if (run) |*b| {
            const self = g.doc.part(id).?.*;
            best = @max(best, @abs(belt.speed(g, b)) / belt.radius(self));
        } else if (g.sim.bearingOf(g.sim.bodyOf(&g.doc, other.id))) |bearing| {
            best = @max(best, @abs(g.sim.world.jointSpeed(bearing.handle)) * @abs(j.ratio));
        }
    }
    return best;
}

fn remesh(g: *Game) void {
    g.sim.remesh(&g.doc);
}

/// Finds the live networks, lights the lamps and reads the buttons.
pub fn power(g: *Game) void {
    const n = &g.networks;
    n.refresh(g);
    const parts = g.doc.parts.items;
    for (0..parts.len) |i| {
        n.root[i] = @intCast(i);
        n.wired[i] = false;
        n.live[i] = false;
        n.source[i] = false;
        n.button[i] = null;
        n.supply[i] = 0;
        n.demand[i] = 0;
        n.batteries_drain[i] = 0;
        n.batteries_charge[i] = 0;
    }
    for (n.wires[0..n.wire_count]) |w| {
        n.wired[w.a] = true;
        n.wired[w.b] = true;
        if (!conducts(parts[w.a]) or !conducts(parts[w.b])) continue;
        const a = n.find(w.a);
        const b = n.find(w.b);
        if (a != b) n.root[@max(a, b)] = @min(a, b);
    }
    for (parts, 0..) |p, i| {
        if (!n.wired[i]) continue;
        const r = n.find(@intCast(i));
        switch (p.kind) {
            .battery => {
                const cap = @import("catalog.zig").fuelCapacity(p.kind, p.size);
                if (p.fuel > 0) {
                    n.source[r] = true;
                    n.batteries_drain[r] += 1;
                }
                if (p.fuel < cap) n.batteries_charge[r] += 1;
            },
            .alternator => {
                const watts = @min(shaftSpeed(g, p.id, false) * alternator_watts, alternator_limit);
                if (watts < 1) continue;
                n.supply[r] += watts;
                n.source[r] = true;
                load(g, p.id, watts);
            },
            .button => n.button[r] = (n.button[r] orelse false) != (p.state > 0.5),
            else => {},
        }
    }
    for (parts, 0..) |p, i| {
        const r = n.find(@intCast(i));
        n.live[i] = n.wired[i] and n.source[r] and conducts(p);
        if (n.live[i] and p.kind == .lamp) n.demand[r] += lamp_watts;
    }
    logic.run(g, if (g.frozen) 0 else g.clock.dt);
}

/// An alternator brakes the shaft that turns it.
fn load(g: *Game, id: u32, watts: f32) void {
    for (g.doc.joints.items) |j| {
        if (!model.transmits(j.kind) or (j.kind != .belt and j.a != id and j.b != id)) continue;
        var body = g.sim.bodyOf(&g.doc, if (j.a == id) j.b else j.a);
        // a belt is braked once, at its first pulley on a bearing
        if (j.kind == .belt) if (belt.of(&g.doc, j.id)) |b| {
            if (b.head() != j.id or !b.has(id)) continue;
            body = for (b.list()) |m| {
                const at = g.sim.bodyOf(&g.doc, m.part);
                if (m.part != id and g.sim.bearingOf(at) != null) break at;
            } else continue;
        };
        const bearing = g.sim.bearingOf(body) orelse continue;
        const speed = g.sim.world.jointSpeed(bearing.handle);
        if (@abs(speed) < 0.5 or g.frozen) continue;
        const axis = v.normalize(@TypeOf(g.sim).jointAxis(&g.doc, g.doc.joint(bearing.id).?.*));
        g.sim.world.addTorque(body, v.scale(axis, -watts / @abs(speed) * std.math.sign(speed) * 0.3));
    }
}

pub const Supply = struct {
    net: u16,
    /// Set by the buttons wired into the network: which way the motor is to go.
    signal: ?bool,
};

/// The current an electric motor gets: from a wire to either part, else to anything welded to them.
pub fn supply(g: *Game, joint: model.Joint) ?Supply {
    const n = &g.networks;
    if (n.generation != g.sim.generation) return null;
    const ends = [2]?u32{ g.doc.index(joint.b), g.doc.index(joint.a) };
    var direct = false;
    for (ends) |end| if (end) |i| {
        if (n.wired[i]) direct = true;
        if (n.live[i]) return of(n, i);
    };
    if (direct) return null;
    for (ends) |end| {
        const assembly = g.sim.assemblyOf(end orelse continue).*;
        for (g.sim.order.items[assembly.first..][0..assembly.count]) |i| {
            if (n.live[i] and terminal(g.doc.parts.items[i])) return of(n, i);
        }
    }
    return null;
}

fn of(n: *Networks, i: u32) Supply {
    const r = n.find(@intCast(i));
    return .{ .net = r, .signal = n.button[r] };
}

pub fn draw(g: *Game, net: u16, mechanical_watts: f32) void {
    g.networks.demand[net] += motor_watts + @abs(mechanical_watts);
}

/// Takes what was used out of the batteries, or puts back what the alternators made.
fn settle(g: *Game) void {
    const n = &g.networks;
    for (g.doc.parts.items, 0..) |*p, i| {
        if (p.kind != .battery or !n.wired[i]) continue;
        const r = n.find(@intCast(i));
        const net = n.supply[r] - n.demand[r];
        if (net == 0) continue;
        const capacity = @import("catalog.zig").fuelCapacity(p.kind, p.size);
        if (net < 0) {
            if (p.fuel <= 0) continue;
            const balance = net / @as(f32, @floatFromInt(@max(n.batteries_drain[r], 1)));
            p.fuel = std.math.clamp(p.fuel + balance * g.clock.dt / 3600, 0, capacity);
        } else {
            if (p.fuel >= capacity) continue;
            const balance = net / @as(f32, @floatFromInt(@max(n.batteries_charge[r], 1)));
            p.fuel = std.math.clamp(p.fuel + balance * g.clock.dt / 3600, 0, capacity);
        }
    }
}

const Way = enum { upstream, downstream, both };

fn passes(p: model.Part) bool {
    return switch (p.kind) {
        .valve => p.state > 0.5,
        .pump => true,
        else => false,
    };
}

/// Follows the pipes from `start` to the nearest part that `wanted` accepts.
fn search(g: *Game, start: u16, way: Way, context: anytype, comptime wanted: fn (@TypeOf(context), model.Part) bool) ?u16 {
    const n = &g.networks;
    if (n.hose_count == 0 or start >= n.hose_parts) return null;
    const parts = g.doc.parts.items;
    n.visit_stamp +%= 1;
    if (n.visit_stamp == 0) {
        @memset(&n.visited, 0);
        n.visit_stamp = 1;
    }
    const stamp = n.visit_stamp;
    n.visited[start] = stamp;
    n.queue[0] = start;
    var head: usize = 0;
    var tail: usize = 1;
    while (head < tail) : (head += 1) {
        const at = n.queue[head];
        const edges = n.hose_edges[n.hose_offset[at]..n.hose_offset[at + 1]];
        for (edges) |e| {
            if (e.forward and way == .upstream) continue;
            if (!e.forward and way == .downstream) continue;
            if (n.visited[e.to] == stamp) continue;
            n.visited[e.to] = stamp;
            n.came[e.to] = e.hose;
            if (wanted(context, parts[e.to])) return e.to;
            if (!passes(parts[e.to])) continue;
            n.queue[tail] = e.to;
            tail += 1;
        }
    }
    return null;
}

/// Marks the pipes of the last search as carrying `fluid`.
fn mark(g: *Game, start: u16, end: u16, fluid: Fluid) void {
    const n = &g.networks;
    var at = end;
    while (at != start) {
        const hose = n.hoses[n.came[at]];
        n.flow[hose.joint] = fluid;
        at = if (hose.a == at) hose.b else hose.a;
    }
}

fn fuelTank(_: void, p: model.Part) bool {
    return p.kind == .tank and p.fuel > 0;
}

fn holds(_: void, p: model.Part) bool {
    return (p.kind == .tank or p.kind == .water_tank) and p.fuel > 0;
}

fn takes(fluid: Fluid, p: model.Part) bool {
    const capacity = @import("catalog.zig").fuelCapacity(p.kind, p.size);
    return switch (p.kind) {
        .nozzle => true,
        .tank, .engine => fluid == .fuel and p.fuel < capacity - 1e-3,
        .water_tank => fluid == .water and p.fuel < capacity - 1e-3,
        else => false,
    };
}

/// The tank an engine draws from: one that pipes lead to, else its own.
pub fn fuelSource(g: *Game, engine: *model.Part) ?*model.Part {
    g.networks.refresh(g);
    const start: u16 = @intCast(g.doc.index(engine.id) orelse return null);
    if (search(g, start, .both, {}, fuelTank)) |tank| {
        mark(g, start, tank, .fuel);
        return &g.doc.parts.items[tank];
    }
    return if (engine.fuel > 0) engine else null;
}

/// Whether pipes take water through a running pump past the part.
pub fn cooled(g: *Game, index: u16) bool {
    g.networks.refresh(g);
    return search(g, index, .both, {}, waterTank) != null and search(g, index, .both, g, running) != null;
}

fn waterTank(_: void, p: model.Part) bool {
    return p.kind == .water_tank and p.fuel > 0;
}

fn running(g: *Game, p: model.Part) bool {
    return p.kind == .pump and (g.networks.live[g.doc.index(p.id).?] or shaftSpeed(g, p.id, true) >= 3);
}

/// Pumps move fuel and water along the pipes; a nozzle throws water out and is pushed back.
pub fn fluids(g: *Game) void {
    const n = &g.networks;
    n.refresh(g);
    const parts = g.doc.parts.items;
    for (n.flow[0..g.doc.joints.items.len]) |*f| f.* = .none;
    for (n.jet[0..parts.len]) |*j| j.* = false;
    for (parts, 0..) |*pump, i| {
        if (pump.kind != .pump) continue;
        const electric = n.live[i];
        if (!electric and shaftSpeed(g, pump.id, false) < 3) continue;
        if (electric) n.demand[n.find(@intCast(i))] += pump_watts;
        const at: u16 = @intCast(i);
        const from = search(g, at, .upstream, {}, holds) orelse continue;
        const source = &parts[from];
        const fluid: Fluid = if (source.kind == .water_tank) .water else .fuel;
        mark(g, at, from, fluid);
        const to = search(g, at, .downstream, fluid, takes) orelse continue;
        if (from == to) continue;
        const sink = &parts[to];
        mark(g, at, to, fluid);
        const dt = g.clock.dt;
        if (dt <= 0) return;
        var amount: f32 = @min(pump_rate * dt, source.fuel);
        if (sink.kind != .nozzle) {
            amount = @min(amount, @import("catalog.zig").fuelCapacity(sink.kind, sink.size) - sink.fuel);
            sink.fuel += amount;
        } else {
            n.jet[to] = true;
            const body = g.sim.bodyOf(&g.doc, sink.id);
            const out = v.rotate(sink.rotation, .{ 0, 1, 0 });
            // a litre weighs a kilogram
            g.sim.world.addForce(body, v.scale(out, -amount / dt * jet_speed), sink.position);
        }
        source.fuel -= amount;
    }
}
