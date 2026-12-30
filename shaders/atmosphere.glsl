// Haze between the eye and what it sees. Needs frame.glsl; reads no textures.
const vec3 EXTINCTION = vec3(0.00042, 0.00062, 0.00102); // per metre at the ground, red to blue
const float HAZE_HEIGHT = 260.0, HAZE_FROM = 40.0, GLARE_G = 0.76;

// What the haze lets through of a colour there, and what it adds.
void air(vec3 at, vec3 eye, out vec3 through, out vec3 inscatter) {
    vec3 ray = at - eye;
    float far = max(length(ray), 1e-3);
    float rise = ray.y / HAZE_HEIGHT;
    // the mean density along a ray through air that thins with height
    float mean = abs(rise) > 1e-3 ? (1.0 - exp(-rise)) / rise : 1.0;
    float depth = max(far - HAZE_FROM, 0.0) * exp(-max(eye.y, 0.0) / HAZE_HEIGHT) * mean;
    through = exp(-EXTINCTION * depth);
    float mu = dot(ray / far, sun_direction.xyz);
    float lobe = pow((1.0 - GLARE_G) * (1.0 - GLARE_G) / (1.0 + GLARE_G * GLARE_G - 2.0 * GLARE_G * mu), 1.5);
    inscatter = (haze.rgb + glare.rgb * lobe) * (1.0 - through);
}

vec3 atmosphere(vec3 color, vec3 at, vec3 eye) {
    vec3 through, inscatter;
    air(at, eye, through, inscatter);
    return color * through + inscatter;
}
