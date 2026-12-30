#version 450
#extension GL_GOOGLE_include_directive : require
#include "frame.glsl"
#include "land.glsl"
#include "atmosphere.glsl"
#include "light.glsl"
#include "../native/font_atlas.h"

layout(location = 0) in vec3 world;
layout(location = 1) in vec3 normal;
layout(location = 2) in vec3 local;
layout(location = 3) in vec3 local_normal;
layout(location = 4) flat in vec4 color;
layout(location = 5) flat in vec4 params;
layout(location = 6) flat in uint paint_at;
layout(location = 7) in vec2 uv;
layout(location = 0) out vec4 result;

layout(binding = 3) uniform texture2D prefiltered;
layout(binding = 4) uniform texture2D brdf_lut;
layout(binding = 128) uniform sampler linear;
layout(binding = 130) uniform sampler tiled;
layout(binding = 132) uniform sampler clamped;

layout(binding = 8) uniform texture3D noise_cells; // 64 random values each way, mipmapped
layout(binding = 6) uniform texture2D font;
// colours, then a block per painted part, laid out by src/game/paint.zig
layout(std430, binding = 9) readonly buffer Paint { uint paint[]; };

// the pipeline's surfaces: a part without paint, a painted part, the land, a textured tool
layout(constant_id = 0) const int SURFACE = 1;
const int BARE = 0, PAINTED = 1, GROUND = 2, TEXTURED = 3;

vec3 noise_dx, noise_dy; // of `local`, taken before any branch

// Value noise with cells of 1 unit; the mips average it where cells get smaller than a pixel.
float noise(vec3 p, float scale) {
    return textureGrad(sampler3D(noise_cells, tiled), p / 64.0, noise_dx * scale / 64.0, noise_dy * scale / 64.0).r;
}

float cell_random(vec2 cell) {
    return texelFetch(sampler3D(noise_cells, tiled), ivec3(ivec2(mod(cell, 64.0)), 5), 0).r;
}

// Coverage of lines of `width` every 1 unit, filtered over the pixel.
float lines(float x, float width) {
    float w = max(fwidth(x), 1e-5);
    float a = x + 0.5 * width - 0.5 * w, b = a + w;
    float covered = (floor(b) * width + min(fract(b), width)) - (floor(a) * width + min(fract(a), width));
    return clamp(covered / w, 0.0, 1.0);
}

layout(binding = 10) uniform texture2DArray land_color;
layout(binding = 11) uniform texture2DArray land_detail; // normal x, y, roughness
layout(binding = 13) uniform texture2D land_map; // normal x, z, half the track's share, meadow noise
layout(binding = 14) uniform texture2D land_noise; // broad, middle, dirt and copy noise, per sample
layout(binding = 15) uniform texture2D speckle; // 64 random values each way, mipmapped
layout(binding = 131) uniform sampler anisotropic;

vec3 land_n; // of the ground, with its fine relief

// One of the materials: two shifted copies, chosen by a slow noise, so that no tile repeats in view.
void land_material(int layer, vec2 p, vec2 dx, vec2 dy, float k, bool fine, out vec3 base, out vec3 detail) {
    const float tiles[4] = float[](2.3, 1.7, 2.6, 5.5);
    vec2 uv = p / tiles[layer];
    dx /= tiles[layer];
    dy /= tiles[layer];
    // far off one copy is enough
    float i = floor(k), mixed = smoothstep(0.4, 0.6, fract(k));
    if (distance(world, camera.xyz) > 14.0) mixed = step(0.5, mixed);
    base = vec3(0.0);
    detail = vec3(0.0);
    for (int side = 0; side < 2; side++) {
        float share = side == 0 ? 1.0 - mixed : mixed;
        if (share <= 0.0) continue;
        vec3 at = vec3(uv + sin(vec2(3.0, 7.0) * (i + float(side))), float(layer));
        base += share * textureGrad(sampler2DArray(land_color, anisotropic), at, dx, dy).rgb;
        if (fine) detail += share * textureGrad(sampler2DArray(land_detail, anisotropic), at, dx, dy).rgb;
    }
    if (!fine) detail = vec3(0.5, 0.5, 0.92);
}

const float GRASS_GREY = 0.49; // of the grass texture, weighted as below

