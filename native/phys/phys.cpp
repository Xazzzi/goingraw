#include "phys.h"

#include <Jolt/Jolt.h>

#include <Jolt/Core/Factory.h>
#include <Jolt/Core/JobSystemThreadPool.h>
#include <Jolt/Core/TempAllocator.h>
#include <Jolt/Physics/Body/BodyCreationSettings.h>
#include <Jolt/Physics/Collision/CastResult.h>
#include <Jolt/Physics/Collision/CollideShape.h>
#include <Jolt/Physics/Collision/CollisionCollectorImpl.h>
#include <Jolt/Physics/Collision/GroupFilter.h>
#include <Jolt/Physics/Collision/NarrowPhaseQuery.h>
#include <Jolt/Physics/Collision/PhysicsMaterial.h>
#include <Jolt/Physics/Collision/RayCast.h>
#include <Jolt/Physics/Collision/Shape/BoxShape.h>
#include <Jolt/Physics/Collision/Shape/CapsuleShape.h>
#include <Jolt/Physics/Collision/Shape/ConvexHullShape.h>
#include <Jolt/Physics/Collision/Shape/CylinderShape.h>
#include <Jolt/Physics/Collision/Shape/HeightFieldShape.h>
#include <Jolt/Physics/Collision/Shape/SphereShape.h>
#include <Jolt/Physics/Collision/Shape/StaticCompoundShape.h>
#include <Jolt/Physics/Constraints/DistanceConstraint.h>
#include <Jolt/Physics/Constraints/FixedConstraint.h>
#include <Jolt/Physics/Constraints/GearConstraint.h>
#include <Jolt/Physics/Constraints/HingeConstraint.h>
#include <Jolt/Physics/Constraints/PointConstraint.h>
#include <Jolt/Physics/Constraints/RackAndPinionConstraint.h>
#include <Jolt/Physics/Constraints/SixDOFConstraint.h>
#include <Jolt/Physics/Constraints/SliderConstraint.h>
#include <Jolt/Physics/PhysicsSystem.h>
#include <Jolt/RegisterTypes.h>

#include <algorithm>
#include <cmath>
#include <map>
#include <thread>
#include <unordered_map>
#include <vector>

using namespace JPH;

namespace {

constexpr ObjectLayer kStill = 0;
constexpr ObjectLayer kMoving = 1;

struct BroadPhaseLayers final : BroadPhaseLayerInterface {
    uint GetNumBroadPhaseLayers() const override { return 2; }
    BroadPhaseLayer GetBroadPhaseLayer(ObjectLayer layer) const override { return BroadPhaseLayer(uint8(layer)); }
};
struct ObjectVsBroadPhase final : ObjectVsBroadPhaseLayerFilter {
    bool ShouldCollide(ObjectLayer layer, BroadPhaseLayer other) const override {
        return layer == kMoving || other == BroadPhaseLayer(kMoving);
    }
};
struct ObjectPairs final : ObjectLayerPairFilter {
    bool ShouldCollide(ObjectLayer a, ObjectLayer b) const override { return a == kMoving || b == kMoving; }
};

uint64 pair_key(uint32 a, uint32 b) {
    uint32 i = BodyID(a).GetIndex(), j = BodyID(b).GetIndex();
    return (uint64(std::min(i, j)) << 32) | std::max(i, j);
}

// Read only while the simulation runs.
struct JointFilter final : GroupFilter {
    std::unordered_map<uint64, int> ignored;
    bool CanCollide(const CollisionGroup &a, const CollisionGroup &b) const override {
        if (ignored.empty()) return true;
        uint64 i = a.GetSubGroupID(), j = b.GetSubGroupID();
        return ignored.find((std::min(i, j) << 32) | std::max(i, j)) == ignored.end();
    }
};

// A gear that gives way: it carries at most a set torque on body 1 and then lets the speeds differ.
class BeltConstraint final : public TwoBodyConstraint {
public:
    BeltConstraint(Body &a, Body &b, Vec3 axis_a, Vec3 axis_b, float ratio, float max_torque)
        : TwoBodyConstraint(a, b, Settings()), local_a(a.GetRotation().Conjugated() * axis_a),
          local_b(b.GetRotation().Conjugated() * axis_b), ratio(ratio), max_torque(max_torque) {}

    float total() const { return lambda; }

    EConstraintSubType GetSubType() const override { return EConstraintSubType::User1; }
    void NotifyShapeChanged(const BodyID &, Vec3Arg) override {}
    void ResetWarmStart() override { lambda = 0; }
    void SetupVelocityConstraint(float) override {
        a = mBody1->GetRotation() * local_a;
        b = mBody2->GetRotation() * local_b;
        inv_a = inverse_inertia(*mBody1, a);
        inv_b = ratio * inverse_inertia(*mBody2, b);
        float k = a.Dot(inv_a) + ratio * b.Dot(inv_b);
        mass = k > FLT_MIN ? 1.0f / k : 0.0f;
        if (mass == 0) lambda = 0;
    }
    void WarmStartVelocityConstraint(float share) override {
        lambda *= share;
        apply(lambda);
    }
    bool SolveVelocityConstraint(float dt) override {
        float speed = a.Dot(mBody1->GetAngularVelocity()) + ratio * b.Dot(mBody2->GetAngularVelocity());
        float next = std::clamp(lambda - mass * speed, -max_torque * dt, max_torque * dt);
        float step = next - lambda;
        lambda = next;
        apply(step);
        return step != 0;
    }
    bool SolvePositionConstraint(float, float) override { return false; }
#ifdef JPH_DEBUG_RENDERER
    void DrawConstraint(DebugRenderer *) const override {}
#endif
    Ref<ConstraintSettings> GetConstraintSettings() const override { return nullptr; }
    Mat44 GetConstraintToBody1Matrix() const override { return frame(local_a); }
    Mat44 GetConstraintToBody2Matrix() const override { return frame(local_b); }

private:
    struct Settings final : TwoBodyConstraintSettings {
        TwoBodyConstraint *Create(Body &, Body &) const override { return nullptr; }
    };
    static Mat44 frame(Vec3 axis) {
        Vec3 side = axis.GetNormalizedPerpendicular();
        return Mat44(Vec4(axis, 0), Vec4(side, 0), Vec4(axis.Cross(side), 0), Vec4(0, 0, 0, 1));
    }
    static Vec3 inverse_inertia(const Body &body, Vec3 axis) {
        return body.IsDynamic() ? body.GetMotionProperties()->MultiplyWorldSpaceInverseInertiaByVector(body.GetRotation(), axis) : Vec3::sZero();
    }
    void apply(float impulse) {
        if (mBody1->IsDynamic()) mBody1->GetMotionProperties()->AddAngularVelocityStep(impulse * inv_a);
        if (mBody2->IsDynamic()) mBody2->GetMotionProperties()->AddAngularVelocityStep(impulse * inv_b);
    }

