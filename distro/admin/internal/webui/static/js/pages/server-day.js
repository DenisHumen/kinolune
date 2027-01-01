// SPDX-License-Identifier: MPL-2.0
// The load of a day, by applications and the system (DIST-074): what the server was busy with, and who loads it now.

import { dayChart } from '../day-chart.js';
import { currentLang } from '../i18n.js';
import { find, hrefOf, levelOf, nameOf } from '../objects.js';
import { store } from '../store.js';
import { bar, blank, bytes, date, fold, h, icon, keepFocus, linkButton, live, num, obj, panel, percent, t, time, tn } from '../ui.js';
import { memory, waves } from './server-load.js';

// --- whose load it is -----------------------------------------------------------------------------

const OWN = {
  media: () => ({ name: t('load.media'), sign: 'library', href: '#/library', ref: 'library/all' }),
  files: () => ({ name: t('load.files'), sign: 'folder', href: '#/shares', ref: 'group/shares' }),
  system: () => ({ name: t('srv.system_itself'), sign: 'system', href: '#/services', ref: 'system/all' }),
};
/** A group of the API → its name, sign, mark and page. An application that is gone keeps its id. */
function about(id) {
  const own = OWN[id]?.();
  const ref = own?.ref || `container/${id.replace(/^app:/, '')}`;
  const app = own ? null : find(ref);
  return { name: own?.name || (app ? nameOf(ref) : ref.slice(10)), sign: own?.sign || 'container', level: own || app ? levelOf(ref) : 'off', href: own?.href || (app ? hrefOf(ref) : '') };
}

const add = (a, b) => (b === null || b === undefined ? a : (a ?? 0) + b);
/** All groups together at every moment; null when nobody was counted. */
const together = (groups, key) => (groups[0]?.[key] || []).map((_, i) => groups.reduce((n, g) => add(n, g[key][i]), null));
const peakOf = (list) => list.reduce((b, v, i) => (v !== null && (b < 0 || v > list[b]) ? i : b), -1);
/** Who took the most of it at that moment. */
const first = (groups, key, i) => groups.reduce((b, g) => ((g[key][i] ?? -1) > (b ? b[key][i] ?? -1 : 0) ? g : b), null);

/** "yesterday at 02:40" or "at 20:15" */
function moment(ms) {
  const today = new Date().toDateString() === new Date(ms).toDateString();
  return today ? t('load.at', { time: time(ms) }) : t('load.yesterday', { time: time(ms) });
}
const size = (v) => bytes(v || 0, { zero: true });
const degrees = (v) => `${num(v)} °C`;
/** The processor has a scale that fits: 10, 25, 50 or 100 %. */
const scaleOf = (v) => [0.1, 0.25, 0.5, 1].find((x) => v <= x) || 1;

const ready = (d) => (d?.times || []).length > 1 && (d.groups || []).length > 0;

/** One moment in words: the whole, the chosen one, and who took the most. */
function told(d, kind, totals, chosen, i) {
  const fmt = kind.fmt;
  const line = (cls, name, v) => h('li', cls ? h(`i.${cls}`) : null, h('b', v === null || v === undefined ? '—' : fmt(v)), h('span', name));
  const top = kind.key && !chosen ? first(d.groups, kind.key, i) : null;
  return h('div', h('time', date(d.times[i] * 1000) === date(Date.now()) ? time(d.times[i] * 1000) : `${date(d.times[i] * 1000)}, ${time(d.times[i] * 1000)}`),
    h('ul', line(chosen ? 'rest' : '', kind.whole, totals[i]), chosen ? line('main', about(chosen.id).name, chosen[kind.key][i]) : null, top ? line('', about(top.id).name, top[kind.key][i]) : null));
}

const KINDS = {
  cpu: { id: 'cpu', key: 'cpus', title: () => t('node.g_cpu'), fmt: (v) => percent(v, v < 0.095 ? 1 : 0), axis: (v) => percent(v), get whole() { return t('load.all'); } },
  memory: { id: 'memory', key: 'memories', title: () => t('node.g_mem'), fmt: size, axis: size, get whole() { return t('load.all'); } },
  heat: { id: 'heat', key: '', title: () => t('load.heat'), fmt: degrees, axis: degrees, get whole() { return t('load.heat'); } },
};

