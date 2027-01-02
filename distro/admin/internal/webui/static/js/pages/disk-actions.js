// SPDX-License-Identifier: MPL-2.0
// What a person does with one disk (DIST-070): finds it by its lamp, numbers the bays, lets it check
// itself, keeps it as a spare, makes it empty. storage-disk.js puts these into the list of actions.

import { ApiError, post, put } from '../api.js';
import { looseKind } from '../case.js';
import { nameOf } from '../objects.js';
import { store } from '../store.js';
import { bar, button, bytes, confirmDialog, dialog, facts, h, panel, percent, points, select, t, tailOf, toast, when } from '../ui.js';
import { ask, diskArt, diskRows, diskTitle, driveOf, drives, enc, free, freeKey, keeps, onDisk, pools, shortDev, SLOW, titleOf, waitDisk, warnLine, wipeLine } from './storage-parts.js';

const url = (d, tail) => `/api/v1/disks/${enc(shortDev((d.devices || [])[0]))}/${tail}`;
const listed = (d) => free().find((c) => c.id === d.id);

/** Runs a request with the reasons of the server in words. */
async function call(fn) {
  try { return await fn(); } catch (e) {
    if (!(e instanceof ApiError) || e.code === 'wrong_admin_password') throw e;
    const why = { no_check: t('disk.no_check'), busy: t('disk.no_busy'), no_name: t('disk.no_name'), no_port: t('disk.no_port') }[e.message]
      || (e.status === 409 ? t('disk.no_used') : e.status === 404 ? t('disk.no_changed') : '');
    throw why ? Object.assign(new Error(why), { code: e.code }) : e;
  } finally { await store.refresh(['disks', 'storage']); }
}
/** The disk itself and its words: nobody takes one for another. */
const face = (d, note) => h('div.dk-face', diskArt(d), h('div', h('b', diskTitle(d)), h('small', [bytes(d.size), d.serial ? t('pools.number', { n: d.serial }) : ''].filter(Boolean).join(', ')), note ? h('small', note) : null));

/* ---- the lamp ---- */

let lit = { id: '', timer: 0 };
const glow = (id) => { clearTimeout(lit.timer); lit = { id, timer: id ? setTimeout(() => glow(''), 60000) : 0 }; store.touch(['disks']); };
/** One lamp blinks at a time, for a minute. */
async function blink(d) {
  const on = lit.id !== d.id;
  await call(() => put(url(d, 'lamp'), { id: d.id, on }, { task: false }));
  glow(on ? d.id : '');
  toast(on ? t('disk.lamp_said', { disk: nameOf(`disk/${d.id}`) }) : t('disk.lamp_out'), 'ok');
}

/* ---- the numbers of the bays ---- */

/** Which disk stands in which bay: all of them at once, `only` has the focus. */
export async function baysWindow(only) {
  const list = drives().filter((d) => d.has_bay).sort((a, b) => (a.bay || 100) - (b.bay || 100));
  const want = Object.fromEntries(list.map((d) => [d.id, d.bay || 0]));
  const most = Math.min(99, Math.max(12, list.length + 4, ...list.map((d) => d.bay || 0)));
  const twice = h('p.field-err', { role: 'alert', hidden: true });
  const lamps = new Map();
  const row = (d) => {
    const b = button({ label: t('disk.blink'), icon: 'blink', small: true, testid: `bay-blink-${d.id}`, onClick: async () => { await blink(d); light(); } });
    lamps.set(d.id, b);
    return h('li', diskArt(d), h('div', h('b', diskTitle({ ...d, bay: 0 })), h('small', bytes(d.size))), select({
      label: t('disk.bay_of', { disk: diskTitle({ ...d, bay: 0 }) }), value: want[d.id], testid: `bay-${d.id}`, onChange: (v) => { want[d.id] = Number(v); check(); },
      options: [{ value: 0, label: t('disk.bay_none') }, ...Array.from({ length: most }, (_, i) => ({ value: i + 1, label: t('disk.bay_n', { n: i + 1 }) }))],
    }), b);
  };
  function light() {
    for (const [id, b] of lamps) {
      const on = lit.id === id;
      const word = on ? t('disk.blink_off') : t('disk.blink');
      b.querySelector('.label').textContent = word;
      b.setAttribute('aria-label', `${word}: ${diskTitle(drives().find((d) => d.id === id) || { id })}`);
    }
  }
  /** A number that two disks have got, or nothing. */
  function check() {
    const all = Object.values(want).filter(Boolean);
    const n = all.find((x, i) => all.indexOf(x) !== i);
    twice.textContent = n ? t('disk.bay_twice', { n }) : '';
    twice.hidden = !n;
    return !n;
  }
  const rows = h('ul.dk-bays', list.map(row));
  light();
  const off = store.subscribe(['disks'], light, { now: false });
  const asked = dialog({
    title: t('disk.bays_title'), testid: 'bays', wide: true, body: h('div.stack.st-win', h('p', t('disk.bays_text')), rows, h('p.mut', t('disk.bays_hint')), twice),
    buttons: [{ label: t('common.cancel'), value: null }, {
      label: t('disk.bays_save'), kind: 'primary', testid: 'confirm',
      onClick: async () => {
        if (!check()) return false;
        try { await call(() => put('/api/v1/disks/bays', { bays: want })); } catch (e) {
          if (e.status === 401) return false;
          twice.textContent = e.message;
          twice.hidden = false;
          return false;
        }
        toast(t('disk.bays_saved'), 'ok');
        return true;
      },
    }],
  });
  if (only) rows.querySelector(`[data-testid="bay-${CSS.escape(only.id)}"]`)?.focus();
  await asked;
  off();
}

