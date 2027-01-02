#version 140
// SPDX-License-Identifier: MPL-2.0
// Half the size: the middle and the four corners around it (the dual filter of M. Bjorge).
uniform sampler2D picture;
uniform vec2 reach;
in vec2 uv;
out vec4 colour;

void main()
{
    vec2 other = vec2(reach.x, -reach.y);
    colour = 0.5 * texture(picture, uv)
        + 0.125 * (texture(picture, uv + reach) + texture(picture, uv - reach) + texture(picture, uv + other) + texture(picture, uv - other));
}
