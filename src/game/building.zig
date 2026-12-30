//! Building in first person: walls, floors and roofs drawn by dragging, openings cut into walls.
const std = @import("std");
const v = @import("vec.zig");
const terrain = @import("../terrain.zig");
const catalog = @import("catalog.zig");
const model = @import("model.zig");
const paint = @import("paint.zig");
const tools = @import("tools.zig");
const prefabs = @import("prefabs.zig");
const walk = @import("walk.zig");
const input = @import("../input.zig");
const Game = @import("game.zig").Game;
const HandState = @import("game.zig").HandState;
const add = @import("starter.zig").add;

pub const Piece = enum { room, wall, floor, roof, gable, hip, window, doorway, door, garage, stairs, lstairs, ramp, fence, railing, light };

pub const names = std.enums.directEnumArray(Piece, []const u8, 0, .{
    .room = "Draw room",
    .wall = "Draw wall",
    .floor = "Draw floor",
    .roof = "Flat roof",
    .gable = "Gable roof",
    .hip = "Hip roof",
    .window = "Cut window",
    .doorway = "Cut doorway",
    .door = "Hinged door",
    .garage = "Garage door",
    .stairs = "Stairs",
    .lstairs = "L stairs",
    .ramp = "Ramp",
    .fence = "Fence",
    .railing = "Railing",
    .light = "Ceiling lamp",
});

/// Half of this is the shortest wall or floor.
pub const grid = 0.5;
pub const wall_height = 2.6;
pub const thickness = 0.16;
pub const slab = 0.06;
/// From one floor to the next.
pub const storey = wall_height + slab;
pub const storeys = 3;

const Opening = struct { width: f32, bottom: f32, top: f32 };

fn opening(piece: Piece) ?Opening {
    return switch (piece) {
        .window => .{ .width = 1.2, .bottom = 0.9, .top = 2.1 },
        .doorway, .door => .{ .width = 1, .bottom = 0, .top = 2.15 },
        .garage => .{ .width = 3, .bottom = 0, .top = 2.3 },
        else => null,
    };
}

/// A wall from one end to the other, standing on the height of `from`.
pub fn wallPart(from: v.Vec3, to: v.Vec3, extend: f32) ?model.Part {
    const span: v.Vec3 = .{ to[0] - from[0], 0, to[2] - from[2] };
    const length = v.length(span);
    if (length < grid * 0.5) return null;
    var p = model.Part.init(.wall, .{ from[0] + span[0] / 2, from[1] + wall_height / 2.0, from[2] + span[2] / 2 });
    p.size = .{ length + extend, wall_height, thickness };
    p.rotation = v.yaw(std.math.atan2(-span[2], span[0]));
    return p;
}

/// A floor or roof over the rectangle between two corners.
pub fn slabPart(kind: catalog.Kind, from: v.Vec3, to: v.Vec3, y: f32) ?model.Part {
    const width = @abs(to[0] - from[0]);
    const depth = @abs(to[2] - from[2]);
    if (width < grid * 0.5 or depth < grid * 0.5) return null;
    const thick: f32 = if (kind == .roof) 0.08 else slab;
    var p = model.Part.init(kind, .{ (from[0] + to[0]) / 2, y + thick / 2, (from[2] + to[2]) / 2 });
    p.size = .{ width, thick, depth };
    return p;
}

const Spot = struct { point: v.Vec3, normal: v.Vec3, wall: u32 };

/// The nearest wall face level with `from`, looking the four ways.
fn nearestWall(g: *const Game, from: v.Vec3) ?Spot {
    var best: ?Spot = null;
    var nearest: f32 = 8;
    for ([_]v.Vec3{ .{ 1, 0, 0 }, .{ -1, 0, 0 }, .{ 0, 0, 1 }, .{ 0, 0, -1 } }) |way| {
        var distance: f32 = nearest;
        var hit: ?model.Part = null;
        for (g.doc.parts.items) |p| {
            if (p.kind != .wall and p.kind != .window and p.kind != .door) continue;
            if (v.rayBox(p.pose(), p.half(), from, way)) |d| if (d < distance) {
                distance = d;
                hit = p;
            };
        }
        // a window or a door takes no switch
        const wall = hit orelse continue;
        if (wall.kind != .wall) continue;
        const face = v.rotate(wall.rotation, .{ 0, 0, 1 });
        const normal = if (v.dot(face, way) > 0) v.scale(face, -1) else face;
        best = .{ .point = v.add(from, v.scale(way, distance)), .normal = normal, .wall = wall.id };
        nearest = distance;
    }
    return best;
}

fn nearby(g: *const Game, kind: catalog.Kind, at: v.Vec3, reach: f32) ?u32 {
    for (g.doc.parts.items) |p| if (p.kind == kind and p.pinned and v.distance(p.position, at) < reach) return p.id;
    return null;
}

/// A battery fixed to a wall near `at`, not one that stands about.
fn wallBattery(g: *Game, at: v.Vec3) ?u32 {
    for (g.doc.welds.items) |w| {
        for ([2][2]u32{ .{ w.a, w.b }, .{ w.b, w.a } }) |pair| {
            const battery = g.doc.part(pair[0]) orelse continue;
            const wall = g.doc.part(pair[1]) orelse continue;
            if (battery.kind == .battery and v.distance(battery.position, at) < 12 and wall.kind == .wall) return battery.id;
        }
    }
    return null;
}

