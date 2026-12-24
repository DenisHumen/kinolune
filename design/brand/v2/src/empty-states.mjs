// SPDX-License-Identifier: MPL-2.0
//
// Empty-state illustrations (DSN-016) in the language of logo v2 "glass-crescent":
// flat shapes on a transparent 512×384 canvas, one soft lamp glow, line work in the glass
// tone, the brand mark as the "hero" of each scene. Two schemes: for dark and light UI.
// Palette «Оникс» (docs/design/palette-v2.md). No text: the app draws the
// title and the hint under the picture in the current language.

import { PALETTE as C, doc } from './common.mjs';
import { mark } from './glass-crescent.mjs';

const SRC = 'empty-states.mjs';
export const W = 512;
export const H = 384;

/** Scenes, in the order of the preview sheet. Keys are the file names. */
export const SCENES = ['library', 'sources', 'search', 'watchlist', 'offline', 'music'];

const SCHEMES = {
  // dark UI (default): surface on graphite, lines in the glass tone
  dark: { line: C.accent2, lineA: 0.55, surface: C.surface, edge: '#2C2C30', glow: C.accent, glowA: 0.2, accent: C.accent, floorA: 0.18, floor: '#000000' },
  // light UI
  light: { line: '#6E6E74', lineA: 0.6, surface: '#F2F2F4', edge: '#D6D6DA', glow: C.accent, glowA: 0.14, accent: '#3A3A3E', floorA: 0.1, floor: '#1A1A1C' },
};

const defs = (p) => `<defs>
  <radialGradient id="glow" cx="256" cy="186" r="190" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="${p.glow}" stop-opacity="${p.glowA}"/><stop offset="1" stop-color="${p.glow}" stop-opacity="0"/></radialGradient>
  <radialGradient id="floor" cx="256" cy="330" r="150" gradientTransform="translate(0 297) scale(1 .1)" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="${p.floor}" stop-opacity="${p.floorA}"/><stop offset="1" stop-color="${p.floor}" stop-opacity="0"/></radialGradient>
</defs>`;

const base = () => '<rect width="512" height="384" fill="url(#glow)"/>\n<ellipse cx="256" cy="330" rx="170" ry="17" fill="url(#floor)"/>';

/** Round to 3 decimals for compact, stable output. */
const r3 = (v) => Math.round(v * 1000) / 1000;

/**
 * The brand mark (flat colour version) centred at (cx, cy), `s` px wide. Placed as a
 * transformed <g>, not a nested <svg>: flutter_svg (the app draws these, DSN-021) does not
 * position nested <svg> elements.
 */
let current = mark; // v3 passes its own drawing (DSN-058)
const brand = (scheme, cx, cy, s, extra = '') => {
  const svg = current(scheme === 'dark' ? 'dark' : 'light');
  const body = svg
    .replace(/^[\s\S]*?<svg[^>]*>/, '')
    .replace(/<\/svg>\s*$/, '')
    .replace(/<!--[\s\S]*?-->\n?/g, '')
    .replace(/<title>[\s\S]*?<\/title>\n?/, '');
  const vb = svg.match(/viewBox="([^"]+)"/)[1].split(/\s+/).map(Number);
  const k = s / vb[2];
  return `<g transform="translate(${r3(cx - s / 2 - vb[0] * k)} ${r3(cy - s / 2 - vb[1] * k)}) scale(${r3(k * 1e6) / 1e6})"${extra}>${body}</g>`;
};

const stroke = (p, w = 6, a = p.lineA) => `fill="none" stroke="${p.line}" stroke-opacity="${a}" stroke-width="${w}" stroke-linecap="round" stroke-linejoin="round"`;
const card = (p) => `fill="${p.surface}" stroke="${p.edge}" stroke-width="3"`;

