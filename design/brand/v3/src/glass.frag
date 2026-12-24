#version 300 es
// SPDX-License-Identifier: MPL-2.0
//
// Kinolune logo v3 (DSN-058): the crescent and the play button of clear black glass.
// One pass = one sub-pixel position of a still picture; render.js adds up the passes.
// Same family as the live moon of our site (moon.frag there), but traced properly:
// every colour band walks its own path and leaves a share of light at each inner bounce
// (Fresnel), so highlights fade out instead of being cut with a seam.
precision highp float;
uniform vec2 uRes;     // pixels of the whole picture
uniform vec2 uJit;     // sub-pixel offset, 0…1
uniform float uSeed;
uniform float uFit;    // half of the canvas, in moon radii
uniform vec2 uCentre;  // what stands in the middle of the canvas
uniform mat3 uRot;     // world -> object
uniform vec3 uHole;    // inner circle: centre x, y and radius
uniform vec4 uPlay;    // centre x, y; half side; corner radius
uniform vec2 uDepth;   // half depth of the moon and of the button
uniform float uTip;    // how round the horns are
uniform float uMelt;   // how far the two slopes of the moon melt together
uniform float uSpread; // width of the spectrum: difference of the refraction index
uniform vec2 uBeam;    // angle and strength of the free light
uniform vec4 uLight;   // gain of: inner arc, rim ring, soft top light, whole studio
uniform float uWide;   // widens the lights: thicker lines for small sizes
uniform float uRim;    // drawn rim line, strength (small sizes)
uniform float uRimW;   // its width, in moon radii
uniform float uBody;   // brightness of the body
uniform float uOpacity;// opacity of the body
uniform vec2 uFill;    // light inside the moon and inside the button (small sizes)
uniform float uTint;   // colour of the drawn rim line
uniform int uPart;    // 0: both, 1: the moon, 2: the button, 3: only the line along the edges
uniform int uGrey;     // 1: no dispersion (tinted appearance)
out vec4 frag;

const float CAM = 7.0;
const int BANDS = 10;
const int BOUNCES = 5;

// 2D outline -> rounded solid of half depth h and edge radius r.
float pillow(float d, float z, float h, float r) {
  vec2 q = vec2(d, abs(z) - h) + r;
  return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
}
float play(vec2 p) {
  const float k = 1.7320508;
  p = (p - uPlay.xy).yx;
  p.x = abs(p.x) - uPlay.z;
  p.y += uPlay.z / k;
  if (p.x + k * p.y > 0.0) p = vec2(p.x - k * p.y, -k * p.x - p.y) / 2.0;
  p.x -= clamp(p.x, -2.0 * uPlay.z, 0.0);
  return -length(p) * sign(p.y) - uPlay.w;
}
// Outer circle minus inner circle, joined by a smooth maximum whose width grows with the
// depth. Everything here is infinitely smooth: a jump of curvature on the back of the
// glass is seen from the front as a tear in the highlight.
float crescent(vec2 p) {
  float a = length(p) - 1.0, b = uHole.z - length(p - uHole.xy), g = a - b;
  float m = -0.5 * (a + b + sqrt(g * g + 0.02));
  float k = uTip + uMelt * 0.5 * (m + sqrt(m * m + 0.002));
  return max(a, b) + k * log(1.0 + exp(-abs(g) / k));
}
float moon(vec3 p) { return pillow(crescent(p.xy), p.z * (0.36 / uDepth.x), 0.36, 0.36) * min(1.0, uDepth.x / 0.36); }
// The bevel is a superellipse: it runs into the flat face without an edge.
float button(vec3 p) {
  vec2 q = max(vec2(play(p.xy), abs(p.z) - uDepth.y) + uDepth.y, 0.0);
  return pow(pow(q.x, 2.2) + pow(q.y, 2.2), 1.0 / 2.2) - uDepth.y;
}
float map(vec3 p) { return uPart == 1 ? moon(p) : uPart == 2 ? button(p) : min(moon(p), button(p)); }
vec3 normal(vec3 p) {
  const vec2 e = vec2(1.0, -1.0) * 0.0012;
  return normalize(e.xyy * map(p + e.xyy) + e.yyx * map(p + e.yyx) + e.yxy * map(p + e.yxy) + e.xxx * map(p + e.xxx));
}

