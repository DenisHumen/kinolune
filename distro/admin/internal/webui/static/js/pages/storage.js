// SPDX-License-Identifier: MPL-2.0
// Storage (DIST-040 spec §4.7): the group, the drives list, pool and drive
// objects, the create-storage wizard (DIST-015) and the replace-disk flow
// (DIST-017). Data comes from the store (`storage`, `disks`); every change
// refreshes them. Server strings are never shown raw where a word exists.

import { ApiError, post } from '../api.js';
import { levels, store, worst } from '../store.js';
import {
  alert, bytes, button, caption, confirmDialog, dialog, empty, errText, errorBox, field, formDialog, h, kv,
  linkButton, meter, num, objectHeader, panel, percent, poolWord, status, t, table, tabs, tag, time, tn, toast, uid, driveName,
  driveWord,
} from '../ui.js';
import { archiveHref, archivesTable, foundArchives, planRefusal, planView } from './archives.js';
import { createFolder } from './folders.js';
import { changeView, foundPanel, poolActions } from './pool-actions.js';

/** Where the pools are mounted on Kinolune OS (storage.DefaultPaths.Pools). */
const POOLS_ROOT = '/var/srv/pools';
/** Fewest disks each goal takes (storage.Compute). */
const MIN_DISKS = { max_space: 1, mirror: 2, balanced: 2, safe: 3, archive: 2 };
/** Pool creation may run for minutes (the server allows 6). */
const CREATE_TIMEOUT = 7 * 60 * 1000;
export const NAME_RE = /^[a-z][a-z0-9]{0,15}$/;

