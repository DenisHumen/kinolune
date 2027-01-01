// SPDX-License-Identifier: MPL-2.0
// The objects themselves, large: black glass and the light on its edge (after DeviceArt of the app).
// A gradient is allowed only here, inside a drawn object. Lit means it answers, dark means it is off.
// Colours are classes of shell.css ("Objects"), so a palette changes them too.
//   art.disk({ used, s, label, kind })  kind: hdd | ssd | usb; the ring is only how full it is, always white
//   art.plate({ s, label })             a small disk for 9..24 in a case
//   art.slot()  art.container(glyph, s)  art.folder(posters, glyph, s)  art.router()  art.globe()
//   art.server(s)  art.datacenter()  art.person(letter)  art.moon()  art.qr()
//   withMark(art, s)                     the object with its mark at the lower right corner
import { glyph, mark } from './icons.js';

export const FILM = '../../../clients/flutter/app/assets/demo-films/';
const svg = (w, h, body, c = '') => `<svg class="art ${c}" viewBox="0 0 ${w} ${h}" aria-hidden="true" focusable="false">${body}</svg>`;
const edge = (a, t, on) => `<g class="a-edge${on ? '' : ' dark'}"><${t} ${a} class="e-out"/><${t} ${a} class="e-in"/><${t} ${a} class="e"/></g>`;
const thing = (a, t, lit) => `<${t} ${a} class="a-body"/><${t} ${a} class="a-light" opacity="${lit}"/>${edge(a, t, lit > 0)}`;
const pane = (x, y, w, h, r, lit = .8) => thing(`x="${x}" y="${y}" width="${w}" height="${h}" rx="${r}"`, 'rect', lit);
const shape = (d, lit = .8) => thing(`d="${d}" stroke-linejoin="round"`, 'path', lit);
const wedge = (cx, cy, r, a, b) => { const p = (t) => `${(cx + r * Math.cos(t * Math.PI / 180)).toFixed(1)} ${(cy + r * Math.sin(t * Math.PI / 180)).toFixed(1)}`; return `M${cx} ${cy}L${p(a)}A${r} ${r} 0 0 1 ${p(b)}z`; };
const inside = (g, x, y, k, on) => `<g class="a-glyph" transform="translate(${x} ${y}) scale(${k})" opacity="${on ? 1 : .5}">${glyph(g)}</g>`;

