// SPDX-License-Identifier: MPL-2.0
// Media archives (DIST-023): disks of different sizes shown as one folder,
// the largest disk protects the others once a night. They are made in the
// wizard of storages; here are their list, their page and their actions.

import { ApiError, del, get, post, put } from '../api.js';
import { levels, store } from '../store.js';
import {
  alert, archiveWord, button, bytes, caption, confirmDialog, dialog, driveName, empty, errorBox, formDialog, h, kv, linkButton, meter, num, panel,
  percent, status, t, table, time, tn, toast, uid, when,
} from '../ui.js';
import { call, refusal } from './pool-actions.js';
import { askCopies, candHint, choice, driveOf, exclusive, inflight, liveHeader, NAME_RE, ready, retry, shortDev, slot, staleNote, withAdminPassword } from './storage.js';

const enc = encodeURIComponent;
const API = '/api/v1/storage/archives';
const SLOW = 7 * 60 * 1000;
const PARITY = 'parity';
export const archiveHref = (name) => `#/storage/archive/${enc(name)}`;
const titleOf = (a) => a.title || a.name;
const list = () => (store.data('storage') || {}).archives || [];
const free = () => (store.data('storage') || {}).disks || [];
const away = (a) => (a.disks || []).filter((d) => d.state === 'missing');
const refresh = () => store.refresh(['storage', 'disks']);

function usedCell(a) {
  if (!a.size) return '—';
  const used = Math.max(0, a.size - a.free) / a.size;
  const m = meter({ value: used, label: t('pool.used_of', { name: titleOf(a) }), valuetext: t('pool.used_text', { p: percent(used), free: bytes(a.free, { zero: true }) }) });
  m.style.width = '96px';
  return h('span.row', m, h('span.num', percent(used)));
}

/** The archives in the list of storages. */
export function archivesTable(rows) {
  return table({
    testid: 'archives', label: t('archive.title'),
    columns: [
      { key: 'name', label: t('pool.name'), sortable: true, value: titleOf, render: titleOf },
      { key: 'disks', label: t('pool.disks'), num: true, opt: true, render: (a) => num((a.disks || []).length) },
      { key: 'state', label: t('disk.state'), status: true, render: (a) => status(levels.archive(a), archiveWord(a)) },
      { key: 'used', label: t('pool.used'), opt: true, render: usedCell },
      { key: 'free', label: t('pool.free'), num: true, sortable: true, value: (a) => Number(a.free) || 0, render: (a) => (a.size ? bytes(a.free, { zero: true }) : '—') },
      { key: 'size', label: t('disk.size'), num: true, sortable: true, value: (a) => Number(a.size) || 0, render: (a) => (a.size ? bytes(a.size) : '—') },
    ],
    rows, key: (a) => a.name, href: (a) => archiveHref(a.name),
  });
}

// --- actions ---------------------------------------------------------------------------------

