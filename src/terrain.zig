//! The land: a heightfield with a flat plot at y = 0, a dirt track, hills, and the trees and boulders on it.
//! Pure data, made once and the same every run; physics, the game and the renderer read it.
const std = @import("std");
const trees = @import("render/trees.zig");

/// Samples along each side, one per metre.
pub const samples = 512;
pub const spacing: f32 = 1;
/// x and z of the first sample.
pub const origin: f32 = -256;

/// The height and, packed, the normal's x and z (signed bytes), the track's share of the ground (byte).
pub const Sample = extern struct { height: f32, packed_: u32 };

pub const plot_centre = [2]f32{ -1, -4 };
/// The land is exactly flat within this of the plot's centre.
pub const plot_radius: f32 = 30;

/// The middle of the dirt track is a closed spline through these (x, z).
pub const track_points = [_][2]f32{
    .{ 0, 17 },    .{ 30, 16 },   .{ 56, -4 },   .{ 62, -40 }, .{ 48, -66 }, .{ 16, -80 },
    .{ -22, -62 }, .{ -58, -66 }, .{ -80, -30 }, .{ -62, 8 },  .{ -32, 22 },
};
pub const track_width: f32 = 3.6;

/// The species of render/trees.zig in its order, and boulders.
pub const Kind = enum { old_blossom, oak, linden, birch, fir, spruce_young, bush_round, bush_wide, boulder };
/// Something standing on the land; all are solid but the shrubs.
pub const Obstacle = struct {
    kind: Kind,
    position: [3]f32,
    /// Of the trunk or the boulder.
    radius: f32,
    /// Height of a tree; a boulder's is its radius.
    height: f32,
    turn: f32,
};

pub const max_obstacles = 2048;
pub const max_shrubs = 800;

var heights_store: [samples * samples]f32 = undefined;
var packed_store: [samples * samples]Sample = undefined;
var obstacle_store: [max_obstacles]Obstacle = undefined;
var obstacle_count: usize = 0;
var shrub_store: [max_shrubs]Obstacle = undefined;
var shrub_count: usize = 0;
var made = false;

/// Row by row along x, rows along z.
pub fn heights() *const [samples * samples]f32 {
    make();
    return &heights_store;
}

pub fn table() *const [samples * samples]Sample {
    make();
    return &packed_store;
}

pub fn obstacles() []const Obstacle {
    make();
    return obstacle_store[0..obstacle_count];
}

/// Bushes: drawn, not solid.
pub fn shrubs() []const Obstacle {
    make();
    return shrub_store[0..shrub_count];
}

const Cell = struct { x: usize, z: usize, fx: f32, fz: f32 };

fn cell(x: f32, z: f32) Cell {
    const last: f32 = samples - 1.001;
    const u = std.math.clamp((x - origin) / spacing, 0, last);
    const w = std.math.clamp((z - origin) / spacing, 0, last);
    return .{ .x = @intFromFloat(u), .z = @intFromFloat(w), .fx = u - @floor(u), .fz = w - @floor(w) };
}

/// Height of the ground, on the same triangles as the physics and the nearest mesh.
pub fn height(x: f32, z: f32) f32 {
    make();
    const c = cell(x, z);
    const i = c.z * samples + c.x;
    const a = heights_store[i];
    const d = heights_store[i + samples + 1];
    if (c.fx >= c.fz) {
        const b = heights_store[i + 1];
        return a + (b - a) * c.fx + (d - b) * c.fz;
    }
    const e = heights_store[i + samples];
    return a + (e - a) * c.fz + (d - e) * c.fx;
}

pub fn normal(x: f32, z: f32) [3]f32 {
    const dx = height(x + 0.5, z) - height(x - 0.5, z);
    const dz = height(x, z + 0.5) - height(x, z - 0.5);
    const length = @sqrt(dx * dx + 1 + dz * dz);
    return .{ -dx / length, 1 / length, -dz / length };
}

/// The share of the track in the ground at x, z, 0 to 1.
pub fn track(x: f32, z: f32) f32 {
    make();
    const c = cell(x, z);
    const s = packed_store[(c.z + @intFromBool(c.fz > 0.5)) * samples + c.x + @intFromBool(c.fx > 0.5)];
    return @as(f32, @floatFromInt((s.packed_ >> 16) & 255)) / 255;
}

