// SPDX-FileCopyrightText: 2026 Kinolune contributors
// SPDX-License-Identifier: MPL-2.0
//
// The glass crescent with the play sign (DSN-054): the mark of Kinolune as an
// object of black optical glass. The body is almost black; what is seen are
// the caustics, places where light that went through the thick of the glass
// gathers into a swoosh and comes apart into its colours, and the hair of
// light along the rims.
//
// Everything is worked out from the shape in units of its square, so it is as
// sharp at 72 px as at 700. uRise is how far the light has come up: it runs
// in from the upper tip along the hollow, then wakes the play sign.
//
// An ordinary paint shader (no backdrop, no texture): Skia and Impeller.
#include <flutter/runtime_effect.glsl>

precision highp float;

uniform vec3 uBox;    // left, top and side of the square, in canvas units
uniform float uPixel; // one device pixel, in units of the side
uniform float uTurn;  // the light leans this far round, radians
uniform float uRise;  // 0: dark glass, 1: the light is there

out vec4 fragColor;

const float PI = 3.14159265;

// The moon and the circle that bites it, the play sign.
const vec2 MOON = vec2(0.512, 0.495);
const float MOON_R = 0.427;
const vec2 BITE = vec2(0.720, 0.3445);
const float BITE_R = 0.365;
const vec2 PLAY = vec2(0.668, 0.433);

float wrap(float a) { return mod(a + PI, 2.0 * PI) - PI; }

float angle(vec2 p, vec2 c) { return atan(p.y - c.y, p.x - c.x); }

float bell(float x, float w) {
  float t = x / w;
  return exp(-t * t);
}

// The colours of a caustic across it, 0: its cold side, 1: its warm one. Where
// all three overlap the light is white.
vec3 prism(float x, float s) {
  vec3 c = vec3(
      smoothstep(0.28 - s, 0.28 + s, x) * (1.0 - smoothstep(0.96 - s, 0.96 + s, x)),
      smoothstep(0.15 - s, 0.15 + s, x) * (1.0 - smoothstep(0.75 - s, 0.75 + s, x)),
      smoothstep(-s, s, x) * (1.0 - smoothstep(0.58 - s, 0.58 + s, x)));
  // Glass splits white light, it does not paint: some of the white stays.
  return mix(c, vec3(max(c.r, max(c.g, c.b))), 0.20);
}

// A caustic along the circle (c, r) round the angle `at`, `back` and `on` long
// to either side, sharp at both ends. `cold` 1: its cold side is the outer one.
vec3 swoosh(vec2 p, vec2 c, float r, float at, float back, float on, float w, float cold) {
  float a = wrap(angle(p, c) - at);
  float t = clamp(a < 0.0 ? -a / back : a / on, 0.0, 1.0);
  float k = 1.0 - pow(t, 1.7);
  float half_ = max(w * k, 1e-5);
  float soft = clamp(0.13 + uPixel / half_ * 0.5, 0.13, 0.6);
  float x = 0.5 - 0.5 * cold * (length(p - c) - r) / half_;
  return prism(x, soft) * min(1.0, half_ / (uPixel * 0.8));
}

// A thread of light, its three colours a little apart.
vec3 thread(float d, float w, float apart) {
  float ww = max(w, uPixel * 0.75);
  return vec3(bell(d + ww * apart, ww), bell(d, ww), bell(d - ww * apart, ww));
}

float segment(vec2 p, vec2 a, vec2 b) {
  vec2 e = b - a, w = p - a;
  return length(w - e * clamp(dot(w, e) / dot(e, e), 0.0, 1.0));
}

float cross2(vec2 a, vec2 b) { return a.x * b.y - a.y * b.x; }

