//! Physics: a thin wrapper over native/phys/phys.h. Metres, kilograms, seconds, radians; Y up.
const std = @import("std");

pub const tick = 1.0 / 120.0;

pub const Vec3 = [3]f32;
/// x, y, z, w
pub const Quat = [4]f32;
pub const identity: Quat = .{ 0, 0, 0, 1 };

pub const Pose = struct { position: Vec3 = .{ 0, 0, 0 }, rotation: Quat = identity };
pub const Velocity = struct { linear: Vec3 = .{ 0, 0, 0 }, angular: Vec3 = .{ 0, 0, 0 } };

pub const Body = enum(u32) { world = 0xffffffff, _ };
pub const Joint = enum(u32) { none = 0, _ };

pub const Motion = enum(i32) { static, kinematic, dynamic };
pub const ShapeKind = enum(i32) { box, cylinder, sphere, capsule, hull };

/// One child of a body, placed in the body's frame. Cylinders and capsules lie along local Y.
pub const Shape = extern struct {
    kind: ShapeKind,
    size: Vec3 = .{ 0, 0, 0 },
    position: Vec3 = .{ 0, 0, 0 },
    rotation: Quat = identity,
    density: f32 = 1000,
    /// Overrides density when above 0.
    mass: f32 = 0,
    edge_radius: f32 = 0,
    /// Below 0 uses the body's friction; >= 0 overrides per child shape.
    friction: f32 = -1,
    points: ?[*]const Vec3 = null,
    point_count: u32 = 0,

    pub fn box(half: Vec3) Shape {
        return .{ .kind = .box, .size = half };
    }
    pub fn cylinder(radius: f32, half_height: f32) Shape {
        return .{ .kind = .cylinder, .size = .{ radius, half_height, 0 } };
    }
    pub fn sphere(radius: f32) Shape {
        return .{ .kind = .sphere, .size = .{ radius, 0, 0 } };
    }
    pub fn capsule(radius: f32, half_height: f32) Shape {
        return .{ .kind = .capsule, .size = .{ radius, half_height, 0 } };
    }
    /// The points are read during the call that takes the shape.
    pub fn hull(points: []const Vec3) Shape {
        return .{ .kind = .hull, .points = points.ptr, .point_count = @intCast(points.len) };
    }
    pub fn at(shape: Shape, position: Vec3) Shape {
        var s = shape;
        s.position = position;
        return s;
    }
    pub fn rotated(shape: Shape, rotation: Quat) Shape {
        var s = shape;
        s.rotation = rotation;
        return s;
    }
    pub fn withMass(shape: Shape, mass: f32) Shape {
        var s = shape;
        s.mass = mass;
        return s;
    }
    pub fn withDensity(shape: Shape, density: f32) Shape {
        var s = shape;
        s.density = density;
        return s;
    }
    pub fn withFriction(shape: Shape, friction: f32) Shape {
        var s = shape;
        s.friction = friction;
        return s;
    }
};

pub const BodyDesc = extern struct {
    motion: Motion = .dynamic,
    position: Vec3 = .{ 0, 0, 0 },
    rotation: Quat = identity,
    velocity: Vec3 = .{ 0, 0, 0 },
    angular_velocity: Vec3 = .{ 0, 0, 0 },
    friction: f32 = 0.6,
    restitution: f32 = 0,
    linear_damping: f32 = 0.02,
    angular_damping: f32 = 0.05,
    gravity_factor: f32 = 1,
    user: u64 = 0,
    continuous: bool = false,
};

pub const MotorMode = enum(i32) { off, velocity, position };

pub const Motor = struct {
    mode: MotorMode = .off,
    /// rad/s or m/s for velocity, rad or m for position.
    target: f32 = 0,
    /// Nm for hinges, N for sliders; 0 turns the motor off.
    max_force: f32 = 0,
    /// Position mode only; 0 gives a stiff servo.
    stiffness: f32 = 0,
    damping: f32 = 0,

    pub fn velocity(target: f32, max_force: f32) Motor {
        return .{ .mode = .velocity, .target = target, .max_force = max_force };
    }
    pub fn position(target: f32, max_force: f32) Motor {
        return .{ .mode = .position, .target = target, .max_force = max_force };
    }
};

pub const HingeOptions = struct {
    /// Within -pi..0 and 0..pi; the defaults leave the hinge free.
    min: f32 = -std.math.pi,
    max: f32 = std.math.pi,
    motor: Motor = .{},
    friction: f32 = 0,
    collide: bool = false,
};

pub const SliderOptions = struct {
    min: f32 = -1.0e9,
    max: f32 = 1.0e9,
    motor: Motor = .{},
    friction: f32 = 0,
    collide: bool = false,
};

pub const RopeOptions = struct {
    min: f32 = 0,
    /// Null keeps the current distance.
    max: ?f32 = null,
    stiffness: f32 = 0,
    damping: f32 = 0,
    collide: bool = true,
};

pub const SpringOptions = struct {
    /// N/m
    stiffness: f32,
    /// Ns/m
    damping: f32,
    /// Null keeps the current distance.
    rest_length: ?f32 = null,
    /// Hard stops.
    min: f32 = 0,
    max: f32 = 1.0e9,
    collide: bool = false,
};