/** Asks for a free disk: one more, or for the slot `lost`. */
async function giveDisk(a, lost, started) {
  const cands = free();
  if (!cands.length) { toast(t('archive.need_disk'), 'info'); return; }
  const limit = Math.max(...a.disks.filter((d) => d.slot === PARITY).map((d) => d.size));
  let picked = cands.length === 1 && !cands[0].copies ? cands[0].id : null;
  const errEl = h('div.field-err', { role: 'alert', hidden: true });
  const head = uid('ah');
  const group = uid('ad');
  const pick = h('div.stack.tight', { role: 'radiogroup', 'aria-labelledby': head },
    cands.map((d) => choice({
      type: 'radio', name: group, value: d.id, checked: d.id === picked, label: d.model || d.id, hint: candHint(d), testid: `archive-disk-${d.id}`,
      onChange: (on) => { if (on) { picked = d.id; errEl.hidden = true; } },
    })));
  const text = !lost ? t('archive.add_text', { size: bytes(limit) }) : lost.slot === PARITY ? t('archive.replace_parity_text') : t('archive.replace_text');
  const title = lost ? t('archive.replace_title', { name: titleOf(a) }) : t('archive.add_title', { name: titleOf(a) });
  const ok = await dialog({
    title, testid: 'archive-disk', wide: true,
    body: h('div.stack', h('p', text), h('h3', { id: head }, t('pool.new_disk')), pick, alert('warn', t('pool.replace_erase')), errEl),
    buttons: [
      { label: t('common.cancel'), value: null },
      {
        label: t('common.continue'), kind: 'primary', testid: 'confirm',
        onClick: () => { errEl.textContent = picked ? '' : t('pool.pick_one'); errEl.hidden = Boolean(picked); return Boolean(picked); },
      },
    ],
  });
  if (!ok || !picked) return;
  const d = cands.find((x) => x.id === picked) || {};
  const copies = await askCopies([d]);
  if (!copies) return;
  await withAdminPassword({
    intro: t('pool.replace_confirm', { disk: d.model || shortDev(d.device) }), submit: lost ? t('archive.replace') : t('archive.add'),
    run: async (pw) => {
      started();
      try {
        const body = { disk: picked, ...copies, admin_password: pw };
        await call(() => post(`${API}/${enc(a.name)}/${lost ? 'replace' : 'add'}`, lost ? { ...body, slot: lost.slot } : body, { label: title, timeout: SLOW }));
        toast(lost ? t('archive.replace_started') : t('archive.added'), 'ok');
      } finally {
        await refresh();
      }
    },
  });
}

async function protect(a) {
  try {
    await call(() => post(`${API}/${enc(a.name)}/sync`, {}, { label: t('archive.sync') }));
    toast(t('archive.sync_started'), 'ok');
  } finally {
    await refresh();
  }
}

/** The files that are gone are not wanted back. */
async function forget(a) {
  const ok = await confirmDialog({
    title: t('archive.forget_title'), text: t('archive.forget_text', { n: num(a.last.held) }), ok: t('common.continue'), danger: true, testid: 'archive-forget-sure',
  });
  if (!ok) return;
  await withAdminPassword({
    intro: t('archive.forget_confirm', { name: titleOf(a) }), submit: t('archive.forget'),
    run: async (pw) => {
      try {
        await call(() => post(`${API}/${enc(a.name)}/sync`, { forget: true, admin_password: pw }, { label: t('archive.sync') }));
      } finally {
        await refresh();
      }
    },
  });
}

function rename(a) {
  return formDialog({
    title: t('poolact.rename'), testid: 'archive-rename', submit: { label: t('common.save') },
    fields: [{ name: 'title', label: t('poolact.title'), value: titleOf(a), hint: t('poolact.title_hint', { path: `/var/srv/media/${a.name}` }), attrs: { maxlength: 40 }, testid: 'archive-title' }],
    onSubmit: async (v) => {
      const title = v.title.trim();
      await call(() => put(`${API}/${enc(a.name)}`, { title: title === a.name ? '' : title }, { label: t('poolact.rename') }));
      await store.refresh(['storage']);
      return true;
    },
  });
}

async function leave(ctx, a, erase, started) {
  const ok = await confirmDialog({
    title: erase ? t('archive.erase_title', { name: titleOf(a) }) : t('archive.detach_title', { name: titleOf(a) }),
    testid: erase ? 'archive-erase' : 'archive-detach', danger: erase, ok: t('common.continue'),
    text: erase ? t('archive.erase_text') : t('archive.detach_text'),
    extra: h('div.stack', a.size ? h('p', t('archive.on_it', { size: bytes(Math.max(0, a.size - a.free), { zero: true }) })) : null, caption(t('poolact.stops_media'))),
    typeToConfirm: erase ? titleOf(a) : undefined,
  });
  if (!ok) return;
  const label = erase ? t('poolact.erase') : t('poolact.detach');
  await withAdminPassword({
    intro: erase ? t('archive.erase_confirm', { name: titleOf(a) }) : t('archive.detach_confirm', { name: titleOf(a) }), submit: label,
    run: async (pw) => {
      started();
      try {
        const o = { label: `${label}: ${titleOf(a)}`, timeout: SLOW };
        await call(() => (erase ? del(`${API}/${enc(a.name)}`, { confirm: titleOf(a), admin_password: pw }, o) : post(`${API}/${enc(a.name)}/detach`, { admin_password: pw }, o)));
        toast(erase ? t('poolact.erased', { name: titleOf(a) }) : t('archive.detached', { name: titleOf(a) }), 'ok', { ms: 15000 });
      } finally {
        await store.refresh(['storage', 'disks', 'sharing']);
      }
      if (ctx.alive() && ctx.params.name === a.name) ctx.navigate('#/storage');
    },
  });
}

