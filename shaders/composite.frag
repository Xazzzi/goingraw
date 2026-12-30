#version 450
#extension GL_GOOGLE_include_directive : require
#include "frame.glsl"
#include "color.glsl"

layout(location = 0) in vec2 uv;
layout(location = 0) out vec4 result;
layout(binding = 0) uniform texture2D scene;
layout(binding = 1) uniform texture2D bloom;
layout(binding = 2) uniform texture2D ao;
layout(binding = 3) uniform texture2D depth;
layout(binding = 128) uniform sampler linear;
layout(push_constant) uniform Push { float exposure; float ssao; float glow; float vignette; };

const float GLOW_REACH = 0.31, DISC = 0.016, RAYS = 14.0; // the first two in radians

// The glow about the main light and, for the sun, the star that its brightness draws in an eye.
vec3 sun_glow() {
    vec3 to = mat3(view_from_world) * sun_direction.xyz;
    // at infinity and faded by the angle to the view alone, so that both eyes agree
    float ahead = smoothstep(0.62, 0.8, -to.z) * true_sun.w;
    if (ahead <= 0.0 || sun_direction.y < 0.0) return vec3(0.0);
    vec3 ray = normalize(vec3(mix(tangents.x, tangents.y, uv.x), mix(tangents.z, tangents.w, uv.y), -1.0));
    vec3 right = normalize(cross(to, vec3(0.0, 1.0, 0.0)));
    vec2 off = vec2(dot(ray, right), dot(ray, cross(right, to)));
    float angle = length(off);
    if (angle > GLOW_REACH || dot(ray, to) < 0.0) return vec3(0.0);

    // what of the light's disc is open sky
    ivec2 size = textureSize(sampler2D(depth, linear), 0);
    float open = 0.0;
    for (int i = 0; i < 12; i++) {
        float turn = float(i) * 2.399963, out_to = DISC * sqrt((float(i) + 0.5) / 12.0);
        vec3 tap = to + right * cos(turn) * out_to + cross(right, to) * sin(turn) * out_to;
        vec2 at = (tap.xy / -tap.z - tangents.xz) / (tangents.yw - tangents.xz);
        ivec2 texel = clamp(ivec2(at * vec2(size)), ivec2(0), size - 1);
        open += texelFetch(sampler2D(depth, linear), texel, 0).r == 0.0 ? 1.0 / 12.0 : 0.0;
    }
    if (open <= 0.0) return vec3(0.0);

    float fade = 1.0 - smoothstep(0.55 * GLOW_REACH, GLOW_REACH, angle);
    float halo = 0.4 * exp(-angle * 28.0) + 0.12 * exp(-angle * 9.0);
    float star = 0.0;
    if (glare.w > 0.0) {
        float along = atan(off.y, off.x) / (2.0 * PI) * RAYS;
        float k = mod(floor(along + 0.5), RAYS);
        float chance = fract(sin(k * 91.7 + 3.1) * 437.5);
        float across = angle * sin((along - floor(along + 0.5) + 0.22 * (chance - 0.5)) * 2.0 * PI / RAYS);
        float wide = 0.0009 + 0.0022 * angle;
        star = 1.3 * exp(-across * across / (wide * wide)) * exp(-angle / (0.035 + 0.075 * chance * chance));
    }
    vec3 tint = sun_color.rgb / max(max(sun_color.r, sun_color.g), max(sun_color.b, 1e-4));
    float strength = glare.w > 0.0 ? 1.0 : 0.25;
    return tint * (halo + star) * fade * open * open * ahead * strength;
}

void main() {
    vec3 c = textureLod(sampler2D(scene, linear), uv, 0.0).rgb;
    if (ssao != 0.0) c *= mix(1.0, textureLod(sampler2D(ao, linear), uv, 0.0).r, 0.85);
    if (glow != 0.0) c += textureLod(sampler2D(bloom, linear), uv, 0.0).rgb * 0.12;
    c = aces(c * exposure);
    // what is drawn over the world at the near plane keeps its colours
    if (texelFetch(sampler2D(depth, linear), ivec2(gl_FragCoord.xy), 0).r < 0.9) {
        // warmer lights, cooler shadows, a little more colour
        float grey = dot(c, vec3(0.2126, 0.7152, 0.0722));
        c = max(mix(vec3(grey), c, 1.1), 0.0);
        c *= mix(vec3(0.96, 0.99, 1.05), vec3(1.035, 1.0, 0.955), smoothstep(0.02, 0.5, grey));
        if (glow != 0.0) c += sun_glow() * (1.0 - c);
    }
    if (vignette != 0.0) {
        vec2 d = uv - 0.5;
        c *= 1.0 - 0.35 * smoothstep(0.12, 0.5, dot(d, d));
    }
    // dithered against banding in the sky
    float noise = fract(52.9829189 * fract(dot(gl_FragCoord.xy, vec2(0.06711056, 0.00583715))));
    result = vec4(to_srgb(c) + (noise - 0.5) / 255.0, 1.0);
}