const JointKind = enum(i32) { fixed, ball, hinge, slider, distance, spring, gear, rack, belt, axle };

const JointDesc = extern struct {
    kind: JointKind,
    body_a: Body = .world,
    body_b: Body = .world,
    point_a: Vec3 = .{ 0, 0, 0 },
    point_b: Vec3 = .{ 0, 0, 0 },
    axis: Vec3 = .{ 1, 0, 0 },
    min: f32 = 0,
    max: f32 = 0,
    motor: MotorMode = .off,
    target: f32 = 0,
    max_force: f32 = 0,
    stiffness: f32 = 0,
    damping: f32 = 0,
    friction: f32 = 0,
    rest_length: f32 = -1,
    ratio: f32 = 1,
    joint_a: Joint = .none,
    joint_b: Joint = .none,
    collide: bool = false,
};

pub const Hit = extern struct {
    body: Body,
    child: u32,
    point: Vec3,
    /// Out of the hit body.
    normal: Vec3,
    /// Ray: metres along it. Overlap: penetration depth.
    distance: f32,
};

pub const Options = extern struct {
    max_bodies: u32 = 8192,
    /// Worker threads; negative picks a default.
    threads: i32 = -1,
    gravity: Vec3 = .{ 0, -9.81, 0 },
    /// A static floor with its top at y = 0.
    ground: bool = true,
    /// Replaces the floor with a square heightfield, rows along z.
    heights: ?[*]const f32 = null,
    /// Along each side, a multiple of 4.
    samples: u32 = 0,
    spacing: f32 = 1,
    /// x and z of the first sample.
    origin: f32 = 0,
};

const Handle = opaque {};

extern fn phys_world_create(desc: *const Options) ?*Handle;
extern fn phys_world_destroy(world: *Handle) void;
extern fn phys_world_step(world: *Handle, dt: f32, collision_steps: i32) void;
extern fn phys_world_set_gravity(world: *Handle, gravity: *const Vec3) void;
extern fn phys_world_ground(world: *const Handle) Body;
extern fn phys_world_optimize(world: *Handle) void;
extern fn phys_body_create(world: *Handle, desc: *const BodyDesc, shapes: [*]const Shape, count: u32) Body;
extern fn phys_body_set_shapes(world: *Handle, body: Body, shapes: [*]const Shape, count: u32) bool;
extern fn phys_body_destroy(world: *Handle, body: Body) void;
extern fn phys_body_valid(world: *const Handle, body: Body) bool;
extern fn phys_body_get_pose(world: *const Handle, body: Body, position: *Vec3, rotation: *Quat) void;
extern fn phys_body_set_pose(world: *Handle, body: Body, position: *const Vec3, rotation: *const Quat) void;
extern fn phys_body_move_kinematic(world: *Handle, body: Body, position: *const Vec3, rotation: *const Quat, dt: f32) void;
extern fn phys_body_get_velocity(world: *const Handle, body: Body, linear: *Vec3, angular: *Vec3) void;
extern fn phys_body_set_velocity(world: *Handle, body: Body, linear: *const Vec3, angular: *const Vec3) void;
extern fn phys_body_add_force(world: *Handle, body: Body, force: *const Vec3, point: ?*const Vec3) void;
extern fn phys_body_add_torque(world: *Handle, body: Body, torque: *const Vec3) void;
extern fn phys_body_add_impulse(world: *Handle, body: Body, impulse: *const Vec3, point: ?*const Vec3) void;
extern fn phys_body_set_motion(world: *Handle, body: Body, motion: Motion) void;
extern fn phys_body_set_surface(world: *Handle, body: Body, friction: f32, restitution: f32) void;
extern fn phys_body_mass(world: *const Handle, body: Body) f32;
extern fn phys_body_center_of_mass(world: *const Handle, body: Body, position: *Vec3) void;
extern fn phys_body_user(world: *const Handle, body: Body) u64;
extern fn phys_body_sleeping(world: *const Handle, body: Body) bool;
extern fn phys_body_wake(world: *Handle, body: Body) void;
extern fn phys_ignore_pair(world: *Handle, a: Body, b: Body, ignore: bool) void;
extern fn phys_joint_create(world: *Handle, desc: *const JointDesc) Joint;
extern fn phys_joint_destroy(world: *Handle, joint: Joint) void;
extern fn phys_joint_valid(world: *const Handle, joint: Joint) bool;
extern fn phys_joint_set_motor(world: *Handle, joint: Joint, mode: MotorMode, target: f32, max_force: f32) void;
extern fn phys_joint_position(world: *const Handle, joint: Joint) f32;
extern fn phys_joint_speed(world: *const Handle, joint: Joint) f32;
extern fn phys_joint_force(world: *const Handle, joint: Joint) f32;
extern fn phys_joint_torque(world: *const Handle, joint: Joint, torque: *Vec3) void;
extern fn phys_joint_motor_force(world: *const Handle, joint: Joint) f32;
extern fn phys_grab(world: *Handle, body: Body, position: *const Vec3, rotation: *const Quat, max_force: f32, max_torque: f32) void;
extern fn phys_release(world: *Handle, body: Body) void;
extern fn phys_raycast(world: *const Handle, origin: *const Vec3, ray: *const Vec3, ignore: Body, hit: *Hit) bool;
extern fn phys_overlap(world: *const Handle, shape: *const Shape, margin: f32, hits: [*]Hit, capacity: u32) u32;

