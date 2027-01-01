// SPDX-License-Identifier: MPL-2.0
// Media archives (DIST-023): disks of different sizes shown as one folder, the largest disk
// protects the others once a night. They are made in the window of storages; here are their
// page and their actions.

import { register } from '../actions.js';
import { ApiError, del, get, post } from '../api.js';
import { hrefOf } from '../objects.js';
import { levels, store } from '../store.js';
import {
  archiveWord, art, button, bytes, driveName, driveWord, facts, h, icon, kv, live, meter, num, obj, page, panel, points, say, t, table, tailOf, tn, toast, when, withMark,
} from '../ui.js';
import { foundRow, leavePage, nameOfBack, progress, renameWindow } from './pool-actions.js';
import {
  archiveHref, archives, ask, call, diskArt, diskRows, diskTitle, driveOf, drives, enc, exclusive, free, freeKey, onDisk, PARITY, refresh, SLOW, there, titleOf, waitDisk, wipeLine,
} from './storage-parts.js';

export { archiveHref } from './storage-parts.js';

const API = '/api/v1/storage/archives';
const urlOf = (a, tail = '') => `${API}/${enc(a.name)}${tail}`;
const folderOf = (a) => `/var/srv/media/${a.name}`;
const away = (a) => (a.disks || []).filter((d) => d.state === 'missing');
const usedOf = (a) => bytes(Math.max(0, a.size - a.free), { zero: true });

// --- windows ---------------------------------------------------------------------------------

/** One more disk, or a new one for the place of the lost. */
async function giveDisk(a, lost) {
  const limit = Math.max(...a.disks.filter((d) => d.slot === PARITY).map((d) => d.size));
  const picked = new Set();
  const why = (c) => (!lost && c.size > limit ? t('pools.too_large', { size: bytes(limit) }) : lost && c.size < lost.size ? t('pools.too_small', { size: bytes(lost.size) }) : '');
  const first = () => { const ok = free().filter((c) => !why(c)); if (!picked.size && ok.length === 1 && !ok[0].has_data && !ok[0].copies) picked.add(ok[0].id); };
  const list = () => free().filter((c) => picked.has(c.id));
  const title = lost ? t('pools.swap_title') : t('archive.add_title', { name: titleOf(a) });
  const pic = () => {
    const c = list()[0];
    const d = c && (drives().find((x) => x.id === c.id) || c);
    return h('div.swap', { 'aria-hidden': 'true' },
      h('figure', withMark(art.slot(), 'bad'), h('figcaption', h('b', t('pools.old_disk_gone')), h('small', bytes(lost.size)))),
      h(`span.way${c ? '.run' : ''}`),
      h('figure', d ? diskArt(d) : art.slot(), h('figcaption', h('b', d ? driveName(d) : t('pool.new_disk')), h('small', c ? `${bytes(c.size)}, ${onDisk(c)}` : t('pools.from_size', { size: bytes(lost.size) })))));
  };
  await ask({
    title, testid: 'archive-disk', ok: lost ? t('pools.swap') : t('pools.add'), watch: freeKey, waiting: t('pools.working'),
    idle: () => !free().length, chosen: () => list().length > 0, ready: () => list().length, erase: list,
    draw: (w) => {
      first();
      const rows = free().length ? h('div.st-group', { role: 'radiogroup', 'aria-label': t('pool.new_disk') }, diskRows({ list: free(), picked, why, testid: 'archive-disk', onChange: w.redraw })) : waitDisk(t('pools.insert_new'));
      return [lost ? pic() : null, rows, wipeLine(list()),
        lost ? points([['check', lost.slot === PARITY ? t('pools.parity_files_ok') : t('pools.others_open')], ['clock', t('pools.takes_hours')], ['info', lost.slot === PARITY ? t('pools.parity_counts') : t('pools.files_return')]])
          : points([['check', t('pools.room_at_once')], ['info', t('pools.disk_not_larger', { size: bytes(limit) })]])];
    },
    run: async (pw) => {
      const body = { disk: [...picked][0], ...(list().some((c) => c.copies) ? { erase_copies: true } : {}), admin_password: pw };
      try {
        await call(() => post(urlOf(a, lost ? '/replace' : '/add'), lost ? { ...body, slot: lost.slot } : body, { label: title, timeout: SLOW }));
        toast(lost ? t('archive.replace_started') : t('archive.added'), 'ok');
      } finally {
        await store.refresh(['storage', 'disks']);
      }
    },
  });
}

async function protect(a) {
  try {
    await call(() => post(urlOf(a, '/sync'), {}, { label: t('archive.sync') }));
    toast(t('archive.sync_started'), 'ok');
  } finally {
    await store.refresh(['storage', 'disks']);
  }
}