/// The highest ground under a box of this footprint, turned about the vertical.
pub fn highestUnder(x: f32, z: f32, turn: f32, half_x: f32, half_z: f32) f32 {
    const c = @cos(turn);
    const s = @sin(turn);
    var best = height(x, z);
    const across: usize = @intFromFloat(std.math.clamp(@ceil(2 * half_x), 1, 16));
    const along: usize = @intFromFloat(std.math.clamp(@ceil(2 * half_z), 1, 16));
    for (0..across + 1) |i| {
        for (0..along + 1) |k| {
            const u = half_x * (2 * fraction(i, across) - 1);
            const w = half_z * (2 * fraction(k, along) - 1);
            best = @max(best, height(x + c * u + s * w, z - s * u + c * w));
        }
    }
    return best;
}

fn fraction(i: usize, of: usize) f32 {
    return @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(of));
}

/// A value in 0..1 fixed by the cell.
pub fn hash(x: i32, z: i32, seed: u32) f32 {
    var h: u32 = @as(u32, @bitCast(x)) *% 0x8da6b343 ^ @as(u32, @bitCast(z)) *% 0xd8163841 ^ seed *% 0xcb1ab31f;
    h = (h ^ (h >> 15)) *% 0x2c1b3c6d;
    h = (h ^ (h >> 12)) *% 0x297a2d39;
    h ^= h >> 15;
    return @as(f32, @floatFromInt(h >> 8)) / @as(f32, 1 << 24);
}

pub fn noise(x: f32, z: f32, seed: u32) f32 {
    const ix: i32 = @intFromFloat(@floor(x));
    const iz: i32 = @intFromFloat(@floor(z));
    const fx = x - @floor(x);
    const fz = z - @floor(z);
    const u = fx * fx * (3 - 2 * fx);
    const w = fz * fz * (3 - 2 * fz);
    const top = mix(hash(ix, iz, seed), hash(ix + 1, iz, seed), u);
    const bottom = mix(hash(ix, iz + 1, seed), hash(ix + 1, iz + 1, seed), u);
    return mix(top, bottom, w);
}

fn mix(a: f32, b: f32, t: f32) f32 {
    return a + (b - a) * t;
}

fn smoothstep(low: f32, high: f32, x: f32) f32 {
    const t = std.math.clamp((x - low) / (high - low), 0, 1);
    return t * t * (3 - 2 * t);
}

fn bump(x: f32, z: f32, at_x: f32, at_z: f32, radius: f32, high: f32) f32 {
    const d = std.math.hypot(x - at_x, z - at_z) / radius;
    if (d >= 1) return 0;
    const k = 1 - d * d;
    return high * k * k;
}

fn fromPlot(x: f32, z: f32) f32 {
    return std.math.hypot(x - plot_centre[0], z - plot_centre[1]);
}

/// The land before the track is laid on it.
fn base(x: f32, z: f32) f32 {
    var h = (noise(x / 47, z / 47, 1) - 0.5) * 6 + (noise(x / 19, z / 19, 2) - 0.5) * 1.8 + (noise(x / 6.5, z / 6.5, 3) - 0.5) * 0.35;
    h += bump(x, z, 36, -44, 30, 9) + bump(x, z, -24, -96, 48, 12) + bump(x, z, 96, 30, 52, 11);
    h += bump(x, z, -46, -36, 24, -4.5) + bump(x, z, 30, 52, 26, -2.5);
    const d = fromPlot(x, z);
    // hills close the view all round
    h += smoothstep(120, 225, d) * (14 + 30 * noise(x / 55, z / 55, 4) + 6 * noise(x / 17, z / 17, 5));
    return h * smoothstep(plot_radius, 62, d);
}

/// A point of the spline; `at` counts segments.
pub fn trackAt(at: f32) [2]f32 {
    const n = track_points.len;
    const i: usize = @intFromFloat(@floor(at));
    const t = at - @floor(at);
    var out: [2]f32 = undefined;
    for (&out, 0..) |*o, axis| {
        const p0 = track_points[(i + n - 1) % n][axis];
        const p1 = track_points[i % n][axis];
        const p2 = track_points[(i + 1) % n][axis];
        const p3 = track_points[(i + 2) % n][axis];
        o.* = 0.5 * (2 * p1 + (p2 - p0) * t + (2 * p0 - 5 * p1 + 4 * p2 - p3) * t * t + (3 * p1 - p0 - 3 * p2 + p3) * t * t * t);
    }
    return out;
}

