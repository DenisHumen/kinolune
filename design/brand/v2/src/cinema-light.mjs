// SPDX-License-Identifier: MPL-2.0
//
// Kinolune logo v2, finalist B: "cinema-light" (Лунный проектор).
// The crescent ("lune") is a projector's reflector: a small lamp sits in its hollow and
// throws a cone of moonlight towards the screen ("kino"). The beam is light, not an object:
// several soft sheets that fade out and land as a faint glow on the tile's right edge.
// Layers: background (field + screen glow) / glass (the beam, lamp and halos) / glyph (the moon).

import { PALETTE as C, f, P, doc, squircle, measure, inDisc, blur, grain } from './common.mjs';

export const KEY = 'cinema-light';
const SRC = `${KEY}.mjs`;

// ------------------------------------------------------------------ geometry (1024 grid)
const ANG = (9 * Math.PI) / 180; // beam axis, degrees below horizontal (a booth throws slightly down)
const DIR = [Math.cos(ANG), Math.sin(ANG)];
const NRM = [-DIR[1], DIR[0]];
const HALF = (21 * Math.PI) / 180; // beam half-angle

function moonGeom(c, R, rr = 0.84, dd = 0.44) {
  const r = rr * R, d = dd * R;
  const c2 = [c[0] + d * DIR[0], c[1] + d * DIR[1]];
  const x = (R * R - r * r + d * d) / (2 * d), h = Math.sqrt(R * R - x * x);
  const A = [c[0] + x * DIR[0] + h * NRM[0], c[1] + x * DIR[1] + h * NRM[1]];
  const B = [c[0] + x * DIR[0] - h * NRM[0], c[1] + x * DIR[1] - h * NRM[1]];
  return { c, R, c2, r, x, d: `M${P(...A)}A${f(R)} ${f(R)} 0 1 1 ${P(...B)}A${f(r)} ${f(r)} 0 1 0 ${P(...A)}Z` };
}

/** Circular sector from q along the axis, softened apex and far corners. */
function sector(q, len, half, apexR = 16, endR = 24) {
  const ray = (s, t) => [q[0] + t * Math.cos(ANG + s * half), q[1] + t * Math.sin(ANG + s * half)];
  const k = apexR / Math.sin(half);
  const a1 = ray(-1, k), a2 = ray(1, k);
  const e1in = ray(-1, len - endR), e1 = ray(-1, len), e2in = ray(1, len - endR), e2 = ray(1, len);
  const dA = endR / len;
  const arc = (s) => [q[0] + len * Math.cos(ANG + s), q[1] + len * Math.sin(ANG + s)];
  return `M${P(...a1)}L${P(...e1in)}Q${P(...e1)} ${P(...arc(-half + dA))}A${f(len)} ${f(len)} 0 0 1 ${P(...arc(half - dA))}Q${P(...e2)} ${P(...e2in)}L${P(...a2)}Q${P(...q)} ${P(...a1)}Z`;
}

/** Truncated sector (a beam that starts at distance t0): the small icon and the symbol. */
function frustum(q, t0, t1, half, rr = 14) {
  const pt = (s, t) => [q[0] + t * Math.cos(ANG + s * half), q[1] + t * Math.sin(ANG + s * half)];
  const a0 = pt(-1, t0), a1 = pt(-1, t1), b1 = pt(1, t1), b0 = pt(1, t0);
  // rounded by a same-colour stroke at draw time; geometry stays exact here
  return `M${P(...a0)}L${P(...a1)}A${f(t1)} ${f(t1)} 0 0 1 ${P(...b1)}L${P(...b0)}A${f(t0)} ${f(t0)} 0 0 0 ${P(...a0)}Z`;
}