pub const World = struct {
    handle: *Handle,
    collision_steps: i32 = 2,
    pending: f32 = 0,

    pub fn init(options: Options) error{PhysicsInit}!World {
        return .{ .handle = phys_world_create(&options) orelse return error.PhysicsInit };
    }
    pub fn deinit(w: *World) void {
        phys_world_destroy(w.handle);
    }
    /// One fixed tick of 1/120 s.
    pub fn step(w: *World) void {
        phys_world_step(w.handle, tick, w.collision_steps);
    }

    /// Steps the world by `dt` seconds, choosing enough Jolt substeps to keep each substep <= 1/180 s.
    pub fn stepDt(w: *World, dt: f32) void {
        if (dt <= 0) return;
        const steps: i32 = std.math.clamp(@as(i32, @intFromFloat(@ceil(dt * 180.0))), 1, 4);
        phys_world_step(w.handle, dt, steps);
    }
    /// Runs the ticks that fit into the frame time and returns their number; drops time after a stall.
    pub fn advance(w: *World, dt: f32) u32 {
        w.pending = @min(w.pending + dt, 4 * tick);
        var ticks: u32 = 0;
        // the margin absorbs frame time jitter at exactly 120 Hz
        while (w.pending >= tick * 0.9) : (ticks += 1) {
            w.step();
            w.pending -= tick;
        }
        return ticks;
    }
    pub fn setGravity(w: *World, gravity: Vec3) void {
        phys_world_set_gravity(w.handle, &gravity);
    }
    pub fn ground(w: World) Body {
        return phys_world_ground(w.handle);
    }
    /// Call after creating many bodies, such as after a load.
    pub fn optimize(w: *World) void {
        phys_world_optimize(w.handle);
    }

    pub fn createBody(w: *World, desc: BodyDesc, shapes: []const Shape) error{BadShape}!Body {
        const body = phys_body_create(w.handle, &desc, shapes.ptr, @intCast(shapes.len));
        return if (body == .world) error.BadShape else body;
    }
    /// Replaces the shapes after a weld or a removal; keeps pose, motion and joints.
    pub fn setShapes(w: *World, body: Body, shapes: []const Shape) error{BadShape}!void {
        if (!phys_body_set_shapes(w.handle, body, shapes.ptr, @intCast(shapes.len))) return error.BadShape;
    }
    /// Also destroys the joints on the body.
    pub fn destroyBody(w: *World, body: Body) void {
        phys_body_destroy(w.handle, body);
    }
    pub fn isValid(w: World, body: Body) bool {
        return phys_body_valid(w.handle, body);
    }
    pub fn pose(w: World, body: Body) Pose {
        var p: Pose = .{};
        phys_body_get_pose(w.handle, body, &p.position, &p.rotation);
        return p;
    }
    pub fn setPose(w: *World, body: Body, p: Pose) void {
        phys_body_set_pose(w.handle, body, &p.position, &p.rotation);
    }
    /// Moves a kinematic body so that it arrives after dt, pushing what is in the way.
    pub fn moveKinematic(w: *World, body: Body, p: Pose, dt: f32) void {
        phys_body_move_kinematic(w.handle, body, &p.position, &p.rotation, dt);
    }
    pub fn velocity(w: World, body: Body) Velocity {
        var v: Velocity = .{};
        phys_body_get_velocity(w.handle, body, &v.linear, &v.angular);
        return v;
    }
    pub fn setVelocity(w: *World, body: Body, v: Velocity) void {
        phys_body_set_velocity(w.handle, body, &v.linear, &v.angular);
    }
    /// Lasts for the next tick. A null point means the centre of mass.
    pub fn addForce(w: *World, body: Body, f: Vec3, point: ?Vec3) void {
        phys_body_add_force(w.handle, body, &f, if (point) |*p| p else null);
    }
    pub fn addTorque(w: *World, body: Body, torque: Vec3) void {
        phys_body_add_torque(w.handle, body, &torque);
    }
    pub fn addImpulse(w: *World, body: Body, impulse: Vec3, point: ?Vec3) void {
        phys_body_add_impulse(w.handle, body, &impulse, if (point) |*p| p else null);
    }
    pub fn setMotion(w: *World, body: Body, motion: Motion) void {
        phys_body_set_motion(w.handle, body, motion);
    }
    pub fn setSurface(w: *World, body: Body, friction: f32, restitution: f32) void {
        phys_body_set_surface(w.handle, body, friction, restitution);
    }
    pub fn mass(w: World, body: Body) f32 {
        return phys_body_mass(w.handle, body);
    }
    pub fn centerOfMass(w: World, body: Body) Vec3 {
        var p: Vec3 = undefined;
        phys_body_center_of_mass(w.handle, body, &p);
        return p;
    }
    pub fn user(w: World, body: Body) u64 {
        return phys_body_user(w.handle, body);
    }
    pub fn isSleeping(w: World, body: Body) bool {
        return phys_body_sleeping(w.handle, body);
    }
    pub fn wake(w: *World, body: Body) void {
        phys_body_wake(w.handle, body);
    }
    /// Counted: each `true` needs one `false` to restore collisions.
    pub fn ignorePair(w: *World, a: Body, b: Body, ignore: bool) void {
        phys_ignore_pair(w.handle, a, b, ignore);
    }

    fn join(w: *World, desc: JointDesc) error{BadJoint}!Joint {
        const joint = phys_joint_create(w.handle, &desc);
        return if (joint == .none) error.BadJoint else joint;
    }
    /// Joint anchors and axes are in world space, at the current poses. `a` may be `.world`.
    pub fn fixed(w: *World, a: Body, b: Body) error{BadJoint}!Joint {
        return w.join(.{ .kind = .fixed, .body_a = a, .body_b = b });
    }
    /// Holds the two as they are, so that its force and torque are those at `point`.
    pub fn weld(w: *World, a: Body, b: Body, point: Vec3) error{BadJoint}!Joint {
        return w.join(.{ .kind = .fixed, .body_a = a, .body_b = b, .point_a = point, .target = 1 });
    }
    pub fn jointTorque(w: World, joint: Joint) Vec3 {
        var out: Vec3 = undefined;
        phys_joint_torque(w.handle, joint, &out);
        return out;
    }
    pub fn ball(w: *World, a: Body, b: Body, point: Vec3) error{BadJoint}!Joint {
        return w.join(.{ .kind = .ball, .body_a = a, .body_b = b, .point_a = point });
    }
    /// The angle and motor turn `b` relative to `a`, right-handed about the axis.
    pub fn hinge(w: *World, a: Body, b: Body, point: Vec3, axis: Vec3, o: HingeOptions) error{BadJoint}!Joint {
        return w.join(.{
            .kind = .hinge,
            .body_a = a,
            .body_b = b,
            .point_a = point,
            .axis = axis,
            .min = o.min,
            .max = o.max,
            .motor = o.motor.mode,
            .target = o.motor.target,
            .max_force = o.motor.max_force,
            .stiffness = o.motor.stiffness,
            .damping = o.motor.damping,
            .friction = o.friction,
            .collide = o.collide,
        });
    }
    /// The position moves `b` relative to `a` along the axis.
    pub fn slider(w: *World, a: Body, b: Body, point: Vec3, axis: Vec3, o: SliderOptions) error{BadJoint}!Joint {
        return w.join(.{
            .kind = .slider,
            .body_a = a,
            .body_b = b,
            .point_a = point,
            .axis = axis,
            .min = o.min,
            .max = o.max,
            .motor = o.motor.mode,
            .target = o.motor.target,
            .max_force = o.motor.max_force,
            .stiffness = o.motor.stiffness,
            .damping = o.motor.damping,
            .friction = o.friction,
            .collide = o.collide,
        });
    }
    /// Rope, chain or rod: keeps two anchors between min and max apart.
    pub fn rope(w: *World, a: Body, point_a: Vec3, b: Body, point_b: Vec3, o: RopeOptions) error{BadJoint}!Joint {
        var sum: f32 = 0;
        for (point_a, point_b) |p, q| sum += (p - q) * (p - q);
        return w.join(.{
            .kind = .distance,
            .body_a = a,
            .body_b = b,
            .point_a = point_a,
            .point_b = point_b,
            .min = o.min,
            .max = o.max orelse @sqrt(sum),
            .stiffness = o.stiffness,
            .damping = o.damping,
            .collide = o.collide,
        });
    }
    /// Spring-damper between two anchors, for springs and struts.
    pub fn spring(w: *World, a: Body, point_a: Vec3, b: Body, point_b: Vec3, o: SpringOptions) error{BadJoint}!Joint {
        return w.join(.{
            .kind = .spring,
            .body_a = a,
            .body_b = b,
            .point_a = point_a,
            .point_b = point_b,
            .stiffness = o.stiffness,
            .damping = o.damping,
            .rest_length = o.rest_length orelse -1,
            .min = o.min,
            .max = o.max,
            .collide = o.collide,
        });
    }
    /// A hinge with play: `b` also slides between `min` and `max` along the axis, shifts by `play` and tilts by `tilt`.
    pub fn axle(w: *World, a: Body, b: Body, point: Vec3, axis: Vec3, o: struct { min: f32, max: f32, play: f32, tilt: f32, friction: f32 }) error{BadJoint}!Joint {
        return w.join(.{ .kind = .axle, .body_a = a, .body_b = b, .point_a = point, .axis = axis, .min = o.min, .max = o.max, .ratio = o.play, .target = o.tilt, .friction = o.friction });
    }
    /// Couples two hinges as a gear does, but slips once the torque on `a` reaches `max_torque`.
    pub fn belt(w: *World, a: Joint, b: Joint, ratio: f32, max_torque: f32) error{BadJoint}!Joint {
        return w.join(.{ .kind = .belt, .joint_a = a, .joint_b = b, .ratio = ratio, .max_force = max_torque });
    }
    /// The moving body of hinge `b` turns `ratio` times as fast as that of hinge `a`; meshed gears are negative.
    pub fn gear(w: *World, a: Joint, b: Joint, ratio: f32) error{BadJoint}!Joint {
        return w.join(.{ .kind = .gear, .joint_a = a, .joint_b = b, .ratio = ratio });
    }
    /// The slider moves `metres_per_radian` for each radian of the pinion hinge.
    pub fn rack(w: *World, pinion: Joint, slide: Joint, metres_per_radian: f32) error{BadJoint}!Joint {
        return w.join(.{ .kind = .rack, .joint_a = pinion, .joint_b = slide, .ratio = metres_per_radian });
    }
    pub fn destroyJoint(w: *World, joint: Joint) void {
        phys_joint_destroy(w.handle, joint);
    }
    pub fn isJointValid(w: World, joint: Joint) bool {
        return phys_joint_valid(w.handle, joint);
    }
    pub fn setMotor(w: *World, joint: Joint, mode: MotorMode, target: f32, max_force: f32) void {
        phys_joint_set_motor(w.handle, joint, mode, target, max_force);
    }
    /// Hinge angle, slider position, or rope and spring length.
    pub fn jointPosition(w: World, joint: Joint) f32 {
        return phys_joint_position(w.handle, joint);
    }
    pub fn jointSpeed(w: World, joint: Joint) f32 {
        return phys_joint_speed(w.handle, joint);
    }
    /// Newtons that held the joint in the last tick (Nm for a gear); compare with a breaking strength.
    pub fn jointForce(w: World, joint: Joint) f32 {
        return phys_joint_force(w.handle, joint);
    }
    /// Signed load on a hinge (Nm) or slider (N) motor.
    pub fn motorForce(w: World, joint: Joint) f32 {
        return phys_joint_motor_force(w.handle, joint);
    }

    /// Pulls a dynamic body towards the pose with limited force until released; call again to move the target.
    pub fn grab(w: *World, body: Body, target: Pose, max_force: f32, max_torque: f32) void {
        phys_grab(w.handle, body, &target.position, &target.rotation, max_force, max_torque);
    }
    pub fn release(w: *World, body: Body) void {
        phys_release(w.handle, body);
    }

    /// Closest hit from origin to origin + ray.
    pub fn raycast(w: World, origin: Vec3, ray: Vec3, ignore: Body) ?Hit {
        var hit: Hit = undefined;
        return if (phys_raycast(w.handle, &origin, &ray, ignore, &hit)) hit else null;
    }
    /// Children within `margin` of the shape, deepest first; its position and rotation are in world space.
    pub fn overlap(w: World, shape: Shape, margin: f32, hits: []Hit) []Hit {
        return hits[0..phys_overlap(w.handle, &shape, margin, hits.ptr, @intCast(hits.len))];
    }
    pub fn overlapPoint(w: World, point: Vec3, hits: []Hit) []Hit {
        return w.overlap(Shape.sphere(0.001).at(point), 0, hits);
    }
};