/// Hangs a lamp over `x`, `z` of the floor at `floor`, on a switch on the nearest wall, with a battery.
pub fn ceilingLamp(g: *Game, x: f32, floor: f32, z: f32) !bool {
    const spot = nearestWall(g, .{ x, floor + 1.2, z }) orelse return false;
    const first = g.doc.parts.items.len;
    const turn = v.yaw(std.math.atan2(spot.normal[0], spot.normal[2]));
    const lamp = try add(g, .lamp, .{ x, floor + wall_height - 0.1, z }, .{ .pinned = true });
    const at = v.add(spot.point, v.scale(spot.normal, 0.025));
    const lever = nearby(g, .switch_box, at, 0.6) orelse made: {
        const id = try add(g, .switch_box, at, .{ .pinned = true, .rotation = turn });
        g.doc.part(id).?.state = 1;
        const battery = wallBattery(g, at) orelse new: {
            const place_at = v.add(spot.point, v.add(v.scale(spot.normal, 0.09), .{ 0, 1.15, 0 }));
            break :new try add(g, .battery, place_at, .{ .pinned = true, .rotation = turn, .paint = 5 });
        };
        try prefabs.link(g, .wire, battery, id);
        break :made id;
    };
    try prefabs.link(g, .wire, lever, lamp);
    try weldStatic(g, first);
    return true;
}

/// The top of the highest wall standing within the rectangle, if any.
fn wallTop(g: *const Game, from: v.Vec3, to: v.Vec3) ?f32 {
    var top: ?f32 = null;
    for (g.doc.parts.items) |p| {
        if (p.kind != .wall) continue;
        var inside = true;
        for ([_]usize{ 0, 2 }) |axis| {
            if (p.position[axis] < @min(from[axis], to[axis]) - 0.3 or p.position[axis] > @max(from[axis], to[axis]) + 0.3) inside = false;
        }
        if (inside) top = @max(top orelse 0, p.position[1] + p.size[1] / 2);
    }
    return top;
}

/// A roof over the walls along the rectangle between two corners, resting on height `y`. The ridge runs
/// along the longer side, or along the shorter one if `across`.
pub fn roofPart(kind: catalog.Kind, from: v.Vec3, to: v.Vec3, y: f32, across: bool) ?model.Part {
    var width = @abs(to[0] - from[0]);
    var depth = @abs(to[2] - from[2]);
    if (width < 2 * grid or depth < 2 * grid) return null;
    // out to the outer faces of the walls, and a hip roof's eaves past them
    const eaves: f32 = if (kind == .hip) 0.5 else 0;
    width += thickness + eaves;
    depth += thickness + eaves;
    const turned = (width > depth) != across;
    const span = if (turned) depth else width;
    const rise = std.math.clamp(span * 0.35, 0.4, 2.4);
    var p = model.Part.init(kind, .{ (from[0] + to[0]) / 2, y + rise / 2, (from[2] + to[2]) / 2 });
    p.size = .{ span, rise, if (turned) width else depth };
    p.rotation = v.yaw(if (turned) std.math.pi / 2.0 else 0);
    return p;
}

/// Welds the anchored building parts made since `first` to what they touch.
pub fn weldStatic(g: *Game, first: usize) !void {
    const parts = g.doc.parts.items;
    for (parts[first..], first..) |a, i| {
        for (parts[0..i]) |b| {
            if (!catalog.info(a.kind).auto_weld or !catalog.info(b.kind).auto_weld or !b.pinned) continue;
            if (v.distance(a.position, b.position) > (v.length(a.size) + v.length(b.size)) / 2 + 0.01) continue;
            if (v.boxesTouch(a.pose(), a.half(), b.pose(), b.half(), 0.004)) try g.doc.weld(g.gpa, a.id, b.id);
        }
    }
}

/// Adds an anchored building part. Walls and floors remember in `state` which drawn piece they came from.
pub fn place(g: *Game, part: model.Part) !u32 {
    var p = part;
    p.pinned = true;
    const id = try g.doc.addPart(g.gpa, p);
    if ((p.kind == .wall or p.kind == .floor) and p.state == 0) g.doc.part(id).?.state = @floatFromInt(id);
    return id;
}

/// The floor whose top is at `y` under x, z.
fn floorPart(g: *const Game, x: f32, z: f32, y: f32) ?model.Part {
    for (g.doc.parts.items) |p| {
        if (p.kind != .floor or @abs(p.position[1] + p.size[1] / 2 - y) > 0.03) continue;
        const local = v.unapply(p.pose(), .{ x, p.position[1], z });
        if (@abs(local[0]) <= p.size[0] / 2 and @abs(local[2]) <= p.size[2] / 2) return p;
    }
    return null;
}

/// Draws the stretches of the line from `lo` to `hi` along `axis` that have no wall of that storey yet.
fn wallRun(g: *Game, axis: usize, across: f32, lo: f32, hi: f32, y: f32) !void {
    const other = 2 - axis;
    var free: [16][2]f32 = undefined;
    free[0] = .{ lo, hi };
    var count: usize = 1;
    for (g.doc.parts.items) |p| {
        if (p.kind != .wall or @abs(p.position[other] - across) > 0.1) continue;
        if (@abs(v.rotate(p.rotation, .{ 1, 0, 0 })[axis]) < 0.99) continue;
        const base = p.position[1] - p.size[1] / 2;
        if (base < y - 0.3 or base > y + wall_height - 0.1) continue;
        const from = p.position[axis] - p.size[0] / 2;
        const to = p.position[axis] + p.size[0] / 2;
        var i: usize = 0;
        while (i < count) : (i += 1) {
            const a, const b = free[i];
            if (to <= a or from >= b) continue;
            free[i] = .{ a, @min(from, b) };
            if (to < b and count < free.len) {
                free[count] = .{ to, b };
                count += 1;
            }
        }
    }
    for (free[0..count]) |run| {
        if (run[1] - run[0] < grid * 0.6) continue;
        var from: v.Vec3 = .{ 0, y, 0 };
        from[axis] = run[0];
        from[other] = across;
        var to = from;
        to[axis] = run[1];
        _ = try place(g, wallPart(from, to, 0) orelse continue);
    }
}