void land_surface(inout vec3 base, inout float roughness) {
    vec2 p = world.xz, dx = noise_dx.xz, dy = noise_dy.xz;
    vec2 at = (p - LAND_ORIGIN + 0.5) / float(LAND), at_dx = dx / float(LAND), at_dy = dy / float(LAND);
    vec4 data = textureGrad(sampler2D(land_map, clamped), at, at_dx, at_dy);
    vec4 slow = textureGrad(sampler2D(land_noise, clamped), at, at_dx, at_dy);
    float track = 2.0 * data.z;
    vec3 n = vec3(data.x, sqrt(max(1.0 - dot(data.xy, data.xy), 0.04)), data.y);

    float broad = slow.r, middle = slow.g;
    float small = textureGrad(sampler2D(speckle, tiled), p * 1.3 / 64.0, dx * 1.3 / 64.0, dy * 1.3 / 64.0).r;
    float slope = 1.0 - n.y + 0.09 * (middle - 0.5);
    float rock = smoothstep(0.2, 0.42, slope);
    float dirt = 0.7 * max(smoothstep(0.72, 0.98, slow.b * 0.65 + 0.2 * middle + 0.15 * small), 0.7 * smoothstep(-2.2, -3.8, world.y));
    float road = smoothstep(0.3, 0.7, track + 0.6 * (small - 0.5));
    vec4 weights = vec4((1.0 - dirt), 0.9 * dirt, 0.0, 0.0) * (1.0 - rock);
    weights.w = rock;
    weights = weights * (1.0 - road) + vec4(0.0, 0.0, road, 0.0);

    int first = 0, second = 1;
    if (weights[1] > weights[0]) { first = 1; second = 0; }
    for (int i = 2; i < 4; i++) {
        if (weights[i] > weights[first]) { second = first; first = i; }
        else if (weights[i] > weights[second]) second = i;
    }
    float away = distance(world, camera.xyz);
    bool fine = away < 22.0;
    float k = slow.a * 8.0;
    const vec3 tints[4] = vec3[](vec3(1.0), vec3(0.95, 0.95, 0.85), vec3(0.85, 0.83, 0.78), vec3(0.62, 0.68, 0.74));
    vec3 color, detail;
    land_material(first, p, dx, dy, k, fine, color, detail);
    // the grass takes its colour from the place and only its grain from the texture
    vec3 grass = meadow_tint(p);
    color = first == 0 ? grass * clamp(dot(color, vec3(0.6, 1.2, 0.2)) / GRASS_GREY, 0.2, 2.4) : color * tints[first];
    if (weights[second] > 0.08) {
        vec3 other, other_detail;
        land_material(second, p, dx, dy, k, fine, other, other_detail);
        other = second == 0 ? grass * clamp(dot(other, vec3(0.6, 1.2, 0.2)) / GRASS_GREY, 0.2, 2.4) : other * tints[second];
        // the taller of the two shows through where they meet
        float a = weights[first] + 0.6 * dot(color, vec3(0.6, 1.2, 0.2)), b = weights[second] + 0.6 * dot(other, vec3(0.6, 1.2, 0.2));
        float top = max(a, b) - 0.15;
        float share = max(b - top, 0.0) / (max(a - top, 0.0) + max(b - top, 0.0));
        color = mix(color, other, share);
        detail = mix(detail, other_detail, share);
    }
    // the building plot is mown and ruled in metres
    float plot = 1.0 - smoothstep(29.0, 31.0, distance(p, vec2(-1.0, -4.0)));
    float grid = max(lines(world.x, 0.012), lines(world.z, 0.012));
    grid *= plot * (1.0 - road) * (1.0 - smoothstep(6.0, 22.0, away));
    // between the blades of the meadow it is dark
    base *= 1.0 - 0.4 * smoothstep(19.0, 28.0, distance(p, vec2(-1.0, -4.0))) * (1.0 - road) * (1.0 - smoothstep(8.0, 30.0, away));
    base = mix(color, vec3(0.3, 0.32, 0.27), 0.35 * grid);
    roughness = mix(clamp(detail.z, 0.8, 1.0), 0.92, smoothstep(12.0, 22.0, away));

    // tangent x is world x; the map's y points towards -z
    vec2 bend = (detail.xy * 2.0 - 1.0) * (1.0 - smoothstep(12.0, 22.0, away));
    land_n = normalize(n + 0.9 * vec3(bend.x, 0.0, -bend.y));
}

