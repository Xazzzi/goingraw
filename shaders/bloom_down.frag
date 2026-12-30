#version 450
layout(location = 0) in vec2 uv;
layout(location = 0) out vec4 result;
layout(binding = 0) uniform texture2D source;
layout(binding = 128) uniform sampler linear;
// threshold in scene units, 0 past the first level
layout(push_constant) uniform Push { vec2 texel; float threshold; };

vec3 bright(vec2 offset) {
    vec3 c = textureLod(sampler2D(source, linear), uv + offset * texel, 0.0).rgb;
    if (threshold == 0.0) return c;
    float peak = max(c.r, max(c.g, c.b));
    // the limit keeps the sun and lone sparkles from flickering
    return c * max(peak - threshold, 0.0) / max(peak, 1e-4) * min(1.0, 12.0 / max(peak, 1e-4));
}

void main() {
    vec3 sum = bright(vec2(-1, -1)) + bright(vec2(1, -1)) + bright(vec2(-1, 1)) + bright(vec2(1, 1));
    result = vec4(sum * 0.25, 1.0);
}
