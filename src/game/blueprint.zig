//! Blueprints: a captured assembly that can be stamped again, one JSON file each.
const std = @import("std");
const v = @import("vec.zig");
const catalog = @import("catalog.zig");
const model = @import("model.zig");
const paint = @import("paint.zig");
const building = @import("building.zig");
const drive = @import("drive.zig");
const input = @import("../input.zig");
const Game = @import("game.zig").Game;

/// Bump only when an older reader would get a file wrong; new fields with defaults need no bump.
pub const format = 6;
/// What a preview or a ghost draws of a large blueprint: its largest parts.
pub const preview_parts = 600;
const most_bytes = 16 << 20;
const most_blueprints = 500;

/// The file. Part ids are 1 to parts.len; poses are about the middle of the bottom, facing -Z.
const File = struct {
    version: u32,
    name: []const u8,
    parts: []model.Part,
    welds: []model.Weld = &.{},
    beads: []model.Bead = &.{},
    fasteners: []model.Fastener = &.{},
    joints: []model.Joint = &.{},
    coats: []CoatFile = &.{},
    decals: []paint.Decal = &.{},
};

/// A canvas with its texels packed, see paint.zig.
const CoatFile = struct { part: u32, face: u8, w: u8, h: u8, texels: []const u8 };

pub const Blueprint = struct {
    /// Names the file and stays the same while others are deleted.
    number: u32,
    name: []const u8,
    parts: []const model.Part,
    welds: []const model.Weld,
    beads: []const model.Bead = &.{},
    fasteners: []const model.Fastener = &.{},
    joints: []const model.Joint,
    /// Paint and decals, by the part ids of the file.
    layers: paint.Layers = .{},
    /// The largest parts first.
    preview: []const model.Part,
    price: f32,
    mass: f32,
    /// Width, height and depth.
    extent: v.Vec3,
    /// Holds building parts, which stay where they are stamped.
    fixed: bool,

    fn deinit(b: Blueprint, gpa: std.mem.Allocator) void {
        gpa.free(b.name);
        gpa.free(b.parts);
        gpa.free(b.welds);
        gpa.free(b.beads);
        gpa.free(b.fasteners);
        gpa.free(b.joints);
        gpa.free(b.preview);
        var layers = b.layers;
        layers.deinit(gpa);
    }

    /// Copies the data and works out its figures.
    fn init(gpa: std.mem.Allocator, number: u32, file: File) !Blueprint {
        const name = try gpa.dupe(u8, file.name);
        errdefer gpa.free(name);
        const parts = try gpa.dupe(model.Part, file.parts);
        errdefer gpa.free(parts);
        const welds = try gpa.dupe(model.Weld, file.welds);
        errdefer gpa.free(welds);
        const beads = try gpa.dupe(model.Bead, file.beads);
        errdefer gpa.free(beads);
        const fasteners = try gpa.dupe(model.Fastener, file.fasteners);
        errdefer gpa.free(fasteners);
        const joints = try gpa.dupe(model.Joint, file.joints);
        errdefer gpa.free(joints);
        const sorted = try gpa.dupe(model.Part, parts);
        defer gpa.free(sorted);
        std.mem.sort(model.Part, sorted, {}, larger);
        const preview = try gpa.dupe(model.Part, sorted[0..@min(sorted.len, preview_parts)]);
        errdefer gpa.free(preview);
        var layers = try readLayers(gpa, file);
        errdefer layers.deinit(gpa);

        var out: Blueprint = .{ .number = number, .name = name, .parts = parts, .welds = welds, .beads = beads, .fasteners = fasteners, .joints = joints, .preview = preview, .layers = layers, .price = 0, .mass = 0, .extent = undefined, .fixed = false };
        for (parts) |p| {
            out.price += p.price();
            out.mass += p.mass();
            out.fixed = out.fixed or (p.pinned and catalog.info(p.kind).anchored);
        }
        for (joints) |j| out.price += model.jointInfo(j.kind).price;
        const low, const high = bounds(parts);
        out.extent = v.sub(high, low);
        return out;
    }

    fn larger(_: void, a: model.Part, b: model.Part) bool {
        return a.size[0] * a.size[1] * a.size[2] > b.size[0] * b.size[1] * b.size[2];
    }
};