const enc = encodeURIComponent;
const poolHref = (name, tab) => `#/storage/pool/${enc(name)}${tab ? `/${tab}` : ''}`;
const driveHref = (id, tab) => `#/storage/drive/${enc(id)}${tab ? `/${tab}` : ''}`;
/** "/dev/sdb1" → "sdb1" (the API path takes the bare name). */
export const shortDev = (dev) => String(dev || '').replace(/^\/dev\//, '');

// --- words ----------------------------------------------------------------------------------

export function levelWord(lv) {
  return ({ ok: t('level.ok'), warn: t('level.warn'), bad: t('level.bad'), off: t('level.off') })[lv] || t('level.unknown');
}

/** Health word of a drive (spec §4.7): the shared one. */
const healthWord = driveWord;

function busLabel(bus) {
  const b = String(bus || '').toLowerCase();
  return ({ usb: 'USB', nvme: 'NVMe', sata: 'SATA', ata: 'SATA', '': 'SATA', sdio: 'SD', scsi: 'SCSI', sas: 'SAS' })[b] ?? b.toUpperCase();
}

/** Kind of a drive without the speed: HDD, SSD, USB flash (spec §4.7 kind map). */
function kindBase(d) {
  const rpm = Number(d.rotation_rpm);
  const bus = String(d.bus || '').toLowerCase();
  if (rpm > 0 || rpm === -1) return t('disk.kind_hdd');
  if (rpm === 0 && d.removable && bus === 'usb') return t('disk.kind_flash');
  if (rpm === 0 && bus === 'nvme') return t('disk.kind_nvme');
  if (rpm === 0) return t('disk.kind_ssd');
  return '—';
}

/** Kind with the speed for tables: "HDD · 5400 rpm"; the speed is the part a tablet drops. */
function kind(d) {
  const rpm = Number(d.rotation_rpm);
  if (!(rpm > 0)) return kindBase(d);
  const full = t('disk.kind_hdd_rpm', { n: num(rpm) });
  const base = kindBase(d);
  return full.startsWith(base) ? h('span', base, h('span.opt-text', full.slice(base.length))) : full;
}


function tempText(d) {
  const c = d.health && d.health.temperature_c;
  return Number.isFinite(c) && c > 0 ? t('disk.temp_c', { n: num(Math.round(c)) }) : '—';
}
function hoursText(d) {
  const v = d.health && d.health.power_on_hours;
  return Number.isFinite(v) ? num(v) : '—';
}
function sectorsText(d) {
  const v = d.health && d.health.bad_sectors;
  return Number.isFinite(v) ? num(v) : '—';
}

/** A btrfs profile in words: raid1 → "RAID 1", single → "No copy". */
function profileLabel(p) {
  const x = String(p || '').toLowerCase();
  if (x === 'raid1') return 'RAID 1';
  if (x === 'raid1c3') return 'RAID 1C3';
  if (x === 'raid10') return 'RAID 10';
  if (x === 'single') return t('pool.layout_single');
  if (x === 'dup') return t('pool.layout_dup');
  return x ? x.toUpperCase() : '—';
}

/** The pool's layout string ("mdadm raid5, btrfs single/dup", "btrfs raid1/raid1") → "RAID 5" / "RAID 1". */
export function layoutLabel(s) {
  if (!s) return '—';
  const md = /mdadm\s+raid(\d+)/i.exec(s);
  if (md) return `RAID ${md[1]}`;
  const b = /btrfs\s+([a-z0-9]+)/i.exec(s) || /^(single|dup|raid\d+c?\d*)$/i.exec(s.trim());
  return b ? profileLabel(b[1]) : s;
}

/** A plan's layout object → the same words. */
function planLayout(l) {
  if (!l) return '—';
  const md = /raid(\d+)/i.exec(l.md_level || '');
  return md ? `RAID ${md[1]}` : profileLabel(l.data);
}

export function goalWord(g) {
  return ({
    max_space: t('pool.goal_max_space'), mirror: t('pool.goal_mirror'), balanced: t('pool.goal_balanced'), safe: t('pool.goal_safe'), archive: t('pool.goal_archive'),
  })[g] || g;
}
export function goalText(g) {
  return ({
    max_space: t('pool.goal_max_space_text'), mirror: t('pool.goal_mirror_text'),
    balanced: t('pool.goal_balanced_text'), safe: t('pool.goal_safe_text'), archive: t('pool.goal_archive_text'),
  })[g] || '';
}

function memberWord(m) {
  return ({
    ok: t('pool.member_ok'), failed: t('pool.member_state_failed'), missing: t('pool.member_state_missing'),
    rebuilding: t('pool.member_state_rebuilding'), spare: t('pool.member_state_spare'),
  })[m.state] || t('level.unknown');
}
const memberLevel = (m) => ({ ok: 'ok', failed: 'bad', missing: 'bad', rebuilding: 'warn', spare: 'off' })[m.state] || 'unknown';

/** One sentence about a member that is not fine ("Disk sdb failed"). */
function memberSentence(m) {
  const disk = shortDev(m.device) || (m.devid ? t('pool.disk_id', { id: m.devid }) : t('pool.unknown_disk'));
  return ({
    failed: t('pool.member_failed', { disk }), missing: t('pool.member_missing', { disk }),
    rebuilding: t('pool.member_rebuilding', { disk }), spare: t('pool.member_spare', { disk }),
  })[m.state] || `${disk}: ${memberWord(m)}`;
}

/** A SMART problem code (system.Health.Problems) in words. */
function problemText(code, d) {
  if (code === 'smart-failing') return t('disk.problem.smart_failing');
  if (code === 'attributes-failing') return t('disk.problem.attributes_failing');
  if (code === 'bad-sectors') return t('disk.problem.bad_sectors', { n: sectorsText(d) });
  if (code === 'selftest-failed') return t('disk.problem.selftest_failed');
  if (code === 'hot') return t('disk.problem.hot', { t: tempText(d) });
  if (String(code).startsWith('nvme-critical:')) {
    const flag = String(code).slice('nvme-critical:'.length);
    const what = ({
      spare: t('disk.problem.nvme_spare'), temperature: t('disk.problem.nvme_temperature'), degraded: t('disk.problem.nvme_degraded'),
      readonly: t('disk.problem.nvme_readonly'), volatile_mem: t('disk.problem.nvme_volatile_mem'),
    })[flag] || flag;
    return t('disk.problem.nvme', { what });
  }
  return t('disk.problem.other', { code: String(code) });
}

function fsWord(b) {
  if (b.fs_type) return b.fs_type;
  return ({ raid: t('disk.usage_raid'), crypto: t('disk.usage_crypto'), other: t('disk.usage_other') })[b.usage] || '—';
}

export function candHint(d) {
  return [bytes(d.size), shortDev(d.device), healthWord(d), (d.labels || []).join(', '), d.copies ? t('pool.has_copies') : d.has_data ? t('pool.has_data') : null].filter(Boolean).join(' · ');
}

// --- page plumbing --------------------------------------------------------------------------

/** Waits for the first answer of the sources the view needs (so the header and H1 exist when the view returns). */
export async function ready(ctx, keys) {
  const need = keys.filter((k) => { const s = ctx.store.get(k); return s.enabled && !s.at && !s.error; });
  if (need.length) await ctx.store.refresh(need);
}

/**
 * The object header, rebuilt only when what it shows changes (level, fact,
 * actions' state). Focus on a header control survives a rebuild.
 */
export function liveHeader(main, ctx) {
  let el = null;
  let sig = '';
  return (opts) => {
    const acts = (opts.actions || []).filter(Boolean);
    const s = JSON.stringify([opts.level, opts.levelLabel, opts.name, opts.fact, acts.map((a) => [a.label, a.disabled, a.busy, a.title, a.kind, a.href])]);
    if (el && s === sig) return;
    sig = s;
    const next = objectHeader({ ctx, ...opts, actions: acts });
    if (!el) { main.append(next); el = next; return; }
    const act = document.activeElement;
    const tid = act && el.contains(act) ? (act.dataset.testid || (act.tagName === 'H1' ? 'h1' : null)) : null;
    el.replaceWith(next);
    el = next;
    if (tid) {
      const f = tid === 'h1' ? next.querySelector('h1') : next.querySelector(`[data-testid="${CSS.escape(tid)}"]`);
      if (f) f.focus({ preventScroll: true });
    }
  };
}

/**
 * A place in `parent` whose content is rebuilt only when its key changes;
 * with the same key `update(node)` runs instead (tables keep focus that way).
 * A null key (or a null build) leaves the place empty.
 */
export function slot(parent) {
  const mark = document.createComment('slot');
  parent.append(mark);
  let key;
  let node = null;
  return (k, build, update) => {
    if (k === key) { if (node && update) update(node); return node; }
    key = k;
    const next = k === null ? null : build();
    if (node) node.remove();
    node = next || null;
    if (node) parent.insertBefore(node, mark);
    return node;
  };
}

/** A warning when a source failed but older data is still shown. */
export function staleNote(s, keys) {
  for (const k of keys) {
    const x = s.get(k);
    if (x.data && x.error) return { key: `${k}:${x.error.code}:${x.at}`, node: () => alert('warn', t('storage.stale', { time: time(x.at) }), ' ', errText(x.error)) };
  }
  return null;
}

export const retry = (key) => () => store.refresh([key]);

// --- shared tables --------------------------------------------------------------------------

function drivesTable(rows, testid = 'drives') {
  return table({
    testid, label: t('disk.drives'),
    columns: [
      {
        key: 'model', label: t('disk.model'), value: (d) => driveName(d), sortable: true,
        render: (d) => h('span', driveName(d), d.system ? [' ', tag(t('disk.system'))] : null, d.removable ? [' ', tag(t('disk.removable'))] : null),
      },
      { key: 'kind', label: t('disk.kind'), render: kind },
      { key: 'size', label: t('disk.size'), num: true, sortable: true, value: (d) => Number(d.size) || 0, render: (d) => bytes(d.size) },
      { key: 'temp', label: t('disk.temp'), num: true, opt: true, render: tempText },
      { key: 'hours', label: t('disk.hours'), num: true, opt: true, render: hoursText, meta: (d) => (hoursText(d) === '—' ? null : t('disk.hours_meta', { n: hoursText(d) })) },
      { key: 'bad', label: t('disk.bad_sectors'), num: true, opt: true, render: sectorsText, meta: (d) => ((d.health && d.health.bad_sectors) > 0 ? tn('disk.bad_meta', d.health.bad_sectors) : null) },
      { key: 'state', label: t('disk.state'), status: true, render: (d) => status(levels.drive(d), healthWord(d)) },
    ],
    rows,
    key: (d) => d.id,
    href: (d) => driveHref(d.id),
    empty: t('disk.none'),
  });
}

function poolsTable(rows) {
  return table({
    testid: 'pools', label: t('pool.title'),
    columns: [
      { key: 'name', label: t('pool.name'), sortable: true, value: (p) => p.title || p.name, render: (p) => p.title || p.name },
      { key: 'layout', label: t('pool.layout'), render: (p) => layoutLabel(p.layout) },
      { key: 'state', label: t('disk.state'), status: true, render: (p) => status(levels.pool(p), poolWord(p)) },
      { key: 'used', label: t('pool.used'), opt: true, render: usedCell, meta: (p) => (p.mounted && p.size ? t('pool.used_meta', { p: percent(Math.max(0, p.size - p.free) / p.size) }) : null) },
      {
        key: 'free', label: t('pool.free'), num: true, sortable: true, value: (p) => Number(p.free) || 0, render: (p) => (p.mounted && p.size ? bytes(p.free, { zero: true }) : '—'),
        meta: (p) => (p.mounted && p.size ? t('pool.free_of_meta', { free: bytes(p.free, { zero: true }), size: bytes(p.size) }) : null),
      },
      { key: 'size', label: t('disk.size'), num: true, sortable: true, value: (p) => Number(p.size) || 0, render: (p) => bytes(p.size), meta: (p) => (p.mounted && p.size ? null : bytes(p.size)) },
    ],
    rows,
    key: (p) => p.name,
    href: (p) => poolHref(p.name),
    empty: t('pool.none_short'),
  });
}

function usedCell(p) {
  if (!p.mounted || !p.size) return '—';
  const used = Math.max(0, p.size - p.free) / p.size;
  const m = meter({ value: used, label: t('pool.used_of', { name: p.name }), valuetext: t('pool.used_text', { p: percent(used), free: bytes(p.free, { zero: true }) }) });
  m.style.width = '96px';
  return h('span.row', m, h('span.num', percent(used)));
}

/** Free disks a storage can be built on (GET /storage → disks). */
function candidatesTable(rows) {
  return table({
    testid: 'free-disks', label: t('storage.free_disks'),
    columns: [
      { key: 'model', label: t('disk.model'), render: (d) => h('span', d.model || d.id, d.has_data ? [' ', tag(t('pool.has_data_tag'))] : null) },
      { key: 'device', label: t('disk.device'), mono: true, render: (d) => shortDev(d.device) },
      { key: 'size', label: t('disk.size'), num: true, render: (d) => bytes(d.size) },
      { key: 'state', label: t('disk.state'), status: true, render: (d) => status(levels.drive(d), healthWord(d)) },
    ],
    rows,
    key: (d) => d.id,
    href: (d) => driveHref(d.id),
  });
}

/** Partitions (or other block devices) with Mount / Unmount. */
function blocksTable(rows, { testid, label, emptyText }) {
  return table({
    testid, label,
    columns: [
      { key: 'device', label: t('disk.device'), mono: true, render: (b) => shortDev(b.device) },
      { key: 'size', label: t('disk.size'), num: true, render: (b) => bytes(b.size) },
      { key: 'fs', label: t('disk.fs'), render: fsWord },
      { key: 'label', label: t('disk.label'), render: (b) => b.label || '—' },
      { key: 'mount', label: t('disk.mount_point'), mono: true, render: (b) => (b.mount_points || []).join(', ') || '—' },
    ],
    rows,
    key: (b) => b.device,
    actions: mountButton,
    empty: emptyText,
  });
}

function mountButton(b) {
  const dev = shortDev(b.device);
  const mounted = (b.mount_points || []).length > 0;
  if (b.mountable && !mounted) {
    return button({ label: t('disk.mount'), small: true, testid: `mount-${dev}`, ariaLabel: t('disk.mount_named', { d: dev }), onClick: () => mount(dev) });
  }
  if (b.unmountable && mounted) {
    return button({ label: t('disk.unmount'), small: true, testid: `unmount-${dev}`, ariaLabel: t('disk.unmount_named', { d: dev }), onClick: () => unmount(dev) });
  }
  return null;
}

async function mount(dev) {
  try {
    const r = await post(`/api/v1/disks/${enc(dev)}/mount`, undefined, { label: t('disk.task_mount', { d: dev }) });
    toast(t('disk.mounted', { p: (r && r.mount_point) || dev }), 'ok');
  } finally {
    await store.refresh(['disks', 'storage']);
  }
}

async function unmount(dev) {
  const ok = await confirmDialog({
    title: t('disk.unmount_title', { d: dev }), text: t('disk.unmount_text', { d: dev }), ok: t('disk.unmount_named', { d: dev }),
  });
  if (!ok) return;
  try {
    await post(`/api/v1/disks/${enc(dev)}/unmount`, undefined, { label: t('disk.task_unmount', { d: dev }) });
    toast(t('disk.unmounted', { d: dev }), 'ok');
  } finally {
    await store.refresh(['disks', 'storage']);
  }
}

// --- dialogs: create storage, replace a disk -------------------------------------------------

/** A radio or checkbox with a title and a hint under it. */
export function choice({ type, name, value, checked, label, hint, testid, onChange }) {
  const id = uid('ch');
  const hid = hint ? `${id}-hint` : null;
  const input = h('input', { type, name, value, checked, id, 'data-testid': testid, 'aria-describedby': hid });
  input.addEventListener('change', () => onChange(input.checked));
  return h('div.field.check', input, h('label', { for: id }, label), hint ? h('div.field-hint', { id: hid }, hint) : null);
}

/**
 * Asks for the administrator's password and runs `run(pw)`. A wrong password
 * asks again (with the error); other errors propagate. false when cancelled.
 */
export async function withAdminPassword({ intro, submit, run }) {
  let note = '';
  for (;;) {
    const r = await formDialog({
      title: t('users.confirm_title'),
      intro: note ? `${note} ${intro}` : intro,
      fields: [{
        name: 'pw', label: t('users.your_password'), type: 'password', autocomplete: 'current-password', testid: 'admin-password',
        validate: (v) => (v ? '' : t('users.password_required')),
      }],
      submit: { label: submit, kind: 'danger', testid: 'confirm' },
    });
    if (!r) return false;
    try {
      await run(r.pw);
      return true;
    } catch (e) {
      if (e instanceof ApiError && e.code === 'wrong_admin_password') { note = errText(e); continue; }
      throw e;
    }
  }
}

/**
 * One more question before disks with backup copies of Kinolune are erased.
 * Resolves null (no), or what the request says: {erase_copies: true} or {}.
 */
export async function askCopies(disks) {
  const old = disks.filter((d) => d && d.copies);
  if (!old.length) return {};
  const yes = await confirmDialog({
    title: t('pool.copies_title'), text: t('pool.copies_text', { disks: old.map((d) => d.model || shortDev(d.device)).join(', ') }),
    ok: t('pool.copies_erase'), danger: true, testid: 'erase-copies',
  });
  return yes ? { erase_copies: true } : null;
}

/** The create-storage wizard (DIST-015): name, goal, disks, a live plan; then the admin password. */
async function createWizard(ctx, started = () => {}) {
  const st = store.data('storage') || {};
  const cands = st.disks || [];
  const pools = [...(st.pools || []), ...(st.archives || [])];
  const goals = (st.goals && st.goals.length ? st.goals : Object.keys(MIN_DISKS));
  if (!cands.length) { toast(t('pool.no_disks'), 'info'); return; }
  let goal = goals.includes('balanced') ? 'balanced' : goals[0];
  const picked = new Set(cands.length === 1 && !cands[0].copies ? [cands[0].id] : []);
  if (cands.length === 1) goal = 'max_space';

  const nameIn = h('input', {
    autocomplete: 'off', autocapitalize: 'none', spellcheck: 'false', maxlength: 16,
    value: pools.some((p) => p.name === 'media') ? '' : 'media', 'data-testid': 'pool-name',
  });
  nameIn.addEventListener('input', () => { const lc = nameIn.value.toLowerCase(); if (lc !== nameIn.value) nameIn.value = lc; });
  const nameField = field({ label: t('pool.name'), control: nameIn, hint: t('pool.name_hint') });

  const planBox = h('div', { 'data-testid': 'pool-plan' });
  const errEl = h('div.field-err', { role: 'alert', hidden: true });
  let seq = 0;
  let timer = 0;
  const runPlan = async () => {
    const mine = ++seq;
    const n = picked.size;
    const min = MIN_DISKS[goal] || 1;
    if (!n) { planBox.replaceChildren(caption(t('pool.pick_disks'))); return; }
    if (n < min) { planBox.replaceChildren(caption(tn('pool.need_n', min, { goal: goalWord(goal) }))); return; }
    planBox.replaceChildren(caption(t('pool.plan_counting')));
    try {
      const r = await post('/api/v1/storage/plan', { goal, disks: [...picked] }, { task: false });
      if (mine !== seq) return;
      const p = (r && r.plan) || {};
      if (goal === 'archive') { planBox.replaceChildren(planView(p, cands)); return; }
      planBox.replaceChildren(kv([
        [t('pool.capacity'), bytes(p.capacity)],
        [t('pool.tolerates'), p.tolerates ? tn('pool.tolerates_count', p.tolerates) : t('pool.tolerates_none')],
        p.unused ? [t('pool.unused'), bytes(p.unused)] : null,
        [t('pool.layout'), planLayout(p.layout)],
      ], { testid: 'pool-plan-kv' }));
    } catch (e) {
      if (mine !== seq) return;
      planBox.replaceChildren(alert('warn', e instanceof ApiError && e.code === 'bad_request' ? planRefusal(e) || t('pool.plan_failed') : errText(e)));
    }
  };
  const plan = () => { clearTimeout(timer); timer = setTimeout(() => { runPlan(); }, 300); };

  const goalHead = uid('pg');
  const goalName = uid('goal');
  const goalList = h('div.stack.tight', { role: 'radiogroup', 'aria-labelledby': goalHead },
    goals.map((g) => choice({
      type: 'radio', name: goalName, value: g, checked: g === goal, label: goalWord(g), hint: goalText(g), testid: `pool-goal-${g}`,
      onChange: (on) => { if (on) { goal = g; plan(); } },
    })));
  const disksHead = uid('pd');
  const diskList = h('div.stack.tight', { role: 'group', 'aria-labelledby': disksHead },
    cands.map((d) => choice({
      type: 'checkbox', value: d.id, checked: picked.has(d.id), label: d.model || d.id, hint: candHint(d), testid: `pool-disk-${d.id}`,
      onChange: (on) => { if (on) picked.add(d.id); else picked.delete(d.id); errEl.hidden = true; plan(); },
    })));
  runPlan();

  const ok = await dialog({
    title: t('pool.create'), testid: 'pool-wizard', wide: true,
    body: h('div.stack',
      nameField,
      h('h3', { id: goalHead }, t('pool.goal')), goalList,
      h('h3', { id: disksHead }, t('pool.disks')), diskList,
      planBox,
      alert('warn', t('pool.erase_warning')),
      errEl),
    buttons: [
      { label: t('common.cancel'), value: null },
      {
        label: t('common.continue'), kind: 'primary', testid: 'confirm',
        onClick: () => {
          const v = nameIn.value.trim();
          if (!NAME_RE.test(v)) { nameField.setError(t('pool.bad_name')); return false; }
          if (pools.some((p) => p.name === v)) { nameField.setError(t('pool.name_taken', { name: v })); return false; }
          nameField.setError('');
          const min = MIN_DISKS[goal] || 1;
          const bad = !picked.size ? t('pool.pick_disks') : picked.size < min ? tn('pool.need_n', min, { goal: goalWord(goal) }) : '';
          errEl.textContent = bad;
          errEl.hidden = !bad;
          return !bad;
        },
      },
    ],
  });
  clearTimeout(timer);
  seq++;
  if (!ok) return;
  const name = nameIn.value.trim();
  const disks = [...picked];
  const g = goal;
  const copies = await askCopies(cands.filter((d) => picked.has(d.id)));
  if (!copies) return;
  await withAdminPassword({
    intro: tn('pool.erase_confirm_n', disks.length),
    submit: t('pool.create_named', { name }),
    run: async (pw) => {
      started();
      toast(t('pool.creating', { name }), 'info', { ms: 15000 });
      try {
        await post('/api/v1/storage/pools', { name, goal: g, disks, ...copies, admin_password: pw }, { label: t('pool.task_create', { name }), timeout: CREATE_TIMEOUT });
        toast(t('pool.created', { name }), 'ok');
      } finally {
        await store.refresh(['storage', 'disks']);
      }
      if (ctx.alive() && ctx.page === 'storage' && !ctx.params.name && !ctx.params.id) ctx.navigate(g === 'archive' ? archiveHref(name) : poolHref(name));
    },
  });
}

/**
 * Long storage requests in flight (create runs up to CREATE_TIMEOUT), by key:
 * "create", "replace:<pool>". busy() guards one button element only, and polls
 * rebuild the header buttons; these keys keep a second request from starting
 * and build the buttons busy while the first one runs.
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

/** Replacing a failed or missing disk of a pool (DIST-017). */
async function replaceWizard(p, started = () => {}) {
  const st = store.data('storage') || {};
  const cands = st.disks || [];
  if (!cands.length) { toast(t('pool.replace_need_disk'), 'info'); return; }
  const bad = ((p.health && p.health.members) || []).filter((m) => m.state === 'failed' || m.state === 'missing');
  let picked = cands.length === 1 && !cands[0].copies ? cands[0].id : null;
  const errEl = h('div.field-err', { role: 'alert', hidden: true });
  const head = uid('rh');
  const rname = uid('rd');
  const list = h('div.stack.tight', { role: 'radiogroup', 'aria-labelledby': head },
    cands.map((d) => choice({
      type: 'radio', name: rname, value: d.id, checked: d.id === picked, label: d.model || d.id, hint: candHint(d), testid: `replace-disk-${d.id}`,
      onChange: (on) => { if (on) { picked = d.id; errEl.hidden = true; } },
    })));
  const ok = await dialog({
    title: t('pool.replace_title', { name: p.title || p.name }), testid: 'replace-wizard', wide: true,
    body: h('div.stack',
      bad.length ? alert('bad', bad.map((m) => h('p', memberSentence(m)))) : null,
      h('p', t('pool.replace_text')),
      h('h3', { id: head }, t('pool.new_disk')), list,
      alert('warn', t('pool.replace_erase')),
      errEl),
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
    intro: t('pool.replace_confirm', { disk: d.model || shortDev(d.device) || picked }),
    submit: t('pool.replace_named', { name: p.name }),
    run: async (pw) => {
      started();
      try {
        await post(`/api/v1/storage/pools/${enc(p.name)}/replace`, { disk: picked, ...copies, admin_password: pw }, { label: t('pool.task_replace', { name: p.name }) });
        toast(t('pool.replace_started'), 'ok');
      } finally {
        await store.refresh(['storage', 'disks']);
      }
    },
  });
}

const createAction = (ctx, stData) => {
  const n = ((stData && stData.disks) || []).length;
  return {
    label: t('pool.create'), icon: 'plus', kind: 'primary', testid: 'pool-add',
    disabled: !stData || !n, title: stData && !n ? t('pool.no_disks') : undefined, busy: inflight.has('create'),
    onClick: () => exclusive('create', (started) => createWizard(ctx, started)),
  };
};

/** Level of the drives (no SMART data counts as fine, as in the tree). */
function drivesLevel(s) {
  const dk = s.get('disks');
  const drives = (dk.data && dk.data.drives) || [];
  if (!drives.length) return dk.error ? 'unknown' : 'ok';
  return worst(...drives.map(levels.drive).map((l) => (l === 'unknown' ? 'ok' : l)));
}

// --- #/storage -------------------------------------------------------------------------------

export async function group(main, ctx) {
  await ready(ctx, ['storage', 'disks']);
  if (!ctx.alive()) return;
  const setHead = liveHeader(main, ctx);
  const content = h('div.content');
  const stale = slot(content);
  const poolsSlot = slot(content);
  const archivesSlot = slot(content);
  const foundSlot = slot(content);
  const foundArchivesSlot = slot(content);
  const drivesSlot = slot(content);
  const freeSlot = slot(content);
  let lookedAt = '';
  const otherSlot = slot(content);

  ctx.watch(['storage', 'disks'], (s) => {
    const st = s.get('storage');
    const dk = s.get('disks');
    const pools = (st.data && st.data.pools) || [];
    const archives = (st.data && st.data.archives) || [];
    const drives = (dk.data && dk.data.drives) || [];
    const cands = (st.data && st.data.disks) || [];
    const other = (dk.data && dk.data.other) || [];
    const lv = st.data || dk.data ? worst(drivesLevel(s), ...pools.map(levels.pool), ...archives.map(levels.archive)) : 'unknown';
    setHead({
      level: lv, levelLabel: levelWord(lv), name: t('tree.storage'),
      fact: [st.data ? tn('storage.pools_n', pools.length + archives.length) : null, dk.data ? tn('storage.drives_n', drives.length) : null].filter(Boolean).join(' · '),
      actions: [createAction(ctx, st.data)],
    });

    const note = staleNote(s, ['storage', 'disks']);
    stale(note ? note.key : null, note && note.node);

    if (!st.data && st.error) {
      poolsSlot(`err:${st.error.code}`, () => panel({ title: t('pool.title'), testid: 'pools-panel' }, errorBox(st.error, retry('storage'))));
    } else if (!pools.length && archives.length) {
      poolsSlot(null);
    } else if (!pools.length) {
      const creating = inflight.has('create');
      poolsSlot(`empty:${cands.length}:${creating}`, () => {
        const add = button({ label: t('pool.create'), icon: 'plus', kind: 'primary', disabled: !cands.length, testid: 'pool-add-empty', onClick: () => exclusive('create', (started) => createWizard(ctx, started)) });
        if (creating) { add.setAttribute('aria-busy', 'true'); add.setAttribute('aria-disabled', 'true'); }
        return panel({ title: t('pool.title'), testid: 'pools-panel' },
          empty(cands.length ? t('pool.none', { n: num(cands.length) }) : t('pool.no_disks'), add));
      });
    } else {
      poolsSlot('table', () => { const tb = poolsTable(pools); const p = panel({ title: t('pool.title'), testid: 'pools-panel' }, tb); p.tbl = tb; return p; },
        (n) => n.tbl.update(pools));
    }

    archivesSlot(archives.length ? 'table' : null, () => {
      const tb = archivesTable(archives);
      const p = panel({ title: t('archive.title'), testid: 'archives-panel' }, tb);
      p.tbl = tb;
      return p;
    }, (n) => n.tbl.update(archives));

    if (!dk.data && dk.error) {
      drivesSlot(`err:${dk.error.code}`, () => panel({ title: t('disk.drives'), testid: 'drives-panel' }, errorBox(dk.error, retry('disks'))));
    } else {
      drivesSlot('table', () => {
        const tb = drivesTable(drives);
        const p = panel({ title: t('disk.drives'), testid: 'drives-panel' }, tb);
        p.tbl = tb;
        return p;
      }, (n) => n.tbl.update(drives));
    }

    // Looked for once, and again when a storage or a disk came or went.
    const seen = st.data ? JSON.stringify([pools.map((p) => p.name), archives.map((a) => a.name), drives.map((d) => d.id)]) : '';
    if (seen && seen !== lookedAt) {
      lookedAt = seen;
      foundPanel(ctx).then((node) => { if (ctx.alive() && lookedAt === seen) foundSlot(node ? seen : null, () => node); });
      foundArchives(ctx).then((node) => { if (ctx.alive() && lookedAt === seen) foundArchivesSlot(node ? seen : null, () => node); });
    }

    freeSlot(cands.length ? 'table' : null, () => {
      const tb = candidatesTable(cands);
      const p = panel({ title: t('storage.free_disks'), testid: 'free-disks-panel' }, tb, caption(t('storage.free_disks_text')));
      p.tbl = tb;
      return p;
    }, (n) => n.tbl.update(cands));

    otherSlot(other.length ? 'table' : null, () => {
      const tb = blocksTable(other, { testid: 'other-devices', label: t('disk.other') });
      const p = panel({ title: t('disk.other'), testid: 'other-panel' }, tb);
      p.tbl = tb;
      return p;
    }, (n) => n.tbl.update(other));
  });
  main.append(content);
}

// --- #/storage/drives ------------------------------------------------------------------------

export async function drives(main, ctx) {
  await ready(ctx, ['disks']);
  if (!ctx.alive()) return;
  const setHead = liveHeader(main, ctx);
  const content = h('div.content');
  const stale = slot(content);
  const drivesSlot = slot(content);
  const otherSlot = slot(content);

  ctx.watch(['disks'], (s) => {
    const dk = s.get('disks');
    const list = (dk.data && dk.data.drives) || [];
    const other = (dk.data && dk.data.other) || [];
    const lv = dk.data ? drivesLevel(s) : 'unknown';
    const total = list.reduce((a, d) => a + (Number(d.size) || 0), 0);
    setHead({
      level: lv, levelLabel: levelWord(lv), name: t('tree.drives'),
      fact: dk.data ? [tn('storage.drives_n', list.length), total ? t('storage.total', { size: bytes(total) }) : null].filter(Boolean).join(' · ') : '',
    });
    const note = staleNote(s, ['disks']);
    stale(note ? note.key : null, note && note.node);
    if (!dk.data && dk.error) {
      drivesSlot(`err:${dk.error.code}`, () => panel({ title: t('disk.drives'), testid: 'drives-panel' }, errorBox(dk.error, retry('disks'))));
    } else {
      drivesSlot('table', () => {
        const tb = drivesTable(list);
        const p = panel({ title: t('disk.drives'), testid: 'drives-panel' }, tb);
        p.tbl = tb;
        return p;
      }, (n) => n.tbl.update(list));
    }
    otherSlot(other.length ? 'table' : null, () => {
      const tb = blocksTable(other, { testid: 'other-devices', label: t('disk.other') });
      const p = panel({ title: t('disk.other'), testid: 'other-panel' }, tb);
      p.tbl = tb;
      return p;
    }, (n) => n.tbl.update(other));
  });
  main.append(content);
}

// --- #/storage/pool/<name> -------------------------------------------------------------------

/** The drive that holds a pool member's device (by device or partition name). */
export function driveOf(device, drives) {
  const dev = shortDev(device);
  if (!dev) return null;
  return drives.find((d) => (d.devices || []).some((x) => shortDev(x) === dev) || (d.blocks || []).some((b) => shortDev(b.device) === dev)) || null;
}

function poolSummary(p, s) {
  const hl = p.health;
  const cands = (s.data('storage') || {}).disks || [];
  const bad = ((hl && hl.members) || []).filter((m) => m.state !== 'ok');
  const used = p.size ? Math.max(0, p.size - p.free) / p.size : null;
  const alerts = [changeView(p)];
  const problems = { disk_missing: t('pool.problem_disk_missing'), two_same: t('pool.problem_two_same'), disk_older: t('pool.problem_disk_older'), refused: t('pool.problem_refused'), check_failed: t('pool.problem_check_failed') };
  if (hl && problems[hl.problem]) alerts.push(alert('bad', problems[hl.problem]));
  else if (p.mounted === false) alerts.push(alert('bad', t('pool.not_mounted_text')));
  if (hl && hl.state === 'checking') alerts.push(alert('warn', t('pool.checking_text')));
  for (const d of (hl && hl.old_disks) || []) alerts.push(alert('warn', t('pool.old_disk', { model: d.model || d.device, serial: d.serial || '—', size: bytes(d.size) })));
  if (hl && hl.interrupted) alerts.push(alert('bad', t('pool.replace_interrupted')));
  if (hl && hl.folder_away) alerts.push(alert('bad', t('pool.folder_away')));
  if (hl && hl.read_only) alerts.push(alert('warn', bad.length ? t('pool.read_only') : t('pool.read_only_back')));
  if (hl && hl.one_copy) alerts.push(alert('warn', t('pool.one_copy')));
  if (bad.length) {
    alerts.push(alert(hl.state === 'degraded' ? 'bad' : 'warn', bad.map((m) => h('p', memberSentence(m))),
      hl.state === 'degraded' && !cands.length ? h('p', t('pool.replace_need_disk')) : null));
  }
  const usedNode = used === null || !p.mounted ? '—' : h('div.stack.tight',
    meter({ value: used, label: t('pool.used_of', { name: p.name }), valuetext: t('pool.used_text', { p: percent(used), free: bytes(p.free, { zero: true }) }), testid: 'pool-used' }),
    h('span.num', t('pool.used_line', { used: bytes(p.size - p.free, { zero: true }), size: bytes(p.size), p: percent(used) })));
  const rebuild = hl && hl.rebuild >= 0 ? h('div.stack.tight',
    meter({ value: hl.rebuild, warnAt: 2, badAt: 2, label: t('pool.rebuild_label'), valuetext: t('pool.rebuild', { p: percent(hl.rebuild) }), testid: 'pool-rebuild' }),
    h('span.num', t('pool.rebuild', { p: percent(hl.rebuild) }))) : null;
  return h('div.stack',
    alerts,
    panel({ title: t('tab.summary'), testid: `pool-health-${p.name}` },
      kv([
        [t('pool.layout'), h('span', layoutLabel(p.layout), p.layout ? [' ', h('span.mono.faint', p.layout)] : null)],
        [t('disk.state'), status(levels.pool(p), poolWord(p))],
        [t('disk.size'), bytes(p.size)],
        [t('pool.used'), usedNode],
        [t('pool.free'), p.mounted && p.size ? bytes(p.free, { zero: true }) : '—'],
        [t('pool.path'), p.mounted ? `${POOLS_ROOT}/${p.name}` : '—', { mono: p.mounted }],
        rebuild ? [t('pool.rebuild_label'), rebuild] : null,
      ], { testid: 'pool-kv' })),
    hl ? null : caption(t('pool.no_health')));
}

function membersTable(rows, drives) {
  return table({
    testid: 'pool-members', label: t('tab.members'),
    columns: [
      { key: 'device', label: t('disk.device'), mono: true, render: (m) => shortDev(m.device) || '—' },
      { key: 'drive', label: t('disk.model'), opt: true, render: (m) => { const d = driveOf(m.device, drives); return d ? driveName(d) : '—'; } },
      { key: 'devid', label: t('pool.devid'), num: true, render: (m) => (m.devid ? num(m.devid) : '—') },
      { key: 'state', label: t('disk.state'), status: true, render: (m) => status(memberLevel(m), memberWord(m)) },
      { key: 'errors', label: t('pool.errors'), num: true, render: (m) => num(m.errors || 0) },
    ],
    rows,
    key: (m) => `${m.devid || 0}:${m.device || ''}:${m.state}`,
    href: (m) => { const d = driveOf(m.device, drives); return d ? driveHref(d.id) : null; },
    empty: t('pool.no_members'),
  });
}

export async function pool(main, ctx) {
  const name = ctx.params.name;
  /** First what helps now; what is rarely needed is under "more". */
  const headActions = (p, needs, cands, s) => {
    const act = poolActions(ctx, p);
    const replace = {
      label: t('pool.replace'), kind: 'danger', icon: 'drive', testid: `pool-replace-${name}`,
      disabled: !needs || !cands.length, busy: inflight.has(`replace:${name}`),
      title: !needs ? t('pool.replace_not_needed') : !cands.length ? t('pool.replace_need_disk') : undefined,
      onClick: () => exclusive(`replace:${name}`, (started) => {
        const cur = ((store.data('storage') || {}).pools || []).find((x) => x.name === name);
        return replaceWizard(cur || p, started);
      }),
    };
    const share = s.get('sharing').enabled && p.mounted ? {
      label: t('folder.create_here'), icon: 'plus', testid: `pool-share-${name}`, onClick: () => createFolder(ctx, name),
    } : null;
    return needs ? [replace, act.change, share, ...act.rest] : [act.change, share, replace, ...act.rest];
  };
  const tab = ctx.params.tab === 'members' ? 'members' : 'summary';
  await ready(ctx, ['storage', 'disks']);
  if (!ctx.alive()) return;
  const setHead = liveHeader(main, ctx);
  const content = h('div.content');
  const stale = slot(content);
  const body = slot(content);
  let first = true;

  ctx.watch(['storage', 'disks'], (s) => {
    const st = s.get('storage');
    const p = ((st.data && st.data.pools) || []).find((x) => x.name === name) || null;
    const drives = ((s.data('disks') || {}).drives) || [];
    const cands = (st.data && st.data.disks) || [];
    const hl = p && p.health;
    const needs = Boolean(hl && (hl.state === 'degraded' || (hl.members || []).some((m) => m.state === 'failed' || m.state === 'missing')));
    const lv = p ? levels.pool(p) : 'unknown';
    setHead({
      level: lv, levelLabel: p ? poolWord(p) : levelWord(lv), name: (p && p.title) || name,
      fact: p ? [layoutLabel(p.layout), p.mounted && p.size ? t('pool.usage', { free: bytes(p.free, { zero: true }), size: bytes(p.size) }) : (p.mounted === false ? t('pool.not_mounted') : null)].filter((x) => x && x !== '—').join(' · ') : '',
      actions: p ? headActions(p, needs, cands, s) : [],
    });
    if (first) {
      first = false;
      const tb = tabs({
        ctx, active: tab,
        items: [{ id: 'summary', label: t('tab.summary'), href: poolHref(name) },
          { id: 'members', label: t('tab.members'), href: poolHref(name, 'members'), dot: needs ? 'bad' : null, dotLabel: needs ? t('pool.health_degraded') : null }],
      });
      if (tb) main.append(tb);
    }
    const note = staleNote(s, ['storage']);
    stale(note ? note.key : null, note && note.node);

    if (!st.data && st.error) {
      body(`err:${st.error.code}`, () => panel({ title: t('pool.title') }, errorBox(st.error, retry('storage'))));
      return;
    }
    if (!p) {
      body('missing', () => panel({ title: t('pool.title') },
        empty(t('pool.not_found', { name }), linkButton({ label: t('storage.back_to_storage'), href: '#/storage', icon: 'back' }))));
      return;
    }
    if (tab === 'members') {
      const rows = (hl && hl.members) || [];
      body('members', () => {
        const tb = membersTable(rows, drives);
        const pn = panel({ title: t('tab.members'), testid: 'pool-members-panel' }, tb, hl ? null : caption(t('pool.no_health')));
        pn.tbl = tb;
        return pn;
      }, (n) => n.tbl.update(rows));
      return;
    }
    body(`summary:${JSON.stringify(p)}:${cands.length}`, () => poolSummary(p, s));
  });
  main.append(content);
}

// --- #/storage/drive/<id> --------------------------------------------------------------------

function driveSummary(d, s) {
  const st = s.data('storage') || {};
  const pools = st.pools || [];
  const uuids = new Set((d.blocks || []).map((b) => b.uuid).filter(Boolean));
  const inPool = pools.find((p) => p.uuid && uuids.has(p.uuid))
    || pools.find((p) => ((p.health && p.health.members) || []).some((m) => driveOf(m.device, [d])));
  const inArchive = (st.archives || []).find((a) => (a.disks || []).some((x) => uuids.has(x.uuid)));
  const free = (st.disks || []).some((c) => c.id === d.id);
  const rpm = Number(d.rotation_rpm);
  return panel({ title: t('tab.summary'), testid: 'drive-summary' },
    kv([
      [t('disk.vendor'), d.vendor || '—'],
      [t('disk.model'), h('span', d.model || '—', d.system ? [' ', tag(t('disk.system'))] : null, d.removable ? [' ', tag(t('disk.removable'))] : null)],
      [t('disk.serial'), d.serial || '—', { mono: Boolean(d.serial) }],
      [t('disk.bus'), busLabel(d.bus)],
      [t('disk.kind'), kindBase(d)],
      rpm > 0 ? [t('disk.speed'), t('disk.rpm', { n: num(rpm) })] : null,
      [t('disk.size'), bytes(d.size)],
      (d.devices || []).length ? [t('disk.device'), d.devices.map(shortDev).join(', '), { mono: true }] : null,
      inPool ? [t('disk.in_storage'), h('a', { href: poolHref(inPool.name) }, inPool.title || inPool.name)]
        : inArchive ? [t('disk.in_storage'), h('a', { href: archiveHref(inArchive.name) }, inArchive.title || inArchive.name)]
        : free ? [t('disk.in_storage'), t('disk.free_for_pool')] : null,
    ], { testid: 'drive-kv' }));
}

function driveHealth(d) {
  const hl = d.health || {};
  const smart = !hl.smart_supported ? t('disk.smart_off') : hl.smart_enabled ? t('disk.smart_on') : t('disk.smart_disabled');
  const problems = hl.problems || [];
  const lv = levels.drive(d);
  return h('div.stack',
    problems.length ? alert(lv === 'bad' ? 'bad' : 'warn',
      problems.map((c) => h('p', problemText(c, d))),
      lv === 'bad' ? h('p', t('disk.replace_advice')) : null) : null,
    panel({ title: t('tab.health'), testid: 'drive-health' },
      kv([
        [t('disk.state'), status(lv, healthWord(d))],
        [t('disk.temp'), tempText(d)],
        [t('disk.hours'), hoursText(d)],
        [t('disk.bad_sectors'), sectorsText(d)],
        [t('disk.smart'), smart],
      ], { testid: 'drive-health-kv' })),
    hl.status === 'unknown' || !hl.status ? caption(t('disk.no_data_text')) : null);
}

export async function drive(main, ctx) {
  const id = ctx.params.id;
  const tab = ['health', 'partitions'].includes(ctx.params.tab) ? ctx.params.tab : 'summary';
  await ready(ctx, ['disks', 'storage']);
  if (!ctx.alive()) return;
  const setHead = liveHeader(main, ctx);
  const content = h('div.content');
  const stale = slot(content);
  const body = slot(content);
  let first = true;

  ctx.watch(['disks', 'storage'], (s) => {
    const dk = s.get('disks');
    const d = ((dk.data && dk.data.drives) || []).find((x) => x.id === id) || null;
    const lv = d ? levels.drive(d) : 'unknown';
    const name = d ? driveName(d) : id;
    setHead({
      level: lv, levelLabel: d ? healthWord(d) : levelWord(lv), name,
      fact: d ? [bytes(d.size), healthWord(d)].join(' · ') : '',
    });
    if (first) {
      first = false;
      const base = driveHref(id);
      const sick = lv === 'warn' || lv === 'bad';
      const tb = tabs({
        ctx, active: tab,
        items: [{ id: 'summary', label: t('tab.summary'), href: base },
          { id: 'health', label: t('tab.health'), href: driveHref(id, 'health'), dot: sick ? lv : null, dotLabel: sick ? healthWord(d) : null },
          { id: 'partitions', label: t('tab.partitions'), href: driveHref(id, 'partitions') }],
      });
      if (tb) main.append(tb);
    }
    const note = staleNote(s, ['disks']);
    stale(note ? note.key : null, note && note.node);

    if (!dk.data && dk.error) {
      body(`err:${dk.error.code}`, () => panel({ title: t('disk.drives') }, errorBox(dk.error, retry('disks'))));
      return;
    }
    if (!d) {
      body('missing', () => panel({ title: t('disk.drives') },
        empty(t('disk.not_found'), linkButton({ label: t('storage.back_to_drives'), href: '#/storage/drives', icon: 'back' }))));
      return;
    }
    if (tab === 'partitions') {
      const rows = d.blocks || [];
      body('partitions', () => {
        const tb = blocksTable(rows, { testid: 'partitions', label: t('tab.partitions'), emptyText: t('disk.no_partitions') });
        const pn = panel({ title: t('tab.partitions'), testid: 'partitions-panel' }, tb);
        pn.tbl = tb;
        return pn;
      }, (n) => n.tbl.update(rows));
      return;
    }
    if (tab === 'health') {
      body(`health:${JSON.stringify(d.health)}`, () => driveHealth(d));
      return;
    }
    body(`summary:${JSON.stringify(d)}:${JSON.stringify(s.data('storage'))}`, () => driveSummary(d, s));
  });
  main.append(content);
}
