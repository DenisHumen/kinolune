// SPDX-FileCopyrightText: 2026 Kinolune contributors
// SPDX-License-Identifier: MPL-2.0
//
// The light of one card on a TV (DSN-062, docs/design/tv-mode.md 3.1): its
// soft map over the whole window, quiet (the walls), and the same map round
// the lower edge of the card (the floor). Both are added up here as fractions
// and only what leaves gets one step of noise: at 14 % of almost black there
// are a few dozen steps across the whole screen, and without it they are seen
// as wide bands.
#include <flutter/runtime_effect.glsl>

precision highp float;

uniform vec4 uWalls;   // where the window lies, px: left, top, width, height
uniform vec4 uFloor;   // where the floor lies
uniform vec2 uGain;    // how strong the walls and the floor are, 0..1
uniform float uGrain;  // noise, in 8-bit steps

uniform sampler2D uMap;

out vec4 fragColor;

vec2 inside(vec2 at) { return clamp(at, vec2(0.002), vec2(0.998)); }

float noise(vec2 p) {
  return fract(52.9829189 * fract(dot(p, vec2(0.06711056, 0.00583715))));
}

void main() {
  vec2 p = FlutterFragCoord().xy;
  vec3 walls = texture(uMap, inside((p - uWalls.xy) / uWalls.zw)).rgb;
  vec2 at = (p - uFloor.xy) / uFloor.zw;
  vec3 near = texture(uMap, inside(at)).rgb;
  // Round and without an edge: flat in the middle, flat at the end.
  float r = clamp(length(at - 0.5) * 2.0, 0.0, 1.0);
  float fall = 1.0 - r * r * (3.0 - 2.0 * r);
  float f = uGain.y * fall;
  float w = uGain.x * (1.0 - f);
  vec3 light = near * f + walls * w;
  // As in room_light.frag. Where there is no light there is no noise either.
  float n = noise(p) + noise(p + vec2(47.0, 17.0)) - 1.0;
  float most = max(light.r, max(light.g, light.b));
  n *= uGrain / 255.0 * clamp(most * 255.0, 0.0, 1.0);
  fragColor = vec4(clamp(light + n, 0.0, 1.0), f + w);
}