// A soft box of light seen in direction d.
float box(vec3 d, vec3 l, vec2 size, float soft) {
  l = normalize(l);
  float f = dot(d, l);
  if (f <= 0.02) return 0.0;
  vec3 t = normalize(cross(l, vec3(0.0, 1.0, 0.13)));
  vec2 q = abs(vec2(dot(d, t), dot(d, cross(t, l)))) / f - size * vec2(uWide, 1.0);
  soft *= uWide;
  return smoothstep(soft, -soft, q.x) * smoothstep(soft * 3.0, -soft * 3.0, q.y);
}
float studio(vec3 d) {
  float s = 0.0;
  float ring = 1.0 - abs(d.z + 0.30) * 3.2 / uWide;
  if (ring > 0.0) s += uLight.y * ring * ring * (0.5 + 2.6 * pow(abs(dot(normalize(d.xy), vec2(-0.75, 0.66))), 3.0));
  s += uLight.z * 2.4 * box(d, vec3(-0.66, 0.66, 0.36), vec2(0.12, 0.9), 0.07);
  s += 0.20 * box(d, vec3(-0.62, 0.35, -0.70), vec2(0.35, 0.9), 0.4);
  s += uLight.x * 4.0 * box(d, vec3(0.83, 0.28, -0.48), vec2(0.07, 1.3), 0.05);
  s += 2.0 * box(d, vec3(-0.80, -0.42, -0.42), vec2(0.08, 0.8), 0.06);
  s += 0.30 * box(d, vec3(0.1, -0.97, 0.2), vec2(1.1, 0.25), 0.2);
  s += uBeam.y * box(d, vec3(sin(uBeam.x) * 0.97, 0.24, -cos(uBeam.x) * 0.97), vec2(0.05, 1.6), 0.05);
  return s * uLight.w;
}
// Visible spectrum, t from 0 (red) to 1 (violet); the bands sum to white.
vec3 band(float t) {
  vec3 c = max(1.0 - abs(vec3(t - 0.17, t - 0.48, t - 0.80)) / 0.27, 0.0);
  c.r += 0.22 * max(0.0, 1.0 - abs(t - 1.0) / 0.14);
  return c;
}
float fresnel(float c, float ior) { // from inside the glass; 1 past the critical angle
  float s2 = ior * ior * (1.0 - c * c);
  if (s2 >= 1.0) return 1.0;
  float t = sqrt(1.0 - s2);
  float a = (ior * c - t) / (ior * c + t), b = (c - ior * t) / (c + ior * t);
  return 0.5 * (a * a + b * b);
}

