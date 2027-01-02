// SPDX-License-Identifier: MPL-2.0
// The page of one disk: where it stands, its health, its parts.

import { register } from '../actions.js';
import { post } from '../api.js';
import { looseKind, looseWord, membersOf } from '../case.js';
import { hrefOf, nameOf } from '../objects.js';
import { levels, store } from '../store.js';
import {
  button, bytes, confirmDialog, driveName, driveWord, facts, h, kv, live, num, page, panel, say, t, table, tailOf, tn, toast,
} from '../ui.js';
import { checking, eraseAction, erasing, lastCheck, lookActions, spareAction, workBox } from './disk-actions.js';
import { addDisk, needsDisk, notNow, swapItem, takeDisk } from './pool-actions.js';
import { createPool } from './storage-create.js';
import { disksOf, archives, bytesOf, diskArt, driveOf, drives, enc, exclusive, free, goalOf, guardText, isArray, keeps, PARITY, pools, shortDev, there, titleOf, warnLine, wayText } from './storage-parts.js';

export const driveHref = (id, tab) => `#/storage/drive/${enc(id)}${tab ? `/${tab}` : ''}`;

/** The storage this disk stands in: { ref, p, m } or null. */
export function homeOf(d) {
  for (const p of pools()) {
    const m = (p.health?.members || []).find((x) => driveOf(x.device, [d]));
    if (m || (p.uuid && (d.blocks || []).some((b) => b.uuid === p.uuid))) return { ref: `pool/${p.name}`, p, m };
  }
  for (const a of archives()) {
    const m = (a.disks || []).find((x) => driveOf(x.device, [d]));
    if (m) return { ref: `archive/${a.name}`, a, m };
  }
  return null;
}
const isFree = (d) => free().some((c) => c.id === d.id);
/** Storages this free disk may go into now. */
const takers = () => pools().filter((p) => !notNow(p));
export const waiting = () => pools().filter((p) => needsDisk(p) && !p.health.change && p.health.state !== 'rebuilding');

register('disk', (ctx, d) => {
  const at = homeOf(d);
  const act = (id, label, icon, run, more) => ({ id, label, icon, run, testid: `disk-act-${id}`, ...more });
  if (at?.p) {
    const { p, m } = at;
    const why = notNow(p);
    const guarded = (fn) => () => exclusive(`act:${p.name}`, fn);
    return [
      [!d.system && (!isArray(p) || needsDisk(p)) ? { ...swapItem(p, m?.devid), testid: 'disk-act-replace' } : null],
      lookActions(d),
      [m?.devid ? act('out', t('pools.take_out'), 'eject', guarded(() => takeDisk(p, m.devid)), { hint: t('pools.hint_take'), why: why || (isArray(p) ? t('poolact.no_parity_remove') : p.health.members.length < 2 ? t('pools.only_disk') : undefined) }) : null, eraseAction(d, true)],
    ];
  }
  if (at || d.system || !isFree(d)) return [lookActions(d), at || d.system ? null : [eraseAction(d)]].filter(Boolean);
  return [
    [...waiting().slice(0, 2).map((p) => ({ ...swapItem(p), id: `replace-${p.name}`, label: t('pools.put_instead', { name: titleOf(p) }), testid: undefined })),
      ...takers().slice(0, 4).map((p) => act(`add-${p.name}`, t('pools.add_to', { name: titleOf(p) }), 'add', () => exclusive(`act:${p.name}`, () => addDisk(p, [d.id])), { hint: t('pools.hint_add') }))],
    [act('create', t('pool.create'), 'hard-drive', () => createPool(ctx, { only: [d.id] }), { hint: t('create.storage_hint') }), spareAction(d)],
    lookActions(d),
    [eraseAction(d)],
  ];
});

// --- words -----------------------------------------------------------------------------------

