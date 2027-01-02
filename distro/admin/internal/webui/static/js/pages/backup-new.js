// SPDX-License-Identifier: MPL-2.0
// A new copy in three steps (what, where, its name), the copies of a server that is gone,
// and the recovery key: shown once, its end is typed back.

import { ApiError, get, post, put } from '../api.js';
import { store } from '../store.js';
import {
  tailOf, bytes, button, copyButton, dialog, errText, field, fold, h, icon, keepFocus, obj, select, spinner, t, tn, toast, uid,
} from '../ui.js';
import { sourceWord } from '../words.js';
import { attempt, enc, errorLine, passwordField, pick, placeError, repoWord, secured, SLOW, targetHref } from './backup-words.js';

// --- the recovery key ------------------------------------------------------------------------

function recoveryFile(b, key) {
  const repo = repoWord(b);
  return [t('bk.file_title', { name: b.name }), '', t('bk.file_key', { key }), t('bk.file_place', { place: repo }), '',
    t('bk.file_kinolune'), '', t('bk.file_restic'), `restic -r "${repo}" snapshots`, `restic -r "${repo}" restore latest --target restored`, ''].join('\r\n');
}

/** Shows the key once and asks for its last group: without it the copies cannot be read on another machine. */
async function showKey(b, key) {
  const input = h('input', { autocomplete: 'off', spellcheck: 'false', autocapitalize: 'characters', maxlength: 6, 'data-testid': 'recovery-tail' });
  const tail = field({ label: t('bk.key_type'), control: input, hint: b.confirmed ? t('bk.renew_type_hint') : t('bk.key_type_hint') });
  const save = () => {
    const url = URL.createObjectURL(new Blob([recoveryFile(b, key)], { type: 'text/plain;charset=utf-8' }));
    h('a', { href: url, download: `kinolune-recovery-${b.id}.txt` }).click();
    setTimeout(() => URL.revokeObjectURL(url), 10000);
  };
  const ok = await dialog({
    title: t('bk.key_title'), testid: 'recovery-key', wide: true,
    body: h('div.stack', h('p', t('bk.key_text')),
      h('p.st-key', { 'data-testid': 'recovery-key-value' }, key.split('-').map((g) => h('span', g))),
      h('div.go', copyButton(key, t('bk.key_what')), button({ label: t('bk.key_save'), icon: 'download', small: true, onClick: save, testid: 'recovery-save' })),
      h('p.st-warn', icon('info'), h('span', t('bk.key_warning'))), tail),
    buttons: [{ label: t('bk.key_later'), value: null }, {
      label: t('bk.key_done'), kind: 'primary', testid: 'confirm',
      onClick: async () => {
        tail.setError('');
        try {
          await post(`/api/v1/backups/${enc(b.id)}/confirm`, { group: input.value.trim() }, { label: t('bk.task_confirm', { name: b.name }) });
          return true;
        } catch (e) {
          tail.setError(e instanceof ApiError && e.code === 'bad_request' ? t('bk.key_wrong') : errText(e));
          return false;
        }
      },
    }],
  });
  await store.refresh(['backups']);
  if (!ok) toast(b.confirmed ? t('bk.renew_skipped') : t('bk.key_skipped'), 'info', { ms: 10000 });
  return Boolean(ok);
}

export async function renewKey(b) {
  let key = '';
  await secured({
    title: t('bk.renew_q'), testid: 'renew-key', ok: t('bk.renew_do'), body: h('p', t('bk.renew_text', { name: b.name })),
    run: async (pw) => { key = (await post(`/api/v1/backups/${enc(b.id)}/recovery-key`, { admin_password: pw }, { label: t('bk.task_renew', { name: b.name }), timeout: SLOW })).recovery_key; },
  });
  if (key) await showKey(b, key);
}

// --- what and how often ------------------------------------------------------------------------