/// Four walls on the rectangle between two corners, and a floor unless one is there already.
pub fn room(g: *Game, from: v.Vec3, to: v.Vec3) !bool {
    const lo: v.Vec3 = .{ @min(from[0], to[0]), from[1], @min(from[2], to[2]) };
    const hi: v.Vec3 = .{ @max(from[0], to[0]), from[1], @max(from[2], to[2]) };
    if (hi[0] - lo[0] < 2 * grid or hi[2] - lo[2] < 2 * grid) return false;
    const first = g.doc.parts.items.len;
    const x = (lo[0] + hi[0]) / 2;
    const z = (lo[2] + hi[2]) / 2;
    var y = from[1];
    if (floorPart(g, x, z, y) == null or y - terrain.height(x, z) < 0.03) {
        if (floorPart(g, x, z, y + slab) == null) {
            const half = thickness / 2.0;
            var west = lo[0] - half;
            var east = hi[0] + half;
            var north = lo[2] - half;
            var south = hi[2] + half;
            // stops at the floor of the room next door
            for (g.doc.parts.items) |p| {
                if (p.kind != .floor or @abs(p.position[1] - (y + slab / 2.0)) > 0.03) continue;
                const reach = v.extents(p.rotation, p.half());
                const left = p.position[0] - reach[0];
                const right = p.position[0] + reach[0];
                const back = p.position[2] - reach[2];
                const front = p.position[2] + reach[2];
                if (@min(south, front) - @max(north, back) > 0.3) {
                    if (right > west and right - west < 0.3) west = right;
                    if (left < east and east - left < 0.3) east = left;
                }
                if (@min(east, right) - @max(west, left) > 0.3) {
                    if (front > north and front - north < 0.3) north = front;
                    if (back < south and south - back < 0.3) south = back;
                }
            }
            _ = try place(g, slabPart(.floor, .{ west, y, north }, .{ east, y, south }, y).?);
        }
        y += slab;
    }
    for ([_]f32{ lo[2], hi[2] }) |across| try wallRun(g, 0, across, lo[0] - thickness / 2.0, hi[0] + thickness / 2.0, y);
    for ([_]f32{ lo[0], hi[0] }) |across| try wallRun(g, 2, across, lo[2] + thickness / 2.0, hi[2] - thickness / 2.0, y);
    try weldStatic(g, first);
    return true;
}

/// Whether two parts came from the same drawn wall, floor or flight of stairs.
pub fn sameUnit(a: model.Part, b: model.Part) bool {
    if (a.id == b.id) return true;
    const same_group = switch (a.kind) {
        .wall, .window, .door => b.kind == .wall or b.kind == .window or b.kind == .door,
        .floor, .step => a.kind == b.kind,
        else => false,
    };
    return same_group and a.state != 0 and a.state == b.state;
}

fn fitting(k: catalog.Kind) bool {
    return k == .switch_box or k == .button or k == .battery or k == .lamp;
}

/// Whether `state` holds the number of a drawn piece.
pub fn grouped(k: catalog.Kind) bool {
    return switch (k) {
        .wall, .window, .door, .floor, .step => true,
        else => false,
    };
}

/// The parts that are moved and deleted with `part`: its drawn piece and what is fixed to that.
pub fn members(g: *Game, part: model.Part, out: *std.ArrayList(u32)) void {
    out.clearRetainingCapacity();
    for (g.doc.parts.items) |p| if (sameUnit(part, p)) out.appendAssumeCapacity(p.id);
    const own = out.items.len;
    if (part.state == 0) return;
    for (g.doc.welds.items) |w| {
        for ([2][2]u32{ .{ w.a, w.b }, .{ w.b, w.a } }) |pair| {
            if (std.mem.indexOfScalar(u32, out.items[0..own], pair[0]) == null) continue;
            if (std.mem.indexOfScalar(u32, out.items, pair[1]) != null) continue;
            const other = g.doc.part(pair[1]) orelse continue;
            if (fitting(other.kind)) out.appendAssumeCapacity(pair[1]);
        }
    }
}

/// Lintels and sills are lower than a wall.
fn header(p: model.Part) bool {
    return p.kind == .wall and p.size[1] < wall_height - 0.1;
}

/// Whether the part is a window, a door, or the wall above or below one.
pub fn isOpening(p: model.Part) bool {
    return p.state != 0 and (p.kind == .window or p.kind == .door or header(p));
}

/// Takes away the buttons of a motor door, and the batteries that power only those.
fn unwire(g: *Game, door: u32) void {
    var sources: [4]u32 = undefined;
    var count: usize = 0;
    for (g.doc.joints.items) |j| {
        if (j.kind != .wire or j.b != door) continue;
        for (g.doc.joints.items) |k| if (k.kind == .wire and k.b == j.a and count < sources.len) {
            sources[count] = k.a;
            count += 1;
        };
    }
    for (sources[0..count]) |source| {
        if ((g.doc.part(source) orelse continue).kind != .battery) continue;
        var i: usize = 0;
        var spare = true;
        while (i < g.doc.joints.items.len) {
            const j = g.doc.joints.items[i];
            if (j.kind != .wire or j.a != source) {
                i += 1;
                continue;
            }
            const button = (g.doc.part(j.b) orelse {
                i += 1;
                continue;
            }).*;
            // a button that works something else stays, and so does the battery
            const elsewhere = for (g.doc.joints.items) |k| {
                if (k.kind == .wire and k.a == button.id and k.b != door) break true;
            } else false;
            if (button.kind != .button or elsewhere) {
                spare = false;
                i += 1;
                continue;
            }
            g.doc.removePart(g.gpa, button.id);
            i = 0;
        }
        if (spare) g.doc.removePart(g.gpa, source);
    }
}

