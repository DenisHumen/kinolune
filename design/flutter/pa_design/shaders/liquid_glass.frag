// SPDX-FileCopyrightText: 2026 Bilal Abdullah Gürşen (Liquid Glass UI, the optics)
// SPDX-FileCopyrightText: 2026 Kinolune contributors
// SPDX-License-Identifier: MIT AND MPL-2.0
//
// Liquid glass lens for a BackdropFilter (DSN-050). The optics are ported
// from the Liquid Glass UI engine (MIT, github.com/bilalgursen/liquid-glass,
// src/components/liquid-glass/engine.ts, FRAGMENT): a rounded box with a
// bevel height field, the backdrop magnified in the middle and bent inwards
// at the rim with its colours split slightly, the top reflection, inner
// shading, a rim light with fresnel that leans to the light, and a warm
// caustic inside the bottom edge. The constants are the engine's; lengths
// are in its design units (a lens is shaded 120 units tall).
//
// Flutter runs it as ImageFilter.shader: the input is the page behind the
// glass in physical pixels of the whole view, so the glass's own rect comes
// in as uRect (PaLiquidGlass passes it on every paint).
#include <flutter/runtime_effect.glsl>

precision highp float;

uniform vec2 uSize;        // input image size (set by the engine)
uniform vec4 uRect;        // the glass in input pixels: left, top, width, height
// One slot a uniform on Metal, and it has 31: the numbers go by fours, or no
// Apple device draws the glass (BUG-383). Dart sets them one by one, in the
// order below.
uniform vec4 uForm;
#define uRadius uForm.x      // corner radius, px
#define uUnit uForm.y        // px per design unit
#define uBevel uForm.z       // design units
#define uRefract uForm.w     // design units at the rim
uniform vec4 uBend;
#define uMag uBend.x         // magnify the middle
#define uDisp uBend.y        // colour split
#define uBendCurve uBend.z   // falloff of the bend from the rim
#define uEdgeBand uBend.w    // depth of the bend band, share of the bevel
uniform vec4 uEdge;
#define uRim uEdge.x
#define uRimWidth uEdge.y
#define uFresnel uEdge.z
#define uInner uEdge.w
uniform vec4 uTone;
#define uCaustic uTone.x
#define uTopRefl uTone.y
#define uTopBase uTone.z
#define uSaturation uTone.w
uniform vec2 uLightDir;
uniform float uLightMix;
uniform vec4 uTint;        // tint colour (rgb) and how much of it covers the glass
uniform float uDevicePx;   // physical px per logical px
uniform float uSpectral;   // dispersed light in the edge (DSN-053)
uniform float uCeiling;    // brightest the glass gets (sRGB luma); < 0: darkest, for dark text; 0: off
uniform vec2 uEdgeLight;   // towards the light of the scene, length 0..1
uniform float uCount;      // drops on this surface; 0: the rect is the glass
uniform float uBlend;      // reach of the neck between two drops, px
uniform vec4 uDrop0;       // left, top, width, height, input px
uniform vec4 uDrop1;
uniform vec4 uDrop2;
uniform vec4 uDrop3;
uniform vec4 uDropRadius;  // px
uniform vec2 uView;        // the whole view, input px

uniform sampler2D uTexture;

out vec4 fragColor;

vec3 backdrop(vec2 px) {
  // Only what lies under the glass: the input outside it is not the page.
  px = clamp(px, uRect.xy + 1.0, uRect.xy + uRect.zw - 1.0);
  // Nor past the screen: a pill much wider than it magnifies towards its own
  // middle, which is out there, and would show the black beyond the page.
  px = clamp(px, vec2(1.0), uView - 1.0);
  vec2 st = clamp(px / uSize, vec2(0.0005), vec2(0.9995));
  return texture(uTexture, st).rgb;
}

