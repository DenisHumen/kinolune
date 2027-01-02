// SPDX-License-Identifier: MPL-2.0
// What can be done with a storage that has files (DIST-046): a new disk instead of an old one,
// one more, one less, another protection, its name, disconnecting, connecting, deleting. Each
// window says what will be, and what is not possible is said in words.

import { del, get, post, put } from '../api.js';
import { register } from '../actions.js';
import { levels, store } from '../store.js';
import {
  art, button, bytes, driveName, driveWord, errText, field, formDialog, h, obj, percent, points, say, t, tn, toast, withMark,
} from '../ui.js';
import { createFolder } from './folders.js';
import { contentsOf, fate, forgetContents, keptContents } from './storage-contents.js';
import { keyWaits, renewKey } from './storage-key.js';
import {
  ask, call, diskArt, diskRows, diskTitle, driveOf, drives, enc, everyStorage, exclusive, free, freeKey, goalOf, guardText, guardWord, isArray, keeps, KEEPS, NAME_RE, nowThen, onDisk, planner, poolHref, pools, refresh,
  refusal, roughly, shortDev, SLOW, titleOf, waitDisk, warnLine, wayName, wipeLine,
} from './storage-parts.js';

const API = '/api/v1/storage/pools';
const urlOf = (p, tail = '') => `${API}/${enc(p.name)}${tail}`;
const members = (p) => p.health?.members || [];
const gone = (m) => m.state === 'failed' || m.state === 'missing';
/** A disk of the storage is gone or failed: it takes another one in its place. */
export const needsDisk = (p) => Boolean(p.health && (p.health.state === 'degraded' || members(p).some(gone)));
export const memberName = (m) => { const d = driveOf(m.device); return d ? diskTitle(d) : shortDev(m.device) || t('pools.disk_gone'); };
/** Disks that still work, but not for long: the page offers to change them. */
export const wornMembers = (p) => members(p).filter((m) => { const d = driveOf(m.device); return d && ['warning', 'failing'].includes(d.health?.status); });

/** Leaves the page of an object that is no more. */
export const leavePage = (ctx, href) => { if (location.hash === href || location.hash.startsWith(`${href}/`)) ctx.navigate('#/storage'); };

// --- what a change would give ----------------------------------------------------------------

const planTable = (plan) => {
  const now = plan.now || {}, then = plan.then || {};
  const left = (x) => bytes(Math.max(0, (x.capacity || 0) - (plan.used || 0)), { zero: true });
  return nowThen([
    [t('pools.space'), bytes(now.capacity), bytes(then.capacity)],
    [t('pool.free'), left(now), left(then)],
    [t('pools.survives'), guardWord(now.tolerates || 0), guardWord(then.tolerates || 0)],
  ], 'pool-change-table');
};
/** Why not, in words with numbers, or an empty line. */
function planWhy(plan) {
  if (!plan.refuse || plan.refuse === 'nothing') return '';
  if (plan.refuse === 'no_room') return `${t('poolact.no_room')} ${t('poolact.no_room_n', { need: bytes(plan.need), have: bytes(plan.then?.capacity) })}`;
  return refusal(plan.refuse) || t('pool.plan_failed');
}
const planPoints = (plan) => points([['check', t('pools.files_open')], ['clock', t('pools.takes', { time: roughly(plan.seconds || 0) })]]);

/** The result under the choice of a window; `x` is { plan } | { error } | null while it is counted. */
function result(x) {
  if (!x) return h('p.mut', { role: 'status' }, t('pool.plan_counting'));
  if (x.error) return warnLine(errText(x.error));
  const why = planWhy(x.plan);
  return h('div.stack', { 'data-testid': 'pool-change-plan', 'aria-live': 'polite' },
    why ? h('div', { 'data-testid': 'pool-change-refuse' }, warnLine(why)) : null,
    x.plan.then?.disks && x.plan.refuse !== 'too_few' ? planTable(x.plan) : null,
    why ? null : planPoints(x.plan));
}
const fits = (x) => Boolean(x?.plan && !x.plan.refuse);
const copiesOf = (list) => (list.some((c) => c.copies) ? { erase_copies: true } : {});

/** Sends a change that the server has just counted. */
async function change(p, body, list, pw) {
  try {
    await call(() => post(urlOf(p, '/change'), { goal: goalOf(p), disks: [], remove: [], ...body, ...copiesOf(list), admin_password: pw }, { label: t('poolact.task_change', { name: titleOf(p) }), timeout: SLOW }));
    toast(t('poolact.change_started'), 'ok');
  } finally {
    await store.refresh(['storage', 'disks']);
  }
}

