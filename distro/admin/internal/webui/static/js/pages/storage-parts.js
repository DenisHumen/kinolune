// SPDX-License-Identifier: MPL-2.0
// What the pages and the windows of storages share: words for protection and disks, the
// choice of disks, a window that asks for the password, requests that run for minutes.

import { ApiError, post } from '../api.js';
import { labelOf, membersOf } from '../case.js';
import { store } from '../store.js';
import {
  art, blank, button, bytes, dialog, diskKind, driveName, driveWord, errText, failed, field, h, icon, keepFocus, linkButton, niche, num, obj, spinner, t, table, tailOf, tn, uid,
} from '../ui.js';

/** Long work with disks: the server allows 6 minutes. */
export const SLOW = 7 * 60 * 1000;
export const NAME_RE = /^[a-z][a-z0-9]{0,15}$/;
export const PARITY = 'parity';

export const enc = encodeURIComponent;
export const shortDev = (dev) => String(dev || '').replace(/^\/dev\//, '');
export const titleOf = (x) => x.title || x.name;
export const poolHref = (name, tab) => `#/storage/pool/${enc(name)}${tab ? `/${tab}` : ''}`;
export const archiveHref = (name) => `#/storage/archive/${enc(name)}`;

/** The disks of a storage in their case: plates when more than `most` would not fit in full. */
export const disksOf = (ref, most) => niche(ref, { cap: false, small: membersOf(ref).length > most });

const data = () => store.data('storage') || {};
export const pools = () => data().pools || [];
export const archives = () => data().archives || [];
export const everyStorage = () => [...pools(), ...archives()];
export const bytesOf = (x) => bytes(Math.max(0, x.size - (x.free || 0)), { zero: true });
export const drives = () => (store.data('disks') || {}).drives || [];
/** Disks a storage may take, as the server lists them. One that is being erased is not ready for that. */
export const free = () => (data().disks || []).filter((c) => fullDrive(c).erase?.state !== 'running');
export const refresh = () => store.refresh(['storage', 'disks', 'sharing']);

/** The drive that holds a device (by device or partition name). */
export function driveOf(device, list = drives()) {
  const dev = shortDev(device);
  if (!dev) return null;
  return list.find((d) => (d.devices || []).some((x) => shortDev(x) === dev) || (d.blocks || []).some((b) => shortDev(b.device) === dev)) || null;
}
const fullDrive = (c) => drives().find((d) => d.id === c.id) || c;

// --- protection ------------------------------------------------------------------------------

export const isArray = (p) => /mdadm/i.test(p.layout || '');
export const goalOf = (p) => {
  const s = String(p.layout || '');
  return /raid5/i.test(s) ? 'balanced' : /raid6|raid1c3/i.test(s) ? 'safe' : /raid1\b|raid10/i.test(s) ? 'mirror' : 'max_space';
};
export const KEEPS = { max_space: 0, mirror: 1, balanced: 1, safe: 2, archive: 1 };
/** "Outlives the loss of one disk". */
export const guardText = (n) => (n >= 2 ? t('pools.guard_2') : n === 1 ? t('pools.guard_1') : t('pools.guard_0'));
export const guardWord = (n) => (n >= 2 ? t('pools.disks_2') : n === 1 ? t('pools.disks_1') : t('pools.disks_0'));
export const keeps = (p) => KEEPS[goalOf(p)];
/** What a way to keep files is called. */
export const wayName = (g) => ({
  mirror: t('pools.way_mirror'), balanced: t('pools.way_balanced'), safe: t('pools.way_safe'), archive: t('pools.way_archive'), max_space: t('pools.way_none'),
})[g] || g;
/** What it means for a file. */
export const wayText = (g, disks = 2) => ({
  mirror: t('pools.says_mirror'), balanced: t('pools.says_balanced'), safe: t('pools.says_safe'), archive: t('pools.says_archive'), max_space: disks > 1 ? t('pools.says_none') : t('pools.says_single'),
})[g] || '';

const profile = (p) => ({ raid1: 'RAID 1', raid1c3: 'RAID 1C3', raid10: 'RAID 10', single: t('pool.layout_single'), dup: t('pool.layout_dup') })[String(p || '').toLowerCase()] || String(p || '—').toUpperCase();
/** "mdadm raid5, btrfs single/dup" → "RAID 5". */
export function layoutLabel(s) {
  if (!s) return '—';
  const md = /mdadm\s+raid(\d+)/i.exec(s);
  if (md) return `RAID ${md[1]}`;
  const b = /btrfs\s+([a-z0-9]+)/i.exec(s) || /^(single|dup|raid\d+c?\d*)$/i.exec(s.trim());
  return b ? profile(b[1]) : s;
}

// --- disks -----------------------------------------------------------------------------------

/** "WD Red Pro, …GXXX5N": the end of the number is on the label of the disk. */
export const diskTitle = (d) => (d ? [[driveName(d), tailOf(d)].filter(Boolean).join(', …'), d.bay ? t('disk.in_bay', { n: d.bay }) : ''].filter(Boolean).join(', ') : t('pools.disk_gone'));
/** What is on a free disk. */
export const onDisk = (c) => (fullDrive(c).spare ? t('disk.is_spare') : c.copies ? t('pools.has_copies') : c.has_data ? t('pools.has_files') : t('pools.is_empty'));
export const diskArt = (d, { level = 'ok', used = 0 } = {}) => art.disk({ used, s: level, label: labelOf(d), kind: diskKind(d) });

/** A red or yellow line with a sign: what a choice costs. */
export const warnLine = (text, bad = false) => h(`p.st-warn${bad ? '.bad' : ''}`, icon('info'), h('span', text));
/** What will be wiped, by name; nothing when the disks are empty. */
export function wipeLine(list) {
  const full = list.filter((c) => c.copies || c.has_data);
  if (!full.length) return null;
  const names = full.map((c) => diskTitle(fullDrive(c))).join('; ');
  return warnLine(full.some((c) => c.copies) ? t('pools.wipes_copies', { disks: names }) : t('pools.wipes', { disks: names }), full.some((c) => c.copies));
}

/** Free disks to choose from, a row each. */
export function diskRows({ list, type = 'radio', picked, onChange, testid, why = () => '' }) {
  const name = uid('disk');
  return h('ul.picks', list.map((c) => {
    const d = fullDrive(c);
    const no = why(c);
    return h('li', h('label', { class: no ? 'no' : null },
      h('input', {
        type, name, value: c.id, checked: picked.has(c.id), disabled: Boolean(no), 'data-testid': `${testid}-${c.id}`,
        onchange: (ev) => { if (type === 'radio') picked.clear(); if (ev.target.checked) picked.add(c.id); else picked.delete(c.id); onChange(); },
      }),
      obj('disk', 'ok', 'x24'), h('span', h('b', `${diskTitle(d)}, ${bytes(c.size)}`), h('small', no || [onDisk(c), (c.labels || []).join(', '), c.health?.status && c.health.status !== 'ok' && c.health.status !== 'unknown' ? driveWord(c) : ''].filter(Boolean).join(', ')))));
  }));
}

/** The empty place a window waits at: it sees a new disk by itself. */
export const waitDisk = (text) => h('div.st-slot', art.slot(), h('div', h('p', text || t('pools.no_free')), h('p.wait', { role: 'status' }, spinner(), t('pools.waiting'))));

/** Now and after: only what changes is white. rows: [[what, now, then]]. */
export const nowThen = (rows, testid) => table({
  testid, label: t('poolact.plan'), rows, key: (r) => r[0],
  columns: [
    { key: 'what', label: t('pools.what'), sr: true, render: (r) => r[0] },
    { key: 'now', label: t('poolact.now'), num: true, render: (r) => r[1], meta: (r) => (r[1] === r[2] ? '' : `${t('poolact.now')}: ${r[1]}`), stLabel: t('poolact.now') },
    { key: 'then', label: t('poolact.then'), num: true, render: (r) => h(r[1] === r[2] ? 'span' : 'b', r[2]), meta: (r) => (r[1] === r[2] ? r[2] : `${t('poolact.then')}: ${r[2]}`), stLabel: t('poolact.then') },
  ],
});

// --- refusals --------------------------------------------------------------------------------

/** Why the helper refuses, in words. */
export function refusal(code) {
  return ({
    busy: t('poolact.no_busy'), degraded: t('poolact.no_degraded'), away: t('poolact.no_away'), too_few: t('poolact.no_too_few'), no_room: t('poolact.no_room'),
    nothing: t('poolact.no_nothing'), parity_remove: t('poolact.no_parity_remove'), parity_goal: t('poolact.no_parity_goal'), parity_disk: t('poolact.no_parity_disk'),
    needs_new_pool: t('poolact.no_needs_new_pool'), too_late: t('poolact.no_too_late'), in_use: t('poolact.no_in_use'), moving: t('poolact.no_moving'), library_moving: t('poolact.no_library_moving'),
    copying: t('poolact.no_copying'), restoring: t('poolact.no_copying'), name_taken: t('poolact.no_name_taken'), title: t('poolact.no_title'),
    disk_missing: t('poolact.no_disk_missing'), two_same: t('poolact.no_two_same'), disk_older: t('poolact.no_disk_older'), refused: t('poolact.no_refused'),
    key_needed: t('pools.no_key_needed'), key_wrong: t('pools.no_key_wrong'), key_exposed: t('pools.no_key_exposed'),
    system_disk: t('poolact.no_system'), system_encrypted: t('poolact.no_system_encrypted'),
    archive_few_disks: t('archive.no_few'), archive_many_disks: t('archive.no_many'), archive_disk_larger: t('archive.no_larger'), archive_disk_smaller: t('archive.no_smaller'),
    archive_busy: t('archive.no_busy'), archive_disk_missing: t('archive.no_disk_missing'), archive_not_protected: t('archive.no_not_protected'),
  })[code] || '';
}

/** Runs a request with the helper's reasons in words; the code stays in `why`. */
export async function call(fn) {
  try {
    return await fn();
  } catch (e) {
    const why = e instanceof ApiError && e.code !== 'wrong_admin_password' && refusal(e.message);
    if (why) throw Object.assign(new Error(why), { why: e.message, code: e.code });
    throw e;
  }
}

// --- windows ---------------------------------------------------------------------------------

/**
 * A window that does one thing: what will be, the administrator's password and the button, in one place.
 *   ask({ title, testid, wide, ok, danger, typed, password, draw(w), ready(), idle(), run(pw), waiting, watch })
 *   draw(w)  the nodes above the password; w.redraw() draws them again, w.sync() only the button
 *   ready()  the button may be pressed     idle()  there is nothing to do: no password, no button
 *   chosen() false: something must be chosen first, the password is asked for after that
 *   danger   true or a function            typed   the name to be typed before the button works
 *   run(pw)  does the work; an error stays in the window, a wrong password at its field
 *   erase()  the chosen disks: with backup copies on one of them the button waits for a tick
 *   waiting  said while the work runs      watch   the window is drawn again when this changes: () => string
 * Resolves what run() gave (true for nothing) or null. Closed in the middle of the work, it does not stop it.
 */
export function ask(o) {
  const area = h('div.stack');
  const name = o.typed ? h('input', { autocomplete: 'off', spellcheck: 'false', autocapitalize: 'none', 'data-testid': 'type-to-confirm' }) : null;
  const pw = o.password === false ? null : h('input', { type: 'password', autocomplete: 'current-password', 'data-testid': 'admin-password' });
  const typedField = name ? field({ label: t('common.type_to_confirm', { text: o.typed }), control: name }) : null;
  const pwField = pw ? field({ label: t('users.your_password'), control: pw }) : null;
  const err = h('div.alert.bad', { hidden: true, role: 'alert', 'data-testid': 'ask-error' });
  const wait = h('p.wait', { hidden: true, role: 'status' }, spinner(), o.waiting || '');
  const agreed = h('input', { type: 'checkbox', 'data-testid': 'erase-copies' });
  const agree = h('div.st-erase', { hidden: true }, h('label', agreed, t('pool.copies_erase')));
  const body = h('div.stack.st-win', area, agree, typedField, pwField, wait, err);
  let btn = null;
  let copied = '';
  const w = {
    sync() {
      // The tick is for these disks; another choice asks again.
      const copies = (o.erase ? o.erase() : []).filter((c) => c.copies).map((c) => c.id).join(' ');
      if (copies !== copied) { copied = copies; agreed.checked = false; }
      agree.hidden = !copies;
      btn = btn || body.closest('dialog')?.querySelector('.barrow [data-testid="confirm"]');
      if (!btn) return;
      const idle = Boolean(o.idle && o.idle());
      if (pwField) pwField.hidden = idle || Boolean(o.chosen && !o.chosen());
      btn.hidden = idle;
      btn.disabled = idle || (name && name.value.trim() !== o.typed) || (pw && !pw.value) || Boolean(copies && !agreed.checked) || Boolean(o.ready && !o.ready());
      if (typeof o.danger === 'function') { btn.classList.toggle('danger', o.danger()); btn.classList.toggle('main', !o.danger()); }
      if (typeof o.ok === 'function') btn.querySelector('.label').textContent = o.ok();
    },
    redraw() { keepFocus(area, () => area.replaceChildren(...[o.draw(w)].flat(3).filter(Boolean))); w.sync(); },
    show(sel) { const n = body.querySelector(sel); if (n) { n.focus(); n.scrollIntoView({ block: 'nearest' }); } },
  };
  area.append(...[o.draw(w)].flat(3).filter(Boolean));
  // A tick is told by 'change', after 'input'.
  for (const ev of ['input', 'change']) body.addEventListener(ev, () => w.sync());
  let was = o.watch && o.watch();
  const off = o.watch ? store.subscribe(['storage', 'disks'], () => {
    const now = o.watch();
    if (now !== was) { was = now; w.redraw(); }
  }, { now: false }) : null;
  const grave = o.danger === true;
  const done = dialog({
    title: o.title, testid: o.testid, wide: o.wide, body,
    buttons: [
      { label: o.close || t('common.cancel'), value: null },
      {
        label: typeof o.ok === 'function' ? o.ok() : o.ok, kind: grave ? 'danger' : 'primary', testid: 'confirm',
        onClick: async () => {
          err.hidden = true;
          if (pwField) pwField.setError('');
          wait.hidden = !o.waiting;
          try {
            return (await o.run(pw ? pw.value : undefined)) || true;
          } catch (e) {
            if (e.quiet || (e instanceof ApiError && e.status === 401)) return false;
            if (!body.isConnected) throw e; // the window is closed: a message instead
            if (pwField && e.code === 'wrong_admin_password') { pwField.setError(errText(e)); return false; }
            if (o.onError && o.onError(e, w)) return false;
            err.textContent = errText(e);
            err.hidden = false;
            err.scrollIntoView({ block: 'nearest' });
            return false;
          } finally {
            wait.hidden = true;
          }
        },
      },
    ],
  });
  w.sync();
  // The password field has the focus; what the window says is read first.
  const box = body.closest('.dialog-body');
  if (box) box.scrollTop = 0;
  return done.finally(() => off && off());
}

/** Free disks by id, for `watch` of a window that offers them. */
export const freeKey = () => free().map((c) => c.id).join(' ');

/** What a change would give, counted by the server a moment after the last choice: planner(fn(plan, error)). */
export function planner(path, got) {
  let seq = 0;
  let timer = 0;
  return {
    ask(body, wait = 250) {
      const mine = ++seq;
      clearTimeout(timer);
      timer = setTimeout(async () => {
        try {
          const r = await post(path, body, { task: false });
          if (mine === seq) got((r && r.plan) || {}, null);
        } catch (e) { if (mine === seq) got(null, e); }
      }, wait);
    },
    stop() { seq++; clearTimeout(timer); },
  };
}

/**
 * Long requests in flight, by key: "create", "act:<pool>". A second one does not start, and the
 * buttons are drawn busy while the first one runs.
 */
export const inflight = new Set();
export async function exclusive(key, fn) {
  if (inflight.has(key)) return undefined;
  inflight.add(key);
  try { return await fn(() => store.touch(['storage'])); } finally {
    inflight.delete(key);
    store.touch(['storage']);
  }
}

/** A guess is not told to the minute. */
export const roughly = (s) => (s < 3600 ? t('dur.m', { m: Math.max(1, Math.ceil(s / 300)) * 5 }) : tn('poolact.hours', Math.round(s / 3600)));

/**
 * Is the object of this page there? Waits for the first answer; says why when it is not.
 *   if (!await there(main, ctx, { keys, find, gone, back })) return;
 */
export async function there(main, ctx, { keys, find, gone, back = ['#/storage', t('tree.pools')] }) {
  const unread = () => keys.filter((k) => { const s = store.get(k); return s.enabled && !s.at && !s.error; });
  if (unread().length) await store.refresh(unread());
  if (!find()) await store.refresh(keys);
  if (!ctx.alive()) return false;
  if (find()) return true;
  const error = store.get(keys[0]).error;
  main.append(error ? failed({ title: t('pools.unread'), text: t('pools.unread_text'), error, onRetry: () => store.refresh(keys).then(() => ctx.alive() && ctx.navigate(location.hash)) })
    : blank({ level: 1, art: art.slot(), title: gone, text: t('pools.gone_text'), action: linkButton({ label: back[1], href: back[0] }) }));
  return false;
}
