#version 450
#extension GL_GOOGLE_include_directive : require
#include "frame.glsl"
#include "color.glsl"
#include "quad.glsl"

// signed distances, 0.5 at the edge and `spread` texels from it to 0 or 1
layout(binding = 6) uniform texture2D font;
layout(binding = 128) uniform sampler linear;
layout(location = 0) in vec2 local;
layout(location = 1) flat in uint quad;
layout(location = 0) out vec4 result;

const float spread = 6.0;
// for the cap, blended by minimum ahead of a board against glare through it, and for the depth mask
layout(constant_id = 0) const bool CAP = false;

float rounded(vec2 p, vec2 half_size, float radius) {
    float r = min(radius, min(half_size.x, half_size.y));
    vec2 q = abs(p) - half_size + r;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

const float EMBOLDEN = 0.1; // of a pixel, against thinning by the video stream

void main() {
    Quad q = quads[quad];
    uint kind = uint(q.params.x);
    if (CAP && kind == 2u) discard; // text lies on boxes, which do both already
    vec2 half_size = 0.5 * q.rect.zw;
    // pixels of the panel under one pixel of the screen
    vec2 dlocal_dx = dFdx(local);
    vec2 dlocal_dy = dFdy(local);
    float grain = max(length(abs(dlocal_dx) + abs(dlocal_dy)) * 0.7, 1e-4);
    float cover;
    if (kind == 0u) {
        float d = rounded(local, half_size, q.params.y);
        if (q.params.z > 0.0) d = abs(d + 0.5 * q.params.z) - 0.5 * q.params.z;
        cover = clamp(0.5 - d / grain, 0.0, 1.0);
    } else if (kind == 1u) {
        float d = rounded(local, half_size, q.params.y);
        cover = 1.0 - smoothstep(-q.params.z, q.params.z, d);
        // a panel's shadow only surrounds it, so that the glass stays clear
        cover *= clamp(0.5 + (d + 2.0) / grain, 0.0, 1.0);
    } else if (kind == 2u) {
        vec2 uv = q.uv.xy + q.uv.zw * clamp(local / q.rect.zw + 0.5, 0.0, 1.0);
        vec2 duv_dx = dlocal_dx / q.rect.zw * q.uv.zw;
        vec2 duv_dy = dlocal_dy / q.rect.zw * q.uv.zw;
        vec2 atlas_size = vec2(textureSize(sampler2D(font, linear), 0));
        // Two samples of a finer mip: thin strokes keep their weight when text is small.
        float per_sample = max(length((abs(duv_dx) + abs(duv_dy)) * atlas_size) * 0.45, 1e-4);
        cover = 0.0;
        for (float at = -0.25; at < 0.5; at += 0.5) {
            float ink = textureGrad(sampler2D(font, linear), uv + at * (duv_dx + duv_dy), 0.6 * duv_dx, 0.6 * duv_dy).r;
            cover += 0.5 * clamp((ink - 0.5) * 2.0 * spread / per_sample + 0.5 + EMBOLDEN, 0.0, 1.0);
        }
    } else {
        // uv.zw: middle and radius of a petal's own outer arc
        float r = length(local);
        float turn = atan(local.x, -local.y) - q.uv.x;
        turn = abs(mod(turn + PI, 2.0 * PI) - PI);
        float rim = r - q.params.z;
        if (q.uv.w > 0.0) {
            vec2 off = r * vec2(cos(turn), sin(turn)) - vec2(q.uv.z, 0.0);
            rim = off.x > 0.0 ? length(off) - q.uv.w : -q.uv.w;
        }
        float d = max(max(q.params.y - r, rim), (turn - q.uv.y) * r + 0.5 * q.params.w);
        cover = clamp(0.5 - d / grain, 0.0, 1.0);
    }
    float alpha = q.color.a * cover;
    if (alpha < 0.02) discard; // for the pass that writes only depth
    // undone by the tonemap, so that the board shows these colours
    result = vec4(aces_inverse(min(from_srgb(q.color.rgb), 0.85)) / sun_color.w, alpha);
    if (CAP) {
        if (alpha < 0.3) discard; // shadows and the like cover nothing
        result = vec4(aces_inverse(vec3(0.85)) / sun_color.w, 1.0);
    }
}