fn readLayers(gpa: std.mem.Allocator, file: File) !paint.Layers {
    var out: paint.Layers = .{};
    errdefer out.deinit(gpa);
    for (file.decals) |d| {
        if (d.part == 0 or d.part > file.parts.len or !d.valid()) return error.BadBlueprint;
        out.stick(gpa, d) catch |err| return if (err == error.NoRoom) error.BadBlueprint else err;
    }
    for (file.coats) |c| {
        if (c.part == 0 or c.part > file.parts.len or !paint.validCoat(c.face, c.w, c.h)) return error.BadBlueprint;
        const made = out.coat(gpa, c.part, c.face, c.w, c.h) catch |err| return if (err == error.NoRoom) error.BadBlueprint else err;
        if (made.w != c.w or made.h != c.h) return error.BadBlueprint;
        paint.unpack(c.texels, made.texels) catch return error.BadBlueprint;
    }
    return out;
}

fn bounds(parts: []const model.Part) [2]v.Vec3 {
    var low: v.Vec3 = @splat(std.math.inf(f32));
    var high: v.Vec3 = @splat(-std.math.inf(f32));
    for (parts) |p| {
        const e = v.extents(p.rotation, p.half());
        for (0..3) |i| {
            low[i] = @min(low[i], p.position[i] - e[i]);
            high[i] = @max(high[i], p.position[i] + e[i]);
        }
    }
    return .{ low, high };
}

pub const Library = struct {
    /// Newest first.
    items: std.ArrayList(Blueprint) = .empty,
    /// The highest number seen, also of files that could not be read, so that none is overwritten.
    last: u32 = 0,

    pub fn deinit(l: *Library, gpa: std.mem.Allocator) void {
        for (l.items.items) |b| b.deinit(gpa);
        l.items.deinit(gpa);
    }

    pub fn find(l: *const Library, number: u32) ?*const Blueprint {
        for (l.items.items) |*b| if (b.number == number) return b;
        return null;
    }

    /// Reads the blueprints next to the save files; a damaged or newer file is left alone.
    pub fn load(l: *Library, gpa: std.mem.Allocator, io: std.Io, save_dir: []const u8) !void {
        var buffer: [1024]u8 = undefined;
        const path = try std.fmt.bufPrint(&buffer, "{s}/blueprints", .{save_dir});
        var dir = std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch return;
        defer dir.close(io);
        var files = dir.iterate();
        while (try files.next(io)) |entry| {
            if (!std.mem.endsWith(u8, entry.name, ".json")) continue;
            const number = std.fmt.parseInt(u32, entry.name[0 .. entry.name.len - ".json".len], 10) catch continue;
            l.last = @max(l.last, number);
            if (l.items.items.len == most_blueprints) continue;
            const bytes = dir.readFileAlloc(io, entry.name, gpa, .limited(most_bytes)) catch continue;
            defer gpa.free(bytes);
            const made = read(gpa, number, bytes) catch |err| {
                if (err == error.OutOfMemory) return err;
                continue;
            };
            errdefer made.deinit(gpa);
            try l.items.append(gpa, made);
        }
        std.mem.sort(Blueprint, l.items.items, {}, newer);
    }

    fn newer(_: void, a: Blueprint, b: Blueprint) bool {
        return a.number > b.number;
    }

    /// Forgets the blueprint and its file.
    pub fn remove(l: *Library, gpa: std.mem.Allocator, io: std.Io, save_dir: ?[]const u8, number: u32) !void {
        const at = for (l.items.items, 0..) |b, i| {
            if (b.number == number) break i;
        } else return;
        if (save_dir) |dir| {
            var buffer: [1024]u8 = undefined;
            const path = try std.fmt.bufPrint(&buffer, "{s}/blueprints/{d}.json", .{ dir, number });
            std.Io.Dir.cwd().deleteFile(io, path) catch |err| if (err != error.FileNotFound) return err;
        }
        l.items.orderedRemove(at).deinit(gpa);
    }
};

fn read(gpa: std.mem.Allocator, number: u32, bytes: []const u8) !Blueprint {
    const parsed = try std.json.parseFromSlice(File, gpa, bytes, .{ .ignore_unknown_fields = true });
    defer parsed.deinit();
    try check(&parsed.value);
    return .init(gpa, number, parsed.value);
}

fn finite(value: anytype) bool {
    switch (@typeInfo(@TypeOf(value))) {
        .float => return std.math.isFinite(value),
        .array => for (value) |element| if (!finite(element)) return false,
        .@"struct" => |info| inline for (info.field_names) |name| if (!finite(@field(value, name))) return false,
        else => {},
    }
    return true;
}

