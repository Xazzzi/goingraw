//! Faked global light on a grid of cells round the player: how much sky each sees and which lamps reach it.
const std = @import("std");
const v = @import("vec.zig");
const scene_types = @import("../render/scene.zig");
const model = @import("model.zig");
const Game = @import("game.zig").Game;

const grid = scene_types.grid;
const cell = grid.cell;
const nx = grid.nx;
const ny = grid.ny;
const nz = grid.nz;
const cells = grid.cells;
const max_lamps = scene_types.max_lights;

/// A bit for each cell of a row along x.
const Row = u128;
const Rows = [nz][ny]Row;
const all: Row = std.math.maxInt(Row);

/// A way to the sky: `steps` cells across for each layer up, or one for every `every` layers.
const Direction = struct { x: i2 = 0, z: i2 = 0, steps: u8 = 1, every: u8 = 1 };
const directions = blk: {
    var out: [21]Direction = @splat(.{ .steps = 0 });
    var n: usize = 1;
    const axes = [_][2]i2{ .{ 1, 0 }, .{ -1, 0 }, .{ 0, 1 }, .{ 0, -1 } };
    const diagonals = [_][2]i2{ .{ 1, 1 }, .{ -1, 1 }, .{ 1, -1 }, .{ -1, -1 } };
    for (axes ++ diagonals) |way| for ([_]u8{ 1, 3 }) |steps| {
        out[n] = .{ .x = way[0], .z = way[1], .steps = steps };
        n += 1;
    };
    for (axes) |way| {
        out[n] = .{ .x = way[0], .z = way[1], .every = 2 };
        n += 1;
    }
    break :blk out;
};
/// A cell that sees this many of them is as light as the open.
const open_sky = 7.0;

/// Something light does not pass.
const Box = struct {
    id: u32,
    version: u32,
    pose: v.Pose,
    half: v.Vec3,
    planes: [model.max_planes][4]f32 = undefined,
    plane_count: u32 = 0,

    fn moved(a: Box, b: Box) bool {
        var turn: f32 = 0;
        for (a.pose.rotation, b.pose.rotation) |x, y| turn += x * y;
        return a.id != b.id or a.version != b.version or !std.meta.eql(a.half, b.half) or
            v.distance(a.pose.position, b.pose.position) > 0.04 or @abs(turn) < 0.999;
    }
};

const Lamp = struct { position: v.Vec3, radius: f32 };

const Store = struct {
    /// Sky seen and whether the cell is free, then four lamps each.
    sky: [cells * 2]u8,
    lamps: [2][cells * 4]u8,
};

const Work = struct {
    open: Rows,
    /// How many directions see the sky, one bit of the number in each.
    count: [5]Rows,
    raw: [cells]u8,
};

var versions: u32 = 0;