/** UDisks names no bus for SATA and NVMe; eMMC is soldered in and has parts of its own for a boot loader, a memory card does not. */
export const busLabel = (d) => {
  const has = (re) => (d.devices || []).some((x) => re.test(x));
  if (has(/\/nvme\d/)) return 'NVMe';
  if (has(/\/mmcblk\d+boot/)) return 'eMMC';
  const b = String(d.bus || '').toLowerCase();
  return { usb: 'USB', sata: 'SATA', ata: 'SATA', '': 'SATA', sdio: 'SD', scsi: 'SCSI', sas: 'SAS' }[b] ?? b.toUpperCase();
};
export function kindWord(d) {
  const rpm = Number(d.rotation_rpm);
  const bus = String(d.bus || '').toLowerCase();
  if (rpm > 0 || rpm === -1) return t('disk.kind_hdd');
  if (rpm === 0) return d.removable && bus === 'usb' ? t('disk.kind_flash') : bus === 'nvme' ? t('disk.kind_nvme') : t('disk.kind_ssd');
  return '—';
}
const temp = (d) => { const c = d.health?.temperature_c; return Number.isFinite(c) && c > 0 ? t('disk.temp_c', { n: num(Math.round(c)) }) : ''; };

/** A problem the disk itself reports (system.Health.Problems), in words. */
function problemText(code, d) {
  const flag = /^nvme-critical:(.*)$/.exec(code)?.[1];
  if (flag) {
    return t('disk.problem.nvme', { what: ({ spare: t('disk.problem.nvme_spare'), temperature: t('disk.problem.nvme_temperature'), degraded: t('disk.problem.nvme_degraded'), readonly: t('disk.problem.nvme_readonly'), volatile_mem: t('disk.problem.nvme_volatile_mem') })[flag] || flag });
  }
  return ({
    'smart-failing': () => t('disk.problem.smart_failing'), 'attributes-failing': () => t('disk.problem.attributes_failing'), 'bad-sectors': () => t('disk.problem.bad_sectors', { n: num(d.health.bad_sectors) }),
    'selftest-failed': () => t('disk.problem.selftest_failed'), hot: () => t('disk.problem.hot', { t: temp(d) }),
  })[code]?.() || t('disk.problem.other', { code: String(code) });
}

function state(d) {
  if (erasing(d)) return ['busy', t('disk.erasing')];
  const lv = levels.drive(d);
  if (lv === 'warn' || lv === 'bad') return [lv, driveWord(d)];
  const at = homeOf(d);
  if (at?.m && ['failed', 'missing', 'rebuilding'].includes(at.m.state)) return [at.m.state === 'rebuilding' ? 'busy' : 'bad', at.m.state === 'rebuilding' ? t('pool.member_state_rebuilding') : t('pool.member_state_failed')];
  if (checking(d)) return ['busy', t('disk.checking')];
  return [lv === 'unknown' ? 'ok' : lv, d.spare ? t('disk.spare') : d.system ? (at ? t('pools.disk_both') : t('case.system')) : at ? driveWord(d) : looseWord(d)];
}
function text(d) {
  if (erasing(d)) return t('disk.erasing_text');
  const at = homeOf(d);
  const lv = levels.drive(d);
  const safe = at?.p ? keeps(at.p) > 0 : false;
  if (lv === 'warn' || lv === 'bad') {
    const why = (d.health.problems || []).map((c) => problemText(c, d)).join('. ');
    return [why && `${why}.`, at?.p ? (safe ? t('pools.disk_safe') : t('pools.disk_unsafe')) : t('pools.disk_copy')].filter(Boolean).join(' ');
  }
  if (d.system) return at?.p ? t('pools.disk_system_files') : t('pools.disk_system');
  if (at?.a) return at.m.slot === PARITY ? t('pools.disk_guard') : t('pools.disk_archive');
  if (at?.p) return safe ? t('pools.disk_ok_safe') : t('pools.disk_ok_alone');
  if (d.spare) return t('disk.spare_text');
  return { free: t('pools.disk_free'), old: t('pools.disk_old'), stick: t('pools.disk_stick') }[looseKind(d)] || t('pools.disk_other');
}

// --- tabs ------------------------------------------------------------------------------------

function where(d) {
  const at = homeOf(d);
  if (!at) return null;
  const x = at.p || at.a;
  const row = disksOf(at.ref, 4);
  for (const b of row.querySelectorAll('.bay')) if (b.dataset.obj === `disk/${d.id}`) b.setAttribute('aria-current', 'true');
  return panel({ title: t('pools.where') }, h('div.st-where', row, h('div', h('b', h('a', { href: hrefOf(at.ref) }, nameOf(at.ref))), x.size ? h('p.mut', t('pools.of', { used: bytesOf(x), size: bytes(x.size) })) : null,
    h('p.mut', at.p ? `${guardText(keeps(at.p))}. ${wayText(goalOf(at.p), membersOf(at.ref).length)}` : t('pools.archive_says')))));
}

