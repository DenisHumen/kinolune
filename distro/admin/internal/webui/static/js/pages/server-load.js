// SPDX-License-Identifier: MPL-2.0
// How hard the server works: the processor and the memory of the last hour (network and disks on
// the page of the server), and who takes the memory.

import { hrefOf, levelOf, nameOf } from '../objects.js';
import { store } from '../store.js';
import { bar, bytes, chart, errText, h, keepFocus, obj, panel, percent, rate, t, time, tn } from '../ui.js';

const pointsOf = () => (store.data('history')?.points || []).filter((p) => Number.isFinite(p.t));
const size = (v) => bytes(v || 0, { zero: true });
const peakOf = (pts, key) => pts.reduce((a, p) => ((p[key] || 0) > (a[key] || 0) ? p : a), pts[0]);

/** Memory in use and the whole, from the same answer everywhere. */
export function memory() {
  const s = store.data('system');
  return s?.memory_total ? { total: s.memory_total, used: s.memory_total - (s.memory_available || 0) } : null;
}
/** The processor now, 0..1: the last point of the chart, or the load by cores until there is one. */
export function processor() {
  const last = pointsOf().at(-1);
  const s = store.data('system');
  return last ? last.cpu : s?.cpus ? Math.min(1, (s.load?.[0] || 0) / s.cpus) : 0;
}

const WAVES = {
  cpu: {
    title: () => t('node.g_cpu'), series: () => [{ key: 'cpu', label: t('graph.cpu') }], fmt: (v) => percent(v || 0), max: () => 1,
    now: () => [percent(processor()), ` ${t('graph.now')}`], note: (pts) => { const p = peakOf(pts, 'cpu'); return t('srv.peak', { v: percent(p.cpu), time: time(p.t) }); },
  },
  ram: {
    title: () => t('node.g_mem'), series: () => [{ key: 'mem_used', label: t('graph.used') }], fmt: size, max: () => memory()?.total,
    now: () => { const m = memory(); return m ? [size(m.used), ` ${t('srv.of', { total: size(m.total) })}`] : ['—', '']; },
    note: () => { const m = memory(); return m ? t('srv.mem_free', { v: size(m.total - m.used) }) : ''; },
  },
  net: {
    title: () => t('node.g_net'), series: () => [{ key: 'net_tx', label: t('graph.out') }, { key: 'net_rx', label: t('graph.in') }], fmt: (v) => rate(v || 0),
    now: (p) => [rate(p.net_tx || 0), ` ${t('srv.net_out')}`], note: (pts) => t('srv.net_in', { v: rate(pts.at(-1).net_rx || 0) }),
  },
  disk: {
    title: () => t('node.g_disk'), series: () => [{ key: 'disk_read', label: t('graph.read') }, { key: 'disk_write', label: t('graph.write') }], fmt: (v) => rate(v || 0),
    now: (p) => [rate(p.disk_read || 0), ` ${t('srv.disk_read')}`], note: (pts) => t('srv.disk_write', { v: rate(pts.at(-1).disk_write || 0) }),
  },
};

/** waves(ctx, ['cpu', 'ram']) → the charts of the last hour, two in a row. */
export function waves(ctx, kinds) {
  const list = kinds.map((k) => {
    const w = WAVES[k];
    const b = h('b');
    const rest = h('span');
    const note = h('p.caption');
    const plot = chart({ series: w.series(), fmt: w.fmt, max: w.max?.(), title: w.title(), testid: `graph-${k}`, axis: true });
    return { w, b, rest, note, plot, el: h('section', h('h3', w.title()), h('p.big', b, rest), plot, note) };
  });
  const grid = h('div.cols.s-waves', list.map((x) => x.el));
  const lost = h('p.caption', { role: 'status', hidden: true });
  const box = panel({ title: t('node.load_hour'), testid: 'load' }, lost, grid);
  const title = box.querySelector('h2');
  ctx.watch(['history', 'system'], (s) => {
    const pts = pointsOf();
    const st = s.get('history');
    lost.hidden = !st.error || s.health.offline;
    lost.textContent = st.error ? `${t('srv.load_unread')} ${errText(st.error)}` : '';
    for (const { w, b, rest, note, plot } of list) {
      const [now, words] = w.now(pts.at(-1) || {});
      b.textContent = now;
      rest.textContent = words;
      note.textContent = pts.length > 1 ? w.note(pts) : '';
      plot.update({ points: pts, max: w.max?.() });
    }
    const mins = pts.length > 1 ? Math.max(1, Math.round((pts.at(-1).t - pts[0].t) / 60000)) : 0;
    title.textContent = !mins || mins >= 55 ? t('node.load_hour') : tn('node.load_min', mins);
  });
  return box;
}

const SHOWN = 6;
/** Who takes the memory: running applications and the system itself, the hungriest first. Hidden until both are known. */
export function eaters(ctx) {
  const list = h('ul.s-eat');
  const box = panel({ title: t('srv.eaters'), testid: 'eaters' }, list);
  box.hidden = true;
  ctx.watch(['apps', 'system'], (s) => {
    const m = memory();
    const apps = (s.data('apps')?.apps || []).map((a) => ({ ref: `container/${a.id}`, v: a.status?.memory || 0 })).filter((x) => x.v).sort((a, b) => b.v - a.v);
    box.hidden = !m || !apps.length;
    if (box.hidden) return;
    const own = Math.max(0, m.used - apps.reduce((n, x) => n + x.v, 0));
    const rest = apps.slice(SHOWN);
    const rows = [
      ...apps.slice(0, SHOWN).map((x) => [hrefOf(x.ref), 'container', levelOf(x.ref), nameOf(x.ref), x.v]),
      rest.length ? ['#/apps', 'container', 'ok', tn('srv.more_apps', rest.length), rest.reduce((n, x) => n + x.v, 0)] : null,
      own ? ['#/services', 'system', 'ok', t('srv.system_itself'), own] : null,
    ].filter(Boolean).sort((a, b) => b[4] - a[4]);
    keepFocus(list, () => list.replaceChildren(...rows.map(([href, sign, lv, name, v]) => h('li', h('a', { href }, obj(sign, lv, 'x24'), h('b', name), bar(v / rows[0][4]), h('span', bytes(v)))))));
  });
  return box;
}