    Vec3 local_a, local_b, a, b, inv_a, inv_b;
    float ratio, max_torque, mass = 0, lambda = 0;
};

struct Joint {
    int kind;
    uint32 a, b;
    bool collide;
    Ref<Constraint> main;
    Ref<Constraint> stops;
};

struct Grab {
    Vec3 position;
    Quat rotation;
    float max_force, max_torque;
};

void init_jolt() {
    static const bool done = [] {
        RegisterDefaultAllocator();
        Factory::sInstance = new Factory();
        RegisterTypes();
        return true;
    }();
    (void)done;
}

Vec3 vec(const float *v) { return Vec3(v[0], v[1], v[2]); }
Quat quat(const float *q) {
    Quat r(q[0], q[1], q[2], q[3]);
    return r.LengthSq() > 1.0e-6f ? r.Normalized() : Quat::sIdentity();
}
void store(Vec3Arg v, float *out) { out[0] = v.GetX(), out[1] = v.GetY(), out[2] = v.GetZ(); }

struct ChildMaterial final : PhysicsMaterial {
    float friction;
    explicit ChildMaterial(float f) : friction(f) {}
};

float subshape_friction(const Body &body, const SubShapeID &sub) {
    const PhysicsMaterial *mat = body.GetShape()->GetMaterial(sub);
    if (mat != nullptr && mat != PhysicsMaterial::sDefault) {
        return static_cast<const ChildMaterial *>(mat)->friction;
    }
    return body.GetFriction();
}

float combine_friction(const Body &b1, const SubShapeID &sub1, const Body &b2, const SubShapeID &sub2) {
    return std::sqrt(std::max(0.0f, subshape_friction(b1, sub1)) * std::max(0.0f, subshape_friction(b2, sub2)));
}

float auto_radius(const PhysShape &s, float smallest) {
    float radius = s.edge_radius > 0 ? s.edge_radius : std::min(0.03f, 0.25f * smallest);
    return std::min(radius, smallest);
}

ShapeRefC make_child(const PhysShape &s) {
    Ref<ConvexShapeSettings> settings;
    switch (s.kind) {
    case PHYS_BOX: {
        Vec3 half = vec(s.size);
        if (half.ReduceMin() <= 0) return nullptr;
        settings = new BoxShapeSettings(half, auto_radius(s, half.ReduceMin()));
        break;
    }
    case PHYS_CYLINDER:
        if (s.size[0] <= 0 || s.size[1] <= 0) return nullptr;
        settings = new CylinderShapeSettings(s.size[1], s.size[0], auto_radius(s, std::min(s.size[0], s.size[1])));
        break;
    case PHYS_SPHERE:
        if (s.size[0] <= 0) return nullptr;
        settings = new SphereShapeSettings(s.size[0]);
        break;
    case PHYS_CAPSULE:
        if (s.size[0] <= 0 || s.size[1] <= 0) return nullptr;
        settings = new CapsuleShapeSettings(s.size[1], s.size[0]);
        break;
    case PHYS_HULL: {
        if (s.points == nullptr || s.point_count < 4) return nullptr;
        Array<Vec3> points;
        for (uint32 i = 0; i < s.point_count; ++i) points.push_back(vec(s.points + 3 * i));
        settings = new ConvexHullShapeSettings(points, s.edge_radius > 0 ? s.edge_radius : 0.02f);
        break;
    }
    default:
        return nullptr;
    }
    settings->SetDensity(s.density > 0 ? s.density : 1000.0f);
    if (s.friction >= 0.0f) settings->mMaterial = new ChildMaterial(s.friction);
    ShapeSettings::ShapeResult result = settings->Create();
    if (result.HasError()) return nullptr;
    ShapeRefC shape = result.Get();
    if (s.mass > 0) {
        float volume = shape->GetVolume();
        if (volume <= 0) return nullptr;
        const_cast<ConvexShape *>(static_cast<const ConvexShape *>(shape.GetPtr()))->SetDensity(s.mass / volume);
    }
    return shape;
}

ShapeRefC make_shape(const PhysShape *shapes, uint32 count) {
    if (shapes == nullptr || count == 0) return nullptr;
    if (count == 1) {
        Vec3 pos = vec(shapes[0].position);
        Quat rot = quat(shapes[0].rotation);
        if (pos.LengthSq() == 0.0f && rot.IsClose(Quat::sIdentity(), 1.0e-10f)) return make_child(shapes[0]);
    }
    StaticCompoundShapeSettings compound;
    for (uint32 i = 0; i < count; ++i) {
        ShapeRefC child = make_child(shapes[i]);
        if (child == nullptr) return nullptr;
        compound.AddShape(vec(shapes[i].position), quat(shapes[i].rotation), child);
    }
    ShapeSettings::ShapeResult result = compound.Create();
    return result.HasError() ? nullptr : ShapeRefC(result.Get());
}

uint32 child_of(const Shape *shape, const SubShapeID &id) {
    if (shape->GetSubType() != EShapeSubType::StaticCompound) return 0;
    SubShapeID rest;
    return static_cast<const CompoundShape *>(shape)->GetSubShapeIndexFromID(id, rest);
}

bool whole(float x) { return std::abs(x - std::round(x)) < 1.0e-5f; }

} // namespace