// Main composition: the moon is placed so the moon + the visible first half of the beam
// sit on the tile's optical centre (the old exploration pushed the glyph left).
const R = 206;
const M = moonGeom([0, 0], R);
const LAMP_OFF = -0.10 * R;
function place(c0, beamVis) {
  // centre moon + visible beam (sampled) on 512/512 by the mean of bbox centre and centroid
  const q = [LAMP_OFF * DIR[0], LAMP_OFF * DIR[1]];
  const inBeam = (x, y) => {
    const dx = x - q[0], dy = y - q[1], t = dx * DIR[0] + dy * DIR[1];
    if (t < 0.5 * R || t > beamVis) return false;
    return Math.abs(Math.atan2(dx * NRM[0] + dy * NRM[1], t)) < HALF;
  };
  const m = measure((x, y) => (inDisc([0, 0], R, x, y) && !inDisc(M.c2, M.r, x, y)) || inBeam(x, y), 4);
  const bx = (m.box[0] + m.box[2]) / 2, by = (m.box[1] + m.box[3]) / 2;
  return [c0[0] - (bx + m.cx) / 2, c0[1] - (by + m.cy) / 2];
}
const C0 = place([530, 512], 1.9 * R);
const MOON = moonGeom(C0, R);
const Q = [C0[0] + LAMP_OFF * DIR[0], C0[1] + LAMP_OFF * DIR[1]];
const L = 3.1 * R; // beam runs off the tile edge
const LAMP_R = 0.085 * R;
const BEAM = sector(Q, L, HALF);
const BEAM_HALO = sector(Q, L, HALF * 1.55, 10, 60);
const BEAM_CORE = sector(Q, L * 0.72, HALF * 0.38, 6, 30);
const gx = (t) => [Q[0] + t * DIR[0], Q[1] + t * DIR[1]];
const SCREEN = gx(L * 0.98); // where the beam lands (off the right edge)

// ------------------------------------------------------------------ colours per appearance
const MODES = {
  light: { // default appearance: burgundy-graphite hall
    bg: ['#4B2431', '#241A1E', '#120E10'], screen: C.accent, screenA: 0.34, halo: '#FFF3EA', haloA: 0.08,
    moon: ['#FFF8F2', '#D9C6B7'], beam0: '#FBEDE4', beam1: C.accent, beamA: 1, coreA: 0.55, softA: 0.20,
    lamp: '#FFF6EE', lit: '#EBA6AF', litA: 0.55, spec: 0.55, shadow: '#000000', shadowA: 0.45, edge: 0.14, streakA: 0.16, grain: true,
  },
  dark: { // dark appearance: near-black graphite, the beam a touch dimmer
    bg: ['#2C2226', '#141012', '#0A0909'], screen: C.accent, screenA: 0.24, halo: '#FFF3EA', haloA: 0.06,
    moon: ['#F7EEE6', '#CDB9A8'], beam0: '#F6E6DD', beam1: C.accent, beamA: 0.85, coreA: 0.45, softA: 0.16,
    lamp: '#FFF6EE', lit: '#E7A3AC', litA: 0.5, spec: 0.45, shadow: '#000000', shadowA: 0.5, edge: 0.12, streakA: 0.12, grain: true,
  },
  tinted: { // greys only; the beam has a long opaque plateau so tinting keeps a clear value step
    bg: ['#303032', '#161617', '#0A0A0A'], screen: '#FFFFFF', screenA: 0.10, halo: '#FFFFFF', haloA: 0.05,
    moon: ['#FFFFFF', '#D2D2D2'], beam0: '#FFFFFF', beam1: '#FFFFFF', beamA: 0.85, coreA: 0.5, softA: 0.14,
    lamp: '#FFFFFF', lit: '#FFFFFF', litA: 0.35, spec: 0.5, shadow: '#000000', shadowA: 0.55, edge: 0.12, streakA: 0.10, grain: false,
  },
};

