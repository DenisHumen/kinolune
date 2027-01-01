// SPDX-License-Identifier: MPL-2.0
// A chart of a day: one quantity over time, with lines of scale, a cross under the pointer or the
// arrow keys, and holes where the server was off. Numbers and marks are ours; names come as text.

import { h } from './dom.js';
import { currentLang } from './i18n.js';

const NS = 'http://www.w3.org/2000/svg';
const svgEl = (tag, attrs = {}) => { const e = document.createElementNS(NS, tag); for (const [k, v] of Object.entries(attrs)) e.setAttribute(k, v); return e; };
const W = 1000;
const HOUR = 3600 * 1000;
const clock = (ms) => new Intl.DateTimeFormat(currentLang(), { hour: '2-digit', minute: '2-digit', hourCycle: 'h23' }).format(ms);

/** Runs of points that stand next to each other: a missing value or a missing time breaks the line. */
export function runs(times, values, step) {
  const out = [];
  let run = null;
  times.forEach((ms, i) => {
    const v = values[i];
    if (v === null || v === undefined) { run = null; return; }
    if (!run || ms - run.at(-1)[0] > step * 1.5) { run = []; out.push(run); }
    run.push([ms, v]);
  });
  return out;
}

/** Full hours for the axis: every 6, or less often or closer, so that 3 to 5 of them fit. */
export function hours(from, to) {
  const every = [1, 2, 3, 6, 12].find((n) => (to - from) / (n * HOUR) <= 5) || 12;
  const d = new Date(from);
  d.setMinutes(0, 0, 0);
  const out = [];
  for (; d.getTime() <= to; d.setHours(d.getHours() + 1)) if (d.getTime() >= from && d.getHours() % every === 0) out.push(d.getTime());
  return out;
}

/**
 * dayChart({ title, height, testid, fmt(v), tell(i) → node }) → element with update({ times, step, top, low, lines, label }).
 *   lines  [{ values, main }]: the main one is white with a shade under it, the other one grey
 *   low    where the scale begins (0); above 0 there is no shade, for a shade would lie
 *   tell   what the small window says of a moment
 */
export function dayChart({ title, height = 140, testid, fmt, tell }) {
  const svg = svgEl('svg', { viewBox: `0 0 ${W} ${height}`, preserveAspectRatio: 'none', 'aria-hidden': 'true' });
  const cross = h('i.cross', { hidden: true });
  const dots = h('div.dots');
  const tip = h('div.tip', { hidden: true });
  const scale = h('div.scale', { 'aria-hidden': 'true' });
  const plot = h('div.plot', { tabIndex: 0, role: 'img', 'data-testid': `${testid}-plot` }, svg, cross, dots, tip);
  plot.style.height = scale.style.height = `${height}px`;
  const axis = h('div.axis', { 'aria-hidden': 'true' });
  const box = h('div.day', { 'data-testid': testid }, scale, plot, axis);
  let d = { times: [], lines: [], top: 1, low: 0, step: 1 };
  let at = -1;
  const from = () => d.times[0];
  const span = () => Math.max(1, d.times.at(-1) - d.times[0]);
  const x = (ms) => ((ms - from()) / span()) * W;
  const y = (v) => (1 - Math.max(0, Math.min(1, (v - d.low) / (d.top - d.low)))) * (height - 4) + 2;

  const hide = () => { at = -1; for (const e of [tip, cross, dots]) e.hidden = true; };
  const show = (i) => {
    if (d.times.length < 2) return;
    at = Math.max(0, Math.min(d.times.length - 1, i));
    const px = x(d.times[at]) / W;
    for (const e of [tip, cross, dots]) e.hidden = false;
    cross.style.left = `${px * 100}%`;
    dots.replaceChildren(...d.lines.filter((l) => l.values[at] !== null && l.values[at] !== undefined).map((l) => { const e = h(l.main ? 'i.main' : 'i'); e.style.left = `${px * 100}%`; e.style.top = `${y(l.values[at])}px`; return e; }));
    tip.replaceChildren(tell(at));
    const w = plot.clientWidth;
    const right = px * w + 12 + tip.offsetWidth <= w;
    tip.style.left = `${Math.max(0, right ? px * w + 12 : px * w - 12 - tip.offsetWidth)}px`;
  };
  const nearest = (ms) => d.times.reduce((b, t, i) => (Math.abs(t - ms) < Math.abs(d.times[b] - ms) ? i : b), 0);
  plot.addEventListener('pointermove', (ev) => { if (d.times.length < 2) return; const r = plot.getBoundingClientRect(); show(nearest(from() + ((ev.clientX - r.left) / r.width) * span())); });
  plot.addEventListener('pointerleave', () => { if (document.activeElement !== plot || at < 0) hide(); });
  plot.addEventListener('blur', hide);
  plot.addEventListener('keydown', (ev) => {
    const last = d.times.length - 1;
    const to = { ArrowLeft: (at < 0 ? last + 1 : at) - 1, ArrowRight: at < 0 ? last : at + 1, Home: 0, End: last, PageUp: Math.max(0, (at < 0 ? last : at) - 12), PageDown: (at < 0 ? last : at) + 12 }[ev.key];
    if (to !== undefined && last > 0) { ev.preventDefault(); show(to); } else if (ev.key === 'Escape' && at >= 0) { ev.stopPropagation(); hide(); }
  });

  box.update = (next) => {
    d = { low: 0, ...next };
    const marks = [];
    if (d.times.length > 1) {
      for (const f of [0, 0.5]) marks.push(svgEl('line', { class: 'grid', x1: 0, x2: W, y1: y(d.low + (d.top - d.low) * (1 - f)), y2: y(d.low + (d.top - d.low) * (1 - f)), 'vector-effect': 'non-scaling-stroke' }));
      for (const l of d.lines) {
        for (const run of runs(d.times, l.values, d.step)) {
          // A lone point between two holes is a short dash, or nobody would see it.
          const pts = run.length > 1 ? run : [run[0], [Math.min(run[0][0] + d.step / 2, d.times.at(-1)), run[0][1]]];
          const path = pts.map(([ms, v], i) => `${i ? 'L' : 'M'}${x(ms).toFixed(1)} ${y(v).toFixed(1)}`).join('');
          if (l.main && d.low === 0) marks.push(svgEl('path', { class: 'shade', d: `${path}L${x(pts.at(-1)[0]).toFixed(1)} ${height}L${x(pts[0][0]).toFixed(1)} ${height}Z` }));
          marks.push(svgEl('path', { class: l.main ? 'line main' : 'line', d: path, 'vector-effect': 'non-scaling-stroke' }));
        }
      }
    }
    svg.replaceChildren(...marks);
    scale.replaceChildren(...(d.times.length > 1 ? [h('span', fmt(d.top)), h('span', fmt(d.low + (d.top - d.low) / 2)), h('span', fmt(d.low))] : []));
    plot.setAttribute('aria-label', [title, d.label].filter(Boolean).join('. '));
    axis.replaceChildren(...(d.times.length > 1 ? hours(from(), d.times.at(-1)).map((ms) => { const e = h('span', clock(ms)); const p = x(ms) / 10; e.style.left = `${p}%`; if (p < 4) e.className = 'first'; else if (p > 96) e.className = 'last'; return e; }) : []));
    if (at >= 0) show(at);
  };
  return box;
}