struct PhysWorld {
    BroadPhaseLayers layers;
    ObjectVsBroadPhase object_vs_broad;
    ObjectPairs object_pairs;
    Ref<JointFilter> filter = new JointFilter();
    TempAllocatorImplWithMallocFallback temp{16 * 1024 * 1024};
    std::unique_ptr<JobSystemThreadPool> jobs;
    PhysicsSystem system;
    std::map<uint32, Joint> joints;
    std::map<uint32, Grab> grabs;
    std::map<uint32, std::pair<uint32, uint32>> couplings;
    uint32 next_joint = 1;
    uint32 ground = PHYS_NO_BODY;
    float substep = 1.0f / 240.0f;

    Body *body(uint32 id) const {
        if (id == PHYS_NO_BODY) return nullptr;
        return system.GetBodyLockInterfaceNoLock().TryGetBody(BodyID(id));
    }
    BodyInterface &bodies() { return system.GetBodyInterface(); }
    const Joint *joint(uint32 id) const {
        auto found = joints.find(id);
        return found == joints.end() ? nullptr : &found->second;
    }
    void wake(uint32 id) {
        Body *b = body(id);
        if (b && !b->IsStatic()) bodies().ActivateBody(b->GetID());
    }
    void wake_around(const Body &b) {
        AABox box = b.GetWorldSpaceBounds();
        box.ExpandBy(Vec3::sReplicate(0.1f));
        bodies().ActivateBodiesInAABox(box, BroadPhaseLayerFilter(), ObjectLayerFilter());
    }
    void ignore(uint32 a, uint32 b, bool on) {
        if (!body(a) || !body(b) || a == b) return;
        if (on) {
            ++filter->ignored[pair_key(a, b)];
        } else {
            auto found = filter->ignored.find(pair_key(a, b));
            if (found != filter->ignored.end() && --found->second <= 0) filter->ignored.erase(found);
        }
        for (uint32 id : {a, b}) {
            bodies().InvalidateContactCache(BodyID(id));
            wake(id);
        }
    }
    void remove_joint(std::map<uint32, Joint>::iterator it) {
        Joint j = it->second;
        uint32 id = it->first;
        joints.erase(it);
        couplings.erase(id);
        // gears and racks keep pointers to the joints they couple
        std::vector<uint32> dependents;
        for (auto &[coupling, pair] : couplings)
            if (pair.first == id || pair.second == id) dependents.push_back(coupling);
        for (uint32 dependent : dependents) {
            auto found = joints.find(dependent);
            if (found != joints.end()) remove_joint(found);
        }
        system.RemoveConstraint(j.main);
        if (j.stops != nullptr) system.RemoveConstraint(j.stops);
        if (!j.collide) ignore(j.a, j.b, false);
        wake(j.a);
        wake(j.b);
    }
    void apply_grabs(float dt) {
        Vec3 gravity = system.GetGravity();
        for (auto &[id, grab] : grabs) {
            Body *b = body(id);
            if (!b || !b->IsDynamic()) continue;
            bodies().ActivateBody(b->GetID());
            MotionProperties *motion = b->GetMotionProperties();
            float rate = std::min(20.0f, 0.5f / dt);
            Vec3 target = grab.position + grab.rotation * b->GetShape()->GetCenterOfMass();
            Vec3 wanted = (target - Vec3(b->GetCenterOfMassPosition())) * rate;
            if (wanted.Length() > 15.0f) wanted = wanted.Normalized() * 15.0f;
            float inv_mass = motion->GetInverseMass();
            if (inv_mass <= 0.0f) continue;
            float mass = 1.0f / inv_mass;
            Vec3 impulse = mass * (wanted - b->GetLinearVelocity() - gravity * motion->GetGravityFactor() * dt);
            float limit = grab.max_force * dt;
            if (impulse.Length() > limit) impulse = impulse.Normalized() * limit;
            b->AddImpulse(impulse);

            if (grab.max_torque <= 0) continue;
            Quat turn = grab.rotation * b->GetRotation().Conjugated();
            if (turn.GetW() < 0) turn = -turn;
            Vec3 axis;
            float angle;
            turn.GetAxisAngle(axis, angle);
            Vec3 change = axis * std::min(angle * rate, 20.0f) - b->GetAngularVelocity();
            Quat inertia_rot = b->GetRotation() * motion->GetInertiaRotation();
            Vec3 local_change = inertia_rot.Conjugated() * change;
            Vec3 inv_diag = motion->GetInverseInertiaDiagonal();
            Vec3 local_spin(inv_diag.GetX() > 0.0f ? local_change.GetX() / inv_diag.GetX() : 0.0f,
                            inv_diag.GetY() > 0.0f ? local_change.GetY() / inv_diag.GetY() : 0.0f,
                            inv_diag.GetZ() > 0.0f ? local_change.GetZ() / inv_diag.GetZ() : 0.0f);
            Vec3 spin = inertia_rot * local_spin;
            float twist = grab.max_torque * dt;
            if (spin.Length() > twist) spin = spin.Normalized() * twist;
            b->AddAngularImpulse(spin);
        }
    }
};

PhysicsSystem &phys_system(PhysWorld *w) { return w->system; }

PhysWorld *phys_world_create(const PhysWorldDesc *desc) {
    init_jolt();
    PhysWorld *w = new PhysWorld();
    int threads = desc->threads;
    if (threads < 0) threads = std::clamp(int(std::thread::hardware_concurrency()) - 2, 0, 3);
    w->jobs = std::make_unique<JobSystemThreadPool>(cMaxPhysicsJobs, cMaxPhysicsBarriers, threads);
    uint32 max_bodies = desc->max_bodies ? desc->max_bodies : 8192;
    w->system.Init(max_bodies, 0, 4 * max_bodies, 2 * max_bodies, w->layers, w->object_vs_broad, w->object_pairs);
    PhysicsSettings settings = w->system.GetPhysicsSettings();
    settings.mPenetrationSlop = 0.005f;
    settings.mNumVelocitySteps = 12;
    w->system.SetPhysicsSettings(settings);
    w->system.SetCombineFriction(combine_friction);
    w->system.SetGravity(vec(desc->gravity));
    if (desc->ground) {
        ShapeRefC floor = new BoxShape(Vec3(500, 1, 500));
        RVec3 at(0, -1, 0);
        if (desc->heights) {
            HeightFieldShapeSettings field(desc->heights, Vec3(desc->origin, 0, desc->origin),
                                           Vec3(desc->spacing, 1, desc->spacing), desc->samples);
            field.mBlockSize = 4;
            ShapeSettings::ShapeResult result = field.Create();
            if (result.HasError()) {
                delete w;
                return nullptr;
            }
            floor = result.Get();
            at = RVec3::sZero();
        }
        BodyCreationSettings ground(floor, at, Quat::sIdentity(), EMotionType::Static, kStill);
        ground.mFriction = 0.8f;
        Body *b = w->bodies().CreateBody(ground);
        b->SetCollisionGroup(CollisionGroup(w->filter, 0, b->GetID().GetIndex()));
        w->bodies().AddBody(b->GetID(), EActivation::DontActivate);
        w->ground = b->GetID().GetIndexAndSequenceNumber();
    }
    return w;
}

