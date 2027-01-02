// SPDX-License-Identifier: MPL-2.0
// Storages and disks: the list of storages, the disks that are free and what they could do, the
// storages found on the disks, and the list of all disks.

import { moreButton } from '../actions.js';
import { bay } from '../case.js';
import { hrefOf } from '../objects.js';
import { levels, store } from '../store.js';
import {
  archiveWord, art, blank, button, bytes, driveName, failed, h, icon, keepFocus, listPage, live, nameCell, num, panel, say, t, table, tabBar, tailOf, tn,
} from '../ui.js';
import { archiveFoundRow, archiveSwap, foundArchives } from './archives.js';
import { baysWindow } from './disk-actions.js';
import { addItem, foundPools, needsDisk, notNow, poolFoundRow, swapItem, wornMembers } from './pool-actions.js';
import { createButton, createPool } from './storage-create.js';
import { blocksTable, driveHref, homeOf, kindWord, stateSay, } from './storage-disk.js';
import { disksOf, archives, drives, everyStorage, free, goalOf, guardText, isArray, keeps, onDisk, planner, pools, titleOf } from './storage-parts.js';
import { keptContents } from './storage-contents.js';
import { plainRoom, poolSay, room } from './storage-pool.js';

export { drive } from './storage-disk.js';
export { pool } from './storage-pool.js';

const tabs = (ctx, active) => tabBar({
  ctx, base: '#/storage', active, label: t('tree.pools'),
  tabs: [{ id: 'summary', label: t('tree.pools'), count: everyStorage().length || null }, { id: 'drives', label: t('pool.disks'), count: drives().length || null }],
});

// --- the list of storages ----------------------------------------------------------------------

const sickest = () => pools().find(needsDisk) || pools().find((p) => wornMembers(p).some((m) => m.devid) && !isArray(p) && !notNow(p));
const swapOf = (p) => swapItem(p, needsDisk(p) ? 0 : wornMembers(p).find((m) => m.devid)?.devid);
const swapButton = (p, o) => { const x = swapOf(p); return button({ label: x.label, held: x.why, onClick: x.run, ...o }); };

function lead() {
  const all = everyStorage();
  const sum = (k) => all.reduce((n, x) => n + (Number(x[k]) || 0), 0);
  if (!all.length) return '';
  const sick = all.map((x) => (x.disks ? [levels.archive(x), archiveWord(x)] : poolSay(x))).filter(([lv]) => lv === 'bad' || lv === 'warn').length;
  return [sum('size') ? t('pools.total', { size: bytes(sum('size')), free: bytes(sum('free'), { zero: true }) }) : '', sick ? t('pools.look_at') : t('pools.all_fine')].filter(Boolean).join('. ');
}

/** One storage: its disks, its state, its room. */
function card(x, kind) {
  const ref = `${kind}/${x.name}`;
  const [level, word] = kind === 'pool' ? poolSay(x) : [levels.archive(x), archiveWord(x)];
  const needs = kind === 'pool' && (needsDisk(x) || (level !== 'ok' && sickest() === x));
  return h('article.st-pool', { 'data-obj': ref, 'data-testid': `storage-${x.name}` }, disksOf(ref, 4),
    h('div.st-what',
      h('div.st-top', h('h2', h('a', { href: hrefOf(ref), 'data-testid': `open-${x.name}` }, titleOf(x))), say(level, word), h('div.st-acts', needs ? swapButton(x, { small: true }) : kind === 'archive' ? archiveSwap(x, { small: true }) : null, moreButton(ref))),
      h('p.mut', kind === 'pool' ? guardText(keeps(x)) : t('pools.archive_line')),
      x.size && x.mounted !== false ? [h('p.st-room', h('b', t('pools.of', { used: bytes(x.size - x.free, { zero: true }), size: bytes(x.size) })), h('span', `${t('state.free')} ${bytes(x.free, { zero: true })}`)),
        kind === 'pool' ? room(x, keptContents(x.name)) : plainRoom(x)] : null));
}