vec3 far_n; // of the far ground, with its crags

// Fields and woods low down, bare rock where steep and high, snow on the heights.
void far_surface(inout vec3 base, inout float roughness) {
    // high up the facets of the mesh show, as crags do
    vec3 face = normalize(cross(dFdx(world), dFdy(world)));
    if (face.y < 0.0) face = -face;
    vec3 n = normalize(mix(normalize(normal), face, 0.5 * smoothstep(90.0, 220.0, world.y)));
    vec2 to_sun = normalize(true_sun.xz + vec2(1e-4));
    float high = world.y;
    float broad = noise(world * 0.0061, 0.0061), middle = noise(world * 0.023, 0.023), fine = noise(world * 0.09, 0.09);
    float slope = 1.0 - n.y;

    float field = cell_random(floor((world.xz + 60.0 * vec2(broad, middle)) / 75.0));
    base = meadow_tint(world.xz * 0.21) * (0.7 + 0.6 * field);
    base = mix(base, vec3(0.13, 0.17, 0.05), smoothstep(0.78, 0.9, field));

    float wooded = 0.55 * broad + 0.3 * middle + 0.15 * fine + 0.6 * smoothstep(0.02, 0.16, slope) + 0.12 * smoothstep(30.0, 90.0, high);
    float woods = smoothstep(0.57, 0.63, wooded) * (1.0 - smoothstep(150.0, 240.0, high + 90.0 * (middle - 0.5)));
    // crowns, lit on the side towards the sun
    float crown = noise(world * 0.13, 0.13);
    float behind = noise((world + vec3(to_sun.x, 0.3, to_sun.y) * 4.0) * 0.13, 0.13);
    float side = clamp(0.5 + 2.5 * (crown - behind), 0.0, 1.0);
    vec3 forest = mix(vec3(0.006, 0.016, 0.012), vec3(0.034, 0.062, 0.02), side) * (0.55 + 0.9 * crown) * (0.6 + 0.8 * middle);
    base = mix(base, forest, woods);

    float gully = noise(world * vec3(0.019, 0.004, 0.019), 0.019);
    float crag = smoothstep(0.2, 0.36, slope + 0.22 * (middle - 0.5)) * smoothstep(70.0, 150.0, high);
    crag = max(crag, smoothstep(170.0, 270.0, high + 100.0 * (broad - 0.5)));
    vec3 rock = vec3(0.1, 0.105, 0.115) * (0.7 + 0.35 * gully + 0.25 * fine);
    base = mix(base, rock, crag);

    // snow lies longer away from the sun and not on the steepest faces
    float shaded = -dot(n.xz, to_sun);
    float snow = smoothstep(400.0, 500.0, high + 130.0 * (gully - 0.5) + 80.0 * shaded) * (1.0 - smoothstep(0.3, 0.55, slope + 0.25 * (fine - 0.5)));
    base = mix(base, vec3(0.36, 0.42, 0.52), snow);
    roughness = 0.95;

    const float step_across = 22.0;
    float here = noise(world * 0.017, 0.017);
    vec2 lean = vec2(noise((world + vec3(step_across, 0, 0)) * 0.017, 0.017), noise((world + vec3(0, 0, step_across)) * 0.017, 0.017)) - here;
    far_n = normalize(n - vec3(lean.x, 0.0, lean.y) * (1.6 * crag + 0.7 * woods));
}