const Worker = struct {
    io: std.Io,
    mutex: std.Io.Mutex = .init,
    cond: std.Io.Condition = .init,
    done: std.Io.Condition = .init,
    state: std.atomic.Value(State) = .init(.idle),
    stopping: bool = false,
    thread: ?std.Thread = null,

    work: Work = undefined,
    boxes: std.ArrayList(Box) = .empty,
    origin: v.Vec3 = undefined,
    lamps: [max_lamps]Lamp = undefined,
    lamp_count: usize = 0,
    target: *Store = undefined,

    const State = enum(u8) { idle, busy, ready };

    fn run(w: *Worker) void {
        while (true) {
            w.mutex.lockUncancelable(w.io);
            while (!w.stopping and w.state.load(.acquire) != .busy) {
                w.cond.waitUncancelable(w.io, &w.mutex);
            }
            const stop = w.stopping;
            w.mutex.unlock(w.io);
            if (stop) return;

            w.voxelize();
            w.sweep();
            w.extract();
            for (0..w.lamp_count) |k| w.cast(k);

            w.mutex.lockUncancelable(w.io);
            w.state.store(.ready, .release);
            w.done.signal(w.io);
            w.mutex.unlock(w.io);
        }
    }

    fn voxelize(w: *Worker) void {
        const open = &w.work.open;
        for (open) |*layer| @memset(layer, all);
        for (w.boxes.items) |box| {
            // widened past chinks, and so that no surface's sample takes a cell from its far side
            var thin: v.Vec3 = .{ 0, 0, 0 };
            thin[if (box.half[0] < box.half[1] and box.half[0] < box.half[2]) 0 else if (box.half[1] < box.half[2]) 1 else 2] = 1;
            // nothing looks round a floor or roof from below it
            const flat = @abs(v.rotate(box.pose.rotation, thin)[1]) > 0.7;
            var half: v.Vec3 = undefined;
            for (&half, box.half) |*out, h| out.* = @max(h + 0.03, if (flat) cell / 2.0 + 0.005 else cell - h);
            const reach = v.extents(box.pose.rotation, half);
            var lo: [3]usize = undefined;
            var hi: [3]usize = undefined;
            for (0..3, [3]usize{ nx, ny, nz }) |k, n| {
                const from = (box.pose.position[k] - reach[k] - w.origin[k]) / cell - 0.5;
                const to = (box.pose.position[k] + reach[k] - w.origin[k]) / cell + 0.5;
                lo[k] = @intFromFloat(std.math.clamp(@ceil(from), 0, @as(f32, @floatFromInt(n))));
                hi[k] = @intFromFloat(std.math.clamp(@floor(to), 0, @as(f32, @floatFromInt(n))));
            }
            for (lo[2]..hi[2]) |z| for (lo[1]..hi[1]) |y| for (lo[0]..hi[0]) |x| {
                const local = v.unapply(box.pose, w.centre(x, y, z));
                if (@abs(local[0]) > half[0] or @abs(local[1]) > half[1] or @abs(local[2]) > half[2]) continue;
                const cut = for (box.planes[0..box.plane_count]) |plane| {
                    if (v.dot(local, .{ plane[0], plane[1], plane[2] }) > plane[3] + cell / 2.0) break true;
                } else false;
                if (!cut) open[z][y] &= ~(@as(Row, 1) << @intCast(x));
            };
        }
    }

    /// Carries the sky down and across the layers, a whole row of cells at once.
    fn sweep(w: *Worker) void {
        const work = &w.work;
        for (&work.count) |*bit| for (bit) |*layer| @memset(layer, 0);
        for (directions) |way| {
            var above: [nz]Row = @splat(all);
            var y: usize = ny;
            while (y > 0) {
                y -= 1;
                if (y % way.every == 0) for (0..way.steps) |_| {
                    if (way.x != 0) for (&above, 0..) |*row, z| {
                        const shifted = if (way.x > 0) row.* >> 1 | @as(Row, 1) << (nx - 1) else row.* << 1 | 1;
                        row.* = shifted & work.open[z][y];
                    };
                    if (way.z > 0) {
                        for (0..nz) |z| above[z] = (if (z + 1 < nz) above[z + 1] else all) & work.open[z][y];
                    } else if (way.z < 0) {
                        var z: usize = nz;
                        while (z > 0) {
                            z -= 1;
                            above[z] = (if (z > 0) above[z - 1] else all) & work.open[z][y];
                        }
                    }
                };
                for (&above, 0..) |*row, z| {
                    row.* &= work.open[z][y];
                    var carry = row.*;
                    for (&work.count) |*bit| {
                        const next = bit[z][y] & carry;
                        bit[z][y] ^= carry;
                        carry = next;
                    }
                }
            }
        }
    }

    /// Counts into levels, then spreads them a cell to soften the steps between directions.
    fn extract(w: *Worker) void {
        const work = &w.work;
        const out = &w.target.sky;
        for (0..nz) |z| for (0..ny) |y| {
            const at = index(0, y, z);
            var everything = work.open[z][y];
            for (&work.count, 0..) |*bit, i| everything &= if (@as(usize, directions.len) >> @intCast(i) & 1 != 0) bit[z][y] else ~bit[z][y];
            if (everything == all) {
                @memset(work.raw[at..][0..nx], 255);
                continue;
            }
            for (0..nx) |x| {
                var n: u32 = 0;
                for (&work.count, 0..) |*bit, i| n |= @as(u32, @intCast(bit[z][y] >> @intCast(x) & 1)) << @intCast(i);
                work.raw[at + x] = @intFromFloat(@min(@as(f32, @floatFromInt(n)) / open_sky, 1) * 255);
            }
        };
        for (0..nz) |z| for (0..ny) |y| {
            const row_open = work.open[z][y];
            const row_base = index(0, y, z);
            if (row_open == all and work.raw[row_base] == 255) {
                var all_open = true;
                for (work.raw[row_base..][0..nx]) |val| {
                    if (val != 255) {
                        all_open = false;
                        break;
                    }
                }
                if (all_open) {
                    @memset(out[row_base * 2 ..][0 .. nx * 2], 255);
                    continue;
                }
            }
            for (0..nx) |x| {
                const i = row_base + x;
                if (row_open >> @intCast(x) & 1 == 0) {
                    out[i * 2 ..][0..2].* = .{ 0, 0 };
                    continue;
                }
                // most cells are in the open
                if (work.raw[i] == 255) {
                    out[i * 2 ..][0..2].* = .{ 255, 255 };
                    continue;
                }
                const cur = work.raw[i];
                var sum: u32 = @as(u32, cur) * 2;
                var n: u32 = 2;
                if (x > 0 and w.freeAt(x - 1, y, z)) { sum += work.raw[i - 1]; n += 1; }
                if (x + 1 < nx and w.freeAt(x + 1, y, z)) { sum += work.raw[i + 1]; n += 1; }
                if (y > 0 and w.freeAt(x, y - 1, z)) { sum += work.raw[i - nx]; n += 1; }
                if (y + 1 < ny and w.freeAt(x, y + 1, z)) { sum += work.raw[i + nx]; n += 1; }
                if (z > 0 and w.freeAt(x, y, z - 1)) { sum += work.raw[i - nx * ny]; n += 1; }
                if (z + 1 < nz and w.freeAt(x, y, z + 1)) { sum += work.raw[i + nx * ny]; n += 1; }
                out[i * 2 ..][0..2].* = .{ @intCast(sum / n), 255 };
            }
        };
        if (w.lamp_count > 0) @memset(&w.target.lamps[0], 0);
        if (w.lamp_count > 4) @memset(&w.target.lamps[1], 0);
    }

    inline fn freeAt(w: *const Worker, x: usize, y: usize, z: usize) bool {
        return w.work.open[z][y] >> @intCast(x) & 1 != 0;
    }

    /// Which cells in its reach the lamp sees.
    fn cast(w: *Worker, k: usize) void {
        const lamp = w.lamps[k];
        const out = &w.target.lamps[k / 4];
        const from = w.clearSpot(lamp.position);
        const reach = lamp.radius + cell;
        const reach_sq = reach * reach;
        var lo: [3]usize = undefined;
        var hi: [3]usize = undefined;
        for (0..3, [3]usize{ nx, ny, nz }) |axis, n| {
            const at = (lamp.position[axis] - w.origin[axis]) / cell;
            lo[axis] = @intFromFloat(std.math.clamp(@floor(at - reach / cell), 0, @as(f32, @floatFromInt(n))));
            hi[axis] = @intFromFloat(std.math.clamp(@ceil(at + reach / cell), 0, @as(f32, @floatFromInt(n))));
        }
        const channel = k % 4;
        for (lo[2]..hi[2]) |z| for (lo[1]..hi[1]) |y| {
            const row_open = w.work.open[z][y];
            const row_base = index(0, y, z);
            for (lo[0]..hi[0]) |x| {
                if (row_open >> @intCast(x) & 1 == 0) continue;
                const to = w.centre(x, y, z);
                const diff = v.sub(to, from);
                const d2 = v.dot(diff, diff);
                if (d2 > reach_sq) continue;
                const length = @sqrt(d2);
                if (w.blocked(from, to, length)) continue;
                out[(row_base + x) * 4 + channel] = 255;
            }
        };
    }

    fn blocked(w: *const Worker, from: v.Vec3, to: v.Vec3, length: f32) bool {
        const steps: usize = @intFromFloat(@ceil(length / (cell / 2.0)));
        if (steps <= 1) return false;
        const inv_steps = 1.0 / @as(f32, @floatFromInt(steps));
        const delta = v.scale(v.sub(to, from), inv_steps);
        const dims = [3]usize{ nx, ny, nz };
        var at = from;
        var i: usize = 1;
        while (i < steps) : (i += 1) {
            at = v.add(at, delta);
            if (!inside(w.origin, at)) return false;
            var c: [3]usize = undefined;
            for (0..3) |k| c[k] = @min(@as(usize, @intFromFloat(@max(0.0, (at[k] - w.origin[k]) / cell))), dims[k] - 1);
            if (!w.freeAt(c[0], c[1], c[2])) return true;
        }
        return false;
    }

    /// The point itself, or if a widened box covers it, the nearest free cell centre: on its own side.
    fn clearSpot(w: *const Worker, at: v.Vec3) v.Vec3 {
        var c: [3]usize = undefined;
        for (0..3, [3]usize{ nx, ny, nz }) |k, n| c[k] = @intFromFloat(std.math.clamp((at[k] - w.origin[k]) / cell, 1, @as(f32, @floatFromInt(n - 2))));
        if (w.freeAt(c[0], c[1], c[2])) return at;
        var best = at;
        var nearest: f32 = std.math.inf(f32);
        for (c[2] - 1..c[2] + 2) |z| for (c[1] - 1..c[1] + 2) |y| for (c[0] - 1..c[0] + 2) |x| {
            const p = w.centre(x, y, z);
            const d = v.distance(p, at);
            if (d < nearest and w.freeAt(x, y, z)) {
                nearest = d;
                best = p;
            }
        };
        return best;
    }

    fn centre(w: *const Worker, x: usize, y: usize, z: usize) v.Vec3 {
        var out = w.origin;
        for (&out, [3]usize{ x, y, z }) |*o, i| o.* += (@as(f32, @floatFromInt(i)) + 0.5) * cell;
        return out;
    }
};