/// Fills in the opening that `part` belongs to, making the wall whole again.
pub fn closeOpening(g: *Game, part: model.Part) !bool {
    var base: ?model.Part = null;
    for (g.doc.parts.items) |p| if (p.kind == .wall and sameUnit(part, p)) {
        base = p;
    };
    const origin = base orelse return false;
    const axis = v.rotate(origin.rotation, .{ 1, 0, 0 });
    const along = struct {
        fn f(o: model.Part, a: v.Vec3, p: model.Part) f32 {
            return v.dot(v.sub(p.position, o.position), a);
        }
    }.f;
    var found: ?model.Part = null;
    for (g.doc.parts.items) |p| {
        if (!header(p) or !sameUnit(part, p)) continue;
        if (found == null or @abs(along(origin, axis, p) - along(origin, axis, part)) < @abs(along(origin, axis, found.?) - along(origin, axis, part))) found = p;
    }
    const top = found orelse return false;
    const from = along(origin, axis, top) - top.size[0] / 2 - 0.02;
    const to = along(origin, axis, top) + top.size[0] / 2 + 0.02;

    var lo = std.math.inf(f32);
    var hi = -std.math.inf(f32);
    var low = std.math.inf(f32);
    var high = -std.math.inf(f32);
    var lifted: paint.Lifted = .{};
    defer lifted.deinit(g.gpa);
    var i: usize = 0;
    while (i < g.doc.parts.items.len) {
        const p = g.doc.parts.items[i];
        const x = along(origin, axis, p);
        const wall = p.kind == .wall;
        const reach = if (wall) p.size[0] / 2 else 0;
        if (!sameUnit(part, p) or x + reach < from or x - reach > to) {
            i += 1;
            continue;
        }
        if (wall) {
            lo = @min(lo, x - reach);
            hi = @max(hi, x + reach);
            low = @min(low, p.position[1] - p.size[1] / 2);
            high = @max(high, p.position[1] + p.size[1] / 2);
        }
        if (p.kind == .door) unwire(g, p.id);
        if (wall) try paint.lift(g.gpa, &g.doc.layers, p, &lifted);
        g.doc.removePart(g.gpa, p.id);
        i = 0;
    }
    var whole = origin;
    whole.size = .{ hi - lo, high - low, origin.size[2] };
    whole.position = v.add(origin.position, v.scale(axis, (lo + hi) / 2));
    whole.position[1] = (low + high) / 2;
    const first = g.doc.parts.items.len;
    _ = try place(g, whole);
    try paint.lay(g.gpa, &g.doc.layers, &lifted, g.doc.parts.items[first..]);
    try weldStatic(g, first);
    return true;
}

/// Deletes a drawn piece; a door, window, lintel or sill closes its opening instead.
pub fn remove(g: *Game, part: model.Part) !void {
    if (isOpening(part) and try closeOpening(g, part)) return;
    members(g, part, &g.ids);
    for (g.ids.items) |id| g.doc.removePart(g.gpa, id);
}

/// What picking up an opening puts in the hand.
pub fn pieceOf(g: *const Game, part: model.Part) Piece {
    if (part.kind == .window) return .window;
    if (part.kind == .door) return if (part.size[0] > 2) .garage else .door;
    for (g.doc.parts.items) |p| {
        if (p.id == part.id or !sameUnit(part, p) or (p.kind != .window and p.kind != .door)) continue;
        if (@abs(p.position[0] - part.position[0]) < 0.1 and @abs(p.position[2] - part.position[2]) < 0.1) return pieceOf(g, p);
    }
    return .doorway;
}

/// Frees the drawn piece from its neighbours so that it can be moved alone.
pub fn detach(g: *Game, part: model.Part) !void {
    members(g, part, &g.ids);
    var i: usize = 0;
    while (i < g.doc.welds.items.len) {
        const w = g.doc.welds.items[i];
        const a = std.mem.indexOfScalar(u32, g.ids.items, w.a) != null;
        const b = std.mem.indexOfScalar(u32, g.ids.items, w.b) != null;
        if (a != b) _ = g.doc.welds.swapRemove(i) else i += 1;
    }
    for (g.ids.items) |id| if (g.doc.part(id).?.kind != .door) try g.doc.weld(g.gpa, part.id, id);
}

/// Welds a piece that was set down to the building around it.
pub fn reweld(g: *Game, ids: []const u32) !void {
    for (ids) |id| {
        const a = (g.doc.part(id) orelse continue).*;
        if (!catalog.info(a.kind).auto_weld) continue;
        for (g.doc.parts.items) |b| {
            if (!b.pinned or !catalog.info(b.kind).auto_weld or b.id == id) continue;
            if (v.distance(a.position, b.position) > (v.length(a.size) + v.length(b.size)) / 2 + 0.01) continue;
            if (v.boxesTouch(a.pose(), a.half(), b.pose(), b.half(), 0.004)) try g.doc.weld(g.gpa, id, b.id);
        }
    }
}

/// Where a moved piece goes: whole quarter metres along the floor and eighth turns, at its own height.
pub fn slide(start: v.Pose, wanted: v.Pose) v.Pose {
    var at = start.position;
    for ([_]usize{ 0, 2 }) |axis| at[axis] += v.round(wanted.position[axis] - start.position[axis], 0.25);
    const forward = v.rotate(v.mul(wanted.rotation, v.conj(start.rotation)), .{ 1, 0, 0 });
    const turn = v.round(std.math.atan2(-forward[2], forward[0]), std.math.pi / 4.0);
    return .{ .position = at, .rotation = v.unit(v.mul(v.yaw(turn), start.rotation)) };
}

/// The paint of a wall that ends at height `y`.
fn wallPaint(g: *const Game, y: f32) u8 {
    for (g.doc.parts.items) |p| if (p.kind == .wall and p.paint != 0 and @abs(p.position[1] + p.size[1] / 2 - y) < 0.1) return p.paint;
    return 0;
}

/// The wall that holds the point.
pub fn wallAt(g: *Game, point: v.Vec3) ?u32 {
    for (g.doc.parts.items) |p| if (p.kind == .wall and v.boxDistance(p.pose(), p.half(), point) < 0.01) return p.id;
    return null;
}

