#version 440
// SPDX-License-Identifier: MPL-2.0
layout(location = 0) in vec4 vertex;
layout(location = 0) out vec2 place;
@UNIFORMS@
void main()
{
    place = vertex.xy;
    gl_Position = ubuf.matrix * vertex;
}
