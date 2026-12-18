// SPDX-License-Identifier: MPL-2.0
//
// Kinolune logo v2, finalist A: "glass-crescent" (Стеклянный полумесяц).
// A frosted-glass crescent ("lune") cradles a solid rose play button ("kino").
// Layers: background (field + lamp light) / glass (the crescent slab) / glyph (the play).

import {
  PALETTE as C, f, doc, squircle, crescent, play, measure, inTri, inDisc, grain, blur,
} from './common.mjs';

export const KEY = 'glass-crescent';
const SRC = `${KEY}.mjs`;

// ------------------------------------------------------------------ geometry (1024 grid)
// Moon: disc r1 minus disc r2 shifted up-right, so the crescent opens towards 1–2 o'clock.
// Play: equilateral triangle with tangent-arc corners, sitting in the hollow with a
// constant clear gap to the inner arc. The pair is centred on the tile by the mean of its
// bbox centre and its area centroid (optical centre), not by the bbox alone.
const MAIN = { r1: 318, c2: [142, -98], r2: 258, pc: [126, -36], pr: 168, prad: 40, scale: 1 };
const SMALL = { r1: 318, c2: [156, -110], r2: 252, pc: [158, -44], pr: 150, prad: 40, scale: 1.16 };

function geometry(g) {
  const V0 = play(g.pc[0], g.pc[1], g.pr, g.prad).V;
  const m = measure((x, y) => (inDisc([0, 0], g.r1, x, y) && !inDisc(g.c2, g.r2, x, y)) || inTri(V0, x, y), 3);
  const bx = (m.box[0] + m.box[2]) / 2, by = (m.box[1] + m.box[3]) / 2;
  const ox = -(bx + m.cx) / 2, oy = -(by + m.cy) / 2; // offsets to the optical centre
  const k = g.scale;
  const T = (p) => [512 + (p[0] + ox) * k, 512 + (p[1] + oy) * k];
  const c1 = T([0, 0]), c2 = T(g.c2), pc = T(g.pc);
  const moon = crescent(c1, g.r1 * k, c2, g.r2 * k);
  const pl = play(pc[0], pc[1], g.pr * k, g.prad * k);
  // clear gap between the play's rounded corners and the inner arc (1024 units)
  const gap = Math.min(...pl.V.map((v) => g.r2 * k - Math.hypot(v[0] - c2[0], v[1] - c2[1]))) + g.prad * k * 0.5;
  const box = [512 + (m.box[0] + ox) * k, 512 + (m.box[1] + oy) * k, 512 + (m.box[2] + ox) * k, 512 + (m.box[3] + oy) * k];
  return { moon: moon.d, play: pl.d, c1, r1: g.r1 * k, c2, r2: g.r2 * k, pc, pr: g.pr * k, gap, box };
}

export const G = geometry(MAIN);
export const GS = geometry(SMALL);

// ------------------------------------------------------------------ colours per appearance
const MODES = {
  // default (iOS "light" appearance): Onyx — a graphite field into black, silver glass
  light: {
    bg: ['#3A3A3F', '#1C1C1F', C.bg], lamp: C.accent, lampA: 0.22, ember: C.accent2, emberA: 0.06,
    glassTop: '#FFFFFF', glassTopA: 0.60, glassBot: C.accent2, glassBotA: 0.16, frost: '#F2F2F5', frostA: 0.15,
    play: ['#FFFFFF', '#E6E6EA', '#B9B9C0'], bloom: C.accent, bloomA: 0.24, reflect: '#FFFFFF', reflectA: 0.30,
    shadow: '#000000', shadowA: 0.55, edge: 0.10, grain: true,
  },
  // iOS dark appearance: near-black field, the glass dimmer, the play stays white
  dark: {
    bg: ['#232326', '#121214', '#08080A'], lamp: C.accent, lampA: 0.14, ember: C.accent2, emberA: 0.04,
    glassTop: '#FFFFFF', glassTopA: 0.42, glassBot: C.accent2, glassBotA: 0.10, frost: '#F2F2F5', frostA: 0.10,
    play: ['#FFFFFF', '#E6E6EA', '#B9B9C0'], bloom: C.accent, bloomA: 0.20, reflect: '#FFFFFF', reflectA: 0.26,
    shadow: '#000000', shadowA: 0.6, edge: 0.09, grain: true,
  },
  // iOS tinted appearance: greys only, the system multiplies its tint over the luminance.
  // The glass is brighter than in the colour variants so the moon keeps a clear value step.
  tinted: {
    bg: ['#303032', '#19191A', '#0B0B0C'], lamp: '#FFFFFF', lampA: 0.08, ember: '#FFFFFF', emberA: 0.02,
    glassTop: '#FFFFFF', glassTopA: 0.66, glassBot: '#FFFFFF', glassBotA: 0.30, frost: '#FFFFFF', frostA: 0.16,
    play: ['#FFFFFF', '#F4F4F4', '#DADADA'], bloom: '#FFFFFF', bloomA: 0.12, reflect: '#FFFFFF', reflectA: 0.22,
    shadow: '#000000', shadowA: 0.6, edge: 0.10, grain: false,
  },
};

