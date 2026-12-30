#version 450
layout(location = 0) out vec2 uv; // from the top left

void main() {
    vec2 p = vec2(float((gl_VertexIndex << 1) & 2), float(gl_VertexIndex & 2)) * 2.0 - 1.0;
    uv = vec2(0.5 + 0.5 * p.x, 0.5 - 0.5 * p.y);
    gl_Position = vec4(p, 0.0, 1.0);
}