// --- disks -----------------------------------------------------------------------------------

const figure = (pic, name, note, bad) => h('figure', pic, h('figcaption', h('b', name), h('small', { class: bad ? 'mut' : null }, note)));

/**
 * A new disk instead of an old one. One that failed or is gone is filled from the others; one that
 * still works hands its files over first, which the server counts as a change.
 */
async function swapDisk(p, devid) {
  const lost = needsDisk(p);
  const m = members(p).find((x) => (devid ? x.devid === devid : lost ? gone(x) : false)) || (lost ? null : wornMembers(p)[0]) || members(p)[0] || {};
  const old = driveOf(m.device);
  const sick = lost ? 'bad' : old ? levels.drive(old) : 'ok';
  const picked = new Set();
  let x = null;
  let w = null;
  const plans = planner(urlOf(p, '/plan'), (plan, error) => { x = error ? { error } : { plan }; w.redraw(); });
  const list = () => free().filter((c) => picked.has(c.id));
  const count = () => { x = null; if (!lost && picked.size) plans.ask({ goal: goalOf(p), disks: [...picked], remove: [m.devid] }); };
  const first = () => {
    for (const id of [...picked]) if (!free().some((c) => c.id === id)) picked.delete(id);
    const only = free().length === 1 && !free()[0].copies && !free()[0].has_data ? free()[0] : null;
    if (!picked.size && only) { picked.add(only.id); count(); }
  };
  first();
  const pic = () => {
    const c = list()[0];
    const fresh = c && (drives().find((d) => d.id === c.id) || c);
    return h('div.swap', { 'aria-hidden': 'true' },
      figure(old ? withMark(diskArt(old, { level: sick, used: p.size ? 1 - p.free / p.size : 0 }), sick) : withMark(art.slot(), 'bad'), old ? driveName(old) : t('pools.old_disk_gone'), old ? driveWord(old) : '', true),
      h(`span.way${c ? '.run' : ''}`),
      figure(fresh ? diskArt(fresh) : art.slot(), fresh ? driveName(fresh) : t('pool.new_disk'), fresh ? `${bytes(c.size)}, ${onDisk(c)}` : old ? t('pools.from_size', { size: bytes(old.size) }) : ''));
  };
  await ask({
    title: t('pools.swap_title'), testid: 'replace-wizard', ok: t('pools.swap'), close: t('common.cancel'), watch: freeKey,
    idle: () => !free().length, chosen: () => picked.size > 0,
    ready: () => picked.size && (lost || fits(x)), erase: list,
    draw: (win) => {
      w = win;
      first();
      if (!free().length) return [pic(), waitDisk(t('pools.insert_new'))];
      return [pic(), free().length > 1 || !picked.size ? h('div.st-group', { role: 'radiogroup', 'aria-label': t('pool.new_disk') }, diskRows({ list: free(), picked, testid: 'replace-disk', onChange: () => { count(); win.redraw(); } })) : null,
        wipeLine(list()),
        lost ? points([['check', t('pools.files_open')], ['info', t('pools.old_out_when')]]) : picked.size ? result(x) : null];
    },
    run: async (pw) => {
      if (!lost) return change(p, { disks: [...picked], remove: [m.devid] }, list(), pw);
      try {
        await call(() => post(urlOf(p, '/replace'), { disk: [...picked][0], ...copiesOf(list()), admin_password: pw }, { label: t('pool.task_replace', { name: titleOf(p) }), timeout: SLOW }));
        toast(t('pool.replace_started'), 'ok');
      } finally {
        await store.refresh(['storage', 'disks']);
      }
      return true;
    },
  });
  plans.stop();
}

