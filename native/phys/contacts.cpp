#include "contacts.h"

#include <Jolt/Jolt.h>
#include <Jolt/Physics/Body/Body.h>
#include <Jolt/Physics/Collision/ContactListener.h>
#include <Jolt/Physics/PhysicsSystem.h>

#include <algorithm>
#include <mutex>

using namespace JPH;

// defined in phys.cpp
PhysicsSystem &phys_system(PhysWorld *world);

struct PhysContacts final : ContactListener {
    static constexpr uint32_t capacity = 32;
    static constexpr float knock = 0.35f, slide = 0.6f;

    PhysicsSystem *system = nullptr;
    std::mutex mutex; // the physics jobs report from their own threads
    PhysContact items[capacity];
    uint32_t count = 0;

    void note(const Body &a, const Body &b, const ContactManifold &manifold, bool sliding) {
        if (manifold.mRelativeContactPointsOn1.empty()) return;
        RVec3 point = manifold.GetWorldSpaceContactPointOn1(0);
        Vec3 relative = a.GetPointVelocity(point) - b.GetPointVelocity(point);
        float closing = abs(relative.Dot(manifold.mWorldSpaceNormal));
        float speed = sliding ? (relative - relative.Dot(manifold.mWorldSpaceNormal) * manifold.mWorldSpaceNormal).Length() : closing;
        if (speed < (sliding ? slide : knock)) return;
        std::lock_guard lock(mutex);
        PhysContact contact = {{float(point.GetX()), float(point.GetY()), float(point.GetZ())}, speed,
                               a.GetID().GetIndexAndSequenceNumber(), b.GetID().GetIndexAndSequenceNumber(), sliding};
        if (count < capacity) {
            items[count++] = contact;
            return;
        }
        auto slowest = std::min_element(items, items + capacity, [](auto &x, auto &y) { return x.speed < y.speed; });
        if (slowest->speed < speed) *slowest = contact;
    }
    void OnContactAdded(const Body &a, const Body &b, const ContactManifold &manifold, ContactSettings &) override {
        note(a, b, manifold, false);
    }
    void OnContactPersisted(const Body &a, const Body &b, const ContactManifold &manifold, ContactSettings &) override {
        note(a, b, manifold, true);
    }
};

PhysContacts *phys_contacts_create(PhysWorld *world) {
    PhysContacts *contacts = new PhysContacts();
    contacts->system = &phys_system(world);
    contacts->system->SetContactListener(contacts);
    return contacts;
}

// Call before the world goes.
void phys_contacts_destroy(PhysContacts *contacts) {
    if (!contacts) return;
    contacts->system->SetContactListener(nullptr);
    delete contacts;
}

uint32_t phys_contacts_take(PhysContacts *contacts, PhysContact *out, uint32_t capacity) {
    std::lock_guard lock(contacts->mutex);
    uint32_t count = std::min(contacts->count, capacity);
    std::copy_n(contacts->items, count, out);
    contacts->count = 0;
    return count;
}
