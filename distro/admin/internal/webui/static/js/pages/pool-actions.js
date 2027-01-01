// SPDX-License-Identifier: MPL-2.0
// What can be done with a storage that has files (DIST-046): other disks,
// another protection, its name, disconnecting, connecting and erasing. Before
// each step the person sees what is on it and what it will be like; what is
// not possible is said in words.

import { ApiError, del, get, post, put } from '../api.js';
import { poolTitle, store } from '../store.js';
import {
  alert, bytes, button, caption, confirmDialog, dialog, driveName, duration, errText, formDialog, h, kv, meter, num, panel, percent, t, table, tn, toast, uid,
} from '../ui.js';
import { askCopies, choice, exclusive, inflight, shortDev, goalText, goalWord, layoutLabel, driveOf, candHint, withAdminPassword, NAME_RE } from './storage.js';

const enc = encodeURIComponent;
const API = '/api/v1/storage/pools';
const SLOW = 7 * 60 * 1000;
const titleOf = (p) => p.title || p.name;
const isArray = (p) => /mdadm/i.test(p.layout || '');
const goalOf = (p) => {
  const s = String(p.layout || '');
  return /raid5/i.test(s) ? 'balanced' : /raid6|raid1c3/i.test(s) ? 'safe' : /raid1\b/i.test(s) ? 'mirror' : 'max_space';
};

/** Why the helper refuses, in words. */
export function refusal(code) {
  return ({
    busy: t('poolact.no_busy'), degraded: t('poolact.no_degraded'), away: t('poolact.no_away'), too_few: t('poolact.no_too_few'), no_room: t('poolact.no_room'),
    nothing: t('poolact.no_nothing'), parity_remove: t('poolact.no_parity_remove'), parity_goal: t('poolact.no_parity_goal'), parity_disk: t('poolact.no_parity_disk'),
    needs_new_pool: t('poolact.no_needs_new_pool'), too_late: t('poolact.no_too_late'), in_use: t('poolact.no_in_use'), moving: t('poolact.no_moving'), library_moving: t('poolact.no_library_moving'),
    copying: t('poolact.no_copying'), restoring: t('poolact.no_copying'), name_taken: t('poolact.no_name_taken'), title: t('poolact.no_title'),
    disk_missing: t('poolact.no_disk_missing'), two_same: t('poolact.no_two_same'), disk_older: t('poolact.no_disk_older'), refused: t('poolact.no_refused'),
    archive_few_disks: t('archive.no_few'), archive_many_disks: t('archive.no_many'), archive_disk_larger: t('archive.no_larger'), archive_disk_smaller: t('archive.no_smaller'),
    archive_busy: t('archive.no_busy'), archive_disk_missing: t('archive.no_disk_missing'), archive_not_protected: t('archive.no_not_protected'),
  })[code] || '';
}

/** Runs a request with the helper's reasons in words. */
export async function call(fn) {
  try {
    return await fn();
  } catch (e) {
    const why = e instanceof ApiError && e.code !== 'wrong_admin_password' && refusal(e.message);
    if (why) throw new Error(why);
    throw e;
  }
}

// --- what is on it --------------------------------------------------------------------------

function part(x) {
  const n = `${tn('poolact.files_n', x.files)}, ${bytes(x.bytes, { zero: true })}`;
  const names = x.names && x.names.length ? ` (${x.names.slice(0, 6).join(', ')}${x.names.length > 6 ? '…' : ''})` : '';
  return (x.more ? t('poolact.more_than', { n }) : n) + names;
}

/** The list for the question before a storage is disconnected or erased. */
function contentsView(c) {
  if (!c) return alert('warn', t('poolact.contents_unknown'));
  if (c.away) return alert('warn', t('poolact.contents_away'));
  const rows = [
    c.folders.length ? [t('poolact.c_folders'), c.folders.join(', ')] : null,
    c.media.files ? [t('poolact.c_media'), part(c.media)] : null,
    c.photos.files ? [t('poolact.c_photos'), part(c.photos)] : null,
    c.shares.files ? [t('poolact.c_shares'), part(c.shares)] : null,
    c.backups.files ? [t('poolact.c_backups'), part(c.backups)] : null,
    c.versions ? [t('poolact.c_versions'), num(c.versions)] : null,
    c.copies.length ? [t('poolact.c_copies'), c.copies.join(', ')] : null,
  ].filter(Boolean);
  return rows.length ? kv(rows, { testid: 'pool-contents' }) : h('p', { 'data-testid': 'pool-contents' }, t('poolact.contents_empty'));
}

