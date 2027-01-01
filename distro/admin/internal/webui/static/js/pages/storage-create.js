// SPDX-License-Identifier: MPL-2.0
// "Create a storage": which disks, how to keep files, its name. One window, three steps,
// and what came of it. Everything about room and protection is counted by the server.

import { ApiError, post } from '../api.js';
import { registerCreate } from '../actions.js';
import { find } from '../objects.js';
import { store } from '../store.js';
import { filmPlace } from './film-place.js';
import {
  art, button, bytes, dialog, diskKind, driveWord, errText, field, h, icon, keepFocus, labelOf, obj, spinner, t, toast,
} from '../ui.js';
import {
  disksOf, archiveHref, call, drives, enc, everyStorage, exclusive, free, guardText, inflight, NAME_RE, onDisk, poolHref, refresh, refusal, SLOW, waitDisk, wayName, wayText, wipeLine,
} from './storage-parts.js';
import { showKey } from './storage-key.js';

/** Fewest disks each way takes (storage.Compute). */
const MIN = { max_space: 1, mirror: 2, balanced: 3, safe: 3, archive: 2 };
const ORDER = ['mirror', 'balanced', 'archive', 'safe', 'max_space'];
const NAMES = ['media', 'photo', 'home', 'files', 'archive'];

const driveOfId = (c) => drives().find((d) => d.id === c.id) || c;