void phys_world_destroy(PhysWorld *w) {
    if (!w) return;
    for (auto &[id, j] : w->joints) {
        w->system.RemoveConstraint(j.main);
        if (j.stops != nullptr) w->system.RemoveConstraint(j.stops);
    }
    w->joints.clear();
    BodyIDVector ids;
    w->system.GetBodies(ids);
    for (BodyID id : ids) {
        w->bodies().RemoveBody(id);
        w->bodies().DestroyBody(id);
    }
    delete w;
}

void phys_world_step(PhysWorld *w, float dt, int32_t collision_steps) {
    if (dt <= 0) return;
    int steps = std::max(1, collision_steps);
    w->substep = dt / float(steps);
    w->apply_grabs(dt);
    w->system.Update(dt, steps, &w->temp, w->jobs.get());
}

void phys_world_set_gravity(PhysWorld *w, const float gravity[3]) {
    w->system.SetGravity(vec(gravity));
    BodyIDVector ids;
    w->system.GetBodies(ids);
    for (BodyID id : ids) w->wake(id.GetIndexAndSequenceNumber());
}

uint32_t phys_world_ground(const PhysWorld *w) { return w->ground; }
void phys_world_optimize(PhysWorld *w) { w->system.OptimizeBroadPhase(); }

uint32_t phys_body_create(PhysWorld *w, const PhysBodyDesc *d, const PhysShape *shapes, uint32_t count) {
    ShapeRefC shape = make_shape(shapes, count);
    if (shape == nullptr) return PHYS_NO_BODY;
    BodyCreationSettings s(shape, RVec3(vec(d->position)), quat(d->rotation), EMotionType(d->motion),
                           d->motion == PHYS_STATIC ? kStill : kMoving);
    s.mAllowDynamicOrKinematic = true;
    if (d->motion != PHYS_STATIC) {
        s.mLinearVelocity = vec(d->velocity);
        s.mAngularVelocity = vec(d->angular_velocity);
    }
    s.mFriction = d->friction;
    s.mRestitution = d->restitution;
    s.mLinearDamping = d->linear_damping;
    s.mAngularDamping = d->angular_damping;
    s.mGravityFactor = d->gravity_factor;
    s.mUserData = d->user;
    s.mMaxAngularVelocity = 200.0f;
    // bodies pushed out of each other must not leave the yard
    s.mMaxLinearVelocity = 30.0f;
    s.mMotionQuality = d->continuous ? EMotionQuality::LinearCast : EMotionQuality::Discrete;
    Body *b = w->bodies().CreateBody(s);
    if (!b) return PHYS_NO_BODY;
    b->SetCollisionGroup(CollisionGroup(w->filter, 0, b->GetID().GetIndex()));
    w->bodies().AddBody(b->GetID(), d->motion == PHYS_STATIC ? EActivation::DontActivate : EActivation::Activate);
    return b->GetID().GetIndexAndSequenceNumber();
}

bool phys_body_set_shapes(PhysWorld *w, uint32_t id, const PhysShape *shapes, uint32_t count) {
    Body *b = w->body(id);
    ShapeRefC shape = make_shape(shapes, count);
    if (!b || shape == nullptr) return false;
    w->wake_around(*b);
    Vec3 old_com = b->GetShape()->GetCenterOfMass();
    Vec3 old_world = Vec3(b->GetCenterOfMassPosition());
    Vec3 linear = b->IsStatic() ? Vec3::sZero() : b->GetLinearVelocity();
    Vec3 angular = b->IsStatic() ? Vec3::sZero() : b->GetAngularVelocity();
    w->bodies().SetShape(b->GetID(), shape, true, EActivation::DontActivate);
    Vec3 delta = shape->GetCenterOfMass() - old_com;
    for (auto &[joint_id, j] : w->joints) {
        if (j.a != id && j.b != id) continue;
        j.main->NotifyShapeChanged(b->GetID(), delta);
        if (j.stops != nullptr) j.stops->NotifyShapeChanged(b->GetID(), delta);
    }
    w->bodies().InvalidateContactCache(b->GetID());
    if (!b->IsStatic()) {
        b->SetLinearVelocityClamped(linear + angular.Cross(Vec3(b->GetCenterOfMassPosition()) - old_world));
        w->wake(id);
    }
    w->wake_around(*b);
    return true;
}

void phys_body_destroy(PhysWorld *w, uint32_t id) {
    Body *b = w->body(id);
    if (!b) return;
    for (bool again = true; again;) {
        again = false;
        for (auto it = w->joints.begin(); it != w->joints.end(); ++it) {
            if (it->second.a == id || it->second.b == id) {
                w->remove_joint(it);
                again = true;
                break;
            }
        }
    }
    uint32 index = b->GetID().GetIndex();
    for (auto it = w->filter->ignored.begin(); it != w->filter->ignored.end();) {
        bool mine = uint32(it->first >> 32) == index || uint32(it->first) == index;
        it = mine ? w->filter->ignored.erase(it) : std::next(it);
    }
    w->grabs.erase(id);
    w->wake_around(*b);
    w->bodies().RemoveBody(BodyID(id));
    w->bodies().DestroyBody(BodyID(id));
    if (w->ground == id) w->ground = PHYS_NO_BODY;
}