void main() {
  vec2 p = (FlutterFragCoord().xy - uBox.xy) / uBox.z;

  float dMoon = length(p - MOON) - MOON_R;
  float dBite = BITE_R - length(p - BITE);
  float inMoon = 1.0 - smoothstep(-uPixel, uPixel, max(dMoon, dBite));

  vec2 a = vec2(0.594, 0.310), b = vec2(0.815, 0.430), c = vec2(0.594, 0.560);
  float dPlay = min(segment(p, a, b), min(segment(p, b, c), segment(p, c, a)));
  float inside = step(0.0, cross2(b - a, p - a)) *
                 step(0.0, cross2(c - b, p - b)) *
                 step(0.0, cross2(a - c, p - c));
  dPlay = mix(dPlay, -dPlay, inside) - 0.040;
  float inPlay = 1.0 - smoothstep(-uPixel, uPixel, dPlay);

  // The light comes in at the upper tip, fills the hollow, wakes the play
  // sign last.
  float first = smoothstep(0.0, 0.6, uRise);
  float then_ = smoothstep(0.2, 0.8, uRise);
  float last = smoothstep(0.4, 1.0, uRise);
  float run = (1.0 - uRise) * 0.9;

  // Two caustics in the hollow; the second lies over the first.
  const vec2 C1 = vec2(0.687, 0.4396), C2 = vec2(0.640, 0.390);
  vec3 s1 = swoosh(p, C1, 0.4005, 3.229 + uTurn + run, 0.471, 0.960, 0.0215, 1.0);
  vec3 s2 = swoosh(p, C2, 0.3254, 2.723 + uTurn * 0.8 + run * 0.7, 1.152, 0.419, 0.0200, 1.0);
  float over = smoothstep(0.0, 0.004, 0.3464 - length(p - C2)) *
               smoothstep(-0.85, -0.60, -abs(wrap(angle(p, C2) - 2.356)));
  vec3 light = s1 * first * (1.0 - 0.75 * over * then_) + s2 * 0.95 * then_;

  // The one that leaves the lower rim for the right tip.
  light += swoosh(p, vec2(0.462, 0.452), 0.4760, 0.750 - uTurn * 0.6 - run * 0.4,
                  0.470, 0.360, 0.0120, -1.0) * 0.95 * last;

  // Hairs of light on the back of the moon, a warm one where it is deepest.
  float am = angle(p, MOON);
  light += thread(dMoon + 0.006, 0.0026, 0.6) * bell(wrap(am - 3.42 - uTurn), 0.62) * 0.8 * first;
  light += thread(dMoon + 0.014, 0.0020, 0.6) * bell(wrap(am - 3.49 - uTurn), 0.50) * 0.16 * first;
  light += thread(dMoon + 0.005, 0.0030, 0.9) * bell(wrap(am - 1.43 + uTurn), 0.30) * 0.9 * last;
  light += vec3(0.50, 0.24, 0.08) * bell(dMoon + 0.011, 0.006) * bell(wrap(am - 1.92), 0.22) * last;
  light += vec3(0.14) * bell(dMoon + 0.004, max(0.002, uPixel * 0.75)) * (0.35 + 0.65 * uRise);
  float ab = angle(p, BITE);
  light += thread(-dBite - 0.004, 0.0024, 1.1) * bell(wrap(ab - 2.32 - uTurn), 0.42) * 0.62 * then_;
  light += vec3(0.10) * bell(dBite + 0.003, max(0.0016, uPixel * 0.7)) * (0.35 + 0.65 * uRise);

  // Grey sheets where the glass is thin, and cold light in its depth.
  float sheet = smoothstep(-0.052, -0.004, dBite) * bell(wrap(ab - 2.88), 0.55) * 0.17 * then_ +
                smoothstep(-0.060, -0.004, dBite) * bell(length(p - vec2(0.485, 0.090)), 0.10) * 0.35 * first +
                smoothstep(-0.050, -0.004, dBite) * bell(length(p - vec2(0.800, 0.700)), 0.13) * 0.26 * last;
  light += vec3(0.86, 0.92, 1.0) * sheet;
  float depth = bell(length(p - vec2(0.34, 0.60)), 0.17) * 0.045 +
                exp(-abs(length(p - C1) - 0.4005) / 0.05) * bell(wrap(ab - 2.97), 0.70) * 0.06;
  light += vec3(0.42, 0.61, 1.0) * depth * first;
  light *= inMoon;

  // The play sign: a hair of light all round, gathered at its nose and on the
  // side that looks at the moon.
  float ap = angle(p, PLAY);
  float g = 0.20 + 0.85 * bell(wrap(ap + 0.14 - uTurn), 0.42) +
            0.70 * bell(wrap(ap - 3.11 - uTurn), 0.75) +
            0.55 * bell(wrap(ap + 0.84 - uTurn), 0.40) +
            0.50 * bell(wrap(ap - 0.87 - uTurn), 0.35);
  float wide = 1.0 + 1.1 * bell(wrap(ap + 0.03 - uTurn), 0.20);
  float side = p.x > 0.66 ? 0.8 : -0.8;
  vec3 hair = thread(dPlay + 0.005, 0.0030 * wide, side) * g +
               vec3(0.13) * bell(dPlay + 0.026, 0.004) * bell(wrap(ap - PI), 0.60);
  light += mix(hair, vec3(max(hair.r, max(hair.g, hair.b))), 0.25) * inPlay * last;

  light = clamp(light, 0.0, 1.0);
  // The body keeps what is behind it back, the light is added on top.
  float body = max(inMoon, inPlay) * 0.62;
  float alpha = max(body, max(light.r, max(light.g, light.b)));
  vec3 rgb = light + vec3(0.016, 0.020, 0.032) * body * (1.0 - light);
  fragColor = vec4(min(rgb, vec3(alpha)), alpha);
}