const testing = std.testing;
const near = testing.expectApproxEqAbs;
const half_turn: f32 = std.math.sqrt1_2;
/// Turns a cylinder's axis from Y to X.
const along_x: Quat = .{ 0, 0, -half_turn, half_turn };

fn run(w: *World, seconds: f32) void {
    for (0..@intFromFloat(seconds / tick)) |_| w.step();
}

fn crate(w: *World, position: Vec3, half: f32) !Body {
    return w.createBody(.{ .position = position }, &.{Shape.box(@splat(half))});
}

test "a stack comes to rest" {
    var w = try World.init(.{});
    defer w.deinit();
    var boxes: [8]Body = undefined;
    for (&boxes, 0..) |*b, i| b.* = try crate(&w, .{ 0, 0.25 + 0.51 * @as(f32, @floatFromInt(i)), 0 }, 0.25);
    run(&w, 4);
    for (boxes, 0..) |b, i| {
        const p = w.pose(b).position;
        try near(0.25 + 0.5 * @as(f32, @floatFromInt(i)), p[1], 0.05);
        try near(0, p[0], 0.05);
        try testing.expect(w.isSleeping(b));
    }
}

test "welding adds mass and keeps the pose and joints" {
    var w = try World.init(.{});
    defer w.deinit();
    const parts = [_]Shape{
        Shape.box(.{ 0.5, 0.1, 0.1 }).withMass(3),
        Shape.sphere(0.2).at(.{ 1, 0, 0 }).withMass(2),
        Shape.cylinder(0.1, 0.5).at(.{ -1, 0, 0 }).withDensity(500),
    };
    const cylinder_mass = 500.0 * std.math.pi * 0.01 * 1.0;
    const body = try w.createBody(.{ .position = .{ 0, 3, 0 }, .gravity_factor = 0 }, parts[0..1]);
    try near(3, w.mass(body), 0.01);
    const pin = try w.ball(.world, body, .{ -0.5, 3, 0 });
    try w.setShapes(body, &parts);
    try near(5 + cylinder_mass, w.mass(body), 0.05);
    run(&w, 1);
    for (w.pose(body).position, [3]f32{ 0, 3, 0 }) |got, want| try near(want, got, 0.01);
    w.destroyBody(body);
    try testing.expect(!w.isJointValid(pin));
    try testing.expect(!w.isValid(body));
}

