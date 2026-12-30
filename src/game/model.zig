//! The construction: parts, welds and joints. Plain data, saved byte for byte.
const std = @import("std");
const marks_mod = @import("marks.zig");
const v = @import("vec.zig");
const catalog = @import("catalog.zig");
const paint = @import("paint.zig");
const belt = @import("belt.zig");
const welds_mod = @import("welds.zig");
pub const Bead = welds_mod.Bead;
const fasten = @import("fasten.zig");
pub const Fastener = fasten.Fastener;

pub const max_planes = 8;
pub const max_holes = 8;
pub const max_bevels = 16;

/// A round hole right through a part along one of its axes; `center` is 0 along that axis.
pub const Hole = extern struct { center: v.Vec3 = .{ 0, 0, 0 }, radius: f32 = 0, axis: u32 = 0 };

pub const Gear = enum(u8) { spur, bevel, ring };

pub const Part = extern struct {
    id: u32 = 0,
    kind: catalog.Kind,
    material: catalog.Material,
    paint: u8 = 0,
    /// Fixes the whole assembly to the world.
    pinned: bool = false,
    size: v.Vec3,
    position: v.Vec3 = .{ 0, 0, 0 },
    rotation: v.Quat = v.identity,
    /// Bumped when an edit changes the shape or place within the assembly.
    version: u32 = 0,
    /// Litres in an engine or tank, watt-hours in a battery.
    fuel: f32 = 0,
    /// 1 for a switch that is on, a button that was pressed an odd number of times, or an open valve.
    state: f32 = 0,
    /// Share of the size box that is material: below 1 once cut at a slant or drilled, see solid.zig.
    share: f32 = 1,
    plane_count: u32 = 0,
    hole_count: u32 = 0,
    /// Slanted faces in the part's frame: material is where dot(xyz, point) <= w.
    planes: [max_planes][4]f32 = @splat(@splat(0)),
    holes: [max_holes]Hole = @splat(.{}),
    /// Tooth module in metres of a gear, rack or worm, 0 for the standard one, see gear.zig.
    module: f32 = 0,
    gear: Gear = .spur,
    /// Helix angle in degrees, below 0 for the left hand.
    angle: i8 = 0,
    /// Threads of a worm.
    starts: u8 = 1,
    unused: u8 = 0,
    bevel_count: u32 = 0,
    /// Chamfered edges, planes like `planes`; kept apart so that they follow their faces on a resize.
    bevels: [max_bevels][4]f32 = @splat(@splat(0)),

    pub fn chamfers(p: *const Part) []const [4]f32 {
        return p.bevels[0..p.bevel_count];
    }
    /// Whether planes take something off the box.
    pub fn clipped(p: Part) bool {
        return p.plane_count > 0 or p.bevel_count > 0;
    }
    pub fn cuts(p: *const Part) []const [4]f32 {
        return p.planes[0..p.plane_count];
    }
    pub fn drilled(p: *const Part) []const Hole {
        return p.holes[0..p.hole_count];
    }
    /// Whether it needs a mesh and a collision shape of its own.
    pub fn shaped(p: Part) bool {
        return p.clipped() or p.hole_count > 0;
    }
    pub fn mass(p: Part) f32 {
        return catalog.mass(p.kind, p.material, p.size) * p.share;
    }
    pub fn price(p: Part) f32 {
        const rating: f32 = if (p.kind == .engine) catalog.power(p.kind, p.size) else 1;
        return catalog.info(p.kind).works * rating + p.mass() * catalog.material(p.material).price;
    }
    pub fn pose(p: Part) v.Pose {
        return .{ .position = p.position, .rotation = p.rotation };
    }
    pub fn setPose(p: *Part, to: v.Pose) void {
        p.position = to.position;
        p.rotation = to.rotation;
    }
    pub fn half(p: Part) v.Vec3 {
        return v.scale(p.size, 0.5);
    }
    /// A panel of `catalog.sheets`, lying flat.
    pub fn sheet(index: usize, position: v.Vec3) Part {
        const s = catalog.sheets[index];
        var out = init(.sheet, position);
        out.size = s.size;
        out.material = s.material;
        return out;
    }
    pub fn init(kind: catalog.Kind, position: v.Vec3) Part {
        const info = catalog.info(kind);
        return .{ .kind = kind, .material = info.material, .pinned = info.anchored or kind == .trashcan, .size = info.size, .position = position, .rotation = info.rotation, .fuel = catalog.fuelCapacity(kind, info.size), .state = if (kind == .valve) 1 else 0 };
    }
};