function headActions(ctx, a) {
  const key = `archive:${a.name}`;
  const busy = inflight.has(key);
  const cur = () => list().find((x) => x.name === a.name) || a;
  const lost = away(a);
  const wait = a.job ? t('archive.no_busy') : lost.length ? t('archive.no_disk_missing') : undefined;
  const none = free().length ? undefined : t('archive.need_disk');
  const mk = (id, label, fn, more = {}) => ({ label, testid: `archive-act-${id}`, busy, onClick: () => exclusive(key, (started) => fn(cur(), started)), ...more });
  const off = (why) => ({ disabled: Boolean(why), title: why });
  const replace = mk('replace', t('archive.replace'), (x, st) => giveDisk(x, away(x)[0], st),
    { kind: 'danger', icon: 'drive', ...off(!lost.length ? t('pool.replace_not_needed') : a.job ? t('archive.no_busy') : none) });
  const add = mk('add', t('archive.add'), (x, st) => giveDisk(x, null, st), { icon: 'plus', ...off(wait || none) });
  const rest = [
    mk('sync', t('archive.sync'), protect, off(wait)),
    mk('rename', t('poolact.rename'), rename),
    mk('detach', t('poolact.detach'), (x, st) => leave(ctx, x, false, st), off(a.job ? t('archive.no_busy') : undefined)),
    mk('erase', t('poolact.erase'), (x, st) => leave(ctx, x, true, st), { kind: 'danger', ...off(a.job ? t('archive.no_busy') : undefined) }),
  ];
  return lost.length ? [replace, add, ...rest] : [add, ...rest];
}

// --- the page --------------------------------------------------------------------------------

const slotWord = (s) => (s === PARITY ? t('archive.slot_parity') : t('archive.slot_files'));
const diskWord = (d) => ({ ok: t('pool.member_ok'), missing: t('pool.member_state_missing'), rebuilding: t('pool.member_state_rebuilding') })[d.state] || t('level.unknown');
const diskLevel = (d) => ({ ok: 'ok', missing: 'bad', rebuilding: 'warn' })[d.state] || 'unknown';

function notes(a) {
  const last = a.last || {};
  const lost = away(a);
  const out = [];
  if (lost.length > 1) out.push(alert('bad', t('archive.lost_many', { n: num(lost.length) })));
  else if (lost.length) out.push(alert('bad', h('p', lost[0].slot === PARITY ? t('archive.lost_parity') : t('archive.lost_one')), free().length ? null : h('p', t('archive.need_disk'))));
  else if (a.state === 'down') out.push(alert('bad', t('archive.down')));
  if (last.restore && !lost.length) out.push(alert('warn', a.job ? t('archive.restoring') : t('archive.restore_waits')));
  if (last.held && !last.restore) {
    out.push(alert('warn', h('div.stack.tight', h('p', t('archive.held', { n: num(last.held) })),
      h('div.row', button({ label: t('archive.forget'), small: true, testid: 'archive-forget', disabled: Boolean(a.job), onClick: () => exclusive(`archive:${a.name}`, () => forget(a)) })))));
  }
  if (last.error) out.push(alert('warn', t('archive.failed', { error: last.error })));
  if (last.lost) out.push(alert('warn', t('archive.lost_files', { n: num(last.lost) })));
  if (last.broken) out.push(alert('bad', t('archive.broken', { n: num(last.broken) })));
  else if (last.errors) out.push(alert('warn', t('archive.repaired', { n: num(last.errors) })));
  return out;
}