bool phys_body_valid(const PhysWorld *w, uint32_t id) { return w->body(id) != nullptr; }

void phys_body_get_pose(const PhysWorld *w, uint32_t id, float position[3], float rotation[4]) {
    Body *b = w->body(id);
    Vec3 p = b ? Vec3(b->GetPosition()) : Vec3::sZero();
    Quat q = b ? b->GetRotation() : Quat::sIdentity();
    store(p, position);
    rotation[0] = q.GetX(), rotation[1] = q.GetY(), rotation[2] = q.GetZ(), rotation[3] = q.GetW();
}

void phys_body_set_pose(PhysWorld *w, uint32_t id, const float position[3], const float rotation[4]) {
    Body *b = w->body(id);
    if (!b) return;
    w->wake_around(*b);
    w->bodies().SetPositionAndRotation(BodyID(id), RVec3(vec(position)), quat(rotation),
                                       b->IsStatic() ? EActivation::DontActivate : EActivation::Activate);
    w->wake_around(*b);
}

void phys_body_move_kinematic(PhysWorld *w, uint32_t id, const float position[3], const float rotation[4], float dt) {
    Body *b = w->body(id);
    if (b && b->IsKinematic()) w->bodies().MoveKinematic(BodyID(id), RVec3(vec(position)), quat(rotation), dt);
}

void phys_body_get_velocity(const PhysWorld *w, uint32_t id, float linear[3], float angular[3]) {
    Body *b = w->body(id);
    bool moves = b && !b->IsStatic();
    store(moves ? b->GetLinearVelocity() : Vec3::sZero(), linear);
    store(moves ? b->GetAngularVelocity() : Vec3::sZero(), angular);
}

void phys_body_set_velocity(PhysWorld *w, uint32_t id, const float linear[3], const float angular[3]) {
    Body *b = w->body(id);
    if (!b || b->IsStatic()) return;
    w->wake(id);
    b->SetLinearVelocityClamped(vec(linear));
    b->SetAngularVelocityClamped(vec(angular));
}

void phys_body_add_force(PhysWorld *w, uint32_t id, const float force[3], const float *point) {
    Body *b = w->body(id);
    if (!b || !b->IsDynamic()) return;
    w->wake(id);
    if (point) b->AddForce(vec(force), RVec3(vec(point)));
    else b->AddForce(vec(force));
}

void phys_body_add_torque(PhysWorld *w, uint32_t id, const float torque[3]) {
    Body *b = w->body(id);
    if (!b || !b->IsDynamic()) return;
    w->wake(id);
    b->AddTorque(vec(torque));
}

void phys_body_add_impulse(PhysWorld *w, uint32_t id, const float impulse[3], const float *point) {
    Body *b = w->body(id);
    if (!b || !b->IsDynamic()) return;
    w->wake(id);
    if (point) b->AddImpulse(vec(impulse), RVec3(vec(point)));
    else b->AddImpulse(vec(impulse));
}

void phys_body_set_motion(PhysWorld *w, uint32_t id, int32_t motion) {
    Body *b = w->body(id);
    if (!b) return;
    w->wake_around(*b);
    bool still = motion == PHYS_STATIC;
    // Jolt deactivates a body that turns static
    w->bodies().SetMotionType(BodyID(id), EMotionType(motion), EActivation::DontActivate);
    w->bodies().SetObjectLayer(BodyID(id), still ? kStill : kMoving);
    w->bodies().InvalidateContactCache(BodyID(id));
    if (!still) w->wake(id);
}

void phys_body_set_surface(PhysWorld *w, uint32_t id, float friction, float restitution) {
    Body *b = w->body(id);
    if (!b) return;
    b->SetFriction(friction);
    b->SetRestitution(restitution);
    w->bodies().InvalidateContactCache(BodyID(id));
    w->wake(id);
}

float phys_body_mass(const PhysWorld *w, uint32_t id) {
    Body *b = w->body(id);
    return b ? b->GetShape()->GetMassProperties().mMass : 0;
}

void phys_body_center_of_mass(const PhysWorld *w, uint32_t id, float position[3]) {
    Body *b = w->body(id);
    store(b ? Vec3(b->GetCenterOfMassPosition()) : Vec3::sZero(), position);
}

uint64_t phys_body_user(const PhysWorld *w, uint32_t id) {
    Body *b = w->body(id);
    return b ? b->GetUserData() : 0;
}

bool phys_body_sleeping(const PhysWorld *w, uint32_t id) {
    Body *b = w->body(id);
    return b && !b->IsActive();
}

void phys_body_wake(PhysWorld *w, uint32_t id) { w->wake(id); }

void phys_ignore_pair(PhysWorld *w, uint32_t a, uint32_t b, bool on) { w->ignore(a, b, on); }