pub const Field = struct {
    seen: std.ArrayList(Box) = .empty,
    boxes: std.ArrayList(Box) = .empty,
    worker: ?*Worker = null,
    stores: ?*[2]Store = null,
    front: u1 = 0,
    /// Of the bake under way, and of the one shown.
    origin: v.Vec3 = undefined,
    lamps: [max_lamps]Lamp = undefined,
    lamp_count: usize = 0,
    shown: ?scene_types.LightGrid = null,
    shown_lamps: [max_lamps]Lamp = undefined,
    shown_count: usize = 0,

    pub fn deinit(f: *Field, gpa: std.mem.Allocator) void {
        if (f.worker) |w| {
            w.mutex.lockUncancelable(w.io);
            w.stopping = true;
            w.cond.signal(w.io);
            w.mutex.unlock(w.io);
            if (w.thread) |t| t.join();
            w.boxes.deinit(gpa);
            gpa.destroy(w);
        }
        f.seen.deinit(gpa);
        f.boxes.deinit(gpa);
        if (f.stores) |s| gpa.destroy(s);
    }

    /// Runs light baking asynchronously on a background worker thread so the 120 Hz main loop
    /// never stalls. A light with `shadow` set gets its channel once baked. Returns the lights to show.
    pub fn update(f: *Field, g: *Game, lights: []scene_types.Light) ![]scene_types.Light {
        if (f.worker) |w| {
            switch (w.state.load(.acquire)) {
                .ready => f.publish(w),
                .busy => return f.filterLights(lights),
                .idle => {},
            }
        }
        try f.gather(g);
        if (f.seen.items.len == 0) {
            f.shown = null;
            f.boxes.clearRetainingCapacity();
            for (lights) |*l| l.shadow = 0;
            return lights;
        }
        var wanted: [max_lamps]Lamp = undefined;
        var count: usize = 0;
        for (lights) |l| if (l.shadow != 0) {
            wanted[count] = .{ .position = l.position, .radius = l.radius };
            count += 1;
        };
        if (f.stale(g, wanted[0..count])) try f.begin(g, wanted[0..count]);
        return f.filterLights(lights);
    }

    fn filterLights(f: *const Field, lights: []scene_types.Light) []scene_types.Light {
        var kept: usize = 0;
        for (lights) |l| {
            var out = l;
            if (l.shadow != 0) {
                out.shadow = 0;
                if (f.shown) |shown| if (inside(shown.origin, l.position)) {
                    out.shadow = for (f.shown_lamps[0..f.shown_count], 1..) |other, channel| {
                        if (v.distance(other.position, l.position) < 0.1) break @floatFromInt(channel);
                    } else continue;
                };
            }
            lights[kept] = out;
            kept += 1;
        }
        return lights[0..kept];
    }

    /// Blocks until any in-flight background bake finishes and publishes it (for tests and offline captures).
    pub fn wait(f: *Field) void {
        const w = f.worker orelse return;
        w.mutex.lockUncancelable(w.io);
        while (w.state.load(.acquire) == .busy) {
            w.done.waitUncancelable(w.io, &w.mutex);
        }
        w.mutex.unlock(w.io);
        if (w.state.load(.acquire) == .ready) f.publish(w);
    }

    /// Whether nothing is left to bake.
    pub fn settled(f: *const Field) bool {
        const w = f.worker orelse return true;
        return w.state.load(.acquire) == .idle;
    }

    /// The share of sky seen from the cell at a point, null off the grid or inside something.
    pub fn sky(f: *const Field, at: v.Vec3) ?f32 {
        const i = f.indexAt(at) orelse return null;
        const texel = f.stores.?[f.front].sky[i * 2 ..][0..2];
        return if (texel[1] == 0) null else @as(f32, @floatFromInt(texel[0])) / 255.0;
    }

    /// Whether the shown lamp nearest to `lamp` reaches the cell at a point.
    pub fn reaches(f: *const Field, lamp: v.Vec3, at: v.Vec3) ?bool {
        const i = f.indexAt(at) orelse return null;
        for (f.shown_lamps[0..f.shown_count], 0..) |l, k| {
            if (v.distance(l.position, lamp) < 0.1) return f.stores.?[f.front].lamps[k / 4][i * 4 + k % 4] != 0;
        }
        return null;
    }

    fn indexAt(f: *const Field, at: v.Vec3) ?usize {
        const shown = f.shown orelse return null;
        if (!inside(shown.origin, at)) return null;
        const dims = [3]usize{ nx, ny, nz };
        var c: [3]usize = undefined;
        for (0..3) |k| c[k] = @min(@as(usize, @intFromFloat(@max(0.0, (at[k] - shown.origin[k]) / cell))), dims[k] - 1);
        return index(c[0], c[1], c[2]);
    }

    fn gather(f: *Field, g: *Game) !void {
        f.seen.clearRetainingCapacity();
        for (g.doc.parts.items, 0..) |p, i| {
            const box = occluder(g, p, i) orelse continue;
            try f.seen.append(g.gpa, box);
        }
    }

    fn stale(f: *const Field, g: *const Game, wanted: []const Lamp) bool {
        if (f.shown == null or f.boxes.items.len != f.seen.items.len) return true;
        const middle: v.Vec3 = v.add(f.origin, .{ nx * cell / 2.0, 0, nz * cell / 2.0 });
        const up = g.feet - f.origin[1];
        if (@abs(g.head.position[0] - middle[0]) > 4 or @abs(g.head.position[2] - middle[2]) > 4 or up < 1 or up > 5) return true;
        for (f.boxes.items, f.seen.items) |a, b| if (a.moved(b)) return true;
        if (wanted.len != f.lamp_count) return true;
        for (wanted) |w| {
            for (f.lamps[0..f.lamp_count]) |l| {
                if (v.distance(l.position, w.position) < 0.05 and l.radius == w.radius) break;
            } else return true;
        }
        return false;
    }

    fn begin(f: *Field, g: *Game, wanted: []const Lamp) !void {
        if (f.stores == null) f.stores = try g.gpa.create([2]Store);
        if (f.worker == null) {
            const w = try g.gpa.create(Worker);
            errdefer g.gpa.destroy(w);
            w.* = .{ .io = g.io };
            w.thread = try std.Thread.spawn(.{}, Worker.run, .{w});
            f.worker = w;
        }
        const w = f.worker.?;
        f.boxes.clearRetainingCapacity();
        try f.boxes.appendSlice(g.gpa, f.seen.items);
        w.boxes.clearRetainingCapacity();
        try w.boxes.appendSlice(g.gpa, f.seen.items);
        @memcpy(f.lamps[0..wanted.len], wanted);
        f.lamp_count = wanted.len;
        // cell centres on multiples of the cell, so that a wall on the building grid takes one layer
        const head = g.head.position;
        const corner: v.Vec3 = .{ head[0] - nx * cell / 2.0, @floor(g.feet - 2), head[2] - nz * cell / 2.0 };
        for (&f.origin, corner) |*o, c| o.* = @round(c / cell) * cell - cell / 2.0;

        w.origin = f.origin;
        @memcpy(w.lamps[0..wanted.len], wanted);
        w.lamp_count = wanted.len;
        w.target = &f.stores.?[f.front ^ 1];

        w.mutex.lockUncancelable(w.io);
        w.state.store(.busy, .release);
        w.cond.signal(w.io);
        w.mutex.unlock(w.io);
    }

    fn publish(f: *Field, w: *Worker) void {
        f.front ^= 1;
        const store = &f.stores.?[f.front];
        versions +%= 1;
        f.shown = .{ .origin = f.origin, .version = versions, .lamp_count = @intCast(f.lamp_count), .sky = &store.sky, .lamps = .{ &store.lamps[0], &store.lamps[1] } };
        f.shown_lamps = f.lamps;
        f.shown_count = f.lamp_count;
        w.state.store(.idle, .release);
    }
};