/** create(ctx, { only }) : only = ids of the disks to begin with (from the page of a disk). */
async function run(ctx, { only } = {}) {
  const taken = () => everyStorage().map((p) => p.name);
  const s = { step: 1, ids: new Set(), goal: '', plans: {}, name: NAMES.find((x) => !taken().includes(x)) || '', folder: true, crypt: false, wiped: false, known: '' };
  const st = () => store.data('storage') || {};
  const chosen = () => free().filter((c) => s.ids.has(c.id));
  const start = () => { s.known = free().map((c) => c.id).join(' '); };
  // Disks with something on them wait to be chosen by hand.
  const first = free().filter((c) => (only ? only.includes(c.id) : !c.has_data && !c.copies && !driveOfId(c).spare));
  first.forEach((c) => s.ids.add(c.id));
  start();

  const pw = h('input', { type: 'password', autocomplete: 'current-password', 'data-testid': 'admin-password' });
  const name = h('input', { autocomplete: 'off', autocapitalize: 'none', spellcheck: 'false', maxlength: 16, value: s.name, 'data-testid': 'pool-name' });
  name.addEventListener('input', () => { const lc = name.value.toLowerCase(); if (lc !== name.value) name.value = lc; s.name = name.value.trim(); });
  const nameField = field({ label: t('pools.name_label'), control: name });
  const pwField = field({ label: t('users.your_password'), control: pw });
  const err = h('div.alert.bad', { hidden: true, role: 'alert' });
  const wait = h('p.wait', { hidden: true, role: 'status' }, spinner(), h('span', t('pools.creating')));
  const area = h('div.stack');
  const body = h('div.stack.st-win', area, wait, err);
  let seq = 0;
  let made = null;

  const ways = () => ORDER.filter((g) => (st().goals || ORDER).includes(g) && (g !== 'balanced' || chosen().length > 2));
  const best = () => { const n = chosen().length; return n > 2 && ways().includes('balanced') && new Set(chosen().map((c) => c.size)).size === 1 ? 'balanced' : n > 1 ? 'mirror' : 'max_space'; };
  const plan = () => s.plans[s.goal];
  const capacity = (g) => (s.plans[g]?.plan ? bytes(s.plans[g].plan.capacity) : '');

  /** Counts every way for the chosen disks at once: the person compares room, not names. */
  async function count() {
    const mine = ++seq;
    s.plans = {};
    s.goal = best();
    const disks = [...s.ids];
    if (!disks.length) return;
    await Promise.all(ways().filter((g) => disks.length >= MIN[g]).map(async (g) => {
      try {
        const r = await post('/api/v1/storage/plan', { goal: g, disks }, { task: false });
        if (mine === seq) s.plans[g] = { plan: (r && r.plan) || {} };
      } catch (e) {
        if (mine === seq) s.plans[g] = { no: e instanceof ApiError && e.code === 'bad_request' ? refusal(e.message) || t('pool.plan_failed') : errText(e) };
      }
    }));
    if (mine === seq) draw();
  }

  const sum = () => {
    if (!s.ids.size) return h('p.st-sum', h('span', t('pools.pick_disk')), h('b', bytes(0, { zero: true })));
    const x = plan();
    return h('p.st-sum', { role: 'status', 'data-testid': 'pool-plan' }, h('span', x?.no || (x ? guardText(x.plan.tolerates || 0) : t('pool.plan_counting'))), x?.plan ? h('b', t('pools.room', { size: bytes(x.plan.capacity) })) : null);
  };
  const step = (n, text) => h('p.st-step', t('pools.step', { n, all: 3, text }));

  const pickDisks = () => {
    const list = free();
    if (!list.length) return waitDisk();
    return [step(1, t('pools.step1')),
      h('div.st-take', { role: 'group', 'aria-label': t('pools.which_disks') }, list.map((c) => {
        const d = driveOfId(c);
        return h('label', h('input', {
          type: 'checkbox', value: c.id, checked: s.ids.has(c.id), 'data-testid': `pool-disk-${c.id}`, 'aria-label': `${d.model || c.id}, ${bytes(c.size)}, ${onDisk(c)}`,
          onchange: (ev) => { if (ev.target.checked) s.ids.add(c.id); else s.ids.delete(c.id); s.wiped = false; count(); draw(); },
        }), art.disk({ label: labelOf(d), kind: diskKind(d) }), h('b', bytes(c.size)), h('small', onDisk(c)), c.health?.status === 'warning' || c.health?.status === 'failing' ? h('small.st-sick', driveWord(c)) : null);
      })), sum(), wipeLine(chosen())];
  };

  const pickWay = () => {
    const n = chosen().length;
    const say = (g) => (n < MIN[g] ? t('pools.need_disks', { n: MIN[g] }) : s.plans[g]?.no || '');
    const note = (g) => [capacity(g) ? t('pools.room', { size: capacity(g) }) : t('pool.plan_counting'),
      g === 'archive' ? t('pools.archive_note') : g === 'max_space' ? t('pools.none_note') : guardText(s.plans[g]?.plan?.tolerates ?? 1)].join('. ');
    const can = st().can_encrypt;
    const noCrypt = s.goal === 'archive' ? t('pools.no_encrypt_archive') : can ? '' : t('pools.no_encrypt');
    const shield = s.goal === 'archive' ? plan()?.plan?.parity : '';
    return [step(2, t('pools.step2')),
      h('ul.picks', { role: 'radiogroup', 'aria-label': t('pools.how_keep') }, ways().map((g) => h('li', h('label', { class: say(g) ? 'no' : null },
        h('input', { type: 'radio', name: 'way', value: g, checked: s.goal === g, disabled: Boolean(say(g)), 'data-testid': `pool-goal-${g}`, onchange: () => { s.goal = g; draw(); } }),
        h('span', h('b', wayName(g)), h('small', say(g) || note(g))), g === best() && n > 1 ? h('small.st-end', t('pools.advise')) : null)))),
      h('div.st-plates', { 'aria-hidden': 'true' }, chosen().map((c) => { const d = driveOfId(c); return h('span', { class: c.id === shield ? 'guard' : null }, art.plate({ label: labelOf(d).slice(-3), kind: diskKind(d) }), c.id === shield ? icon('shield') : null, h('small', bytes(c.size))); })),
      h('p.mut', wayText(s.goal, n)), sum(),
      h('ul.picks', h('li', h('label', { class: noCrypt ? 'no' : null },
        h('input', { type: 'checkbox', checked: s.crypt && !noCrypt, disabled: Boolean(noCrypt), 'data-testid': 'pool-encrypt', onchange: (ev) => { s.crypt = ev.target.checked; draw(); } }),
        icon('lock'), h('span', h('b', t('pool.encrypt')), h('small', noCrypt || t('pool.encrypt_hint'))))))];
  };

  const giveName = () => {
    const full = chosen().filter((c) => c.has_data || c.copies);
    const folder = s.goal !== 'archive' && store.get('sharing').enabled;
    return [step(3, t('pools.step3')), nameField,
      folder ? h('ul.picks', h('li', h('label', h('input', { type: 'checkbox', checked: s.folder, 'data-testid': 'pool-folder', onchange: (ev) => { s.folder = ev.target.checked; } }),
        obj('folder', 'ok', 'x24'), h('span', h('b', t('pools.make_folder')), h('small', t('pools.make_folder_hint')))))) : null,
      sum(), s.crypt && s.goal !== 'archive' ? h('p.mut', t('pools.key_comes')) : null,
      full.length ? h('div.st-erase', { 'data-testid': 'pool-erase-box' }, wipeLine(full),
        h('label', h('input', { type: 'checkbox', checked: s.wiped, 'data-testid': 'erase-copies', onchange: (ev) => { s.wiped = ev.target.checked; sync(); } }), t('pools.wipe_ok'))) : h('p.mut', t('pools.empty_ok')),
      pwField];
  };

  const TITLES = () => [free().length ? t('pools.which_disks') : t('pool.create'), t('pools.how_keep'), t('pools.what_name')];
  const win = () => body.closest('dialog');
  function sync() {
    const w = win();
    if (!w) return;
    const [back, next] = w.querySelectorAll('.barrow .btn');
    const none = !free().length && s.step === 1;
    w.querySelector('h2').textContent = TITLES()[s.step - 1];
    back.querySelector('.label').textContent = s.step > 1 ? t('pools.back') : none ? t('common.close') : t('common.cancel');
    next.querySelector('.label').textContent = s.step < 3 ? t('pools.next') : t('pool.create');
    next.hidden = none;
    const full = chosen().some((c) => c.has_data || c.copies);
    next.disabled = s.step === 1 ? !s.ids.size : s.step === 2 ? !plan()?.plan : !s.name || !pw.value || (full && !s.wiped);
  }
  function draw() {
    keepFocus(area, () => area.replaceChildren(...[[null, pickDisks, pickWay, giveName][s.step]()].flat(3).filter(Boolean)));
    sync();
  }
  function go(n) {
    s.step = n;
    err.hidden = true;
    draw();
    const to = n === 3 ? name : area.querySelector('input:checked, input:not([disabled])');
    (to || win().querySelector('.barrow .btn:last-child')).focus();
    win().querySelector('.dialog-body').scrollTop = 0;
  }

  async function create() {
    if (!NAME_RE.test(s.name)) { nameField.setError(t('pool.bad_name')); return false; }
    if (taken().includes(s.name)) { nameField.setError(t('pool.name_taken', { name: s.name })); return false; }
    nameField.setError('');
    pwField.setError('');
    err.hidden = true;
    wait.hidden = false;
    const disks = chosen();
    const crypt = s.crypt && s.goal !== 'archive';
    const folder = s.folder && s.goal !== 'archive' && store.get('sharing').enabled;
    try {
      const r = await call(() => post('/api/v1/storage/pools', {
        name: s.name, goal: s.goal, disks: disks.map((c) => c.id), ...(disks.some((c) => c.copies) ? { erase_copies: true } : {}), ...(crypt ? { encrypt: true } : {}), admin_password: pw.value,
      }, { label: t('pool.task_create', { name: s.name }), timeout: SLOW }));
      made = { name: s.name, goal: s.goal, plan: (r && r.plan) || plan()?.plan || {}, key: r && r.recovery_key, crypt, folder: '' };
      if (folder) made.folder = await firstFolder(s.name);
      // Without a place of their own the films would not be seen. The first steps make it if this fails.
      if (ctx.features.media) await filmPlace().catch(() => {});
      return true;
    } catch (e) {
      if (!body.isConnected) throw e; // the window is closed: a message
      if (e.code === 'wrong_admin_password') pwField.setError(errText(e));
      else if (!(e instanceof ApiError && e.status === 401)) { err.textContent = errText(e); err.hidden = false; err.scrollIntoView({ block: 'nearest' }); }
      return false;
    } finally {
      wait.hidden = true;
      await refresh();
    }
  }

  const off = store.subscribe(['storage', 'disks'], () => {
    const now = free().map((c) => c.id).join(' ');
    if (now === s.known || wait.hidden === false || made) return;
    s.known = now;
    for (const id of [...s.ids]) if (!free().some((c) => c.id === id)) s.ids.delete(id);
    if (s.step === 1) { count(); draw(); }
  }, { now: false });

  area.append(...[pickDisks()].flat(3).filter(Boolean));
  body.addEventListener('input', sync);
  let work = null;
  const closed = dialog({
    title: TITLES()[0], testid: 'pool-wizard', wide: true, body,
    buttons: [
      { label: t('common.cancel'), onClick: () => { if (s.step === 1 || !wait.hidden) return 'close'; go(s.step - 1); return false; } },
      { label: t('pools.next'), kind: 'primary', testid: 'confirm', onClick: () => { if (s.step < 3) { go(s.step + 1); return false; } work = create(); return work; } },
    ],
  });
  count();
  sync();
  await closed;
  seq++;
  // Closed while the server works: it goes on, and its key must still be told.
  if (work) await work.catch(() => {}); // the button has told why
  off();
  if (!made) return;
  if (made.key) await showKey(made.key, made.name);
  else if (made.crypt) toast(t('pool.key_missed', { name: made.name }), 'warn', { ms: 15000 });
  await ready(ctx, made);
}

