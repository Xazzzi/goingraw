#version 450

layout(location = 0) in vec3 light;
layout(location = 1) in vec3 glow;
layout(location = 2) in vec2 uv;
layout(location = 3) flat in float layer;
layout(location = 4) in vec3 through;
layout(location = 5) in vec3 inscatter;
layout(location = 0) out vec4 result;

layout(constant_id = 0) const int CARDS = 0;
layout(constant_id = 1) const int COVERED = 1;
layout(binding = 20) uniform texture2DArray foliage_color;
layout(binding = 132) uniform sampler clamped;

void main() {
    if (CARDS == 0) {
        result = vec4((light + glow) * through + inscatter, 1.0);
        return;
    }
    vec4 color = texture(sampler2DArray(foliage_color, clamped), vec3(uv, layer));
    float alpha = (color.a - 0.5) / max(fwidth(color.a), 1e-4) + 0.5;
    if (alpha < (COVERED == 1 ? 0.05 : 0.5)) discard;
    result = vec4(color.rgb * (light + glow) * through + inscatter, alpha);
}
