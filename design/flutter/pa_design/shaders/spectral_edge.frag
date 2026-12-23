// SPDX-License-Identifier: MPL-2.0
//
// The spectral edge of optical glass (DSN-053): a thin line of white light
// along the rim of a rounded box, split into its colours where it is
// brightest, as light leaves the bevel of a dark lens. It gathers in two
// places, towards the light and opposite to it, and all but disappears in
// between, so it is drawn as crescents and not as an outline.
//
// The colours are not chosen: red, green and blue run on slightly different
// radii, and where the three overlap the line is white.
//
// An ordinary paint shader (no backdrop, no texture): it runs on Skia and
// Impeller. PaSpectralEdge fills only the narrow band along the rim.
#include <flutter/runtime_effect.glsl>

precision highp float;

uniform vec4 uRect;     // the box in canvas coordinates: left, top, width, height
uniform float uRadius;  // corner radius
uniform float uWidth;   // half width of the line where it is thin
uniform float uSpread;  // how far apart the colours run
uniform vec2 uLight;    // towards the light, length 0..1 (0: from above)
uniform float uGain;    // strength of the gathered light
uniform float uBase;    // the line between the crescents
uniform float uArc;     // share of a turn that is lit (progress), < 0: all of it
uniform float uTurn;    // where the lit arc begins, in turns
uniform float uInset;   // the line runs this far inside the rim
uniform float uReach;   // length of a crescent, share of the box

out vec4 fragColor;

const float TAU = 6.2831853;

float roundRect(vec2 p, vec2 b, float r) {
  vec2 q = abs(p) - b + r;
  return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

float line(float d, float w) {
  float x = d / w;
  return exp(-x * x);
}

void main() {
  vec2 halfBox = uRect.zw * 0.5;
  vec2 p = FlutterFragCoord().xy - uRect.xy - halfBox;
  float r = min(uRadius, min(halfBox.x, halfBox.y));
  float d = roundRect(p, halfBox, r) + uInset;

  // Where the light gathers: on the rim towards it, and weaker opposite.
  float span = min(halfBox.x, halfBox.y);
  vec2 hot = uLight * halfBox;
  float reach = max(span * uReach, halfBox.x * 0.42 * uReach);
  float a = length(p - hot) / reach;
  float b = length(p + hot) / (reach * 0.8);
  float gather = exp(-a * a) + 0.62 * exp(-b * b);

  float lit = 1.0;
  float cap = 1.0;
  if (uArc >= 0.0 && uArc < 0.999) {
    // The moon of progress: thin where it began, full at its head, where it
    // closes in a round tip.
    float turn = TAU * max(span - uInset, 1.0);
    float at = fract(atan(p.x, -p.y) / TAU - uTurn + 1.0);
    float tip = uWidth * 2.6 / turn;
    float left = (uArc - at) / tip;
    lit = step(at, uArc) * smoothstep(0.0, tip * 2.0, at);
    cap = sqrt(clamp(1.0 - (1.0 - min(left, 1.0)) * (1.0 - min(left, 1.0)), 0.0, 1.0));
    float k = uArc > 0.0 ? clamp(at / uArc, 0.0, 1.0) : 0.0;
    // The light of the scene still slides over the lit part.
    gather = 0.40 + 0.62 * k * k + 0.34 * exp(-a * a * 1.6);
  }

  float w = max(uWidth * (0.75 + 1.05 * gather) * cap, 0.02);
  // The fringe turns over along the rim: warm outside here, inside there.
  float phase = atan(p.y / halfBox.y, p.x / halfBox.x);
  float s = uSpread * (0.35 + gather) * sin(phase * 2.0 + 0.9) * cap;
  vec3 rgb = vec3(line(d - s, w), line(d, w * 0.96), line(d + s, w));
  // Glass splits white light, it does not paint: some of the white stays.
  rgb = mix(rgb, vec3(max(rgb.r, max(rgb.g, rgb.b))), 0.16);
  // A breath of the same light inside the glass.
  vec3 bloom = vec3(line(d - s, w * 4.5), line(d, w * 4.2), line(d + s, w * 4.5)) * 0.10;

  // Not for a focus ring: the gap to what it rings stays dark.
  bloom *= step(d, 0.0) * cap * step(uBase, 0.5);
  vec3 c = (rgb + bloom) * gather * uGain * lit +
           vec3(line(d, uWidth * 0.9)) * uBase;
  c = clamp(c, 0.0, 1.0);
  float alpha = max(c.r, max(c.g, c.b));
  fragColor = vec4(c, alpha);
}