test "a welded body spins on without a velocity jump" {
    var w = try World.init(.{ .ground = false, .gravity = .{ 0, 0, 0 } });
    defer w.deinit();
    const parts = [_]Shape{ Shape.box(@splat(0.1)), Shape.box(@splat(0.1)).at(.{ 1, 0, 0 }) };
    const body = try w.createBody(.{ .angular_velocity = .{ 0, 2, 0 }, .angular_damping = 0, .linear_damping = 0 }, parts[0..1]);
    try w.setShapes(body, &parts);
    try near(-1, w.velocity(body).linear[2], 0.001);
}

const Cart = struct { chassis: Body, wheels: [4]Body, hinges: [4]Joint };

fn cart(w: *World, at: Vec3, drive: Motor) !Cart {
    var c: Cart = undefined;
    c.chassis = try w.createBody(.{ .position = .{ at[0], at[1] + 0.35, at[2] } }, &.{
        Shape.box(.{ 0.4, 0.1, 0.8 }).withMass(80),
    });
    for ([4][2]f32{ .{ -0.55, -0.6 }, .{ 0.55, -0.6 }, .{ -0.55, 0.6 }, .{ 0.55, 0.6 } }, &c.wheels, &c.hinges, 0..) |xz, *wheel, *hinge, i| {
        const p: Vec3 = .{ at[0] + xz[0], at[1] + 0.3, at[2] + xz[1] };
        wheel.* = try w.createBody(.{ .position = p, .rotation = along_x, .friction = 1.2 }, &.{
            Shape.cylinder(0.3, 0.1).withMass(12),
        });
        hinge.* = try w.hinge(c.chassis, wheel.*, p, .{ 1, 0, 0 }, .{ .motor = if (i >= 2) drive else .{} });
    }
    return c;
}