/** The files that are gone are not wanted back. */
const forget = (a) => ask({
  title: t('archive.forget_title'), testid: 'archive-forget-sure', danger: true, ok: t('archive.forget'),
  draw: () => h('p', t('archive.forget_text', { n: num(a.last.held) })),
  run: async (pw) => {
    try {
      await call(() => post(urlOf(a, '/sync'), { forget: true, admin_password: pw }, { label: t('archive.sync') }));
    } finally {
      await store.refresh(['storage', 'disks']);
    }
  },
});

async function leave(ctx, a, erase) {
  const name = titleOf(a);
  const label = erase ? t('pools.delete_archive') : t('poolact.detach');
  const ok = await ask({
    title: erase ? t('pools.delete_archive_title', { name }) : t('pools.detach_archive_title', { name }), testid: erase ? 'archive-erase' : 'archive-detach', danger: erase, ok: label, typed: erase ? name : undefined, waiting: t('pools.working'),
    draw: () => [h('p', erase ? (a.size ? t('pools.delete_text', { size: usedOf(a) }) : t('archive.erase_text')) : t('archive.detach_text')), points([['info', t('poolact.stops_media')]])],
    run: async (pw) => {
      const o = { label: `${label}: ${name}`, timeout: SLOW };
      try {
        await call(() => (erase ? del(urlOf(a), { confirm: name, admin_password: pw }, o) : post(urlOf(a, '/detach'), { admin_password: pw }, o)));
      } finally {
        await refresh();
      }
    },
  });
  if (!ok) return;
  toast(erase ? t('poolact.erased', { name }) : t('archive.detached', { name }), 'ok', { ms: 15000 });
  leavePage(ctx, archiveHref(a.name));
}

register('archive', (ctx, a) => {
  const lost = away(a);
  const busy = a.job ? t('archive.no_busy') : undefined;
  const wait = busy || (lost.length ? t('archive.no_disk_missing') : undefined);
  const act = (id, label, icon_, fn, more) => ({
    id, label, icon: icon_, testid: `archive-act-${id}`, run: () => exclusive(`archive:${a.name}`, () => fn(archives().find((x) => x.name === a.name) || a)), ...more,
  });
  return [
    [lost.length ? act('replace', t('archive.replace'), 'swap', (x) => giveDisk(x, away(x)[0]), { hint: t('pools.hint_files_back'), why: busy }) : act('sync', t('archive.sync'), 'shield', protect, { hint: t('pools.hint_sync'), why: wait }),
      act('add', t('archive.add'), 'add', (x) => giveDisk(x, null), { hint: free().length ? t('pools.hint_add') : t('pools.no_free_short'), why: wait })],
    [act('rename', t('poolact.rename'), 'edit', (x) => renameWindow(x, urlOf(x), folderOf(x), 'archive'))],
    [act('detach', t('poolact.detach'), 'eject', (x) => leave(ctx, x, false), { hint: t('pools.hint_detach_archive'), why: busy })],
    [act('erase', t('pools.delete_archive'), 'delete', (x) => leave(ctx, x, true), { danger: true, why: busy, hint: a.size ? t('pools.hint_delete', { size: usedOf(a) }) : undefined })],
  ];
});

// --- the page --------------------------------------------------------------------------------

const diskWord = (d) => ({ ok: t('pool.member_ok'), missing: t('pool.member_state_missing'), rebuilding: t('pool.member_state_rebuilding') })[d.state] || t('level.unknown');
const diskLevel = (d) => ({ ok: 'ok', missing: 'bad', rebuilding: 'busy' })[d.state] || 'unknown';
const nameOfSlot = (d) => { const x = driveOf(d.device); return x ? driveName(x) : t('pools.disk_gone'); };

/** Every disk in its place: the one that protects the others carries the shield. */
function shelf(a) {
  return h('ul.st-arch', { class: (a.disks || []).length > 4 ? 'many' : null }, [...(a.disks || [])].sort((x, y) => (y.slot === PARITY) - (x.slot === PARITY)).map((d) => {
    const x = driveOf(d.device);
    const guard = d.slot === PARITY;
    const word = guard ? t('pools.guards') : bytes(d.size);
    return h('li', { class: guard ? 'guard' : null }, x ? h('a', { href: hrefOf(`disk/${x.id}`), 'aria-label': `${diskTitle(x)}, ${word}` }, withMark(diskArt(x, { used: guard || !d.size ? 0 : 1 - d.free / d.size }), levels.drive(x) === 'ok' ? '' : levels.drive(x))) : withMark(art.slot(), 'bad'),
      guard && x ? icon('shield') : null, h('small', word));
  }));
}