float roundRect(vec2 p, vec2 b, float r) {
  vec2 q = abs(p) - b + r;
  return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

vec2 gHalf;
float gRadius;

float drop(vec2 p, vec4 r, float radius) {
  vec2 b = r.zw * 0.5 / uUnit;
  vec2 c = (r.xy + r.zw * 0.5 - uRect.xy - uRect.zw * 0.5) / uUnit;
  return roundRect(p - c, b, min(radius / uUnit, min(b.x, b.y)));
}

// Two drops of the same liquid: a neck grows where they come close.
float join(float a, float b, float k) {
  float h = max(k - abs(a - b), 0.0) / k;
  return min(a, b) - h * h * k * 0.25;
}

float shape(vec2 p) {
  if (uCount < 0.5) return roundRect(p, gHalf, gRadius);
  float k = max(uBlend / uUnit, 0.001);
  float d = drop(p, uDrop0, uDropRadius.x);
  if (uCount > 1.5) d = join(d, drop(p, uDrop1, uDropRadius.y), k);
  if (uCount > 2.5) d = join(d, drop(p, uDrop2, uDropRadius.z), k);
  if (uCount > 3.5) d = join(d, drop(p, uDrop3, uDropRadius.w), k);
  return d;
}

// The piece of glass a point of the rim belongs to: its centre (xy) and its
// half size (zw). Between two drops it goes over smoothly, so the light on
// the neck has no seam.
vec4 piece(vec2 p) {
  if (uCount < 0.5) return vec4(0.0, 0.0, gHalf);
  vec4 d = vec4(drop(p, uDrop0, uDropRadius.x), 1e3, 1e3, 1e3);
  if (uCount > 1.5) d.y = drop(p, uDrop1, uDropRadius.y);
  if (uCount > 2.5) d.z = drop(p, uDrop2, uDropRadius.z);
  if (uCount > 3.5) d.w = drop(p, uDrop3, uDropRadius.w);
  vec4 w = exp(-0.3 * (d - min(min(d.x, d.y), min(d.z, d.w))));
  w /= w.x + w.y + w.z + w.w;
  vec4 r = uDrop0 * w.x + uDrop1 * w.y + uDrop2 * w.z + uDrop3 * w.w;
  return vec4((r.xy + r.zw * 0.5 - uRect.xy - uRect.zw * 0.5) / uUnit,
              r.zw * 0.5 / uUnit);
}

// 1 on a plain rim, 0 where two drops flow together: the joint is clear.
float plainRim(vec2 p, float d) {
  if (uCount < 1.5) return 1.0;
  float m = min(drop(p, uDrop0, uDropRadius.x), drop(p, uDrop1, uDropRadius.y));
  if (uCount > 2.5) m = min(m, drop(p, uDrop2, uDropRadius.z));
  if (uCount > 3.5) m = min(m, drop(p, uDrop3, uDropRadius.w));
  return 1.0 - smoothstep(0.0, 3.0, m - d);
}

float line(float d, float w) {
  float x = d / w;
  return exp(-x * x);
}

// The reference darkens linear colour; on sRGB values the same factor is k^(1/2.2).
float dim(float k) { return pow(clamp(k, 0.0, 1.0), 1.0 / 2.2); }

float heightAt(vec2 p, float bevel) {
  float t = pow(clamp(-shape(p) / bevel, 0.0, 1.0), 1.0 / 1.4);
  return sqrt(1.0 - (1.0 - t) * (1.0 - t));
}

// Even noise without texture: a value for a pixel, the same in every frame.
float grain(vec2 px) {
  vec3 q = fract(vec3(px.xyx) * 0.1031);
  q += dot(q, q.yzx + 33.33);
  return fract((q.x + q.y) * q.z);
}

void main() {
  vec2 frag = FlutterFragCoord().xy;
  vec2 centerPx = uRect.xy + uRect.zw * 0.5;
  // Design units, origin at the glass centre.
  vec2 local = (frag - centerPx) / uUnit;
  gHalf = uRect.zw * 0.5 / uUnit;
  gRadius = min(uRadius / uUnit, min(gHalf.x, gHalf.y));
  // Inside or outside, the shader ends in one place: an early return with a
  // sampler breaks its compilation on Windows (flutter/flutter#190809).
  float dist = shape(local);
  float bevel = min(uBevel, max(gRadius * 1.2, 1.0));

  // Surface normal from the bevel height field.
  float e = 1.25;
  float h = heightAt(local, bevel);
  vec2 grad = vec2(heightAt(local + vec2(e, 0.0), bevel) - h,
                   heightAt(local + vec2(0.0, e), bevel) - h) / e;
  vec3 normal = normalize(vec3(-grad * 42.0, 1.0));
  float depth = clamp(1.0 - h, 0.0, 1.0);
  float edge = 1.0 - smoothstep(0.0, bevel * uEdgeBand, -dist);
  vec2 dir = normalize(vec2(shape(local + vec2(e, 0.0)) - dist,
                            shape(local + vec2(0.0, e)) - dist) + 1e-6);

  // Refraction: magnify the middle, bend inwards at the rim, split colours slightly.
  vec2 magnified = local / (uMag * h + 1.0);
  vec2 bend = -dir * uRefract * pow(edge, uBendCurve);
  float split = uDisp * 0.35;
  vec2 at = magnified;
  vec3 glass = vec3(
    backdrop(centerPx + (at + bend * (1.0 + split)) * uUnit).r,
    backdrop(centerPx + (at + bend) * uUnit).g,
    backdrop(centerPx + (at + bend * (1.0 - split)) * uUnit).b);
  if (uSaturation != 1.0) {
    glass = max(mix(vec3(dot(glass, vec3(0.2126, 0.7152, 0.0722))), glass, uSaturation), 0.0);
  }

  // Top reflection.
  float ny = local.y / gHalf.y;
  float nx = local.x / gHalf.x;
  float top = (1.0 - smoothstep(-0.05, 0.75, ny)) * (1.0 - nx * 0.12) * uTopRefl * 0.6 + uTopBase;
  glass *= pow(clamp(1.0 - vec3(1.0, 1.0, 0.72) * top, 0.0, 1.0), vec3(1.0 / 2.2));

  // Smoked glass: what is bright is held back, what is dark passes
  // untouched, so a label reads over a white frame without a veil over all.
  if (uCeiling != 0.0) {
    float m = abs(uCeiling);
    vec3 g = uCeiling > 0.0 ? glass : 1.0 - glass;
    // As bright as it looks (about linear light): the plain sum of the sRGB
    // values let a pure green or cyan through brighter than white.
    float l = sqrt(dot(g * g, vec3(0.2126, 0.7152, 0.0722)));
    g *= m * (1.0 - exp(-l / m)) / max(l, 1e-4);
    g = min(g, vec3(m * 1.35));
    glass = uCeiling > 0.0 ? g : 1.0 - g;
  }

  // Tint of the material (the page colour veil of our tokens).
  glass = mix(glass, uTint.rgb, uTint.a);

  // Inner shading: just inside the rim, a wide band on the left, a deep ring.
  float up = clamp(-dir.y, 0.0, 1.0);
  float right = clamp(dir.x, 0.0, 1.0);
  float left = clamp(-dir.x, 0.0, 1.0);
  float down = clamp(dir.y, 0.0, 1.0);
  float innerBand = smoothstep(bevel * -0.19, bevel * -0.024, dist);
  glass *= dim(1.0 - innerBand * (up + left * 0.6 + right * 0.3 + down * 0.15) * uInner * 2.2);
  float deepBand = smoothstep(bevel * -0.73, bevel * -0.13, dist);
  glass *= dim(1.0 - deepBand * left * uInner * 2.0);
  float hx = (dist + bevel * 0.45) / (bevel * 0.26);
  float ring = exp(-hx * hx);
  glass *= dim(1.0 - ring * (right * 0.9 + up * 0.5 + left * 0.4 + down * 0.3) * uInner * 1.5);

  // Rim light + fresnel, leaning towards the light.
  float fresnel = pow(clamp(1.0 - normal.z, 0.0, 1.0), 6.0);
  float rimW = max(1.1 / uUnit, 1.0) * uRimWidth;
  float rimLine = 1.0 - smoothstep(0.0, rimW * 1.6, abs(dist + rimW * 1.8));
  float fall = exp(-(local.y / 30.0) * (local.y / 30.0));
  float studio = right * right * fall * 0.9 + down * down * 0.2 + left * left * 0.55;
  float lightCos = dot(dir, uLightDir);
  float facing = clamp(lightCos, 0.0, 1.0);
  float away = clamp(-lightCos, 0.0, 1.0);
  float aimed = facing * facing * 0.9 + away * away * 0.55;
  float lean = uLightMix * 0.4;
  float rimDir = mix(studio, aimed, lean);
  float front = mix(right, facing, lean);
  glass += vec3(1.0) * (rimLine * rimDir * uRim + fresnel * front * uFresnel * step(0.001, uRim));

  // Caustic: warm light gathering inside the bottom edge.
  glass += vec3(1.0, 0.92, 0.86) * smoothstep(0.72, 0.98, depth) * down * uCaustic;

  // The spectral edge (DSN-053), the formula of spectral_edge.frag on the
  // outline of the drops: a hair of white light that gathers towards the
  // light and opposite to it and splits into its colours there. It takes a
  // part of its strength from the picture behind: over an empty page the
  // edge is quiet.
  if (uSpectral > 0.0) {
    float d = dist * uUnit / uDevicePx + 0.8;  // logical px from the line
    vec4 own = piece(local);
    vec2 q = local - own.xy;
    vec2 hot = uEdgeLight * own.zw;
    float reach = max(min(own.z, own.w) * 1.5, own.z * 0.63);
    float a = length(q - hot) / reach;
    float b = length(q + hot) / (reach * 0.8);
    float clear = plainRim(local, dist);
    float gather = (exp(-a * a) + 0.62 * exp(-b * b)) * clear;
    float env = dot(backdrop(centerPx + (local - dir * 6.0) * uUnit), vec3(0.2126, 0.7152, 0.0722));
    float w = 0.55 * (0.75 + 1.05 * gather);
    float phase = atan(q.y / own.w, q.x / own.z);
    float s = 0.55 * (0.35 + gather) * sin(phase * 2.0 + 0.9) * clear;
    vec3 rgb = vec3(line(d - s, w), line(d, w * 0.96), line(d + s, w));
    rgb = mix(rgb, vec3(max(rgb.r, max(rgb.g, rgb.b))), 0.16);
    // A darkened rim under the line gives the edge its depth.
    glass *= 1.0 - 0.34 * line(d + 2.2, 1.9);
    glass += uSpectral * (rgb * gather * (0.42 + 0.5 * env) + line(d, 0.6) * (0.10 + 0.08 * env));
  }

  // A wide blur has fewer than 256 steps: a grain of one step hides them,
  // or a dark sheet shows contour lines.
  glass += (grain(frag) + grain(frag + 57.0) - 1.0) / 255.0;

  // Antialiased edge against the plain backdrop.
  float aa = 1.0 / uUnit;
  float mask = 1.0 - smoothstep(-aa, aa * 0.5, dist);
  fragColor = vec4(mix(backdrop(frag), clamp(glass, 0.0, 1.0), mask), 1.0);
}