const years = (hours) => hours / 8766;
const age = (n) => (years(n) >= 1 ? tn('pools.years', Math.floor(years(n))) : tn('pools.months', Math.max(1, Math.round(n / 730))));
function healthFacts(d, all) {
  const x = d.health || {};
  const c = x.temperature_c;
  const told = (x.problems || []).filter((p) => !['bad-sectors', 'hot'].includes(p));
  const look = () => h('a.btn.small', { href: driveHref(d.id, 'health') }, h('span', t('pools.look')));
  const list = [
    told.length && !all ? ['pulse', driveWord(d), told.map((p) => problemText(p, d)).join('. '), look()] : null,
    Number.isFinite(x.bad_sectors) ? ['pulse', x.bad_sectors ? tn('disk.bad_meta', x.bad_sectors, { n: num(x.bad_sectors) }) : t('pools.no_bad'), x.bad_sectors ? t('pools.bad_text') : t('pools.no_bad_text'), !all && x.bad_sectors ? look() : null] : null,
    temp(d) ? ['thermometer', temp(d), (x.problems || []).includes('hot') ? t('pools.temp_hot') : t('pools.temp_ok', { n: Math.round(c) > 45 ? 55 : 45 })] : null,
    Number.isFinite(x.power_on_hours) && x.power_on_hours > 0 ? ['clock', t('pools.works_for', { time: age(x.power_on_hours) }), t('pools.age_text')] : null,
  ].filter(Boolean);
  return list.length ? facts(list) : told.length ? null : h('p.mut', t('disk.no_data_text'));
}

function health(d) {
  const x = d.health || {};
  const lv = levels.drive(d);
  const smart = !x.smart_supported ? t('disk.smart_off') : x.smart_enabled ? t('disk.smart_on') : t('disk.smart_disabled');
  return [
    workBox(d),
    (x.problems || []).length ? panel({ title: t('pools.disk_says'), testid: 'drive-problems' }, h('div.stack', x.problems.map((c) => warnLine(problemText(c, d), lv === 'bad')), lv === 'bad' ? h('p.mut', t('disk.replace_advice')) : null)) : null,
    healthFacts(d, true) ? panel({ title: t('tab.health'), testid: 'drive-health' }, healthFacts(d, true)) : null,
    lastCheck(d),
    panel({ title: t('pools.numbers') }, kv([
      [t('disk.state'), driveWord(d)], [t('disk.temp'), temp(d) || '—'], [t('disk.hours'), Number.isFinite(x.power_on_hours) ? num(x.power_on_hours) : '—'],
      [t('disk.bad_sectors'), Number.isFinite(x.bad_sectors) ? num(x.bad_sectors) : '—'], [t('disk.smart'), smart],
    ], { testid: 'drive-health-kv', two: true })),
  ];
}

const fsWord = (b) => b.fs_type || ({ raid: t('disk.usage_raid'), crypto: t('disk.usage_crypto'), other: t('disk.usage_other') })[b.usage] || '—';
export const blocksTable = ({ testid, label, empty }) => table({
  testid, label, rows: [], key: (b) => b.device, actions: mountButton, empty,
  columns: [
    { key: 'device', label: t('disk.device'), mono: true, primary: true, render: (b) => shortDev(b.device) },
    { key: 'label', label: t('disk.label'), render: (b) => b.label || '—' },
    { key: 'fs', label: t('disk.fs'), render: fsWord },
    { key: 'mount', label: t('disk.mount_point'), mono: true, render: (b) => (b.mount_points || []).join(', ') || '—' },
    { key: 'size', label: t('disk.size'), num: true, render: (b) => bytes(b.size) },
  ],
});
function mountButton(b) {
  const dev = shortDev(b.device);
  const on = (b.mount_points || []).length > 0;
  if (b.mountable && !on) return button({ label: t('disk.mount'), small: true, testid: `mount-${dev}`, ariaLabel: t('disk.mount_named', { d: dev }), onClick: () => mount(dev) });
  if (b.unmountable && on) return button({ label: t('disk.unmount'), small: true, testid: `unmount-${dev}`, ariaLabel: t('disk.unmount_named', { d: dev }), onClick: () => unmount(dev) });
  return null;
}
async function mount(dev) {
  try {
    const r = await post(`/api/v1/disks/${enc(dev)}/mount`, undefined, { label: t('disk.task_mount', { d: dev }) });
    toast(t('disk.mounted', { p: r?.mount_point || dev }), 'ok');
  } finally {
    await store.refresh(['disks', 'storage']);
  }
}
async function unmount(dev) {
  if (!await confirmDialog({ title: t('disk.unmount_title', { d: dev }), text: t('disk.unmount_text', { d: dev }), ok: t('disk.unmount_named', { d: dev }) })) return;
  try {
    await post(`/api/v1/disks/${enc(dev)}/unmount`, undefined, { label: t('disk.task_unmount', { d: dev }) });
    toast(t('disk.unmounted', { d: dev }), 'ok');
  } finally {
    await store.refresh(['disks', 'storage']);
  }
}

