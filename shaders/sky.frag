#version 450
#extension GL_GOOGLE_include_directive : require
#include "frame.glsl"
#include "sky.glsl"

layout(location = 0) in vec2 uv;
layout(location = 0) out vec4 result;
layout(binding = 7) uniform texture2D sky_a;
layout(binding = 19) uniform texture2D sky_b;
layout(binding = 20) uniform texture2D clouds_a;
layout(binding = 21) uniform texture2D clouds_b;
layout(binding = 8) uniform texture3D noise_cells;
layout(binding = 128) uniform sampler linear; // wraps across, clamps down
layout(binding = 130) uniform sampler tiled;

// Points of light in the cells of a grid around the eye, turning about the pole.
float stars(vec3 d) {
    const vec3 pole = normalize(vec3(0.0, 0.72, 0.69));
    float c = cos(environment.y), s = sin(environment.y);
    d = d * c + cross(pole, d) * s + pole * dot(pole, d) * (1.0 - c);
    vec3 p = d * 90.0;
    ivec3 cell = ivec3(floor(p));
    vec4 r = vec4(texelFetch(sampler3D(noise_cells, tiled), cell & 63, 0).r, texelFetch(sampler3D(noise_cells, tiled), (cell + 17) & 63, 0).r,
                  texelFetch(sampler3D(noise_cells, tiled), (cell + 31) & 63, 0).r, texelFetch(sampler3D(noise_cells, tiled), (cell + 47) & 63, 0).r);
    float far = length(fract(p) - 0.25 - 0.5 * r.xyz);
    float bright = pow(max(r.w - 0.8, 0.0) * 5.0, 3.0);
    return bright * (1.0 - smoothstep(0.04, 0.16, far));
}

void main() {
    vec3 view = vec3(mix(tangents.x, tangents.y, uv.x), mix(tangents.z, tangents.w, uv.y), -1.0);
    vec3 d = normalize(mat3(world_from_view) * view);
    vec2 at = equirect(d);
    vec3 color = mix(textureLod(sampler2D(sky_a, linear), at, 0.0).rgb, textureLod(sampler2D(sky_b, linear), at, 0.0).rgb, environment.x);
    if (d.y > 0.0) {
        float high = sqrt(asin(min(d.y, 1.0)) / 1.5707963);
        float texel = 0.5 / float(textureSize(sampler2D(clouds_a, linear), 0).y);
        vec2 where = vec2(at.x, clamp(high, texel, 1.0 - texel));
        vec4 cloud = mix(textureLod(sampler2D(clouds_a, linear), where, 0.0), textureLod(sampler2D(clouds_b, linear), where, 0.0), moon.w);

        vec3 beyond = vec3(0.0);
        float sun_off = length(d - true_sun.xyz);
        if (sun_off < 0.02) {
            vec3 through = sun_transmittance(GROUND_RADIUS + EYE, max(true_sun.y, 0.0));
            beyond += through * 40.0 * (1.0 - smoothstep(0.0075, 0.0095, sun_off));
        }
        float moon_off = length(d - moon.xyz);
        float face = 1.0 - smoothstep(0.009, 0.014, moon_off);
        beyond += vec3(0.55, 0.6, 0.72) * face * (0.08 + 0.35 * haze.w);
        beyond += vec3(0.02, 0.03, 0.055) * haze.w * exp(-moon_off * 14.0);
        if (haze.w > 0.0) beyond += stars(d) * 0.55 * haze.w * smoothstep(0.02, 0.3, d.y) * (1.0 - face);

        float risen = smoothstep(0.0, 0.03, d.y);
        color = mix(color, (color + beyond) * cloud.a + cloud.rgb, risen);
    }
    result = vec4(color, 1.0);
}