function summary(a) {
  const last = a.last || {};
  const used = a.size ? Math.max(0, a.size - a.free) / a.size : null;
  const usedNode = used === null ? '—' : h('div.stack.tight',
    meter({ value: used, label: t('pool.used_of', { name: titleOf(a) }), valuetext: t('pool.used_text', { p: percent(used), free: bytes(a.free, { zero: true }) }), testid: 'archive-used' }),
    h('span.num', t('pool.used_line', { used: bytes(a.size - a.free, { zero: true }), size: bytes(a.size), p: percent(used) })));
  const job = a.job && a.progress >= 0 ? h('div.stack.tight',
    meter({ value: a.progress, warnAt: 2, badAt: 2, label: archiveWord(a), valuetext: percent(a.progress), testid: 'archive-progress' }), h('span.num', percent(a.progress))) : null;
  return h('div.stack', notes(a),
    panel({ title: t('tab.summary'), testid: 'archive-summary' },
      kv([
        [t('disk.state'), status(levels.archive(a), archiveWord(a))],
        job ? [t('archive.progress'), job] : null,
        [t('disk.size'), a.size ? bytes(a.size) : '—'],
        [t('pool.used'), usedNode],
        [t('pool.free'), a.size ? bytes(a.free, { zero: true }) : '—'],
        [t('archive.last_sync'), last.last_sync ? when(last.last_sync) : t('archive.never')],
        [t('archive.last_check'), last.last_check ? when(last.last_check) : t('archive.never')],
        [t('pool.path'), `/var/srv/media/${a.name}`, { mono: true }],
      ], { testid: 'archive-kv' }),
      caption(t('archive.how'))));
}

function disksTable(rows) {
  const drives = () => ((store.data('disks') || {}).drives) || [];
  return table({
    testid: 'archive-disks', label: t('pool.disks'),
    columns: [
      { key: 'drive', label: t('disk.model'), render: (d) => { const x = driveOf(d.device, drives()); return x ? driveName(x) : t('pool.unknown_disk'); } },
      { key: 'role', label: t('archive.role'), render: (d) => slotWord(d.slot) },
      { key: 'device', label: t('disk.device'), mono: true, opt: true, render: (d) => shortDev(d.device) || '—' },
      { key: 'state', label: t('disk.state'), status: true, render: (d) => status(diskLevel(d), diskWord(d)) },
      { key: 'free', label: t('pool.free'), num: true, render: (d) => (d.slot === PARITY || d.state !== 'ok' ? '—' : bytes(d.free, { zero: true })) },
      { key: 'size', label: t('disk.size'), num: true, render: (d) => bytes(d.size) },
    ],
    rows, key: (d) => d.slot,
    href: (d) => { const x = driveOf(d.device, drives()); return x ? `#/storage/drive/${enc(x.id)}` : null; },
  });
}

export async function view(main, ctx) {
  const name = ctx.params.name;
  await ready(ctx, ['storage', 'disks']);
  if (!ctx.alive()) return;
  const setHead = liveHeader(main, ctx);
  const content = h('div.content');
  const stale = slot(content);
  const top = slot(content);
  const disks = slot(content);
  ctx.watch(['storage', 'disks'], (s) => {
    const st = s.get('storage');
    const a = list().find((x) => x.name === name) || null;
    setHead({
      level: a ? levels.archive(a) : 'unknown', levelLabel: a ? archiveWord(a) : t('level.unknown'), name: a ? titleOf(a) : name,
      fact: a ? [t('archive.title_one'), a.size ? t('pool.usage', { free: bytes(a.free, { zero: true }), size: bytes(a.size) }) : null].filter(Boolean).join(' · ') : '',
      actions: a ? headActions(ctx, a) : [],
    });
    const note = staleNote(s, ['storage']);
    stale(note ? note.key : null, note && note.node);
    if (!a) {
      disks(null);
      if (!st.data && st.error) top(`err:${st.error.code}`, () => panel({ title: t('archive.title_one') }, errorBox(st.error, retry('storage'))));
      else {
        top('missing', () => panel({ title: t('archive.title_one') },
          empty(t('archive.not_found', { name }), linkButton({ label: t('storage.back_to_storage'), href: '#/storage', icon: 'back' }))));
      }
      return;
    }
    top(`summary:${JSON.stringify(a)}:${free().length}`, () => summary(a));
    const rows = a.disks || [];
    disks('table', () => { const tb = disksTable(rows); const p = panel({ title: t('pool.disks'), testid: 'archive-disks-panel' }, tb); p.tbl = tb; return p; }, (n) => n.tbl.update(rows));
  });
  main.append(content);
}