const track_steps = 40;
const track_samples = track_points.len * track_steps;
const verge = 9;

fn make() void {
    if (made) return;
    made = true;
    for (0..samples) |k| {
        for (0..samples) |i| heights_store[k * samples + i] = base(position(i), position(k));
    }
    layTrack();
    for (0..samples) |k| {
        for (0..samples) |i| {
            const west = i -| 1;
            const east: usize = @min(i + 1, samples - 1);
            const north = k -| 1;
            const south: usize = @min(k + 1, samples - 1);
            const dx = (heights_store[k * samples + east] - heights_store[k * samples + west]) / 2;
            const dz = (heights_store[south * samples + i] - heights_store[north * samples + i]) / 2;
            const length = @sqrt(dx * dx + 1 + dz * dz);
            const out = &packed_store[k * samples + i];
            out.height = heights_store[k * samples + i];
            out.packed_ |= snorm(-dx / length) | snorm(-dz / length) << 8;
        }
    }
    plant();
}

fn position(i: usize) f32 {
    return origin + spacing * @as(f32, @floatFromInt(i));
}

fn snorm(x: f32) u32 {
    return @as(u8, @bitCast(@as(i8, @intFromFloat(@round(std.math.clamp(x, -1, 1) * 127)))));
}

/// Levels the land under the track to a gentle grade and marks where it runs.
fn layTrack() void {
    var line: [track_samples][2]f32 = undefined;
    var level: [track_samples]f32 = undefined;
    for (&line, &level, 0..) |*point, *y, i| {
        point.* = trackAt(@as(f32, @floatFromInt(i)) / track_steps);
        y.* = base(point[0], point[1]);
    }
    var smooth: [track_samples]f32 = undefined;
    const reach = 24;
    for (&smooth, 0..) |*y, i| {
        var sum: f32 = 0;
        for (0..2 * reach + 1) |k| sum += level[(i + track_samples + k - reach) % track_samples];
        y.* = sum / (2 * reach + 1);
    }
    const Near = struct { distance: f32, height: f32 };
    const S = struct {
        var near: [samples * samples]Near = undefined;
    };
    @memset(&S.near, .{ .distance = verge, .height = 0 });
    for (line, 0..) |a, i| {
        const b = line[(i + 1) % track_samples];
        const first_x: usize = @intFromFloat(@floor(@min(a[0], b[0]) - verge - origin));
        const first_z: usize = @intFromFloat(@floor(@min(a[1], b[1]) - verge - origin));
        const last_x: usize = @intFromFloat(@ceil(@max(a[0], b[0]) + verge - origin));
        const last_z: usize = @intFromFloat(@ceil(@max(a[1], b[1]) + verge - origin));
        const d = [2]f32{ b[0] - a[0], b[1] - a[1] };
        const square = @max(d[0] * d[0] + d[1] * d[1], 1e-6);
        for (first_z..last_z + 1) |k| {
            for (first_x..last_x + 1) |j| {
                const p = [2]f32{ position(j) - a[0], position(k) - a[1] };
                const t = std.math.clamp((p[0] * d[0] + p[1] * d[1]) / square, 0, 1);
                const distance = std.math.hypot(p[0] - d[0] * t, p[1] - d[1] * t);
                const out = &S.near[k * samples + j];
                if (distance < out.distance) out.* = .{ .distance = distance, .height = mix(smooth[i], smooth[(i + 1) % track_samples], t) };
            }
        }
    }
    for (&heights_store, &packed_store, S.near, 0..) |*h, *out, near, index| {
        out.packed_ = 0;
        if (near.distance >= verge) continue;
        // the plot stays flat whatever the track does
        const keep = smoothstep(plot_radius, plot_radius + 8, fromPlot(position(index % samples), position(index / samples)));
        h.* = mix(h.*, near.height, (1 - smoothstep(track_width / 2 + 0.7, verge, near.distance)) * keep);
        const share = 1 - smoothstep(track_width / 2 - 0.5, track_width / 2 + 0.5, near.distance);
        out.packed_ = @as(u32, @intFromFloat(@round(share * 255))) << 16;
    }
}