/// Cuts an opening into a wall around `point` and fits what belongs in it. `inward` is the side of
/// the wall, +1 or -1 along its local Z, that doors swing to.
pub fn cut(g: *Game, wall_id: u32, point: v.Vec3, piece: Piece, inward: f32) !bool {
    const gap = opening(piece) orelse return false;
    const wall = (g.doc.part(wall_id) orelse return false).*;
    const length, const height, const depth = wall.size;
    if (wall.kind != .wall or length < gap.width - 0.001 or height < gap.top + 0.05) return false;
    const spare = (length - gap.width) / 2;
    const x = std.math.clamp(v.unapply(wall.pose(), point)[0], -spare, spare);
    const base = -height / 2;

    var partners: [32]u32 = undefined;
    var count: usize = 0;
    for (g.doc.welds.items) |w| {
        if ((w.a != wall_id and w.b != wall_id) or count == partners.len) continue;
        partners[count] = if (w.a == wall_id) w.b else w.a;
        count += 1;
    }
    var lifted: paint.Lifted = .{};
    defer lifted.deinit(g.gpa);
    try paint.lift(g.gpa, &g.doc.layers, wall, &lifted);
    g.doc.removePart(g.gpa, wall_id);
    const first = g.doc.parts.items.len;

    const left = x - gap.width / 2 + length / 2;
    const right = length / 2 - x - gap.width / 2;
    var piece_of = wall;
    const Segment = struct { x: f32, y: f32, width: f32, height: f32 };
    const segments = [_]Segment{
        // the lintel comes first: doors hang on it
        .{ .x = x, .y = base + (gap.top + height) / 2, .width = gap.width, .height = height - gap.top },
        .{ .x = -length / 2 + left / 2, .y = 0, .width = left, .height = height },
        .{ .x = length / 2 - right / 2, .y = 0, .width = right, .height = height },
        .{ .x = x, .y = base + gap.bottom / 2, .width = gap.width, .height = gap.bottom },
    };
    var lintel: u32 = 0;
    for (segments, 0..) |s, i| {
        if (s.width < 0.03 or s.height < 0.03) continue;
        piece_of.size = .{ s.width, s.height, depth };
        piece_of.position = v.apply(wall.pose(), .{ s.x, s.y, 0 });
        const id = try place(g, piece_of);
        if (i == 0) lintel = id;
    }
    try paint.lay(g.gpa, &g.doc.layers, &lifted, g.doc.parts.items[first..]);

    const middle = base + (gap.bottom + gap.top) / 2;
    if (piece == .window) {
        var glass = model.Part.init(.window, v.apply(wall.pose(), .{ x, middle, 0 }));
        glass.size = .{ gap.width, gap.top - gap.bottom, 0.04 };
        glass.rotation = wall.rotation;
        glass.state = wall.state;
        _ = try place(g, glass);
    }
    try weldStatic(g, first);
    for (partners[0..count]) |id| {
        const other = (g.doc.part(id) orelse continue).*;
        for (g.doc.parts.items[first..]) |p| {
            if (v.boxesTouch(p.pose(), p.half(), other.pose(), other.half(), 0.004)) try g.doc.weld(g.gpa, p.id, id);
        }
    }
    if (piece == .door) try hingedDoor(g, wall, lintel, x, gap);
    if (piece == .garage) try garageDoor(g, wall, lintel, x, gap, inward);
    return true;
}

fn hingedDoor(g: *Game, wall: model.Part, lintel: u32, x: f32, gap: Opening) !void {
    const base = -wall.size[1] / 2;
    const size: v.Vec3 = .{ gap.width - 0.04, gap.top - 0.05, 0.05 };
    const middle = base + 0.03 + size[1] / 2;
    var door = model.Part.init(.door, v.apply(wall.pose(), .{ x, middle, 0 }));
    door.size = size;
    door.rotation = wall.rotation;
    door.state = wall.state;
    const id = try g.doc.addPart(g.gpa, door);
    try g.sync();
    const hinge = try prefabs.connect(g, .hinge, lintel, v.apply(wall.pose(), .{ x - size[0] / 2, middle, 0 }), id, door.position, .{ 0, 1, 0 });
    hinge.travel = 1.9;
    hinge.force = 3;
}

/// A panel that tilts up inwards, with a battery and a button on each side.
fn garageDoor(g: *Game, wall: model.Part, lintel: u32, x: f32, gap: Opening, inward: f32) !void {
    const base = -wall.size[1] / 2;
    const size: v.Vec3 = .{ gap.width - 0.06, gap.top - 0.05, 0.04 };
    var panel = model.Part.init(.door, v.apply(wall.pose(), .{ x, base + 0.03 + size[1] / 2, 0 }));
    panel.size = size;
    panel.rotation = wall.rotation;
    panel.paint = 6;
    panel.state = wall.state;
    const id = try g.doc.addPart(g.gpa, panel);
    try g.sync();
    const top = v.apply(wall.pose(), .{ x, base + 0.03 + size[1], 0 });
    const hinge = try prefabs.connect(g, .servo, lintel, top, id, panel.position, v.rotate(wall.rotation, .{ 1, 0, 0 }));
    hinge.travel = -1.5 * inward;
    hinge.speed = 0.6;
    hinge.force = 5000;

    const clear = wall.size[0] / 2 - x - gap.width / 2;
    const beside = if (clear >= 0.12) x + gap.width / 2 + @min(clear, 0.3) / 2 else x - gap.width / 2 - 0.1;
    const face = wall.size[2] / 2;
    const first = g.doc.parts.items.len;
    const battery = try add(g, .battery, v.apply(wall.pose(), .{ x + 0.8, base + gap.top + 0.16, inward * (face + 0.09) }), .{ .rotation = wall.rotation, .paint = 5, .pinned = true });
    var buttons: [2]u32 = undefined;
    for (&buttons, [_]f32{ inward, -inward }) |*button, side| {
        const turn = v.mul(wall.rotation, v.yaw(if (side > 0) 0 else std.math.pi));
        button.* = try add(g, .button, v.apply(wall.pose(), .{ beside, base + 1.2, side * (face + 0.025) }), .{ .rotation = turn, .pinned = true });
    }
    try weldStatic(g, first);
    try prefabs.link(g, .wire, battery, buttons[0]);
    try prefabs.link(g, .wire, battery, buttons[1]);
    try prefabs.link(g, .wire, buttons[0], id);
    try prefabs.link(g, .wire, buttons[1], id);
}