const scenes = {
  // Медиатека пуста: three empty poster frames, the mark on the front one.
  library: (p, s) => `<g transform="rotate(-11 176 214)"><rect x="126" y="134" width="100" height="148" rx="14" ${stroke(p, 5)} stroke-dasharray="2 14"/></g>
<g transform="rotate(11 336 214)"><rect x="286" y="134" width="100" height="148" rx="14" ${stroke(p, 5)} stroke-dasharray="2 14"/></g>
<rect x="190" y="104" width="132" height="196" rx="18" ${card(p)}/>
${brand(s, 256, 196, 92)}
<path d="M218 266 H294" ${stroke(p, 6)}/>`,

  // Нет источников: a folder with the mark and a "+" badge.
  sources: (p, s) => `<path d="M150 132 a16 16 0 0 1 16 -16 h52 a16 16 0 0 1 12 6 l14 16 h102 a16 16 0 0 1 16 16 v128 a16 16 0 0 1 -16 16 h-180 a16 16 0 0 1 -16 -16 z" ${card(p)}/>
<path d="M150 160 H362" stroke="${p.edge}" stroke-width="3"/>
${brand(s, 256, 222, 92)}
<circle cx="356" cy="118" r="30" fill="${p.accent}"/>
<path d="M356 104 V132 M342 118 H370" stroke="${s === 'dark' ? C.bg : '#FFFFFF'}" stroke-width="6" stroke-linecap="round"/>`,

  // Ничего не найдено: a lens over the mark, the handle down-right.
  search: (p, s) => `<circle cx="236" cy="176" r="86" fill="${p.surface}" fill-opacity=".7"/>
${brand(s, 236, 176, 96, ' opacity=".55"')}
<circle cx="236" cy="176" r="86" ${stroke(p, 10)}/>
<path d="M300 240 L352 292" ${stroke(p, 18)}/>
<circle cx="364" cy="120" r="5" fill="${p.line}" fill-opacity="${p.lineA}"/><circle cx="384" cy="148" r="3.5" fill="${p.line}" fill-opacity="${p.lineA}"/><circle cx="130" cy="236" r="4" fill="${p.line}" fill-opacity="${p.lineA}"/>`,

  // «Буду смотреть» / избранное пусто: a bookmark ribbon with the mark.
  watchlist: (p, s) => `<path d="M196 96 a14 14 0 0 1 14 -14 h92 a14 14 0 0 1 14 14 v206 l-60 -44 l-60 44 z" ${card(p)}/>
${brand(s, 256, 166, 88)}
<path d="M150 150 l-18 -6 M146 184 h-22 M150 218 l-18 6 M362 150 l18 -6 M366 184 h22 M362 218 l18 6" ${stroke(p, 5)}/>`,

  // Нет связи: a cloud, a slash across it, the mark beneath.
  offline: (p, s) => `<path d="M170 222 a46 46 0 0 1 12 -90 a72 72 0 0 1 136 -12 a52 52 0 0 1 24 102 z" ${card(p)}/>
${brand(s, 256, 174, 74, ' opacity=".7"')}
<path d="M176 92 L336 262" stroke="${p.accent}" stroke-width="9" stroke-linecap="round"/>
<path d="M214 284 h84 M236 304 h40" ${stroke(p, 6)}/>`,

  // Нет музыки: a record with grooves, the mark on the label.
  music: (p, s) => `<circle cx="256" cy="190" r="112" fill="${p.surface}" stroke="${p.edge}" stroke-width="3"/>
<circle cx="256" cy="190" r="92" ${stroke(p, 2, 0.35)}/><circle cx="256" cy="190" r="76" ${stroke(p, 2, 0.3)}/><circle cx="256" cy="190" r="60" ${stroke(p, 2, 0.25)}/>
<path d="M190 120 a96 96 0 0 1 60 -26" ${stroke(p, 5)}/>
<circle cx="256" cy="190" r="44" fill="${s === 'dark' ? '#1F1F21' : '#FFFFFF'}" stroke="${p.edge}" stroke-width="2"/>
${brand(s, 256, 190, 62)}
<circle cx="352" cy="166" r="14" fill="${p.accent}"/><path d="M364 166 V102 l28 -8 v18 l-28 8" fill="none" stroke="${p.accent}" stroke-width="7" stroke-linecap="round" stroke-linejoin="round"/>`,
};

/** One illustration: `scene` from SCENES, `scheme` 'dark' or 'light', `drawMark(scheme)` the SVG of the mark. */
export function emptyState(scene, scheme = 'dark', drawMark = mark) {
  current = drawMark;
  const p = SCHEMES[scheme];
  return doc(SRC, W, H, `${defs(p)}\n${base()}\n${scenes[scene](p, scheme)}`, { title: `Kinolune empty state: ${scene} (${scheme} UI)` });
}