/** Loads the list; the storage may be broken, so no answer is an answer, too. */
async function contents(p) {
  try {
    const r = await get(`${API}/${enc(p.name)}/contents`, { timeout: 30000 });
    return r && r.contents;
  } catch (e) {
    if (e instanceof ApiError && e.status === 401) throw e;
    return null;
  }
}

// --- other disks, another protection --------------------------------------------------------

/** A guess is not told to the minute. */
const roughly = (s) => (s < 3600 ? duration(Math.max(1, Math.ceil(s / 300)) * 300) : tn('poolact.hours', Math.round(s / 3600)));

const tolerates = (s) => (s.tolerates ? tn('pool.tolerates_count', s.tolerates) : t('pool.tolerates_none'));

function planView(plan, checked) {
  const why = plan.refuse && plan.refuse !== 'nothing' ? refusal(plan.refuse) || t('pool.plan_failed') : '';
  if (plan.refuse === 'nothing') return caption(t('poolact.plan_nothing'));
  const now = plan.now || {}, then = plan.then || {};
  const cols = [
    { key: 'what', label: '', render: (r) => r[0] },
    { key: 'now', label: t('poolact.now'), render: (r) => r[1] },
    { key: 'then', label: t('poolact.then'), render: (r) => r[2] },
  ];
  const rows = [
    [t('pool.capacity'), bytes(now.capacity), bytes(then.capacity)],
    [t('pool.tolerates'), tolerates(now), tolerates(then)],
    [t('pool.disks'), num(now.disks), num(then.disks)],
    [t('pool.layout'), layoutLabel(now.layout), layoutLabel(then.layout)],
  ];
  return h('div.stack',
    then.disks ? table({ testid: 'pool-change-table', label: t('poolact.plan'), columns: cols, rows, key: (r) => r[0] }) : null,
    why ? h('div', { 'data-testid': 'pool-change-refuse' }, alert('warn', why, plan.refuse === 'no_room' ? ` ${t('poolact.no_room_n', { need: bytes(plan.need), have: bytes(then.capacity) })}` : null)) : null,
    why ? null : kv([
      [t('poolact.used'), bytes(plan.used, { zero: true })],
      [t('poolact.takes'), t('poolact.about', { time: roughly(plan.seconds) })],
      then.unused ? [t('pool.unused'), bytes(then.unused)] : null,
    ], { testid: 'pool-change-kv' }),
    why || !checked ? null : caption(t('poolact.background')));
}