// ------------------------------------------------------------------ pieces
function defs(g, p) {
  return `<defs>
  <linearGradient id="bg" x1="150" y1="40" x2="880" y2="1000" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="${p.bg[0]}"/><stop offset=".52" stop-color="${p.bg[1]}"/><stop offset="1" stop-color="${p.bg[2]}"/></linearGradient>
  <radialGradient id="lamp" cx="230" cy="150" r="640" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="${p.lamp}" stop-opacity="${p.lampA}"/><stop offset="1" stop-color="${p.lamp}" stop-opacity="0"/></radialGradient>
  <radialGradient id="ember" cx="780" cy="900" r="440" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="${p.ember}" stop-opacity="${p.emberA}"/><stop offset="1" stop-color="${p.ember}" stop-opacity="0"/></radialGradient>
  <linearGradient id="glassFill" x1="250" y1="220" x2="620" y2="870" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="${p.glassTop}" stop-opacity="${p.glassTopA}"/><stop offset="1" stop-color="${p.glassBot}" stop-opacity="${p.glassBotA}"/></linearGradient>
  <linearGradient id="rim" x1="220" y1="190" x2="720" y2="870" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="#FFFFFF" stop-opacity=".95"/><stop offset=".45" stop-color="#FFFFFF" stop-opacity=".22"/><stop offset=".8" stop-color="#FFFFFF" stop-opacity=".06"/><stop offset="1" stop-color="#FFFFFF" stop-opacity=".34"/></linearGradient>
  <linearGradient id="playG" x1="0" y1="${f(g.pc[1] - g.pr)}" x2="0" y2="${f(g.pc[1] + g.pr * 0.6)}" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="${p.play[0]}"/><stop offset=".55" stop-color="${p.play[1]}"/><stop offset="1" stop-color="${p.play[2]}"/></linearGradient>
  <linearGradient id="playSheen" x1="0" y1="${f(g.pc[1] - g.pr)}" x2="0" y2="${f(g.pc[1] + 10)}" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="#FFFFFF" stop-opacity=".5"/><stop offset="1" stop-color="#FFFFFF" stop-opacity="0"/></linearGradient>
  <linearGradient id="litG" x1="200" y1="170" x2="700" y2="850" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="#fff"/><stop offset=".55" stop-color="#fff" stop-opacity="0"/></linearGradient>
  <linearGradient id="shadeG" x1="200" y1="170" x2="700" y2="850" gradientUnits="userSpaceOnUse"><stop offset=".45" stop-color="#fff" stop-opacity="0"/><stop offset="1" stop-color="#fff"/></linearGradient>
  <radialGradient id="glintG" cx="${f(g.c1[0] - g.r1 * 0.55)}" cy="${f(g.c1[1] - g.r1 * 0.55)}" r="300" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="#fff"/><stop offset="1" stop-color="#fff" stop-opacity="0"/></radialGradient>
  <mask id="litMask" maskUnits="userSpaceOnUse" x="0" y="0" width="1024" height="1024"><rect width="1024" height="1024" fill="url(#litG)"/></mask>
  <mask id="shadeMask" maskUnits="userSpaceOnUse" x="0" y="0" width="1024" height="1024"><rect width="1024" height="1024" fill="url(#shadeG)"/></mask>
  <mask id="glintMask" maskUnits="userSpaceOnUse" x="0" y="0" width="1024" height="1024"><rect width="1024" height="1024" fill="url(#glintG)"/></mask>
  <mask id="outsideMoon" maskUnits="userSpaceOnUse" x="0" y="0" width="1024" height="1024"><rect width="1024" height="1024" fill="#fff"/><path d="${g.moon}" fill="#000"/></mask>
  <clipPath id="moonClip"><path d="${g.moon}"/></clipPath>
  <clipPath id="playClip"><path d="${g.play}"/></clipPath>
  ${blur('b22', 22)}${blur('b30', 30)}${blur('b9', 9)}${blur('b4', 4)}${grain('grain')}
</defs>`;
}