void apply_pattern(int pattern, inout vec3 base, inout float roughness, inout float metallic) {
    if (pattern == 1) { // wood, grain along x
        float warp = noise(local * 3.0, 3.0) * 2.0;
        float ring = noise(local * vec3(1.5, 28.0, 28.0) + warp, 28.0);
        float grain = noise(local * vec3(8.0, 160.0, 160.0), 160.0);
        base *= 0.62 + 0.55 * ring + 0.2 * (grain - 0.5);
        roughness = clamp(roughness + 0.1 * (grain - 0.5), 0.05, 1.0);
    } else if (pattern == 2) { // brushed metal
        float streak = noise(local * vec3(6.0, 420.0, 420.0), 420.0) - 0.5;
        base *= 1.0 + 0.16 * streak;
        roughness = clamp(roughness + 0.25 * streak, 0.08, 1.0);
    } else if (pattern == 3) { // rubber
        base *= 0.8 + 0.4 * noise(local * 180.0, 180.0);
        roughness = max(roughness, 0.75);
    } else if (pattern == 4) { // concrete
        float n = 0.65 * noise(local * 2.5, 2.5) + 0.35 * noise(local * 37.0, 37.0);
        base *= 0.6 + 0.8 * n;
        roughness = max(roughness, 0.8);
    } else if (pattern == 5) { // brick
        vec3 n = abs(local_normal);
        vec2 p = n.x > max(n.y, n.z) ? local.zy : n.y > n.z ? local.xz : local.xy;
        vec2 cell = p / vec2(0.22, 0.075);
        cell.x += 0.5 * mod(floor(cell.y), 2.0);
        float mortar = max(lines(cell.x, 0.05), lines(cell.y, 0.14));
        float tone = cell_random(floor(cell));
        base = mix(base * (0.75 + 0.5 * tone) * (0.7 + 0.6 * noise(local * 60.0, 60.0)), vec3(0.45, 0.43, 0.4), mortar);
        roughness = max(roughness, 0.8);
    } else if (pattern == 6) { // glass
        roughness = min(roughness, 0.08);
        metallic = 0.0;
    } else if (pattern == 8 || pattern == 9) { // tiles, planks
        vec3 n = abs(local_normal);
        vec2 p = n.x > max(n.y, n.z) ? local.zy : n.y > n.z ? local.xz : local.xy;
        vec2 cell = p / (pattern == 8 ? vec2(0.2) : vec2(1.2, 0.14));
        if (pattern == 9) cell.x += cell_random(vec2(floor(cell.y), 7.0));
        float gap = pattern == 8 ? max(lines(cell.x, 0.03), lines(cell.y, 0.03)) : max(lines(cell.x, 0.004), lines(cell.y, 0.05));
        float tone = cell_random(floor(cell));
        if (pattern == 9) tone = 0.5 * tone + 0.5 * noise(local * vec3(3.0, 40.0, 40.0), 40.0);
        base = mix(base * (pattern == 8 ? 0.9 + 0.2 * tone : 0.6 + 0.8 * tone), base * 0.35, gap);
    } else if (pattern == 7) { // ground: patchy grass and a 1 m grid
        // `local` is world-sized and steady around the player
        float patches = noise(world * 0.21, 0.21) * 0.6 + noise(world * 0.93, 0.93) * 0.4;
        float clumps = noise(world * 4.3, 4.3);
        float blades = noise(world * 23.0, 23.0);
        base = mix(base, base * vec3(1.7, 1.2, 0.8), smoothstep(0.45, 0.75, patches));
        base *= 0.2 + 0.7 * blades + 0.9 * clumps;
        float grid = max(lines(world.x, 0.012), lines(world.z, 0.012));
        grid *= 1.0 - smoothstep(6.0, 25.0, distance(world, camera.xyz));
        base = mix(base, vec3(0.35, 0.37, 0.33), 0.4 * grid);
    } else if (pattern == 11) { // the far hills and mountains
        far_surface(base, roughness);
    }
}

layout(binding = 16) uniform texture2DArray tool_color;
layout(binding = 17) uniform texture2DArray tool_detail; // normal x, y, roughness, metal

// The maps of a tool's layer; its normal map is turned by the way the texture lies across the pixel.
vec3 tool_surface(int layer, inout vec3 base, inout float roughness, inout float metallic) {
    vec3 at = vec3(uv, float(layer));
    base *= texture(sampler2DArray(tool_color, anisotropic), at).rgb;
    vec4 detail = texture(sampler2DArray(tool_detail, anisotropic), at);
    roughness = clamp(detail.z, 0.04, 1.0);
    metallic = detail.w;
    vec3 n = normalize(normal);
    vec3 dp1 = dFdx(world), dp2 = dFdy(world);
    vec2 du1 = dFdx(uv), du2 = dFdy(uv);
    vec3 across = cross(dp2, n), down = cross(n, dp1);
    float side = sign(dot(dp1, across));
    vec3 t = (across * du1.x + down * du2.x) * side, b = (across * du1.y + down * du2.y) * side;
    float longest = max(dot(t, t), dot(b, b));
    if (longest <= 0.0) return n;
    vec2 bend = detail.xy * 2.0 - 1.0;
    float out_of = sqrt(max(1.0 - dot(bend, bend), 0.04));
    return normalize(inversesqrt(longest) * (t * bend.x - b * bend.y) + n * out_of);
}