async function changeWizard(p, started) {
  const cands = (store.data('storage') || {}).disks || [];
  const drives = (store.data('disks') || {}).drives || [];
  const members = ((p.health && p.health.members) || []).filter((m) => m.devid || isArray(p));
  const goals = isArray(p) ? [goalOf(p)] : ['max_space', 'mirror', 'safe'];
  const onIt = contents(p); // counts while the person chooses
  let goal = goalOf(p);
  const add = new Set();
  const out = new Set();
  let plan = null;
  let seq = 0;
  let timer = 0;
  let dlgOk = null;
  const planBox = h('div', { 'data-testid': 'pool-change-plan', 'aria-live': 'polite' }, caption(t('poolact.plan_nothing')));
  const body = () => ({ goal, disks: [...add], remove: [...out] });
  const setOk = (on) => {
    dlgOk = dlgOk || document.querySelector('[data-testid="pool-change"] [data-testid="confirm"]');
    if (dlgOk) dlgOk.disabled = !on;
  };
  const run = async () => {
    const mine = ++seq;
    try {
      const r = await post(`${API}/${enc(p.name)}/plan`, body(), { task: false });
      if (mine !== seq) return;
      plan = (r && r.plan) || {};
      planBox.replaceChildren(planView(plan, true));
      setOk(!plan.refuse);
    } catch (e) {
      if (mine !== seq) return;
      planBox.replaceChildren(alert('warn', errText(e)));
    }
  };
  const recount = () => {
    seq++;
    plan = null;
    setOk(false);
    clearTimeout(timer);
    if (!add.size && !out.size && goal === goalOf(p)) { planBox.replaceChildren(caption(t('poolact.plan_nothing'))); return; }
    planBox.replaceChildren(caption(t('pool.plan_counting')));
    timer = setTimeout(run, 300);
  };
  const nowHead = uid('pn'), freeHead = uid('pf'), goalHead = uid('pg'), goalName = uid('goal');
  const memberName = (m) => { const d = driveOf(m.device, drives); return d ? driveName(d) : shortDev(m.device) || t('pool.unknown_disk'); };
  const have = h('div.stack.tight', { role: 'group', 'aria-labelledby': nowHead },
    isArray(p) ? members.map((m) => h('p', `${memberName(m)} · ${shortDev(m.device)}`))
      : members.map((m) => choice({
        type: 'checkbox', value: String(m.devid), checked: true, label: memberName(m), testid: `change-keep-${m.devid}`,
        hint: [driveOf(m.device, drives) ? shortDev(m.device) : null, (driveOf(m.device, drives) || {}).size ? bytes(driveOf(m.device, drives).size) : null].filter(Boolean).join(' · '),
        onChange: (on) => { if (on) out.delete(m.devid); else out.add(m.devid); recount(); },
      })));
  const free = cands.length ? h('div.stack.tight', { role: 'group', 'aria-labelledby': freeHead },
    cands.map((d) => choice({
      type: 'checkbox', value: d.id, checked: false, label: d.model || d.id, hint: candHint(d), testid: `change-add-${d.id}`,
      onChange: (on) => { if (on) add.add(d.id); else add.delete(d.id); recount(); },
    }))) : caption(t('poolact.no_free_disks'));
  const goalList = h('div.stack.tight', { role: 'radiogroup', 'aria-labelledby': goalHead },
    goals.map((g) => choice({
      type: 'radio', name: goalName, value: g, checked: g === goal, label: goalWord(g), hint: goalText(g), testid: `change-goal-${g}`,
      onChange: (on) => { if (on) { goal = g; recount(); } },
    })));

  const ask = dialog({
    title: t('poolact.change_title', { name: titleOf(p) }), testid: 'pool-change', wide: true,
    body: h('div.stack',
      h('h3', { id: nowHead }, t('poolact.disks_now')), caption(isArray(p) ? t('poolact.no_parity_remove') : t('poolact.disks_now_hint')), have,
      h('h3', { id: freeHead }, t('poolact.disks_free')), free,
      h('h3', { id: goalHead }, t('pool.goal')), goalList, caption(isArray(p) ? t('poolact.no_parity_goal') : t('poolact.no_needs_new_pool')),
      h('h3', t('poolact.plan')), planBox),
    buttons: [
      { label: t('common.cancel'), value: null },
      { label: t('common.continue'), kind: 'primary', testid: 'confirm', disabled: true, onClick: () => Boolean(plan && !plan.refuse) },
    ],
  });
  const ok = await ask;
  clearTimeout(timer);
  seq++;
  if (!ok || !plan) return;
  const picked = cands.filter((d) => add.has(d.id));
  const sure = await confirmDialog({
    title: t('poolact.change_title', { name: titleOf(p) }), testid: 'pool-change-sure', ok: t('common.continue'),
    extra: h('div.stack', planView(plan, false),
      picked.length ? alert('warn', t('poolact.erase_new', { disks: picked.map((d) => d.model || shortDev(d.device)).join(', ') })) : null,
      plan.then.tolerates < plan.now.tolerates ? alert('warn', t('poolact.less_safe')) : null,
      h('h3', t('poolact.contents')), contentsView(await onIt), h('p', t('poolact.files_stay'))),
  });
  if (!sure) return;
  const copies = await askCopies(picked);
  if (!copies) return;
  await withAdminPassword({
    intro: t('poolact.change_confirm', { name: titleOf(p) }), submit: t('poolact.change'),
    run: async (pw) => {
      started();
      try {
        await call(() => post(`${API}/${enc(p.name)}/change`, { ...body(), ...copies, admin_password: pw }, { label: t('poolact.task_change', { name: titleOf(p) }), timeout: SLOW }));
        toast(t('poolact.change_started'), 'ok');
      } finally {
        await store.refresh(['storage', 'disks']);
      }
    },
  });
}

