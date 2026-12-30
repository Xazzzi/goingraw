// Single scattering with a cheap second bounce; native/gr_sky.cpp holds the same model. Kilometres.
const float GROUND_RADIUS = 6360.0, TOP_RADIUS = 6460.0, EYE = 0.3;
const vec3 RAYLEIGH = vec3(5.802e-3, 13.558e-3, 33.1e-3), OZONE = vec3(0.650e-3, 1.881e-3, 0.085e-3);
const float RAYLEIGH_HEIGHT = 8.0, MIE_SCATTER = 8.0e-3, MIE_EXTINCTION = 8.8e-3, MIE_HEIGHT = 1.2, MIE_G = 0.78;
const float SOLAR = 13.0;

float air_column(float r, float mu, float height) {
    float c = sqrt(1.5707963 * r / height);
    float here = exp(-(r - GROUND_RADIUS) / height);
    if (mu >= 0.0) return height * here * c / ((c - 1.0) * mu + 1.0);
    float low = sqrt(max(1.0 - mu * mu, 0.0)) * r;
    float c0 = sqrt(1.5707963 * low / height);
    return height * (2.0 * c0 * exp(min((GROUND_RADIUS - low) / height, 30.0)) - here * c / (1.0 - (c - 1.0) * mu));
}

vec3 sun_transmittance(float r, float mu) {
    float low = sqrt(max(1.0 - mu * mu, 0.0)) * r;
    float lit = mu >= 0.0 ? 1.0 : smoothstep(GROUND_RADIUS - 4.0, GROUND_RADIUS + 4.0, low);
    float u = clamp((r - GROUND_RADIUS - 10.0) / 30.0, 0.0, 1.0);
    float above = 15.0 * (u < 0.5 ? 1.0 - 2.0 * u * u : 2.0 * (1.0 - u) * (1.0 - u));
    float shell = low / (GROUND_RADIUS + 25.0);
    float ozone_path = above / sqrt(max(1.0 - shell * shell, 0.02));
    return lit * exp(-(RAYLEIGH * air_column(r, mu, RAYLEIGH_HEIGHT) + MIE_EXTINCTION * air_column(r, mu, MIE_HEIGHT) + OZONE * ozone_path));
}

vec3 sky_radiance(vec3 d, vec3 sun, float night) {
    float r0 = GROUND_RADIUS + EYE;
    float b = r0 * d.y;
    float end = -b + sqrt(b * b - r0 * r0 + TOP_RADIUS * TOP_RADIUS);
    float mu = dot(d, sun);
    float phase_r = 3.0 / (16.0 * 3.14159265) * (1.0 + mu * mu);
    float g2 = MIE_G * MIE_G;
    float phase_m = 3.0 / (8.0 * 3.14159265) * (1.0 - g2) * (1.0 + mu * mu) / ((2.0 + g2) * pow(1.0 + g2 - 2.0 * MIE_G * mu, 1.5));
    vec3 depth = vec3(0.0), sum = vec3(0.0);
    const int steps = 16;
    for (int i = 0; i < steps; i++) {
        float along = (float(i) + 0.5) / float(steps);
        float t = end * along * along, dt = end * 2.0 * along / float(steps);
        vec3 p = vec3(0.0, r0, 0.0) + d * t;
        float r = length(p);
        float h = max(r - GROUND_RADIUS, 0.0);
        float density_r = exp(-h / RAYLEIGH_HEIGHT), density_m = exp(-h / MIE_HEIGHT);
        float density_o = max(1.0 - abs(h - 25.0) / 15.0, 0.0);
        float mu_sun = dot(p, sun) / r;
        vec3 scatter_r = RAYLEIGH * density_r;
        float scatter_m = MIE_SCATTER * density_m;
        vec3 extinction = scatter_r + MIE_EXTINCTION * density_m + OZONE * density_o;
        vec3 view = exp(-(depth + 0.5 * extinction * dt));
        sum += view * dt * SOLAR * ((scatter_r * phase_r + scatter_m * phase_m) * sun_transmittance(r, mu_sun)
            + (scatter_r + scatter_m) * vec3(0.03, 0.036, 0.078) * sun_transmittance(GROUND_RADIUS + 8.0, max(mu_sun, 0.0)).g * smoothstep(-0.25, 0.4, mu_sun));
        depth += extinction * dt;
    }
    return sum + night * mix(vec3(0.008, 0.014, 0.032), vec3(0.0025, 0.006, 0.022), sqrt(d.y));
}
