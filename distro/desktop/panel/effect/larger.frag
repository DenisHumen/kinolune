#version 140
// SPDX-License-Identifier: MPL-2.0
// Twice the size: a ring of eight, the slanting ones count twice.
uniform sampler2D picture;
uniform vec2 reach;
in vec2 uv;
out vec4 colour;

void main()
{
    vec2 other = vec2(reach.x, -reach.y), x = vec2(2.0 * reach.x, 0.0), y = vec2(0.0, 2.0 * reach.y);
    vec4 slanting = texture(picture, uv + reach) + texture(picture, uv - reach) + texture(picture, uv + other) + texture(picture, uv - other);
    vec4 straight = texture(picture, uv + x) + texture(picture, uv - x) + texture(picture, uv + y) + texture(picture, uv - y);
    colour = (2.0 * slanting + straight) / 12.0;
}