fn add(obstacle: Obstacle) void {
    if (obstacle_count == max_obstacles) return;
    obstacle_store[obstacle_count] = obstacle;
    obstacle_count += 1;
}

/// The old blossom trees: the one on the hill stands before the morning sun as seen from the start.
pub const hero = [2]f32{ 36, -45 };
const second_blossom = [2]f32{ 73, -24 };

/// Of any kind but a boulder.
pub fn speciesOf(kind: Kind) trees.Species {
    return @fromBackingInt(@intCast(@backingInt(kind)));
}

fn tree(kind: Kind, x: f32, z: f32, tall: f32, turn: f32) void {
    const species = speciesOf(kind);
    add(.{ .kind = kind, .position = .{ x, height(x, z) - 0.1, z }, .radius = trees.trunkRadius(species) * tall, .height = tall, .turn = turn });
}

fn open(x: f32, z: f32) bool {
    if (fromPlot(x, z) < 44 or !offTrack(x, z) or @max(@abs(x), @abs(z)) > 250) return false;
    // from the start towards the hero tree and the morning sun, and towards the mountains
    const along = 0.633 * x - 0.774 * z;
    if (along > 0 and along < 90 and @abs(0.774 * x + 0.633 * z) < 5 + 0.3 * along) return false;
    if (z < 0 and @abs(x) < 4 - 0.22 * @max(z, -150)) return false;
    for ([_][2]f32{ hero, second_blossom }) |at| if (std.math.hypot(x - at[0], z - at[1]) < 14) return false;
    return true;
}

fn shrub(r: std.Random, x: f32, z: f32) void {
    if (shrub_count == max_shrubs or fromPlot(x, z) < 36 or !offTrack(x, z) or @max(@abs(x), @abs(z)) > 250) return;
    if (std.math.hypot(x - hero[0], z - hero[1]) < 9 or std.math.hypot(x - 28, z + 31) < 8) return;
    const kind: Kind = if (r.float(f32) < 0.55) .bush_round else .bush_wide;
    const range = trees.heightRange(speciesOf(kind));
    const tall = mix(range[0], range[1], r.float(f32) * r.float(f32));
    shrub_store[shrub_count] = .{ .kind = kind, .position = .{ x, height(x, z) - 0.08 * tall, z }, .radius = 0, .height = tall, .turn = r.float(f32) * std.math.tau };
    shrub_count += 1;
}

/// A few shrubs around a point, densest in its middle.
fn clump(r: std.Random, x: f32, z: f32) void {
    for (0..2 + r.uintLessThan(u32, 7)) |_| {
        const angle = r.float(f32) * std.math.tau;
        const far = 4.5 * r.float(f32) * r.float(f32) + 0.4;
        shrub(r, x + @cos(angle) * far, z + @sin(angle) * far);
    }
}

/// Which trees stand near a place, to keep their crowns apart.
const Crowns = struct {
    const size = 10;
    const across = samples / size + 1;
    var first: [across * across]u16 = undefined;
    var next: [max_obstacles]u16 = undefined;

    fn cellOf(x: f32) usize {
        return @intFromFloat(std.math.clamp((x - origin) / size, 0, across - 1));
    }

    fn radius(kind: Kind, tall: f32) f32 {
        return tall * @as(f32, switch (kind) {
            .fir, .spruce_young => 0.19,
            .birch => 0.2,
            else => 0.3,
        });
    }

    fn crowded(x: f32, z: f32, reach: f32) bool {
        const cx = cellOf(x);
        const cz = cellOf(z);
        for (cz -| 1..@min(cz + 2, across)) |k| {
            for (cx -| 1..@min(cx + 2, across)) |i| {
                var at = first[k * across + i];
                while (at != max_obstacles) : (at = next[at]) {
                    const o = obstacle_store[at];
                    if (std.math.hypot(x - o.position[0], z - o.position[2]) < 0.75 * (reach + radius(o.kind, o.height))) return true;
                }
            }
        }
        return false;
    }

    /// Plants a tree if the views and ways stay clear and its crown has room.
    fn grow(r: std.Random, kind: Kind, x: f32, z: f32, tall: f32) bool {
        // tried a random way to both sides, so that no edge of what is kept clear is straight
        const slack = 11 * r.float(f32) * r.float(f32);
        const angle = r.float(f32) * std.math.tau;
        const dx = slack * @cos(angle);
        const dz = slack * @sin(angle);
        if (!open(x, z) or !open(x + dx, z + dz) or !open(x - dx, z - dz)) return false;
        if (obstacle_count == max_obstacles or crowded(x, z, radius(kind, tall))) return false;
        const slot = &first[cellOf(z) * across + cellOf(x)];
        next[obstacle_count] = slot.*;
        slot.* = @intCast(obstacle_count);
        tree(kind, x, z, tall, r.float(f32) * std.math.tau);
        return true;
    }
};

