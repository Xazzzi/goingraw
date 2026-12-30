#version 450
#extension GL_GOOGLE_include_directive : require
#include "frame.glsl"
#include "land.glsl"
#include "atmosphere.glsl"
#include "light.glsl"

// Vertices as src/render/meadow.zig; the instance places a patch and holds two rectangles where nothing grows.
struct Instance { mat4 model; vec4 bare[2]; uvec4 unused; };
layout(std430, binding = 0) readonly buffer Vertices { float vertices[]; };
layout(std430, binding = 1) readonly buffer Instances { Instance instances[]; };

layout(location = 0) out vec3 light;
layout(location = 1) out vec3 glow;
layout(location = 2) out vec2 uv;
layout(location = 3) flat out float layer;
layout(location = 4) out vec3 through;
layout(location = 5) out vec3 inscatter;

const int BLADE = 0, CLOCK = 1, YELLOW = 2, WEED = 3, SEED = 4, STEM = 5;

// The share of items kept at a distance: the levels of meadow.zig hold 1, 0.3 and 0.07.
float kept(float d) {
    float share = mix(1.0, 0.3, smoothstep(2.0, 4.0, d));
    share = mix(share, 0.07, smoothstep(7.0, 14.0, d));
    return share * (1.0 - smoothstep(28.0, 40.0, d));
}

void drop() {
    gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
}