/** More disks. `ids` are chosen already on the page of a disk. */
export async function addDisk(p, ids = []) {
  const picked = new Set(ids);
  let x = null;
  let w = null;
  const plans = planner(urlOf(p, '/plan'), (plan, error) => { x = error ? { error } : { plan }; w.redraw(); });
  const list = () => free().filter((c) => picked.has(c.id));
  const count = () => { x = null; if (picked.size) plans.ask({ goal: goalOf(p), disks: [...picked], remove: [] }); else plans.stop(); };
  if (!picked.size && free()[0] && free().length === 1 && !free()[0].has_data && !free()[0].copies) picked.add(free()[0].id);
  count();
  await ask({
    title: t('pools.add_title', { name: titleOf(p) }), testid: 'pool-change', ok: t('pools.add'), watch: freeKey,
    idle: () => !free().length, chosen: () => picked.size > 0, ready: () => picked.size && fits(x), erase: list,
    draw: (win) => {
      w = win;
      if (!free().length) return waitDisk();
      return [h('div.st-group', { role: 'group', 'aria-label': t('poolact.disks_free') }, diskRows({ list: free(), type: 'checkbox', picked, testid: 'change-add', onChange: () => { count(); win.redraw(); } })),
        wipeLine(list()), picked.size ? result(x) : h('p.mut', t('pools.pick_disk'))];
    },
    run: (pw) => change(p, { disks: [...picked] }, list(), pw),
  });
  plans.stop();
}

/** One disk less: its files go to the others first. */
export async function takeDisk(p, devid = 0) {
  const all = members(p).filter((m) => m.devid);
  let pick = devid;
  let x = null;
  let w = null;
  const plans = planner(urlOf(p, '/plan'), (plan, error) => { x = error ? { error } : { plan }; w.redraw(); });
  const count = () => { x = null; if (pick) plans.ask({ goal: goalOf(p), disks: [], remove: [pick] }, 50); };
  count();
  await ask({
    title: t('pools.take_title'), testid: 'pool-take', ok: t('pools.take'),
    idle: () => Boolean(x?.plan?.refuse), chosen: () => pick, ready: () => pick && fits(x),
    draw: (win) => {
      w = win;
      return [devid ? h('p', t('pools.take_text', { disk: memberName(all.find((m) => m.devid === devid) || {}) })) : h('p', t('pools.take_which')),
        devid ? null : h('ul.picks', { role: 'radiogroup', 'aria-label': t('pools.take_which') }, all.map((m) => h('li', h('label',
          h('input', { type: 'radio', name: 'out', checked: pick === m.devid, 'data-testid': `change-keep-${m.devid}`, onchange: () => { pick = m.devid; count(); win.redraw(); } }),
          obj('disk', 'ok', 'x24'), h('span', h('b', memberName(m)), h('small', bytes(driveOf(m.device)?.size))))))),
        pick ? result(x) : null,
        fits(x) && x.plan.then.tolerates < x.plan.now.tolerates ? warnLine(t('poolact.less_safe'), true) : null];
    },
    run: (pw) => change(p, { remove: [pick] }, [], pw),
  });
  plans.stop();
}

/** How the files are kept; when that takes more disks, they are chosen here. */
async function guard(p) {
  const was = goalOf(p);
  const picked = new Set();
  let goal = was;
  let x = null;
  let w = null;
  const plans = planner(urlOf(p, '/plan'), (plan, error) => { x = error ? { error } : { plan }; w.redraw(); });
  const list = () => free().filter((c) => picked.has(c.id));
  const count = () => { x = null; if (goal !== was) plans.ask({ goal, disks: [...picked], remove: [] }); else plans.stop(); };
  const less = () => fits(x) && x.plan.then.tolerates < x.plan.now.tolerates;
  const more = () => picked.size || ['too_few', 'no_room'].includes(x?.plan?.refuse);
  await ask({
    title: t('pools.how_keep'), testid: 'pool-change', ok: () => (less() ? t('pools.guard_drop') : t('poolact.change')), danger: less, watch: freeKey,
    idle: () => goal === was, ready: () => goal !== was && fits(x), erase: list,
    draw: (win) => {
      w = win;
      return [h('ul.picks', { role: 'radiogroup', 'aria-label': t('pools.how_keep') }, ['mirror', 'safe', 'max_space'].map((g) => h('li', h('label',
        h('input', { type: 'radio', name: 'goal', value: g, checked: g === goal, 'data-testid': `change-goal-${g}`, onchange: () => { goal = g; count(); win.redraw(); } }),
        h('span', h('b', wayName(g)), h('small', g === 'max_space' ? t('pools.none_note') : guardText(KEEPS[g]))), g === was ? h('small.st-end', t('poolact.now')) : null)))),
      goal === was ? null : result(x),
      goal !== was && more() ? [h('h3', t('poolact.disks_free')), free().length
        ? h('div.st-group', { role: 'group', 'aria-label': t('poolact.disks_free') }, diskRows({ list: free(), type: 'checkbox', picked, testid: 'change-add', onChange: () => { count(); win.redraw(); } })) : h('p.mut', t('poolact.no_free_disks')), wipeLine(list())] : null,
      less() ? warnLine(x.plan.then.tolerates ? t('poolact.less_safe') : t('pools.lost_if_breaks'), true) : null];
    },
    run: (pw) => change(p, { goal, disks: [...picked] }, list(), pw),
  });
  plans.stop();
}