// --- connecting ------------------------------------------------------------------------------

async function attach(ctx, f, started) {
  const taken = [...list(), ...((store.data('storage') || {}).pools || [])].map((x) => x.name);
  const v = await formDialog({
    title: t('archive.attach_title', { name: titleOf(f) }), testid: 'archive-attach', intro: t('archive.attach_text'), submit: { label: t('common.continue') },
    fields: [{
      name: 'name', label: t('pool.name'), value: taken.includes(f.name) ? '' : f.name, hint: t('pool.name_hint'), attrs: { maxlength: 16 }, testid: 'attach-name',
      validate: (x) => (!NAME_RE.test(x.trim()) ? t('pool.bad_name') : taken.includes(x.trim()) ? t('pool.name_taken', { name: x.trim() }) : ''),
    }],
  });
  if (!v) return;
  const name = v.name.trim();
  await withAdminPassword({
    intro: t('archive.attach_confirm', { name }), submit: t('poolact.attach'),
    run: async (pw) => {
      started();
      try {
        await call(() => post(`${API}/attach`, { uuid: f.disks[0].uuid, name, admin_password: pw }, { label: t('archive.attach_title', { name }), timeout: SLOW }));
        toast(t('archive.attached', { name }), 'ok');
      } finally {
        await store.refresh(['storage', 'disks', 'sharing']);
      }
      if (ctx.alive() && !ctx.params.name) ctx.navigate(archiveHref(name));
    },
  });
}

/** Archives on the disks that are not connected: a panel, or nothing. */
export async function foundArchives(ctx) {
  let found = [];
  try {
    found = ((await get(`${API}/found`, { timeout: 30000 })) || {}).archives || [];
  } catch (e) {
    if (e instanceof ApiError && e.status === 401) throw e;
    return null; // an older or silent helper: nothing to offer
  }
  if (!found.length) return null;
  return panel({ title: t('archive.found'), testid: 'found-archives' },
    h('div.stack', found.map((f) => h('div.stack.tight', { 'data-testid': `found-archive-${f.name}` },
      h('div.row', h('strong', titleOf(f)), h('span.faint', f.disks.map((d) => bytes(d.size)).join(', ')), h('span.spacer'),
        f.missing ? null : button({ label: t('poolact.attach'), small: true, testid: `attach-archive-${f.name}`, onClick: () => exclusive(`attach:${f.disks[0].uuid}`, (st) => attach(ctx, f, st)) })),
      f.missing ? alert('warn', t('archive.found_many', { n: num(f.missing) })) : null))),
    caption(t('archive.found_text')));
}

// --- the wizard ------------------------------------------------------------------------------

/** What the wizard of storages says about an archive of the picked disks. */
export function planView(p, disks) {
  const d = disks.find((x) => x.id === p.parity) || {};
  return h('div.stack.tight', kv([
    [t('pool.capacity'), bytes(p.capacity)],
    [t('pool.tolerates'), tn('pool.tolerates_count', 1)],
    [t('archive.slot_parity'), [d.model || shortDev(d.device), d.size ? bytes(d.size) : null].filter(Boolean).join(' · ')],
  ], { testid: 'pool-plan-kv' }), caption(t('archive.how')));
}
export const planRefusal = (e) => refusal(e.message);