test "a cart with motor hinges drives straight" {
    var w = try World.init(.{});
    defer w.deinit();
    const c = try cart(&w, .{ 0, 0, 0 }, .{});
    run(&w, 1);
    for (c.hinges[2..]) |h| w.setMotor(h, .velocity, -10, 200);
    run(&w, 3);
    const p = w.pose(c.chassis).position;
    // -10 rad/s on 0.3 m wheels is 3 m/s towards -Z
    try testing.expect(p[2] < -6 and p[2] > -9.5);
    try near(0, p[0], 0.1);
    try near(-3, w.velocity(c.chassis).linear[2], 0.2);
    try near(-10, w.jointSpeed(c.hinges[2]), 0.3);
    try near(0.35, p[1], 0.03);
    for (c.wheels) |wheel| try near(0.3, w.pose(wheel).position[1], 0.015);
}

test "a wheel rolls down a ramp in a straight line and smoothly" {
    var w = try World.init(.{});
    defer w.deinit();
    const angle = 0.2;
    const tilt: Quat = .{ @sin(angle / 2.0), 0, 0, @cos(angle / 2.0) };
    // the far end towards -Z is high
    _ = try w.createBody(.{ .motion = .static, .position = .{ 0, 1, 0 }, .rotation = tilt }, &.{Shape.box(.{ 2, 0.1, 6 })});
    const start: Vec3 = .{ 0, 1 + 3 * @sin(angle) + 0.41 / @cos(angle), -3 * @cos(angle) };
    const wheel = try w.createBody(.{ .position = start, .rotation = along_x, .friction = 1 }, &.{Shape.cylinder(0.3, 0.1)});
    var last: f32 = 0;
    for (0..180) |i| {
        w.step();
        const v = w.velocity(wheel).linear;
        if (i > 30) try testing.expect(v[2] > last - 0.02);
        last = v[2];
    }
    try near(0, w.pose(wheel).position[0], 0.05);
    try testing.expect(last > 1.5);
    // rolling, not sliding: speed is spin times radius
    try near(last, w.velocity(wheel).angular[0] * 0.3 * @cos(angle), 0.15);
}

test "a cart climbs a ramp" {
    var w = try World.init(.{});
    defer w.deinit();
    const angle = 0.15;
    const tilt: Quat = .{ @sin(angle / 2.0), 0, 0, @cos(angle / 2.0) };
    _ = try w.createBody(.{ .motion = .static, .position = .{ 0, 4 * @sin(angle) - 0.1, -5.5 }, .rotation = tilt }, &.{
        Shape.box(.{ 2, 0.1, 4 }),
    });
    const c = try cart(&w, .{ 0, 0.01, 0 }, .velocity(-10, 300));
    run(&w, 2.5);
    try testing.expect(w.pose(c.chassis).position[1] > 0.7);
}

