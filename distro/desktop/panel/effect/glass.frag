#version 140
// SPDX-License-Identifier: MPL-2.0
// Clear glass under the plates: what is behind them, a little soft, with its edges bent as by a
// round rim, and calmer in contrast, so that the text above stays readable.
uniform sampler2D picture;
uniform vec2 reach;
uniform vec4 rects[16];
uniform vec2 radii[16];
uniform int count;
uniform float melt;
uniform vec2 strip;
uniform vec2 origin;   // of the picture, logical pixels of the window
uniform vec2 extent;   // its size in the same pixels
uniform float pixel;   // size of a real pixel
uniform float bend;
uniform mat4 matter;
uniform float opacity;
in vec2 uv;
out vec4 colour;

#define DROPS 16
#define RECT(i) rects[i]
#define RADIUS(i) radii[i]
#define COUNT count
#define MELT melt
#define STRIP strip
@FIELD@
const float RIM = 20.0;

void main()
{
    vec2 place = origin + vec2(uv.x, 1.0 - uv.y) * extent;
    float d = plateField(place);
    float inside = clamp(0.5 - d / pixel, 0.0, 1.0);
    if (inside <= 0.0) {
        discard;
    }
    vec2 at = uv;
    float k = clamp(1.0 + d / RIM, 0.0, 1.0);
    if (k > 0.0 && bend > 0.0) {
        vec2 n = vec2(plateField(place + vec2(0.5, 0.0)) - plateField(place - vec2(0.5, 0.0)),
                      plateField(place + vec2(0.0, 0.5)) - plateField(place - vec2(0.0, 0.5)));
        n /= max(length(n), 0.001);
        vec2 from = place - n * bend * (1.0 - sqrt(1.0 - k * k));
        at = (from - origin) / extent;
        at.y = 1.0 - at.y;
    }
    vec2 other = vec2(reach.x, -reach.y), x = vec2(2.0 * reach.x, 0.0), y = vec2(0.0, 2.0 * reach.y);
    vec4 slanting = texture(picture, at + reach) + texture(picture, at - reach) + texture(picture, at + other) + texture(picture, at - other);
    vec4 straight = texture(picture, at + x) + texture(picture, at - x) + texture(picture, at + y) + texture(picture, at - y);
    vec3 behind = clamp((matter * vec4((2.0 * slanting + straight).rgb / 12.0, 1.0)).rgb, 0.0, 1.0);
    // Half a step of noise, or a soft wallpaper shows bands.
    float noise = fract(sin(dot(gl_FragCoord.xy, vec2(12.9898, 78.233))) * 43758.5453) - 0.5;
    colour = vec4(behind + noise / 255.0, 1.0) * inside * opacity;
}