/* ---- its own check ---- */

const runs = (x) => x?.state === 'running';
export const checking = (d) => runs(d.check);
export const erasing = (d) => runs(d.erase);
const busyWhy = (d) => (erasing(d) ? t('disk.why_erasing') : checking(d) ? t('disk.why_checking') : undefined);

export function checkWindow(d) {
  let full = false;
  const way = (v, name, note) => h('li', h('label', h('input', { type: 'radio', name: 'check', checked: full === v, 'data-testid': `check-${v ? 'full' : 'short'}`, onchange: () => { full = v; } }), h('span', h('b', name), h('small', note))));
  return ask({
    title: t('disk.check'), testid: 'disk-check', ok: t('disk.check_go'), password: false,
    draw: () => [face(d), h('ul.picks', { role: 'radiogroup', 'aria-label': t('disk.check_which') }, way(false, t('disk.check_short'), t('disk.check_short_note')), way(true, t('disk.check_full'), t('disk.check_full_note'))),
      points([['check', t('disk.check_open')]])],
    run: () => call(() => post(url(d, 'check'), { id: d.id, full })),
  });
}
const stopTask = async (x) => {
  try { await post(`/api/v1/tasks/${enc(x.id)}/stop`, undefined, { task: false }); } catch (e) { if (e.code !== 'conflict') throw e; } // it has ended by itself
  await store.refresh(['disks', 'tasks']);
};
const stopErasing = (d) => confirmDialog({
  title: t('disk.erase_stop_title'), points: [['info', t('disk.erase_stop_text')]], ok: t('disk.stop'), danger: true, testid: 'disk-erase-stop', run: () => stopTask(d.erase),
});

/** What the disk does now, with the way to stop it; or the overwriting that did not come to its end. */
export function workBox(d) {
  const e = d.erase, now = erasing(d) ? e : checking(d) ? d.check : null;
  if (now) {
    const wipe = now === e;
    const p = Number.isFinite(now.progress) ? now.progress : null;
    return panel({
      title: wipe ? t('disk.erasing') : t('disk.checking'), testid: 'disk-work',
      tools: button({ label: t('disk.stop'), small: true, testid: 'disk-work-stop', onClick: () => (wipe ? stopErasing(d) : stopTask(now)) }),
    }, h('div.stack.tight.dk-work', bar(p || 0), h('p', p === null ? t('disk.just_begun') : t('disk.done_n', { p: percent(p) })), h('p.mut', wipe ? t('disk.erasing_note') : t('disk.check_open'))));
  }
  if (!listed(d) || !['failed', 'stopped', 'cut'].includes(e?.state)) return null;
  return h('section.panel', { 'data-testid': 'disk-unwiped' }, h('div.dk-said', warnLine(t('disk.not_wiped')), button({ label: t('disk.wipe_again'), small: true, onClick: () => eraseWindow(d, true) })));
}