function text(a) {
  const last = a.last || {};
  const lost = away(a);
  if (lost.length > 1) return t('archive.lost_many', { n: num(lost.length) });
  if (lost.length) return lost[0].slot === PARITY ? t('archive.lost_parity') : t('archive.lost_one');
  if (a.state === 'down') return t('archive.down');
  if (last.restore) return a.job ? t('archive.restoring') : t('archive.restore_waits');
  return t('pools.archive_says');
}
/** The button for an archive that has lost one disk. */
export const archiveSwap = (a, more) => {
  const lost = away(a);
  return !a.job && lost.length === 1 ? button({ label: t('archive.replace'), testid: `archive-replace-${a.name}`, onClick: () => exclusive(`archive:${a.name}`, () => giveDisk(a, lost[0])), ...more }) : null;
};

/** What the last nights left to tell, each with what to do. */
function notes(a) {
  const last = a.last || {};
  const out = [];
  const note = (title, body, go, bad, testid) => out.push(h('section.panel', { 'data-testid': testid }, h('div.hd', say(bad ? 'bad' : 'warn', title), h('span.spacer'), go), h('p.mut', body)));
  if (last.held && !last.restore) {
    note(tn('pools.held_title', last.held, { n: num(last.held) }), t('pools.held_text'), button({ label: t('archive.forget'), small: true, testid: 'archive-forget', disabled: Boolean(a.job), onClick: () => exclusive(`archive:${a.name}`, () => forget(a)) }), false, 'archive-held');
  }
  if (last.error) note(t('archive.state_failed'), t('archive.failed', { error: last.error }), a.job ? null : button({ label: t('common.retry'), small: true, testid: 'archive-again', onClick: () => exclusive(`archive:${a.name}`, () => protect(a)) }));
  if (last.lost) note(t('pools.lost_title'), t('archive.lost_files', { n: num(last.lost) }));
  if (last.broken) note(t('pools.broken_title'), t('archive.broken', { n: num(last.broken) }), null, true);
  else if (last.errors) note(t('pools.repaired_title'), t('archive.repaired', { n: num(last.errors) }));
  return out;
}

/** How full each disk is: a film lies on one of them whole. */
const fill = (a) => h('ul.st-fill', (a.disks || []).map((d) => {
  const x = driveOf(d.device);
  const guard = d.slot === PARITY;
  const used = d.size ? Math.max(0, d.size - d.free) : 0;
  const name = x ? diskTitle(x) : t('pools.disk_gone');
  return h('li', obj('disk', diskLevel(d), 'x24'), x ? h('a', { href: hrefOf(`disk/${x.id}`), title: name }, name) : h('span', name),
    guard ? h('span.mut', t('pools.guards_others')) : d.state === 'missing' ? h('span.mut', t('pool.member_state_missing')) : meter({ value: d.size ? used / d.size : 0, warnAt: 2, badAt: 2, label: t('pool.used_of', { name }) }),
    h('small', guard || d.state === 'missing' ? bytes(d.size) : t('pools.of', { used: bytes(used, { zero: true }), size: bytes(d.size) })));
}));

function overview(a) {
  const last = a.last || {};
  return [
    a.job ? panel({ title: archiveWord(a).split(' · ')[0], testid: 'archive-job' }, progress(t('archive.progress'), a.progress, 'archive-progress')) : null,
    notes(a),
    panel({ title: t('pools.on_disks'), testid: 'archive-summary' }, a.size ? h('p.mut', t('pools.archive_used', { used: usedOf(a), size: bytes(a.size) })) : null, fill(a)),
    panel({ title: t('pools.care') }, facts([
      ['shield', t('pools.protects_new'), last.last_sync ? t('pools.protects_when', { when: when(last.last_sync) }) : t('pools.protects_never')],
      ['shield-check', t('pools.checks'), last.last_check ? t('pools.checks_when', { when: when(last.last_check) }) : t('pools.checks_never')],
    ])),
  ];
}

const disksTable = (rows) => table({
  testid: 'archive-disks', label: t('pool.disks'),
  columns: [
    { key: 'drive', label: t('disk.model'), primary: true, render: nameOfSlot },
    { key: 'serial', label: t('disk.serial'), mono: true, opt: true, render: (d) => tailOf(driveOf(d.device)) || '—' },
    { key: 'role', label: t('archive.role'), render: (d) => (d.slot === PARITY ? t('archive.slot_parity') : t('archive.slot_files')) },
    { key: 'state', label: t('disk.state'), status: true, render: (d) => { const x = driveOf(d.device); const sick = x && d.state === 'ok' && levels.drive(x); return sick && !['ok', 'unknown'].includes(sick) ? say(sick, driveWord(x)) : say(diskLevel(d), diskWord(d)); } },
    { key: 'free', label: t('pool.free'), num: true, render: (d) => (d.slot === PARITY || d.state !== 'ok' ? '—' : bytes(d.free, { zero: true })) },
    { key: 'size', label: t('disk.size'), num: true, render: (d) => bytes(d.size) },
  ],
  rows, key: (d) => d.slot, obj: (d) => { const x = driveOf(d.device); return x ? `disk/${x.id}` : null; },
  href: (d) => { const x = driveOf(d.device); return x ? hrefOf(`disk/${x.id}`) : null; },
});