const Age = enum { young, middling, old };

/// Few are old and tall, many middling; young firs are spruces.
fn sized(r: std.Random, kind: Kind, age: Age) struct { Kind, f32 } {
    const k: Kind = if (age == .young and kind == .fir) .spruce_young else kind;
    const range = trees.heightRange(speciesOf(k));
    const t = r.float(f32);
    return .{ k, switch (age) {
        .young => if (k == .spruce_young) mix(range[0], range[1], t * t) else range[0] * mix(0.4, 0.75, t),
        .middling => mix(range[0], range[1], 0.05 + 0.6 * t * t),
        .old => mix(range[0], range[1], 0.75 + 0.3 * t),
    } };
}

/// Where a stand grew, for what surrounds it.
const Stand = struct { x: f32, z: f32, radius: f32, count: u32 };

/// Trees grown outward from one another: many near their parent, a few far off.
fn stand(r: std.Random, x: f32, z: f32, main: Kind, other: Kind, wanted: u32, wooded: bool) Stand {
    var members: [64]u16 = undefined;
    var out: Stand = .{ .x = x, .z = z, .radius = 3, .count = 0 };
    for (0..wanted * 6) |attempt| {
        if (out.count >= @min(wanted, members.len)) break;
        const kind = if (r.float(f32) < 0.84) main else other;
        const chance = r.float(f32);
        var age: Age = if (out.count == 0 or chance < 0.08) .old else if (chance < 0.85) .middling else .young;
        var at = [2]f32{ x, z };
        var parent: ?Obstacle = null;
        if (out.count > 0) parent = obstacle_store[members[r.uintLessThan(u32, out.count)]];
        // young ones crowd round the old
        if (parent) |p| if (p.height > 15 and r.float(f32) < 0.3) {
            age = .young;
        };
        const k, const tall = sized(r, kind, age);
        if (parent) |p| {
            const space = 0.75 * (Crowns.radius(p.kind, p.height) + Crowns.radius(k, tall));
            const skew = r.float(f32);
            const far = space * (1.02 + 2.6 * skew * skew * skew);
            const angle = r.float(f32) * std.math.tau;
            at = .{ p.position[0] + @cos(angle) * far, p.position[2] + @sin(angle) * far };
        } else if (attempt > 4) break;
        if (wooded) {
            // the woods' edge frays, and clearings open inside them
            const w = woods(at[0] + 30 * (noise(at[0] / 23, at[1] / 23, 51) - 0.5), at[1] + 30 * (noise(at[0] / 23, at[1] / 23, 53) - 0.5));
            if (r.float(f32) > 0.06 + w) continue;
            if (r.float(f32) < smoothstep(0.64, 0.74, noise(at[0] / 19, at[1] / 19, 52))) continue;
        }
        if (!Crowns.grow(r, k, at[0], at[1], tall)) continue;
        members[out.count] = @intCast(obstacle_count - 1);
        out.count += 1;
        out.radius = @max(out.radius, std.math.hypot(at[0] - x, at[1] - z));
    }
    return out;
}

