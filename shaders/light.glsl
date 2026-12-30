// The sky's light and the sun's through the shadow maps. Needs frame.glsl.
layout(binding = 2) uniform texture2D shadow_map;
layout(binding = 18) uniform texture2D far_map_a;
layout(binding = 19) uniform texture2D far_map_b;
layout(binding = 129) uniform samplerShadow compare;

vec3 irradiance(vec3 n) {
    vec3 e = sh[0].rgb * 0.282095
        + sh[1].rgb * 0.488603 * n.y + sh[2].rgb * 0.488603 * n.z + sh[3].rgb * 0.488603 * n.x
        + sh[4].rgb * 1.092548 * n.x * n.y + sh[5].rgb * 1.092548 * n.y * n.z
        + sh[6].rgb * 0.315392 * (3.0 * n.z * n.z - 1.0) + sh[7].rgb * 1.092548 * n.x * n.z
        + sh[8].rgb * 0.546274 * (n.x * n.x - n.y * n.y);
    return max(e, vec3(0.0));
}

float luma(vec3 c) {
    return dot(c, vec3(0.21, 0.72, 0.07));
}

// Plants in shade are lit green by their neighbours and the ground more than blue by the sky.
vec3 plant_fill(vec3 n) {
    vec3 sky = irradiance(n);
    return mix(sky, vec3(luma(sky)), 0.7) * vec3(3.6, 3.9, 2.2);
}


// each compare blends 2x2 texels, so together they make an even 3x3 filter
const vec2 TAPS[4] = vec2[](vec2(-0.5, -0.5), vec2(0.5, -0.5), vec2(-0.5, 0.5), vec2(0.5, 0.5));

// What one of the maps of the whole land lets through.
// Far off a single compare does, which halves the cost over most of the view.
float far_light(texture2D map, mat4 proj, vec3 at, bool soft) {
    vec4 p = proj * vec4(at, 1.0);
    if (max(abs(p.x), abs(p.y)) >= 1.0 || p.z >= 1.0) return 1.0;
    vec2 uv = vec2(0.5 + 0.5 * p.x, 0.5 - 0.5 * p.y);
    vec2 texel = 1.0 / vec2(textureSize(sampler2DShadow(map, compare), 0));
    float z = p.z - 0.2 * length(vec3(proj[0].z, proj[1].z, proj[2].z));
    if (!soft) return textureLod(sampler2DShadow(map, compare), vec3(uv, z), 0.0);
    float lit = 0.0;
    for (int i = 0; i < 4; i++) lit += textureLod(sampler2DShadow(map, compare), vec3(uv + TAPS[i] * texel, z), 0.0);
    return lit * 0.25;
}

float far_sun(vec3 at, bool soft) {
    float share = far_shadow.x, lit = 0.0;
    if (share < 0.999) lit += (1.0 - share) * far_light(far_map_a, far_proj[0], at, soft);
    if (share > 0.001) lit += share * far_light(far_map_b, far_proj[1], at, soft);
    return lit;
}

// Places in the near and the middle square, side by side in one map; -1 to 1 across each.
vec2 near_place(vec4 p) {
    return p.xy * far_shadow.w + far_shadow.yz;
}

float square_weight(vec2 at) {
    return 1.0 - smoothstep(0.85, 0.98, max(abs(at.x), abs(at.y)));
}

float square_light(vec2 at, float z, float left, bool soft) {
    vec2 uv = vec2(left + 0.25 + 0.25 * at.x, 0.5 - 0.5 * at.y);
    if (!soft) return textureLod(sampler2DShadow(shadow_map, compare), vec3(uv, z), 0.0);
    vec2 texel = 1.0 / vec2(textureSize(sampler2DShadow(shadow_map, compare), 0));
    float lit = 0.0;
    for (int i = 0; i < 4; i++) lit += textureLod(sampler2DShadow(shadow_map, compare), vec3(uv + TAPS[i] * texel, z), 0.0);
    return lit * 0.25;
}

float sunlight(vec3 world, vec3 n, float facing) {
    if (sun_direction.w == 0.0) return 1.0;
    float slant = 1.0 + 2.0 * (1.0 - facing);
    float lit = far_sun(world + n * 0.18 * slant, distance(world, camera.xyz) < 30.0);

    vec4 p = light_proj * vec4(world + n * environment.z * slant, 1.0);
    if (p.z >= 1.0) return mix(1.0, lit, sun_direction.w);
    vec2 at = near_place(p);
    float close = square_weight(at), local = 1.0;
    if (close < 1.0) {
        vec4 q = light_proj * vec4(world + n * environment.z * far_shadow.w * slant, 1.0);
        float middle = square_weight(q.xy);
        if (middle > 0.0) local = mix(1.0, square_light(q.xy, q.z - 0.0003, 0.5, true), middle);
    }
    if (close > 0.0) local = mix(local, square_light(at, p.z - 0.000075, 0.0, true), close);
    return mix(1.0, min(lit, local), sun_direction.w);
}

// One compare in each map, for what is shaded at its vertices.
float sunlight_point(vec3 world) {
    if (sun_direction.w == 0.0) return 1.0;
    float lit = far_sun(world, false);
    vec4 p = light_proj * vec4(world, 1.0);
    vec2 at = near_place(p);
    float middle = square_weight(p.xy);
    if (p.z < 1.0 && middle > 0.0) {
        bool close = max(abs(at.x), abs(at.y)) < 0.98;
        float local = close ? square_light(at, p.z - 0.0002, 0.0, false) : square_light(p.xy, p.z - 0.0004, 0.5, false);
        lit = min(lit, mix(1.0, local, middle));
    }
    return mix(1.0, lit, sun_direction.w);
}

// The light of the lamps in reach, per unit of albedo.
vec3 lamp_light(vec3 world, vec3 n) {
    vec3 sum = vec3(0.0);
    for (int i = 0; i < 8 && lamps[i].position.w > 0.0; i++) {
        vec3 to_lamp = lamps[i].position.xyz - world;
        float d2 = dot(to_lamp, to_lamp), r = lamps[i].position.w;
        if (d2 >= r * r) continue;
        float window = 1.0 - d2 * d2 / (r * r * r * r);
        sum += lamps[i].color.rgb * max(dot(n, to_lamp * inversesqrt(max(d2, 1e-6))), 0.0) * window * window / (d2 + 0.25);
    }
    return sum / PI;
}
