//! Sprayed paint and decals: texel canvases and stickers on the six faces of a part's size box.
const std = @import("std");
const v = @import("vec.zig");
const catalog = @import("catalog.zig");
const model = @import("model.zig");
const Part = model.Part;

/// Texels in the whole world, which bounds saves, undo and the GPU buffer.
pub const max_texels = 1 << 20;
pub const max_decals = 1024;
pub const decals_per_part = 16;
const texel_size = 0.015;
const max_side = 128;
/// How far a surface may be from a face and still take its paint over.
const skin = 0.004;

/// A canvas over one face; each texel is colour << 4 | coverage.
pub const Coat = struct { part: u32, face: u8, w: u8, h: u8, texels: []u8 };

/// A sticker on one face, placed in metres from its middle.
pub const Decal = extern struct {
    part: u32 = 0,
    /// A value below `shapes.len`, or the ASCII code of a digit or capital.
    shape: u8,
    face: u8,
    color: u8,
    pad: u8 = 0,
    u: f32,
    v: f32,
    angle: f32 = 0,
    /// Half the side of its square.
    size: f32,

    pub fn valid(d: Decal) bool {
        for ([_]f32{ d.u, d.v, d.angle, d.size }) |x| if (!std.math.isFinite(x) or @abs(x) > 1000) return false;
        return validShape(d.shape) and d.face < 6 and d.color < catalog.paints.len and d.size > 0 and d.size <= 2;
    }
};

/// The drawn decals, in the order the shader numbers them.
pub const shapes = [_][]const u8{ "Stripes", "Arrow", "Star", "Flames", "Hazard", "Gear", "Bolt" };

pub fn validShape(shape: u8) bool {
    return shape < shapes.len or std.ascii.isDigit(shape) or std.ascii.isUpper(shape);
}

/// The frame of a face: its outward normal and the way right and up on it, seen from outside.
pub const Basis = struct { normal: v.Vec3, right: v.Vec3, up: v.Vec3 };

pub fn basis(face: u8) Basis {
    const k = face / 2;
    const sign: f32 = if (face % 2 == 0) 1 else -1;
    var normal: v.Vec3 = .{ 0, 0, 0 };
    normal[k] = sign;
    const up: v.Vec3 = if (k == 1) .{ 0, 0, -sign } else .{ 0, 1, 0 };
    return .{ .normal = normal, .right = v.cross(up, normal), .up = up };
}

/// The face a surface with this normal, in the part's frame, is painted on.
pub fn faceOf(normal: v.Vec3) u8 {
    var k: usize = 0;
    for (1..3) |i| {
        if (@abs(normal[i]) > @abs(normal[k])) k = i;
    }
    return @intCast(2 * k + @intFromBool(normal[k] < 0));
}

fn extentAlong(half: v.Vec3, axis: v.Vec3) f32 {
    return @abs(v.dot(half, axis));
}

/// Where a point of the part's frame lies on the face, from its middle.
pub fn onFace(face: u8, point: v.Vec3) [2]f32 {
    const b = basis(face);
    return .{ v.dot(point, b.right), v.dot(point, b.up) };
}

/// The point of the part's frame at `at` on the face of its box.
pub fn facePoint(half: v.Vec3, face: u8, at: [2]f32) v.Vec3 {
    const b = basis(face);
    return v.add(v.scale(b.normal, half[face / 2]), v.add(v.scale(b.right, at[0]), v.scale(b.up, at[1])));
}

fn side(half: f32) u8 {
    return @intFromFloat(std.math.clamp(@ceil(2 * half / texel_size), 4, max_side));
}

/// The middle of a texel, from the middle of its face.
fn texelAt(half: v.Vec3, face: u8, w: u8, h: u8, i: usize, j: usize) [2]f32 {
    const b = basis(face);
    const x = (@as(f32, @floatFromInt(i)) + 0.5) / @as(f32, @floatFromInt(w)) * 2 - 1;
    const y = (@as(f32, @floatFromInt(j)) + 0.5) / @as(f32, @floatFromInt(h)) * 2 - 1;
    return .{ x * extentAlong(half, b.right), y * extentAlong(half, b.up) };
}

fn byPart(comptime T: type) fn (u32, T) std.math.Order {
    return struct {
        fn order(part: u32, item: T) std.math.Order {
            return std.math.order(part, item.part);
        }
    }.order;
}

