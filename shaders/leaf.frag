#version 450
#extension GL_GOOGLE_include_directive : require
#include "frame.glsl"

layout(location = 2) in vec2 uv;
layout(location = 3) flat in vec4 tint;
layout(location = 5) in vec3 through;
layout(location = 6) in vec3 inscatter;
layout(location = 7) in vec3 light;
layout(location = 8) in vec3 glow;
layout(location = 0) out vec4 result;

// 0 with one sample, which has no coverage to write
layout(constant_id = 1) const int COVERED = 1;

layout(binding = 20) uniform texture2DArray foliage_color;
layout(binding = 21) uniform texture2DArray foliage_detail; // normal x, y, translucency, occlusion
layout(binding = 132) uniform sampler clamped;

void main() {
    // of two levels of detail in a cross-fade, one keeps the samples the other leaves
    float dither = fract(52.9829189 * fract(dot(gl_FragCoord.xy, vec2(0.06711056, 0.00583715))));
    int samples = COVERED == 1 ? 4 : 1;
    int low = (1 << int(abs(tint.a) * float(samples) + dither)) - 1;
    int kept = (tint.a >= 0.0 ? low : ~low) & ((1 << samples) - 1);
    if (kept == 0) discard;
    gl_SampleMask[0] = kept;

    float layer = floor(uv.x);
    vec3 at = vec3(uv.x - layer, fract(uv.y), layer);
    vec4 color = texture(sampler2DArray(foliage_color, clamped), at);
    // sharpened to about a pixel, so that the coverage makes a clean edge
    float alpha = (color.a - 0.5) / max(fwidth(color.a), 1e-4) + 0.5;
    if (alpha < (COVERED == 1 ? 0.05 : 0.5)) discard;
    vec2 detail = texture(sampler2DArray(foliage_detail, clamped), at).zw; // translucency, occlusion

    bool petals = layer == 1.0 || layer == 6.0; // blossom keeps its white
    vec3 albedo = color.rgb * (petals ? vec3(0.88) : tint.rgb);
    vec3 passes = petals ? vec3(1.0, 0.92, 0.75) : vec3(1.15, 1.35, 0.5);
    // green light from the leaves around, and more of it between needles: softens steps and deep shade
    float scatter = layer == 2.0 || layer == 7.0 ? 0.32 : 0.14;
    vec3 around = light + scatter * dot(sh[0].rgb, vec3(0.21, 0.72, 0.07)) * vec3(1.0, 1.1, 0.62);
    vec3 total = albedo * (around * (0.3 + 0.7 * detail.y) + glow * passes * detail.x);
    result = vec4(total * through + inscatter, alpha);
}