const tread = 0.27;
const steps = 13;
/// Steps below the landing of an L-shaped flight.
const lower = 6;

/// Solid steps up one storey, climbing away along the local -Z; `bend` turns the upper half to the right.
pub fn stairs(g: *Game, at: v.Vec3, turn: f32, bend: bool) !void {
    const first = g.doc.parts.items.len;
    const rise = storey / @as(f32, steps);
    const rotation = v.yaw(turn);
    var flight: f32 = 0;
    for (0..steps) |i| {
        const n: f32 = @floatFromInt(i);
        const height = rise * (n + 1);
        var p = model.Part.init(.step, undefined);
        p.size = .{ 1, height, tread };
        var offset: v.Vec3 = .{ 0, height / 2, -tread * n };
        const corner = -tread * (lower - 0.5) - 0.5;
        if (bend and i == lower) {
            p.size[2] = 1;
            offset[2] = corner;
        } else if (bend and i > lower) {
            p.size = .{ tread, height, 1 };
            offset = .{ 0.5 + tread * (n - lower - 0.5), height / 2, corner };
        }
        p.position = v.add(at, v.rotate(rotation, offset));
        p.rotation = rotation;
        p.state = flight;
        const id = try place(g, p);
        // the flight is named after its first step
        if (i == 0) {
            flight = @floatFromInt(id);
            g.doc.part(id).?.state = flight;
        }
    }
    try weldStatic(g, first);
    try stairwells(g);
}

/// A rectangle of floor to leave open, in the frame of a flight's first step.
const Hole = struct { x: [2]f32, z: [2]f32 };

fn holes(g: *const Game, first: model.Part) [2]?Hole {
    const bend = for (g.doc.parts.items) |p| {
        if (p.kind == .step and p.state == first.state and p.size[2] > 0.5) break true;
    } else false;
    const back = tread / 2.0;
    if (!bend) return .{ .{ .x = .{ -0.5, 0.5 }, .z = .{ back - tread * steps, back } }, null };
    const corner = back - tread * lower;
    return .{
        .{ .x = .{ -0.5, 0.5 }, .z = .{ corner - 1, back } },
        .{ .x = .{ 0.5, 0.5 + tread * (steps - lower - 1) }, .z = .{ corner - 1, corner } },
    };
}

/// Splits the floor around the hole, if the hole is in it. Returns whether it did.
fn open(g: *Game, floor: model.Part, first: model.Part, hole: Hole) !bool {
    const base = first.position[1] - first.size[1] / 2;
    const bottom = floor.position[1] - floor.size[1] / 2;
    if (bottom < base + 1 or bottom > base + storey + 0.3) return false;
    var middle = v.apply(first.pose(), .{ (hole.x[0] + hole.x[1]) / 2, 0, (hole.z[0] + hole.z[1]) / 2 });
    middle[1] = floor.position[1];
    const centre = v.unapply(floor.pose(), middle);
    const relative = v.mul(v.conj(floor.rotation), first.rotation);
    const reach = v.extents(relative, .{ (hole.x[1] - hole.x[0]) / 2, 0, (hole.z[1] - hole.z[0]) / 2 });
    const hx = floor.size[0] / 2;
    const hz = floor.size[2] / 2;
    const x = [2]f32{ @max(-hx, centre[0] - reach[0]), @min(hx, centre[0] + reach[0]) };
    const z = [2]f32{ @max(-hz, centre[2] - reach[2]), @min(hz, centre[2] + reach[2]) };
    if (x[1] - x[0] < 0.02 or z[1] - z[0] < 0.02) return false;
    var lifted: paint.Lifted = .{};
    defer lifted.deinit(g.gpa);
    try paint.lift(g.gpa, &g.doc.layers, floor, &lifted);
    g.doc.removePart(g.gpa, floor.id);
    const made = g.doc.parts.items.len;
    for ([4][4]f32{
        .{ -hx, x[0], -hz, hz },
        .{ x[1], hx, -hz, hz },
        .{ x[0], x[1], -hz, z[0] },
        .{ x[0], x[1], z[1], hz },
    }) |r| {
        if (r[1] - r[0] < 0.02 or r[3] - r[2] < 0.02) continue;
        var piece = floor;
        piece.size = .{ r[1] - r[0], floor.size[1], r[3] - r[2] };
        piece.position = v.apply(floor.pose(), .{ (r[0] + r[1]) / 2, 0, (r[2] + r[3]) / 2 });
        _ = try place(g, piece);
    }
    try paint.lay(g.gpa, &g.doc.layers, &lifted, g.doc.parts.items[made..]);
    try weldStatic(g, made);
    return true;
}

/// Opens the floors above every flight of stairs.
pub fn stairwells(g: *Game) !void {
    var s: usize = 0;
    while (s < g.doc.parts.items.len) : (s += 1) {
        const first = g.doc.parts.items[s];
        if (first.kind != .step or first.state != @as(f32, @floatFromInt(first.id))) continue;
        for (holes(g, first)) |hole| {
            var i: usize = 0;
            while (i < g.doc.parts.items.len) {
                const p = g.doc.parts.items[i];
                // the list shifts when a floor is split, so the same index is read again
                if (p.kind == .floor and try open(g, p, first, hole orelse break)) continue;
                i += 1;
            }
        }
        s = for (g.doc.parts.items, 0..) |p, i| {
            if (p.id == first.id) break i;
        } else s;
    }
}