/** One quantity with its words above: what it is now, when it was the most. */
function one(kind, { height, testid }) {
  const now = h('p.big');
  const note = h('p.mut');
  const legend = h('ul.day-key');
  const chart = dayChart({ title: kind.title(), height, testid, fmt: kind.axis, tell: (i) => told(state.d, kind, state.totals, state.chosen, i) });
  const state = { d: null, totals: [], chosen: null };
  return {
    el: h('section.day-one', h('h3', kind.title()), now, note, chart, legend),
    update(d, chosen) {
      const totals = kind.key ? together(d.groups, kind.key) : (d.temperatures || []).map((v) => v ?? null);
      Object.assign(state, { d, totals, chosen });
      const list = chosen && kind.key ? chosen[kind.key] : totals;
      const at = peakOf(list);
      const times = d.times.map((s) => s * 1000);
      const last = list.at(-1);
      const m = memory();
      const top = at < 0 ? null : kind.key && !chosen ? first(d.groups, kind.key, at) : null;
      const words = { cpu: [last ?? null, t('graph.now')], memory: [last ?? null, m && !chosen ? t('srv.of', { total: size(m.total) }) : t('graph.now')], heat: [d.temperature ?? last ?? null, t('graph.now')] }[kind.id];
      now.replaceChildren(h('b', words[0] === null ? '—' : kind.fmt(words[0])), ` ${words[1]}`);
      const text = at < 0 ? '' : t('load.most', { v: kind.fmt(list[at]), when: moment(times[at]) });
      const most = top && kind.id === 'cpu' ? t('load.most_who', { text, name: about(top.id).name }) : text;
      note.textContent = most;
      let [low, high] = [0, 1];
      if (kind.id === 'cpu') high = scaleOf(totals[peakOf(totals)] ?? 0);
      if (kind.id === 'memory') high = Math.max(m?.total || 0, totals[peakOf(totals)] || 1);
      if (kind.id === 'heat') { const all = totals.filter((v) => v !== null); low = Math.floor(Math.min(...all) / 10) * 10; high = Math.max(low + 20, Math.ceil(Math.max(...all) / 10) * 10); }
      const both = chosen && kind.key;
      chart.update({ times, step: d.step * 1000, top: high, low, label: most, lines: both ? [{ values: totals }, { values: list, main: true }] : [{ values: totals, main: true }] });
      legend.hidden = !both;
      legend.replaceChildren(...(both ? [h('li', h('i.main'), about(chosen.id).name), h('li', h('i.rest'), t('load.all'))] : []));
    },
  };
}

const wait = () => blank({ title: t('load.wait'), text: t('load.wait_text') });
/** Charts that are not built again at every answer. */
function charts(ctx, kinds, { height, chosen = () => null, cls }) {
  let parts = null;
  const grid = h(`div.${cls}`);
  const draw = (d) => {
    parts ??= kinds.map((k) => one(KINDS[k], { height, testid: `day-${k}` }));
    const shown = parts.filter((p, i) => kinds[i] !== 'heat' || (d.temperatures || []).some((v) => v));
    if (grid.children.length !== shown.length) grid.replaceChildren(...shown.map((p) => p.el));
    const g = d.groups.find((x) => x.id === chosen()) || null;
    for (const p of shown) p.update(d, g);
    return grid;
  };
  return draw;
}

/** The place of the charts: they stay where they are, so the cross stays under the pointer; before them, ghosts or why not. */
function dayPlace(ctx, draw) {
  const place = h('div', { hidden: true });
  ctx.watch(['load', 'system'], (s) => {
    const d = s.data('load');
    place.hidden = !ready(d);
    if (!ready(d)) return;
    const grid = draw(d);
    if (grid.parentNode !== place) place.replaceChildren(grid);
  });
  return [live(ctx, 'load', (d) => (ready(d) ? null : wait()), { title: t('load.unread'), rows: 4 }), place];
}

// --- on the first tab of the server ---------------------------------------------------------------------

/** Two charts of the day and the way to the whole of it. */
export function dayShort(ctx) {
  const draw = charts(ctx, ['cpu', 'memory'], { height: 96, cls: 'cols' });
  return panel({ title: t('load.day'), testid: 'load', tools: linkButton({ label: t('load.more'), href: '#/node/load', small: true, testid: 'load-more' }) },
    dayPlace(ctx, draw));
}

const SHOWN = 6;
/** Who takes the memory and the processor now: [{ id, name, sign, level, href, memory, cpu, day }], the hungriest first. */
function takers(d, max = Infinity) {
  const all = d.groups.filter((g) => g.memory !== null || g.cpu !== null).map((g) => ({ id: g.id, ...about(g.id), memory: g.memory || 0, cpu: g.cpu, day: g.cpu_day }));
  const apps = all.filter((x) => x.id.startsWith('app:'));
  const extra = all.length > max ? apps.slice(-(all.length - max + 1)) : [];
  if (extra.length < 2) return all;
  return [...all.filter((x) => !extra.includes(x)), { id: '', name: tn('srv.more_apps', extra.length), sign: 'container', level: 'ok', href: '#/apps', memory: extra.reduce((n, x) => n + x.memory, 0), cpu: extra.reduce((n, x) => n + (x.cpu || 0), 0) }].sort((a, b) => b.memory - a.memory);
}
const share = (v) => (v === null || v === undefined ? '' : percent(v, v > 0 && v < 0.0095 ? 1 : 0));