fn index(x: usize, y: usize, z: usize) usize {
    return (z * ny + y) * nx + x;
}

fn inside(origin: v.Vec3, at: v.Vec3) bool {
    const size = [3]f32{ nx * cell, ny * cell, nz * cell };
    for (0..3) |k| if (!(at[k] >= origin[k] and at[k] < origin[k] + size[k])) return false;
    return true;
}

/// Buildings and doors, and broad opaque panels that are fixed to the world.
fn occluder(g: *const Game, p: model.Part, i: usize) ?Box {
    if (p.material == .glass or p.material == .polycarbonate) return null;
    switch (p.kind) {
        .wall, .floor, .roof, .door, .step => {},
        // the ceiling under the slopes closes the room
        .gable, .hip => return .{ .id = p.id, .version = p.version, .pose = .{ .position = v.apply(p.pose(), .{ 0, -p.size[1] / 2, 0 }), .rotation = p.rotation }, .half = .{ p.size[0] / 2, 0.006, p.size[2] / 2 } },
        .sheet, .plate, .block, .beam => {
            const s = p.size;
            const middle = s[0] + s[1] + s[2] - @max(s[0], s[1], s[2]) - @min(s[0], s[1], s[2]);
            if (middle < 0.6 or i >= g.sim.states.items.len or !g.sim.assemblyOf(@intCast(i)).anchored) return null;
        },
        else => return null,
    }
    var box: Box = .{ .id = p.id, .version = p.version, .pose = p.pose(), .half = p.half(), .plane_count = p.plane_count };
    box.planes = p.planes;
    return box;
}