pub fn ramp(g: *Game, at: v.Vec3, turn: f32) !void {
    const first = g.doc.parts.items.len;
    const length = 3.2;
    const rise = 1.0;
    const tilt = std.math.asin(@as(f32, rise / length));
    var p = model.Part.init(.floor, v.add(at, .{ 0, rise / 2.0 - slab / 2.0, 0 }));
    p.size = .{ 1.2, slab, length };
    p.rotation = v.mul(v.yaw(turn), v.axisAngle(.{ 1, 0, 0 }, tilt));
    _ = try place(g, p);
    try weldStatic(g, first);
}

/// How near on the plan a point takes a wall end, corner or middle, and a wall or a line through them.
const point_reach = 0.2;
const line_reach = 0.12;
/// How far off square a wall may run and still be drawn square.
const square_reach = std.math.degreesToRadians(6.0);

const Plan = struct { at: v.Vec3, taken: bool };

/// Draws a plan point onto the ends, corners and middles of what is built, else onto a wall's line,
/// else level with one of those points along x or z.
fn onBuilt(g: *const Game, point: v.Vec3, y: f32) Plan {
    var best: f32 = point_reach;
    var found: ?v.Vec3 = null;
    var line: f32 = line_reach;
    var on_line: ?v.Vec3 = null;
    var level: [2]f32 = .{ line_reach, line_reach };
    var levelled = point;
    for (g.doc.parts.items) |p| {
        const run = switch (p.kind) {
            .wall, .fence, .railing => true,
            .floor => false,
            else => continue,
        };
        if (@abs(p.position[1] - y) > wall_height) continue;
        var x = p.size[0] / 2;
        if (p.kind == .wall) x = @max(x - thickness / 2.0, 0);
        const z = if (run) 0 else p.size[2] / 2;
        for ([_]f32{ -1, 0, 1 }) |i| for ([_]f32{ -1, 0, 1 }) |k| {
            if ((run and k != 0) or (!run and i == 0 and k == 0)) continue;
            const at = v.apply(p.pose(), .{ i * x, 0, k * z });
            const away = std.math.hypot(at[0] - point[0], at[2] - point[2]);
            if (away < best) {
                best = away;
                found = at;
            }
            for ([_]usize{ 0, 2 }, 0..) |axis, n| {
                if (@abs(at[axis] - point[axis]) >= level[n]) continue;
                level[n] = @abs(at[axis] - point[axis]);
                levelled[axis] = at[axis];
            }
        };
        if (!run) continue;
        const local = v.unapply(p.pose(), .{ point[0], p.position[1], point[2] });
        if (@abs(local[0]) > x or @abs(local[2]) >= line) continue;
        line = @abs(local[2]);
        on_line = v.apply(p.pose(), .{ local[0], 0, 0 });
    }
    const at = found orelse on_line;
    if (at) |a| return .{ .at = .{ a[0], point[1], a[2] }, .taken = true };
    return .{ .at = levelled, .taken = false };
}

/// The heading of a drawn wall, turned square to the world or to a wall when nearly so.
fn squared(g: *const Game, heading: f32) f32 {
    if (g.snapping.angle > 0) return v.round(heading, g.snapping.angle);
    const quarter = std.math.pi / 2.0;
    var best: f32 = square_reach;
    var out = heading;
    var reference: f32 = 0;
    var i: usize = 0;
    while (true) {
        const turned = reference + v.round(heading - reference, quarter);
        if (@abs(heading - turned) < best) {
            best = @abs(heading - turned);
            out = turned;
        }
        while (i < g.doc.parts.items.len and g.doc.parts.items[i].kind != .wall) i += 1;
        if (i == g.doc.parts.items.len) return out;
        const along = v.rotate(g.doc.parts.items[i].rotation, .{ 1, 0, 0 });
        reference = std.math.atan2(along[2], along[0]);
        i += 1;
    }
}

/// The point the ray means. On an upper storey it is the point's place on the plan, at that height.
fn target(g: *Game, h: *const HandState) ?Plan {
    const level = g.state.level;
    var point = h.aim.point;
    if (h.aim.what != .part and h.aim.what != .ground) {
        if (level == 0) return null;
        const direction = v.rotate(h.aim_pose.rotation, .{ 0, 0, -1 });
        const distance = (@as(f32, @floatFromInt(level)) * storey - h.aim_pose.position[1]) / direction[1];
        if (!(distance > 0 and distance < 25)) return null;
        point = v.add(h.aim_pose.position, v.scale(direction, distance));
    }
    point[0] = v.round(point[0], g.snapping.grid);
    point[2] = v.round(point[2], g.snapping.grid);
    var y = walk.floorAt(g, point[0], point[2], point[1] + 0.05);
    if (level > 0) {
        y = terrain.height(point[0], point[2]) + @as(f32, @floatFromInt(level)) * storey;
        // walls stand on top of the floor of the storey
        if (g.state.piece != .floor and g.state.piece != .room) y += slab;
    }
    if (!g.snapping.surface) return .{ .at = .{ point[0], y, point[2] }, .taken = false };
    return onBuilt(g, .{ point[0], y, point[2] }, y);
}