export const art = {
  disk({ used = 0, s = 'ok', label = '', kind = 'hdd' } = {}) {
    const on = s !== 'off', L = 2 * Math.PI * 37;
    const name = label ? `<text x="${String(label).length > 2 ? 12 : 15}" y="121" class="a-name${String(label).length > 2 ? ' sn' : ''}">${label}</text>` : '<path class="a-line" d="M15 112h26M15 119h16"/>';
    if (kind === 'ssd') return svg(96, 136, `${pane(3, 3, 90, 130, 10, on ? .7 : 0)}<g opacity="${on ? 1 : .4}"><rect class="a-well" x="15" y="16" width="66" height="52" rx="6"/><path class="a-rim" d="M24 28h20v12H24zM52 28h20v12H52z"/>
      <path class="a-track" d="M16 82h64"/>${used ? `<path class="a-used" d="M16 82h${(64 * used).toFixed(1)}"/>` : ''}<path class="a-line" d="M58 133v-9M66 133v-9M74 133v-9M82 133v-9"/>${name}</g>`, 'a-disk');
    return svg(96, 136, `${kind === 'usb' ? '<path class="a-plug" d="M38-9h20V4H38z"/>' : ''}${pane(3, 3, 90, 130, 13, on ? .8 : 0)}<g opacity="${on ? 1 : .4}"><circle class="a-well" cx="48" cy="50" r="33"/>
      <g clip-path="url(#platter)"><g class="a-shine" filter="url(#soft)"><path d="${wedge(48, 50, 40, 206, 246)}" opacity=".42"/><path d="${wedge(48, 50, 40, 28, 64)}" opacity=".2"/></g></g><circle class="a-rim" cx="48" cy="50" r="32.5"/>
      <circle class="a-track" cx="48" cy="50" r="37"/>${used ? `<circle class="a-used" cx="48" cy="50" r="37" pathLength="1000" stroke-dasharray="${Math.round(used * 1000)} 1000" transform="rotate(-90 48 50)"/>` : ''}
      <circle class="a-hub" cx="48" cy="50" r="9"/><circle class="a-dot" cx="48" cy="50" r="2.5" opacity=".8"/>
      <path class="a-arm" d="M79 108 60 68l-3-2 1 4 13 42z"/><circle class="a-hub" cx="75" cy="110" r="7.5"/><circle class="a-dot" cx="75" cy="110" r="2" opacity=".6"/>${name}</g>`, 'a-disk');
  },
  plate: ({ s = 'ok', label = '', kind = 'hdd' } = {}) => svg(44, 62, `${pane(1.5, 1.5, 41, 59, 7, s === 'off' ? 0 : .7)}${kind === 'ssd' ? '<path class="a-line" d="M12 14h20M12 21h20"/>' : '<circle class="a-well" cx="22" cy="20" r="11"/><circle class="a-rim" cx="22" cy="20" r="11"/><circle class="a-dot" cx="22" cy="20" r="2"/>'}<text x="22" y="51" text-anchor="middle" class="a-name small">${label}</text>`, 'a-plate'),
  slot: (r = 13) => svg(96, 136, `<rect class="a-slot" x="3" y="3" width="90" height="130" rx="${r}"/>${inside('add', 33, 53, 1.25, 1)}`, 'a-disk'),
  box: () => svg(96, 96, `<rect class="a-slot" x="9" y="9" width="78" height="79" rx="12"/>${inside('add', 33, 33, 1.25, 1)}`),
  container: (g, s = 'ok') => svg(96, 96, `${shape('M25 8h46q5 0 7 4.5L87 31H9l9-18.5Q20 8 25 8z', s === 'off' ? 0 : 1.3)}${shape('M9 31h78v46q0 11-11 11H20Q9 88 9 77z', s === 'off' ? 0 : .7)}${inside(g, 33, 44.5, 1.25, s !== 'off')}`),
  folder: (posters = [], g = '', s = 'ok') => svg(112, 88, `${shape('M6 20q0-10 10-10h22q4 0 7 3l7 7h44q10 0 10 10v40H6z', s === 'off' ? 0 : .5)}
      ${posters.slice(0, 3).map((p, i) => `<svg x="${15 + i * 29}" y="${[5, 12, 7][i]}" width="25" height="50"><image href="${FILM}${p}-poster.jpg" width="25" height="37.5" preserveAspectRatio="xMidYMid slice"/></svg>`).join('')}
      ${shape('M6 44q0-8 8-8h84q8 0 8 8v28q0 10-10 10H16Q6 82 6 72z', s === 'off' ? 0 : .8)}${g ? inside(g, 44, 47, 1, s !== 'off') : ''}`),
  router: () => svg(120, 84, `<path class="a-stick" d="M28 42 20 10M92 42l8-32"/>${pane(6, 40, 108, 36, 13)}<path class="a-line" d="M60 58h34"/><g class="a-dot"><circle cx="24" cy="58" r="2.6"/><circle cx="35" cy="58" r="2.6" opacity=".7"/><circle cx="46" cy="58" r="2.6" opacity=".3"/></g>`),
  globe: () => svg(84, 84, `${thing('cx="42" cy="42" r="37"', 'circle', 1)}<g class="a-rim"><ellipse cx="42" cy="42" rx="16" ry="37"/><path d="M5 42h74M10 24h64M10 60h64"/></g>`),
  server: (s = 'ok') => svg(160, 112, `${pane(4, 6, 152, 100, 20, s === 'off' ? 0 : .8)}${[20, 44, 68, 92].map((x) => `<rect class="a-well a-rim" x="${x}" y="24" width="19" height="64" rx="5"/>${s === 'off' ? '' : `<path class="a-stick" d="M${x + 5.5} 80h8"/>`}`).join('')}<circle class="a-dot" cx="135" cy="56" r="3.4" opacity="${s === 'off' ? .2 : 1}"/>`),
  datacenter: () => svg(132, 116, `${shape('M58 9q8-6 16 0l46 35q5 4 5 10v44q0 11-11 11H18Q7 109 7 98V54q0-6 5-10z', .6)}${pane(30, 50, 72, 20, 7, .9)}${pane(30, 76, 72, 20, 7, .9)}<g class="a-dot"><circle cx="92" cy="60" r="2"/><circle cx="92" cy="86" r="2"/></g><path class="a-line" d="M40 60h26M40 86h26"/>`),
  person: (l) => svg(96, 96, `${thing('cx="48" cy="48" r="43"', 'circle', 1)}<text x="48" y="60" text-anchor="middle" class="a-letter">${l}</text>`),
  // The crescent of Kinolune: only an empty library waits under it.
  moon: () => svg(96, 96, shape('M58 8a41 41 0 1 0 30 60A34 34 0 0 1 58 8z', 1)),
  // Not a real code: a drawing of one, the same every time.
  qr: () => { const n = 25; let d = '', v = 7; for (let y = 0; y < n; y++) for (let x = 0; x < n; x++) { v = (v * 73 + x * 11 + y * 5 + 19) % 251; const eye = (x < 8 && y < 8) || (x > 16 && y < 8) || (x < 8 && y > 16); if (!eye && v % 2) d += `M${x} ${y}h1v1h-1z`; } const e = (x, y) => `M${x} ${y}h7v7h-7zM${x + 1} ${y + 1}v5h5v-5zM${x + 2} ${y + 2}h3v3h-3z`; return `<svg class="qr" viewBox="-2 -2 29 29" role="img" aria-label="QR-код, рисунок для макета"><rect x="-2" y="-2" width="29" height="29" rx="2"/><path fill-rule="evenodd" d="${d}${e(0, 0)}${e(18, 0)}${e(0, 18)}"/></svg>`; },
};

