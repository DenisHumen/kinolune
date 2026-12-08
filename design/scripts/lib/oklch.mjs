// SPDX-License-Identifier: MPL-2.0
// OKLab / OKLCH colour maths for palette derivation (DSN-030): mixes of palette roles
// (`color-mix(in oklab, …)`), the light variant of a palette (lightness and chroma in
// OKLCH, hue kept) and the WCAG helpers it needs. No dependencies.

import { contrast } from './dtcg.mjs';

const lin = (c) => (c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4);
const gam = (c) => (c <= 0.0031308 ? 12.92 * c : 1.055 * c ** (1 / 2.4) - 0.055);

/** sRGB components 0–1 → OKLab [L, a, b]. */
export function toOklab([r, g, b]) {
  const [R, G, B] = [lin(r), lin(g), lin(b)];
  const l = Math.cbrt(0.4122214708 * R + 0.5363325363 * G + 0.0514459929 * B);
  const m = Math.cbrt(0.2119034982 * R + 0.6806995451 * G + 0.1073969566 * B);
  const s = Math.cbrt(0.0883024619 * R + 0.2817188376 * G + 0.6299787005 * B);
  return [
    0.2104542553 * l + 0.793617785 * m - 0.0040720468 * s,
    1.9779984951 * l - 2.428592205 * m + 0.4505937099 * s,
    0.0259040371 * l + 0.7827717662 * m - 0.808675766 * s,
  ];
}

/** OKLab → linear-light-unclamped sRGB components (may be outside 0–1). */
function oklabToRawRgb([L, a, b]) {
  const l = (L + 0.3963377774 * a + 0.2158037573 * b) ** 3;
  const m = (L - 0.1055613458 * a - 0.0638541728 * b) ** 3;
  const s = (L - 0.0894841775 * a - 1.291485548 * b) ** 3;
  return [
    4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
    -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
    -0.0041960863 * l - 0.7034186147 * m + 1.707614701 * s,
  ];
}

const inGamut = (rgb) => rgb.every((c) => c >= -1e-6 && c <= 1 + 1e-6);

/** OKLab → sRGB components 0–1 (clamped). */
export function fromOklab(lab) {
  return oklabToRawRgb(lab).map((c) => Math.min(1, Math.max(0, gam(Math.min(1, Math.max(0, c))))));
}

/** sRGB → OKLCH [L, C, h°]. */
export function toOklch(rgb) {
  const [L, a, b] = toOklab(rgb);
  const C = Math.hypot(a, b);
  const h = C < 1e-6 ? 0 : ((Math.atan2(b, a) * 180) / Math.PI + 360) % 360;
  return [L, C, h];
}

/** OKLCH → sRGB, chroma reduced until the colour fits sRGB (hue and lightness kept). */
export function fromOklch([L, C, h]) {
  const rad = (h * Math.PI) / 180;
  let c = C;
  for (let i = 0; i < 40; i++) {
    const raw = oklabToRawRgb([L, c * Math.cos(rad), c * Math.sin(rad)]);
    if (inGamut(raw)) return raw.map((x) => gam(Math.min(1, Math.max(0, x))));
    c *= 0.9;
  }
  return fromOklab([L, 0, 0]);
}

/** Mix of two sRGB colours in OKLab: `w` of `b` into `a` (CSS color-mix(in oklab, a, b w)). */
export function mixOklab(a, b, w) {
  const A = toOklab(a);
  const B = toOklab(b);
  return fromOklab(A.map((x, i) => x + (B[i] - x) * w));
}

/** WCAG contrast of two opaque sRGB colours. */
export const ratio = (a, b) => contrast(a, b);

/**
 * Moves the OKLCH lightness of `rgb` towards `dir` (-1 darker, +1 lighter) in small steps
 * until it has at least `min`:1 against every colour in `against`; hue kept, chroma fitted
 * into sRGB. Returns the input when it already passes.
 */
export function ensureContrast(rgb, against, min, dir = -1) {
  const [L0, C, h] = toOklch(rgb);
  let out = rgb;
  for (let L = L0; L >= 0 && L <= 1; L += dir * 0.005) {
    out = fromOklch([L, C, h]);
    if (against.every((x) => ratio(out, x) >= min)) return out;
  }
  return out;
}