const details = (a) => panel({ title: t('pools.details'), testid: 'archive-kv-panel' }, kv([
  [t('pool.layout'), t('archive.title_one')], [t('disk.state'), archiveWord(a)], [t('pool.path'), folderOf(a), { mono: true }], [t('pools.short_name'), a.name, { mono: true }],
  [t('pools.space'), a.size ? bytes(a.size) : '—'], [t('pool.free'), a.size ? bytes(a.free, { zero: true }) : '—'],
  [t('archive.last_sync'), a.last?.last_sync ? when(a.last.last_sync) : t('archive.never')], [t('archive.last_check'), a.last?.last_check ? when(a.last.last_check) : t('archive.never')],
], { testid: 'archive-kv', two: true }), h('p.mut', t('archive.how')));

export async function view(main, ctx) {
  const { name } = ctx.params;
  const tab = ['disks', 'details'].includes(ctx.params.tab) ? ctx.params.tab : 'summary';
  const ref = `archive/${name}`;
  const find = () => archives().find((a) => a.name === name);
  if (!await there(main, ctx, { keys: ['storage', 'disks'], find, gone: t('archive.not_found', { name }) })) return;
  const body = page(main, {
    ctx, ref, keys: ['storage', 'disks'], active: tab, testid: 'archive-page',
    tabs: [{ id: 'summary', label: t('tab.summary') }, { id: 'disks', label: t('pool.disks'), count: find()?.disks?.length }, { id: 'details', label: t('pools.details') }],
    head: () => {
      const a = find();
      if (!a) return null;
      return { art: shelf(a), state: archiveWord(a), text: text(a), main: archiveSwap(a, { kind: 'primary' }), tech: a.size ? t('pools.tech_archive', { used: usedOf(a), size: bytes(a.size) }) : t('archive.title_one') };
    },
  });
  const rows = disksTable([]);
  body.append(live(ctx, ['storage', 'disks'], () => {
    const a = find();
    if (!a) return null;
    if (tab === 'disks') { rows.update(a.disks || []); return panel({ title: t('pool.disks'), testid: 'archive-disks-panel' }, rows); }
    return tab === 'details' ? details(a) : overview(a);
  }, { cls: 'st-body' }));
}

// --- connecting ------------------------------------------------------------------------------

async function attach(ctx, f) {
  const name = nameOfBack(f.name);
  const ok = await ask({
    title: t('archive.attach_title', { name: titleOf(f) }), testid: 'archive-attach', ok: t('poolact.attach'), waiting: t('pools.working'), ready: () => name.get(),
    draw: () => [h('p', t('archive.attach_text')), name.control],
    run: async (pw) => {
      if (!name.check()) throw Object.assign(new Error(), { quiet: true }); // said at the field
      try {
        await call(() => post(`${API}/attach`, { uuid: f.disks[0].uuid, name: name.get(), admin_password: pw }, { label: t('archive.attach_title', { name: name.get() }), timeout: SLOW }));
      } finally {
        await refresh();
      }
    },
  });
  if (!ok) return;
  toast(t('archive.attached', { name: name.get() }), 'ok');
  ctx.navigate(archiveHref(name.get()));
}

/** Archives that lie on the disks and are not connected. */
export async function foundArchives() {
  try { return (await get(`${API}/found`, { timeout: 30000 }))?.archives || []; } catch (e) {
    if (e instanceof ApiError && e.status === 401) throw e;
    return []; // an older or silent helper: nothing to offer
  }
}
export const archiveFoundRow = (ctx, f) => foundRow({
  name: titleOf(f), disks: f.disks.map((d) => bytes(d.size)).join(', '), testid: `found-archive-${f.name}`, problem: f.missing ? t('archive.found_many', { n: num(f.missing) }) : '',
  button: f.missing ? null : button({ label: t('poolact.attach'), small: true, testid: `attach-archive-${f.name}`, ariaLabel: t('archive.attach_title', { name: titleOf(f) }), onClick: () => exclusive(`attach:${f.disks[0].uuid}`, () => attach(ctx, f)) }),
});