vec4 paint_row(uint at) {
    return uintBitsToFloat(uvec4(paint[at], paint[at + 1u], paint[at + 2u], paint[at + 3u]));
}

vec4 palette(uint color) { // rgb and roughness
    return paint_row(color * 4u);
}

float segment(vec2 p, vec2 a, vec2 b) {
    vec2 d = b - a;
    return length(p - a - d * clamp(dot(p - a, d) / dot(d, d), 0.0, 1.0));
}

// Signed distance of a decal's drawing in the square from -1 to 1, negative inside.
float decal_shape(uint shape, vec2 q) {
    if (shape == 0u) // two racing stripes
        return max(abs(abs(q.x) - 0.36) - 0.2, abs(q.y) - 1.0);
    if (shape == 1u) { // arrow
        float shaft = max(abs(q.x) - 0.22, max(-q.y - 0.95, q.y - 0.1));
        float head = max(0.8 * abs(q.x) + 0.6 * (q.y - 1.0), 0.05 - q.y);
        return min(shaft, head);
    }
    if (shape == 2u) { // five-pointed star
        float sector = 2.0 * PI / 5.0;
        float a = abs(mod(atan(q.x, q.y) + 0.5 * sector, sector) - 0.5 * sector);
        vec2 p = length(q) * vec2(cos(a), sin(a));
        vec2 tip = vec2(1.0, 0.0), dent = 0.42 * vec2(cos(0.5 * sector), sin(0.5 * sector));
        vec2 e = dent - tip, w = p - tip;
        return -sign(e.x * w.y - e.y * w.x) * segment(p, tip, dent);
    }
    if (shape == 3u) { // flames rising from the lower edge
        float x = q.x * 2.0 + 0.25 * sin(q.y * 4.0);
        float tongue = 1.0 - abs(fract(x) * 2.0 - 1.0);
        float height = -0.55 + (0.75 + 0.7 * fract(sin(floor(x) * 12.9) * 43.7)) * pow(tongue, 1.6);
        return max(0.4 * (q.y - height), max(abs(q.x) - 0.98, -q.y - 0.95));
    }
    if (shape == 4u) // hazard band
        return max(abs(q.x) - 1.0, abs(q.y) - 0.5);
    if (shape == 5u) { // a gear with a star-like hub
        float a = atan(q.y, q.x), r = length(q);
        float rim = max(r - (0.82 + 0.14 * clamp(4.0 * cos(8.0 * a), -1.0, 1.0)), 0.52 - r);
        float hub = r - 0.16 - 0.16 * abs(cos(1.5 * a));
        return min(rim, hub);
    }
    // bolt
    const vec2 corners[6] = vec2[](vec2(0.15, 1.0), vec2(-0.55, -0.1), vec2(-0.05, -0.1), vec2(-0.25, -1.0),
                                   vec2(0.55, 0.15), vec2(0.05, 0.15));
    float near = 9.0, side = 1.0;
    for (int i = 0, j = 5; i < 6; j = i++) {
        vec2 a = corners[i], b = corners[j];
        near = min(near, segment(q, a, b));
        if ((a.y > q.y) != (b.y > q.y) && q.x < a.x + (q.y - a.y) / (b.y - a.y) * (b.x - a.x)) side = -side;
    }
    return side * near;
}