uint32_t phys_joint_create(PhysWorld *w, const PhysJointDesc *d) {
    Joint j{d->kind, d->body_a, d->body_b, d->collide, nullptr, nullptr};
    std::pair<uint32, uint32> coupled{0, 0};

    if (d->kind == PHYS_GEAR || d->kind == PHYS_RACK || d->kind == PHYS_BELT) {
        const Joint *first = w->joint(d->joint_a), *second = w->joint(d->joint_b);
        int second_kind = d->kind == PHYS_RACK ? PHYS_SLIDER : PHYS_HINGE;
        if (!first || !second || first == second || first->kind != PHYS_HINGE || second->kind != second_kind) return 0;
        if (!std::isfinite(d->ratio) || d->ratio == 0) return 0;
        j.a = first->b, j.b = second->b;
        Body *a = w->body(j.a), *b = w->body(j.b);
        if (!a || !b || a == b) return 0;
        coupled = {d->joint_a, d->joint_b};
        auto *hinge = static_cast<HingeConstraint *>(first->main.GetPtr());
        Vec3 axis_a = a->GetRotation() * hinge->GetConstraintToBody2Matrix().GetAxisX();
        // drift correction assumes both joints are still where they were made
        bool aligned = std::abs(hinge->GetCurrentAngle()) < 0.01f;
        if (d->kind == PHYS_BELT) {
            auto *other = static_cast<HingeConstraint *>(second->main.GetPtr());
            Vec3 axis_b = b->GetRotation() * other->GetConstraintToBody2Matrix().GetAxisX();
            float max_torque = std::isfinite(d->max_force) ? std::max(d->max_force, 0.0f) : 0.0f;
            j.main = new BeltConstraint(*a, *b, axis_a, axis_b, -1.0f / d->ratio, max_torque);
        } else if (d->kind == PHYS_GEAR) {
            auto *other = static_cast<HingeConstraint *>(second->main.GetPtr());
            GearConstraintSettings s;
            s.mHingeAxis1 = axis_a;
            s.mHingeAxis2 = b->GetRotation() * other->GetConstraintToBody2Matrix().GetAxisX();
            s.mRatio = -1.0f / d->ratio;
            auto *gear = static_cast<GearConstraint *>(s.Create(*a, *b));
            // Jolt wraps the angle error correctly only for whole ratios
            if (aligned && std::abs(other->GetCurrentAngle()) < 0.01f && whole(s.mRatio))
                gear->SetConstraints(hinge, other);
            j.main = gear;
        } else {
            auto *slider = static_cast<SliderConstraint *>(second->main.GetPtr());
            RackAndPinionConstraintSettings s;
            s.mHingeAxis = axis_a;
            s.mSliderAxis = b->GetRotation() * slider->GetConstraintToBody2Matrix().GetAxisX();
            s.mRatio = 1.0f / d->ratio;
            auto *rack = static_cast<RackAndPinionConstraint *>(s.Create(*a, *b));
            if (aligned && std::abs(slider->GetCurrentPosition()) < 0.005f) rack->SetConstraints(hinge, slider);
            j.main = rack;
        }
        j.collide = true;
    } else {
        Body *a = d->body_a == PHYS_NO_BODY ? &Body::sFixedToWorld : w->body(d->body_a);
        Body *b = d->body_b == PHYS_NO_BODY ? &Body::sFixedToWorld : w->body(d->body_b);
        if (!a || !b || a == b) return 0;
        RVec3 point_a(vec(d->point_a)), point_b(vec(d->point_b));
        Vec3 axis = vec(d->axis).NormalizedOr(Vec3::sAxisX());
        Vec3 normal = axis.GetNormalizedPerpendicular();

        switch (d->kind) {
        case PHYS_FIXED: {
            FixedConstraintSettings s;
            s.mAutoDetectPoint = d->target == 0;
            s.mPoint1 = s.mPoint2 = point_a;
            j.main = s.Create(*a, *b);
            break;
        }
        case PHYS_BALL: {
            PointConstraintSettings s;
            s.mPoint1 = s.mPoint2 = point_a;
            j.main = s.Create(*a, *b);
            break;
        }
        case PHYS_HINGE: {
            HingeConstraintSettings s;
            s.mPoint1 = s.mPoint2 = point_a;
            s.mHingeAxis1 = s.mHingeAxis2 = axis;
            s.mNormalAxis1 = s.mNormalAxis2 = normal;
            s.mLimitsMin = std::clamp(d->min, -JPH_PI, 0.0f);
            s.mLimitsMax = std::clamp(d->max, 0.0f, JPH_PI);
            s.mMaxFrictionTorque = d->friction;
            j.main = s.Create(*a, *b);
            break;
        }
        case PHYS_SLIDER: {
            SliderConstraintSettings s;
            s.mPoint1 = s.mPoint2 = point_a;
            s.mSliderAxis1 = s.mSliderAxis2 = axis;
            s.mNormalAxis1 = s.mNormalAxis2 = normal;
            s.mLimitsMin = std::min(d->min, 0.0f);
            s.mLimitsMax = std::max(d->max, 0.0f);
            s.mMaxFrictionForce = d->friction;
            j.main = s.Create(*a, *b);
            break;
        }
        case PHYS_DISTANCE:
        case PHYS_SPRING: {
            DistanceConstraintSettings s;
            s.mPoint1 = point_a;
            s.mPoint2 = point_b;
            float length = Vec3(point_b - point_a).Length();
            if (d->kind == PHYS_DISTANCE) {
                s.mMinDistance = std::max(d->min, 0.0f);
                s.mMaxDistance = std::max(d->max, s.mMinDistance);
                if (d->stiffness > 0)
                    s.mLimitsSpringSettings = SpringSettings(ESpringMode::StiffnessAndDamping, d->stiffness, d->damping);
                j.main = s.Create(*a, *b);
            } else {
                s.mMinDistance = s.mMaxDistance = d->rest_length >= 0 ? d->rest_length : length;
                s.mLimitsSpringSettings =
                    SpringSettings(ESpringMode::StiffnessAndDamping, std::max(d->stiffness, 1.0f), d->damping);
                j.main = s.Create(*a, *b);
                if (d->min > 0 || d->max < 1.0e6f) {
                    DistanceConstraintSettings stops;
                    stops.mPoint1 = point_a;
                    stops.mPoint2 = point_b;
                    stops.mMinDistance = std::max(d->min, 0.0f);
                    stops.mMaxDistance = std::max(d->max, stops.mMinDistance);
                    j.stops = stops.Create(*a, *b);
                }
            }
            break;
        }
        case PHYS_AXLE: {
            using Axis = SixDOFConstraintSettings::EAxis;
            SixDOFConstraintSettings s;
            s.mPosition1 = s.mPosition2 = point_a;
            s.mAxisX1 = s.mAxisX2 = axis;
            s.mAxisY1 = s.mAxisY2 = normal;
            s.SetLimitedAxis(Axis::TranslationX, std::min(d->min, 0.0f), std::max(d->max, 1.0e-4f));
            float play = std::max(d->ratio, 1.0e-4f), tilt = std::clamp(d->target, 1.0e-3f, 1.0f);
            s.SetLimitedAxis(Axis::TranslationY, -play, play);
            s.SetLimitedAxis(Axis::TranslationZ, -play, play);
            s.MakeFreeAxis(Axis::RotationX);
            s.SetLimitedAxis(Axis::RotationY, -tilt, tilt);
            s.SetLimitedAxis(Axis::RotationZ, -tilt, tilt);
            s.mMaxFriction[Axis::TranslationX] = s.mMaxFriction[Axis::RotationX] = d->friction;
            j.main = s.Create(*a, *b);
            break;
        }
        default:
            return 0;
        }
    }

    uint32 id = w->next_joint++;
    w->system.AddConstraint(j.main);
    if (j.stops != nullptr) w->system.AddConstraint(j.stops);
    if (!j.collide) w->ignore(j.a, j.b, true);
    w->joints.emplace(id, j);
    if (coupled.first) w->couplings[id] = coupled;
    w->wake(j.a);
    w->wake(j.b);
    if (d->kind == PHYS_HINGE || d->kind == PHYS_SLIDER) {
        // the default spring of Jolt sags under load
        SpringSettings servo = d->stiffness > 0
            ? SpringSettings(ESpringMode::StiffnessAndDamping, d->stiffness, d->damping)
            : SpringSettings(ESpringMode::FrequencyAndDamping, 8.0f, 1.0f);
        if (d->kind == PHYS_HINGE)
            static_cast<HingeConstraint *>(j.main.GetPtr())->GetMotorSettings().mSpringSettings = servo;
        else
            static_cast<SliderConstraint *>(j.main.GetPtr())->GetMotorSettings().mSpringSettings = servo;
        phys_joint_set_motor(w, id, d->motor, d->target, d->max_force);
    }
    return id;
}

