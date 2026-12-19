// SPDX-License-Identifier: MPL-2.0
// Liquid-glass refraction for the floating layer (spec §3.9): a child `.lens`
// of a `.glass` element gets `backdrop-filter: url(#id)`, a displacement map
// shaped like the app shader's rounded box (design/flutter/pa_design/shaders/
// liquid_glass.frag): the backdrop bends only within 10 px of the edge,
// bend = (1 - t)^2.2, along the edge normal. The CSP is default-src 'self'
// (no data: images), so the map is drawn with in-document SVG gradients
// instead of a canvas image. Only Chromium applies url() backdrop filters;
// the blur lives on the parent, so a failed lens never takes it down.

const NS = 'http://www.w3.org/2000/svg';
const BAND = 10;
const STOPS = [0, 0.15, 0.3, 0.5, 0.7, 1];

const svgEl = (tag, attrs = {}, kids = []) => {
  const e = document.createElementNS(NS, tag);
  for (const [k, v] of Object.entries(attrs)) e.setAttribute(k, String(v));
  for (const k of kids) e.append(k);
  return e;
};

/** Is refraction on for this page (set by the shell from the browser and the user's settings)? */
export const refractOn = () => document.documentElement.classList.contains('lg-refract');

function defs() {
  let d = document.getElementById('lg-defs');
  if (!d) {
    const s = svgEl('svg', { class: 'defs', width: 0, height: 0, 'aria-hidden': 'true', focusable: 'false' }, [d = svgEl('defs', { id: 'lg-defs' })]);
    document.body.append(s);
  }
  return d;
}

/** Channel value at distance x (px) from an edge whose normal component is `n` (-1 or +1). */
const chan = (x, n) => Math.round(128 + 127 * n * Math.pow(1 - Math.min(1, x / BAND), 2.2));

function gradient(id, len, horizontal) {
  const band = Math.min(BAND, len / 2) / Math.max(1, len);
  const stops = [];
  const rgb = (v) => (horizontal ? `rgb(${v},0,0)` : `rgb(0,${v},0)`);
  for (const f of STOPS) stops.push(svgEl('stop', { offset: (f * band).toFixed(4), 'stop-color': rgb(chan(f * BAND, -1)) }));
  for (const f of [...STOPS].reverse()) stops.push(svgEl('stop', { offset: (1 - f * band).toFixed(4), 'stop-color': rgb(chan(f * BAND, 1)) }));
  return svgEl('linearGradient', horizontal
    ? { id, gradientUnits: 'userSpaceOnUse', x1: 0, y1: 0, x2: len, y2: 0 }
    : { id, gradientUnits: 'userSpaceOnUse', x1: 0, y1: 0, x2: 0, y2: len }, stops);
}

function build(id, w, h, r, scale) {
  const root = defs();
  for (const old of root.querySelectorAll(`[data-lens="${id}"]`)) old.remove();
  if (w < 4 || h < 4) return;
  const gx = gradient(`${id}-gx`, w, true);
  const gy = gradient(`${id}-gy`, h, false);
  const rx = svgEl('rect', { id: `${id}-mx`, width: w, height: h, rx: r, fill: `url(#${id}-gx)` });
  const ry = svgEl('rect', { id: `${id}-my`, width: w, height: h, rx: r, fill: `url(#${id}-gy)` });
  const filter = svgEl('filter', { id, x: 0, y: 0, width: w, height: h, filterUnits: 'userSpaceOnUse', primitiveUnits: 'userSpaceOnUse', 'color-interpolation-filters': 'sRGB' }, [
    svgEl('feImage', { href: `#${id}-mx`, x: 0, y: 0, width: w, height: h, result: 'mx' }),
    svgEl('feImage', { href: `#${id}-my`, x: 0, y: 0, width: w, height: h, result: 'my' }),
    svgEl('feComposite', { in: 'mx', in2: 'my', operator: 'arithmetic', k1: 0, k2: 1, k3: 1, k4: 0, result: 'map' }),
    svgEl('feDisplacementMap', { in: 'SourceGraphic', in2: 'map', scale, xChannelSelector: 'R', yChannelSelector: 'G' }),
  ]);
  for (const e of [gx, gy, rx, ry, filter]) { e.setAttribute('data-lens', id); root.append(e); }
}

/**
 * Gives a `.glass` element its lens: buildLens(header, 'lg-head', 14).
 * Rebuilt on resize (debounced 100 ms). No-op when refraction is off.
 * Returns a function that detaches it.
 */
export function buildLens(el, id, scale) {
  let lens = el.querySelector(':scope > .lens');
  if (!lens) {
    lens = document.createElement('span');
    lens.className = 'lens';
    lens.setAttribute('aria-hidden', 'true');
    el.prepend(lens);
  }
  lens.style.setProperty('--lens', `url(#${id})`);
  if (!refractOn() || typeof ResizeObserver === 'undefined') return () => {};
  let timer = 0;
  const run = () => {
    const r = parseFloat(getComputedStyle(el).borderTopLeftRadius) || 0;
    build(id, Math.round(el.offsetWidth), Math.round(el.offsetHeight), r, scale);
  };
  const ro = new ResizeObserver(() => { clearTimeout(timer); timer = setTimeout(run, 100); });
  ro.observe(el);
  run();
  return () => { ro.disconnect(); clearTimeout(timer); for (const o of defs().querySelectorAll(`[data-lens="${id}"]`)) o.remove(); };
}
