#version 450
#extension GL_GOOGLE_include_directive : require
#include "frame.glsl"
#include "mesh.glsl"

layout(location = 0) out vec3 world;
layout(location = 1) out vec3 normal;
layout(location = 2) out vec3 local;
layout(location = 3) out vec3 local_normal;
layout(location = 4) flat out vec4 color;
layout(location = 5) flat out vec4 params;
layout(location = 6) flat out uint paint_at;
layout(location = 7) out vec2 uv;

void main() {
    Surface s = surface();
    world = s.world;
    uv = vec2(vertices[gl_VertexIndex * 8 + 6], vertices[gl_VertexIndex * 8 + 7]);
    normal = s.normal;
    local = s.local;
    local_normal = s.local_normal;
    color = instances[gl_InstanceIndex].color;
    params = instances[gl_InstanceIndex].params;
    paint_at = instances[gl_InstanceIndex].paint.x;
    gl_Position = view_proj * vec4(s.world, 1.0);
    // up to 0.02 % nearer by part, so that faces in the same place do not flicker
    gl_Position.z *= 1.0 + 0.0002 / 31.0 * float(instances[gl_InstanceIndex].paint.y % 32u);
}
