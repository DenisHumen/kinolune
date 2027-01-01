// SPDX-License-Identifier: MPL-2.0
import { h } from './dom.js';
import { currentLang, t } from './i18n.js';

const NS = 'http://www.w3.org/2000/svg';
const svgEl = (tag, attrs = {}) => { const e = document.createElementNS(NS, tag); for (const [k, v] of Object.entries(attrs)) e.setAttribute(k, v); return e; };

/**
 * A resource chart (Proxmox-like, monochrome): chart({points: [{t, ...}],
 * series: [{key, label}], fmt(v), max, title, height = 72, testid, axis}).
 * First series: area + 1.25 px ink line; second: ink-3 line. Max label
 * top-left, tooltip and a keyboard cursor (Left/Right when focused).
 * Returns the element; el.update({points, max}) redraws in place (the
 * tooltip state survives). axis: true draws "60 min · 30 min · now" under it.
 */
export function chart({ points = [], series, fmt = String, max, title = '', height = 72, testid, axis = false }) {
  const W = 600, H = height;
  const box = h('div.chart', { 'data-testid': testid });
  const plot = h('div.chart-plot', { tabIndex: 0, role: 'img' });
  plot.style.height = `${H}px`;
  const s = svgEl('svg', { viewBox: `0 0 ${W} ${H}`, preserveAspectRatio: 'none', 'aria-hidden': 'true' });
  const area = svgEl('path', { class: 'area' });
  const lines = series.map((_, i) => svgEl('path', { class: i ? 'line second' : 'line', 'vector-effect': 'non-scaling-stroke' }));
  const cursor = svgEl('line', { class: 'cursor', y1: 0, y2: H, 'vector-effect': 'non-scaling-stroke' });
  s.append(area, ...lines, cursor);
  const maxLabel = h('span.chart-max');
  const tip = h('div.chart-tip', { hidden: true });
  const empty = h('p.chart-empty', t('graph.collecting'));
  plot.append(s, maxLabel, tip, empty);
  const axisEl = axis ? h('div.chart-axis') : null;
  box.append(plot);
  if (axisEl) box.append(axisEl);
  let pts = [], top = 1, idx = -1;
  const x = (tm) => ((tm - pts[0].t) / Math.max(1, pts[pts.length - 1].t - pts[0].t)) * W;
  const y = (v) => 2 + (1 - Math.min(1, (v || 0) / top)) * (H - 3);
  const show = (i) => {
    if (!pts.length) return;
    idx = Math.max(0, Math.min(pts.length - 1, i));
    const p = pts[idx];
    const cx = x(p.t);
    cursor.setAttribute('x1', cx); cursor.setAttribute('x2', cx);
    cursor.classList.add('on');
    tip.hidden = false;
    tip.textContent = `${new Date(p.t).toLocaleTimeString(currentLang(), { hour: '2-digit', minute: '2-digit', hourCycle: 'h23' })}  ${series.map((se) => `${se.label} ${fmt(p[se.key])}`).join('  ')}`;
    const w = plot.clientWidth;
    tip.style.left = `${Math.max(0, Math.min(w - tip.offsetWidth, (cx / W) * w - tip.offsetWidth / 2))}px`;
  };
  const hide = () => { tip.hidden = true; cursor.classList.remove('on'); idx = -1; };
  plot.addEventListener('pointermove', (ev) => {
    if (pts.length < 2) return;
    const r = plot.getBoundingClientRect();
    show(Math.round(Math.min(1, Math.max(0, (ev.clientX - r.left) / r.width)) * (pts.length - 1)));
  });
  plot.addEventListener('pointerleave', hide);
  plot.addEventListener('blur', hide);
  plot.addEventListener('keydown', (ev) => {
    if (pts.length < 2) return;
    if (ev.key === 'ArrowLeft' || ev.key === 'ArrowRight') {
      ev.preventDefault();
      show((idx < 0 ? pts.length - 1 : idx) + (ev.key === 'ArrowLeft' ? -1 : 1));
    } else if (ev.key === 'Home' || ev.key === 'End') { ev.preventDefault(); show(ev.key === 'Home' ? 0 : pts.length - 1); } else if (ev.key === 'Escape') hide();
  });
  box.update = ({ points: np = [], max: nm } = {}) => {
    pts = np.filter((p) => Number.isFinite(p.t));
    const has = pts.length >= 2;
    empty.hidden = has;
    s.style.visibility = has ? '' : 'hidden';
    maxLabel.hidden = !has;
    if (!has) { plot.setAttribute('aria-label', `${title}: ${t('graph.collecting')}`); if (axisEl) axisEl.replaceChildren(); return; }
    const peak = Math.max(...series.flatMap((se) => pts.map((p) => p[se.key] || 0)));
    top = nm || Math.max(1e-9, peak) * 1.15;
    series.forEach((se, i) => {
      const d = pts.map((p, j) => `${j ? 'L' : 'M'}${x(p.t).toFixed(1)} ${y(p[se.key]).toFixed(1)}`).join(' ');
      lines[i].setAttribute('d', d);
      if (i === 0) area.setAttribute('d', `${d} L${W} ${H} L0 ${H} Z`);
    });
    maxLabel.textContent = fmt(top);
    const mins = Math.max(1, Math.round((pts[pts.length - 1].t - pts[0].t) / 60000));
    const last = pts[pts.length - 1];
    const first = series[0];
    plot.setAttribute('aria-label', t('graph.summary', { name: title || first.label, now: fmt(last[first.key]), peak: fmt(Math.max(...pts.map((p) => p[first.key] || 0))), n: mins }));
    if (axisEl) axisEl.replaceChildren(h('span', t('graph.ago', { n: mins })), h('span', t('graph.ago', { n: Math.round(mins / 2) })), h('span', t('graph.now')));
    if (idx >= 0) show(Math.min(idx, pts.length - 1));
  };
  box.update({ points, max });
  return box;
}