function defs(p, tinted) {
  const [x1, y1] = gx(0), [x2, y2] = gx(L);
  const stops = tinted
    ? `<stop offset="0.06" stop-color="${p.beam0}" stop-opacity="${p.beamA}"/><stop offset="0.38" stop-color="${p.beam1}" stop-opacity="${f(p.beamA * 0.7)}"/><stop offset="0.7" stop-color="${p.beam1}" stop-opacity="${f(p.beamA * 0.18)}"/><stop offset="0.95" stop-color="${p.beam1}" stop-opacity="0"/>`
    : `<stop offset="0.06" stop-color="${p.beam0}" stop-opacity="${p.beamA}"/><stop offset="0.36" stop-color="${p.beam1}" stop-opacity="${f(p.beamA * 0.5)}"/><stop offset="0.68" stop-color="${p.beam1}" stop-opacity="${f(p.beamA * 0.14)}"/><stop offset="0.95" stop-color="${p.beam1}" stop-opacity="0"/>`;
  return `<defs>
  <linearGradient id="bg" x1="180" y1="0" x2="844" y2="1024" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="${p.bg[0]}"/><stop offset=".55" stop-color="${p.bg[1]}"/><stop offset="1" stop-color="${p.bg[2]}"/></linearGradient>
  <radialGradient id="screen" cx="${f(SCREEN[0])}" cy="${f(SCREEN[1])}" r="430" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="${p.screen}" stop-opacity="${p.screenA}"/><stop offset="1" stop-color="${p.screen}" stop-opacity="0"/></radialGradient>
  <radialGradient id="halo" cx="${f(C0[0])}" cy="${f(C0[1])}" r="${f(R * 1.9)}" gradientUnits="userSpaceOnUse"><stop offset=".45" stop-color="${p.halo}" stop-opacity="${p.haloA}"/><stop offset="1" stop-color="${p.halo}" stop-opacity="0"/></radialGradient>
  <linearGradient id="moonG" x1="${f(C0[0] - R * 0.8)}" y1="${f(C0[1] - R * 0.9)}" x2="${f(C0[0] + R * 0.6)}" y2="${f(C0[1] + R * 0.9)}" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="${p.moon[0]}"/><stop offset="1" stop-color="${p.moon[1]}"/></linearGradient>
  <linearGradient id="beam" x1="${f(x1)}" y1="${f(y1)}" x2="${f(x2)}" y2="${f(y2)}" gradientUnits="userSpaceOnUse">${stops}</linearGradient>
  <linearGradient id="beamSoft" x1="${f(x1)}" y1="${f(y1)}" x2="${f(x2)}" y2="${f(y2)}" gradientUnits="userSpaceOnUse"><stop offset="0.1" stop-color="${p.beam0}" stop-opacity="${p.softA}"/><stop offset="1" stop-color="${p.beam1}" stop-opacity="0"/></linearGradient>
  <linearGradient id="core" x1="${f(x1)}" y1="${f(y1)}" x2="${f(gx(L * 0.72)[0])}" y2="${f(gx(L * 0.72)[1])}" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="#FFFFFF" stop-opacity="${p.coreA}"/><stop offset="1" stop-color="#FFFFFF" stop-opacity="0"/></linearGradient>
  <linearGradient id="streak" x1="${f(x1)}" y1="${f(y1)}" x2="${f(gx(L * 0.8)[0])}" y2="${f(gx(L * 0.8)[1])}" gradientUnits="userSpaceOnUse"><stop offset="0.1" stop-color="#FFFFFF" stop-opacity="${p.streakA}"/><stop offset="1" stop-color="#FFFFFF" stop-opacity="0"/></linearGradient>
  <radialGradient id="lampGlow" cx="${f(Q[0])}" cy="${f(Q[1])}" r="${f(LAMP_R * 3)}" gradientUnits="userSpaceOnUse"><stop offset="0.3" stop-color="${p.lamp}" stop-opacity="0.65"/><stop offset="1" stop-color="${p.lamp}" stop-opacity="0"/></radialGradient>
  <linearGradient id="spec" x1="0" y1="${f(C0[1] - R)}" x2="0" y2="${f(C0[1])}" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="#FFFFFF" stop-opacity="${p.spec}"/><stop offset="1" stop-color="#FFFFFF" stop-opacity="0"/></linearGradient>
  <linearGradient id="edge" x1="0" y1="0" x2="0" y2="1024" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="#FFFFFF" stop-opacity="${p.edge * 1.6}"/><stop offset=".5" stop-color="#FFFFFF" stop-opacity="${p.edge * 0.4}"/><stop offset="1" stop-color="#FFFFFF" stop-opacity="${p.edge * 0.7}"/></linearGradient>
  <clipPath id="moonClip"><path d="${MOON.d}"/></clipPath>
  <clipPath id="beamClip"><path d="${BEAM}"/></clipPath>
  ${blur('b22', 22)}${blur('b28', 28)}${blur('b10', 10)}${blur('b5', 5)}${blur('b3', 3)}${grain('grain', 0.04, 11)}
</defs>`;
}