function sourceRows(all, picked, onChange = () => {}) {
  const pools = store.data('storage')?.pools || [];
  const note = (s) => {
    const [pool, sv] = s.split('/');
    const p = pools.find((x) => x.name === pool);
    if (s === 'users') return t('bk.src_users_hint');
    if (sv !== 'media') return '';
    return p?.size ? t('bk.src_media_hint', { used: bytes(p.size - p.free, { zero: true }) }) : t('bk.src_media_hint0');
  };
  return h('ul.picks', { role: 'group', 'aria-label': t('bk.what') }, all.map((s) => pick({
    type: 'checkbox', value: s, checked: picked.has(s), title: sourceWord(s), note: note(s), sign: obj(s === 'users' ? 'person' : 'folder', 'ok', 'x24'), testid: `source-${s.replace('/', '-')}`,
    onChange: (on) => { if (on) picked.add(s); else picked.delete(s); onChange(); },
  })));
}
function schedule(every, time) {
  const ev = select({ options: [{ value: 'daily', label: t('bk.daily') }, { value: 'weekly', label: t('bk.weekly') }], value: every, testid: 'backup-every' });
  const tm = h('input', { type: 'time', value: time, required: true, 'data-testid': 'backup-at' });
  return { get: () => ({ every: ev.value, at: tm.value || time }), el: h('div.s-pair', field({ label: t('bk.every'), control: ev }), field({ label: t('bk.at'), control: tm })) };
}

export async function changeBackup(b) {
  const picked = new Set(b.sources);
  const all = [...new Set([...(store.data('backups')?.sources || []), ...b.sources])];
  const sch = schedule(b.every, b.at);
  const on = h('input', { type: 'checkbox', checked: b.enabled, 'data-testid': 'backup-enabled' });
  const done = await secured({
    title: t('bk.settings_of', { name: b.name }), testid: 'backup-settings', wide: true, ok: t('common.save'),
    body: [h('ul.picks', h('li', h('label', on, h('span', h('b', t('bk.enabled')))))), sch.el, h('h3', t('bk.what')), sourceRows(all, picked)],
    check: () => (picked.size ? '' : t('bk.pick_source')),
    run: (pw) => put(`/api/v1/backups/${enc(b.id)}`, { sources: [...picked], ...sch.get(), enabled: on.checked, admin_password: pw }, { label: t('bk.task_change', { name: b.name }) }),
  });
  if (!done) return;
  toast(t('common.saved'), 'ok');
  await store.refresh(['backups']);
}

// --- the wizard ----------------------------------------------------------------------------------

/**
 * One window, several steps. step: { title, about(), draw() → nodes, ready() → bool, next() → may go on (async), focus }.
 * Resolves what next() of the last step gave, or null.
 */
function steps(list, { testid }) {
  let at = 0;
  const area = h('div.stack.st-win');
  const win = () => area.closest('dialog');
  const sync = () => {
    const w = win();
    if (!w) return;
    const [back, next] = w.querySelectorAll('.barrow .btn');
    w.querySelector('h2').textContent = list[at].title;
    back.querySelector('.label').textContent = at ? t('bk.back_step') : t('common.cancel');
    next.querySelector('.label').textContent = list[at].ok || t('pools.next');
    next.disabled = Boolean(list[at].ready && !list[at].ready());
  };
  const fill = () => area.replaceChildren(h('p.st-step', { role: 'status' }, t('bk.step', { n: at + 1, all: list.length, text: list[at].about() })), ...[list[at].draw()].flat(3).filter(Boolean));
  const go = (n) => {
    at = n;
    fill();
    sync();
    (area.querySelector(list[at].focus || 'input:checked, input:not([disabled])') || win().querySelector('.barrow .btn:last-child')).focus();
    win().querySelector('.dialog-body').scrollTop = 0;
  };
  area.addEventListener('input', () => sync());
  fill();
  const done = dialog({
    title: list[0].title, testid, wide: true, body: area,
    buttons: [
      { label: t('common.cancel'), testid: 'wizard-back', onClick: () => { if (!at) return 'close'; go(at - 1); return false; } },
      {
        label: t('pools.next'), kind: 'primary', testid: 'confirm',
        onClick: async () => {
          const r = list[at].next ? await list[at].next() : true;
          if (!r || at === list.length - 1) return r;
          if (area.isConnected) go(at + 1);
          return false;
        },
      },
    ],
  });
  sync();
  return { sync, done: done.then((r) => (r === 'close' ? null : r)), redraw: () => { keepFocus(area, fill); sync(); }, open: () => area.isConnected, at: () => at };
}

