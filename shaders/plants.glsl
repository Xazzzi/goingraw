// How plants move in the wind. Needs frame.glsl. Both eyes and the shadow pass give the same.
const vec3 WIND = vec3(0.8, 0.0, 0.6);

// `local` is in units of the plant's height, `root` where it stands.
vec3 sway(vec3 local, float height, vec3 root) {
    float phase = dot(root.xz, vec2(0.37, 0.61)), t = camera.w;
    float gust = sin(t * 1.1 + phase) + 0.45 * sin(t * 2.3 + phase * 1.7);
    float reach = max(local.y, 0.0) * (local.y * local.y + 0.7 * length(local.xz));
    return WIND * (gust * 0.006 * height * reach);
}

// The small shiver of single leaves.
vec3 flutter(vec3 world) {
    return vec3(0.6, 0.8, -0.6) * (0.01 * sin(camera.w * 6.0 + dot(world, vec3(2.1, 3.7, 2.9))));
}