test "springs and slider struts settle at the expected length" {
    var w = try World.init(.{});
    defer w.deinit();
    const hung = try w.createBody(.{ .position = .{ 0, 3, 0 } }, &.{Shape.box(@splat(0.1)).withMass(10)});
    const spring = try w.spring(.world, .{ 0, 4, 0 }, hung, .{ 0, 3, 0 }, .{ .stiffness = 500, .damping = 60 });
    const strut = try w.createBody(.{ .position = .{ 3, 3, 0 } }, &.{Shape.box(@splat(0.1)).withMass(10)});
    const slide = try w.slider(.world, strut, .{ 3, 3, 0 }, .{ 0, 1, 0 }, .{
        .min = -0.5,
        .max = 0.5,
        .motor = .{ .mode = .position, .max_force = 10000, .stiffness = 1000, .damping = 150 },
    });
    run(&w, 5);
    try near(1 + 10 * 9.81 / 500.0, w.jointPosition(spring), 0.02);
    try near(10 * 9.81, w.jointForce(spring), 3);
    try near(-10 * 9.81 / 1000.0, w.jointPosition(slide), 0.01);
}

test "a rope holds its length" {
    var w = try World.init(.{});
    defer w.deinit();
    const b = try crate(&w, .{ 1, 3, 0 }, 0.1);
    const rope = try w.rope(.world, .{ 0, 3, 0 }, b, .{ 1, 3, 0 }, .{});
    run(&w, 1);
    try testing.expect(w.jointPosition(rope) < 1.02);
}

fn wheelAt(w: *World, x: f32) !struct { Body, Joint } {
    const body = try w.createBody(.{ .position = .{ x, 2, 0 }, .rotation = along_x }, &.{Shape.cylinder(0.3, 0.05)});
    return .{ body, try w.hinge(.world, body, .{ x, 2, 0 }, .{ 1, 0, 0 }, .{}) };
}

test "gears hold their ratio" {
    for ([_]f32{ -2, -0.5, 3, -0.37 }) |ratio| {
        var w = try World.init(.{});
        defer w.deinit();
        const driver, const a = try wheelAt(&w, 0);
        const driven, const b = try wheelAt(&w, 1);
        const gear = try w.gear(a, b, ratio);
        w.setMotor(a, .velocity, 4, 500);
        run(&w, 3);
        try near(4, w.velocity(driver).angular[0], 0.05);
        try near(4 * ratio, w.velocity(driven).angular[0], 0.1);
        w.destroyJoint(a);
        try testing.expect(!w.isJointValid(gear));
    }
}

test "a rack follows its pinion" {
    var w = try World.init(.{});
    defer w.deinit();
    _, const pinion = try wheelAt(&w, 0);
    const bar = try crate(&w, .{ 0, 1, 0 }, 0.1);
    const slide = try w.slider(.world, bar, .{ 0, 1, 0 }, .{ 0, 0, 1 }, .{ .min = -5, .max = 5 });
    _ = try w.rack(pinion, slide, 0.3);
    w.setMotor(pinion, .velocity, 2, 500);
    run(&w, 2);
    try near(0.6, w.jointSpeed(slide), 0.03);
    try near(1.2, w.jointPosition(slide), 0.1);
}

test "hinge limits and servo" {
    var w = try World.init(.{});
    defer w.deinit();
    const arm = try w.createBody(.{ .position = .{ 0.5, 2, 0 } }, &.{Shape.box(.{ 0.5, 0.05, 0.05 })});
    const h = try w.hinge(.world, arm, .{ 0, 2, 0 }, .{ 0, 0, 1 }, .{ .min = -0.5, .max = 1.5 });
    run(&w, 2);
    try near(-0.5, w.jointPosition(h), 0.03);
    w.setMotor(h, .position, 1, 500);
    run(&w, 2);
    try near(1, w.jointPosition(h), 0.05);
}

test "ray and overlap report the child" {
    var w = try World.init(.{});
    defer w.deinit();
    var parts: [12]Shape = undefined;
    for (&parts, 0..) |*p, i| p.* = Shape.box(@splat(0.2)).at(.{ @floatFromInt(i), 0, 0 });
    const body = try w.createBody(.{ .motion = .static, .position = .{ 0, 1, 0 } }, &parts);
    for (0..parts.len) |i| {
        const x: f32 = @floatFromInt(i);
        const hit = w.raycast(.{ x, 3, 0 }, .{ 0, -10, 0 }, .world).?;
        try testing.expectEqual(body, hit.body);
        try testing.expectEqual(@as(u32, @intCast(i)), hit.child);
        try near(1.2, hit.point[1], 0.001);
        try near(1.8, hit.distance, 0.001);
        try near(1, hit.normal[1], 0.001);
        var hits: [4]Hit = undefined;
        const found = w.overlap(Shape.sphere(0.1).at(.{ x, 1.25, 0 }), 0, &hits);
        try testing.expectEqual(1, found.len);
        try testing.expectEqual(@as(u32, @intCast(i)), found[0].child);
        try near(1, found[0].normal[1], 0.01);
    }
    var hits: [4]Hit = undefined;
    try testing.expectEqual(1, w.overlapPoint(.{ 3, 1, 0 }, &hits).len);
    try testing.expectEqual(0, w.overlapPoint(.{ 3.5, 1, 0 }, &hits).len);
    try testing.expectEqual(w.ground(), w.raycast(.{ 0.5, 1, 0 }, .{ 0, -5, 0 }, .world).?.body);
}

