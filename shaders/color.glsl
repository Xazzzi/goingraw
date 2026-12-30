// ACES filmic curve (Narkowicz) and its inverse.
vec3 aces(vec3 x) {
    return clamp(x * (2.51 * x + 0.03) / (x * (2.43 * x + 0.59) + 0.14), 0.0, 1.0);
}

vec3 aces_inverse(vec3 y) {
    vec3 a = 2.51 - y * 2.43, b = 0.03 - y * 0.59;
    return (-b + sqrt(b * b + 4.0 * a * y * 0.14)) / (2.0 * a);
}

vec3 to_srgb(vec3 c) {
    return mix(c * 12.92, 1.055 * pow(c, vec3(1.0 / 2.4)) - 0.055, step(0.0031308, c));
}

vec3 from_srgb(vec3 c) {
    return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(0.04045, c));
}