export const withMark = (a, s = 'ok') => `<span class="thing">${a}${mark(s)}</span>`;

export const DEFS = `<svg class="defs" width="0" height="0" aria-hidden="true" focusable="false"><defs>
  <clipPath id="platter"><circle cx="48" cy="50" r="32.5"/></clipPath><filter id="soft" x="-20%" y="-20%" width="140%" height="140%"><feGaussianBlur stdDeviation="3.2"/></filter>
  <linearGradient id="g-body" x1="0" y1="0" x2="0" y2="1"><stop class="g-b1"/><stop class="g-b2" offset="1"/></linearGradient>
  <radialGradient id="g-light" cx=".22" cy="0" r="1.15"><stop class="g-w" stop-opacity=".34"/><stop class="g-w" offset=".25" stop-opacity=".2"/><stop class="g-w" offset=".55" stop-opacity=".07"/><stop class="g-w" offset="1" stop-opacity=".02"/></radialGradient>
  <linearGradient id="g-e" x1="0" y1="0" x2="1" y2="1"><stop class="g-w" stop-opacity=".95"/><stop class="g-w" offset=".3" stop-opacity=".34"/><stop class="g-w" offset=".65" stop-opacity=".2"/><stop class="g-w" offset="1" stop-opacity=".6"/></linearGradient>
  <linearGradient id="g-out" x1="0" y1="0" x2="1" y2="1"><stop class="g-cold" stop-opacity=".55"/><stop class="g-cold" offset=".22" stop-opacity="0"/><stop class="g-warm" offset=".82" stop-opacity="0"/><stop class="g-warm" offset="1" stop-opacity=".4"/></linearGradient>
  <linearGradient id="g-in" x1="0" y1="1" x2="1" y2="0"><stop class="g-cold" stop-opacity=".25"/><stop class="g-cold" offset=".2" stop-opacity="0"/><stop class="g-warm" offset="1" stop-opacity=".18"/></linearGradient>
</defs></svg>`;