/// Refuses what would upset the physics or index out of range.
fn check(file: *const File) !void {
    if (file.version == 0 or file.version > format) return error.BadBlueprint;
    const n = file.parts.len;
    if (n == 0 or n > model.max_parts or file.joints.len > model.max_parts or file.welds.len > 4 * model.max_parts) return error.BadBlueprint;
    if (file.name.len == 0 or file.name.len > 32) return error.BadBlueprint;
    for (file.name) |c| if (c < ' ' or c > '~') return error.BadBlueprint;
    for (file.parts, 1..) |*p, id| {
        if (p.id != id or !finite(p.*) or p.paint >= catalog.paints.len) return error.BadBlueprint;
        for (p.size) |s| if (s < 0.005 or s > 100) return error.BadBlueprint;
        if (!(p.module >= 0 and p.module <= 0.1) or p.starts < 1 or p.starts > 4 or p.angle < -45 or p.angle > 45) return error.BadBlueprint;
        if (p.plane_count > model.max_planes or p.hole_count > model.max_holes or p.bevel_count > model.max_bevels or !(p.share > 0 and p.share <= 1)) return error.BadBlueprint;
        for (p.drilled()) |h| if (h.axis > 2 or !(h.radius > 0)) return error.BadBlueprint;
        for (p.position) |x| if (@abs(x) > 1000) return error.BadBlueprint;
        var square: f32 = 0;
        for (p.rotation) |c| square += c * c;
        if (@abs(square - 1) > 0.01) return error.BadBlueprint;
        if (building.grouped(p.kind) and (p.state < 0 or p.state > @as(f32, @floatFromInt(n)) or p.state != @floor(p.state))) return error.BadBlueprint;
    }
    for (file.welds) |w| if (w.a == 0 or w.b == 0 or w.a > n or w.b > n or w.a == w.b) return error.BadBlueprint;
    if (file.beads.len > @import("welds.zig").max_beads) return error.BadBlueprint;
    for (file.beads) |w| {
        if (w.a == 0 or w.b == 0 or w.a > n or w.b > n or w.a == w.b) return error.BadBlueprint;
        for (w.from ++ w.to) |x| if (!(@abs(x) <= 100)) return error.BadBlueprint;
    }
    if (file.fasteners.len > @import("fasten.zig").max) return error.BadBlueprint;
    for (file.fasteners) |f| {
        if (f.a == 0 or f.b == 0 or f.a > n or f.b > n or f.a == f.b or !f.valid()) return error.BadBlueprint;
    }
    for (file.joints) |j| {
        if (!finite(j) or j.a > n or j.b == 0 or j.b > n or j.a == j.b) return error.BadBlueprint;
        if (j.control & 0x7f >= std.enums.values(@import("drive.zig").Channel).len or j.drive < -1 or j.drive > 1 or (j.wrap > 3 and j.wrap != @import("fasten.zig").pivot_mark)) return error.BadBlueprint;
    }
}

/// Marks everything welded, jointed, wired, piped or geared to the part, and the rest of its drawn pieces.
fn connected(g: *Game, start: u32, taken: []bool, queue: *std.ArrayList(u32)) !void {
    const gpa = g.gpa;
    const parts = g.doc.parts.items;
    const Take = struct {
        fn index(all: []bool, list: *std.ArrayList(u32), i: u32) void {
            if (all[i]) return;
            all[i] = true;
            list.appendAssumeCapacity(i);
        }
    };
    try queue.ensureTotalCapacity(gpa, parts.len);
    Take.index(taken, queue, g.doc.index(start).?);
    var at: usize = 0;
    while (at < queue.items.len) : (at += 1) {
        const p = parts[queue.items[at]];
        for (g.doc.welds.items) |w| {
            if (w.a == p.id) Take.index(taken, queue, g.doc.index(w.b) orelse continue);
            if (w.b == p.id) Take.index(taken, queue, g.doc.index(w.a) orelse continue);
        }
        for (g.doc.joints.items) |j| {
            if (j.a == 0) continue;
            if (j.a == p.id) Take.index(taken, queue, g.doc.index(j.b) orelse continue);
            if (j.b == p.id) Take.index(taken, queue, g.doc.index(j.a) orelse continue);
        }
        const body = g.sim.bodyOf(&g.doc, p.id);
        for (parts, 0..) |q, i| {
            if (building.sameUnit(p, q)) Take.index(taken, queue, @intCast(i));
        }
        // meshing gears and racks touch without a joint between them
        for (g.sim.couplings.items) |c| {
            if (!c.mesh or (c.a != body and c.b != body)) continue;
            const other = if (c.a == body) c.b else c.a;
            for (parts, 0..) |q, i| {
                if (g.sim.bodyOf(&g.doc, q.id) == other) Take.index(taken, queue, @intCast(i));
            }
        }
    }
}