/// Stragglers and young trees outside a stand, and shrubs in clumps along its edge.
fn surround(r: std.Random, s: Stand, kind: Kind) void {
    if (s.count == 0) return;
    for (0..1 + r.uintLessThan(u32, 4)) |_| {
        const angle = r.float(f32) * std.math.tau;
        const far = s.radius + 3 + 18 * r.float(f32) * r.float(f32);
        const k, const tall = sized(r, kind, if (r.float(f32) < 0.5) .young else .middling);
        _ = Crowns.grow(r, k, s.x + @cos(angle) * far, s.z + @sin(angle) * far, tall);
    }
    for (0..r.uintLessThan(u32, 3)) |_| {
        const angle = r.float(f32) * std.math.tau;
        const far = s.radius * mix(0.8, 1.35, r.float(f32)) + 2;
        clump(r, s.x + @cos(angle) * far, s.z + @sin(angle) * far);
    }
}

/// A random point with no other stand's centre within `apart`.
fn centre(r: std.Random, taken: []const Stand, apart: f32) ?[2]f32 {
    const x = mix(-248, 248, r.float(f32));
    const z = mix(-248, 248, r.float(f32));
    for (taken) |s| if (std.math.hypot(x - s.x, z - s.z) < apart) return null;
    return .{ x, z };
}

/// The cell's jittered point of a grid.
fn jitter(i: i32, k: i32, step: f32, seed: u32) [2]f32 {
    return .{ (@as(f32, @floatFromInt(i)) + 0.1 + 0.8 * hash(i, k, seed)) * step, (@as(f32, @floatFromInt(k)) + 0.1 + 0.8 * hash(i, k, seed + 1)) * step };
}

/// How thick the woods are: on the rim hills and north-facing slopes.
pub fn woods(x: f32, z: f32) f32 {
    const d = fromPlot(x, z);
    const n = normal(x, z);
    // north is where the noon sun is not, see daylight.zig
    const north = smoothstep(0.08, 0.2, -0.762 * n[0] - 0.647 * n[2]) * smoothstep(60, 90, d);
    const patch = noise(x / 46, z / 46, 13) * 0.75 + noise(x / 17, z / 17, 24) * 0.25;
    return smoothstep(0.54, 0.65, patch) * @max(smoothstep(110, 150, d), north);
}

const broadleaved = [3]Kind{ .oak, .linden, .birch };

fn broadleaf(x: f32, z: f32) Kind {
    return broadleaved[@intFromFloat(std.math.clamp((noise(x / 29, z / 29, 26) - 0.5) * 2.2 + 0.5, 0, 0.999) * 3)];
}

/// Conifer woods, broadleaved groves and lone trees in the meadows, boulders and shrubs.
fn plant() void {
    tree(.old_blossom, hero[0], hero[1], 11.5, 2.356);
    tree(.old_blossom, second_blossom[0], second_blossom[1], 10.5, 0.8);

    var prng: std.Random.DefaultPrng = .init(0x57a4d5);
    const r = prng.random();
    @memset(&Crowns.first, max_obstacles);
    var stands: [256]Stand = undefined;
    var count: usize = 0;

    var wooded: u32 = 0;
    for (0..20000) |_| {
        if (wooded >= 1070 or count == stands.len) break;
        const x, const z = centre(r, stands[0..count], 7 + 19 * r.float(f32)) orelse continue;
        if (woods(x, z) < 0.45) continue;
        const main: Kind = if (r.float(f32) < 0.93) .fir else .spruce_young;
        const other: Kind = if (r.float(f32) < 0.5) .birch else if (main == .fir) .spruce_young else .fir;
        const skew = r.float(f32);
        const s = stand(r, x, z, main, other, 8 + @as(u32, @intFromFloat(56 * skew * skew)), true);
        if (s.count == 0) continue;
        stands[count] = s;
        count += 1;
        wooded += s.count;
        surround(r, s, main);
    }

    var groves: u32 = 0;
    for (0..20000) |_| {
        if (groves >= 24 or count == stands.len) break;
        const x, const z = centre(r, stands[0..count], 20 + 16 * r.float(f32)) orelse continue;
        if (fromPlot(x, z) < 58 or fromPlot(x, z) > 190 or woods(x, z) > 0.3) continue;
        const main = broadleaf(x, z);
        const s = stand(r, x, z, main, broadleaved[r.uintLessThan(u32, 3)], 3 + r.uintLessThan(u32, 7), false);
        if (s.count < 2) continue;
        stands[count] = s;
        count += 1;
        groves += 1;
        surround(r, s, main);
    }

    var loners: u32 = 0;
    for (0..20000) |_| {
        if (loners >= 45) break;
        const x, const z = centre(r, stands[0..count], 16) orelse continue;
        if (fromPlot(x, z) < 55 or fromPlot(x, z) > 200) continue;
        const kind: Kind = if (r.float(f32) < 0.2) .fir else broadleaf(x, z);
        const range = trees.heightRange(speciesOf(kind));
        if (!Crowns.grow(r, kind, x, z, range[1] * mix(0.8, 1.15, r.float(f32)))) continue;
        loners += 1;
        if (r.float(f32) < 0.4) clump(r, x + mix(-5, 5, r.float(f32)), z + mix(-5, 5, r.float(f32)));
    }

    for (0..400) |_| {
        if (shrub_count >= 520) break;
        const x = mix(-200, 200, r.float(f32));
        const z = mix(-200, 200, r.float(f32));
        clump(r, x, z);
    }

    var k: i32 = undefined;
    const step = 8.0;
    const half = 28;
    k = -half;
    while (k < half) : (k += 1) {
        var i: i32 = -half;
        while (i < half) : (i += 1) {
            const x, const z = jitter(i, k, step, 11);
            if (fromPlot(x, z) < 44 or !offTrack(x, z) or hash(i, k, 14) <= 0.95) continue;
            const radius = 0.35 + 0.9 * hash(i, k, 18) * hash(i, k, 19);
            add(.{ .kind = .boulder, .position = .{ x, height(x, z) + radius * 0.15, z }, .radius = radius, .height = radius, .turn = hash(i, k, 15) * std.math.tau });
            for (0..r.uintLessThan(u32, 3)) |_| {
                const a = r.float(f32) * std.math.tau;
                shrub(r, x + @cos(a) * (radius + 0.6), z + @sin(a) * (radius + 0.6));
            }
        }
    }
}