const background = (p) => `<g id="background">
  <rect width="1024" height="1024" fill="url(#bg)"/>
  <rect width="1024" height="1024" fill="url(#screen)"/>
  <rect width="1024" height="1024" fill="url(#halo)"/>${p.grain ? '\n  <rect width="1024" height="1024" filter="url(#grain)"/>' : ''}
</g>`;

// light streaks inside the beam (dust in the projector light), clipped to the beam
const streaks = [-0.55, -0.12, 0.3, 0.68].map((s, i) => {
  const a = ANG + s * HALF, t0 = 0.6 * R, t1 = L * (0.62 + 0.06 * (i % 2));
  return `<path d="M${P(Q[0] + t0 * Math.cos(a), Q[1] + t0 * Math.sin(a))}L${P(Q[0] + t1 * Math.cos(a), Q[1] + t1 * Math.sin(a))}" stroke="url(#streak)" stroke-width="${i % 2 ? 6 : 10}" stroke-linecap="round" filter="url(#b5)"/>`;
}).join('');

const glass = () => `<g id="glass">
  <path d="${BEAM_HALO}" fill="url(#beamSoft)" filter="url(#b28)"/>
  <path d="${BEAM}" fill="url(#beam)" filter="url(#b5)"/>
  <g clip-path="url(#beamClip)" fill="none">${streaks}</g>
  <path d="${BEAM_CORE}" fill="url(#core)" filter="url(#b10)"/>
  <circle cx="${f(Q[0])}" cy="${f(Q[1])}" r="${f(LAMP_R * 3)}" fill="url(#lampGlow)"/>
  <circle cx="${f(Q[0])}" cy="${f(Q[1])}" r="${f(LAMP_R)}" fill="#FFFFFF" fill-opacity=".96"/>
</g>`;

const glyph = (p) => `<g id="glyph">
  <path d="${MOON.d}" transform="translate(0 18)" fill="${p.shadow}" opacity="${p.shadowA}" filter="url(#b22)"/>
  <path d="${MOON.d}" fill="url(#moonG)" stroke="url(#moonG)" stroke-width="16" stroke-linejoin="round"/>
  <g clip-path="url(#moonClip)">
    <path d="${MOON.d}" fill="none" stroke="url(#spec)" stroke-width="7"/>
    <circle cx="${f(MOON.c2[0])}" cy="${f(MOON.c2[1])}" r="${f(MOON.r + 4)}" fill="none" stroke="${p.lit}" stroke-opacity="${p.litA}" stroke-width="26" filter="url(#b10)"/>
  </g>
</g>`;

const SQ = squircle();