pub const Weld = extern struct { a: u32, b: u32 };

/// Where a seat's outside camera was put, see rideview.zig.
pub const Camera = extern struct { seat: u32, offset: [3]f32 };

pub const JointKind = enum(u8) { hinge, motor, ball, slider, piston, fixed, spring, strut, link, rope, shaft, steer, servo, wire, hose, belt };

pub const JointInfo = struct {
    name: []const u8,
    /// Joints between two points; the others have one point and an axis.
    two_points: bool = false,
    /// Carries power or fluid and holds nothing together.
    link: bool = false,
    stiffness: f32 = 0,
    damping: f32 = 0,
    /// rad/s or m/s
    speed: f32 = 0,
    /// Nm or N
    force: f32 = 0,
    travel: f32 = 0,
    price: f32,
};

/// To add a joint, add a JointKind, its row here, and a case in sim.createJoint.
pub const joints = std.enums.directEnumArray(JointKind, JointInfo, 0, .{
    .hinge = .{ .name = "Bearing", .price = 8 },
    .motor = .{ .name = "Motor", .speed = 6, .force = 250, .price = 120 },
    .ball = .{ .name = "Ball joint", .price = 15 },
    .slider = .{ .name = "Slider", .travel = 0.6, .price = 25 },
    .piston = .{ .name = "Piston", .speed = 0.25, .force = 4000, .travel = 0.6, .price = 160 },
    .fixed = .{ .name = "Fixed", .price = 2 },
    .spring = .{ .name = "Spring", .two_points = true, .stiffness = 3000, .damping = 150, .price = 20 },
    .strut = .{ .name = "Strut", .two_points = true, .stiffness = 9000, .damping = 900, .travel = 0.3, .price = 60 },
    .link = .{ .name = "Rod link", .two_points = true, .price = 10 },
    .rope = .{ .name = "Rope", .two_points = true, .price = 5 },
    .shaft = .{ .name = "Shaft", .two_points = true, .price = 12 },
    .steer = .{ .name = "Steering", .speed = 2.5, .force = 600, .travel = 0.55, .price = 90 },
    .servo = .{ .name = "Servo", .speed = 0.8, .force = 1500, .travel = std.math.pi, .price = 140 },
    .wire = .{ .name = "Wire", .two_points = true, .link = true, .price = 4 },
    .hose = .{ .name = "Fluid pipe", .two_points = true, .link = true, .price = 6 },
    .belt = .{ .name = "Belt/chain", .two_points = true, .price = 18 },
});

/// Shafts and belts carry turning from one bearing, or an engine, to another.
pub fn transmits(k: JointKind) bool {
    return k == .shaft or k == .belt;
}

pub fn jointInfo(k: JointKind) *const JointInfo {
    return &joints[@backingInt(k)];
}

pub const Joint = extern struct {
    id: u32 = 0,
    kind: JointKind,
    /// Motor direction: -1, 0 or 1.
    drive: i8 = 0,
    /// Which seat input moves it, see drive.Control.
    control: u8 = 0,
    /// Belt: 1 if it rides the back of pulley a, 2 of pulley b.
    wrap: u8 = 0,
    /// Part ids; a may be 0, the world.
    a: u32,
    b: u32,
    /// In the frames of a and b.
    anchor_a: v.Vec3,
    anchor_b: v.Vec3,
    /// In the frame of a.
    axis: v.Vec3 = .{ 1, 0, 0 },
    /// Hinge angle or slider position, kept across rebuilds.
    offset: f32 = 0,
    speed: f32 = 0,
    force: f32 = 0,
    stiffness: f32 = 0,
    damping: f32 = 0,
    /// Spring, link and rope length.
    rest: f32 = 0,
    /// A belt keeps its number here, see belt.zig.
    travel: f32 = 0,
    /// Speed of a shaft's output per speed of its input.
    ratio: f32 = 1,
    /// The angle or position a servo or piston is told to hold.
    target: f32 = 0,
};

pub const max_parts = 4096;