const background = (p) => `<g id="background">
  <rect width="1024" height="1024" fill="url(#bg)"/>
  <rect width="1024" height="1024" fill="url(#lamp)"/>
  <rect width="1024" height="1024" fill="url(#ember)"/>${p.grain ? '\n  <rect width="1024" height="1024" filter="url(#grain)"/>' : ''}
</g>`;

const glass = (g, p) => `<g id="glass">
  <g mask="url(#outsideMoon)"><path d="${g.moon}" fill="${p.shadow}" opacity="${p.shadowA}" filter="url(#b22)" transform="translate(0 28)"/></g>
  <g clip-path="url(#moonClip)"><circle cx="${f(g.c1[0] - 200)}" cy="${f(g.c1[1] - 250)}" r="300" fill="${p.frost}" opacity="${p.frostA}" filter="url(#b22)"/></g>
  <path d="${g.moon}" fill="url(#glassFill)"/>
  <g clip-path="url(#moonClip)">
    <path d="${g.moon}" fill="none" stroke="#FFFFFF" stroke-opacity=".75" stroke-width="34" filter="url(#b9)" transform="translate(8 11)" mask="url(#litMask)"/>
    <path d="${g.moon}" fill="none" stroke="${p.frost}" stroke-opacity=".55" stroke-width="20" filter="url(#b9)" transform="translate(-5 -7)" mask="url(#shadeMask)"/>
    <circle cx="${f(g.pc[0] - 10)}" cy="${f(g.pc[1] + 30)}" r="${f(g.pr * 1.3)}" fill="${p.reflect}" opacity="${p.reflectA}" filter="url(#b22)"/>
  </g>
  <path d="${g.moon}" fill="none" stroke="url(#rim)" stroke-width="3.5"/>
  <g clip-path="url(#moonClip)"><circle cx="${f(g.c1[0] + 9)}" cy="${f(g.c1[1] + 11)}" r="${f(g.r1)}" fill="none" stroke="#FFFFFF" stroke-width="7" opacity=".85" mask="url(#glintMask)" filter="url(#b4)"/></g>
</g>`;

const glyph = (g, p) => `<g id="glyph">
  <circle cx="${f(g.pc[0])}" cy="${f(g.pc[1])}" r="${f(g.pr * 1.25)}" fill="${p.bloom}" opacity="${p.bloomA}" filter="url(#b30)"/>
  <path d="${g.play}" fill="${p.shadow}" opacity=".45" filter="url(#b22)" transform="translate(4 20)"/>
  <path d="${g.play}" fill="url(#playG)"/>
  <g clip-path="url(#playClip)">
    <path d="${g.play}" fill="url(#playSheen)" transform="translate(0 6)"/>
    <path d="${g.play}" fill="none" stroke="#1C1C1F" stroke-opacity="${p.grain ? 0.30 : 0}" stroke-width="16" filter="url(#b4)" transform="translate(-4 -8)"/>
  </g>
  <path d="${g.play}" fill="none" stroke="#FFFFFF" stroke-opacity=".55" stroke-width="2"/>
</g>`;

const SQ = squircle();

// ------------------------------------------------------------------ public API
/** Full app icon. shape: 'squircle' (masked, for previews and desktop) or 'square' (full bleed). */
export function icon(mode = 'light', shape = 'squircle') {
  const p = MODES[mode];
  const inner = `${background(p)}\n${glass(G, p)}\n${glyph(G, p)}`;
  const body = shape === 'square' ? inner
    : `<clipPath id="sq"><path d="${SQ}"/></clipPath>\n<g clip-path="url(#sq)">\n${inner}\n<path d="${SQ}" fill="none" stroke="#FFFFFF" stroke-opacity="${p.edge}" stroke-width="4"/>\n</g>`;
  return doc(SRC, 1024, 1024, `${defs(G, p)}\n${body}`, { title: `Kinolune app icon (${mode})` });
}

/** One layer, full bleed and unmasked (Icon Composer, tvOS, Android adaptive). */
export function layer(name, mode = 'light') {
  const p = MODES[mode];
  const body = { background: background(p), glass: glass(G, p), glyph: glyph(G, p) }[name];
  return doc(SRC, 1024, 1024, `${defs(G, p)}\n${body}`, { title: `Kinolune icon layer: ${name} (${mode})` });
}

/** Glass + glyph without the field: Android adaptive foreground, macOS/tvOS front layers. */
export function foreground(mode = 'light') {
  const p = MODES[mode];
  return doc(SRC, 1024, 1024, `${defs(G, p)}\n${glass(G, p)}\n${glyph(G, p)}`, { title: `Kinolune icon foreground (${mode})` });
}

