//! Hears what the game is doing by watching it, so that other modules need no calls of their own.
const std = @import("std");
const phys = @import("../phys.zig");
const terrain = @import("../terrain.zig");
const v = @import("vec.zig");
const catalog = @import("catalog.zig");
const model = @import("model.zig");
const drive = @import("drive.zig");
const walk = @import("walk.zig");
const sound = @import("sound.zig");
const Game = @import("game.zig").Game;

const Contacts = opaque {};
const Contact = extern struct { position: v.Vec3, speed: f32, a: phys.Body, b: phys.Body, sliding: u8 };
extern fn phys_contacts_create(world: *anyopaque) ?*Contacts;
extern fn phys_contacts_destroy(contacts: ?*Contacts) void;
extern fn phys_contacts_take(contacts: *Contacts, out: [*]Contact, capacity: u32) u32;

const stride = 0.75;
/// Seconds before the same pair is heard knocking again.
const rest = 0.09;

pub const State = struct {
    contacts: ?*Contacts = null,
    walked: f32 = 0,
    at: ?v.Vec3 = null,
    held: [2]u32 = .{ 0, 0 },
    ring: bool = false,
    heard: [24]struct { pair: u64 = 0, time: f32 = 0 } = @splat(.{}),
    next: usize = 0,

    pub fn init(world: phys.World) State {
        return .{ .contacts = phys_contacts_create(@ptrCast(world.handle)) };
    }

    pub fn deinit(s: *State) void {
        phys_contacts_destroy(s.contacts);
        s.contacts = null;
    }
};

pub fn listen(g: *Game) void {
    hands(g);
    footsteps(g);
    contacts(g);
    if (!g.frozen) machines(g);
}

/// The surface of the part, or of the land if there is none.
pub fn surfaceOf(g: *const Game, id: u32, at: v.Vec3) sound.Surface {
    if (g.doc.index(id)) |i| return .of(g.doc.parts.items[i].material);
    if (terrain.track(at[0], at[2]) > 0.5) return .gravel;
    if (terrain.normal(at[0], at[2])[1] < 0.8) return .rock;
    return .grass;
}

fn hands(g: *Game) void {
    for (&g.hands, 0..) |*h, i| {
        const now: u32 = if (h.hold) |held| held.part else 0;
        const before = g.noise.held[i];
        g.noise.held[i] = now;
        if (now != before) {
            const id = if (now != 0) now else before;
            if (g.doc.index(id)) |index| {
                const p = g.doc.parts.items[index];
                g.sound(.{ .kind = if (now != 0) .grab else .place, .surface = .of(p.material), .position = p.position, .strength = 0.6 });
            }
        }
        if (h.triggerPressed() and h.aim.what == .menu) g.sound(.{ .kind = .click, .position = h.aim.point, .strength = 0.5 });
    }
    if (g.ring.open != g.noise.ring) g.sound(.{ .kind = .ui, .position = g.hands[1].grip.position, .strength = 0.4 });
    g.noise.ring = g.ring.open;
}

fn footsteps(g: *Game) void {
    const s = &g.noise;
    if (g.seated != null) {
        s.at = null;
        return;
    }
    const head = g.head.position;
    const ground = g.worldFromStage().position[1] - g.floor - g.stand;
    const at: v.Vec3 = .{ head[0], ground, head[2] };
    defer s.at = at;
    const before = s.at orelse return;
    const moved = std.math.hypot(at[0] - before[0], at[2] - before[2]);
    // a jump is a teleport, not a step
    if (moved > 0.5) return;
    s.walked += moved;
    if (s.walked < stride) return;
    s.walked = 0;
    var surface = surfaceOf(g, 0, at);
    for (g.doc.parts.items, 0..) |p, i| {
        if (!g.sim.assemblyOf(@intCast(i)).anchored) continue;
        if (v.boxDistance(p.pose(), p.half(), .{ at[0], g.feet - 0.02, at[2] }) < 0.05) surface = .of(p.material);
    }
    g.sound(.{ .kind = .footstep, .surface = surface, .position = at, .strength = 0.5 });
}

/// The part of this body nearest to the point; 0 for the land.
fn partAt(g: *const Game, body: phys.Body, at: v.Vec3) u32 {
    var best: u32 = 0;
    var nearest: f32 = std.math.inf(f32);
    for (g.doc.parts.items, 0..) |p, i| {
        if (g.sim.assemblyOf(@intCast(i)).body != body) continue;
        const distance = v.boxDistance(p.pose(), p.half(), at);
        if (distance >= nearest) continue;
        nearest = distance;
        best = p.id;
    }
    return best;
}

fn contacts(g: *Game) void {
    const handle = g.noise.contacts orelse return;
    var found: [32]Contact = undefined;
    const count = phys_contacts_take(handle, &found, found.len);
    for (found[0..count]) |c| {
        const low: u64 = @intFromEnum(c.a);
        const pair = (low << 32 | @intFromEnum(c.b)) ^ c.sliding;
        const s = &g.noise;
        const recent = for (s.heard) |e| {
            if (e.pair == pair and g.time - e.time < rest) break true;
        } else false;
        const sliding = c.sliding != 0;
        // a slide lasts, so it is told every time
        if (!sliding) {
            if (recent) continue;
            s.heard[s.next] = .{ .pair = pair, .time = g.time };
            s.next = (s.next + 1) % s.heard.len;
        }
        const a = partAt(g, c.a, c.position);
        const b = partAt(g, c.b, c.position);
        const strength = std.math.clamp(c.speed / @as(f32, if (sliding) 8 else 5), 0.08, 1);
        // the softer of the two decides what a knock sounds like
        const first = surfaceOf(g, a, c.position);
        const second = surfaceOf(g, b, c.position);
        g.sound(.{
            .kind = if (sliding) .scraping else .impact,
            .surface = if (a != 0 and (b == 0 or hardness(first) <= hardness(second))) first else second,
            .position = c.position,
            .strength = strength,
            .source = @truncate(pair),
        });
        if (sliding) continue;
        for (g.hands, 0..) |h, hand| {
            const held = h.hold orelse continue;
            if (held.part == a or held.part == b) g.pulse(hand, 0.2 + 0.7 * strength, 0.03);
        }
    }
}

fn hardness(s: sound.Surface) u8 {
    return switch (s) {
        .grass, .dirt, .water => 0,
        .rubber => 1,
        .plastic, .drywall, .polycarbonate => 2,
        .wood, .plywood => 3,
        .gravel, .rock, .concrete, .brick, .lead => 4,
        .glass, .aluminium => 5,
        .steel => 6,
    };
}

fn machines(g: *Game) void {
    for (g.doc.parts.items, 0..) |p, i| {
        if (p.kind == .nozzle and g.networks.jet[i]) g.sound(.{ .kind = .jet, .position = p.position, .source = p.id });
        if (p.kind != .engine) continue;
        var turning: f32 = 0;
        for (g.doc.joints.items) |j| {
            if (!model.transmits(j.kind) or (j.a != p.id and j.b != p.id)) continue;
            const state = g.sim.bearingOf(g.sim.bodyOf(&g.doc, if (j.a == p.id) j.b else j.a)) orelse continue;
            turning = @max(turning, @abs(g.sim.world.jointSpeed(state.handle)) / @max(@abs(j.ratio), 1e-4));
        }
        const share = std.math.clamp(turning / drive.engine.top_speed, 0, 1.2);
        if (share < 0.02) continue;
        g.sound(.{ .kind = .engine, .position = p.position, .strength = 0.4 + 0.5 * share, .pitch = 0.6 + 1.2 * share, .source = p.id });
    }
}