/// Both lists are kept in part order; decals of one part in the order they were stuck on.
pub const Layers = struct {
    coats: std.ArrayList(Coat) = .empty,
    decals: std.ArrayList(Decal) = .empty,
    texels: usize = 0,

    pub fn deinit(l: *Layers, gpa: std.mem.Allocator) void {
        l.clear(gpa);
        l.coats.deinit(gpa);
        l.decals.deinit(gpa);
    }

    pub fn clear(l: *Layers, gpa: std.mem.Allocator) void {
        for (l.coats.items) |c| gpa.free(c.texels);
        l.coats.clearRetainingCapacity();
        l.decals.clearRetainingCapacity();
        l.texels = 0;
    }

    pub fn coatsOf(l: *const Layers, part: u32) []Coat {
        const first, const end = std.sort.equalRange(Coat, l.coats.items, part, byPart(Coat));
        return l.coats.items[first..end];
    }

    pub fn decalsOf(l: *const Layers, part: u32) []Decal {
        const first, const end = std.sort.equalRange(Decal, l.decals.items, part, byPart(Decal));
        return l.decals.items[first..end];
    }

    pub fn painted(l: *const Layers, part: u32) bool {
        return l.coatsOf(part).len > 0 or l.decalsOf(part).len > 0;
    }

    /// The canvas of a face, made bare if there is none.
    pub fn coat(l: *Layers, gpa: std.mem.Allocator, part: u32, face: u8, w: u8, h: u8) !*Coat {
        for (l.coatsOf(part)) |*c| if (c.face == face) return c;
        const size = @as(usize, w) * h;
        if (l.texels + size > max_texels) return error.NoRoom;
        const texels = try gpa.alloc(u8, size);
        errdefer gpa.free(texels);
        @memset(texels, 0);
        const at = std.sort.upperBound(Coat, l.coats.items, part, byPart(Coat));
        try l.coats.insert(gpa, at, .{ .part = part, .face = face, .w = w, .h = h, .texels = texels });
        l.texels += size;
        return &l.coats.items[at];
    }

    pub fn stick(l: *Layers, gpa: std.mem.Allocator, decal: Decal) !void {
        if (l.decals.items.len >= max_decals or l.decalsOf(decal.part).len >= decals_per_part) return error.NoRoom;
        const at = std.sort.upperBound(Decal, l.decals.items, decal.part, byPart(Decal));
        try l.decals.insert(gpa, at, decal);
    }

    /// Takes off the newest decal under a point of the part's frame.
    pub fn peel(l: *Layers, part: u32, face: u8, point: v.Vec3) bool {
        const list = l.decalsOf(part);
        const at = onFace(face, point);
        var i = list.len;
        while (i > 0) {
            i -= 1;
            const d = list[i];
            if (d.face != face or @abs(at[0] - d.u) > d.size or @abs(at[1] - d.v) > d.size) continue;
            const index = (@intFromPtr(&list[i]) - @intFromPtr(l.decals.items.ptr)) / @sizeOf(Decal);
            _ = l.decals.orderedRemove(index);
            return true;
        }
        return false;
    }

    /// Strips the sprayed paint off a part; its decals stay.
    pub fn strip(l: *Layers, gpa: std.mem.Allocator, part: u32) void {
        const first, const end = std.sort.equalRange(Coat, l.coats.items, part, byPart(Coat));
        for (l.coats.items[first..end]) |c| {
            l.texels -= c.texels.len;
            gpa.free(c.texels);
        }
        l.coats.replaceRangeAssumeCapacity(first, end - first, &.{});
    }

    pub fn forget(l: *Layers, gpa: std.mem.Allocator, part: u32) void {
        l.strip(gpa, part);
        const first, const end = std.sort.equalRange(Decal, l.decals.items, part, byPart(Decal));
        l.decals.replaceRangeAssumeCapacity(first, end - first, &.{});
    }

    /// Gives a copy of a part the same paint and decals. What does not fit is left off.
    pub fn copy(l: *Layers, gpa: std.mem.Allocator, from: u32, to: u32) !void {
        var n: usize = 0;
        while (n < l.coatsOf(from).len) : (n += 1) {
            const c = l.coatsOf(from)[n];
            const made = l.coat(gpa, to, c.face, c.w, c.h) catch |err| if (err == error.NoRoom) return else return err;
            // the list may have moved; the texels have not
            @memcpy(made.texels, c.texels);
        }
        n = 0;
        while (n < l.decalsOf(from).len) : (n += 1) {
            var d = l.decalsOf(from)[n];
            d.part = to;
            l.stick(gpa, d) catch |err| if (err == error.NoRoom) return else return err;
        }
    }
};

