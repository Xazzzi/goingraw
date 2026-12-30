//! Keeps the physics world in step with the document: one body per welded assembly.
const std = @import("std");
const phys = @import("../phys.zig");
const v = @import("vec.zig");
const catalog = @import("catalog.zig");
const model = @import("model.zig");
const solid = @import("solid.zig");
const terrain = @import("../terrain.zig");
const belt = @import("belt.zig");
const gear = @import("gear.zig");
const welds = @import("welds.zig");
const axle = @import("axle.zig");
const fasten = @import("fasten.zig");

pub const Assembly = struct {
    body: phys.Body,
    /// Part indices in child order.
    first: u32,
    count: u32,
    anchored: bool,
    signature: u64,
    /// Where the body was one tick ago, for slow motion.
    before: ?v.Pose = null,
    /// Its shapes in `Sim.children`; a ring gear has several.
    child_first: u32 = 0,
    child_count: u32 = 0,
};

/// Room for the corners of one part's hull.
pub const Points = [solid.max_vertices]v.Vec3;

const PartState = struct { assembly: u32 = 0, local: v.Pose = .{} };

/// What a joint's motor is told to do this tick.
pub const Command = struct { mode: phys.MotorMode = .off, target: f32 = 0, force: f32 = 0 };

pub const JointState = struct {
    id: u32,
    kind: model.JointKind,
    handle: phys.Joint,
    a: phys.Body,
    b: phys.Body,
    /// The joint's offset when the physics joint was made.
    base: f32,
    /// Radius of the wheel on the moving side, 0 if there is none.
    wheel: f32 = 0,
    command: Command = .{},
    applied: ?Command = null,
    /// Belt: how far it has run, and for how long it still shows that it slips.
    run: f32 = 0,
    slip: f32 = 0,
    /// What an axle or a bolt's pivot was made with, in 2 mm steps; it is made anew when that changes.
    fit: [4]f32 = @splat(0),
};

fn fitOf(j: model.Joint) [4]f32 {
    if (!axle.derived(j) and !fasten.pivot(j)) return @splat(0);
    return .{ v.round(j.stiffness, 0.002), v.round(j.damping, 0.002), j.rest, j.force };
}

/// A gear mesh, a shaft or a belt between two bearings; a belt slips above `limit` Nm.
/// `worm` is the bearing of a worm that drives, which nothing turns back.
const Coupling = struct { handle: phys.Joint, a: phys.Body, b: phys.Body, mesh: bool, gears: [2]phys.Body = .{ .world, .world }, belt: u32 = 0, limit: f32 = 0, worm: u32 = 0 };
/// A ring gear collides as this many blocks round its rim, so that a pinion fits inside.
const ring_blocks = 12;