const details = (d) => kv([
  [t('disk.vendor'), d.vendor || '—'], [t('disk.model'), d.model || '—'], [t('disk.serial'), d.serial || '—', { mono: Boolean(d.serial) }], [t('disk.size'), bytes(d.size)],
  [t('disk.kind'), kindWord(d)], d.rotation_rpm > 0 ? [t('disk.speed'), t('disk.rpm', { n: num(d.rotation_rpm) })] : null, [t('disk.bus'), busLabel(d)],
  d.bay ? [t('disk.bay'), String(d.bay)] : null, [t('disk.device'), (d.devices || [])[0] ? shortDev(d.devices[0]) : '—', { mono: true }], d.removable ? [t('disk.removable'), t('common.yes')] : null,
], { testid: 'drive-kv', two: true });

// --- the page --------------------------------------------------------------------------------

export async function drive(main, ctx) {
  const { id } = ctx.params;
  const find = () => drives().find((d) => d.id === id);
  if (!await there(main, ctx, { keys: ['disks', 'storage'], find, gone: t('disk.not_found'), back: ['#/storage/drives', t('pools.all_disks')] })) return;
  const tab = ['health', 'partitions'].includes(ctx.params.tab) ? ctx.params.tab : 'summary';
  const mainButton = (d) => {
    const at = homeOf(d);
    const lv = levels.drive(d);
    const go = (label, testid, onClick, held) => button({ label, kind: 'primary', testid, held, onClick });
    if (at?.p && (lv === 'bad' || lv === 'warn') && (needsDisk(at.p) || (!isArray(at.p) && !notNow(at.p)))) { const x = swapItem(at.p, at.m?.devid); return go(x.label, 'disk-main', x.run, x.why); }
    if (at || !isFree(d) || d.system) return null;
    const need = waiting()[0];
    if (need) return go(t('pools.put_instead', { name: titleOf(need) }), 'disk-main', swapItem(need).run);
    if (d.spare) return null;
    return go(t('pool.create'), 'disk-main', () => createPool(ctx, { only: [d.id] }));
  };
  const body = page(main, {
    ctx, ref: `disk/${id}`, keys: ['disks', 'storage'], active: tab, testid: 'disk-page',
    tabs: [{ id: 'summary', label: t('tab.summary') }, { id: 'health', label: t('tab.health') }, { id: 'partitions', label: t('pools.details') }],
    head: () => {
      const d = find();
      if (!d) return null;
      const [level, word] = state(d);
      const at = homeOf(d);
      const x = at && (at.p || at.a);
      return { art: h('span.thing.st-disk', diskArt(d, { level, used: x?.size && at.m?.slot !== PARITY ? 1 - x.free / x.size : 0 })), level, state: word, text: text(d), main: mainButton(d), tech: [driveName(d), bytes(d.size), tailOf(d) ? t('pools.number', { n: d.serial || tailOf(d) }) : ''].filter(Boolean).join(', ') };
    },
  });
  if (tab === 'partitions') {
    const tbl = blocksTable({ testid: 'partitions', label: t('tab.partitions'), empty: t('disk.no_partitions') });
    body.append(live(ctx, ['disks'], () => { const d = find(); if (!d) return null; tbl.update(d.blocks || []); return [panel({ title: t('pools.details'), testid: 'drive-summary' }, details(d)), panel({ title: t('pools.parts'), testid: 'partitions-panel' }, tbl)]; }, { cls: 'st-body' }));
    return;
  }
  body.append(live(ctx, ['disks', 'storage'], () => {
    const d = find();
    if (!d) return null;
    return tab === 'health' ? health(d) : [workBox(d), where(d), panel({ title: t('tab.health'), testid: 'drive-health' }, healthFacts(d))];
  }, { cls: 'st-body' }));
}
export const stateSay = (d) => say(...state(d));
