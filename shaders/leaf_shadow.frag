#version 450

layout(location = 2) in vec2 uv;
layout(binding = 20) uniform texture2DArray foliage_color;
layout(binding = 132) uniform sampler clamped;

void main() {
    float layer = floor(uv.x);
    if (texture(sampler2DArray(foliage_color, clamped), vec3(uv.x - layer, fract(uv.y), layer)).a < 0.5) discard;
}