pub const Sim = struct {
    gpa: std.mem.Allocator,
    world: phys.World,
    assemblies: std.ArrayList(Assembly) = .empty,
    previous: std.ArrayList(Assembly) = .empty,
    order: std.ArrayList(u32) = .empty,
    states: std.ArrayList(PartState) = .empty,
    old_states: std.ArrayList(struct { id: u32, body: phys.Body, local: v.Pose }) = .empty,
    joint_states: std.ArrayList(JointState) = .empty,
    /// While running, parts held by short welds are bodies of their own, so that the weld can break.
    loose: bool = false,
    /// The part the workpiece lock holds, see lock.zig.
    locked: u32 = 0,
    held: std.ArrayList(welds.Held) = .empty,
    breakable: std.ArrayList(bool) = .empty,
    couplings: std.ArrayList(Coupling) = .empty,
    /// Which teeth touched when the couplings were made, to see gears slide in and out of mesh.
    meshing: u64 = 0,
    /// Counts the syncs, so that cached lookups know when to look again.
    generation: u32 = 0,
    shapes: std.ArrayList(phys.Shape) = .empty,
    hulls: std.ArrayList(Points) = .empty,
    /// The part index of each shape of each body.
    children: std.ArrayList(u32) = .empty,
    roots: std.ArrayList(u32) = .empty,
    // O(1) lookup indices kept in step by sync/syncJoints
    old_state_index: std.AutoHashMapUnmanaged(u32, u32) = .empty,
    assembly_by_body: std.AutoHashMapUnmanaged(phys.Body, u32) = .empty,
    joint_state_index: std.AutoHashMapUnmanaged(u32, u32) = .empty,
    bearing_by_body: std.AutoHashMapUnmanaged(phys.Body, u32) = .empty,
    // scratch arrays reused across syncs to avoid per-sync allocations
    root_counts: std.ArrayList(u32) = .empty,
    root_offsets: std.ArrayList(u32) = .empty,
    assembly_wheel: std.ArrayList(f32) = .empty,
    toothed_parts: std.ArrayList(u32) = .empty,

    pub fn init(gpa: std.mem.Allocator) !Sim {
        var world = try phys.World.init(.{ .heights = terrain.heights(), .samples = terrain.samples, .spacing = terrain.spacing, .origin = terrain.origin });
        errdefer world.deinit();
        try standObstacles(gpa, &world);
        world.optimize();
        return .{ .gpa = gpa, .world = world };
    }
    /// Trunks and boulders, grouped into spatial grid chunks so Jolt's static broadphase culls them.
    fn standObstacles(gpa: std.mem.Allocator, world: *phys.World) !void {
        const chunk_size: f32 = 32.0;
        const Key = struct { x: i32, z: i32 };
        var buckets: std.AutoHashMapUnmanaged(Key, std.ArrayList(phys.Shape)) = .empty;
        defer {
            var it = buckets.valueIterator();
            while (it.next()) |list| list.deinit(gpa);
            buckets.deinit(gpa);
        }
        for (terrain.obstacles()) |o| {
            const key: Key = .{
                .x = @intFromFloat(@floor(o.position[0] / chunk_size)),
                .z = @intFromFloat(@floor(o.position[2] / chunk_size)),
            };
            const gop = try buckets.getOrPut(gpa, key);
            if (!gop.found_existing) gop.value_ptr.* = .empty;
            const s = switch (o.kind) {
                .boulder => phys.Shape.sphere(o.radius * 0.9).at(o.position),
                else => phys.Shape.cylinder(o.radius, 1.5).at(.{ o.position[0], o.position[1] + 1.5, o.position[2] }),
            };
            try gop.value_ptr.append(gpa, s);
        }
        var it = buckets.valueIterator();
        while (it.next()) |list| {
            _ = try world.createBody(.{ .motion = .static }, list.items);
        }
    }

    pub fn deinit(s: *Sim) void {
        s.world.deinit();
        inline for (.{
            &s.assemblies, &s.previous, &s.order, &s.states, &s.old_states, &s.joint_states,
            &s.couplings, &s.shapes, &s.hulls, &s.roots, &s.children, &s.root_counts,
            &s.root_offsets, &s.assembly_wheel, &s.toothed_parts, &s.held, &s.breakable,
        }) |list| list.deinit(s.gpa);
        inline for (.{ &s.old_state_index, &s.assembly_by_body, &s.joint_state_index, &s.bearing_by_body }) |map| map.deinit(s.gpa);
    }

    /// Drops every body, for when the document is replaced.
    pub fn clear(s: *Sim) void {
        s.unhold();
        for (s.assemblies.items) |a| s.world.destroyBody(a.body);
        s.assemblies.clearRetainingCapacity();
        s.states.clearRetainingCapacity();
        s.order.clearRetainingCapacity();
        s.children.clearRetainingCapacity();
        s.old_states.clearRetainingCapacity();
        s.joint_states.clearRetainingCapacity();
        s.couplings.clearRetainingCapacity();
        s.old_state_index.clearRetainingCapacity();
        s.assembly_by_body.clearRetainingCapacity();
        s.joint_state_index.clearRetainingCapacity();
        s.bearing_by_body.clearRetainingCapacity();
        s.generation +%= 1;
    }

    fn find(roots: []u32, i: u32) u32 {
        var k = i;
        while (roots[k] != k) {
            roots[k] = roots[roots[k]];
            k = roots[k];
        }
        return k;
    }

    /// Call after any change to parts, welds or joints. Unchanged assemblies keep their bodies.
    pub fn sync(s: *Sim, doc: *model.Doc) !void {
        const gpa = s.gpa;
        const n: u32 = @intCast(doc.parts.items.len);

        fasten.tidy(doc);
        try axle.settle(doc, gpa);
        try welds.tidy(doc, gpa);
        try s.roots.resize(gpa, n);
        for (s.roots.items, 0..) |*r, i| r.* = @intCast(i);
        if (s.loose) try welds.breakable(doc, gpa, &s.breakable);
        for (doc.welds.items, 0..) |w, i| {
            const a = doc.index(w.a) orelse continue;
            const b = doc.index(w.b) orelse continue;
            if (s.loose and s.breakable.items[i]) continue;
            const ra = find(s.roots.items, a);
            const rb = find(s.roots.items, b);
            if (ra != rb) s.roots.items[@max(ra, rb)] = @min(ra, rb);
        }
        for (doc.joints.items) |j| if (axle.clamped(j)) {
            const ra = find(s.roots.items, doc.index(j.a) orelse continue);
            const rb = find(s.roots.items, doc.index(j.b) orelse continue);
            if (ra != rb) s.roots.items[@max(ra, rb)] = @min(ra, rb);
        };

        std.mem.swap(std.ArrayList(Assembly), &s.assemblies, &s.previous);
        s.assemblies.clearRetainingCapacity();
        try s.order.resize(gpa, n);
        try s.states.resize(gpa, n);
        try s.root_counts.resize(gpa, n);
        try s.root_offsets.resize(gpa, n);
        @memset(s.root_counts.items, 0);

        // Flatten union-find and count members per root in O(n)
        for (0..n) |i| {
            const r = find(s.roots.items, @intCast(i));
            s.roots.items[i] = r;
            s.root_counts.items[r] += 1;
        }
        // Assign assembly indices and prefix-sum offsets in O(n)
        var cursor: u32 = 0;
        for (0..n) |root| {
            const count = s.root_counts.items[root];
            if (count == 0) continue;
            s.root_offsets.items[root] = cursor;
            cursor += count;
            try s.assemblies.append(gpa, .{ .body = .world, .first = s.root_offsets.items[root], .count = count, .anchored = false, .signature = 0 });
            // Temporarily store assembly index in root_counts[root]
            s.root_counts.items[root] = @intCast(s.assemblies.items.len - 1);
        }
        // Scatter part indices into s.order in ascending index order in O(n)
        for (0..n) |i| {
            const r = s.roots.items[i];
            const pos = s.root_offsets.items[r];
            s.root_offsets.items[r] = pos + 1;
            s.order.items[pos] = @intCast(i);
            s.states.items[i].assembly = s.root_counts.items[r];
        }
        // Compute signature and anchored flag per assembly in O(n)
        for (s.assemblies.items) |*a| {
            var hash = std.hash.Wyhash.init(0);
            var anchored = false;
            for (s.order.items[a.first..][0..a.count]) |i| {
                const p = doc.parts.items[i];
                hash.update(std.mem.asBytes(&p.id));
                hash.update(std.mem.asBytes(&p.version));
                anchored = anchored or p.pinned or p.id == s.locked;
            }
            hash.update(&.{@intFromBool(anchored)});
            a.anchored = anchored;
            a.signature = hash.final();
        }

        // reuse bodies of unchanged assemblies
        for (s.assemblies.items) |*a| {
            for (s.previous.items) |*old| {
                if (old.body == .world or old.signature != a.signature) continue;
                a.body = old.body;
                old.body = .world;
                for (s.order.items[a.first..][0..a.count]) |i| {
                    if (s.oldState(doc.parts.items[i].id)) |o| s.states.items[i].local = o.local;
                }
                break;
            }
        }
        for (s.assemblies.items) |*a| {
            if (a.body != .world) continue;
            const root = doc.parts.items[s.order.items[a.first]];
            const origin = root.pose();
            var moving: phys.Velocity = .{};
            if (s.oldState(root.id)) |o| {
                if (s.world.isValid(o.body)) moving = s.world.velocity(o.body);
            }
            s.shapes.clearRetainingCapacity();
            s.hulls.clearRetainingCapacity();
            try s.hulls.ensureTotalCapacity(gpa, a.count);
            var friction: f32 = 0;
            var wheel = false;
            for (s.order.items[a.first..][0..a.count]) |i| {
                const p = doc.parts.items[i];
                const local = v.compose(v.inverse(origin), p.pose());
                s.states.items[i].local = local;
                const points = s.hulls.addOneAssumeCapacity();
                const part_friction = catalog.material(p.material).friction;
                if (gear.isRing(p)) {
                    for (0..ring_blocks) |k| try s.shapes.append(gpa, ringBlock(p, local, k).withFriction(part_friction));
                } else try s.shapes.append(gpa, shape(p, points).at(local.position).rotated(local.rotation).withFriction(part_friction));
                friction += part_friction;
                wheel = wheel or catalog.info(p.kind).form == .cylinder;
            }
            a.body = try s.world.createBody(.{
                .motion = if (a.anchored) .static else .dynamic,
                .position = origin.position,
                .rotation = origin.rotation,
                .velocity = moving.linear,
                .angular_velocity = moving.angular,
                .friction = friction / @as(f32, @floatFromInt(a.count)),
                .angular_damping = if (wheel) 0.02 else 0.05,
                .continuous = false,
            }, s.shapes.items);
        }
        s.children.clearRetainingCapacity();
        s.assembly_by_body.clearRetainingCapacity();
        try s.assembly_by_body.ensureTotalCapacity(gpa, @intCast(s.assemblies.items.len));
        for (s.assemblies.items, 0..) |*a, idx| {
            a.child_first = @intCast(s.children.items.len);
            for (s.order.items[a.first..][0..a.count]) |i| {
                try s.children.appendNTimes(gpa, i, if (gear.isRing(doc.parts.items[i])) ring_blocks else 1);
            }
            a.child_count = @as(u32, @intCast(s.children.items.len)) - a.child_first;
            s.assembly_by_body.putAssumeCapacity(a.body, @intCast(idx));
        }
        for (s.previous.items) |old| if (old.body != .world) s.world.destroyBody(old.body);
        s.previous.clearRetainingCapacity();

        s.old_states.clearRetainingCapacity();
        s.old_state_index.clearRetainingCapacity();
        try s.old_state_index.ensureTotalCapacity(gpa, @intCast(doc.parts.items.len));
        for (doc.parts.items, s.states.items, 0..) |p, state, idx| {
            try s.old_states.append(gpa, .{ .id = p.id, .body = s.assemblies.items[state.assembly].body, .local = state.local });
            s.old_state_index.putAssumeCapacity(p.id, @intCast(idx));
        }
        try s.syncJoints(doc);
        try s.hold(doc);
    }

    /// Makes anew the joints of the welds that run between bodies.
    fn hold(s: *Sim, doc: *model.Doc) !void {
        s.unhold();
        if (!s.loose) return;
        for (doc.welds.items, 0..) |w, i| {
            const a = s.bodyOf(doc, w.a);
            const b = s.bodyOf(doc, w.b);
            if (!s.breakable.items[i] or a == b or a == .world or b == .world) continue;
            const section = welds.section(doc, w.a, w.b);
            const handle = s.world.weld(a, b, section.centre) catch continue;
            try s.held.append(s.gpa, .{ .a = w.a, .b = w.b, .handle = handle });
        }
    }

    fn unhold(s: *Sim) void {
        for (s.held.items) |h| if (s.world.isJointValid(h.handle)) s.world.destroyJoint(h.handle);
        s.held.clearRetainingCapacity();
    }

    fn oldState(s: *Sim, id: u32) ?@TypeOf(s.old_states.items[0]) {
        const idx = s.old_state_index.get(id) orelse return null;
        return s.old_states.items[idx];
    }

    /// Sloped roofs and slanted cuts are hulls of `points`, which must live until the body is made.
    pub fn shape(p: model.Part, points: *Points) phys.Shape {
        const info = catalog.info(p.kind);
        const mass = @max(p.mass(), 0.05);
        const half = p.half();
        const x, const y, const z = half;
        if (p.kind == .gable or p.kind == .hip) {
            // the ridge of a hip roof stops half a span short of each end
            const ridge = if (p.kind == .gable) z else @max(z - x, 0);
            points[0..6].* = .{ .{ -x, -y, -z }, .{ x, -y, -z }, .{ -x, -y, z }, .{ x, -y, z }, .{ 0, y, -ridge }, .{ 0, y, ridge } };
            return phys.Shape.hull(points[0..6]).withMass(mass);
        }
        if (p.clipped()) {
            var hull = phys.Shape.hull(solid.of(p).vertices(points)).withMass(mass);
            hull.edge_radius = @min(0.005, 0.25 * @min(p.size[0], p.size[1], p.size[2]));
            return hull;
        }
        const made: phys.Shape = switch (info.form) {
            .box => phys.Shape.box(half),
            .cylinder => phys.Shape.cylinder(half[0], half[1]),
            .sphere => phys.Shape.sphere(half[0]),
        };
        return made.withMass(mass);
    }

    fn ringBlock(p: model.Part, local: v.Pose, k: usize) phys.Shape {
        const outer = p.size[0] / 2;
        const inner = gear.radius(p);
        const angle = @as(f32, @floatFromInt(k)) / ring_blocks * std.math.tau;
        const turn = v.yaw(angle);
        const middle = v.rotate(turn, .{ (outer + inner) / 2, 0, 0 });
        const half: v.Vec3 = .{ (outer - inner) / 2, p.size[1] / 2, outer * @sin(std.math.pi / @as(f32, ring_blocks)) };
        const block: v.Pose = v.compose(local, .{ .position = middle, .rotation = turn });
        return phys.Shape.box(half).withMass(@max(p.mass(), 0.05) / ring_blocks).at(block.position).rotated(block.rotation);
    }

    pub fn bodyOf(s: *const Sim, doc: *const model.Doc, id: u32) phys.Body {
        const i = doc.index(id) orelse return .world;
        return s.assemblies.items[s.states.items[i].assembly].body;
    }
    pub fn assemblyOf(s: *const Sim, part_index: u32) *const Assembly {
        return &s.assemblies.items[s.states.items[part_index].assembly];
    }
    pub fn localPose(s: *const Sim, part_index: u32) v.Pose {
        return s.states.items[part_index].local;
    }
    pub fn anchoredPart(s: *const Sim, doc: *const model.Doc, id: u32) bool {
        const i = doc.index(id) orelse return true;
        return s.assemblyOf(i).anchored;
    }
    pub fn partOfHit(s: *const Sim, hit: phys.Hit) ?u32 {
        const idx = s.assembly_by_body.get(hit.body) orelse return null;
        const a = s.assemblies.items[idx];
        return if (hit.child < a.child_count) s.children.items[a.child_first + hit.child] else null;
    }

    fn syncJoints(s: *Sim, doc: *model.Doc) !void {
        // drop those whose joint is gone
        var k: usize = 0;
        while (k < s.joint_states.items.len) {
            const state = s.joint_states.items[k];
            if (doc.joint(state.id) != null) {
                k += 1;
                continue;
            }
            if (s.world.isJointValid(state.handle)) s.world.destroyJoint(state.handle);
            _ = s.joint_states.swapRemove(k);
        }
        // rebuild joint_state_index for O(1) lookup during sync
        s.joint_state_index.clearRetainingCapacity();
        try s.joint_state_index.ensureTotalCapacity(s.gpa, @intCast(doc.joints.items.len));
        for (s.joint_states.items, 0..) |c, idx| s.joint_state_index.putAssumeCapacity(c.id, @intCast(idx));

        // precompute max wheel radius per assembly in O(P) instead of O(J * P)
        try s.assembly_wheel.resize(s.gpa, s.assemblies.items.len);
        @memset(s.assembly_wheel.items, 0);
        for (doc.parts.items, 0..) |p, i| {
            const form = catalog.info(p.kind).form;
            if (form == .cylinder and p.kind != .gear and p.kind != .rod and p.kind != .pipe and p.kind != .nozzle and p.kind != .lamp and p.kind != .pulley and p.kind != .worm and p.kind != .collar) {
                const asm_idx = s.states.items[i].assembly;
                s.assembly_wheel.items[asm_idx] = @max(s.assembly_wheel.items[asm_idx], p.size[0] / 2);
            }
        }

        for (doc.joints.items) |*j| {
            const a: phys.Body = if (j.a == 0) .world else s.bodyOf(doc, j.a);
            const b = s.bodyOf(doc, j.b);
            const state: ?*JointState = if (s.joint_state_index.get(j.id)) |idx| &s.joint_states.items[idx] else null;
            if (state) |c| {
                if (c.a == a and c.b == b and std.meta.eql(c.fit, fitOf(j.*)) and s.world.isJointValid(c.handle)) continue;
                if (s.world.isJointValid(c.handle)) s.world.destroyJoint(c.handle);
            }
            const wheel: f32 = if (s.assembly_by_body.get(b)) |asm_idx| s.assembly_wheel.items[asm_idx] else 0;
            const made: JointState = .{ .id = j.id, .kind = j.kind, .handle = s.createJoint(doc, j.*, a, b), .a = a, .b = b, .base = j.offset, .wheel = wheel, .run = if (state) |c| c.run else 0, .fit = fitOf(j.*) };
            if (state) |c| {
                c.* = made;
            } else {
                const idx: u32 = @intCast(s.joint_states.items.len);
                try s.joint_states.append(s.gpa, made);
                s.joint_state_index.putAssumeCapacity(j.id, idx);
            }
        }
        // rebuild bearing_by_body for O(1) bearingOf()
        s.bearing_by_body.clearRetainingCapacity();
        try s.bearing_by_body.ensureTotalCapacity(s.gpa, @intCast(s.joint_states.items.len));
        for (s.joint_states.items, 0..) |c, idx| {
            if ((c.kind == .hinge or c.kind == .motor) and s.world.isJointValid(c.handle)) {
                if (!s.bearing_by_body.contains(c.b)) s.bearing_by_body.putAssumeCapacity(c.b, @intCast(idx));
            }
        }
        s.generation +%= 1;
        try s.couple(doc);
    }

    pub fn jointState(s: *Sim, id: u32) ?*JointState {
        const idx = s.joint_state_index.get(id) orelse return null;
        return &s.joint_states.items[idx];
    }

    /// The bearing that carries the body, if one does.
    pub fn bearingOf(s: *Sim, body: phys.Body) ?*JointState {
        if (s.bearing_by_body.get(body)) |idx| {
            const c = &s.joint_states.items[idx];
            if (s.world.isJointValid(c.handle)) return c;
        }
        return null;
    }

    /// The bearing that turns a gear: its own, else that of the shaft it slides on.
    fn carrierOf(s: *Sim, body: phys.Body) ?*JointState {
        if (s.bearingOf(body)) |c| return c;
        for (s.joint_states.items) |c| {
            if ((c.kind == .slider or c.kind == .piston) and c.b == body and s.world.isJointValid(c.handle)) return s.bearingOf(c.a);
        }
        return null;
    }

    fn mesh(s: *const Sim, doc: *const model.Doc) u64 {
        var hash = std.hash.Wyhash.init(0);
        for (s.toothed_parts.items, 0..) |pi, i| {
            for (s.toothed_parts.items[i + 1 ..]) |qi| {
                if (gear.fit(doc.parts.items[pi], doc.parts.items[qi]) != .ok) continue;
                hash.update(std.mem.asBytes(&[2]u32{ pi, qi }));
            }
        }
        return hash.final();
    }

    /// Couples anew when gears have slid into or out of mesh.
    pub fn remesh(s: *Sim, doc: *model.Doc) void {
        if (s.toothed_parts.items.len > 1 and s.mesh(doc) != s.meshing) s.couple(doc) catch {};
    }

    const Link = struct { mesh: bool = false, belt: u32 = 0, limit: f32 = 0, worm: u32 = 0, gears: [2]phys.Body = .{ .world, .world } };

    fn link(s: *Sim, a: *const JointState, b: *const JointState, ratio: f32, how: Link) !void {
        if (a.b == b.b) return;
        for (s.couplings.items) |c| if ((c.a == a.b and c.b == b.b) or (c.a == b.b and c.b == a.b)) return;
        const handle = (if (how.belt != 0) s.world.belt(a.handle, b.handle, ratio, how.limit) else s.world.gear(a.handle, b.handle, ratio)) catch return;
        // meshing teeth overlap
        const gears: [2]phys.Body = if (how.gears[0] == .world) .{ a.b, b.b } else how.gears;
        if (how.mesh) s.world.ignorePair(gears[0], gears[1], true);
        try s.couplings.append(s.gpa, .{ .handle = handle, .a = a.b, .b = b.b, .gears = gears, .mesh = how.mesh, .belt = how.belt, .limit = how.limit, .worm = how.worm });
    }

    fn worldAxis(doc: *model.Doc, id: u32) v.Vec3 {
        const j = doc.joint(id).?;
        return v.normalize(jointAxis(doc, j.*));
    }

    /// Meshes the gears whose teeth touch and joins the bearings that shafts run between.
    pub fn couple(s: *Sim, doc: *model.Doc) !void {
        for (s.couplings.items) |c| {
            if (s.world.isJointValid(c.handle)) s.world.destroyJoint(c.handle);
            if (c.mesh and s.world.isValid(c.gears[0]) and s.world.isValid(c.gears[1])) s.world.ignorePair(c.gears[0], c.gears[1], false);
        }
        s.couplings.clearRetainingCapacity();
        for (doc.joints.items) |j| {
            if (j.kind != .shaft) continue;
            const a = s.bearingOf(s.bodyOf(doc, j.a)) orelse continue;
            const b = s.bearingOf(s.bodyOf(doc, j.b)) orelse continue;
            // an engine's shaft carries torque instead, see drive.zig
            if (doc.part(j.a).?.kind == .engine or doc.part(j.b).?.kind == .engine) continue;
            const same = std.math.sign(v.dot(worldAxis(doc, a.id), worldAxis(doc, b.id)));
            try s.link(a, b, j.ratio * if (same < 0) @as(f32, -1) else 1, .{});
        }
        try s.coupleBelts(doc);
        s.toothed_parts.clearRetainingCapacity();
        for (doc.parts.items, 0..) |p, i| {
            if (gear.toothed(p.kind)) try s.toothed_parts.append(s.gpa, @intCast(i));
        }
        s.meshing = s.mesh(doc);
        for (s.toothed_parts.items, 0..) |pi, idx| {
            const p = doc.parts.items[pi];
            for (s.toothed_parts.items[idx + 1 ..]) |qi| {
                const q = doc.parts.items[qi];
                const found = switch (gear.fit(p, q)) {
                    .ok => |m| m,
                    else => continue,
                };
                const bodies = [2]phys.Body{ s.bodyOf(doc, p.id), s.bodyOf(doc, q.id) };
                const a = s.carrierOf(bodies[0]) orelse continue;
                const b = s.carrierOf(bodies[1]) orelse continue;
                const way = std.math.sign(v.dot(worldAxis(doc, a.id), gear.axis(p))) * std.math.sign(v.dot(worldAxis(doc, b.id), gear.axis(q)));
                const ratio = found.ratio * way;
                // the worm goes first so Jolt's GearConstraint sees an integer ratio for drift correction
                if (found.worm and q.kind == .worm) {
                    try s.link(b, a, 1.0 / ratio, .{ .mesh = true, .worm = b.id, .gears = .{ bodies[1], bodies[0] } });
                } else {
                    const screw: u32 = if (found.worm) a.id else 0;
                    try s.link(a, b, ratio, .{ .mesh = true, .worm = screw, .gears = bodies });
                }
            }
        }
        try s.coupleRacks(doc);
    }

    /// Couples the pulleys of each belt that are on bearings, each to the one before it.
    /// An engine on a belt is no pulley here: it turns one of them, see drive.zig.
    fn coupleBelts(s: *Sim, doc: *model.Doc) !void {
        for (doc.joints.items) |j| {
            if (j.kind != .belt) continue;
            const b = belt.of(doc, j.id) orelse continue;
            if (b.head() != j.id) continue;
            const run = belt.path(doc, &b);
            const n = belt.normal(doc, &b);
            const Pulley = struct { bearing: *const JointState, axis: v.Vec3, turn: f32, radius: f32, wrap: f32 };
            var last: ?Pulley = null;
            var bodies: [belt.max_pulleys]phys.Body = undefined;
            var count: usize = 0;
            for (b.list(), 0..) |m, i| {
                const p = doc.parts.items[doc.index(m.part) orelse continue];
                if (p.kind == .engine) continue;
                const bearing = s.bearingOf(s.bodyOf(doc, m.part)) orelse continue;
                if (std.mem.indexOfScalar(phys.Body, bodies[0..count], bearing.b) != null) continue;
                bodies[count] = bearing.b;
                count += 1;
                const axis = worldAxis(doc, bearing.id);
                const next: Pulley = .{ .bearing = bearing, .axis = axis, .turn = belt.sense(p, n, axis) * @as(f32, if (m.back) -1 else 1), .radius = belt.radius(p), .wrap = run.wrap(i) };
                if (last) |from| {
                    // an older save keeps the ratio that was set
                    const ratio = if (b.legacy())
                        j.ratio * @as(f32, if (v.dot(from.axis, axis) < 0) -1 else 1)
                    else
                        from.turn * next.turn * from.radius / next.radius;
                    const limit = belt.grip(&b, from.wrap, next.wrap) * from.radius;
                    try s.link(from.bearing, bearing, ratio, .{ .belt = j.id, .limit = limit });
                }
                last = next;
            }
        }
    }

    /// A gear whose teeth touch a part on a slider moves it, as a pinion moves a rack.
    fn coupleRacks(s: *Sim, doc: *model.Doc) !void {
        for (doc.joints.items) |j| {
            if (j.kind != .slider and j.kind != .piston) continue;
            const slide = s.jointState(j.id) orelse continue;
            if (!s.world.isJointValid(slide.handle)) continue;
            const slide_asm = s.assemblies.items[s.assembly_by_body.get(slide.b) orelse continue];
            const along = v.normalize(jointAxis(doc, j));
            next: for (s.toothed_parts.items) |pi| {
                const p = doc.parts.items[pi];
                if (p.kind != .gear or p.gear != .spur) continue;
                const body = s.bodyOf(doc, p.id);
                if (body == slide.b) continue;
                const pinion = for (s.joint_states.items) |c| {
                    const hinged = c.kind == .hinge or c.kind == .motor or c.kind == .servo or c.kind == .steer;
                    if (hinged and c.b == body and s.world.isJointValid(c.handle)) break c;
                } else continue;
                for (s.order.items[slide_asm.first..][0..slide_asm.count]) |qi| {
                    const q = doc.parts.items[qi];
                    if (q.kind == .gear or q.kind == .worm) continue;
                    const radial = rim(p, q) orelse continue;
                    if (q.kind == .rack and !gear.suitsRack(p, q, radial)) continue;
                    const axis = worldAxis(doc, pinion.id);
                    const travel = v.dot(v.cross(axis, radial), along);
                    if (@abs(travel) < 0.8 * p.size[0] / 2) continue;
                    const handle = s.world.rack(pinion.handle, slide.handle, travel) catch continue;
                    s.world.ignorePair(pinion.b, slide.b, true);
                    try s.couplings.append(s.gpa, .{ .handle = handle, .a = pinion.b, .b = slide.b, .gears = .{ pinion.b, slide.b }, .mesh = true });
                    continue :next;
                }
            }
        }
    }

    /// From a gear's centre to where its teeth touch a part, if they do.
    pub fn rim(wheel: model.Part, q: model.Part) ?v.Vec3 {
        const local = v.unapply(q.pose(), wheel.position);
        const half = q.half();
        var near: v.Vec3 = undefined;
        for (0..3) |i| near[i] = std.math.clamp(local[i], -half[i], half[i]);
        const to = v.sub(v.apply(q.pose(), near), wheel.position);
        const axis = v.rotate(wheel.rotation, .{ 0, 1, 0 });
        const radial = v.sub(to, v.scale(axis, v.dot(to, axis)));
        const radius = wheel.size[0] / 2;
        if (@abs(v.dot(to, axis)) > wheel.size[1] / 2 + 0.01 or @abs(v.length(radial) - radius) > 0.025) return null;
        return radial;
    }

    /// Forgets the physics joints between a moved body and one that stayed, so that they are made anew.
    pub fn remakeJoints(s: *Sim, doc: *model.Doc, moved: []const phys.Body) !void {
        for (s.joint_states.items) |*c| {
            const a = std.mem.indexOfScalar(phys.Body, moved, c.a) != null;
            const b = std.mem.indexOfScalar(phys.Body, moved, c.b) != null;
            if (a == b) continue;
            if (s.world.isJointValid(c.handle)) s.world.destroyJoint(c.handle);
            c.handle = .none;
        }
        try s.syncJoints(doc);
    }

    /// World positions of a joint's two anchors.
    pub fn anchors(doc: *const model.Doc, j: model.Joint) [2]v.Vec3 {
        const a = if (doc.index(j.a)) |i| v.apply(doc.parts.items[i].pose(), j.anchor_a) else j.anchor_a;
        const b = if (doc.index(j.b)) |i| v.apply(doc.parts.items[i].pose(), j.anchor_b) else j.anchor_b;
        return .{ a, b };
    }
    pub fn jointAxis(doc: *const model.Doc, j: model.Joint) v.Vec3 {
        return if (doc.index(j.a)) |i| v.rotate(doc.parts.items[i].rotation, j.axis) else j.axis;
    }

    fn createJoint(s: *Sim, doc: *model.Doc, j: model.Joint, a: phys.Body, b: phys.Body) phys.Joint {
        if (a == b or b == .world or model.transmits(j.kind) or model.jointInfo(j.kind).link) return .none;
        if (s.anchoredPart(doc, j.b) and (j.a == 0 or s.anchoredPart(doc, j.a))) return .none;
        const points = anchors(doc, j);
        const axis = v.normalize(jointAxis(doc, j));
        const w = &s.world;
        const made = switch (j.kind) {
            // travel limits a door, force is the friction that makes it stay
            .hinge => if (axle.derived(j)) axle.create(w, j, a, b, points[0], axis) else if (fasten.pivot(j) and j.rest > 0)
                w.axle(a, b, points[0], axis, .{ .min = -0.002, .max = 0.002, .play = j.rest, .tilt = j.speed, .friction = j.force })
            else w.hinge(a, b, points[0], axis, .{
                .min = if (j.travel > 0) @min(-j.travel - j.offset, 0) else -std.math.pi,
                .max = if (j.travel > 0) @max(j.travel - j.offset, 0) else std.math.pi,
                .friction = j.force,
            }),
            .motor => w.hinge(a, b, points[0], axis, .{}),
            // servos get their own stiffness: the default scales with the light part that turns
            .servo, .steer => w.hinge(a, b, points[0], axis, .{ .motor = .{ .stiffness = j.force * 12, .damping = j.force } }),
            .shaft, .belt, .wire, .hose => unreachable,
            .ball => w.ball(a, b, points[0]),
            .fixed => w.fixed(a, b),
            .slider, .piston => w.slider(a, b, points[0], axis, .{
                .min = @min(-j.travel / 2 - j.offset, 0),
                .max = @max(j.travel / 2 - j.offset, 0),
                .friction = if (j.kind == .slider) 5 else 0,
                .motor = .{ .stiffness = j.force * 20, .damping = j.force * 2 },
            }),
            .strut => w.slider(a, b, points[1], v.normalize(v.sub(points[1], points[0])), .{
                .min = @min(-j.travel / 2 - j.offset, 0),
                .max = @max(j.travel / 2 - j.offset, 0),
                .motor = .{ .mode = .position, .target = -j.offset, .max_force = 1e6, .stiffness = j.stiffness, .damping = j.damping },
            }),
            .spring => w.spring(a, points[0], b, points[1], .{ .stiffness = j.stiffness, .damping = j.damping, .rest_length = j.rest, .min = 0.02 }),
            .link => w.rope(a, points[0], b, points[1], .{ .min = j.rest, .max = j.rest }),
            .rope => w.rope(a, points[0], b, points[1], .{ .max = j.rest }),
        };
        return made catch .none;
    }

    /// The live physics joint, if the joint works at the moment.
    pub fn jointHandle(s: *const Sim, id: u32) ?phys.Joint {
        const idx = s.joint_state_index.get(id) orelse return null;
        const c = s.joint_states.items[idx];
        return if (s.world.isJointValid(c.handle)) c.handle else null;
    }

    /// Copies the poses of bodies and the travel of joints back into the document.
    pub fn remember(s: *Sim) void {
        for (s.assemblies.items) |*a| {
            if (!a.anchored) a.before = s.world.pose(a.body);
        }
    }

    /// `blend` below 1 reads a pose between the last two ticks.
    pub fn readBack(s: *Sim, doc: *model.Doc, blend: f32) void {
        for (s.assemblies.items) |a| {
            if (a.anchored) continue;
            var pose = s.world.pose(a.body);
            if (blend < 1) if (a.before) |b| {
                pose = .{ .position = v.add(b.position, v.scale(v.sub(pose.position, b.position), blend)), .rotation = v.nlerp(b.rotation, pose.rotation, blend) };
            };
            for (s.order.items[a.first..][0..a.count]) |i| doc.parts.items[i].setPose(v.compose(pose, s.states.items[i].local));
        }
        for (s.joint_states.items) |c| {
            if (!s.world.isJointValid(c.handle)) continue;
            const j = doc.joint(c.id) orelse continue;
            switch (j.kind) {
                .hinge, .motor, .slider, .piston, .strut, .steer, .servo => j.offset = c.base + s.world.jointPosition(c.handle),
                else => {},
            }
        }
    }

    /// Moves a body and its parts at once, without physics.
    pub fn place(s: *Sim, doc: *model.Doc, assembly: u32, pose: v.Pose) void {
        const a = s.assemblies.items[assembly];
        s.world.setPose(a.body, pose);
        s.world.setVelocity(a.body, .{});
        for (s.order.items[a.first..][0..a.count]) |i| doc.parts.items[i].setPose(v.compose(pose, s.states.items[i].local));
    }
};
