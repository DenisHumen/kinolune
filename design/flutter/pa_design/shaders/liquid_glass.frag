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
uniform float uRadius;     // corner radius, px
uniform float uUnit;       // px per design unit
uniform float uBevel;      // design units
uniform float uRefract;    // design units at the rim
uniform float uMag;        // magnify the middle
uniform float uDisp;       // colour split
uniform float uBendCurve;  // falloff of the bend from the rim
uniform float uEdgeBand;   // depth of the bend band, share of the bevel
uniform float uRim;
uniform float uRimWidth;
uniform float uFresnel;
uniform float uInner;
uniform float uCaustic;
uniform float uTopRefl;
uniform float uTopBase;
uniform float uSaturation;
uniform vec2 uLightDir;
uniform float uLightMix;
uniform vec4 uTint;        // tint colour (rgb) and how much of it covers the glass
uniform float uDevicePx;   // physical px per logical px
uniform float uSpectral;   // dispersed light in the edge (DSN-053)
uniform float uShade;      // how much bright content is held back
uniform float uGlint;      // where the light sits along the glass, -1..1
uniform float uCount;      // drops on this surface; 0: the rect is the glass
uniform float uBlend;      // reach of the neck between two drops, px
uniform vec4 uDrop0;       // left, top, width, height, input px
uniform vec4 uDrop1;
uniform vec4 uDrop2;
uniform vec4 uDrop3;
uniform vec4 uDropRadius;  // px

uniform sampler2D uTexture;

out vec4 fragColor;

vec3 backdrop(vec2 px) {
  // Only what lies under the glass: the input outside it is not the page.
  px = clamp(px, uRect.xy + 1.0, uRect.xy + uRect.zw - 1.0);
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

// White light spread by the edge: blue outside, amber inside.
vec3 disperse(float x) {
  vec3 at = (vec3(x) - vec3(-0.62, 0.0, 0.62)) / vec3(0.62, 0.50, 0.62);
  return exp(-at * at);
}

// The reference darkens linear colour; on sRGB values the same factor is k^(1/2.2).
float dim(float k) { return pow(clamp(k, 0.0, 1.0), 1.0 / 2.2); }

float heightAt(vec2 p, float bevel) {
  float t = pow(clamp(-shape(p) / bevel, 0.0, 1.0), 1.0 / 1.4);
  return sqrt(1.0 - (1.0 - t) * (1.0 - t));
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

  // Bright content is held back, dark content keeps its colour: a label
  // reads over a white frame and the glass still shows what is behind.
  float light = dot(glass, vec3(0.2126, 0.7152, 0.0722));
  glass /= 1.0 + uShade * light;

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

  // The spectral edge (DSN-053): a hair-thin line of dispersed light. It
  // is brightest where the edge faces the light and opposite to it, runs
  // out along the straight sides, and takes its strength from the picture
  // behind the glass: over an empty page the edge is quiet.
  if (uSpectral > 0.0) {
    float inside = -dist * uUnit / uDevicePx;  // logical px from the edge
    float along = clamp(lightCos, -1.0, 1.0);
    float a = pow(max(along, 0.0), 2.5) * exp(-pow((nx - uGlint) / 0.55, 2.0));
    float b = pow(max(-along, 0.0), 2.5) * exp(-pow((nx + uGlint) / 0.55, 2.0));
    float hot = max(a, b * 0.85);
    float width = mix(0.55, 1.5, hot);
    float x = (width * 1.25 - inside) / width;
    float env = dot(backdrop(centerPx + (local - dir * 6.0) * uUnit), vec3(0.2126, 0.7152, 0.0722));
    // A darkened rim under the line gives the edge its depth.
    glass *= 1.0 - 0.28 * exp(-pow((inside - width * 2.4) / 1.8, 2.0));
    glass += disperse(x) * uSpectral * (0.15 + 0.10 * env + hot * (0.42 + 0.8 * env));
  }

  // Antialiased edge against the plain backdrop.
  float aa = 1.0 / uUnit;
  float mask = 1.0 - smoothstep(-aa, aa * 0.5, dist);
  fragColor = vec4(mix(backdrop(frag), clamp(glass, 0.0, 1.0), mask), 1.0);
}