void main() {
    int at = gl_VertexIndex * 8;
    vec3 position = vec3(vertices[at], vertices[at + 1], vertices[at + 2]);
    vec3 offset = vec3(vertices[at + 3], vertices[at + 4], vertices[at + 5]);
    vec2 packed_uv = vec2(vertices[at + 6], vertices[at + 7]);
    int kind = int(position.y);
    float rank = floor(packed_uv.x) / 1024.0;
    Instance i = instances[gl_InstanceIndex];
    vec2 p = (i.model * vec4(position.x - 2.0, 0.0, position.z - 2.0, 1.0)).xz;

    float d = distance(p, head.xz);
    float share = kept(d);
    if (rank >= share) { drop(); return; }
    for (int k = 0; k < 2; k++)
        if (all(greaterThan(p, i.bare[k].xy)) && all(lessThan(p, i.bare[k].zw))) { drop(); return; }

    // the land's height on the same triangles as terrain.height
    vec2 grid = p - LAND_ORIGIN;
    ivec2 c = ivec2(floor(grid));
    vec2 f = grid - vec2(c);
    LandSample a = land_sample(c), b = land_sample(c + ivec2(1, 0)), e = land_sample(c + ivec2(0, 1)), g = land_sample(c + ivec2(1, 1));
    float height = f.x >= f.y ? a.height + (b.height - a.height) * f.x + (g.height - b.height) * f.y
                              : a.height + (e.height - a.height) * f.y + (g.height - e.height) * f.x;
    uint data = mix(mix(a.data, b.data, f.x > 0.5), mix(e.data, g.data, f.x > 0.5), f.y > 0.5);
    vec2 tilt = unpackSnorm4x8(data).xy;
    float road = unpackUnorm4x8(data).z;

    float ground = (1.0 - smoothstep(0.02, 0.3, road)) * smoothstep(0.75, 0.88, sqrt(max(1.0 - dot(tilt, tilt), 0.0)));
    // the plot is mown: short blades only
    float wild = smoothstep(19.0, 28.0, distance(p, vec2(-1.0, -4.0)));
    float lush = land_value(p / 11.0), kinds = land_value(p / 7.0 + 19.7), type = land_value(p / 17.0 + 41.3);
    float grows = ground;
    float high = mix(0.3 + 0.15 * lush, 0.75 + 0.75 * lush, wild);
    if (kind == CLOCK || kind == YELLOW) {
        // flowers in drifts, and in places all of one sort
        float drift = smoothstep(0.3, 0.75, kinds);
        float sort = kind == CLOCK ? smoothstep(0.3, 0.6, type) : 1.0 - smoothstep(0.45, 0.7, type);
        if (fract(rank * 1024.0 / 307.0 * 7.0) >= (0.4 + 0.6 * drift) * (0.45 + sort) * step(0.99, wild)) grows = 0.0;
        high = 0.75 + 0.45 * lush;
    } else if (kind != BLADE) {
        if (wild < 0.99) grows = 0.0;
    }
    float threshold = share * grows;
    if (rank >= threshold) { drop(); return; }
    // shrinks away as its rank comes near the threshold, so that none pops
    float size = clamp((threshold - rank) / (0.2 * threshold), 0.0, 1.0);

    mat2 turned = mat2(i.model[0].xz, i.model[2].xz);
    uv = vec2(fract(packed_uv.x), packed_uv.y);
    vec3 out_of = vec3(0.0, 0.0, 0.0);
    if (kind == BLADE || kind == STEM) {
        float turn = fract(position.y) * 6.2831853 / 0.999;
        vec2 across = vec2(-sin(turn), cos(turn));
        float lateral = dot(offset.xz, across);
        // wider as they get sparser, by about a pixel at most, and never thinner than about one
        if (abs(lateral) > 1e-4) {
            float own = abs(lateral) * 1.9;
            float more = min(own * (min(inversesqrt(max(share, 0.07)), 3.2) - 1.0), 0.0009 * d);
            offset.xz += across * lateral * (max(own + more, 0.0007 * d) / abs(lateral) - 1.0);
        }
        out_of.xz = turned * vec2(cos(turn), sin(turn));
    } else {
        offset *= 1.0 + 0.45 * smoothstep(5.0, 20.0, d);
    }
    offset *= size;
    offset.y *= high;
    offset.xz = turned * offset.xz;
    float root_y = height - 0.015;
    vec3 world = vec3(p.x, root_y, p.y) + offset;
    // slow waves cross the field
    float wave = sin(dot(p, vec2(0.36, 0.27)) - camera.w * 1.7 + 4.0 * lush) + 0.35 * sin(dot(p, vec2(1.3, -0.8)) - camera.w * 3.1);
    world.xz += vec2(0.8, 0.6) * (wave * 0.12 * offset.y * min(offset.y, 0.5) * 2.0);
    gl_Position = view_proj * vec4(world, 1.0);

    vec3 to_eye = normalize(camera.xyz - world);
    vec3 n = normalize(vec3(tilt.x, 1.0, tilt.y) * vec3(1.0, 1.7, 1.0) + out_of * (dot(out_of, to_eye) < 0.0 ? -0.6 : 0.6));
    vec3 l = sun_direction.xyz;
    float tip = clamp(offset.y / max(0.42 * high, 0.05), 0.0, 1.0);
    float lit = sunlight_point(vec3(p.x, root_y + max(offset.y, 0.04), p.y));
    vec3 sun = sun_color.rgb * lit / PI;
    // in shade, light scattered by what stands around
    vec3 fill = plant_fill(n) * mix(2.2, 1.0, lit);
    float against = max(-dot(to_eye, l), 0.0);
    float back = against * against * against * (1.0 - 0.6 * l.y);
    vec3 lamp = lamp_light(world, n);
    layer = -1.0;
    if (kind == BLADE || kind == STEM) {
        // the ground's own colour, darker at the root and lighter and yellower at the tip
        float own = land_hash(floor(p * 37.0));
        // far off they take on the ground's tone, so that the meadow has no edge
        float away = smoothstep(9.0, 26.0, d);
        vec3 albedo = meadow_tint(p) * mix(mix(vec3(0.5), vec3(1.55, 1.45, 1.0), tip), vec3(1.0), 0.7 * away) * mix(vec3(0.85, 1.0, 1.2), vec3(1.2, 1.02, 0.7), own);
        albedo *= mix(1.0, 0.75 + 0.5 * own, wild);
        light = albedo * (fill * (0.6 + 0.4 * tip) + sun * (0.25 + 0.75 * max(dot(n, l), 0.0)) + lamp);
        glow = albedo * vec3(1.7, 1.8, 0.6) * sun * back * tip * (1.0 - 0.7 * away);
    } else {
        layer = float(kind == CLOCK ? 8 : kind == YELLOW ? 9 : kind == WEED ? 10 : 11);
        float up = kind == CLOCK || kind == YELLOW ? 1.0 : 0.4 + 0.6 * tip;
        light = fill * up + sun * (0.35 + 0.65 * max(dot(n, l), 0.0)) + lamp;
        if (kind == WEED) light *= meadow_tint(p) / vec3(0.07, 0.14, 0.028);
        // clock heads are a mist of fine hairs that light up against the sun
        glow = sun * back * up * (kind == CLOCK ? vec3(4.0, 3.8, 3.4) : kind == YELLOW ? vec3(1.6, 1.4, 0.4) : vec3(1.0, 1.1, 0.4));
        // white heads stay white under a blue sky, seed heads are straw
        if (kind == CLOCK) light = vec3(1.25 * luma(light));
        if (kind == SEED) light = luma(light) * vec3(0.8, 0.65, 0.32), glow *= vec3(0.6, 0.5, 0.3);
    }
    air(world, camera.xyz, through, inscatter);
}
