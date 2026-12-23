// SPDX-License-Identifier: MPL-2.0
//
// The ring of dispersed light round the one main round action (DSN-053):
// white light spread by a thin torus of glass, blue on its outer side,
// amber on the inner one, gathered in a few arcs that turn slowly. With a
// progress the light runs from the top as far as the film was watched and
// the rest of the ring stays a dim thread.
#include <flutter/runtime_effect.glsl>

precision highp float;

uniform vec2 uSize;
uniform float uRadius;    // of the middle of the ring
uniform float uWidth;     // of the light
uniform float uTurn;      // radians
uniform float uProgress;  // 0..1; below 0: none
uniform float uStrength;

out vec4 fragColor;

float lobe(float a, float at, float sharp) {
  return pow(0.5 + 0.5 * cos(a - at), sharp);
}

void main() {
  vec2 p = FlutterFragCoord().xy - uSize * 0.5;
  float r = length(p);
  float a = atan(p.y, p.x);
  // Arcs of light: a broad one, a sharp one across, a small third.
  float arcs = lobe(a, uTurn, 5.0) + 0.85 * lobe(a, uTurn + 2.75, 8.0)
             + 0.45 * lobe(a, uTurn + 4.5, 14.0);
  arcs = min(arcs, 1.0);
  float lit = 1.0;
  if (uProgress >= 0.0) {
    // From the top, clockwise.
    float turn = fract((a + 1.5707963) / 6.2831853);
    float soft = 0.9 / max(uRadius * 6.2831853, 1.0);
    lit = 1.0 - smoothstep(uProgress - soft, uProgress + soft, turn);
    if (uProgress >= 0.999) lit = 1.0;
  }
  // The glass is thicker where the light gathers.
  float w = uWidth * (0.55 + 0.75 * arcs * lit);
  float x = (r - uRadius) / w;
  vec3 at = (vec3(x) - vec3(-0.75, 0.0, 0.75)) / vec3(0.72, 0.55, 0.72);
  vec3 light = exp(-at * at);
  // A soft bloom inside, as light scattered in the glass.
  float bloom = exp(-pow((r - uRadius) / (uWidth * 3.2), 2.0));
  float level = mix(0.16, uProgress >= 0.0 ? 0.62 + 0.38 * arcs : 0.20 + 0.80 * arcs, lit);
  vec3 c = light * level
         + bloom * arcs * lit * 0.14 * mix(vec3(1.0, 0.72, 0.42), vec3(0.45, 0.62, 1.0), step(uRadius, r));
  c *= uStrength;
  float alpha = clamp(max(c.r, max(c.g, c.b)), 0.0, 1.0);
  fragColor = vec4(min(c, vec3(1.0)), alpha);
}