// ------------------------------------------------------------------ public API
export function icon(mode = 'light', shape = 'squircle') {
  const p = MODES[mode];
  const inner = `${background(p)}\n${glass()}\n${glyph(p)}`;
  const body = shape === 'square' ? inner
    : `<clipPath id="sq"><path d="${SQ}"/></clipPath>\n<g clip-path="url(#sq)">\n${inner}\n<path d="${SQ}" fill="none" stroke="url(#edge)" stroke-width="5"/>\n</g>`;
  return doc(SRC, 1024, 1024, `${defs(p, mode === 'tinted')}\n${body}`, { title: `Kinolune app icon (${mode})` });
}

export function layer(name, mode = 'light') {
  const p = MODES[mode];
  const body = { background: background(p), glass: glass(), glyph: glyph(p) }[name];
  return doc(SRC, 1024, 1024, `${defs(p, mode === 'tinted')}\n${body}`, { title: `Kinolune icon layer: ${name} (${mode})` });
}

export function foreground(mode = 'light') {
  const p = MODES[mode];
  return doc(SRC, 1024, 1024, `${defs(p, mode === 'tinted')}\n${glass()}\n${glyph(p)}`, { title: `Kinolune icon foreground (${mode})` });
}

// ------------------------------------------------------------------ 16–32 px master
// The moon fills more of the tile; the beam is a short opaque fan that starts after a clear
// gap at the horns, so the hollow never reads as a Pac-Man mouth, a "G" or an eye.
const SR = 300, SM = moonGeom([0, 0], SR, 0.80, 0.50);
const SQ0 = [-0.06 * SR * DIR[0], -0.06 * SR * DIR[1]];
const FAN = { t0: SM.x + 0.14 * SR, t1: 1.78 * SR, half: HALF * 0.92 };
const SMALL_MODES = {
  light: { bg: ['#4B2431', '#120E10'], moon: '#FBF3EC', beam: ['#F6CDD2', '#C27580'] },
  dark: { bg: ['#2E2428', '#0A0909'], moon: '#F7EEE6', beam: ['#F1C3C9', '#B86C78'] },
  tinted: { bg: ['#333335', '#0A0A0A'], moon: '#FFFFFF', beam: ['#D8D8D8', '#9A9A9A'] },
};
function smallBody(p) {
  const { t0, t1, half } = FAN; // the fan starts just past the horns' chord
  const fan = frustum(SQ0, t0, t1, half);
  // centre moon + fan on the tile, scaled to fill
  const x0 = -SR, x1 = SQ0[0] + t1 * Math.cos(ANG), y0 = -SR, y1 = SR;
  const s = 840 / Math.max(x1 - x0, y1 - y0);
  const tr = `translate(512 512) scale(${f(s * 1000) / 1000}) translate(${f(-(x0 + x1) / 2)} ${f(-(y0 + y1) / 2 - 10)})`;
  const [gx1, gy1] = [SQ0[0] + t0 * DIR[0], SQ0[1] + t0 * DIR[1]], [gx2, gy2] = [SQ0[0] + t1 * DIR[0], SQ0[1] + t1 * DIR[1]];
  return {
    defs: `<linearGradient id="sfan" x1="${f(gx1)}" y1="${f(gy1)}" x2="${f(gx2)}" y2="${f(gy2)}" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="${p.beam[0]}"/><stop offset=".6" stop-color="${p.beam[1]}"/><stop offset="1" stop-color="${p.beam[1]}" stop-opacity=".55"/></linearGradient>`,
    body: `<g transform="${tr}"><path d="${fan}" fill="url(#sfan)" stroke="url(#sfan)" stroke-width="22" stroke-linejoin="round"/><path d="${SM.d}" fill="${p.moon}" stroke="${p.moon}" stroke-width="18" stroke-linejoin="round"/></g>`,
  };
}
export function small(mode = 'light', shape = 'squircle') {
  const p = SMALL_MODES[mode];
  const sb = smallBody(p);
  const inner = `<rect width="1024" height="1024" fill="url(#sbg)"/>\n${sb.body}`;
  return doc(SRC, 1024, 1024, `<defs>
  <linearGradient id="sbg" x1="180" y1="0" x2="844" y2="1024" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="${p.bg[0]}"/><stop offset="1" stop-color="${p.bg[1]}"/></linearGradient>
  ${sb.defs}
  <clipPath id="ssq"><path d="${squircle()}"/></clipPath>
</defs>
${shape === 'square' ? inner : `<g clip-path="url(#ssq)">${inner}</g>`}`, { title: `Kinolune app icon, 16–32 px (${mode})` });
}

