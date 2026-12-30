struct Lamp {
    vec4 position; // w: radius, 0 for none
    vec4 color;
};

layout(std140, binding = 257) uniform Frame {
    mat4 view_proj, world_from_view, view_from_world, light_proj; // light_proj: of the middle shadowed square
    vec4 tangents;      // of the view's angles: left, right, up, down
    vec4 camera;        // position, time
    vec4 sun_direction; // of the main light, the sun or the moon; w: how dark its shadows are
    vec4 sun_color;     // irradiance, exposure
    vec4 environment;   // share of the second sky map, turn of the stars, near shadow texel in metres, last prefiltered mip
    vec4 sh[9];         // irradiance / pi
    Lamp lamps[8];
    mat4 far_proj[2];   // of the two shadow maps of the whole land
    vec4 far_shadow;    // x: share of the second, yz: the near square in the middle one, w: how many times smaller it is
    vec4 haze;          // radiance of the horizon, w: how much it is night
    vec4 glare;         // of the haze towards the light, w: 1 while that is the sun
    vec4 true_sun;      // towards the sun also at night, w: strength of the main light
    vec4 moon;          // towards it, w: share of the second cloud map
    vec4 head;          // the player, the same for both eyes
};

const float PI = 3.14159265;

vec2 equirect(vec3 d) {
    return vec2(atan(d.z, d.x) / (2.0 * PI) + 0.5, acos(clamp(d.y, -1.0, 1.0)) / PI);
}