// --- a change that runs, or has stopped --------------------------------------------------------

const phaseWord = (c) => (c.back ? t('poolact.phase_back') : { convert: t('poolact.phase_convert'), remove: t('poolact.phase_remove'), spread: t('poolact.phase_spread'), grow: t('poolact.phase_grow') }[c.phase] || '');
const step = (p, kind) => ask({
  title: kind === 'retry' ? t('pools.go_on_title') : t('pools.back_title'), testid: `pool-change-${kind}-sure`, ok: kind === 'retry' ? t('poolact.retry') : t('poolact.cancel'),
  draw: () => h('p', kind === 'retry' ? t('pools.go_on_text') : t('pools.back_text')),
  run: async (pw) => {
    try {
      await call(() => post(urlOf(p, `/change/${kind}`), { admin_password: pw }, { label: t('poolact.task_change', { name: titleOf(p) }), timeout: SLOW }));
    } finally {
      await store.refresh(['storage', 'disks']);
    }
  },
});
const guarded = (p, fn) => exclusive(`act:${p.name}`, fn);

/** What the server does with the disks now, and the way back. */
export function changeView(p) {
  const c = p.health?.change;
  if (!c) return null;
  const words = c.error ? (c.error === 'no_room' ? t('poolact.stopped_no_room') : t('poolact.stopped')) : t('poolact.running');
  return h('section.panel', { 'data-testid': 'pool-changing' },
    h('div.hd', h('h2', c.error ? t('pool.health_change_stopped') : t('pool.health_changing')), h('span.spacer'),
      c.error ? button({ label: t('poolact.retry'), small: true, testid: 'pool-change-retry', onClick: () => guarded(p, () => step(p, 'retry')) }) : null,
      c.can_cancel ? button({ label: t('poolact.cancel'), small: true, testid: 'pool-change-cancel', onClick: () => guarded(p, () => step(p, 'cancel')) }) : null),
    c.error ? warnLine(words) : h('p.mut', words),
    c.error ? null : progress(phaseWord(c), c.progress, 'pool-change-progress'));
}
export const progress = (word, v, testid) => h('div.st-go', h('span', word), v >= 0
  ? [h('progress', { max: 1, value: v, 'aria-label': word, 'data-testid': testid }), h('b', percent(v))] : h('span.mut', t('mark.busy')));

// --- name, disconnecting, deleting -------------------------------------------------------------

export const renameWindow = (x, url, path, testid) => formDialog({
  title: t('poolact.rename'), testid: `${testid}-rename`, submit: { label: t('common.save') },
  fields: [{ name: 'title', label: t('poolact.title'), value: titleOf(x), hint: t('poolact.title_hint', { path }), attrs: { maxlength: 40 }, testid: `${testid}-title` }],
  onSubmit: async (v) => {
    const title = v.title.trim();
    await call(() => put(url, { title: title === x.name ? '' : title }, { label: t('poolact.rename') }));
    await store.refresh(['storage']);
    return true;
  },
});

async function leave(ctx, p, erase) {
  let c = keptContents(p.name) || undefined;
  const count = Math.max(1, members(p).filter((m) => !gone(m)).length);
  const used = p.mounted && p.size ? bytes(p.size - p.free, { zero: true }) : '';
  const name = titleOf(p);
  const label = erase ? t('pools.delete') : t('poolact.detach');
  const ok = await ask({
    title: erase ? t('poolact.erase_title', { name }) : t('poolact.detach_title', { name }), testid: erase ? 'pool-erase' : 'pool-detach', wide: true, danger: erase, ok: label,
    typed: erase ? name : undefined, waiting: t('pools.working'),
    draw: (w) => {
      if (!w.asked) { w.asked = true; contentsOf(p.name, { fresh: true }).then((r) => { c = r; w.redraw(); }, () => {}); }
      return [h('p', erase ? (used ? t('pools.delete_text', { size: used }) : t('poolact.erase_text')) : t('poolact.detach_text')),
        fate(c, { lost: erase, used: p.mounted && p.size ? p.size - p.free : 0 }),
        points([erase ? ['hard-drive', tn('pools.disks_freed', count)] : null, ['info', t('poolact.stops_media')], !erase && p.encrypted ? ['lock', t('pools.detach_key')] : null])];
    },
    run: async (pw) => {
      const o = { label: `${label}: ${name}`, timeout: SLOW };
      try {
        await call(() => (erase ? del(urlOf(p), { confirm: name, admin_password: pw }, o) : post(urlOf(p, '/detach'), { admin_password: pw }, o)));
        forgetContents(p.name);
      } finally {
        await refresh();
      }
    },
  });
  if (!ok) return;
  toast(erase ? t('poolact.erased', { name }) : t('poolact.detached', { name }), 'ok', { ms: 15000 });
  leavePage(ctx, poolHref(p.name));
}

