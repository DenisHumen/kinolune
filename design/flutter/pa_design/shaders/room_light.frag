// SPDX-FileCopyrightText: 2026 Kinolune contributors
// SPDX-License-Identifier: MPL-2.0
//
// The light of the room (DSN-053): two light fields worked out by
// PaRoomField (the art that was on the screen and the one that is) laid
// over the page colour, mixed, with one step of noise so the slow dark
// gradients show no 8-bit steps. One quad, two texture reads.
#include <flutter/runtime_effect.glsl>

precision highp float;

uniform vec4 uRectA;   // where field A lies, px: left, top, width, height
uniform vec4 uRectB;
uniform vec3 uBase;    // the page colour
uniform vec2 uGain;    // how strong A and B are, 0..1
uniform float uScale;  // the value a full texel stands for
uniform float uGrain;  // noise, in 8-bit steps

uniform sampler2D uA;
uniform sampler2D uB;

out vec4 fragColor;

// Fields are stored as square roots: more steps where it is dark.
vec3 field(vec3 c) { return c * c * uScale; }

vec2 inside(vec2 at) { return clamp(at, vec2(0.004), vec2(0.996)); }

float noise(vec2 p) {
  return fract(52.9829189 * fract(dot(p, vec2(0.06711056, 0.00583715))));
}

void main() {
  vec2 p = FlutterFragCoord().xy;
  vec3 a = field(texture(uA, inside((p - uRectA.xy) / uRectA.zw)).rgb);
  vec3 b = field(texture(uB, inside((p - uRectB.xy) / uRectB.zw)).rgb);
  vec3 light = a * uGain.x + b * uGain.y;
  // Two interleaved gradient noises: a triangular step without a sine, whose
  // hash bands on GPUs of low precision.
  float n = noise(p) + noise(p + vec2(47.0, 17.0)) - 1.0;
  fragColor = vec4(uBase + light * (1.0 - uBase) + n * uGrain / 255.0, 1.0);
}
