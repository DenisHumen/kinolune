// SPDX-License-Identifier: MPL-2.0
// The page of one storage: how full it is, what lies there, its disks, folders and earlier versions.

import { levelOf } from '../objects.js';
import { levels, store, tight } from '../store.js';
import {
  art, blank, button, bytes, driveName, driveWord, facts, h, kv, linkButton, live, num, page, panel, poolWord, say, shareTitle, t, table, tailOf, usage, when, sourceWord, nameCell,
} from '../ui.js';
import { spareRow } from './disk-actions.js';
import { createFolder } from './folders.js';
import { addItem, changeView, memberName, needsDisk, notNow, progress, swapItem, wornMembers } from './pool-actions.js';
import { contentsOf, keptContents, partsOf } from './storage-contents.js';
import { keyWaits, renewKey } from './storage-key.js';
import {
  disksOf, driveOf, enc, exclusive, free, goalOf, isArray, keeps, layoutLabel, poolHref, pools, shortDev, there, warnLine, wayName, wayText,
} from './storage-parts.js';

const members = (p) => p.health?.members || [];
const busyNow = (p) => ['rebuilding', 'checking', 'changing'].includes(p.health?.state);

/** The state of a storage for its head and its row: its own, or that of a disk in it that wears out. */
export function poolSay(p) {
  const own = levels.pool(p);
  if (own !== 'ok') return [own, poolWord(p)];
  const sick = wornMembers(p).map((m) => driveOf(m.device)).sort((a, b) => (levels.drive(b) === 'bad') - (levels.drive(a) === 'bad'))[0];
  const full = tight(store.health, `pool/${p.name}`);
  if (!sick && full) return [full, t('pools.tight')];
  return sick ? [levels.drive(sick), t(levels.drive(sick) === 'bad' ? 'trouble.disk_failing' : 'trouble.disk_wearing', { name: driveName(sick) })] : ['ok', poolWord(p)];
}

const PROBLEMS = (code) => ({ disk_missing: t('pool.problem_disk_missing'), two_same: t('pool.problem_two_same'), disk_older: t('pool.problem_disk_older'), refused: t('pool.problem_refused'), check_failed: t('pool.problem_check_failed') })[code];
function headText(p) {
  const hl = p.health;
  if (!hl) return t('pool.no_health');
  if (PROBLEMS(hl.problem)) return PROBLEMS(hl.problem);
  if (!p.mounted) return t('pool.not_mounted_text');
  if (hl.interrupted) return t('pool.replace_interrupted');
  if (needsDisk(p)) return free().length ? t('pools.degraded_text') : t('pools.degraded_wait');
  if (hl.change) return hl.change.error ? t('pools.stopped_text') : t('pools.changing_text');
  if (hl.state === 'rebuilding') return t('pools.rebuilding_text');
  if (hl.state === 'checking') return t('pool.checking_text');
  return tight(store.health, `pool/${p.name}`) ? t('pools.tight_text') : wayText(goalOf(p), members(p).length);
}

/** What else a person must know: each is a line with its sign. */
function notes(p) {
  const hl = p.health || {};
  const out = [];
  for (const d of hl.old_disks || []) out.push(t('pool.old_disk', { model: d.model || d.device, serial: d.serial || '—', size: bytes(d.size) }));
  if (hl.folder_away) out.push(t('pool.folder_away'));
  if (hl.read_only) out.push(needsDisk(p) ? t('pool.read_only') : t('pool.read_only_back'));
  if (hl.one_copy) out.push(t('pool.one_copy'));
  return out.length ? h('div.stack', { 'data-testid': 'pool-notes' }, out.map((x) => warnLine(x))) : null;
}

const used = (p) => Math.max(0, p.size - p.free);
/** Full and free alone: the line above has the numbers. */
export const plainRoom = (p) => h('div.st-plain', usage([[t('pool.used'), used(p)]], p.size));
/** The bar of a storage with what fills it, as far as the server has counted. */
export function room(p, c) {
  if (!p.mounted || !p.size) return null;
  const parts = partsOf(c).sort((a, b) => b.bytes - a.bytes).map((x) => [x.name, x.bytes]);
  const rest = used(p) - parts.reduce((n, x) => n + x[1], 0);
  if (!parts.length) return plainRoom(p);
  return usage([...parts, rest > p.size / 200 ? [t('pools.other'), rest] : null], p.size, p.free);
}

// --- tabs ------------------------------------------------------------------------------------

