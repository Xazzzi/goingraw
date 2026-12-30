#version 450
#extension GL_GOOGLE_include_directive : require
#include "frame.glsl"
#include "quad.glsl"

layout(location = 0) out vec2 local; // pixels from the middle of the quad
layout(location = 1) flat out uint quad;

const vec2 corners[6] = vec2[](vec2(-1, -1), vec2(1, -1), vec2(1, 1), vec2(-1, -1), vec2(1, 1), vec2(-1, 1));

void main() {
    quad = first + gl_InstanceIndex;
    vec4 rect = quads[quad].rect;
    // room for the soft edge
    uint kind = uint(quads[quad].params.x);
    float grow = kind == 2u ? 0.0 : kind == 1u ? quads[quad].params.z : 1.0;
    local = corners[gl_VertexIndex] * (0.5 * rect.zw + grow);
    vec2 pixel = rect.xy + 0.5 * rect.zw + local;
    gl_Position = view_proj * model * vec4(pixel.x / size.x * 2.0 - 1.0, 1.0 - pixel.y / size.y * 2.0, 0.0, 1.0);
}