void phys_joint_destroy(PhysWorld *w, uint32_t id) {
    auto found = w->joints.find(id);
    if (found != w->joints.end()) w->remove_joint(found);
}

bool phys_joint_valid(const PhysWorld *w, uint32_t id) { return w->joint(id) != nullptr; }

void phys_joint_set_motor(PhysWorld *w, uint32_t id, int32_t mode, float target, float max_force) {
    const Joint *j = w->joint(id);
    if (!j) return;
    EMotorState state = max_force <= 0 || mode == PHYS_MOTOR_OFF ? EMotorState::Off
                        : mode == PHYS_MOTOR_VELOCITY           ? EMotorState::Velocity
                                                                : EMotorState::Position;
    if (j->kind == PHYS_HINGE) {
        auto *h = static_cast<HingeConstraint *>(j->main.GetPtr());
        h->GetMotorSettings().SetTorqueLimit(std::max(max_force, 0.0f));
        h->SetMotorState(state);
        if (state == EMotorState::Velocity) h->SetTargetAngularVelocity(target);
        if (state == EMotorState::Position) h->SetTargetAngle(target);
    } else if (j->kind == PHYS_SLIDER) {
        auto *s = static_cast<SliderConstraint *>(j->main.GetPtr());
        s->GetMotorSettings().SetForceLimit(std::max(max_force, 0.0f));
        s->SetMotorState(state);
        if (state == EMotorState::Velocity) s->SetTargetVelocity(target);
        if (state == EMotorState::Position) s->SetTargetPosition(target);
    } else if (j->kind == PHYS_AXLE) {
        using Axis = SixDOFConstraintSettings::EAxis;
        auto *s = static_cast<SixDOFConstraint *>(j->main.GetPtr());
        s->GetMotorSettings(Axis::RotationX).SetTorqueLimit(std::max(max_force, 0.0f));
        s->SetMotorState(Axis::RotationX, state == EMotorState::Velocity ? state : EMotorState::Off);
        s->SetTargetAngularVelocityCS(Vec3(target, 0, 0));
    } else {
        return;
    }
    w->wake(j->a);
    w->wake(j->b);
}

float phys_joint_position(const PhysWorld *w, uint32_t id) {
    const Joint *j = w->joint(id);
    if (!j) return 0;
    if (j->kind == PHYS_HINGE) return static_cast<HingeConstraint *>(j->main.GetPtr())->GetCurrentAngle();
    if (j->kind == PHYS_SLIDER) return static_cast<SliderConstraint *>(j->main.GetPtr())->GetCurrentPosition();
    if (j->kind == PHYS_DISTANCE || j->kind == PHYS_SPRING) {
        auto *c = static_cast<TwoBodyConstraint *>(j->main.GetPtr());
        RVec3 a = c->GetBody1()->GetCenterOfMassTransform() * c->GetConstraintToBody1Matrix().GetTranslation();
        RVec3 b = c->GetBody2()->GetCenterOfMassTransform() * c->GetConstraintToBody2Matrix().GetTranslation();
        return Vec3(b - a).Length();
    }
    return 0;
}

float phys_joint_speed(const PhysWorld *w, uint32_t id) {
    const Joint *j = w->joint(id);
    if (!j || (j->kind != PHYS_HINGE && j->kind != PHYS_SLIDER && j->kind != PHYS_AXLE)) return 0;
    auto *c = static_cast<TwoBodyConstraint *>(j->main.GetPtr());
    Body &a = *c->GetBody1(), &b = *c->GetBody2();
    Vec3 axis = a.GetRotation() * c->GetConstraintToBody1Matrix().GetAxisX();
    auto spin = [](const Body &body) { return body.IsStatic() ? Vec3::sZero() : body.GetAngularVelocity(); };
    if (j->kind != PHYS_SLIDER) return (spin(b) - spin(a)).Dot(axis);
    RVec3 anchor = b.GetCenterOfMassTransform() * c->GetConstraintToBody2Matrix().GetTranslation();
    auto point = [&](const Body &body) { return body.IsStatic() ? Vec3::sZero() : body.GetPointVelocity(anchor); };
    return (point(b) - point(a)).Dot(axis);
}