const tile = (href, pic, name, note) => h('li', h('a', { href }, pic, h('b', name), h('small', note)));
function lies(ctx, p, c) {
  if (c === undefined) return h('p.mut', { role: 'status' }, t('pools.counting'));
  if (!c || c.away) return h('p.mut', t('pools.not_counted'));
  const glyph = { media: 'movie', photos: 'photo', shares: '', backups: 'copy' };
  const href = { media: ctx.features.media ? '#/library' : '#/shares/Media', photos: '#/shares/Users', shares: poolHref(p.name, 'folders'), backups: '#/backups' };
  const make = store.get('sharing').enabled ? h('li', h('button.quiet', { type: 'button', 'data-testid': 'folder-tile', onclick: () => createFolder(ctx, p.name) }, art.folder([], 'add', 'off'), h('b', t('folder.create')), h('small', t('create.share_hint')))) : null;
  return h('ul.tiles', { 'data-testid': 'pool-lies' }, partsOf(c).map((x) => tile(href[x.id], art.folder([], glyph[x.id]), x.name, x.note)), make);
}

const copiesOf = (p) => (store.data('backups')?.targets || []).filter((b) => (b.sources || []).some((s) => s.startsWith(`${p.name}/`)));
const versionsOf = (p) => (store.data('snapshots')?.subvolumes || []).filter((s) => s.pool === p.name);

function care(ctx, p) {
  const rows = [];
  if (ctx.features.backups && store.data('snapshots')) {
    const n = versionsOf(p).reduce((a, s) => a + (s.snapshots || []).length, 0);
    rows.push(['history', t('folder.versions'), n ? t('pools.versions_have', { n: num(n) }) : t('pools.versions_none'), linkButton({ label: t('act.open'), href: poolHref(p.name, 'versions'), small: true })]);
  }
  if (ctx.features.backups && store.data('backups')) {
    const list = copiesOf(p);
    const last = list.map((b) => b.status?.success).filter(Boolean).sort().pop();
    rows.push(['copy', t('pools.backup'), list.length ? [list.map((b) => b.name).join(', '), last ? t('pools.backup_last', { when: when(last) }) : t('pools.backup_not_yet')].join('. ') : keeps(p) ? t('pools.backup_none') : t('pools.backup_none_single'),
      linkButton({ label: list.length ? t('act.open') : t('pools.set_up'), href: list.length === 1 ? `#/backups/to/${enc(list[0].id)}` : '#/backups', small: true })]);
  }
  if (p.encrypted) rows.push(['lock', t('pool.encryption'), t('pools.encrypted_text'), p.system ? null : button({ label: t('pools.key_renew'), small: true, testid: 'pool-key-new', held: keyWaits(p), onClick: () => exclusive(`act:${p.name}`, () => renewKey(p)) })]);
  else if (store.data('storage')?.can_encrypt) rows.push(['lock', t('pool.encryption'), t('pools.encrypt_off')]);
  if (p.system) rows.unshift(['hard-drive', t('pools.system_row'), t('pools.system_text')]);
  const spare = spareRow(p);
  if (spare) rows.unshift(spare);
  return rows.length ? panel({ title: t('pools.care') }, facts(rows)) : null;
}

function overview(ctx, p, c) {
  const hl = p.health;
  return [changeView(p), hl && hl.state === 'rebuilding' && !hl.change ? panel({ title: t('pool.rebuild_label'), testid: 'pool-rebuilding' }, progress(t('pools.rebuilding'), hl.rebuild, 'pool-rebuild')) : null, notes(p),
    p.mounted && p.size ? panel({ title: t('pools.space'), testid: `pool-health-${p.name}` }, h('p.mut', { 'data-testid': 'pool-used' }, t('pools.used_of', { used: bytes(used(p), { zero: true }), size: bytes(p.size) })), room(p, c)) : null,
    p.mounted ? panel({ title: t('pools.lies') }, lies(ctx, p, c)) : null, care(ctx, p)];
}