/// The paint of parts that are about to be replaced by others, see `lift` and `lay`.
pub const Lifted = struct {
    parts: std.ArrayList(Part) = .empty,
    layers: Layers = .{},

    pub fn deinit(x: *Lifted, gpa: std.mem.Allocator) void {
        x.parts.deinit(gpa);
        x.layers.deinit(gpa);
    }
};

/// Moves the paint of a part out of the world, before the part goes or changes its shape.
pub fn lift(gpa: std.mem.Allocator, layers: *Layers, part: Part, out: *Lifted) !void {
    try out.parts.append(gpa, part);
    for (layers.coatsOf(part.id)) |c| {
        const made = try out.layers.coat(gpa, part.id, c.face, c.w, c.h);
        @memcpy(made.texels, c.texels);
    }
    for (layers.decalsOf(part.id)) |d| try out.layers.stick(gpa, d);
    layers.forget(gpa, part.id);
}

/// Puts lifted paint onto new parts, each taking what lay where its surface now is.
pub fn lay(gpa: std.mem.Allocator, layers: *Layers, from: *const Lifted, parts: []const Part) !void {
    if (from.layers.coats.items.len == 0 and from.layers.decals.items.len == 0) return;
    for (parts) |p| {
        for (from.parts.items) |old| try layCoats(gpa, layers, &from.layers, old, p);
        for (from.parts.items) |old| for (from.layers.decalsOf(old.id)) |d| try layDecal(gpa, layers, old, d, p);
    }
}

/// Whether the face of `old` that looks the same way as `face` of `p` lies on the same plane.
fn facing(old: Part, p: Part, face: u8) ?u8 {
    const turned = v.rotate(v.conj(old.rotation), v.rotate(p.rotation, basis(face).normal));
    const match = faceOf(turned);
    if (v.dot(basis(match).normal, turned) < 0.99) return null;
    const point = v.unapply(old.pose(), v.apply(p.pose(), facePoint(p.half(), face, .{ 0, 0 })));
    if (@abs(v.dot(point, basis(match).normal) - old.half()[match / 2]) > skin) return null;
    return match;
}

fn layCoats(gpa: std.mem.Allocator, layers: *Layers, from: *const Layers, old: Part, p: Part) !void {
    for (0..6) |f| {
        const face: u8 = @intCast(f);
        const match = facing(old, p, face) orelse continue;
        const source = for (from.coatsOf(old.id)) |c| {
            if (c.face == match) break c;
        } else continue;
        const b = basis(face);
        const w = side(extentAlong(p.half(), b.right));
        const h = side(extentAlong(p.half(), b.up));
        var made: ?*Coat = null;
        for (0..h) |j| for (0..w) |i| {
            const point = v.unapply(old.pose(), v.apply(p.pose(), facePoint(p.half(), face, texelAt(p.half(), face, w, h, i, j))));
            const at = onFace(match, point);
            const m = basis(match);
            const x = at[0] / extentAlong(old.half(), m.right) / 2 + 0.5;
            const y = at[1] / extentAlong(old.half(), m.up) / 2 + 0.5;
            if (x < -0.001 or x > 1.001 or y < -0.001 or y > 1.001) continue;
            const sx: usize = @intFromFloat(std.math.clamp(x * @as(f32, @floatFromInt(source.w)), 0, @as(f32, @floatFromInt(source.w - 1))));
            const sy: usize = @intFromFloat(std.math.clamp(y * @as(f32, @floatFromInt(source.h)), 0, @as(f32, @floatFromInt(source.h - 1))));
            const texel = source.texels[sy * source.w + sx];
            if (texel & 15 == 0) continue;
            if (made == null) made = layers.coat(gpa, p.id, face, w, h) catch |err| if (err == error.NoRoom) return else return err;
            made.?.texels[j * made.?.w + i] = texel;
        };
    }
}