/// What a blueprint is called before its number; at most ten letters.
fn baseName(parts: []const model.Part, joints: []const model.Joint) []const u8 {
    var walls = false;
    var roof = false;
    var built = false;
    var seat = false;
    var wheel = false;
    var engine = false;
    for (parts) |p| {
        if (p.pinned and catalog.info(p.kind).anchored) built = true;
        switch (p.kind) {
            .wall => walls = true,
            .roof, .gable, .hip => roof = true,
            .seat => seat = true,
            .wheel, .small_wheel => wheel = true,
            .engine => engine = true,
            else => {},
        }
    }
    var moves = engine;
    for (joints) |j| {
        const control: drive.Control = @bitCast(j.control);
        if (j.kind == .servo and control.channel == .gait) return "Walker";
        if (!model.jointInfo(j.kind).link) moves = true;
    }
    if (seat and wheel) return "Vehicle";
    if (built) return if (walls and roof) "House" else "Building";
    if (moves) return "Machine";
    if (parts.len == 1) {
        const name = catalog.info(parts[0].kind).name;
        return if (name.len <= 10) name else "Part";
    }
    return "Structure";
}

/// The base name with the number after the highest one in use.
fn autoName(l: *const Library, base: []const u8, buffer: []u8) []const u8 {
    var highest: u32 = 0;
    for (l.items.items) |b| {
        if (b.name.len <= base.len + 1 or !std.mem.startsWith(u8, b.name, base) or b.name[base.len] != ' ') continue;
        highest = @max(highest, std.fmt.parseInt(u32, b.name[base.len + 1 ..], 10) catch continue);
    }
    return std.fmt.bufPrint(buffer, "{s} {d}", .{ base, highest + 1 }) catch base;
}