// 16–32 px master: flat two-stop fills, thicker moon, bigger play, wider gap, no blur.
const SMALL_MODES = {
  light: { bg: ['#3A3A3F', C.bg], moon: ['#FFFFFF', '#C7C7CC'], play: ['#FFFFFF', '#D9D9DE'] },
  dark: { bg: ['#232326', '#08080A'], moon: ['#FFFFFF', '#C7C7CC'], play: ['#FFFFFF', '#D9D9DE'] },
  tinted: { bg: ['#333335', '#0D0D0E'], moon: ['#CDCDCD', '#A4A4A4'], play: ['#FFFFFF', '#F0F0F0'] },
};
export function small(mode = 'light', shape = 'squircle') {
  const p = SMALL_MODES[mode];
  const sq = squircle();
  const inner = `<rect width="1024" height="1024" fill="url(#sbg)"/>\n<path d="${GS.moon}" fill="url(#smoon)"/>\n<path d="${GS.play}" fill="url(#splay)"/>`;
  return doc(SRC, 1024, 1024, `<defs>
  <linearGradient id="sbg" x1="150" y1="40" x2="880" y2="1000" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="${p.bg[0]}"/><stop offset="1" stop-color="${p.bg[1]}"/></linearGradient>
  <linearGradient id="smoon" x1="200" y1="150" x2="700" y2="900" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="${p.moon[0]}"/><stop offset="1" stop-color="${p.moon[1]}"/></linearGradient>
  <linearGradient id="splay" x1="0" y1="${f(GS.pc[1] - GS.pr)}" x2="0" y2="${f(GS.pc[1] + GS.pr)}" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="${p.play[0]}"/><stop offset="1" stop-color="${p.play[1]}"/></linearGradient>
  <clipPath id="ssq"><path d="${sq}"/></clipPath>
</defs>
${shape === 'square' ? inner : `<g clip-path="url(#ssq)">${inner}</g>`}`, { title: `Kinolune app icon, 16–32 px (${mode})` });
}

/** Flat colour mark (docs, About, splash). `on`: 'dark' or 'light' background. */
export function mark(on = 'dark') {
  const moon = on === 'dark' ? ['#FFFFFF', C.accent2] : ['#3A3A3F', '#111113'];
  const pl = on === 'dark' ? ['#FFFFFF', C.accent] : ['#5F5F66', '#111113'];
  return doc(SRC, 1024, 1024, `<defs>
  <linearGradient id="mm" x1="220" y1="190" x2="660" y2="860" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="${moon[0]}"/><stop offset="1" stop-color="${moon[1]}"/></linearGradient>
  <linearGradient id="mp" x1="0" y1="${f(G.pc[1] - G.pr)}" x2="0" y2="${f(G.pc[1] + G.pr)}" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="${pl[0]}"/><stop offset="1" stop-color="${pl[1]}"/></linearGradient>
</defs>
<path id="moon" fill="url(#mm)" d="${G.moon}"/>
<path id="play" fill="url(#mp)" d="${G.play}"/>`, { title: 'Kinolune mark' });
}

/** Monochrome symbol, one fill: Android themed icon, Linux symbolic, tinted widgets. */
export function mono(fill = '#000000', { size = 1024, fit = 0 } = {}) {
  // fit > 0: scale the glyph so its bbox fills `fit` of the canvas (symbolic icons)
  const g = G;
  let tr = '';
  if (fit) {
    const w = g.box[2] - g.box[0], h = g.box[3] - g.box[1];
    const s = (1024 * fit) / Math.max(w, h);
    tr = ` transform="translate(512 512) scale(${f(s * 1000) / 1000}) translate(${f(-(g.box[0] + g.box[2]) / 2)} ${f(-(g.box[1] + g.box[3]) / 2)})"`;
  }
  return doc(SRC, size, size, `<g fill="${fill}"${tr}><path id="moon" d="${g.moon}"/><path id="play" d="${g.play}"/></g>`, { title: 'Kinolune symbol (monochrome)', vb: '0 0 1024 1024' });
}

/** Docker Hub / GHCR avatar: full-bleed square, glyph inside the circle crop's safe zone. */
export function avatar() {
  const p = MODES.light;
  return doc(SRC, 512, 512, `${defs(G, p)}\n${background(p)}\n<g transform="translate(512 512) scale(.84) translate(-512 -512)">\n${glass(G, p)}\n${glyph(G, p)}\n</g>`, { title: 'Kinolune container avatar', vb: '0 0 1024 1024' });
}

/** Glyph bbox in the 1024 grid (exporters use it to fit safe zones). */
export const glyphBox = G.box;
export const notes = { gap: f(G.gap), gapSmall: f(GS.gap), box: G.box.map(f) };