const memberWord = (m) => ({ ok: t('pool.member_ok'), failed: t('pool.member_state_failed'), missing: t('pool.member_state_missing'), rebuilding: t('pool.member_state_rebuilding'), spare: t('pool.member_state_spare') })[m.state] || t('level.unknown');
const memberLevel = (m) => ({ ok: 'ok', failed: 'bad', missing: 'bad', rebuilding: 'busy', spare: 'off' })[m.state] || 'unknown';
function memberSay(m) {
  const d = driveOf(m.device);
  const own = d && m.state === 'ok' ? levelOf(`disk/${d.id}`) : 'ok';
  return own === 'ok' || own === 'unknown' ? say(memberLevel(m), memberWord(m)) : say(own, driveWord(d));
}
const membersTable = () => table({
  testid: 'pool-members', label: t('pool.disks'),
  columns: [
    { key: 'name', label: t('disk.model'), primary: true, render: (m) => { const d = driveOf(m.device); return nameCell({ name: d ? driveName(d) : memberName(m), note: d ? [d.bay ? t('disk.bay_n', { n: d.bay }) : '', tailOf(d) && `…${tailOf(d)}`, shortDev(m.device)].filter(Boolean).join(', ') : m.devid ? t('pool.disk_id', { id: m.devid }) : '', sign: 'disk', level: memberLevel(m), href: d ? `#/storage/drive/${enc(d.id)}` : undefined }); } },
    { key: 'state', label: t('disk.state'), status: true, render: memberSay },
    { key: 'errors', label: t('pools.errors'), num: true, opt: true, render: (m) => (m.errors ? num(m.errors) : t('pools.no_errors')) },
    { key: 'size', label: t('disk.size'), num: true, render: (m) => bytes(driveOf(m.device)?.size) },
  ],
  rows: [], key: (m) => `${m.devid || 0}:${m.device || ''}:${m.state}`, obj: (m) => { const d = driveOf(m.device); return d ? `disk/${d.id}` : null; },
  href: (m) => { const d = driveOf(m.device); return d ? `#/storage/drive/${enc(d.id)}` : null; }, empty: t('pool.no_members'),
});

const foldersOf = (p) => (store.data('sharing')?.shares || []).filter((s) => s.folder?.pool === p.name);
const foldersTable = () => table({
  testid: 'pool-folders', label: t('tree.shares'), key: (s) => s.name, obj: (s) => `share/${s.name}`, href: (s) => `#/shares/${enc(s.name)}`, rows: [],
  columns: [
    { key: 'name', label: t('folder.name'), primary: true, render: (s) => nameCell({ name: shareTitle(s.name), sign: 'folder', level: levelOf(`share/${s.name}`), href: `#/shares/${enc(s.name)}` }) },
    { key: 'who', label: t('tab.access'), render: (s) => ({ write: t('folder.write'), read: t('folder.read'), none: t('folder.access_some') })[s.folder.everyone] || '—' },
    { key: 'trash', label: t('folder.trash'), opt: true, render: (s) => (s.folder.trash ? t('folder.on') : t('folder.off')) },
    { key: 'versions', label: t('folder.versions'), opt: true, render: (s) => (s.folder.versions ? t('folder.on') : t('folder.off')) },
  ],
});

const versionsTable = () => table({
  testid: 'pool-versions', label: t('folder.versions'), rows: [], key: (s) => s.subvolume, obj: (s) => `versions/${s.pool}/${s.subvolume}`, href: (s) => `#/backups/versions/${enc(s.pool)}/${enc(s.subvolume)}`,
  columns: [
    { key: 'name', label: t('pools.of_what'), primary: true, render: (s) => nameCell({ name: sourceWord(`${s.pool}/${s.subvolume}`), sign: 'backup', href: `#/backups/versions/${enc(s.pool)}/${enc(s.subvolume)}` }) },
    { key: 'state', label: t('disk.state'), status: true, render: (s) => (s.paused ? say('bad', t('pools.versions_paused')) : s.policy.enabled ? say('ok', t('folder.on')) : say('off', t('folder.off'))) },
    { key: 'n', label: t('pools.versions_n'), num: true, render: (s) => num((s.snapshots || []).length) },
    { key: 'last', label: t('pools.versions_last'), render: (s) => { const x = (s.snapshots || []).map((v) => v.time).sort().pop(); return x ? when(x) : '—'; } },
  ],
});

const details = (p) => panel({ title: t('pools.details'), testid: 'pool-kv-panel' }, kv([
  [t('pool.layout'), layoutLabel(p.layout)], [t('pools.layout_exact'), p.layout || '—', { mono: true }], [t('disk.state'), poolWord(p)], [t('pools.how_keep_short'), wayName(goalOf(p))],
  [t('pool.path'), p.mounted ? `/var/srv/pools/${p.name}` : '—', { mono: p.mounted }], [t('pools.short_name'), p.name, { mono: true }],
  [t('disk.size'), bytes(p.size)], [t('pool.free'), p.mounted && p.size ? bytes(p.free, { zero: true }) : '—'],
  [t('pool.encryption'), p.encrypted ? t('pool.encrypted') : t('folder.off')], p.uuid ? [t('pools.id'), p.uuid, { mono: true }] : null,
], { testid: 'pool-kv', two: true }));

