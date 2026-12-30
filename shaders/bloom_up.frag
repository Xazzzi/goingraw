#version 450
layout(location = 0) in vec2 uv;
layout(location = 0) out vec4 result;
layout(binding = 0) uniform texture2D source;
layout(binding = 128) uniform sampler linear;
layout(push_constant) uniform Push { vec2 texel; float threshold; };

void main() {
    vec3 sum = vec3(0.0);
    for (int i = 0; i < 4; i++) {
        vec2 offset = vec2(i % 2, i / 2) * 2.0 - 1.0;
        sum += textureLod(sampler2D(source, linear), uv + offset * texel * 0.75, 0.0).rgb;
    }
    result = vec4(sum * 0.25, 1.0);
}