/// Saves what is connected to the part as a new blueprint, seen the way the player faces now.
pub fn capture(g: *Game, start: u32) !void {
    const gpa = g.gpa;
    if (g.doc.index(start) == null) return;
    if (g.library.items.items.len >= most_blueprints) return g.say("Library is full", .{});

    const taken = try gpa.alloc(bool, g.doc.parts.items.len);
    defer gpa.free(taken);
    @memset(taken, false);
    var queue: std.ArrayList(u32) = .empty;
    defer queue.deinit(gpa);
    try connected(g, start, taken, &queue);

    const forward = v.rotate(g.head.rotation, .{ 0, 0, -1 });
    const heading = v.round(std.math.atan2(-forward[0], -forward[2]), std.math.pi / 2.0);
    const straight = v.conj(v.yaw(heading));

    var parts: std.ArrayList(model.Part) = .empty;
    defer parts.deinit(gpa);
    var ids: std.AutoHashMapUnmanaged(u32, u32) = .empty;
    defer ids.deinit(gpa);
    for (g.doc.parts.items, taken) |p, mine| {
        if (!mine) continue;
        var made = p;
        made.id = @intCast(parts.items.len + 1);
        made.version = 0;
        made.position = v.rotate(straight, p.position);
        made.rotation = v.unit(v.mul(straight, p.rotation));
        try ids.put(gpa, p.id, made.id);
        try parts.append(gpa, made);
    }
    const low, const high = bounds(parts.items);
    const origin: v.Vec3 = .{ (low[0] + high[0]) / 2, low[1], (low[2] + high[2]) / 2 };
    for (parts.items) |*p| p.position = v.sub(p.position, origin);

    // a drawn piece is numbered after one of its own parts
    var pieces: std.AutoHashMapUnmanaged(u32, u32) = .empty;
    defer pieces.deinit(gpa);
    for (parts.items) |*p| {
        if (!building.grouped(p.kind) or p.state == 0) continue;
        const number: u32 = @intFromFloat(p.state);
        const piece = try pieces.getOrPutValue(gpa, number, ids.get(number) orelse p.id);
        p.state = @floatFromInt(piece.value_ptr.*);
    }

    var welds: std.ArrayList(model.Weld) = .empty;
    defer welds.deinit(gpa);
    for (g.doc.welds.items) |w| {
        const a = ids.get(w.a) orelse continue;
        const b = ids.get(w.b) orelse continue;
        try welds.append(gpa, .{ .a = a, .b = b });
    }
    var beads: std.ArrayList(model.Bead) = .empty;
    defer beads.deinit(gpa);
    for (g.doc.beads.items) |bead| {
        const a = ids.get(bead.a) orelse continue;
        const b = ids.get(bead.b) orelse continue;
        try beads.append(gpa, .{ .a = a, .b = b, .from = bead.from, .to = bead.to });
    }
    var fasteners: std.ArrayList(model.Fastener) = .empty;
    defer fasteners.deinit(gpa);
    for (g.doc.fasteners.items) |fastener| {
        var out = fastener;
        out.a = ids.get(out.a) orelse continue;
        out.b = ids.get(out.b) orelse continue;
        try fasteners.append(gpa, out);
    }
    var joints: std.ArrayList(model.Joint) = .empty;
    defer joints.deinit(gpa);
    var strung = false;
    for (g.doc.joints.items) |j| {
        if (@import("axle.zig").derived(j)) continue;
        var made = j;
        made.b = ids.get(j.b) orelse continue;
        if (j.a != 0) {
            made.a = ids.get(j.a) orelse continue;
        } else {
            made.anchor_a = v.sub(v.rotate(straight, j.anchor_a), origin);
            made.axis = v.rotate(straight, j.axis);
        }
        made.id = @intCast(joints.items.len + 1);
        strung = strung or (j.kind == .belt and j.travel != 0);
        try joints.append(gpa, made);
    }

    var coats: std.ArrayList(CoatFile) = .empty;
    var decals: std.ArrayList(paint.Decal) = .empty;
    var texels: std.ArrayList([]u8) = .empty;
    defer {
        for (texels.items) |t| gpa.free(t);
        texels.deinit(gpa);
        coats.deinit(gpa);
        decals.deinit(gpa);
    }
    for (g.doc.parts.items) |p| {
        const id = ids.get(p.id) orelse continue;
        for (g.doc.layers.coatsOf(p.id)) |c| {
            var bytes: std.ArrayList(u8) = .empty;
            errdefer bytes.deinit(gpa);
            try paint.pack(gpa, c.texels, &bytes);
            try texels.ensureUnusedCapacity(gpa, 1);
            const owned = try bytes.toOwnedSlice(gpa);
            texels.appendAssumeCapacity(owned);
            try coats.append(gpa, .{ .part = id, .face = c.face, .w = c.w, .h = c.h, .texels = owned });
        }
        for (g.doc.layers.decalsOf(p.id)) |d| {
            var made = d;
            made.part = id;
            try decals.append(gpa, made);
        }
    }

    var buffer: [24]u8 = undefined;
    const name = autoName(&g.library, baseName(parts.items, joints.items), &buffer);
    const number = g.library.last + 1;
    // only what an older reader would get wrong needs the newer one
    var version: u32 = if (coats.items.len + decals.items.len > 0) 3 else 1;
    for (parts.items) |p| {
        const new = p.kind == .sheet or @backingInt(p.material) > @backingInt(catalog.Material.lead) or p.paint > 12;
        const needs: u32 = if (new) 3 else if (p.shaped()) 2 else 1;
        version = @max(version, needs);
        if (p.kind == .pulley) version = 4;
    }
    // an older reader would take each span of a belt for a belt of its own
    if (strung) version = 4;
    for (parts.items) |p| {
        if (p.kind == .rack or p.kind == .worm or p.module != 0 or p.gear != .spur or p.angle != 0) version = 5;
    }
    for (parts.items) |p| {
        if (p.bevel_count > 0) version = 6;
    }
    const file: File = .{ .version = version, .name = name, .parts = parts.items, .welds = welds.items, .beads = beads.items, .fasteners = fasteners.items, .joints = joints.items, .coats = coats.items, .decals = decals.items };
    const made = try Blueprint.init(gpa, number, file);
    errdefer made.deinit(gpa);
    try g.library.items.ensureUnusedCapacity(gpa, 1);
    g.library.last = number;
    g.library.items.insertAssumeCapacity(0, made);
    g.browser.captured(number);
    g.pulse(input.right, 0.8, 0.08);
    g.sound(.{ .kind = .beep, .position = g.hands[1].grip.position });
    write(g, number, file) catch |err| return g.say("{s}: not written, {t}", .{ name, err });
    g.say("Blueprint saved: {s}", .{name});
}