/** The first shared folder of a new storage; without it the storage is still made. */
async function firstFolder(pool) {
  const have = (store.data('sharing')?.shares || []).map((x) => x.name);
  const base = t('pools.folder_name');
  const name = have.includes(base) ? `${base} ${pool}` : base;
  try {
    await post('/api/v1/sharing/folders', { name, pool, everyone: 'write', trash: true, versions: true, people: {}, adopt: false }, { label: t('folder.task_create', { name }), timeout: SLOW });
    return name;
  } catch { toast(t('pools.folder_failed'), 'warn', { ms: 12000 }); return ''; }
}

const use = (i, title, note, href) => ({ i, title, note, href });
async function ready(ctx, made) {
  const ref = `${made.goal === 'archive' ? 'archive' : 'pool'}/${made.name}`;
  const open = made.goal === 'archive' ? archiveHref(made.name) : poolHref(made.name);
  const next = [
    made.folder ? use('folder', t('pools.next_folder', { name: made.folder }), t('pools.next_folder_hint'), `#/shares/${enc(made.folder)}`) : null,
    ctx.features.media ? use('movie', t('pools.next_library'), t('pools.next_library_hint'), '#/library') : null,
    ctx.features.backups && made.goal !== 'archive' ? use('copy', t('pools.next_backup'), t('pools.next_backup_hint'), '#/backups') : null,
  ].filter(Boolean);
  const list = h('ul.st-lines', next.map((x) => h('li', h('a.st-line', { href: x.href }, icon(x.i), h('span', h('b', x.title), h('small', x.note)), icon('chevron-right')))));
  const asked = dialog({
    title: t('pools.done', { name: made.name }), testid: 'pool-done', wide: true,
    body: h('div.stack', h('div.st-made', find(ref) ? disksOf(ref, 4) : null, h('div', h('b', t('pools.room', { size: bytes(made.plan.capacity) })), h('p', guardText(made.plan.tolerates || 0)))), list),
    buttons: [{ label: t('pools.open_it'), value: 'open', testid: 'pool-open' }, { label: t('common.done'), kind: 'primary', value: null }],
  });
  list.addEventListener('click', (ev) => { if (ev.target.closest('a')) list.closest('dialog').dispatchEvent(new Event('cancel', { cancelable: true })); });
  if (await asked === 'open') ctx.navigate(open);
}

export const createPool = (ctx, o) => exclusive('create', () => run(ctx, o));
/** The button of the page of storages. */
export const createButton = (ctx, { primary = true, testid = 'pool-add' } = {}) => button({
  label: t('pool.create'), icon: primary ? 'add' : undefined, kind: primary ? 'primary' : '', testid, busyNow: inflight.has('create'), onClick: () => createPool(ctx),
});
registerCreate(10, (ctx) => ({ id: 'storage', label: t('create.storage'), long: t('pool.create'), hint: t('create.storage_hint'), sign: 'pool', run: () => createPool(ctx) }));