/** A new copy, or (connect) the copies of another server by their recovery key. Resolves { target, recovery_key } or null. */
async function wizard(connect, first) {
  const bk = store.data('backups') || {};
  const all = bk.sources || [];
  const copied = new Set((bk.targets || []).flatMap((b) => b.sources));
  // Everything but films, and first of all what has no copy yet.
  const dear = all.filter((s) => !s.endsWith('/media'));
  const bare = dear.filter((s) => !copied.has(s));
  const picked = new Set(first ? [first] : bare.length ? bare : dear);
  let places = await get('/api/v1/backups/disks');
  const disks = () => places.disks || [];
  const free = () => (places.free || []).filter((d) => !disks().some((x) => x.device.startsWith(d.device)));
  let to = ''; // 's3', 'sftp', 'usb:<uuid>' or 'new:<id>'
  const some = disks().find((d) => !d.mounted);
  if (some) to = `usb:${some.uuid}`;
  const blank = () => (to.startsWith('new:') ? free().find((d) => `new:${d.id}` === to) : null);

  const input = (testid, value = '', attrs = {}) => h('input', { autocomplete: 'off', spellcheck: 'false', autocapitalize: 'none', value, 'data-testid': testid, ...attrs });
  const f = {
    endpoint: field({ label: t('bk.s3_endpoint'), control: input('s3-endpoint', '', { placeholder: 'https://s3.example.com', type: 'url' }), hint: t('bk.s3_endpoint_hint') }),
    bucket: field({ label: t('bk.s3_bucket'), control: input('s3-bucket') }), prefix: field({ label: t('bk.s3_prefix'), control: input('s3-prefix', connect ? '' : `kinolune/${bk.nas || 'nas'}`) }),
    access_key: field({ label: t('bk.s3_access'), control: input('s3-access') }), secret_key: field({ label: t('bk.s3_hidden'), control: input('s3-secret', '', { type: 'password', autocomplete: 'new-password' }) }),
    region: field({ label: t('bk.s3_region'), control: input('s3-region'), hint: t('bk.s3_region_hint') }),
    host: field({ label: t('bk.sftp_host'), control: input('sftp-host', '', { placeholder: '192.168.1.20', inputmode: 'url' }) }), port: field({ label: t('bk.sftp_port'), control: input('sftp-port', '22', { inputmode: 'numeric', maxlength: 5 }) }),
    user: field({ label: t('bk.sftp_user'), control: input('sftp-user'), hint: t('bk.sftp_user_hint') }), path: field({ label: t('bk.folder'), control: input('sftp-path', connect ? '' : `kinolune/${bk.nas || 'nas'}`), hint: t('bk.sftp_path_hint') }),
    password: field({ label: t('bk.sftp_password'), control: input('sftp-password', '', { type: 'password', autocomplete: 'new-password', maxlength: 256 }), hint: t('bk.sftp_password_hint') }),
    name: field({ label: t('bk.name'), control: input('backup-name', '', { maxlength: 40 }), hint: t('bk.name_hint') }),
    key: field({ label: t('bk.key_field'), control: input('connect-key', '', { autocapitalize: 'characters', class: 'mono' }), hint: t('bk.key_field_hint') }),
  };
  const val = (k) => f[k].control.value.trim();
  const filled = (keys) => { const bad = keys.filter((k) => !val(k)); for (const k of keys) f[k].setError(bad.includes(k) ? t('common.required') : ''); if (bad.length) f[bad[0]].control.focus(); return !bad.length; };
  const pw = passwordField();
  const [err, say] = errorLine();
  const sch = schedule('daily', '03:00');
  const wiped = h('input', { type: 'checkbox', 'data-testid': 'backup-erase' });
  const more = fold(t('bk.s3_more'), f.region, connect ? null : h('p.caption', t('bk.s3_advice')));
  const radio = uid('to');
  let found = [];
  let seen = null; // what the other NAS says of itself
  let folder = '';
  let named = false;
  let work = null;
  f.name.control.addEventListener('input', () => { named = true; });

  const where = () => {
    const row = (id, title, note, sign, testid, off) => pick({ name: radio, value: id, checked: to === id, title, note, sign, testid, off, onChange: () => { to = id; say(''); wiped.checked = false; w.redraw(); } });
    const cloud = to === 's3' ? h('div.s-own', f.endpoint, h('div.s-two', f.bucket, f.prefix), h('div.s-two', f.access_key, f.secret_key), more) : null;
    const other = to === 'sftp' ? h('div.s-own', h('div.s-two', f.host, f.port), h('div.s-two', f.user, f.path), connect ? null : h('p.caption', t('bk.sftp_advice'))) : null;
    const blanks = connect ? [] : free();
    // A disk is the simplest way: what to do for it comes before the other servers and their keys.
    return [disks().length || (free().length && !connect) ? null : h('p.wait', { role: 'status' }, spinner(), t('bk.wait_disk')),
      h('div.stack', { role: 'radiogroup', 'aria-label': t('bk.where') }, h('ul.picks',
      disks().map((d) => row(`usb:${d.uuid}`, d.label || d.model || d.device, [d.label ? d.model : '', bytes(d.size)].filter(Boolean).join(', '), obj('disk', 'ok', 'x24'), `backup-disk-${d.uuid}`, d.mounted ? t('bk.mounted') : '')),
      row('sftp', t('bk.kind_sftp'), t('bk.kind_sftp_hint'), obj('server', 'ok', 'x24'), 'kind-sftp'), other && h('li', other),
      row('s3', t('bk.kind_s3'), t('bk.kind_s3_hint'), obj('network', 'ok', 'x24'), 'kind-s3')), cloud,
      blanks.length ? [h('h3', t('bk.or_wipe')), h('ul.picks', blanks.map((d) => row(`new:${d.id}`, d.model || d.id, [bytes(d.size), tailOf(d), (d.labels || []).join(', '), d.copies ? t('bk.disk_has_copies') : t('bk.disk_will_wipe')].filter(Boolean).join(', '), obj('disk', 'ok', 'x24'), `backup-format-${d.id}`)))] : null),
    err];
  };
  const port = () => Number(val('port') || 22);
  const placed = () => (to === 'sftp' ? filled(['host', 'user', 'path']) && (port() >= 1 && port() <= 65535 || (f.port.setError(t('bk.number_range', { min: 1, max: 65535 })), false)) : to === 's3' ? filled(['endpoint', 'bucket', 'prefix', 'access_key', 'secret_key']) : true);
  const suggest = () => {
    if (named) return;
    const d = disks().find((x) => `usb:${x.uuid}` === to) || blank();
    f.name.control.value = (to === 's3' ? t('bk.cloud_name') : to === 'sftp' ? val('host') : d?.label || d?.model || '').slice(0, 40);
  };
  const place = () => (to === 'sftp' ? { kind: 'sftp', host: val('host'), port: port(), user: val('user'), path: val('path').replace(/\/+$/, ''), host_key: seen.host_key, password: f.password.control.value } : to === 's3' ? { kind: 's3', ...Object.fromEntries(['endpoint', 'bucket', 'prefix', 'region', 'access_key', 'secret_key'].map((k) => [k, val(k)])) } : { kind: 'usb', disk: to.slice(4), folder });

  const create = (path, extra, label) => (work = attempt(async (password) => {
    const d = blank();
    if (d) {
      const r = await post('/api/v1/backups/disks/format', { disk: d.id, ...(d.copies ? { erase_copies: true } : {}), admin_password: password }, { label: t('bk.task_format'), timeout: SLOW });
      // The disk is ready: another try does not erase it again.
      places = { disks: [...disks(), { uuid: r.uuid, device: d.device, model: d.model, size: d.size }], free: (places.free || []).filter((x) => x.id !== d.id) };
      to = `usb:${r.uuid}`;
    }
    return post(path, { name: val('name'), ...place(), sources: [...picked], ...sch.get(), ...extra, admin_password: password }, { label, timeout: SLOW });
  }, pw, say));

  // The other NAS before it is trusted: its fingerprint, and how it lets us in.
  const trust = {
    title: t('bk.sftp_check'), about: () => val('host'), ok: t('bk.sftp_trust'), focus: '[data-testid="sftp-password"]',
    draw: () => {
      const line = `restrict ${seen.public_key}`;
      return [h('p', t('bk.sftp_finger')), h('p.b-print', { 'data-testid': 'sftp-fingerprint' }, seen.fingerprint), f.password,
        fold(t('bk.sftp_by_hand'), h('p', t('bk.sftp_by_hand_text', { user: val('user') })), h('pre.code', { 'data-testid': 'sftp-key' }, line), h('div.go', copyButton(line, t('bk.sftp_our_key'))))];
    },
  };
  const last = connect ? {
    title: t('bk.connect_key_title'), about: () => t('bk.connect_key_about'), ok: t('bk.connect_do'), focus: '[data-testid="connect-key"]',
    draw: () => [found.length > 1 ? field({ label: t('bk.scan_nas'), control: select({ options: found.map((x) => ({ value: x, label: x })), value: folder, testid: 'connect-nas', onChange: (v) => { folder = v; } }) }) : null, f.key, f.name, pw, err],
    next: async () => filled(['key', 'name']) && create('/api/v1/backups/connect', { enabled: false, recovery_key: val('key') }, t('bk.task_connect', { name: val('name') })),
  } : {
    title: t('bk.name_title'), about: () => t('bk.name_about'), ok: t('bk.add_do'), focus: '[data-testid="backup-name"]',
    draw: () => {
      const d = blank();
      return [f.name, d ? h('div.st-erase', h('p.st-warn', { class: d.copies ? 'bad' : null }, icon('info'), h('span', d.copies ? t('bk.erase_copies_text', { model: d.model || d.id }) : t('bk.format_confirm', { model: d.model || d.id }))), h('label', wiped, t('bk.erase_ok'))) : null,
        h('p.mut', t('bk.key_comes')), pw, err];
    },
    ready: () => !blank() || wiped.checked,
    next: async () => filled(['name']) && create('/api/v1/backups', { enabled: true }, t('bk.task_add', { name: val('name') })),
  };
  const list = [
    connect ? null : { title: t('bk.what_q'), about: () => t('bk.what_about'), draw: () => (all.length ? [sourceRows(all, picked, () => w.sync()), store.data('apps')?.apps?.length ? h('p.mut', t('bk.apps_not')) : null, sch.el] : [h('p', t('bk.no_sources'))]), ready: () => picked.size > 0 },
    {
      title: connect ? t('bk.connect_where') : t('bk.where_q'), about: () => (connect ? t('bk.connect_about') : [...picked].map(sourceWord).join(', ')), draw: where, ready: () => Boolean(to),
      next: async () => {
        say('');
        if (!placed()) return false;
        if (list.includes(trust)) list.splice(list.indexOf(trust), 1);
        if (to === 'sftp') {
          try { seen = await post('/api/v1/backups/host', { host: val('host'), port: port() }, { label: t('bk.task_host', { host: val('host') }), timeout: SLOW }); } catch (e) { say(placeError(e)); return false; }
          list.splice(-1, 0, trust);
        }
        if (connect && to.startsWith('usb:')) {
          try { found = (await post('/api/v1/backups/disks/scan', { disk: to.slice(4) }, { label: t('bk.task_scan'), timeout: SLOW })).folders || []; } catch (e) { say(errText(e)); return false; }
          if (!found.length) { say(t('bk.scan_none')); return false; }
          folder = found[0];
        }
        suggest();
        return true;
      },
    }, last,
  ].filter(Boolean);
  const w = steps(list, { testid: 'backup-wizard' });
  // A disk plugged in while the window is open shows up by itself.
  const timer = setInterval(async () => {
    if (w.at() !== (connect ? 0 : 1)) return;
    try {
      const now = await get('/api/v1/backups/disks');
      if (JSON.stringify(now) === JSON.stringify(places) || !w.open()) return;
      places = now;
      if (!['s3', 'sftp'].includes(to) && !disks().some((d) => `usb:${d.uuid}` === to) && !blank()) to = '';
      const came = disks().find((d) => !d.mounted);
      if (!to && came) to = `usb:${came.uuid}`;
      w.redraw();
    } catch { /* the next time */ }
  }, 5000);
  let made = await w.done;
  clearInterval(timer);
  // Closed while the server works: it goes on, and the recovery key must still be told.
  if (!made && work) made = await work.catch(() => null) || null;
  await store.refresh(['backups']);
  return made;
}