/// Writes the file whole or not at all. Without a save directory the blueprint lasts until the game ends.
fn write(g: *Game, number: u32, file: File) !void {
    const save_dir = g.save_dir orelse return;
    const bytes = try std.json.Stringify.valueAlloc(g.gpa, file, .{});
    defer g.gpa.free(bytes);
    var buffer: [1024]u8 = undefined;
    const dir_path = try std.fmt.bufPrint(&buffer, "{s}/blueprints", .{save_dir});
    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(g.io, dir_path);
    var dir = try cwd.openDir(g.io, dir_path, .{});
    defer dir.close(g.io);
    var names: [2][32]u8 = undefined;
    const part = try std.fmt.bufPrint(&names[0], "{d}.tmp", .{number});
    try dir.writeFile(g.io, .{ .sub_path = part, .data = bytes });
    try dir.rename(part, dir, try std.fmt.bufPrint(&names[1], "{d}.json", .{number}), g.io);
}

/// Adds a new copy of the blueprint, its bottom middle at `at`. The caller remembers the world first.
pub fn stamp(g: *Game, b: *const Blueprint, at: v.Vec3, turn: f32) !void {
    const gpa = g.gpa;
    if (g.doc.parts.items.len + b.parts.len > model.max_parts or g.doc.joints.items.len + b.joints.len > model.max_parts) return error.TooManyParts;
    const ids = try gpa.alloc(u32, b.parts.len);
    defer gpa.free(ids);
    const frame: v.Pose = .{ .position = at, .rotation = v.yaw(turn) };
    const first = g.doc.parts.items.len;
    for (b.parts, ids) |p, *id| {
        var made = p;
        made.setPose(v.compose(frame, p.pose()));
        // a new one comes filled up
        made.fuel = catalog.fuelCapacity(p.kind, p.size);
        id.* = try g.doc.addPart(gpa, made);
    }
    for (g.doc.parts.items[first..]) |*p| {
        if (building.grouped(p.kind) and p.state != 0) p.state = @floatFromInt(ids[@as(u32, @intFromFloat(p.state)) - 1]);
    }
    for (b.layers.coats.items) |c| {
        const made = g.doc.layers.coat(gpa, ids[c.part - 1], c.face, c.w, c.h) catch |err| return if (err == error.NoRoom) error.TooManyParts else err;
        @memcpy(made.texels, c.texels);
    }
    for (b.layers.decals.items) |d| {
        var made = d;
        made.part = ids[d.part - 1];
        g.doc.layers.stick(gpa, made) catch |err| return if (err == error.NoRoom) error.TooManyParts else err;
    }
    for (b.welds) |w| try g.doc.weld(gpa, ids[w.a - 1], ids[w.b - 1]);
    if (g.doc.beads.items.len + b.beads.len > @import("welds.zig").max_beads) return error.TooManyParts;
    for (b.beads) |bead| try g.doc.beads.append(gpa, .{ .a = ids[bead.a - 1], .b = ids[bead.b - 1], .from = bead.from, .to = bead.to });
    for (b.fasteners) |fastener| {
        var made = fastener;
        made.a = ids[made.a - 1];
        made.b = ids[made.b - 1];
        try g.doc.fasteners.append(gpa, made);
    }
    // each stamp gets belt numbers of its own, taken from ids, which are never used twice
    var belts: std.AutoHashMapUnmanaged(u32, u32) = .empty;
    defer belts.deinit(gpa);
    for (b.joints) |j| {
        var made = j;
        made.b = ids[j.b - 1];
        if (j.a != 0) {
            made.a = ids[j.a - 1];
        } else {
            made.anchor_a = v.apply(frame, j.anchor_a);
            made.axis = v.rotate(frame.rotation, j.axis);
        }
        if (j.kind == .belt and j.travel != 0) {
            const number = try belts.getOrPutValue(gpa, @bitCast(j.travel), g.doc.next_id);
            made.travel = @floatFromInt(number.value_ptr.*);
        }
        _ = try g.doc.addJoint(gpa, made);
    }
    try g.sync();
}
