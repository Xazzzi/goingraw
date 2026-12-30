#include "gr_sky.h"

#include <algorithm>
#include <cmath>
#include <cstring>

namespace sky {
namespace {

constexpr float pi = 3.14159265f;
// The constants of shaders/sky.glsl, in kilometres.
constexpr float groundRadius = 6360, topRadius = 6460, eye = 0.3f;
constexpr float rayleigh[3] = {5.802e-3f, 13.558e-3f, 33.1e-3f}, rayleighHeight = 8;
constexpr float mieScatter = 8.0e-3f, mieExtinction = 8.8e-3f, mieHeight = 1.2f, mieG = 0.78f;
constexpr float ozone[3] = {0.650e-3f, 1.881e-3f, 0.085e-3f};
constexpr float solar = 13; // irradiance above the air

float smooth(float low, float high, float x) {
    const float t = std::clamp((x - low) / (high - low), 0.0f, 1.0f);
    return t * t * (3 - 2 * t);
}

// Schueler's approximation of the air mass, times the density at the start.
float column(float r, float mu, float height) {
    const float c = std::sqrt(pi / 2 * r / height);
    const float here = std::exp(-(r - groundRadius) / height);
    if (mu >= 0) return height * here * c / ((c - 1) * mu + 1);
    const float low = std::sqrt(std::max(1 - mu * mu, 0.0f)) * r;
    const float c0 = std::sqrt(pi / 2 * low / height);
    return height * (2 * c0 * std::exp(std::min((groundRadius - low) / height, 30.0f)) - here * c / (1 - (c - 1) * mu));
}

// The share of the sunlight that reaches a point at radius r, the sun mu above its level.
void transmittance(float r, float mu, float out[3]) {
    const float low = std::sqrt(std::max(1 - mu * mu, 0.0f)) * r;
    const float lit = mu >= 0 ? 1 : smooth(groundRadius - 4, groundRadius + 4, low);
    const float u = std::clamp((r - groundRadius - 10) / 30, 0.0f, 1.0f);
    const float above = 15 * (u < 0.5f ? 1 - 2 * u * u : 2 * (1 - u) * (1 - u));
    const float shell = low / (groundRadius + 25);
    const float ozonePath = above / std::sqrt(std::max(1 - shell * shell, 0.02f));
    const float airR = column(r, mu, rayleighHeight), airM = column(r, mu, mieHeight);
    for (int i = 0; i < 3; i++)
        out[i] = lit * std::exp(-(rayleigh[i] * airR + mieExtinction * airM + ozone[i] * ozonePath));
}

// Radiance of the sky towards d, d[1] >= 0.
void radiance(const float d[3], const State& s, float out[3]) {
    const float r0 = groundRadius + eye;
    const float b = r0 * d[1];
    const float end = -b + std::sqrt(b * b - r0 * r0 + topRadius * topRadius);
    const float mu = d[0] * s.sun[0] + d[1] * s.sun[1] + d[2] * s.sun[2];
    const float phaseR = 3 / (16 * pi) * (1 + mu * mu);
    const float g2 = mieG * mieG;
    const float phaseM = 3 / (8 * pi) * (1 - g2) * (1 + mu * mu) / ((2 + g2) * std::pow(1 + g2 - 2 * mieG * mu, 1.5f));
    float depth[3] = {}, sum[3] = {};
    constexpr int steps = 16;
    for (int i = 0; i < steps; i++) {
        const float along = (i + 0.5f) / steps;
        const float t = end * along * along, dt = end * 2 * along / steps;
        const float p[3] = {d[0] * t, r0 + d[1] * t, d[2] * t};
        const float r = std::sqrt(p[0] * p[0] + p[1] * p[1] + p[2] * p[2]);
        const float h = std::max(r - groundRadius, 0.0f);
        const float densityR = std::exp(-h / rayleighHeight), densityM = std::exp(-h / mieHeight);
        const float densityO = std::max(1 - std::fabs(h - 25) / 15, 0.0f);
        const float muSun = (p[0] * s.sun[0] + p[1] * s.sun[1] + p[2] * s.sun[2]) / r;
        float sunlit[3];
        transmittance(r, muSun, sunlit);
        const float again = smooth(-0.25f, 0.4f, muSun);
        float high[3];
        transmittance(groundRadius + 8, std::max(muSun, 0.0f), high);
        // violet rather than red where the sun is low
        const float multiple[3] = {0.03f * high[1], 0.036f * high[1], 0.078f * high[1]};
        for (int c = 0; c < 3; c++) {
            const float scatterR = rayleigh[c] * densityR, scatterM = mieScatter * densityM;
            const float extinction = scatterR + mieExtinction * densityM + ozone[c] * densityO;
            const float view = std::exp(-(depth[c] + 0.5f * extinction * dt));
            sum[c] += view * dt * solar * ((scatterR * phaseR + scatterM * phaseM) * sunlit[c] + (scatterR + scatterM) * multiple[c] * again);
            depth[c] += extinction * dt;
        }
    }
    const float up = std::sqrt(d[1]);
    const float low[3] = {0.008f, 0.014f, 0.032f}, high[3] = {0.0025f, 0.006f, 0.022f};
    for (int c = 0; c < 3; c++) out[c] = sum[c] + s.night * (low[c] + (high[c] - low[c]) * up);
}

} // namespace

State state(const float sun[3], const float moon[3]) {
    State s{};
    const float height = sun[1];
    s.day = height > -0.045f ? 1 : 0;
    s.night = smooth(0.02f, -0.1f, height);
    for (int i = 0; i < 3; i++) s.sun[i] = sun[i], s.light[i] = s.day > 0 ? sun[i] : moon[i];
    if (s.day > 0) {
        s.strength = smooth(-0.02f, 0.07f, height);
        transmittance(groundRadius + eye, std::max(height, 0.0f), s.irradiance);
        // a low sun is made stronger than the air would have it, so that mornings and evenings glow
        const float low = 1 + 0.3f * smooth(0.8f, 0.3f, height);
        for (float& value : s.irradiance) value *= solar * low * s.strength;
    } else {
        s.strength = smooth(-0.07f, -0.16f, height) * smooth(0.02f, 0.15f, moon[1]);
        const float moonlight[3] = {0.07f, 0.1f, 0.17f};
        for (int i = 0; i < 3; i++) s.irradiance[i] = moonlight[i] * s.strength;
    }
    // the eye opens as the sun goes down
    s.exposure = 0.42f + 0.33f * smooth(0.8f, 0.28f, height) + 0.65f * smooth(0.26f, 0.08f, height) + 2.6f * smooth(0.07f, -0.05f, height) +
                 1.4f * smooth(-0.05f, -0.2f, height);
    return s;
}

Ambient ambient(const State& s) {
    Ambient a{};
    constexpr int width = 32, height = 16;
    float upward[height / 2][width][3];
    float flat[3] = {};
    auto direction = [](int x, int y, float d[3]) {
        const float azimuth = ((x + 0.5f) / width - 0.5f) * 2 * pi, polar = (y + 0.5f) / height * pi;
        d[0] = std::sin(polar) * std::cos(azimuth);
        d[1] = std::cos(polar);
        d[2] = std::sin(polar) * std::sin(azimuth);
    };
    auto solid = [](int y) { return 2 * pi / width * (pi / height) * std::sin((y + 0.5f) / height * pi); };
    for (int y = 0; y < height / 2; y++)
        for (int x = 0; x < width; x++) {
            float d[3];
            direction(x, y, d);
            radiance(d, s, upward[y][x]);
            for (int i = 0; i < 3; i++) flat[i] += upward[y][x][i] * d[1] * solid(y);
        }
    const float albedo[3] = {0.11f, 0.13f, 0.06f};
    for (int i = 0; i < 3; i++) a.ground[i] = albedo[i] * (flat[i] + s.irradiance[i] * std::max(s.light[1], 0.0f)) / pi;

    // the horizon away from and beside the sun; the glow towards it is added where it is drawn
    const float length = std::max(std::hypot(s.sun[0], s.sun[2]), 1e-4f);
    const float x = s.sun[0] / length, z = s.sun[2] / length;
    const float level = 0.05f, flatness = std::sqrt(1 - level * level);
    const float towards[3][2] = {{-x, -z}, {z, -x}, {-z, x}};
    for (const auto& t : towards) {
        const float d[3] = {t[0] * flatness, level, t[1] * flatness};
        float c[3];
        radiance(d, s, c);
        for (int i = 0; i < 3; i++) a.haze[i] += c[i] / 3;
    }
    const float overhead[3] = {0, 1, 0};
    radiance(overhead, s, a.zenith);

    for (int y = 0; y < height; y++)
        for (int column = 0; column < width; column++) {
            float d[3], c[3];
            direction(column, y, d);
            if (y < height / 2) {
                std::memcpy(c, upward[y][column], sizeof(c));
            } else {
                const float blend = std::clamp(-d[1] / 0.08f, 0.0f, 1.0f);
                for (int i = 0; i < 3; i++) c[i] = a.haze[i] + (a.ground[i] - a.haze[i]) * blend;
            }
            const float basis[9] = {0.282095f, 0.488603f * d[1], 0.488603f * d[2], 0.488603f * d[0],
                                    1.092548f * d[0] * d[1], 1.092548f * d[1] * d[2],
                                    0.315392f * (3 * d[2] * d[2] - 1), 1.092548f * d[0] * d[2],
                                    0.546274f * (d[0] * d[0] - d[1] * d[1])};
            for (int k = 0; k < 9; k++)
                for (int i = 0; i < 3; i++) a.sh[k][i] += c[i] * basis[k] * solid(y);
        }
    // the cosine lobe over pi, per band
    for (int k = 0; k < 9; k++)
        for (int i = 0; i < 3; i++) a.sh[k][i] *= k == 0 ? 1.0f : k < 4 ? 2.0f / 3.0f : 0.25f;
    return a;
}

} // namespace sky