/** How the last check of the disk ended. */
export function lastCheck(d) {
  const x = d.check;
  const go = button({ label: t('disk.check'), small: true, testid: 'disk-check-open', held: busyWhy(d), onClick: () => checkWindow(d) });
  const found = x?.state === 'failed' && /found a fault/.test(x.error || '');
  const [word, note] = !x || checking(d) ? [t('disk.check_none'), t('disk.check_none_note')] : {
    ok: [t('disk.check_ok'), ''], stopped: [t('disk.check_stopped'), ''], cut: [t('disk.check_cut'), t('disk.check_cut_note')],
    failed: found ? [t('disk.check_bad'), t('disk.check_bad_note')] : [t('disk.check_failed'), t('disk.check_failed_note')],
  }[x.state];
  if (checking(d)) return null;
  return panel({ title: t('disk.self_check'), testid: 'drive-check' }, facts([[x?.state === 'ok' ? 'shield-check' : 'pulse', word, [x?.end ? when(x.end).replace(/\.$/, '') : '', note].filter(Boolean).join('. '), go]]));
}

/* ---- a spare disk ---- */

/** Disks that are still in a storage; the smallest of them says how big a spare has to be. */
const least = (p) => Math.min(...(p.health?.members || []).filter((m) => m.state !== 'missing').map((m) => Number(driveOf(m.device)?.size) || Infinity));
const guarded = () => pools().filter((p) => keeps(p) > 0 && Number.isFinite(least(p)));
const serves = (size) => guarded().filter((p) => least(p) <= size);
const names = (list) => list.map(titleOf).join(', ');
export const sparesOf = (p) => drives().filter((d) => d.spare && serves(d.size).includes(p));
const couldBe = (p) => free().filter((c) => serves(c.size).includes(p) && !drives().find((d) => d.id === c.id)?.spare);

/** The disk d, or one to choose for the storage p. */
export async function spareWindow({ d, p }) {
  const picked = new Set(d ? [d.id] : []);
  const list = () => (d ? [listed(d)].filter(Boolean) : couldBe(p));
  const one = () => list().find((c) => picked.has(c.id));
  let gone = false;
  const ok = await ask({
    title: t('disk.spare'), testid: 'disk-spare', ok: t('disk.spare_make'), watch: freeKey,
    idle: () => !list().length, chosen: () => Boolean(one()), ready: () => Boolean(one()) && (!one().copies || gone),
    danger: () => Boolean(one()?.has_data || one()?.copies),
    draw: (w) => {
      const all = list();
      if (!all.length) return waitDisk();
      if (!d && all.length === 1) picked.add(all[0].id);
      const c = one();
      const full = c && (c.has_data || c.copies);
      const small = c ? guarded().filter((x) => !serves(c.size).includes(x)) : [];
      return [d ? face(d, onDisk(c)) : h('div.st-group', { role: 'radiogroup', 'aria-label': t('disk.spare_which') }, diskRows({ list: all, picked, testid: 'spare-disk', onChange: () => { gone = false; w.redraw(); } })),
        points([['swap', c ? t('disk.spare_how', { names: names(serves(c.size)) }) : t('disk.spare_how_any')], ['hard-drive', t('disk.spare_empty')]]),
        small.length ? h('p.mut', t('disk.spare_small', { names: names(small) })) : null,
        full ? h('div.st-erase', wipeLine([c]), c.copies ? h('label', h('input', { type: 'checkbox', checked: gone, 'data-testid': 'erase-copies', onchange: (ev) => { gone = ev.target.checked; } }), t('pools.wipe_ok')) : null) : null];
    },
    run: (pw) => {
      const c = one();
      const x = drives().find((y) => y.id === c.id);
      return call(() => put(url(x, 'spare'), { id: c.id, on: true, ...(c.copies ? { erase_copies: true } : {}), admin_password: pw }, { timeout: SLOW }));
    },
  });
  if (ok) toast(t('disk.spare_ready'), 'ok');
}
async function spareOff(d) {
  await call(() => put(url(d, 'spare'), { id: d.id, on: false }));
  toast(t('disk.spare_off_said'), 'ok');
}

/** The line about a spare disk among the cares of a storage. */
export function spareRow(p) {
  if (!keeps(p) || !Number.isFinite(least(p))) return null;
  const have = sparesOf(p)[0];
  if (have) return ['shield', t('disk.spare'), t('disk.spare_has', { disk: diskTitle(have) }), h('a.btn.small', { href: `#/storage/drive/${enc(have.id)}` }, h('span', t('act.open')))];
  const can = couldBe(p).length > 0;
  return ['shield', t('disk.spare'), can ? t('disk.spare_none') : t('disk.spare_none_fit', { size: bytes(least(p)) }), can ? button({ label: t('disk.spare_pick'), small: true, testid: 'pool-spare', onClick: () => spareWindow({ p }) }) : null];
}

