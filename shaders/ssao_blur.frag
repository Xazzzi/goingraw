#version 450
layout(location = 0) out vec4 result;
layout(binding = 0) uniform texture2D ao;
layout(binding = 1) uniform texture2D depth;
layout(binding = 128) uniform sampler nearest;

void main() {
    vec2 texel = 1.0 / vec2(textureSize(sampler2D(ao, nearest), 0));
    ivec2 at = ivec2(gl_FragCoord.xy);
    ivec2 last = textureSize(sampler2D(depth, nearest), 0) - 1;
    // occlusion was computed from the lower right of the four depth texels under each of its own
    float centre = texelFetch(sampler2D(depth, nearest), min(at * 2 + 1, last), 0).r;
    float sum = 0.0, total = 0.0;
    for (int y = -2; y < 2; y += 2)
        for (int x = -2; x < 2; x += 2) {
            // between four texels, listed as below left, below right, above right, above left
            vec4 four = textureGather(sampler2D(ao, nearest), (vec2(at + ivec2(x, y)) + 1.0) * texel);
            const ivec2 order[4] = ivec2[](ivec2(0, 1), ivec2(1, 1), ivec2(1, 0), ivec2(0, 0));
            for (int i = 0; i < 4; i++) {
                ivec2 p = clamp(at + ivec2(x, y) + order[i], ivec2(0), last / 2);
                float d = texelFetch(sampler2D(depth, nearest), min(p * 2 + 1, last), 0).r;
                float weight = max(1.0 - abs(d - centre) / (0.04 * centre + 1e-6), 0.001);
                sum += four[i] * weight;
                total += weight;
            }
        }
    result = vec4(sum / total);
}