void main() {
  frag = vec4(0.0);
  vec2 uv = ((gl_FragCoord.xy - 0.5 + uJit) / uRes * 2.0 - 1.0) * uFit;
  // Shift lens: the middle of the mark is in the middle of the picture, without a turn.
  vec3 wo = vec3(uCentre, CAM), wd = normalize(vec3(uv + uCentre, 0.0) - wo);
  vec3 ro = uRot * wo, rd = uRot * wd;
  float b = dot(ro, rd), disc = b * b - dot(ro, ro) + 1.14;
  if (disc < 0.0) return;
  float t = -b - sqrt(disc), far = -b + sqrt(disc);
  bool hit = false;
  for (int i = 0; i < 110; i++) {
    float d = map(ro + rd * t);
    if (d < 0.0003) { hit = true; break; }
    t += d * 0.9;
    if (t > far) break;
  }
  if (!hit) return;

  vec3 p = ro + rd * t, n = normal(p);
  bool small = uPart == 2 || (uPart != 1 && button(p) < moon(p));
  float facing = clamp(-dot(rd, n), 0.0, 1.0);
  float fres = 0.04 + 0.5 * pow(1.0 - facing, 5.0);
  if (uPart == 3) { // the light that runs along the edges when a system starts
    float w = 1.0 - smoothstep(0.35, 1.0, -(small ? play(p.xy) : crescent(p.xy)) / uRimW);
    frag = vec4(w);
    return;
  }
  vec3 col = vec3(studio(reflect(rd, n) * uRot)) * fres;

  float jitter = fract(sin(dot(gl_FragCoord.xy, vec2(12.9898, 78.233)) + uSeed * 4.137) * 43758.5453);
  vec3 light = vec3(0.0), sum = vec3(0.0);
  for (int i = 0; i < BANDS; i++) {
    float f = (float(i) + jitter) / float(BANDS);
    float ior = 1.47 + (uGrey == 1 ? 0.0 : uSpread * (f - 0.5));
    vec3 d = refract(rd, n, 1.0 / ior), q = p - n * 0.003;
    float left = 1.0, got = 0.0;
    for (int k = 0; k < BOUNCES; k++) {
      float s = 0.004;
      for (int j = 0; j < 44; j++) {
        float h = -map(q + d * s);
        if (h < 0.0004) break;
        s += h;
      }
      q += d * s;
      left *= exp(-0.3 * s);
      vec3 m = -normal(q);
      float c = clamp(-dot(d, m), 0.0, 1.0), r = fresnel(c, ior);
      if (r < 1.0) got += left * (1.0 - r) * studio(refract(d, m, ior) * uRot);
      left *= r;
      if (left < 0.02) break;
      d = reflect(d, m);
      q += m * 0.003;
    }
    vec3 w = uGrey == 1 ? vec3(1.0) : band(f);
    light += w * got;
    sum += w;
  }
  light = 1.0 - exp(-1.25 * light / sum); // film-like shoulder
  col += light * (1.0 - fres);

  // Horns: too thin for a picture, light bent there turns to dust. They stay dark glass
  // with a thin line of light along the edge.
  float edge = -(small ? play(p.xy) : crescent(p.xy)), thin = 1.0; // thin: lines get thinner towards the horns
  if (!small) {
    vec2 ax = normalize(uHole.xy);
    float D = length(uHole.xy), along = (1.0 - uHole.z * uHole.z + D * D) / (2.0 * D);
    vec2 tip = vec2(dot(p.xy, ax), abs(dot(p.xy, vec2(-ax.y, ax.x))));
    float away = distance(tip, vec2(along, sqrt(1.0 - along * along)));
    thin = mix(0.5, 1.0, smoothstep(0.02, 0.4, away));
    // In the lower horn the picture inside the glass ends in a curl: it goes out earlier
    // than the light along the edge.
    float inside = smoothstep(0.02, 0.07, edge) * step(dot(p.xy, vec2(-ax.y, ax.x)), 0.0);
    // White light stays longer than stray colour.
    col = mix(vec3(min(col.r, min(col.g, col.b))), col, smoothstep(0.26, 0.55, away - 0.2 * inside));
    float keep = smoothstep(0.15, 0.45, away - 0.27 * inside);
    float line = 0.62 * (1.0 - smoothstep(0.004, 0.016, edge / thin)) + 0.05 * pow(1.0 - facing, 2.0);
    col = mix(vec3(line), col, keep);
  } else {
    // The light on the slanted sides fades in instead of starting with a cut.
    vec2 q = p.xy - uPlay.xy;
    q.y = abs(q.y);
    vec2 wn2 = normalize(vec2(n.x, abs(n.y)) + 1e-5);
    float slant = smoothstep(0.72, 0.97, dot(wn2, vec2(0.5, 0.8660254)));
    col *= mix(1.0, smoothstep(-1.02, -0.2, dot(q, vec2(0.8660254, -0.5)) / uPlay.z), slant);
  }
  // Drawn rim line: brighter towards the light in the upper left, quiet in the shadow.
  if (uRim > 0.0) {
    vec2 wn2 = normalize((n * uRot).xy + 1e-5);
    float lit = dot(wn2, vec2(-0.80, 0.60));
    float side = 0.34 + 0.66 * pow(max(lit, 0.0), 1.2) + 0.30 * pow(max(-lit, 0.0), 3.0);
    if (small) side = 0.62 + 0.38 * smoothstep(0.5, 1.0, -wn2.x);
    float line = 1.0 - smoothstep(0.72, 1.0, edge / (uRimW * thin));
    float x = smoothstep(0.1, 0.9, edge / uRimW);
    vec3 tone = uGrey == 1 ? vec3(1.0) : mix(vec3(1.0), mix(vec3(0.50, 0.74, 1.0), vec3(1.0, 0.86, 0.66), x), uTint);
    col = mix(col, max(col, tone * side), line * uRim);
  }
  // Light inside: at small sizes black glass is only a hole, so it fills with silver.
  if (small) col = max(col, uFill.y * mix(vec3(1.0), vec3(0.42, 0.47, 0.56), smoothstep(-0.9, 1.6, (p.x - uPlay.x) / uPlay.z)));
  else col = max(col, uFill.x * mix(vec3(0.62, 0.67, 0.77), vec3(1.0), smoothstep(-1.0, 1.0, dot(p.xy, vec2(0.35, 0.9)))));
  // Body: smoke, with a breath of light on the upper left.
  vec3 wn = n * uRot;
  col += uBody * (0.022 + 0.045 * max(0.0, dot(wn, vec3(-0.55, 0.6, 0.58))) + 0.07 * pow(1.0 - facing, 2.5));
  float a = mix(uOpacity, 1.0, clamp(max(col.r, max(col.g, col.b)), 0.0, 1.0));
  frag = vec4(min(col, vec3(1.0)), a);
}