// Puts the sprayed paint and then the decals of the part over its surface.
void apply_paint(vec3 wx, vec3 wy, inout vec3 base, inout float roughness, inout float metallic, inout float alpha) {
    uint at = paint_at;
    mat3 rows = transpose(mat3(paint_row(at).xyz, paint_row(at + 4u).xyz, paint_row(at + 8u).xyz));
    vec3 p = rows * world + vec3(paint_row(at).w, paint_row(at + 4u).w, paint_row(at + 8u).w);
    vec3 n = rows * normalize(normal);
    vec3 half_size = vec3(uintBitsToFloat(paint[at + 12u]), uintBitsToFloat(paint[at + 13u]), uintBitsToFloat(paint[at + 14u]));
    vec3 a = abs(n);
    int k = a.x >= a.y && a.x >= a.z ? 0 : a.y >= a.z ? 1 : 2;
    uint face = uint(2 * k + (n[k] < 0.0 ? 1 : 0));
    vec3 out_of = vec3(0.0);
    out_of[k] = n[k] < 0.0 ? -1.0 : 1.0;
    vec3 up = k == 1 ? vec3(0.0, 0.0, -out_of.y) : vec3(0.0, 1.0, 0.0);
    vec3 right = cross(up, out_of);
    vec2 on = vec2(dot(p, right), dot(p, up));
    vec2 reach = vec2(dot(abs(right), half_size), dot(abs(up), half_size));

    uint canvas = paint[at + 16u + face];
    if (canvas != 0u) {
        uvec2 size = uvec2(paint[at + 22u + face] & 0xffffu, paint[at + 22u + face] >> 16);
        vec2 t = clamp((on / reach * 0.5 + 0.5) * vec2(size) - 0.5, vec2(0.0), vec2(size) - 1.0);
        uvec2 low = uvec2(t), high = min(low + 1u, size - 1u);
        vec2 f = t - vec2(low);
        vec4 sum = vec4(0.0);
        float rough = 0.0;
        for (int i = 0; i < 4; i++) {
            uvec2 c = uvec2((i & 1) != 0 ? high.x : low.x, (i & 2) != 0 ? high.y : low.y);
            uint index = c.y * size.x + c.x;
            uint texel = (paint[canvas + index / 4u] >> (8u * (index % 4u))) & 255u;
            float share = ((i & 1) != 0 ? f.x : 1.0 - f.x) * ((i & 2) != 0 ? f.y : 1.0 - f.y);
            float cover = share * float(texel & 15u) / 15.0;
            vec4 paint_color = palette(texel >> 4);
            sum += vec4(paint_color.rgb, 1.0) * cover;
            rough += paint_color.a * cover;
        }
        if (sum.a > 0.0) {
            // a little grain keeps the edge of a dab from showing its texels
            float cover = clamp(sum.a * (0.85 + 0.3 * noise(local * 90.0, 90.0)), 0.0, 1.0);
            if (sum.a > 0.999) cover = 1.0;
            base = mix(base, sum.rgb / sum.a, cover);
            roughness = mix(roughness, rough / sum.a, cover);
            metallic = mix(metallic, 0.0, cover);
            alpha = mix(alpha, 1.0, cover);
        }
    }

    uint count = paint[at + 15u];
    for (uint i = 0u; i < count; i++) {
        uint d = at + 28u + i * 6u;
        uint head = paint[d];
        if (((head >> 8) & 255u) != face) continue;
        float turn = uintBitsToFloat(paint[d + 3u]), size = uintBitsToFloat(paint[d + 4u]);
        mat2 back = mat2(cos(turn), -sin(turn), sin(turn), cos(turn));
        vec2 q = back * (on - vec2(uintBitsToFloat(paint[d + 1u]), uintBitsToFloat(paint[d + 2u]))) / size;
        if (max(abs(q.x), abs(q.y)) > 1.0) continue;
        vec2 qx = back * vec2(dot(rows * wx, right), dot(rows * wx, up)) / size;
        vec2 qy = back * vec2(dot(rows * wy, right), dot(rows * wy, up)) / size;
        float soft = max(0.5 * (length(qx) + length(qy)), 1e-4);
        uint shape = head & 255u;
        vec4 ink = palette((head >> 16) & 255u);
        float cover;
        if (shape >= 32u) { // a character of the board font, whose cells are twice as tall as wide
            vec2 cell = vec2(q.x, -q.y * 0.5) + 0.5;
            if (cell.x < 0.0 || cell.x > 1.0 || cell.y < 0.0 || cell.y > 1.0) continue;
            uint glyph = shape - 32u;
            vec2 grid = vec2(FONT_COLUMNS, FONT_ROWS), scale = vec2(1.0, -0.5) / grid;
            float value = textureGrad(sampler2D(font, linear), (vec2(glyph % FONT_COLUMNS, glyph / FONT_COLUMNS) + cell) / grid,
                                      qx * scale, qy * scale).r;
            cover = smoothstep(0.35, 0.65, value);
        } else {
            cover = clamp(0.5 - decal_shape(shape, q) / soft, 0.0, 1.0);
            if (shape == 4u && fract((q.x + q.y) * 1.6) > 0.5) ink.rgb = vec3(0.012);
        }
        // the one not yet stuck on shows faintly
        if ((head >> 24) != 0u) cover *= 0.6 + 0.2 * sin(camera.w * 6.0);
        base = mix(base, ink.rgb, cover);
        roughness = mix(roughness, ink.a, cover);
        metallic = mix(metallic, 0.0, cover);
        alpha = mix(alpha, 1.0, cover);
    }
}

