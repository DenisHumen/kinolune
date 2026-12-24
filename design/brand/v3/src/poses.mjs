// SPDX-License-Identifier: MPL-2.0
//
// Kinolune logo v3 (DSN-058): every number of the drawing. Lengths are in radii of the
// moon, y points up. `npm run brand:v3:render` turns this file into pictures.

/** The chosen composition (candidate B, "nested"). */
export const BASE = {
  fit: 1.42,             // half of the canvas
  centre: [-0.05, -0.02], // optical centre of moon + button
  yaw: 0, pitch: 0, roll: 0,
  hole: [0.4465, 0.308, 0.811], tip: 0.018, melt: 0.6,
  play: [0.39, 0.10, 0.26, 0.15],
  depth: [0.288, 0.145],
  spread: 0.15,
  beam: [-0.42, 3.0],
  light: [1.1, 1.3, 1.2, 1],
  wide: 1, rim: 0.42, rimW: 0.016, tint: 0.8, fill: [0, 0], body: 0.34, opacity: 0.9, bloom: 0.8, grey: false, part: 0,
};

/** Compositions that were compared; A is the picture the owner chose, as it was. */
export const CANDIDATES = {
  A: ['Как выбрано', { play: [0.396, 0.113, 0.239, 0.126], depth: [0.288, 0.13], centre: [-0.03, 0], tip: 0.012, melt: 0.3, light: [1, 1, 1, 1] }],
  B: ['Плотнее: выбран', {}],
  C: ['Тонкий серп', { hole: [0.40, 0.276, 0.85], play: [0.33, 0.09, 0.27, 0.15] }],
  D: ['Прямой серп', { hole: [0.52, 0.15, 0.811], play: [0.41, 0.05, 0.26, 0.15], centre: [-0.10, 0] }],
  E: ['Толстый серп', { hole: [0.50, 0.345, 0.77], play: [0.47, 0.17, 0.235, 0.14], depth: [0.33, 0.145] }],
  F: ['В повороте', { yaw: -0.34, pitch: 0.1 }],
  G: ['Крупная кнопка', { hole: [0.47, 0.27, 0.80], play: [0.42, 0.09, 0.30, 0.15], depth: [0.30, 0.15] }],
  H: ['Свет снаружи', { beam: [0.45, 3.0] }],
};

/** What changes with the size: thinner detail goes, the drawn rim and the lights grow. */
export const SIZES = {
  512: { fit: 1.30, rim: 0.75, rimW: 0.022, wide: 1.15, fill: [0, 0.07] },
  256: { fit: 1.29, rim: 0.85, rimW: 0.030, wide: 1.3, fill: [0, 0.11] },
  128: { fit: 1.27, rim: 0.95, rimW: 0.044, wide: 1.6, bloom: 0.6, fill: [0, 0.22] },
  64: { fit: 1.25, rim: 0.9, rimW: 0.066, wide: 2.1, bloom: 0.2, play: [0.40, 0.09, 0.28, 0.16], fill: [0.08, 0.60] },
  48: { fit: 1.24, rim: 0.9, rimW: 0.088, wide: 2.6, bloom: 0, play: [0.41, 0.09, 0.285, 0.16], fill: [0.28, 0.82] },
  32: { fit: 1.22, rim: 0.9, rimW: 0.12, wide: 3, bloom: 0, play: [0.43, 0.09, 0.285, 0.16], fill: [0.68, 1] },
};
/** On a light ground without a tile a bright rim eats the outline: there the edge stays dark. */
export const ON_LIGHT = { rim: 0, opacity: 0.96, light: [1.1, 0.35, 0.8, 1], bloom: 0, body: 1.6, fill: [0, 0.10] };

const NUM = Object.keys(SIZES).map(Number).sort((a, b) => a - b);
/** The drawing of a tile `px` wide: between the sizes above every number is blended. */
export function style(px) {
  const p = Math.min(Math.max(px, NUM[0]), NUM.at(-1));
  const hi = NUM.find((n) => n >= p), lo = NUM.findLast((n) => n <= p);
  const [a, b] = [lo, hi].map((n) => ({ ...BASE, ...SIZES[n] }));
  const t = hi === lo ? 0 : Math.log(p / lo) / Math.log(hi / lo);
  const mix = (x, y) => (Array.isArray(x) ? x.map((v, i) => mix(v, y[i])) : typeof x === 'number' ? x + (y - x) * t : x);
  return Object.fromEntries(Object.keys(a).map((k) => [k, mix(a[k], b[k])]));
}

/**
 * Pictures of the glass that brand-build-v3.mjs composes into the icons of the systems.
 * Name: `<what>-<canvas px>-<tile px>`: the mark as it stands in a tile of that width, in
 * the middle of the canvas. Every size is rendered, nothing is scaled down.
 */
export const tileOf = (px) => (px <= 48 ? px : 2 * Math.round((px * 15) / 32)); // desktop icons keep a small margin
export const MAC = { 32: 28, 64: 52, 128: 104, 256: 206, 512: 412, 1024: 824 };
/** The bare mark of the start screens: 128 wide in a canvas of 160. */
export const START = [160, 320, 480];
const startTile = (px) => Math.round(px * 1.05);
export const PARTS = (() => {
  const out = {};
  const add = (what, canvas, tile, extra = {}, seenAt = tile) => {
    const s = style(seenAt);
    out[`${what}-${canvas}-${tile}`] = { size: canvas, o: { ...s, ...extra, fit: (s.fit * canvas) / tile } };
  };
  for (const n of [32, 40, 44, 48, 50, 55, 63, 64, 66, 72, 75, 88, 96, 100, 128, 144, 176, 192, 200, 256, 512]) add('icon', n, tileOf(n));
  for (const n of [180, 512, 1024]) add('icon', n, n); // full bleed
  for (const [n, t] of Object.entries(MAC)) add('icon', +n, t);
  // iOS makes every size from one picture of 1024: it is drawn for the 180 px of a phone.
  add('ios', 1024, 1024, {}, 180);
  add('grey', 1024, 1024, { grey: true }, 180);
  for (const n of [48, 72, 96, 144, 192]) add('round', n, Math.round(n * 0.86));
  for (const n of [108, 162, 216, 324, 432]) add('android', n, Math.round(n * 0.64));
  for (const n of [240, 480, 768, 1024]) for (const [i, what] of [[1, 'moon'], [2, 'play']]) add(what, n, n === 1024 ? n : Math.round(n * 0.98), { part: i, bloom: 0 });
  for (const [n, t] of [[112, 128], [150, 150], [188, 188], [225, 225], [300, 300], [600, 600], [360, 440], [720, 880]]) add('mark', n, t);
  for (const n of START) { add('start', n, startTile(n)); add('line', n, startTile(n), { part: 3, bloom: 0.9, rimW: 0.05 }); }
  for (const n of [64, 128, 192]) { add('app', n, Math.round(n * 1.18)); add('app-light', n, Math.round(n * 1.18), ON_LIGHT); }
  return out;
})();


/** Below this the glass is gone: flat drawing, icon-24.svg and icon-16.svg. */
export const FLAT_SIZES = [24, 16];