/** A change that runs, or has stopped: what happens and the way back. */
export function changeView(p) {
  const c = p.health && p.health.change;
  if (!c) return null;
  const phase = c.back ? t('poolact.phase_back') : ({ convert: t('poolact.phase_convert'), remove: t('poolact.phase_remove'), spread: t('poolact.phase_spread'), grow: t('poolact.phase_grow') })[c.phase] || '';
  const act = (kind, label, text) => button({
    label, small: true, testid: `pool-change-${kind}`,
    onClick: () => exclusive(`act:${p.name}`, () => withAdminPassword({
      intro: text, submit: label,
      run: async (pw) => {
        try {
          await call(() => post(`${API}/${enc(p.name)}/change/${kind}`, { admin_password: pw }, { label: t('poolact.task_change', { name: titleOf(p) }), timeout: SLOW }));
        } finally {
          await store.refresh(['storage', 'disks']);
        }
      },
    })),
  });
  return h('div.stack', { 'data-testid': 'pool-changing' },
    alert('warn', h('div.stack.tight',
      h('p', c.error ? (c.error === 'no_room' ? t('poolact.stopped_no_room') : t('poolact.stopped')) : t('poolact.running')),
      c.error ? null : h('p', phase),
      !c.error && c.progress >= 0 ? meter({ value: c.progress, warnAt: 2, badAt: 2, label: phase, valuetext: percent(c.progress), testid: 'pool-change-progress' }) : null,
      h('div.row', c.error ? act('retry', t('poolact.retry'), t('poolact.retry_text')) : null, c.can_cancel ? act('cancel', t('poolact.cancel'), t('poolact.cancel_text')) : null))));
}

// --- name, disconnecting, erasing -----------------------------------------------------------

function rename(p) {
  return formDialog({
    title: t('poolact.rename'), testid: 'pool-rename', submit: { label: t('common.save') },
    fields: [{ name: 'title', label: t('poolact.title'), value: titleOf(p), hint: t('poolact.title_hint', { path: `/var/srv/pools/${p.name}` }), attrs: { maxlength: 40 }, testid: 'pool-title' }],
    onSubmit: async (v) => {
      const title = v.title.trim();
      await call(() => put(`${API}/${enc(p.name)}`, { title: title === p.name ? '' : title }, { label: t('poolact.rename') }));
      await store.refresh(['storage']);
      return true;
    },
  });
}

async function leave(ctx, p, erase, started) {
  const list = await contents(p);
  const ok = await confirmDialog({
    title: erase ? t('poolact.erase_title', { name: titleOf(p) }) : t('poolact.detach_title', { name: titleOf(p) }),
    testid: erase ? 'pool-erase' : 'pool-detach', danger: erase, ok: t('common.continue'),
    text: erase ? t('poolact.erase_text') : t('poolact.detach_text'),
    extra: h('div.stack', h('h3', erase ? t('poolact.lost') : t('poolact.contents')), contentsView(list), caption(t('poolact.stops_media'))),
    typeToConfirm: erase ? titleOf(p) : undefined,
  });
  if (!ok) return;
  const label = erase ? t('poolact.erase') : t('poolact.detach');
  await withAdminPassword({
    intro: erase ? t('poolact.erase_confirm', { name: titleOf(p) }) : t('poolact.detach_confirm', { name: titleOf(p) }), submit: label,
    run: async (pw) => {
      started();
      try {
        const o = { label: `${label}: ${titleOf(p)}`, timeout: SLOW };
        await call(() => (erase ? del(`${API}/${enc(p.name)}`, { confirm: titleOf(p), admin_password: pw }, o) : post(`${API}/${enc(p.name)}/detach`, { admin_password: pw }, o)));
        toast(erase ? t('poolact.erased', { name: titleOf(p) }) : t('poolact.detached', { name: titleOf(p) }), 'ok', { ms: 15000 });
      } finally {
        await store.refresh(['storage', 'disks', 'sharing']);
      }
      if (ctx.alive() && ctx.params.name === p.name) ctx.navigate('#/storage');
    },
  });
}