/// The build tool: drag for walls, floors and roofs, click for the rest.
pub fn update(g: *Game, h: *HandState) !void {
    const s = &g.state;
    s.ghost = null;
    const aim = h.aim;
    if (!h.tracked or h.hold != null or aim.what == .menu) {
        s.drag = null;
        return;
    }
    if (opening(s.piece)) |gap| {
        if (aim.what != .part) return;
        const p = (g.doc.part(aim.part) orelse return).*;
        if (p.kind != .wall) return;
        const spare = @max((p.size[0] - gap.width) / 2, 0);
        var along = v.round(v.unapply(p.pose(), aim.point)[0], g.snapping.grid);
        if (g.snapping.surface and @abs(along) < point_reach) along = 0;
        const x = std.math.clamp(along, -spare, spare);
        var ghost = model.Part.init(.window, v.apply(p.pose(), .{ x, -p.size[1] / 2 + (gap.bottom + gap.top) / 2, 0 }));
        ghost.size = .{ gap.width, gap.top - gap.bottom, p.size[2] + 0.02 };
        ghost.rotation = p.rotation;
        s.ghost = ghost;
        if (!h.triggerPressed()) return;
        const outward = v.dot(v.sub(g.head.position, p.position), v.rotate(p.rotation, .{ 0, 0, 1 }));
        try g.remember();
        if (try cut(g, p.id, v.apply(p.pose(), .{ x, 0, 0 }), s.piece, if (outward > 0) -1 else 1)) {
            try g.sync();
            g.pulse(input.right, 0.6, 0.04);
            g.sound(.{ .kind = .place, .surface = .wood, .position = g.hands[1].aim.point });
            g.say("{s}", .{names[@backingInt(s.piece)]});
        } else {
            g.gpa.free(g.undos.pop().?);
            g.say("Wall too small", .{});
        }
        return;
    }
    const plan = target(g, h) orelse return;
    const point = plan.at;
    if (s.piece == .light) {
        const floor = if (s.level > 0) point[1] else walk.floorAt(g, point[0], point[2], g.feet + 1.2);
        var ghost = model.Part.init(.lamp, .{ point[0], floor + wall_height - 0.1, point[2] });
        ghost.paint = 3;
        s.ghost = ghost;
        if (!h.triggerPressed()) return;
        try g.remember();
        if (try ceilingLamp(g, point[0], floor, point[2])) {
            try g.sync();
            g.pulse(input.right, 0.6, 0.04);
            g.sound(.{ .kind = .place, .surface = .wood, .position = g.hands[1].aim.point });
            g.say("Lamp wired to a wall switch", .{});
        } else {
            g.gpa.free(g.undos.pop().?);
            g.say("Point inside a room", .{});
        }
        return;
    }
    if (s.piece == .stairs or s.piece == .lstairs or s.piece == .ramp) {
        const away = v.sub(point, g.head.position);
        const turn = v.round(std.math.atan2(-away[0], -away[2]), std.math.pi / 2.0) + @as(f32, @floatFromInt(s.turn)) * std.math.pi / 2.0;
        var ghost = model.Part.init(.floor, v.add(point, .{ 0, 0.05, 0 }));
        ghost.size = .{ 1, 0.1, 1 };
        ghost.rotation = v.yaw(turn);
        s.ghost = ghost;
        if (!h.triggerPressed()) return;
        try g.remember();
        try if (s.piece == .ramp) ramp(g, point, turn) else stairs(g, point, turn, s.piece == .lstairs);
        try g.sync();
        g.pulse(input.right, 0.6, 0.04);
        g.sound(.{ .kind = .place, .surface = .wood, .position = g.hands[1].aim.point });
        return;
    }
    if (h.triggerPressed()) s.drag = .{ .start = point };
    const start = (s.drag orelse {
        var marker = model.Part.init(.floor, v.add(point, .{ 0, 0.03, 0 }));
        marker.size = .{ 0.12, 0.06, 0.12 };
        s.ghost = marker;
        return;
    }).start;
    var end: v.Vec3 = .{ point[0], start[1], point[2] };
    const made = switch (s.piece) {
        .room => room: {
            var box = slabPart(.floor, start, end, start[1]) orelse break :room null;
            box.size[1] = wall_height;
            box.position[1] = start[1] + wall_height / 2.0;
            break :room box;
        },
        .wall, .fence, .railing => wall: {
            // an end on something built stays there
            if (!plan.taken) {
                const span = v.sub(end, start);
                const heading = squared(g, std.math.atan2(span[2], span[0]));
                const length = v.round(v.length(span), g.snapping.grid);
                end = v.add(start, .{ @cos(heading) * length, 0, @sin(heading) * length });
            }
            var made = wallPart(start, end, if (s.piece == .wall) thickness else 0) orelse break :wall null;
            if (s.piece != .wall) {
                const kind: catalog.Kind = if (s.piece == .fence) .fence else .railing;
                const info = catalog.info(kind);
                made.kind = kind;
                made.material = info.material;
                made.size = .{ made.size[0], info.size[1], info.size[2] };
                made.position[1] = start[1] + info.size[1] / 2;
            }
            break :wall made;
        },
        .floor => slabPart(.floor, start, end, start[1]),
        else => roof: {
            // on the walls under it, else a storey above the floor pointed at
            const y = wallTop(g, start, end) orelse if (start[1] - terrain.height(start[0], start[2]) > 2) start[1] else start[1] + wall_height;
            if (s.piece == .roof) break :roof slabPart(.roof, start, end, y);
            var made = roofPart(if (s.piece == .hip) .hip else .gable, start, end, y, s.turn % 2 == 1) orelse break :roof null;
            if (made.kind == .gable) made.state = @floatFromInt(wallPaint(g, y));
            break :roof made;
        },
    };
    s.ghost = made;
    if (h.trigger_down) return;
    s.drag = null;
    const part = made orelse return;
    try g.remember();
    const first = g.doc.parts.items.len;
    if (s.piece == .room) {
        if (!try room(g, start, end)) return g.gpa.free(g.undos.pop().?);
    } else {
        _ = try place(g, part);
        try weldStatic(g, first);
    }
    if (part.kind == .floor or s.piece == .room) try stairwells(g);
    try g.sync();
    g.pulse(input.right, 0.6, 0.04);
    g.sound(.{ .kind = .place, .surface = .wood, .position = g.hands[1].aim.point });
    if (s.piece == .room) return g.say("Room {d:.1} x {d:.1} m", .{ part.size[0], part.size[2] });
    g.say("{s} {d:.1} m", .{ catalog.info(part.kind).name, part.size[0] });
}