/** The list of the first tab: every line leads to its page. Hidden until it is known. */
export function eaters(ctx) {
  const list = h('ul.s-eat.y-eat');
  const box = panel({ title: t('srv.eaters'), testid: 'eaters' }, list);
  box.hidden = true;
  ctx.watch(['load', 'apps'], (s) => {
    const d = s.data('load');
    box.hidden = !ready(d);
    if (box.hidden) return;
    const rows = takers(d, SHOWN);
    const most = Math.max(...rows.map((x) => x.memory), 1);
    keepFocus(list, () => list.replaceChildren(...rows.map((x) => h('li', h(x.href ? 'a' : 'div', { href: x.href || null, 'data-testid': `eater-${x.id || 'more'}` }, obj(x.sign, x.level, 'x24'), h('b', x.name), bar(x.memory / most), h('span', size(x.memory)), h('small', t('load.of_cpu', { v: share(x.cpu) || '—' })))))));
  });
  return box;
}

// --- the tab ----------------------------------------------------------------------------------------------

/** Who it was: a line is a button that shows its part in the charts. */
function who(d, chosen, pick) {
  const rows = takers(d);
  const most = Math.max(...rows.map((x) => x.memory), 1);
  return [
    h('p.y-heads', { 'aria-hidden': 'true' }, h('span', ''), h('span', t('node.g_mem')), h('span', t('load.cpu_now')), h('span', t('load.cpu_day'))),
    h('ul.y-who', rows.map((x) => h('li', h('button', {
      type: 'button', 'aria-pressed': String(chosen === x.id), 'data-testid': `who-${x.id}`, onclick: () => pick(chosen === x.id ? '' : x.id),
      'aria-label': t('load.row', { name: x.name, memory: size(x.memory), now: share(x.cpu) || '—', day: share(x.day) || '—' }),
    }, obj(x.sign, x.level, 'x24'), h('b', x.name), bar(x.memory / most), h('span', size(x.memory)), h('span', share(x.cpu) || '—'), h('span', share(x.day) || '—')),
    x.href ? h('a.ico', { href: x.href, 'aria-label': t('task.open', { name: x.name }) }, icon('chevron-right')) : h('i')))),
  ];
}

/** The same in numbers, an hour a line. */
function numbers(d) {
  const cpu = together(d.groups, 'cpus');
  const mem = together(d.groups, 'memories');
  const by = new Map();
  d.times.forEach((s, i) => { const key = new Date(s * 1000).setMinutes(0, 0, 0); if (!by.has(key)) by.set(key, []); by.get(key).push(i); });
  const mean = (list, at) => { const v = at.map((i) => list[i]).filter((x) => x !== null && x !== undefined); return v.length ? v.reduce((a, b) => a + b, 0) / v.length : null; };
  const heat = (d.temperatures || []).some((v) => v);
  const cell = (v, fmt) => h('td', v === null ? '—' : fmt(v));
  const stamp = new Intl.DateTimeFormat(currentLang(), { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit', hourCycle: 'h23' });
  return h('div.y-table', { tabIndex: 0, role: 'region', 'aria-label': t('load.numbers') }, h('table', h('thead', h('tr', [t('load.hour'), t('node.g_cpu'), t('node.g_mem'), heat ? t('load.heat') : null].filter(Boolean).map((x) => h('th', { scope: 'col' }, x)))),
    h('tbody', [...by].reverse().map(([ms, at]) => h('tr', h('th', { scope: 'row' }, stamp.format(ms)), cell(mean(cpu, at), KINDS.cpu.fmt), cell(mean(mem, at), size), heat ? cell(mean(d.temperatures, at), degrees) : null)))));
}

/** The tab Load of the server: load(body, ctx). */
export function load(body, ctx) {
  let chosen = '';
  const draw = charts(ctx, ['cpu', 'memory', 'heat'], { height: 150, chosen: () => chosen, cls: 'y-days' });
  const list = h('div');
  const table = h('div');
  let seen = '';
  const people = panel({ title: t('load.who'), testid: 'load-who' }, h('p.mut', t('load.who_text')), list);
  const pick = (id) => { chosen = id; store.touch(['load']); };
  ctx.watch(['load', 'apps', 'system'], (s) => {
    const d = s.data('load');
    people.hidden = table.hidden = !ready(d);
    if (!ready(d)) return;
    if (!d.groups.some((g) => g.id === chosen)) chosen = '';
    keepFocus(list, () => list.replaceChildren(...who(d, chosen, pick)));
    const key = `${d.times.at(-1)}`;
    if (key === seen) return;
    seen = key;
    const open = table.querySelector('details')?.open;
    const more = fold(t('load.numbers'), h('p.mut', t('load.mean')), numbers(d));
    more.open = Boolean(open);
    table.replaceChildren(more);
  });
  body.append(panel({ title: t('load.day'), testid: 'load-day' }, dayPlace(ctx, draw), table), people, waves(ctx, ['cpu', 'ram', 'net', 'disk']));
}