/** The actions of a storage for its header; `cur()` is its newest state. */
export function poolActions(ctx, p) {
  const key = `act:${p.name}`;
  const busy = inflight.has(key);
  const changing = Boolean(p.health && p.health.change);
  const cur = () => ((store.data('storage') || {}).pools || []).find((x) => x.name === p.name) || p;
  const off = !p.mounted ? t('poolact.no_away') : changing ? t('poolact.no_busy') : undefined;
  const mk = (id, label, fn, more = {}) => ({ label, testid: `pool-${id}`, busy, onClick: () => exclusive(key, (started) => fn(cur(), started)), ...more });
  return {
    change: mk('act-change', t('poolact.change'), changeWizard, { icon: 'drive', disabled: Boolean(off), title: off }),
    rest: [
      mk('act-rename', t('poolact.rename'), rename),
      mk('act-detach', t('poolact.detach'), (x, st) => leave(ctx, x, false, st), { disabled: Boolean(off), title: off }),
      mk('act-erase', t('poolact.erase'), (x, st) => leave(ctx, x, true, st), { kind: 'danger' }),
    ],
  };
}

// --- connecting ------------------------------------------------------------------------------

async function attach(ctx, f, started) {
  const pools = (store.data('storage') || {}).pools || [];
  const v = await formDialog({
    title: t('poolact.attach_title', { name: f.name }), testid: 'pool-attach', intro: t('poolact.attach_text'), submit: { label: t('common.continue') },
    fields: [{
      name: 'name', label: t('pool.name'), value: pools.some((p) => p.name === f.name) ? '' : f.name, hint: t('pool.name_hint'), attrs: { maxlength: 16 }, testid: 'attach-name',
      validate: (x) => (!NAME_RE.test(x.trim()) ? t('pool.bad_name') : pools.some((p) => p.name === x.trim()) ? t('pool.name_taken', { name: x.trim() }) : ''),
    }],
  });
  if (!v) return;
  const name = v.name.trim();
  await withAdminPassword({
    intro: t('poolact.attach_confirm', { name }), submit: t('poolact.attach'),
    run: async (pw) => {
      started();
      try {
        await call(() => post('/api/v1/storage/attach', { uuid: f.uuid, name, admin_password: pw }, { label: t('poolact.task_attach', { name }), timeout: SLOW }));
        toast(t('poolact.attached', { name: poolTitle(name) }), 'ok');
      } finally {
        await store.refresh(['storage', 'disks', 'sharing']);
      }
      if (ctx.alive() && !ctx.params.name) ctx.navigate(`#/storage/pool/${enc(name)}`);
    },
  });
}

/** Storages on the disks that are not connected: a panel, or nothing. */
export async function foundPanel(ctx) {
  let list = [];
  try {
    list = ((await get('/api/v1/storage/found', { timeout: 30000 })) || {}).pools || [];
  } catch { return null; } // an older or silent helper: nothing to offer
  if (!list.length) return null;
  return panel({ title: t('poolact.found'), testid: 'found-panel' },
    h('div.stack', list.map((f) => h('div.stack.tight', { 'data-testid': `found-${f.name}` },
      h('div.row', h('strong', f.name), h('span.faint', f.disks.map((d) => [d.model || shortDev(d.device), bytes(d.size)].join(' · ')).join(', ')), h('span.spacer'),
        f.problem ? null : button({ label: t('poolact.attach'), small: true, testid: `attach-${f.name}`, onClick: () => exclusive(`attach:${f.uuid}`, (st) => attach(ctx, f, st)) })),
      f.problem ? alert('warn', refusal(f.problem) || t('poolact.no_refused')) : null))),
    caption(t('poolact.found_text')));
}