/// Whether the point is well away from the track.
fn offTrack(x: f32, z: f32) bool {
    for ([_][2]f32{ .{ 0, 0 }, .{ 4, 0 }, .{ -4, 0 }, .{ 0, 4 }, .{ 0, -4 } }) |o| {
        if (track(x + o[0], z + o[1]) > 0) return false;
    }
    return true;
}

const testing = std.testing;

test "the plot is flat, the land beyond is not, and the track is gentle" {
    for (0..61) |i| {
        for (0..61) |k| {
            const x = plot_centre[0] + @as(f32, @floatFromInt(i)) - 30;
            const z = plot_centre[1] + @as(f32, @floatFromInt(k)) - 30;
            if (fromPlot(x, z) < plot_radius - 1) try testing.expectEqual(0, height(x, z));
        }
    }
    try testing.expect(height(36, -44) > 3);
    try testing.expect(height(-46, -36) < -1);
    var previous = trackAt(0);
    var i: usize = 1;
    while (i <= track_points.len * 20) : (i += 1) {
        const point = trackAt(@as(f32, @floatFromInt(i % (track_points.len * 20))) / 20);
        const run = std.math.hypot(point[0] - previous[0], point[1] - previous[1]);
        try testing.expect(@abs(height(point[0], point[1]) - height(previous[0], previous[1])) < 0.25 * run + 0.05);
        try testing.expect(track(point[0], point[1]) > 0.9);
        previous = point;
    }
    var counted: usize = 0;
    for (obstacles()) |o| counted += @intFromBool(o.kind != .boulder);
    try testing.expect(counted >= 900 and counted <= 1500);
    try testing.expect(shrubs().len >= 400 and shrubs().len < max_shrubs);
}

test "trees stand unevenly, not on a grid" {
    var sum: f32 = 0;
    var squares: f32 = 0;
    var count: f32 = 0;
    for (obstacles()) |o| {
        if (o.kind == .boulder) continue;
        var nearest = std.math.inf(f32);
        for (obstacles()) |other| {
            const d = std.math.hypot(o.position[0] - other.position[0], o.position[2] - other.position[2]);
            if (other.kind != .boulder and d > 0) nearest = @min(nearest, d);
        }
        sum += nearest;
        squares += nearest * nearest;
        count += 1;
    }
    const mean = sum / count;
    // the spread of the nearest neighbour's distance over its mean; a jittered grid gives up to 0.6
    try testing.expect(@sqrt(squares / count - mean * mean) / mean > 0.7);
}