float phys_joint_force(const PhysWorld *w, uint32_t id) {
    const Joint *j = w->joint(id);
    if (!j) return 0;
    Constraint *c = j->main.GetPtr();
    float impulse = 0;
    switch (j->kind) {
    case PHYS_FIXED: impulse = static_cast<FixedConstraint *>(c)->GetTotalLambdaPosition().Length(); break;
    case PHYS_BALL: impulse = static_cast<PointConstraint *>(c)->GetTotalLambdaPosition().Length(); break;
    case PHYS_HINGE: impulse = static_cast<HingeConstraint *>(c)->GetTotalLambdaPosition().Length(); break;
    case PHYS_SLIDER: {
        auto *s = static_cast<SliderConstraint *>(c);
        auto side = s->GetTotalLambdaPosition();
        impulse = Vec3(side[0], side[1], s->GetTotalLambdaPositionLimits()).Length();
        break;
    }
    case PHYS_DISTANCE:
    case PHYS_SPRING: impulse = std::abs(static_cast<DistanceConstraint *>(c)->GetTotalLambdaPosition()); break;
    // torque on the first gear
    case PHYS_GEAR: impulse = std::abs(static_cast<GearConstraint *>(c)->GetTotalLambda()); break;
    case PHYS_RACK: impulse = std::abs(static_cast<RackAndPinionConstraint *>(c)->GetTotalLambda()); break;
    case PHYS_BELT: impulse = std::abs(static_cast<BeltConstraint *>(c)->total()); break;
    case PHYS_AXLE: impulse = static_cast<SixDOFConstraint *>(c)->GetTotalLambdaPosition().Length(); break;
    }
    if (j->stops != nullptr)
        impulse += std::abs(static_cast<DistanceConstraint *>(j->stops.GetPtr())->GetTotalLambdaPosition());
    return impulse / w->substep;
}

void phys_joint_torque(const PhysWorld *w, uint32_t id, float torque[3]) {
    torque[0] = torque[1] = torque[2] = 0;
    const Joint *j = w->joint(id);
    if (!j || j->kind != PHYS_FIXED) return;
    Vec3 t = static_cast<FixedConstraint *>(j->main.GetPtr())->GetTotalLambdaRotation() / w->substep;
    for (int i = 0; i < 3; ++i) torque[i] = t[i];
}

float phys_joint_motor_force(const PhysWorld *w, uint32_t id) {
    const Joint *j = w->joint(id);
    if (!j) return 0;
    if (j->kind == PHYS_HINGE)
        return static_cast<HingeConstraint *>(j->main.GetPtr())->GetTotalLambdaMotor() / w->substep;
    if (j->kind == PHYS_SLIDER)
        return static_cast<SliderConstraint *>(j->main.GetPtr())->GetTotalLambdaMotor() / w->substep;
    if (j->kind == PHYS_AXLE)
        return static_cast<SixDOFConstraint *>(j->main.GetPtr())->GetTotalLambdaMotorRotation().GetX() / w->substep;
    return 0;
}

void phys_grab(PhysWorld *w, uint32_t id, const float position[3], const float rotation[4], float max_force, float max_torque) {
    if (w->body(id)) w->grabs[id] = Grab{vec(position), quat(rotation), max_force, max_torque};
}

void phys_release(PhysWorld *w, uint32_t id) { w->grabs.erase(id); }

bool phys_raycast(const PhysWorld *w, const float origin[3], const float ray[3], uint32_t ignore, PhysHit *hit) {
    RRayCast cast(RVec3(vec(origin)), vec(ray));
    RayCastResult result;
    IgnoreSingleBodyFilter filter{BodyID(ignore)};
    if (!w->system.GetNarrowPhaseQuery().CastRay(cast, result, {}, {}, filter)) return false;
    Body *b = w->body(result.mBodyID.GetIndexAndSequenceNumber());
    if (!b) return false;
    RVec3 point = cast.GetPointOnRay(result.mFraction);
    hit->body = result.mBodyID.GetIndexAndSequenceNumber();
    hit->child = child_of(b->GetShape(), result.mSubShapeID2);
    store(Vec3(point), hit->point);
    store(b->GetWorldSpaceSurfaceNormal(result.mSubShapeID2, point), hit->normal);
    hit->distance = result.mFraction * vec(ray).Length();
    return true;
}

uint32_t phys_overlap(const PhysWorld *w, const PhysShape *desc, float margin, PhysHit *hits, uint32_t capacity) {
    ShapeRefC shape = make_child(*desc);
    if (shape == nullptr || capacity == 0) return 0;
    // Jolt places a query shape by its centre of mass
    RMat44 transform = RMat44::sRotationTranslation(quat(desc->rotation), RVec3(vec(desc->position)))
                           .PreTranslated(shape->GetCenterOfMass());
    CollideShapeSettings settings;
    settings.mMaxSeparationDistance = margin;
    AllHitCollisionCollector<CollideShapeCollector> found;
    w->system.GetNarrowPhaseQuery().CollideShape(shape, Vec3::sReplicate(1), transform, settings, RVec3::sZero(), found);

    std::vector<PhysHit> sorted;
    sorted.reserve(found.mHits.size());
    for (const CollideShapeResult &r : found.mHits) {
        uint32 id = r.mBodyID2.GetIndexAndSequenceNumber();
        Body *b = w->body(id);
        if (!b) continue;
        PhysHit hit{id, child_of(b->GetShape(), r.mSubShapeID2), {}, {}, r.mPenetrationDepth};
        store(r.mContactPointOn2, hit.point);
        store(-r.mPenetrationAxis.NormalizedOr(Vec3::sZero()), hit.normal);
        sorted.push_back(hit);
    }
    if (sorted.empty()) return 0;
    std::sort(sorted.begin(), sorted.end(), [](const PhysHit &a, const PhysHit &b) {
        if (a.body != b.body) return a.body < b.body;
        if (a.child != b.child) return a.child < b.child;
        return a.distance > b.distance;
    });
    size_t unique = 1;
    for (size_t i = 1; i < sorted.size(); ++i) {
        if (sorted[i].body != sorted[unique - 1].body || sorted[i].child != sorted[unique - 1].child)
            sorted[unique++] = sorted[i];
    }
    sorted.resize(unique);
    std::stable_sort(sorted.begin(), sorted.end(), [](const PhysHit &a, const PhysHit &b) { return a.distance > b.distance; });
    uint32 count = std::min(capacity, uint32(sorted.size()));
    std::copy_n(sorted.begin(), count, hits);
    return count;
}