const line = (ic, title, note, run, testid) => h('li', h('button.st-line', { type: 'button', 'data-testid': testid, 'aria-haspopup': 'dialog', onclick: run }, icon(ic), h('span', h('b', title), note ? h('small', note) : null), icon('chevron-right')));
/** Free disks and what they could do; the room is counted by the server, a line without an answer stays quiet. */
function spare(ctx, guess) {
  const list = free();
  if (!list.length) return null;
  const lines = [];
  const need = sickest();
  if (need) lines.push(line('swap', needsDisk(need) ? t('pools.put_instead', { name: titleOf(need) }) : t('pool.replace'), `${titleOf(need)}: ${poolSay(need)[1]}`, swapOf(need).run, 'spare-swap'));
  for (const p of pools().filter((x) => !notNow(x)).slice(0, 2)) {
    const g = guess[p.name];
    lines.push(line('add', t('pools.add_to', { name: titleOf(p) }), g ? t('pools.would_be', { now: bytes(g.now), then: bytes(g.then) }) : t('pools.hint_add'), addItem(p).run, `spare-add-${p.name}`));
  }
  lines.push(line('hard-drive', t('pool.create'), guess['+'] ? `${t('pools.room', { size: bytes(guess['+'].then) })}. ${guardText(guess['+'].guard)}` : t('create.storage_hint'), () => createPool(ctx), 'spare-create'));
  return h('section.panel', { 'data-testid': 'free-disks-panel' }, h('h2', tn('pools.free_n', list.length)),
    h('div.st-spare', h('div.st-loose', { 'data-testid': 'free-disks' }, list.map((c) => h('div', drives().some((d) => d.id === c.id) ? bay(`disk/${c.id}`, { small: list.length > 8 }) : null, h('small', bytes(c.size)), c.has_data || c.copies ? h('small', onDisk(c)) : null))),
      h('ul.st-lines', lines)));
}

/** What the free disks could give: asked once for each set of them. */
function guesser(draw) {
  let sig = '';
  const got = {};
  return () => {
    const ids = free().filter((c) => !c.has_data && !c.copies).map((c) => c.id);
    const now = JSON.stringify([ids, pools().map((p) => [p.name, p.size, p.layout, notNow(p)])]);
    if (now === sig) return got;
    sig = now;
    for (const k of Object.keys(got)) delete got[k];
    if (!ids.length) return got;
    for (const p of pools().filter((x) => !notNow(x)).slice(0, 2)) {
      planner(`/api/v1/storage/pools/${encodeURIComponent(p.name)}/plan`, (x) => { if (x && !x.refuse && sig === now) { got[p.name] = { now: x.now.capacity, then: x.then.capacity }; draw(); } }).ask({ goal: goalOf(p), disks: ids, remove: [] }, 0);
    }
    const goal = ids.length > 1 ? 'mirror' : 'max_space';
    planner('/api/v1/storage/plan', (x) => { if (x && sig === now) { got['+'] = { then: x.capacity, guard: x.tolerates }; draw(); } }).ask({ goal, disks: ids }, 0);
    return got;
  };
}

/** Storages on the disks that are not connected. Looked for once, and again when the disks change. */
function found(ctx, draw) {
  let sig = '';
  let rows = null;
  return () => {
    const now = JSON.stringify([everyStorage().map((p) => p.name), drives().map((d) => d.id)]);
    if (now !== sig && store.data('storage')) {
      sig = now;
      Promise.all([foundPools(), foundArchives()]).then(([p, a]) => { if (ctx.alive() && sig === now) { rows = { p, a }; draw(); } }, () => {});
    }
    if (!rows || rows.p.length + rows.a.length === 0) return null;
    return panel({ title: t('pools.found'), testid: 'found-panel' }, h('p.mut', t('pools.found_text')), h('ul.st-found', rows.p.map((f) => poolFoundRow(ctx, f)), rows.a.map((f) => archiveFoundRow(ctx, f))));
  };
}

