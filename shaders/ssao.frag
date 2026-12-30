#version 450
#extension GL_GOOGLE_include_directive : require
#include "frame.glsl"

layout(location = 0) in vec2 uv;
layout(location = 0) out vec4 result;
layout(binding = 0) uniform texture2D depth;
layout(binding = 128) uniform sampler nearest;

const float near = 0.05;
const float radius = 0.3;
const float panels = 0.89; // depths above are the UI's, see native/gr_scene.cpp

vec3 at(vec2 p) {
    // the position must be that of the texel whose depth is read, or flat surfaces get bands
    vec2 size = vec2(textureSize(sampler2D(depth, nearest), 0));
    // half resolution puts p on a texel corner, so lean off it before rounding
    p = (floor(p * size + 0.25) + 0.5) / size;
    float d = textureLod(sampler2D(depth, nearest), p, 0.0).r;
    float z = near / max(d, 1e-6);
    return vec3(mix(tangents.x, tangents.y, p.x) * z, mix(tangents.z, tangents.w, p.y) * z, -z);
}

void main() {
    result = vec4(1.0);
    vec3 p = at(uv);
    if (-p.z > 40.0 || -p.z < near / panels) return; // faded out or UI panel
    vec2 texel = 1.0 / vec2(textureSize(sampler2D(depth, nearest), 0));
    // the neighbour on the side with the smaller step stays on the same surface
    vec3 r = at(uv + vec2(texel.x, 0)) - p, l = p - at(uv - vec2(texel.x, 0));
    vec3 b = at(uv + vec2(0, texel.y)) - p, t = p - at(uv - vec2(0, texel.y));
    // at the lower and right edges there is no neighbour beyond
    bvec2 beyond = greaterThan(uv + texel, 1.0 - 0.5 * texel);
    vec3 dx = !beyond.x && abs(r.z) < abs(l.z) ? r : l;
    vec3 dy = !beyond.y && abs(b.z) < abs(t.z) ? b : t;
    vec3 n = normalize(cross(dy, dx));

    vec2 reach = radius / (-p.z * vec2(tangents.y - tangents.x, tangents.z - tangents.w));
    reach = min(reach, vec2(0.1));
    // each 4x4 block has all 16 turns, which the blur of the same size averages out
    ivec2 cell = ivec2(gl_FragCoord.xy) & 3;
    float turn = 6.2831853 * float(cell.x * 4 + cell.y) / 16.0;
    float occlusion = 0.0;
    const int taps = 8;
    for (int i = 0; i < taps; i++) {
        float along = (float(i) + 0.5) / float(taps);
        float angle = turn + float(i) * 2.399963;
        vec2 q = uv + vec2(cos(angle), sin(angle)) * reach * along;
        if (q != clamp(q, vec2(0.0), vec2(1.0))) continue; // nothing is known off the screen
        vec3 tap = at(q);
        if (-tap.z < near / panels) continue; // a panel hides nothing from the sky
        vec3 away = tap - p;
        float square = dot(away, away);
        occlusion += max(dot(away, n) - 0.01, 0.0) / (square + 0.02) * max(1.0 - square / (radius * radius), 0.0);
    }
    float ao = clamp(1.0 - occlusion * 0.55 * radius * 4.0 / float(taps), 0.0, 1.0);
    result = vec4(mix(ao, 1.0, smoothstep(25.0, 40.0, -p.z)));
}