// --- the list of actions -----------------------------------------------------------------------

const cur = (p) => pools().find((x) => x.name === p.name) || p;

/** Why disks and protection cannot be touched now. */
export function notNow(p) {
  if (!p.mounted) return t('poolact.no_away');
  if (p.health?.change || ['rebuilding', 'checking', 'changing'].includes(p.health?.state)) return t('poolact.no_busy');
  return needsDisk(p) ? t('poolact.no_degraded') : undefined;
}
export const swapItem = (p, devid) => {
  const lost = needsDisk(p);
  const why = lost ? (p.health?.change || p.health?.state === 'rebuilding' ? t('poolact.no_busy') : undefined) : notNow(p);
  return { id: 'replace', label: t('pool.replace'), hint: why ? undefined : t('pools.hint_swap'), icon: 'swap', why, testid: `pool-replace-${p.name}`, run: () => guarded(p, () => swapDisk(cur(p), devid)) };
};
export const addItem = (p, ids) => ({
  id: 'add-disk', label: t('archive.add'), hint: free().length ? t('pools.hint_add') : t('pools.no_free_short'), icon: 'add', why: notNow(p) || (p.system && p.encrypted ? t('poolact.no_system_encrypted') : undefined), testid: 'pool-act-change', run: () => guarded(p, () => addDisk(cur(p), ids)),
});
const folderItem = (ctx, p) => (store.get('sharing').enabled ? {
  id: 'folder', label: t('folder.create'), hint: t('create.share_hint'), icon: 'folder', why: p.mounted ? undefined : t('poolact.no_away'), testid: `pool-share-${p.name}`, run: () => createFolder(ctx, p.name),
} : null);

register('pool', (ctx, p) => {
  const needs = needsDisk(p);
  const worn = wornMembers(p).filter((m) => m.devid);
  const off = notNow(p);
  const act = (id, label, icon_, fn, more) => ({ id, label, icon: icon_, testid: `pool-act-${id}`, run: () => guarded(p, () => fn(cur(p))), ...more });
  const sound = members(p).filter((m) => m.devid).length;
  return [
    [needs || (worn.length && !isArray(p)) ? swapItem(p, needs ? 0 : worn[0]?.devid) : null, addItem(p),
      act('out', t('pools.take_out'), 'remove', (x) => takeDisk(x), { hint: t('pools.hint_out'), why: off || (isArray(p) ? t('poolact.no_parity_remove') : sound < 2 ? t('pools.only_disk') : undefined) }),
      act('guard', t('pools.guard_change'), 'shield', guard, { hint: guardText(keeps(p)), why: off || (isArray(p) ? t('poolact.no_parity_goal') : undefined) })],
    [folderItem(ctx, p), ctx.features.backups ? { id: 'versions', label: t('folder.versions'), hint: t('pools.hint_versions'), icon: 'history', href: poolHref(p.name, 'versions') } : null],
    [act('rename', t('poolact.rename'), 'edit', (x) => renameWindow(x, urlOf(x), `/var/srv/pools/${x.name}`, 'pool')),
      p.encrypted && !p.system ? act('key', t('pools.key_renew'), 'key', renewKey, { hint: t('pools.hint_key'), why: keyWaits(p) }) : null],
    p.system ? null : [act('detach', t('poolact.detach'), 'eject', (x) => leave(ctx, x, false), { hint: t('pools.hint_detach'), why: !p.mounted ? t('poolact.no_away') : p.health?.change ? t('poolact.no_busy') : undefined })],
    p.system ? null : [act('erase', t('pools.delete'), 'delete', (x) => leave(ctx, x, true), { danger: true, hint: p.mounted && p.size ? t('pools.hint_delete', { size: bytes(p.size - p.free, { zero: true }) }) : undefined })],
  ].filter(Boolean);
});