fn layDecal(gpa: std.mem.Allocator, layers: *Layers, old: Part, d: Decal, p: Part) !void {
    const point = v.apply(old.pose(), facePoint(old.half(), d.face, .{ d.u, d.v }));
    const b = basis(d.face);
    const up = v.rotate(old.rotation, v.sub(v.scale(b.up, @cos(d.angle)), v.scale(b.right, @sin(d.angle))));
    for (0..6) |f| {
        const face: u8 = @intCast(f);
        if (facing(old, p, face) != d.face) continue;
        const at = onFace(face, v.unapply(p.pose(), point));
        const n = basis(face);
        if (@abs(at[0]) >= extentAlong(p.half(), n.right) + d.size or @abs(at[1]) >= extentAlong(p.half(), n.up) + d.size) continue;
        const local = v.rotate(v.conj(p.rotation), up);
        var made = d;
        made.part = p.id;
        made.face = face;
        made.u = at[0];
        made.v = at[1];
        made.angle = std.math.atan2(-v.dot(local, n.right), v.dot(local, n.up));
        // halves of one decal come together again when an opening is closed
        for (layers.decalsOf(p.id)) |other| {
            if (other.face == face and other.shape == made.shape and other.color == made.color and
                @abs(other.u - made.u) < 0.01 and @abs(other.v - made.v) < 0.01 and @abs(other.size - made.size) < 0.001) return;
        }
        layers.stick(gpa, made) catch |err| if (err != error.NoRoom) return err;
    }
}

/// Sprays a round dab about a point of the part's frame onto every face turned to the nozzle.
/// `way` is the way the paint flies; colour 0 takes paint off. Returns whether a texel changed.
pub fn spray(gpa: std.mem.Allocator, layers: *Layers, p: Part, point: v.Vec3, normal: v.Vec3, way: v.Vec3, radius: f32, color: u8, amount: f32) !bool {
    const half = p.half();
    const hit = faceOf(normal);
    var changed = false;
    for (0..6) |f| {
        const face: u8 = @intCast(f);
        const b = basis(face);
        if (face != hit and -v.dot(b.normal, way) < 0.1) continue;
        // on the face that was hit, only the way across counts
        var from = point;
        if (face == hit) from[face / 2] = b.normal[face / 2] * half[face / 2];
        const hu = extentAlong(half, b.right);
        const hv = extentAlong(half, b.up);
        const at = onFace(face, from);
        const gap = v.distance(from, facePoint(half, face, .{ std.math.clamp(at[0], -hu, hu), std.math.clamp(at[1], -hv, hv) }));
        if (gap >= radius) continue;
        const w = side(hu);
        const h = side(hv);
        var coat: ?*Coat = null;
        for (layers.coatsOf(p.id)) |*c| if (c.face == face) {
            coat = c;
        };
        if (coat == null and color == 0) continue;
        // a canvas made before a resize keeps its own size
        const across = if (coat) |c| c.w else w;
        const down = if (coat) |c| c.h else h;
        const fw: f32 = @floatFromInt(across);
        const fh: f32 = @floatFromInt(down);
        const lo_i: usize = @intFromFloat(std.math.clamp(@floor(((at[0] - radius) / (2 * hu) + 0.5) * fw), 0, fw));
        const hi_i: usize = @intFromFloat(std.math.clamp(@ceil(((at[0] + radius) / (2 * hu) + 0.5) * fw), 0, fw));
        const lo_j: usize = @intFromFloat(std.math.clamp(@floor(((at[1] - radius) / (2 * hv) + 0.5) * fh), 0, fh));
        const hi_j: usize = @intFromFloat(std.math.clamp(@ceil(((at[1] + radius) / (2 * hv) + 0.5) * fh), 0, fh));
        for (lo_j..hi_j) |j| for (lo_i..hi_i) |i| {
            const t = v.distance(from, facePoint(half, face, texelAt(half, face, across, down, i, j))) / radius;
            if (t >= 1) continue;
            const add: u8 = @intFromFloat(@round(amount * std.math.clamp((1 - t) / 0.45, 0, 1)));
            if (add == 0) continue;
            if (coat == null) coat = try layers.coat(gpa, p.id, face, across, down);
            const texel = &coat.?.texels[j * across + i];
            const old = texel.*;
            const cover = old & 15;
            if (color == 0) {
                texel.* = if (cover <= add) 0 else old - add;
            } else {
                // the fringe of a dab does not change the colour under it
                const same = old >> 4 == color;
                const takes = same or cover == 0 or add >= 2;
                texel.* = (if (takes) color << 4 else old & 0xf0) | @min(cover + add, 15);
            }
            changed = changed or texel.* != old;
        };
    }
    return changed;
}

