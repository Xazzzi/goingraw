struct Instance { mat4 model; vec4 color; vec4 params; uvec4 paint; }; // metallic, roughness, emissive, pattern; paint block, part
layout(std430, binding = 0) readonly buffer Vertices { float vertices[]; };
layout(std430, binding = 1) readonly buffer Instances { Instance instances[]; };
layout(push_constant) uniform Push { uint flags; };
#include "land.glsl"

struct Surface { vec3 world, normal, local, local_normal; };

Surface surface() {
    int at = gl_VertexIndex * 8;
    vec3 position = vec3(vertices[at], vertices[at + 1], vertices[at + 2]);
    vec3 normal = vec3(vertices[at + 3], vertices[at + 4], vertices[at + 5]);
    mat4 model = instances[gl_InstanceIndex].model;
    mat3 m = mat3(model);
    vec3 size = max(vec3(length(m[0]), length(m[1]), length(m[2])), vec3(1e-6));
    mat3 rotation = mat3(m[0] / size.x, m[1] / size.y, m[2] / size.z);
    Surface s;
    vec3 world_normal;
    if ((flags & 2u) != 0u) { // a patch of land: heights from the table, a skirt hides the seams
        s.world = (model * vec4(position.x, 0.0, position.z, 1.0)).xyz;
        float drop = position.y < 0.0 ? 0.3 + size.x / 32.0 : 0.0;
        s.world.y = land_sample(ivec2(floor(s.world.xz - LAND_ORIGIN + 0.5))).height - drop;
        s.normal = vec3(0.0, 1.0, 0.0);
        s.local = s.world;
        s.local_normal = s.normal;
        return s;
    }
    if ((flags & 1u) != 0u) { // a rounded box: the edge radius does not scale with the part
        float radius = min(0.02, 0.25 * min(size.x, min(size.y, size.z)));
        vec3 scaled = position * (0.5 * size - radius) + normal * radius;
        position = scaled / size;
        world_normal = rotation * normal;
    } else {
        world_normal = mat3(cross(m[1], m[2]), cross(m[2], m[0]), cross(m[0], m[1])) * normal;
        if (dot(m[0], cross(m[1], m[2])) < 0.0) world_normal = -world_normal;
    }
    s.world = (model * vec4(position, 1.0)).xyz;
    s.normal = world_normal;
    s.local = position * size;
    s.local_normal = normal;
    return s;
}
