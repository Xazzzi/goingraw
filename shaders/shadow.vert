#version 450
#extension GL_GOOGLE_include_directive : require
#include "frame.glsl"
#include "mesh.glsl"

void main() {
    gl_Position = light_proj * vec4(surface().world, 1.0);
    // glowing rays and markers thinner than a shadow texel would cast dotted lines
    Instance i = instances[gl_InstanceIndex];
    if (i.params.z > 0.0 && min(length(i.model[0].xyz), length(i.model[2].xyz)) < 0.02) gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
}