// --- the page --------------------------------------------------------------------------------

function mainButton(ctx, p) {
  const worn = wornMembers(p).filter((m) => m.devid)[0];
  const go = (x, label) => button({ label: label || x.label, kind: 'primary', testid: `${x.testid}-main`, held: x.why, onClick: x.run });
  if (needsDisk(p)) return p.health.change || p.health.state === 'rebuilding' ? null : go(swapItem(p));
  if (worn && !isArray(p) && !notNow(p)) return go(swapItem(p, worn.devid));
  // A full storage needs room, not one more folder.
  if (tight(store.health, `pool/${p.name}`) && !notNow(p)) {
    const add = addItem(p);
    if (free().length && !add.why) return go(add);
    return store.features.files ? linkButton({ label: t('pools.tight_files'), href: '#/files', kind: 'primary', testid: 'pool-files-main' }) : null;
  }
  return p.mounted && !busyNow(p) && store.get('sharing').enabled ? button({ label: t('folder.create'), kind: 'primary', testid: 'pool-folder-main', onClick: () => createFolder(ctx, p.name) }) : null;
}

export async function pool(main, ctx) {
  const { name } = ctx.params;
  const find = () => pools().find((p) => p.name === name);
  if (!await there(main, ctx, { keys: ['storage', 'disks'], find, gone: t('pool.not_found', { name }) })) return;
  const sharing = store.get('sharing').enabled;
  const tab = ['members', sharing ? 'folders' : '', ctx.features.backups ? 'versions' : '', 'details'].filter(Boolean).includes(ctx.params.tab) ? ctx.params.tab : 'summary';
  const p0 = find();
  const body = page(main, {
    ctx, ref: `pool/${name}`, keys: ['storage', 'disks', 'notices'], active: tab, testid: 'pool-page', wide: members(p0).length > 3,
    tabs: [{ id: 'summary', label: t('tab.summary') }, { id: 'members', label: t('pool.disks'), count: members(p0).length || null },
      sharing ? { id: 'folders', label: t('pools.folders'), count: foldersOf(p0).length || null } : null, ctx.features.backups ? { id: 'versions', label: t('pools.versions') } : null, { id: 'details', label: t('pools.details') }],
    head: () => {
      const p = find();
      if (!p) return null;
      const [level, state] = poolSay(p);
      return { art: disksOf(`pool/${name}`, 8), level, state, text: headText(p), main: mainButton(ctx, p), tech: [p.size ? bytes(p.size) : '', layoutLabel(p.layout), p.encrypted ? t('pools.encrypted_short') : ''].filter(Boolean).join(', ') };
    },
  });

  if (tab === 'members') {
    const tbl = membersTable();
    body.append(live(ctx, ['storage', 'disks'], () => { const p = find(); if (p) tbl.update(members(p)); return tbl; }));
  } else if (tab === 'folders') {
    const tbl = foldersTable();
    body.append(live(ctx, ['sharing', 'storage'], () => {
      const p = find();
      const list = p ? foldersOf(p) : [];
      if (!list.length) return blank({ art: art.folder([]), title: t('pools.no_folders'), text: t('pools.no_folders_text'), action: p?.mounted ? button({ label: t('folder.create'), testid: 'folder-create', onClick: () => createFolder(ctx, name) }) : null });
      tbl.update(list);
      return tbl;
    }));
  } else if (tab === 'versions') {
    const tbl = versionsTable();
    body.append(live(ctx, ['snapshots', 'storage'], () => {
      const list = pools().some((p) => p.name === name) ? versionsOf({ name }) : [];
      if (!list.length) return blank({ art: art.folder([], 'history', 'off'), title: t('pools.no_versions'), text: t('pools.no_versions_text') });
      tbl.update(list);
      return [h('p.mut', t('pools.versions_text')), tbl];
    }));
  } else if (tab === 'details') {
    body.append(live(ctx, ['storage'], () => { const p = find(); return p ? details(p) : null; }));
  } else {
    let c = keptContents(name) || undefined;
    body.append(live(ctx, ['storage', 'disks', 'sharing', 'snapshots', 'backups'], () => { const p = find(); return p ? overview(ctx, p, c) : null; }, { cls: 'st-body' }));
    if (!c && p0.mounted) contentsOf(name).then((x) => { c = x; if (ctx.alive()) store.touch(['storage']); }, () => {});
  }
}