pub const Doc = struct {
    marks: std.ArrayList(marks_mod.Mark) = .empty,
    parts: std.ArrayList(Part) = .empty,
    cameras: std.ArrayList(Camera) = .empty,
    welds: std.ArrayList(Weld) = .empty,
    beads: std.ArrayList(Bead) = .empty,
    fasteners: std.ArrayList(Fastener) = .empty,
    joints: std.ArrayList(Joint) = .empty,
    part_index: std.AutoHashMapUnmanaged(u32, u32) = .empty,
    joint_index: std.AutoHashMapUnmanaged(u32, u32) = .empty,
    next_id: u32 = 1,
    /// Sprayed paint and decals of the parts.
    layers: paint.Layers = .{},

    pub fn deinit(d: *Doc, gpa: std.mem.Allocator) void {
        d.marks.deinit(gpa);
        d.parts.deinit(gpa);
        d.cameras.deinit(gpa);
        d.welds.deinit(gpa);
        d.beads.deinit(gpa);
        d.fasteners.deinit(gpa);
        d.joints.deinit(gpa);
        d.part_index.deinit(gpa);
        d.joint_index.deinit(gpa);
        d.layers.deinit(gpa);
    }
    pub fn clear(d: *Doc, gpa: std.mem.Allocator) void {
        d.marks.clearRetainingCapacity();
        d.layers.clear(gpa);
        d.parts.clearRetainingCapacity();
        d.cameras.clearRetainingCapacity();
        d.welds.clearRetainingCapacity();
        d.beads.clearRetainingCapacity();
        d.fasteners.clearRetainingCapacity();
        d.joints.clearRetainingCapacity();
        d.part_index.clearRetainingCapacity();
        d.joint_index.clearRetainingCapacity();
        d.next_id = 1;
    }

    pub fn index(d: *const Doc, id: u32) ?u32 {
        return d.part_index.get(id);
    }
    pub fn part(d: *Doc, id: u32) ?*Part {
        return if (d.index(id)) |i| &d.parts.items[i] else null;
    }
    pub fn jointIndex(d: *const Doc, id: u32) ?u32 {
        return d.joint_index.get(id);
    }
    pub fn joint(d: *Doc, id: u32) ?*Joint {
        return if (d.jointIndex(id)) |i| &d.joints.items[i] else null;
    }

    pub fn addPart(d: *Doc, gpa: std.mem.Allocator, value: Part) !u32 {
        if (d.parts.items.len >= max_parts) return error.TooManyParts;
        var p = value;
        p.id = d.next_id;
        const idx: u32 = @intCast(d.parts.items.len);
        try d.part_index.ensureUnusedCapacity(gpa, 1);
        try d.parts.append(gpa, p);
        d.part_index.putAssumeCapacity(p.id, idx);
        d.next_id += 1;
        return p.id;
    }
    pub fn addJoint(d: *Doc, gpa: std.mem.Allocator, value: Joint) !u32 {
        if (d.joints.items.len >= max_parts) return error.TooManyParts;
        var j = value;
        j.id = d.next_id;
        const idx: u32 = @intCast(d.joints.items.len);
        try d.joint_index.ensureUnusedCapacity(gpa, 1);
        try d.joints.append(gpa, j);
        d.joint_index.putAssumeCapacity(j.id, idx);
        d.next_id += 1;
        return j.id;
    }
    pub fn welded(d: *const Doc, a: u32, b: u32) bool {
        for (d.welds.items) |w| if ((w.a == a and w.b == b) or (w.a == b and w.b == a)) return true;
        return false;
    }
    pub fn weld(d: *Doc, gpa: std.mem.Allocator, a: u32, b: u32) !void {
        if (a == b or d.welded(a, b)) return;
        try d.welds.append(gpa, .{ .a = a, .b = b });
    }
    pub fn removeWeld(d: *Doc, a: u32, b: u32) void {
        for (d.welds.items, 0..) |w, i| if ((w.a == a and w.b == b) or (w.a == b and w.b == a)) {
            _ = d.welds.swapRemove(i);
            break;
        };
        var k: usize = 0;
        while (k < d.beads.items.len) {
            if (welds_mod.between(d.beads.items[k], a, b)) _ = d.beads.orderedRemove(k) else k += 1;
        }
        var n: usize = 0;
        while (n < d.fasteners.items.len) {
            const f = d.fasteners.items[n];
            if ((f.a == a and f.b == b) or (f.a == b and f.b == a)) _ = d.fasteners.orderedRemove(n) else n += 1;
        }
    }
    /// Removes every weld of the part.
    pub fn unweld(d: *Doc, id: u32) void {
        var i: usize = 0;
        while (i < d.welds.items.len) {
            const w = d.welds.items[i];
            if (w.a == id or w.b == id) _ = d.welds.swapRemove(i) else i += 1;
        }
        var k: usize = 0;
        while (k < d.beads.items.len) {
            const b = d.beads.items[k];
            if (b.a == id or b.b == id) _ = d.beads.orderedRemove(k) else k += 1;
        }
        var n: usize = 0;
        while (n < d.fasteners.items.len) {
            const f = d.fasteners.items[n];
            if (f.a == id or f.b == id) _ = d.fasteners.orderedRemove(n) else n += 1;
        }
    }
    pub fn removeJoint(d: *Doc, id: u32) void {
        const i = d.joint_index.get(id) orelse return;
        _ = d.joint_index.remove(id);
        _ = d.joints.orderedRemove(i);
        for (d.joints.items[i..], i..) |j, idx| d.joint_index.getPtr(j.id).?.* = @intCast(idx);
    }
    /// What everything in the world costs; welds and paint are free.
    pub fn cost(d: *const Doc) f32 {
        var total: f32 = 0;
        for (d.parts.items) |p| total += p.price();
        for (d.joints.items) |j| if (!@import("axle.zig").derived(j)) {
            total += jointInfo(j.kind).price;
        };
        return total;
    }
    /// Also removes its welds, joints and paint.
    pub fn removePart(d: *Doc, gpa: std.mem.Allocator, id: u32) void {
        const i = d.index(id) orelse return;
        d.layers.forget(gpa, id);
        marks_mod.forget(d, id);
        belt.dropPart(d, id);
        _ = d.part_index.remove(id);
        _ = d.parts.orderedRemove(i);
        for (d.parts.items[i..], i..) |p, idx| d.part_index.getPtr(p.id).?.* = @intCast(idx);
        d.unweld(id);
        var k: usize = 0;
        while (k < d.joints.items.len) {
            const j = d.joints.items[k];
            if (j.a == id or j.b == id) {
                _ = d.joint_index.remove(j.id);
                _ = d.joints.orderedRemove(k);
            } else {
                d.joint_index.getPtr(j.id).?.* = @intCast(k);
                k += 1;
            }
        }
    }

    const Header = extern struct { magic: [4]u8 = magic, version: u32 = format, next_id: u32, parts: u32, welds: u32, joints: u32 };
    /// Follows the header from format 5 on.
    const Painted = extern struct { coats: u32, decals: u32 };
    /// Comes before the packed texels of each canvas.
    const CoatHeader = extern struct { part: u32, face: u8, w: u8, h: u8, pad: u8 = 0, bytes: u32 };
    const magic = "GORW".*;
    const format = 7;
    const camera_tag = "CAMS";
    /// Format 3 parts end before the cut and drilled fields.
    const uncut_size = @offsetOf(Part, "share");
    /// Format 4 and 5 parts end before the tooth fields.
    const untoothed_size = @offsetOf(Part, "module");
    /// Format 6 parts end before the bevels.
    const unbevelled_size = @offsetOf(Part, "bevel_count");

    pub fn serialize(d: *const Doc, gpa: std.mem.Allocator) ![]u8 {
        const header: Header = .{
            .next_id = d.next_id,
            .parts = @intCast(d.parts.items.len),
            .welds = @intCast(d.welds.items.len),
            .joints = @intCast(d.joints.items.len),
        };
        const painted: Painted = .{ .coats = @intCast(d.layers.coats.items.len), .decals = @intCast(d.layers.decals.items.len) };
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(gpa);
        for ([_][]const u8{
            std.mem.asBytes(&header),
            std.mem.asBytes(&painted),
            std.mem.sliceAsBytes(d.parts.items),
            std.mem.sliceAsBytes(d.welds.items),
            std.mem.sliceAsBytes(d.joints.items),
            std.mem.sliceAsBytes(d.layers.decals.items),
        }) |bytes| try out.appendSlice(gpa, bytes);
        var texels: std.ArrayList(u8) = .empty;
        defer texels.deinit(gpa);
        for (d.layers.coats.items) |c| {
            texels.clearRetainingCapacity();
            try paint.pack(gpa, c.texels, &texels);
            const coat: CoatHeader = .{ .part = c.part, .face = c.face, .w = c.w, .h = c.h, .bytes = @intCast(texels.items.len) };
            try out.appendSlice(gpa, std.mem.asBytes(&coat));
            try out.appendSlice(gpa, texels.items);
        }
        // optional tails in this order, each left out when empty so that older saves read as before
        if (d.beads.items.len > 0) {
            const count: u32 = @intCast(d.beads.items.len);
            try out.appendSlice(gpa, bead_magic);
            try out.appendSlice(gpa, std.mem.asBytes(&count));
            try out.appendSlice(gpa, std.mem.sliceAsBytes(d.beads.items));
        }
        if (d.fasteners.items.len > 0) {
            const count: u32 = @intCast(d.fasteners.items.len);
            try out.appendSlice(gpa, fastener_magic);
            try out.appendSlice(gpa, std.mem.asBytes(&count));
            try out.appendSlice(gpa, std.mem.sliceAsBytes(d.fasteners.items));
        }
        if (d.cameras.items.len > 0) {
            try out.appendSlice(gpa, std.mem.sliceAsBytes(d.cameras.items));
            try out.appendSlice(gpa, std.mem.asBytes(&@as(u32, @intCast(d.cameras.items.len))));
            try out.appendSlice(gpa, camera_tag);
        }
        try marks_mod.append(d, gpa, &out);
        return out.toOwnedSlice(gpa);
    }

    const bead_magic = "BEAD";
    const fastener_magic = "FAST";

    /// The beads and fasteners after the paint, each there only if it has any.
    const Trailers = struct {
        beads: std.ArrayList(Bead) = .empty,
        fasteners: std.ArrayList(Fastener) = .empty,

        fn deinit(t: *Trailers, gpa: std.mem.Allocator) void {
            t.beads.deinit(gpa);
            t.fasteners.deinit(gpa);
        }
    };

    fn readTrailer(comptime T: type, gpa: std.mem.Allocator, bytes: *[]const u8, tag: *const [4]u8, limit: usize, list: *std.ArrayList(T)) !void {
        if (bytes.len < 8 or !std.mem.eql(u8, bytes.*[0..4], tag)) return;
        var count: u32 = 0;
        @memcpy(std.mem.asBytes(&count), bytes.*[4..8]);
        if (count > limit or bytes.len - 8 < count * @sizeOf(T)) return error.BadSave;
        for (0..count) |i| {
            var one: T = undefined;
            const raw = bytes.*[8 + i * @sizeOf(T) ..][0..@sizeOf(T)];
            if (T == Fastener and raw[@offsetOf(Fastener, "kind")] >= std.enums.values(fasten.Kind).len) return error.BadSave;
            @memcpy(std.mem.asBytes(&one), raw);
            try list.append(gpa, one);
        }
        bytes.* = bytes.*[8 + count * @sizeOf(T) ..];
    }

    fn readTrailers(gpa: std.mem.Allocator, from: []const u8, out: *Trailers) !void {
        var bytes = from;
        try readTrailer(Bead, gpa, &bytes, bead_magic, welds_mod.max_beads, &out.beads);
        try readTrailer(Fastener, gpa, &bytes, fastener_magic, fasten.max, &out.fasteners);
        if (bytes.len != 0) return error.BadSave;
        for (out.beads.items) |b| for (b.from ++ b.to) |x| if (!std.math.isFinite(x)) return error.BadSave;
        for (out.fasteners.items) |f| if (!f.valid()) return error.BadSave;
    }

    /// The paint that follows the joints in a save.
    fn readLayers(gpa: std.mem.Allocator, painted: Painted, bytes: []const u8, trailers: *Trailers) !paint.Layers {
        var out: paint.Layers = .{};
        errdefer out.deinit(gpa);
        if (painted.decals > paint.max_decals or bytes.len < painted.decals * @sizeOf(paint.Decal)) return error.BadSave;
        var at: usize = 0;
        for (0..painted.decals) |_| {
            var decal: paint.Decal = undefined;
            @memcpy(std.mem.asBytes(&decal), bytes[at..][0..@sizeOf(paint.Decal)]);
            at += @sizeOf(paint.Decal);
            if (!decal.valid()) return error.BadSave;
            out.stick(gpa, decal) catch |err| return if (err == error.NoRoom) error.BadSave else err;
        }
        for (0..painted.coats) |_| {
            var coat: CoatHeader = undefined;
            if (bytes.len - at < @sizeOf(CoatHeader)) return error.BadSave;
            @memcpy(std.mem.asBytes(&coat), bytes[at..][0..@sizeOf(CoatHeader)]);
            at += @sizeOf(CoatHeader);
            if (!paint.validCoat(coat.face, coat.w, coat.h) or bytes.len - at < coat.bytes) return error.BadSave;
            const made = out.coat(gpa, coat.part, coat.face, coat.w, coat.h) catch |err| return if (err == error.NoRoom) error.BadSave else err;
            if (made.w != coat.w or made.h != coat.h) return error.BadSave;
            paint.unpack(bytes[at..][0..coat.bytes], made.texels) catch return error.BadSave;
            at += coat.bytes;
        }
        try readTrailers(gpa, bytes[at..], trailers);
        return out;
    }

    /// Leaves the document as it was if the bytes are not a valid save.
    pub fn deserialize(d: *Doc, gpa: std.mem.Allocator, saved: []const u8) !void {
        var bytes, const marked = try marks_mod.split(saved);
        var cameras: []const u8 = &.{};
        if (std.mem.endsWith(u8, bytes, camera_tag) and bytes.len >= 8) {
            var count: u32 = undefined;
            @memcpy(std.mem.asBytes(&count), bytes[bytes.len - 8 ..][0..4]);
            if (count > max_parts or bytes.len - 8 < count * @sizeOf(Camera)) return error.BadSave;
            const start = bytes.len - 8 - count * @sizeOf(Camera);
            cameras = bytes[start .. bytes.len - 8];
            bytes = bytes[0..start];
        }
        if (bytes.len < @sizeOf(Header)) return error.BadSave;
        var header: Header = undefined;
        @memcpy(std.mem.asBytes(&header), bytes[0..@sizeOf(Header)]);
        if (!std.mem.eql(u8, &header.magic, &magic) or header.version < 3 or header.version > format) return error.BadSave;
        if (header.parts > max_parts or header.welds > 4 * max_parts or header.joints > max_parts) return error.BadSave;
        const stride: usize = if (header.version == 3) uncut_size else if (header.version < 6) untoothed_size else if (header.version == 6) unbevelled_size else @sizeOf(Part);
        const sizes = [3]usize{ header.parts * stride, header.welds * @sizeOf(Weld), header.joints * @sizeOf(Joint) };
        var painted: Painted = .{ .coats = 0, .decals = 0 };
        var at: usize = @sizeOf(Header);
        if (header.version >= 5) {
            if (bytes.len < at + @sizeOf(Painted)) return error.BadSave;
            @memcpy(std.mem.asBytes(&painted), bytes[at..][0..@sizeOf(Painted)]);
            at += @sizeOf(Painted);
        }
        const end = at + sizes[0] + sizes[1] + sizes[2];
        if (bytes.len < end or (header.version < 5 and bytes.len != end)) return error.BadSave;
        for (0..header.parts) |i| {
            const raw = bytes[at + i * stride ..];
            if (raw[@offsetOf(Part, "kind")] >= catalog.parts.len or raw[@offsetOf(Part, "pinned")] > 1) return error.BadSave;
            if (raw[@offsetOf(Part, "material")] >= std.enums.values(catalog.Material).len) return error.BadSave;
            if (raw[@offsetOf(Part, "paint")] >= catalog.paints.len) return error.BadSave;
            if (stride > untoothed_size and raw[@offsetOf(Part, "gear")] >= std.enums.values(Gear).len) return error.BadSave;
            var p: Part = .{ .kind = .beam, .material = .wood, .size = .{ 0, 0, 0 } };
            @memcpy(std.mem.asBytes(&p)[0..stride], raw[0..stride]);
            for (p.position) |x| if (!std.math.isFinite(x)) return error.BadSave;
            for (p.rotation) |x| if (!std.math.isFinite(x)) return error.BadSave;
            const q2 = p.rotation[0] * p.rotation[0] + p.rotation[1] * p.rotation[1] + p.rotation[2] * p.rotation[2] + p.rotation[3] * p.rotation[3];
            if (!(q2 > 1e-6)) return error.BadSave;
            for (p.size) |x| if (!(x > 0 and std.math.isFinite(x))) return error.BadSave;
            if (stride == uncut_size) continue;
            if (!(p.module >= 0 and p.module <= 0.1) or p.starts < 1 or p.starts > 4 or @abs(p.angle) > 45) return error.BadSave;
            if (p.plane_count > max_planes or p.hole_count > max_holes or p.bevel_count > max_bevels or !(p.share > 0 and p.share <= 1)) return error.BadSave;
            for (p.drilled()) |h| if (h.axis > 2) return error.BadSave;
        }
        for (0..header.joints) |i| {
            const raw = bytes[at + sizes[0] + sizes[1] + i * @sizeOf(Joint) ..];
            if (raw[@offsetOf(Joint, "kind")] >= joints.len or raw[@offsetOf(Joint, "control")] & 0x7f >= std.enums.values(@import("drive.zig").Channel).len) return error.BadSave;
            var j: Joint = undefined;
            @memcpy(std.mem.asBytes(&j), raw[0..@sizeOf(Joint)]);
            for (j.anchor_a) |x| if (!std.math.isFinite(x)) return error.BadSave;
            for (j.anchor_b) |x| if (!std.math.isFinite(x)) return error.BadSave;
            for (j.axis) |x| if (!std.math.isFinite(x)) return error.BadSave;
            for ([_]f32{ j.offset, j.speed, j.force, j.stiffness, j.damping, j.rest, j.travel, j.ratio, j.target }) |x| {
                if (!std.math.isFinite(x)) return error.BadSave;
            }
        }
        var trailers: Trailers = .{};
        errdefer trailers.deinit(gpa);
        var layers = try readLayers(gpa, painted, bytes[end..], &trailers);
        errdefer layers.deinit(gpa);
        try d.marks.ensureTotalCapacity(gpa, marked.len / @sizeOf(marks_mod.Mark));
        try d.parts.ensureTotalCapacity(gpa, header.parts);
        try d.cameras.ensureTotalCapacity(gpa, cameras.len / @sizeOf(Camera));
        try d.welds.ensureTotalCapacity(gpa, header.welds);
        try d.joints.ensureTotalCapacity(gpa, header.joints);
        try d.part_index.ensureTotalCapacity(gpa, header.parts);
        try d.joint_index.ensureTotalCapacity(gpa, header.joints);
        d.parts.items.len = header.parts;
        d.cameras.items.len = cameras.len / @sizeOf(Camera);
        @memcpy(std.mem.sliceAsBytes(d.cameras.items), cameras);
        d.welds.items.len = header.welds;
        d.joints.items.len = header.joints;
        d.part_index.clearRetainingCapacity();
        d.joint_index.clearRetainingCapacity();
        for (d.parts.items, 0..) |*p, i| {
            p.* = .{ .kind = .beam, .material = .wood, .size = .{ 0, 0, 0 } };
            @memcpy(std.mem.asBytes(p)[0..stride], bytes[at + i * stride ..][0..stride]);
            d.part_index.putAssumeCapacity(p.id, @intCast(i));
        }
        at += sizes[0];
        @memcpy(std.mem.sliceAsBytes(d.welds.items), bytes[at..][0..sizes[1]]);
        at += sizes[1];
        @memcpy(std.mem.sliceAsBytes(d.joints.items), bytes[at..][0..sizes[2]]);
        for (d.joints.items, 0..) |j, i| d.joint_index.putAssumeCapacity(j.id, @intCast(i));
        d.layers.deinit(gpa);
        d.layers = layers;
        d.marks.items.len = marked.len / @sizeOf(marks_mod.Mark);
        @memcpy(std.mem.sliceAsBytes(d.marks.items), marked);
        d.beads.deinit(gpa);
        d.beads = trailers.beads;
        d.fasteners.deinit(gpa);
        d.fasteners = trailers.fasteners;
        d.next_id = header.next_id;
    }
};