/// Pairs of count and value.
pub fn pack(gpa: std.mem.Allocator, texels: []const u8, out: *std.ArrayList(u8)) !void {
    var i: usize = 0;
    while (i < texels.len) {
        var n: usize = 1;
        while (i + n < texels.len and n < 255 and texels[i + n] == texels[i]) n += 1;
        try out.appendSlice(gpa, &.{ @intCast(n), texels[i] });
        i += n;
    }
}

/// Fills `texels` exactly from packed bytes, or fails.
pub fn unpack(packed_texels: []const u8, texels: []u8) !void {
    if (packed_texels.len % 2 != 0) return error.BadPaint;
    var at: usize = 0;
    var i: usize = 0;
    while (i < packed_texels.len) : (i += 2) {
        const n = packed_texels[i];
        if (n == 0 or at + n > texels.len) return error.BadPaint;
        @memset(texels[at..][0..n], packed_texels[i + 1]);
        at += n;
    }
    if (at != texels.len) return error.BadPaint;
}

pub fn validCoat(face: u8, w: u8, h: u8) bool {
    return face < 6 and w > 0 and h > 0 and w <= max_side and h <= max_side;
}

/// Words the renderer holds; the colours come first, then a block for each painted part.
pub const max_words = 1 << 19;
const palette_words = 16 * 4;
const header_words = 28;
const decal_words = 6;
comptime {
    std.debug.assert(catalog.paints.len <= 16);
}

/// The paint buffer of a frame.
pub const Words = struct {
    list: std.ArrayList(u32) = .empty,

    pub fn init(w: *Words, gpa: std.mem.Allocator) !void {
        try w.list.ensureTotalCapacity(gpa, max_words);
    }
    pub fn deinit(w: *Words, gpa: std.mem.Allocator) void {
        w.list.deinit(gpa);
    }

    pub fn begin(w: *Words) void {
        w.list.clearRetainingCapacity();
        for (0..16) |i| {
            const paint = if (i < catalog.paints.len) catalog.paints[i] else catalog.paints[0];
            for ([4]f32{ paint.color[0], paint.color[1], paint.color[2], paint.roughness }) |x| w.list.appendAssumeCapacity(@bitCast(x));
        }
    }

    /// Whether any part was given a block.
    pub fn used(w: *const Words) bool {
        return w.list.items.len > palette_words;
    }

    /// The block of a part drawn at `pose` and `scale`, and where it starts; 0 is no paint.
    pub fn add(w: *Words, layers: *const Layers, p: Part, pose: v.Pose, scale: f32, extra: ?Decal) u32 {
        const coats = layers.coatsOf(p.id);
        const decals = layers.decalsOf(p.id);
        const stuck = decals.len + @intFromBool(extra != null);
        if (coats.len == 0 and stuck == 0) return 0;
        var size: usize = header_words + stuck * decal_words;
        for (coats) |c| size += (c.texels.len + 3) / 4;
        const start = w.list.items.len;
        if (start + size > max_words) return 0;
        const out = w.list.addManyAsSliceAssumeCapacity(size);
        @memset(out, 0);
        // rows that take a point of the drawn world into the part's frame, in metres
        for (0..3) |i| {
            var axis: v.Vec3 = .{ 0, 0, 0 };
            axis[i] = 1;
            const row = v.scale(v.rotate(pose.rotation, axis), 1 / scale);
            for (0..3) |k| out[i * 4 + k] = @bitCast(row[k]);
            out[i * 4 + 3] = @bitCast(-v.dot(row, pose.position));
        }
        for (p.half(), out[12..15]) |x, *word| word.* = @bitCast(x);
        out[15] = @intCast(stuck);
        var at: usize = header_words;
        for (0..stuck) |i| {
            const d = if (i < decals.len) decals[i] else extra.?;
            const flags: u32 = @intFromBool(i >= decals.len);
            out[at] = @as(u32, d.shape) | @as(u32, d.face) << 8 | @as(u32, d.color) << 16 | flags << 24;
            for ([4]f32{ d.u, d.v, d.angle, d.size }, 1..) |x, k| out[at + k] = @bitCast(x);
            at += decal_words;
        }
        for (coats) |c| {
            out[16 + @as(usize, c.face)] = @intCast(start + at);
            out[22 + @as(usize, c.face)] = @as(u32, c.w) | @as(u32, c.h) << 16;
            // four texels to a word, the first in its low byte
            @memcpy(std.mem.sliceAsBytes(out[at..])[0..c.texels.len], c.texels);
            at += (c.texels.len + 3) / 4;
        }
        return @intCast(start);
    }
};
