#version 300 es
// SPDX-License-Identifier: MPL-2.0
//
// Kinolune logo v3 (DSN-058): bloom and the last step.
// uMode 0: one direction of a wide blur of the bright parts. uMode 1: picture + bloom.
precision highp float;
uniform vec2 uRes;
uniform vec2 uStep;
uniform float uCut;
uniform float uGain;   // 1 / number of passes
uniform float uBloom;
uniform int uMode;
uniform sampler2D uA;
uniform sampler2D uB;
out vec4 frag;
void main() {
  vec2 uv = gl_FragCoord.xy / uRes;
  if (uMode == 1) {
    vec4 c = texture(uA, uv) * uGain;
    vec3 b = texture(uB, uv).rgb * uBloom;
    // Light has no body: premultiplied, its opacity is its own brightness.
    float ba = max(b.r, max(b.g, b.b));
    vec4 o = vec4(1.0 - (1.0 - c.rgb) * (1.0 - b), c.a + (1.0 - c.a) * ba);
    frag = vec4(min(o.rgb, o.aaa), o.a);
    return;
  }
  vec4 s = vec4(0.0);
  float w = 0.0;
  for (int i = -74; i <= 74; i++) {
    float x = float(i) / 74.0, g = exp(-4.5 * x * x);
    s += max(texture(uA, uv + uStep * float(i)) * uGain - uCut, 0.0) * g;
    w += g;
  }
  frag = s / w;
}