let open = false;
/** Only one wizard at a time. */
async function once(fn) {
  if (open) return;
  open = true;
  try { await fn(); } finally { open = false; }
}

export const addBackup = (ctx, first) => once(async () => {
  const r = await wizard(false, typeof first === 'string' ? first : '');
  if (!r) return;
  if (await showKey(r.target, r.recovery_key)) await runNow(r.target);
  if (ctx.alive()) ctx.navigate(targetHref(r.target.id));
});
export const connectBackup = (ctx) => once(async () => {
  const r = await wizard(true);
  if (!r) return;
  toast(tn('bk.connected', r.target.status.copies.length), 'ok');
  if (ctx.alive()) ctx.navigate(targetHref(r.target.id));
});

export async function runNow(b) {
  await post(`/api/v1/backups/${enc(b.id)}/run`, undefined, { label: t('bk.task_run', { name: b.name }) });
  toast(t('bk.started', { name: b.name }), 'ok');
  await store.refresh(['backups']);
}
export async function stopNow(b) {
  await post(`/api/v1/backups/${enc(b.id)}/stop`, undefined, { label: t('bk.task_stop', { name: b.name }) });
  toast(t('bk.stopping'), 'info');
  await store.refresh(['backups']);
  setTimeout(() => store.refresh(['backups']), 2500);
}