test "joined bodies pass through each other until the joint goes" {
    var w = try World.init(.{});
    defer w.deinit();
    const a = try crate(&w, .{ 0, 0.5, 0 }, 0.5);
    const b = try crate(&w, .{ 0.2, 0.5, 0 }, 0.5);
    const j = try w.ball(a, b, .{ 0.1, 0.5, 0 });
    run(&w, 1);
    try near(0.2, w.pose(b).position[0] - w.pose(a).position[0], 0.01);
    w.destroyJoint(j);
    run(&w, 1);
    try testing.expect(@abs(w.pose(b).position[0] - w.pose(a).position[0]) > 0.9);
}

test "a grab carries a body with limited force" {
    var w = try World.init(.{});
    defer w.deinit();
    const parts = [_]Shape{ Shape.box(@splat(0.1)).withMass(5), Shape.box(@splat(0.1)).at(.{ 0.4, 0, 0 }).withMass(1) };
    const b = try w.createBody(.{ .position = .{ 0, 0.1, 0 } }, &parts);
    const target: Pose = .{ .position = .{ 0.5, 1.5, -0.5 }, .rotation = .{ 0, half_turn, 0, half_turn } };
    w.grab(b, target, 500, 100);
    run(&w, 1.5);
    const p = w.pose(b);
    for (p.position, target.position) |got, want| try near(want, got, 0.03);
    try near(half_turn, @abs(p.rotation[1]), 0.03);
    w.grab(b, target, 30, 100);
    run(&w, 1);
    try testing.expect(w.pose(b).position[1] < 0.3);
    w.release(b);
}

test "static and dynamic switch" {
    var w = try World.init(.{});
    defer w.deinit();
    const b = try w.createBody(.{ .motion = .static, .position = .{ 0, 2, 0 } }, &.{Shape.box(@splat(0.2))});
    run(&w, 0.5);
    try near(2, w.pose(b).position[1], 0.001);
    w.setMotion(b, .dynamic);
    run(&w, 1.5);
    try near(0.2, w.pose(b).position[1], 0.02);
    w.setMotion(b, .static);
    run(&w, 0.5);
    try near(0.2, w.pose(b).position[1], 0.02);
}

test "a convex hull rests on a face" {
    var w = try World.init(.{});
    defer w.deinit();
    const wedge = [_]Vec3{ .{ -1, 0, -1 }, .{ 1, 0, -1 }, .{ -1, 0, 1 }, .{ 1, 0, 1 }, .{ -1, 1, -1 }, .{ 1, 1, -1 } };
    const b = try w.createBody(.{ .position = .{ 0, 0.2, 0 } }, &.{Shape.hull(&wedge)});
    run(&w, 2);
    try near(0, w.pose(b).position[1], 0.03);
    var hits: [4]Hit = undefined;
    // the wedge spans 0..1 above its origin, so only the first of these reaches down to it
    try testing.expectEqual(1, w.overlap(Shape.hull(&wedge).at(.{ 0, 0.9, 0 }).rotated(identity), -0.01, &hits).len);
    try testing.expectEqual(0, w.overlap(Shape.hull(&wedge).at(.{ 0, 1.2, 0 }), 0, &hits).len);
    try testing.expectError(error.BadShape, w.createBody(.{}, &.{Shape.box(.{ 0, 1, 1 })}));
}

/// 60 carts: 300 bodies, 240 hinges.
fn crowd(w: *World, chassis: []Body) !void {
    for (chassis, 0..) |*b, i| {
        const at: Vec3 = .{ @floatFromInt(2 * (i % 10)), 0, @floatFromInt(3 * (i / 10)) };
        b.* = (try cart(w, at, .velocity(if (i % 2 == 0) -6 else 6, 100))).chassis;
    }
    w.optimize();
}

extern fn clock_gettime_nsec_np(clock: c_int) u64;

test "300 bodies are deterministic and fast enough" {
    var poses: [2][60]Pose = undefined;
    for (&poses) |*out| {
        var w = try World.init(.{});
        defer w.deinit();
        var chassis: [60]Body = undefined;
        try crowd(&w, &chassis);
        var total: u64 = 0;
        var worst: u64 = 0;
        for (0..360) |_| {
            const start = clock_gettime_nsec_np(8);
            w.step();
            const took = clock_gettime_nsec_np(8) - start;
            total += took;
            worst = @max(worst, took);
        }
        for (chassis, out) |b, *p| p.* = w.pose(b);
        const mean = @as(f64, @floatFromInt(total)) / 360.0 / 1.0e6;
        std.debug.print("physics, 300 bodies and 240 joints: {d:.2} ms per tick, worst {d:.2} ms\n", .{ mean, @as(f64, @floatFromInt(worst)) / 1.0e6 });
        // loose: a shared machine must not fail the build
        try testing.expect(mean < 8);
    }
    try testing.expectEqualDeep(poses[0], poses[1]);
}