// cells of 0.25 m round the player, see src/game/light.zig
layout(std140, binding = 286) uniform Grid { vec4 grid; }; // corner, w: 0 if there is none
layout(binding = 30) uniform texture3D grid_sky;   // sky seen and 1, both 0 inside something
layout(binding = 31) uniform texture3D grid_lamps; // lamps 0 to 3
layout(binding = 32) uniform texture3D grid_more_lamps;
const vec3 GRID_EXTENT = 0.25 * vec3(128.0, 48.0, 128.0);

float sky_openness(vec3 n, out vec3 grid_at, out vec2 grid_cell) {
    grid_at = (world + 0.2 * n - grid.xyz) / GRID_EXTENT;
    grid_cell = vec2(1.0);
    if (grid.w == 0.0 || any(greaterThan(abs(grid_at - 0.5), vec3(0.5)))) {
        grid_at.x = -1.0;
        return 1.0;
    }
    grid_cell = textureLod(sampler3D(grid_sky, clamped), grid_at, 0.0).rg;
    float seen = clamp(grid_cell.r / max(grid_cell.g, 0.004), 0.0, 1.0);
    // a little light stays in a shut room; towards the grid's sides all is open
    vec2 side = abs(grid_at.xz - 0.5);
    return mix(0.06 + 0.94 * seen, 1.0, smoothstep(0.44, 0.5, max(side.x, side.y)));
}

vec3 reflected(vec3 direction, float roughness) {
    return textureLod(sampler2D(prefiltered, linear), equirect(direction), roughness * environment.w).rgb;
}

