#version 450
#extension GL_GOOGLE_include_directive : require
#include "frame.glsl"
#include "land.glsl"
#include "light.glsl"

layout(location = 0) in vec3 world;
layout(location = 1) in vec3 normal;
layout(location = 2) in vec2 uv;
layout(location = 3) flat in vec4 tint;
layout(location = 4) flat in float bark;
layout(location = 5) in vec3 through;
layout(location = 6) in vec3 inscatter;
layout(location = 0) out vec4 result;

layout(binding = 10) uniform texture2DArray land_color;
layout(binding = 11) uniform texture2DArray land_detail; // normal x, y, roughness
layout(binding = 131) uniform sampler anisotropic;

void main() {
    vec3 n = normalize(normal);
    vec2 at = uv * vec2(1.0, 2.0);
    vec3 albedo;
    if (bark > 1.5) { // birch: white, with dark level marks and a dark foot
        float mark = land_value(at * vec2(5.0, 22.0)) * 0.65 + land_value(at * vec2(13.0, 55.0)) * 0.35;
        float patches = land_value(at * vec2(2.0, 6.0) + 7.3);
        albedo = vec3(0.55, 0.53, 0.48) * (0.8 + 0.4 * patches);
        albedo = mix(albedo, vec3(0.025, 0.022, 0.018), max(smoothstep(0.62, 0.72, mark), smoothstep(0.35, 0.02, uv.y)));
    } else {
        vec3 where = vec3(at, 4.0 + bark);
        albedo = texture(sampler2DArray(land_color, anisotropic), where).rgb;
        vec2 bend = texture(sampler2DArray(land_detail, anisotropic), where).xy * 2.0 - 1.0;
        // the normal map turned by the way the texture lies across the pixel
        vec3 dp1 = dFdx(world), dp2 = dFdy(world);
        vec2 du1 = dFdx(at), du2 = dFdy(at);
        vec3 across = cross(dp2, n), down = cross(n, dp1);
        float side = sign(dot(dp1, across));
        vec3 t = (across * du1.x + down * du2.x) * side, b = (across * du1.y + down * du2.y) * side;
        float longest = max(dot(t, t), dot(b, b));
        if (longest > 0.0)
            n = normalize(inversesqrt(longest) * (t * bend.x - b * bend.y) + n * sqrt(max(1.0 - dot(bend, bend), 0.04)));
    }
    albedo *= tint.rgb * (bark > 0.5 && bark < 1.5 ? 1.2 : 1.0);
    float nl = max(dot(n, sun_direction.xyz), 0.0);
    vec3 sun = nl > 0.0 ? sun_color.rgb * nl * sunlight(world, n, nl) / PI : vec3(0.0);
    // trunks stand in the woods' own green light
    vec3 total = albedo * (irradiance(n) * 0.8 + 0.25 * plant_fill(n) + sun + lamp_light(world, n));
    result = vec4(total * through + inscatter, 1.0);
}