export function group(main, ctx) {
  const go = h('div.row', { 'data-testid': 'storage-main' });
  const body = listPage(main, { ctx, title: t('tree.pools'), action: go, testid: 'storage' });
  const redraw = () => { if (ctx.alive()) store.touch(['storage']); };
  const guess = guesser(redraw);
  const findings = found(ctx, redraw);
  const bar = h('div');
  const buttons = () => {
    const sick = sickest();
    const list = store.data('storage') ? [sick ? swapButton(sick, { kind: 'primary', testid: `pool-replace-${sick.name}` }) : null, everyStorage().length || free().length ? createButton(ctx, { primary: !sick }) : null] : [];
    keepFocus(go, () => go.replaceChildren(...list.filter(Boolean)));
  };
  body.append(bar, live(ctx, ['storage', 'disks', 'notices'], () => {
    body.setLead(lead());
    keepFocus(bar, () => bar.replaceChildren(tabs(ctx, 'summary')));
    buttons();
    const all = [...pools().map((p) => card(p, 'pool')), ...archives().map((a) => card(a, 'archive'))];
    return [all.length ? h('section.st-pools', { 'data-testid': 'pools' }, all)
      : blank({ art: niceEmpty(), title: t('pools.none'), text: free().length ? t('pools.none_text') : t('pools.none_disks'), action: free().length ? null : createButton(ctx, { primary: false, testid: 'pool-add-empty' }) }),
    findings(), spare(ctx, guess())];
  }, { title: t('pools.unread'), text: t('pools.unread_text'), off: noStorage, cls: 'st-body' }));
}
/** This server does not tell about its disks: say so, an empty page looks broken. */
const noStorage = () => failed({ title: t('pools.unread'), text: t('pools.unread_text') });
const niceEmpty = () => h('span.st-two', art.slot(), art.slot());

// --- the list of disks -------------------------------------------------------------------------

const placeOf = (d) => { const at = homeOf(d); return at ? titleOf(at.p || at.a) : d.system ? t('case.system') : t('pools.not_in_storage'); };
const temp = (d) => (d.health?.temperature_c > 0 ? t('disk.temp_c', { n: num(Math.round(d.health.temperature_c)) }) : '—');
const sick = (d) => ['warn', 'bad'].includes(levels.drive(d));

function drivesPage(main, ctx) {
  const go = h('div.row');
  const body = listPage(main, { ctx, title: t('tree.pools'), action: go, testid: 'storage' });
  const bar = h('div');
  const tbl = table({
    testid: 'drives', label: t('disk.drives'), rows: [], key: (d) => d.id, obj: (d) => `disk/${d.id}`, href: (d) => driveHref(d.id), empty: t('disk.none'),
    filters: [{ id: 'all', label: t('pools.filter_all') }, { id: 'free', label: t('pools.filter_free'), test: (d) => free().some((c) => c.id === d.id) }, { id: 'sick', label: t('pools.filter_sick'), test: sick }],
    columns: [
      { key: 'name', label: t('disk.model'), primary: true, sortable: true, value: driveName, render: (d) => nameCell({ name: driveName(d), note: [d.bay ? t('disk.bay_n', { n: d.bay }) : '', kindWord(d), tailOf(d) && `…${tailOf(d)}`].filter(Boolean).join(', '), sign: 'disk', level: levels.drive(d) === 'unknown' ? 'ok' : levels.drive(d), href: driveHref(d.id) }) },
      { key: 'state', label: t('disk.state'), status: true, render: stateSay },
      { key: 'place', label: t('pools.place'), sortable: true, value: placeOf, render: placeOf },
      { key: 'temp', label: t('disk.temp'), num: true, opt: true, render: temp },
      { key: 'size', label: t('disk.size'), num: true, sortable: true, value: (d) => Number(d.size) || 0, render: (d) => bytes(d.size) },
    ],
  });
  const other = blocksTable({ testid: 'other-devices', label: t('pools.others') });
  body.append(bar, live(ctx, ['disks', 'storage'], (d) => {
    body.setLead(lead());
    keepFocus(bar, () => bar.replaceChildren(tabs(ctx, 'drives')));
    keepFocus(go, () => go.replaceChildren(...[drives().some((x) => x.has_bay) ? button({ label: t('disk.bays'), testid: 'bays-open', onClick: () => baysWindow() }) : null, createButton(ctx)].filter(Boolean)));
    tbl.update(d.drives || []);
    other.update(d.other || []);
    return [h('section.panel', { 'data-testid': 'drives-panel' }, tbl), (d.other || []).length ? panel({ title: t('pools.others'), testid: 'other-panel' }, h('p.mut', t('pools.others_text')), other) : null];
  }, { title: t('pools.disks_unread'), text: t('pools.unread_text'), off: noStorage, cls: 'st-body' }));
}
export { drivesPage as drives };
