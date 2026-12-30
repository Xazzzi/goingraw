#pragma once
// The atmosphere of shaders/sky.glsl again on the CPU, for the light that the sky and the ground give.

namespace sky {

struct State {
    float sun[3];        // towards it
    float light[3];      // towards the main light: the sun, or the moon at night
    float irradiance[3]; // of the main light, reddened by the air
    float strength;      // 0 to 1, none in the twilight that hides the change from sun to moon
    float day;           // 1 while the main light is the sun
    float night;         // 0 to 1
    float exposure;
};

State state(const float sun[3], const float moon[3]);

struct Ambient {
    float sh[9][3];  // irradiance / pi
    float ground[3]; // radiance of the land below the horizon
    float haze[3];   // radiance of the horizon
    float zenith[3];
};

Ambient ambient(const State& state);

} // namespace sky