// --- connecting ------------------------------------------------------------------------------

const nameInput = (value, testid) => h('input', { autocomplete: 'off', autocapitalize: 'none', spellcheck: 'false', maxlength: 16, value, 'data-testid': testid });
/** The name of a storage that comes back; another one may have it already. */
export function nameOfBack(name) {
  const taken = everyStorage().map((p) => p.name);
  const input = nameInput(taken.includes(name) ? '' : name, 'attach-name');
  const control = field({ label: t('pools.name_label'), control: input });
  return {
    control, get: () => input.value.trim(),
    check() {
      const v = input.value.trim();
      const err = !NAME_RE.test(v) ? t('pool.bad_name') : taken.includes(v) ? t('pool.name_taken', { name: v }) : '';
      control.setError(err);
      return !err;
    },
  };
}

async function attach(ctx, f) {
  const name = nameOfBack(f.name);
  const key = h('textarea.mono', { rows: 2, autocomplete: 'off', autocapitalize: 'none', spellcheck: 'false', 'data-testid': 'attach-key' });
  const keyField = field({ label: t('pools.key_field'), hint: t('pools.key_field_hint'), control: key });
  let needs = Boolean(f.needs_key);
  let bare = false; // the key would lie on a system disk that is not encrypted
  let agreed = false;
  const ok = await ask({
    title: t('poolact.attach_title', { name: f.name }), testid: 'pool-attach', ok: t('poolact.attach'), waiting: t('pools.working'),
    ready: () => name.get() && (!needs || key.value.trim()) && (!bare || agreed),
    draw: () => [h('p', t('poolact.attach_text')), name.control, needs ? keyField : null,
      bare ? h('div.st-erase', { 'data-testid': 'attach-exposed' }, warnLine(t('pools.exposed_text')), h('label', h('input', { type: 'checkbox', checked: agreed, 'data-testid': 'attach-exposed-ok', onchange: (ev) => { agreed = ev.target.checked; } }), t('pools.exposed_ok'))) : null],
    run: async (pw) => {
      keyField.setError('');
      if (!name.check()) throw Object.assign(new Error(), { quiet: true }); // said at the field
      try {
        await call(() => post('/api/v1/storage/attach', { uuid: f.uuid, name: name.get(), ...(needs ? { recovery_key: key.value.trim() } : {}), ...(bare && agreed ? { exposed: true } : {}), admin_password: pw }, { label: t('poolact.task_attach', { name: name.get() }), timeout: SLOW }));
      } finally {
        await refresh();
      }
      return true;
    },
    onError: (e, w) => {
      if (e.why === 'key_needed' || e.why === 'key_wrong') { needs = true; w.redraw(); keyField.setError(e.message); key.focus(); return true; }
      if (e.why === 'key_exposed') { bare = true; w.redraw(); w.show('[data-testid="attach-exposed-ok"]'); return true; }
      return false;
    },
  });
  if (!ok) return;
  toast(t('poolact.attached', { name: name.get() }), 'ok');
  ctx.navigate(poolHref(name.get()));
}

/** Storages that lie on the disks and are not connected. */
export async function foundPools() {
  try { return (await get('/api/v1/storage/found', { timeout: 30000 }))?.pools || []; } catch { return []; } // an older or silent helper: nothing to offer
}
/** One that was found: its name, its disks and the button. */
export const foundRow = ({ name, disks, problem, lock, testid, button: b }) => h('li', { 'data-testid': testid }, obj('pool', problem ? 'warn' : 'off', 'x24'),
  h('span', h('b', name), h('small', disks), problem ? say('warn', problem) : lock ? h('small', t('pools.locked')) : null), b);
export const poolFoundRow = (ctx, f) => foundRow({
  name: f.name, disks: f.disks.map((d) => [d.model || shortDev(d.device), bytes(d.size)].join(', ')).join('; '), lock: f.needs_key, testid: `found-${f.name}`,
  problem: f.problem ? refusal(f.problem) || t('poolact.no_refused') : '',
  button: f.problem ? null : button({ label: t('poolact.attach'), small: true, testid: `attach-${f.name}`, ariaLabel: t('poolact.attach_title', { name: f.name }), onClick: () => exclusive(`attach:${f.uuid}`, () => attach(ctx, f)) }),
});
