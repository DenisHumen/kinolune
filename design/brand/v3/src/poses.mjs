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
  wide: 1, rim: 0, rimW: 0.03, body: 1, opacity: 0.88, bloom: 0.8, grey: false,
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
  512: { rim: 0.12, rimW: 0.016 },
  256: { rim: 0.4, rimW: 0.022 },
  128: { rim: 0.75, rimW: 0.034, wide: 1.25, bloom: 0.6, fit: 1.38 },
  64: { rim: 0.9, rimW: 0.066, wide: 1.8, bloom: 0.2, fit: 1.33, play: [0.40, 0.09, 0.28, 0.16] },
  48: { rim: 1, rimW: 0.088, wide: 2.4, bloom: 0, fit: 1.30, spread: 0.12, play: [0.41, 0.09, 0.285, 0.16] },
  32: { rim: 1, rimW: 0.12, wide: 3, bloom: 0, fit: 1.26, spread: 0.12, play: [0.43, 0.09, 0.285, 0.16], body: 1.6 },
};
/** On a light ground without a tile a bright rim eats the outline: there the edge stays dark. */
export const ON_LIGHT = { rim: 0, opacity: 0.96, light: [1.1, 0.35, 0.8, 1], bloom: 0 };
/** Below this the glass is gone: flat drawing, icon-24.svg and icon-16.svg. */
export const FLAT_SIZES = [24, 16];