void main() {
    int pattern = SURFACE == GROUND ? 10 : int(params.w + 0.5);
    vec3 base = color.rgb;
    float metallic = clamp(params.x, 0.0, 1.0);
    float roughness = clamp(params.y, 0.04, 1.0);
    noise_dx = dFdx(local);
    noise_dy = dFdy(local);
    land_n = far_n = vec3(0.0, 1.0, 0.0);
    vec3 tool_n = vec3(0.0);
    if (SURFACE == GROUND) land_surface(base, roughness);
    else if (SURFACE == TEXTURED) tool_n = tool_surface(max(pattern - 32, 0), base, roughness, metallic);
    else apply_pattern(pattern, base, roughness, metallic);
    float alpha = color.a;
    if (SURFACE == PAINTED && paint_at != 0u) {
        vec3 wx = dFdx(world), wy = dFdy(world);
        apply_paint(wx, wy, base, roughness, metallic, alpha);
    }

    vec3 n = SURFACE == TEXTURED ? tool_n : pattern == 10 ? land_n : pattern == 11 ? far_n : normalize(normal);
    vec3 to_camera = camera.xyz - world;
    float distance_to = length(to_camera);
    vec3 v = to_camera / max(distance_to, 1e-6);
    if (color.a < 1.0 && dot(n, v) < 0.0) n = -n;

    // Widen highlights where the normal changes within a pixel, or they sparkle.
    vec3 dx = dFdx(n), dy = dFdy(n);
    float variance = min(0.5 * (dot(dx, dx) + dot(dy, dy)), 0.18);
    float a = roughness * roughness;
    float a2 = min(a * a + variance, 1.0);
    roughness = sqrt(sqrt(a2));

    float nv = max(dot(n, v), 1e-4);
    vec3 f0 = mix(vec3(0.04), base, metallic);
    vec3 diffuse = base * (1.0 - metallic);

    vec3 grid_at;
    vec2 grid_cell;
    float sky_seen = sky_openness(n, grid_at, grid_cell);

    vec2 lut = textureLod(sampler2D(brdf_lut, clamped), vec2(nv, roughness), 0.0).rg;
    vec3 specular_ambient = reflected(reflect(-v, n), roughness) * (f0 * lut.x + lut.y) * sky_seen;
    vec3 ambient = diffuse * irradiance(n) * sky_seen * (1.0 - (f0 * lut.x + lut.y));
    if (SURFACE == GROUND) ambient = diffuse * plant_fill(n) * sky_seen;

    vec3 l = sun_direction.xyz;
    float nl = dot(n, l);
    vec3 direct_diffuse = vec3(0.0), direct_specular = vec3(0.0);
    if (nl > 0.0) {
        float shadow = sunlight(world, n, nl);
        vec3 h = normalize(v + l);
        float nh = max(dot(n, h), 0.0), vh = max(dot(v, h), 0.0);
        float d = a2 / (PI * pow(nh * nh * (a2 - 1.0) + 1.0, 2.0));
        float visibility = 0.5 / (nl * sqrt(nv * nv * (1.0 - a2) + a2) + nv * sqrt(nl * nl * (1.0 - a2) + a2) + 1e-5);
        vec3 f = f0 + (1.0 - f0) * pow(1.0 - vh, 5.0);
        vec3 light = sun_color.rgb * nl * shadow;
        direct_specular = d * visibility * f * light;
        direct_diffuse = diffuse / PI * (1.0 - f) * light;
        // grass lets the light through, so a meadow seen against a low sun glows
        if (SURFACE == GROUND) direct_diffuse += base * base.g * 1.6 * pow(max(-dot(v, l), 0.0), 3.0) * (1.0 - l.y) * light / nl * 0.25;
    }

    // lamps: nothing past their radius, and shadows from the light grid (cached 3D fetches per pixel)
    bool has_grid0 = false, has_grid1 = false;
    vec4 grid0 = vec4(1.0), grid1 = vec4(1.0);
    float inv_open = 1.0 / max(grid_cell.g, 0.004);
    for (int i = 0; i < 8 && lamps[i].position.w > 0.0; i++) {
        vec3 to_lamp = lamps[i].position.xyz - world;
        float d2 = dot(to_lamp, to_lamp), r = lamps[i].position.w;
        if (d2 >= r * r) continue;
        vec3 toward = to_lamp * inversesqrt(max(d2, 1e-6));
        float facing = dot(n, toward);
        if (facing <= 0.0) continue;
        float window = 1.0 - d2 * d2 / (r * r * r * r);
        vec3 light = lamps[i].color.rgb * facing * window * window / (d2 + 0.25);
        int channel = int(lamps[i].color.w) - 1;
        if (channel >= 0 && grid_at.x >= 0.0) {
            float reach;
            if (channel < 4) {
                if (!has_grid0) { grid0 = textureLod(sampler3D(grid_lamps, clamped), grid_at, 0.0); has_grid0 = true; }
                reach = clamp(grid0[channel] * inv_open, 0.0, 1.0);
            } else {
                if (!has_grid1) { grid1 = textureLod(sampler3D(grid_more_lamps, clamped), grid_at, 0.0); has_grid1 = true; }
                reach = clamp(grid1[channel & 3] * inv_open, 0.0, 1.0);
            }
            light *= reach;
        }
        float nh = max(dot(n, normalize(v + toward)), 0.0);
        float spread = max(a2, 0.02);
        direct_diffuse += diffuse / PI * light;
        direct_specular += f0 * spread / (4.0 * PI * pow(nh * nh * (spread - 1.0) + 1.0, 2.0)) * light;
    }

    vec3 lit = ambient + direct_diffuse + base * params.z;
    vec3 shine = specular_ambient + direct_specular;
    if (SURFACE == GROUND) shine *= 0.3; // turf has no sheen
    // highlights stay bright but too weak to bloom into blobs
    shine /= max(1.0, max(shine.r, max(shine.g, shine.b)) * sun_color.w / 1.6);
    vec3 total = lit + shine;
    if (alpha < 1.0) { // reflections stay at full strength on see-through surfaces
        float fresnel = pow(1.0 - nv, 5.0);
        alpha = clamp(alpha + fresnel * (1.0 - alpha), 0.0, 1.0);
        total = lit + shine / max(alpha, 0.05);
    }

    // the mountains stand in more air than they are metres away, which turns them blue
    float air_depth = pattern == 11 ? 1.0 + 1.3 * smoothstep(700.0, 2000.0, distance_to) : 1.0;
    total = atmosphere(total, camera.xyz + (world - camera.xyz) * air_depth, camera.xyz);
    result = vec4(total, alpha);
}
