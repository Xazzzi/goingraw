// The table of src/terrain.zig: one sample a metre.
struct LandSample { float height; uint data; }; // normal x, z as signed bytes, then the track's share
layout(std430, binding = 12) readonly buffer LandTable { LandSample land_table[]; };
const int LAND = 512;
const float LAND_ORIGIN = -256.0;

LandSample land_sample(ivec2 c) {
    c = clamp(c, ivec2(0), ivec2(LAND - 1));
    return land_table[c.y * LAND + c.x];
}

float land_hash(vec2 cell) {
    uvec2 q = uvec2(ivec2(cell)) * uvec2(0x8da6b343u, 0xd8163841u);
    uint h = (q.x ^ q.y) * 0x2c1b3c6du;
    return float(h >> 8) / 16777216.0;
}

float land_value(vec2 p) {
    vec2 i = floor(p), f = p - i;
    f = f * f * (3.0 - 2.0 * f);
    return mix(mix(land_hash(i), land_hash(i + vec2(1, 0)), f.x), mix(land_hash(i + vec2(0, 1)), land_hash(i + vec2(1, 1)), f.x), f.y);
}

// The linear colour of the grass at a place, for the ground and the blades alike.
vec3 meadow_tint(vec2 p) {
    float broad = land_value(p / 53.0), middle = land_value(p / 17.0 + 31.7), small = land_value(p / 4.3 + 11.3);
    vec3 color = mix(vec3(0.03, 0.088, 0.018), vec3(0.07, 0.16, 0.03), smoothstep(0.2, 0.8, 0.65 * middle + 0.35 * small));
    color = mix(color, vec3(0.12, 0.16, 0.042), smoothstep(0.45, 0.95, 0.7 * broad + 0.3 * small));
    return color * (0.85 + 0.3 * broad);
}
