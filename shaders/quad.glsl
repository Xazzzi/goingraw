layout(push_constant) uniform Push { mat4 model; vec2 size; uint first; };
// params.x: 0 box (radius, stroke), 1 shadow (radius, blur), 2 glyph, 3 sector (inner, outer, gap)
struct Quad { vec4 rect, uv, color, params; };
layout(std430, binding = 5) readonly buffer Quads { Quad quads[]; };
