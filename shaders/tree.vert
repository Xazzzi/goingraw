#version 450
#extension GL_GOOGLE_include_directive : require
#include "frame.glsl"
#include "mesh.glsl"
#include "atmosphere.glsl"
#include "light.glsl"
#include "plants.glsl"

layout(constant_id = 0) const int SHADOW = 0;

// color: tint and lod fade; params: wind, bark
layout(location = 0) out vec3 world;
layout(location = 1) out vec3 normal;
layout(location = 2) out vec2 uv;
layout(location = 3) flat out vec4 tint;
layout(location = 4) flat out float bark;
layout(location = 5) out vec3 through;
layout(location = 6) out vec3 inscatter;
// of leaves: what lights them and what shines through them
layout(location = 7) out vec3 light;
layout(location = 8) out vec3 glow;

void main() {
    int at = gl_VertexIndex * 8;
    vec3 local = vec3(vertices[at], vertices[at + 1], vertices[at + 2]);
    Instance i = instances[gl_InstanceIndex];
    Surface s = surface();
    float height = length(i.model[1].xyz);
    bool leaf = (flags & 8u) != 0u;
    world = s.world + i.params.x * sway(local, height, i.model[3].xyz);
    if (leaf) world += i.params.x * flutter(s.world);
    normal = normalize(s.normal);
    uv = vec2(vertices[at + 6], vertices[at + 7]);
    tint = i.color;
    bark = i.params.y;
    if (SHADOW != 0) {
        gl_Position = light_proj * vec4(world, 1.0);
        return;
    }
    gl_Position = view_proj * vec4(world, 1.0);
    air(world, camera.xyz, through, inscatter);
    light = glow = vec3(0.0);
    if (!leaf) return;
    vec3 n = normal, l = sun_direction.xyz;
    float open = floor(uv.y) / 15.0;
    // looked up towards the sun, out of its own crown: what hills and other trees shade
    float shade = sun_direction.w == 0.0 ? 1.0 : mix(1.0, far_sun(world + l * 0.45 * height, false), sun_direction.w);
    vec3 sun = sun_color.rgb * shade / PI;
    vec3 sky = mix(irradiance(n), 0.5 * plant_fill(n), 0.7) * (0.35 + 0.65 * open);
    light = sky + sun * max((dot(n, l) + 0.35) / 1.35, 0.0) * (0.2 + 0.8 * open) + lamp_light(world, n);
    // the sun through the leaf towards the eye, strongest right against it
    float against = max(-dot(normalize(camera.xyz - world), l), 0.0);
    float a4 = against * against * against * against;
    float needles = floor(uv.x) == 2.0 || floor(uv.x) == 7.0 ? 0.35 : 1.0;
    glow = sun * (0.05 + 0.15 * against * against + 0.9 * a4 * a4) * (0.3 + 0.7 * open) * needles;
}
