// C interface to Jolt Physics; src/phys.zig mirrors these declarations.
#pragma once
#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define PHYS_API __attribute__((visibility("default")))
#define PHYS_NO_BODY 0xffffffffu

typedef struct PhysWorld PhysWorld;

typedef enum { PHYS_BOX, PHYS_CYLINDER, PHYS_SPHERE, PHYS_CAPSULE, PHYS_HULL } PhysShapeKind;
typedef enum { PHYS_STATIC, PHYS_KINEMATIC, PHYS_DYNAMIC } PhysMotion;
typedef enum {
    PHYS_FIXED, PHYS_BALL, PHYS_HINGE, PHYS_SLIDER, PHYS_DISTANCE, PHYS_SPRING, PHYS_GEAR, PHYS_RACK, PHYS_BELT,
    // point_a and axis: slides between min and max, turns freely; ratio is radial play (m), target tilt play (rad)
    PHYS_AXLE
} PhysJointKind;
typedef enum { PHYS_MOTOR_OFF, PHYS_MOTOR_VELOCITY, PHYS_MOTOR_POSITION } PhysMotorMode;

typedef struct {
    uint32_t max_bodies;
    int32_t threads;       // worker threads, negative picks a default
    float gravity[3];
    bool ground;
    const float *heights;  // if set, the ground is this square heightfield, not a floor; rows along z
    uint32_t samples;      // along each side, a multiple of 4
    float spacing;
    float origin;          // x and z of the first sample
} PhysWorldDesc;

typedef struct {
    int32_t kind;
    float size[3];         // box: half extents; cylinder, capsule: radius, half height (along Y); sphere: radius
    float position[3];
    float rotation[4];
    float density;         // kg/m3
    float mass;            // kg, overrides density when above 0
    float edge_radius;     // rounding of box, cylinder and hull edges, 0 picks one
    float friction;        // below 0 uses the body's friction; >= 0 overrides per child shape
    const float *points;   // hull: xyz triples
    uint32_t point_count;
} PhysShape;

typedef struct {
    int32_t motion;
    float position[3];
    float rotation[4];
    float velocity[3];
    float angular_velocity[3];
    float friction;
    float restitution;
    float linear_damping;
    float angular_damping;
    float gravity_factor;
    uint64_t user;
    bool continuous;       // swept collision for small fast bodies
} PhysBodyDesc;

typedef struct {
    int32_t kind;
    uint32_t body_a;       // PHYS_NO_BODY is the world
    uint32_t body_b;
    float point_a[3];      // world space anchor, hinge and slider use only this one
    float point_b[3];
    float axis[3];
    float min;             // hinge: radians, slider: metres, distance: metres, spring: hard stops
    float max;
    int32_t motor;
    float target;
    float max_force;       // N, or Nm for hinges; belt: Nm on joint_a before it slips
    float stiffness;
    float damping;
    float friction;        // N or Nm while the motor is off
    float rest_length;     // spring, below 0 keeps the current length
    float ratio;           // gear, belt: speed of b per speed of a; rack: metres per radian
    uint32_t joint_a;      // gear, belt: two hinges; rack: hinge then slider
    uint32_t joint_b;
    bool collide;          // whether the joined bodies still collide
} PhysJointDesc;

typedef struct {
    uint32_t body;
    uint32_t child;
    float point[3];
    float normal[3];
    float distance;        // ray: metres along it; overlap: penetration depth
} PhysHit;

PHYS_API PhysWorld *phys_world_create(const PhysWorldDesc *desc);
PHYS_API void phys_world_destroy(PhysWorld *world);
PHYS_API void phys_world_step(PhysWorld *world, float dt, int32_t collision_steps);
PHYS_API void phys_world_set_gravity(PhysWorld *world, const float gravity[3]);
PHYS_API uint32_t phys_world_ground(const PhysWorld *world);
PHYS_API void phys_world_optimize(PhysWorld *world);

PHYS_API uint32_t phys_body_create(PhysWorld *world, const PhysBodyDesc *desc, const PhysShape *shapes, uint32_t count);
PHYS_API bool phys_body_set_shapes(PhysWorld *world, uint32_t body, const PhysShape *shapes, uint32_t count);
PHYS_API void phys_body_destroy(PhysWorld *world, uint32_t body);
PHYS_API bool phys_body_valid(const PhysWorld *world, uint32_t body);
PHYS_API void phys_body_get_pose(const PhysWorld *world, uint32_t body, float position[3], float rotation[4]);
PHYS_API void phys_body_set_pose(PhysWorld *world, uint32_t body, const float position[3], const float rotation[4]);
PHYS_API void phys_body_move_kinematic(PhysWorld *world, uint32_t body, const float position[3], const float rotation[4], float dt);
PHYS_API void phys_body_get_velocity(const PhysWorld *world, uint32_t body, float linear[3], float angular[3]);
PHYS_API void phys_body_set_velocity(PhysWorld *world, uint32_t body, const float linear[3], const float angular[3]);
PHYS_API void phys_body_add_force(PhysWorld *world, uint32_t body, const float force[3], const float *point);
PHYS_API void phys_body_add_torque(PhysWorld *world, uint32_t body, const float torque[3]);
PHYS_API void phys_body_add_impulse(PhysWorld *world, uint32_t body, const float impulse[3], const float *point);
PHYS_API void phys_body_set_motion(PhysWorld *world, uint32_t body, int32_t motion);
PHYS_API void phys_body_set_surface(PhysWorld *world, uint32_t body, float friction, float restitution);
PHYS_API float phys_body_mass(const PhysWorld *world, uint32_t body);
PHYS_API void phys_body_center_of_mass(const PhysWorld *world, uint32_t body, float position[3]);
PHYS_API uint64_t phys_body_user(const PhysWorld *world, uint32_t body);
PHYS_API bool phys_body_sleeping(const PhysWorld *world, uint32_t body);
PHYS_API void phys_body_wake(PhysWorld *world, uint32_t body);

PHYS_API void phys_ignore_pair(PhysWorld *world, uint32_t a, uint32_t b, bool ignore);

PHYS_API uint32_t phys_joint_create(PhysWorld *world, const PhysJointDesc *desc);
PHYS_API void phys_joint_destroy(PhysWorld *world, uint32_t joint);
PHYS_API bool phys_joint_valid(const PhysWorld *world, uint32_t joint);
PHYS_API void phys_joint_set_motor(PhysWorld *world, uint32_t joint, int32_t mode, float target, float max_force);
PHYS_API float phys_joint_position(const PhysWorld *world, uint32_t joint);
PHYS_API float phys_joint_speed(const PhysWorld *world, uint32_t joint);
PHYS_API float phys_joint_force(const PhysWorld *world, uint32_t joint);
PHYS_API void phys_joint_torque(const PhysWorld *world, uint32_t joint, float torque[3]);
PHYS_API float phys_joint_motor_force(const PhysWorld *world, uint32_t joint);

PHYS_API void phys_grab(PhysWorld *world, uint32_t body, const float position[3], const float rotation[4], float max_force, float max_torque);
PHYS_API void phys_release(PhysWorld *world, uint32_t body);

PHYS_API bool phys_raycast(const PhysWorld *world, const float origin[3], const float ray[3], uint32_t ignore, PhysHit *hit);
PHYS_API uint32_t phys_overlap(const PhysWorld *world, const PhysShape *shape, float margin, PhysHit *hits, uint32_t capacity);

#ifdef __cplusplus
}
#endif
