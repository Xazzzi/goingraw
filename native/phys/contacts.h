// New contacts of a world that are fast enough to hear.
#pragma once
#include "phys.h"
#ifdef __cplusplus
extern "C" {
#endif
typedef struct PhysContacts PhysContacts;
typedef struct PhysContact {
    float position[3];
    float speed; // m/s the two surfaces closed or slid at
    uint32_t a, b;
    uint8_t sliding;
} PhysContact;
PHYS_API PhysContacts *phys_contacts_create(PhysWorld *world);
PHYS_API void phys_contacts_destroy(PhysContacts *contacts);
// Takes what gathered since the last call.
PHYS_API uint32_t phys_contacts_take(PhysContacts *contacts, PhysContact *out, uint32_t capacity);
#ifdef __cplusplus
}
#endif