// ------------------------------------------------------------------ symbol (one fill)
// Moon + one detached fan of light. Same parts as the small icon.
function symbolParts() {
  const { t0, t1, half } = FAN;
  const fan = frustum(SQ0, t0, t1, half);
  const x0 = -SR - 9, x1 = SQ0[0] + t1 * Math.cos(ANG) + 11, y0 = -SR - 9, y1 = SR + 9;
  return { fan, box: [x0, y0, x1, y1] };
}
export function mono(fill = '#000000', { size = 1024, fit = 0.86 } = {}) {
  const s0 = symbolParts();
  const s = (1024 * (fit || 0.86)) / Math.max(s0.box[2] - s0.box[0], s0.box[3] - s0.box[1]);
  const tr = `translate(512 512) scale(${f(s * 1000) / 1000}) translate(${f(-(s0.box[0] + s0.box[2]) / 2)} ${f(-(s0.box[1] + s0.box[3]) / 2)})`;
  return doc(SRC, size, size, `<g fill="${fill}" stroke="${fill}" stroke-linejoin="round" transform="${tr}"><path id="moon" d="${SM.d}" stroke-width="18"/><path id="beam" d="${s0.fan}" stroke-width="22"/></g>`, { title: 'Kinolune symbol (monochrome)', vb: '0 0 1024 1024' });
}

/** Flat colour mark (docs, About, splash). */
export function mark(on = 'dark') {
  const s0 = symbolParts();
  const s = 880 / Math.max(s0.box[2] - s0.box[0], s0.box[3] - s0.box[1]);
  const tr = `translate(512 512) scale(${f(s * 1000) / 1000}) translate(${f(-(s0.box[0] + s0.box[2]) / 2)} ${f(-(s0.box[1] + s0.box[3]) / 2)})`;
  const moon = on === 'dark' ? '#F7EEE6' : '#3A262C';
  const beam = on === 'dark' ? ['#F6CDD2', C.accent] : [C.accent, '#8E4252'];
  const { t0, t1 } = FAN;
  const a = [SQ0[0] + t0 * DIR[0], SQ0[1] + t0 * DIR[1]], b = [SQ0[0] + t1 * DIR[0], SQ0[1] + t1 * DIR[1]];
  return doc(SRC, 1024, 1024, `<defs><linearGradient id="mb" x1="${f(a[0])}" y1="${f(a[1])}" x2="${f(b[0])}" y2="${f(b[1])}" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="${beam[0]}"/><stop offset="1" stop-color="${beam[1]}"/></linearGradient></defs>
<g transform="${tr}" stroke-linejoin="round"><path id="beam" d="${s0.fan}" fill="url(#mb)" stroke="url(#mb)" stroke-width="22"/><path id="moon" d="${SM.d}" fill="${moon}" stroke="${moon}" stroke-width="18"/></g>`, { title: 'Kinolune mark' });
}

export function avatar() {
  const p = MODES.light;
  return doc(SRC, 512, 512, `${defs(p, false)}\n${background(p)}\n<g transform="translate(512 512) scale(.84) translate(-512 -512)">\n${glass()}\n${glyph(p)}\n</g>`, { title: 'Kinolune container avatar', vb: '0 0 1024 1024' });
}

export const glyphBox = [C0[0] - R, C0[1] - R, Math.min(1024, Q[0] + 1.9 * R), C0[1] + R];
export const notes = { moonCentre: C0.map(f), lamp: Q.map(f), R };