/* ---- making it empty ---- */

export async function eraseWindow(d, whole = false) {
  let full = whole;
  let gone = false;
  const c = listed(d) || {};
  const way = (v, name, note) => h('li', h('label', h('input', { type: 'radio', name: 'erase', checked: full === v, 'data-testid': `erase-${v ? 'full' : 'quick'}`, onchange: () => { full = v; } }), h('span', h('b', name), h('small', note))));
  const ok = await ask({
    title: t('disk.erase_title', { disk: nameOf(`disk/${d.id}`) }), testid: 'disk-erase', ok: () => (full ? t('disk.erase_full_go') : t('disk.erase')), danger: true, typed: tailOf(d) || undefined,
    ready: () => !c.copies || gone, waiting: t('disk.erasing'),
    draw: () => [face(d, [c.id ? onDisk(c) : t('case.old'), (c.labels || []).join(', ')].filter(Boolean).join(': ')),
      h('ul.picks', { role: 'radiogroup', 'aria-label': t('disk.erase_how') }, way(false, t('disk.erase_quick'), t('disk.erase_quick_note')), way(true, t('disk.erase_full'), t('disk.erase_full_note'))),
      c.copies ? h('div.st-erase', warnLine(t('pools.wipes_copies', { disks: diskTitle(d) }), true), h('label', h('input', { type: 'checkbox', checked: gone, 'data-testid': 'erase-copies', onchange: (ev) => { gone = ev.target.checked; } }), t('pools.wipe_ok'))) : null,
      warnLine(t('disk.erase_forever'), true), h('p.mut', t('disk.erase_type'))],
    run: (pw) => call(() => post(url(d, full ? 'overwrite' : 'erase'), { id: d.id, ...(c.copies ? { erase_copies: true } : {}), admin_password: pw }, { timeout: SLOW })),
  });
  if (ok) toast(full ? t('disk.erase_begun') : t('disk.erased'), 'ok');
}

/* ---- the lines of the list "What you can do" ---- */

const act = (id, label, icon, run, more) => ({ id, label, icon, run, testid: `disk-act-${id}`, ...more });
/** Find it, number it, check it: for every disk. */
export const lookActions = (d) => [
  act('blink', lit.id === d.id ? t('disk.lamp_stop') : t('disk.lamp'), 'blink', () => blink(d), { hint: t('disk.lamp_hint') }),
  act('check', t('disk.check'), 'pulse', () => checkWindow(d), { hint: t('disk.check_hint'), why: busyWhy(d) }),
  d.has_bay ? act('bays', t('disk.bays'), 'edit', () => baysWindow(d), { hint: d.bay ? t('disk.bay_now', { n: d.bay }) : t('disk.bays_hint_short') }) : null,
];
/** A disk that waits for a broken one; for a free disk. */
export const spareAction = (d) => (d.spare ? act('spare', t('disk.spare_off'), 'shield', () => spareOff(d), { hint: t('disk.spare_off_hint') })
  : act('spare', t('disk.spare_make'), 'shield', () => spareWindow({ d }), { hint: t('disk.spare_hint'), why: busyWhy(d) || (serves(d.size).length ? undefined : guarded().length ? t('disk.spare_no_fit') : t('disk.spare_no_pool')) }));
/** Why a disk cannot be erased, or nothing. One of an old RAID can: the server lets go of it first (BUG-972). */
function keptWhy(d, home) {
  const kind = looseKind(d);
  if (!home && !d.system && (listed(d) || kind === 'old')) return undefined;
  return kind === 'stick' ? t('disk.no_stick') : d.removable && !home ? t('disk.no_removable') : t('disk.no_used');
}
/** home: the disk stands in a storage. */
export const eraseAction = (d, home = false) => act('erase', t('disk.erase'), 'delete', () => eraseWindow(d), { danger: true, hint: t('disk.erase_hint'), why: busyWhy(d) || keptWhy(d, home) });

/** The same for the whole server. */
export const baysItem = () => (drives().some((d) => d.has_bay) ? { id: 'bays', label: t('disk.bays'), hint: t('disk.bays_hint_short'), icon: 'edit', testid: 'server-bays', run: () => baysWindow() } : null);
