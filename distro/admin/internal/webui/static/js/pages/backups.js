// SPDX-License-Identifier: MPL-2.0
// Backups and versions of files (DIST-027), feature "backups": the group
// (what is restored now, the backups, the versions), one backup, the versions
// of a folder and the files of one version. Data: the `backups` and
// `snapshots` store sources. The first action everywhere is "Restore".

import { ApiError, del, get, post, put } from '../api.js';
import { levels, store, worst, poolTitle } from '../store.js';
import {
  alert, bytes, button, caption, confirmDialog, copyButton, dateTime, dialog, empty, errText, errorBox, field, formDialog, h, kv,
  linkButton, meter, num, panel, percent, relTime, select, skeleton, status, t, table, tag, tn, toast, uid,
} from '../ui.js';
import { askCopies, choice, exclusive, inflight, levelWord, liveHeader, ready, retry, slot, staleNote, withAdminPassword } from './storage.js';

const enc = encodeURIComponent;
const KEYS = ['backups', 'snapshots'];
/** Opening a repository on a slow disk or link takes longer than other calls. */
const SLOW = 5 * 60 * 1000;
const targetHref = (id) => `#/backups/to/${enc(id)}`;
const versionsHref = (s, id) => `#/backups/versions/${enc(s.pool)}/${enc(s.subvolume)}${id ? `/${enc(id)}` : ''}`;
const at = (x) => (x ? dateTime(x) : '—');

// --- words ----------------------------------------------------------------------------------

/** "users", "tank/photos" → words. */
export function sourceWord(src) {
  if (src === 'users' || src === '@system/users') return t('bk.src_users');
  const [name, sv] = String(src).split('/');
  const pool = poolTitle(name);
  return ({ media: t('bk.src_media', { pool }), photos: t('bk.src_photos', { pool }), shares: t('bk.src_shares', { pool }) })[sv] || src;
}
const folderWord = (s) => sourceWord(`${s.pool}/${s.subvolume}`);

function reasonWord(code) {
  return ({
    full: t('bk.err_full'), auth: t('bk.err_auth'), network: t('bk.err_network'), disk: t('bk.err_disk'), key: t('bk.err_key'),
    missing: t('bk.err_missing'), partial: t('bk.err_partial'), stopped: t('bk.err_stopped'), canceled: t('bk.err_canceled'), damaged: t('bk.err_damaged'), mismatch: t('bk.err_mismatch'),
    host_key: t('bk.err_host_key'), no_shell: t('bk.err_no_shell'),
  })[code] || t('bk.err_other');
}

function phaseWord(p) {
  return ({ backup: t('bk.phase_backup'), prune: t('bk.phase_prune'), check: t('bk.phase_check'), trial: t('bk.phase_trial') })[p] || t('bk.running');
}

function targetWord(b) {
  const st = b.status;
  if (st.running) return st.phase === 'backup' && st.percent > 0 ? `${phaseWord(st.phase)} ${percent(st.percent)}` : phaseWord(st.phase);
  if (!b.confirmed) return t('bk.unconfirmed');
  if (st.check_error) return t('bk.damaged');
  if (st.error === 'canceled') return t('bk.canceled');
  if (st.error) return t('bk.failed');
  if (!b.enabled) return t('bk.off');
  if (!st.success) return t('bk.never');
  return t('bk.good');
}

const whenWord = (b) => (b.every === 'weekly' ? t('bk.weekly_at', { at: b.at }) : t('bk.daily_at', { at: b.at }));
const kindWord = (b) => ({ s3: t('bk.kind_s3'), sftp: t('bk.kind_sftp') })[b.kind] || t('bk.kind_usb');
/** Where in the place the copies are. */
const placeWord = (b) => (b.kind === 's3' ? `${b.bucket}/${b.prefix}` : b.kind === 'sftp' ? b.path : `Kinolune Backup/${b.folder}`);
/** The address as restic takes it. */
function repoWord(b) {
  if (b.kind === 's3') return `s3:${b.endpoint.replace(/\/$/, '')}/${b.bucket}/${b.prefix}`;
  if (b.kind === 'sftp') return `sftp://${b.user}@${b.host.includes(':') ? `[${b.host}]` : b.host}:${b.port || 22}/${b.path}`;
  return `Kinolune Backup/${b.folder}`;
}

/** Errors of a request to a place: "backup_auth" → words. */
function placeError(e) {
  if (e instanceof ApiError && String(e.code).startsWith('backup_')) return reasonWord(e.code.slice('backup_'.length));
  if (e instanceof ApiError && e.code === 'conflict' && e.message) return conflictWord(e.message);
  if (e instanceof ApiError && e.code === 'bad_request' && e.message) return t('bk.bad_request', { text: e.message });
  return errText(e);
}
function conflictWord(m) {
  if (/copies in this place/.test(m)) return t('bk.exists');
  if (/mounted/.test(m)) return t('bk.mounted');
  if (/create the users/.test(m)) return t('bk.need_users', { names: m.split(': ').pop() });
  return errText(new ApiError(409, 'conflict', m));
}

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
    const a = h('a', { href: url, download: `kinolune-recovery-${b.id}.txt` });
    a.click();
    setTimeout(() => URL.revokeObjectURL(url), 10000);
  };
  const ok = await dialog({
    title: t('bk.key_title'), testid: 'recovery-key', wide: true,
    body: h('div.stack',
      h('p', t('bk.key_text')),
      h('p.recovery-key.mono', { 'data-testid': 'recovery-key-value' }, key.split('-').map((g) => h('span', g))),
      h('div.row', copyButton(key, t('bk.key_what')), button({ label: t('bk.key_save'), icon: 'download', small: true, onClick: save, testid: 'recovery-save' })),
      alert('warn', t('bk.key_warning')),
      tail),
    buttons: [
      { label: t('bk.key_later'), value: null },
      {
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
      },
    ],
  });
  await store.refresh(['backups']);
  if (!ok) toast(b.confirmed ? t('bk.renew_skipped') : t('bk.key_skipped'), 'info', { ms: 10000 });
  return Boolean(ok);
}

async function renewKey(b) {
  let key = null;
  const ok = await withAdminPassword({
    intro: t('bk.renew_text', { name: b.name }), submit: t('bk.renew'),
    run: async (pw) => {
      try {
        key = (await post(`/api/v1/backups/${enc(b.id)}/recovery-key`, { admin_password: pw }, { label: t('bk.task_renew', { name: b.name }), timeout: SLOW })).recovery_key;
      } catch (e) { rethrow(e); }
    },
  });
  if (ok && key) await showKey(b, key);
}

/** Errors of a place in words; a wrong password goes on as it is (asked again). */
function rethrow(e) {
  if (e instanceof ApiError && e.code !== 'wrong_admin_password' && e.status !== 401) throw new Error(placeError(e));
  throw e;
}

// --- creating and connecting -----------------------------------------------------------------

function sourcesList(sources, picked) {
  const head = uid('src');
  const st = store.data('storage') || {};
  const el = h('div.stack.tight', { role: 'group', 'aria-labelledby': head }, sources.map((s) => {
    const [pool, sv] = s.split('/');
    const p = (st.pools || []).find((x) => x.name === pool);
    const used = p && p.size ? bytes(p.size - p.free, { zero: true }) : null;
    return choice({
      type: 'checkbox', value: s, checked: picked.has(s), label: sourceWord(s), testid: `source-${s.replace('/', '-')}`,
      hint: s === 'users' ? t('bk.src_users_hint') : sv === 'media' ? (used ? t('bk.src_media_hint', { used }) : t('bk.src_media_hint0')) : null,
      onChange: (on) => { if (on) picked.add(s); else picked.delete(s); },
    });
  }));
  return [h('h3', { id: head }, t('bk.what')), el];
}

function scheduleFields(every, time) {
  const ev = select({ options: [{ value: 'daily', label: t('bk.daily') }, { value: 'weekly', label: t('bk.weekly') }], value: every, testid: 'backup-every' });
  const tm = h('input', { type: 'time', value: time, required: true, 'data-testid': 'backup-at' });
  return { ev, tm, el: h('div.form-row', field({ label: t('bk.every'), control: ev }), field({ label: t('bk.at'), control: tm })) };
}

/**
 * A new backup, or (connect) the copies of another NAS by their recovery key.
 * Resolves the new target or null.
 */
async function placeWizard(connect) {
  const [bk, dk] = [store.data('backups') || {}, await get('/api/v1/backups/disks')];
  const disks = dk.disks || [];
  const free = (dk.free || []).filter((d) => !disks.some((x) => x.device.startsWith(d.device)));
  let kind = disks.length || free.length ? 'usb' : 's3';
  let disk = disks.length === 1 && !disks[0].mounted ? disks[0].uuid : null;
  let format = null;
  const picked = new Set((bk.sources || []).filter((s) => !s.endsWith('/media')));
  const err = h('div.alert.bad', { role: 'alert', hidden: true });
  const text = (testid, value, attrs = {}) => h('input', { autocomplete: 'off', spellcheck: 'false', autocapitalize: 'none', value, 'data-testid': testid, ...attrs });
  const f = {
    name: text('backup-name', '', { maxlength: 40 }),
    endpoint: text('s3-endpoint', '', { placeholder: 'https://s3.example.com', type: 'url' }),
    bucket: text('s3-bucket', ''), prefix: text('s3-prefix', connect ? '' : `kinolune/${bk.nas || 'nas'}`),
    region: text('s3-region', ''), access_key: text('s3-access', ''), secret_key: text('s3-secret', '', { type: 'password', autocomplete: 'new-password' }),
    host: text('sftp-host', '', { placeholder: '192.168.1.20', inputmode: 'url' }), port: text('sftp-port', '22', { inputmode: 'numeric', maxlength: 5 }),
    user: text('sftp-user', ''), path: text('sftp-path', connect ? '' : `kinolune/${bk.nas || 'nas'}`),
    key: text('connect-key', '', { autocapitalize: 'characters', class: 'mono' }),
  };
  const w = {
    name: field({ label: t('bk.name'), control: f.name, hint: t('bk.name_hint') }),
    endpoint: field({ label: t('bk.s3_endpoint'), control: f.endpoint, hint: t('bk.s3_endpoint_hint') }),
    bucket: field({ label: t('bk.s3_bucket'), control: f.bucket }), prefix: field({ label: t('bk.s3_prefix'), control: f.prefix }),
    region: field({ label: t('bk.s3_region'), control: f.region, hint: t('bk.s3_region_hint') }),
    access_key: field({ label: t('bk.s3_access'), control: f.access_key }), secret_key: field({ label: t('bk.s3_hidden'), control: f.secret_key }),
    host: field({ label: t('bk.sftp_host'), control: f.host }), port: field({ label: t('bk.sftp_port'), control: f.port }),
    user: field({ label: t('bk.sftp_user'), control: f.user, hint: t('bk.sftp_user_hint') }),
    path: field({ label: t('bk.folder'), control: f.path, hint: t('bk.sftp_path_hint') }),
    key: field({ label: t('bk.key_field'), control: f.key, hint: t('bk.key_field_hint') }),
  };
  const group = uid('disk');
  const usbBox = h('div.stack.tight', { role: 'radiogroup', 'aria-label': t('bk.disk') },
    disks.map((d) => choice({
      type: 'radio', name: group, value: d.uuid, checked: d.uuid === disk, label: d.label || d.model || d.device, testid: `backup-disk-${d.uuid}`,
      hint: [d.model, bytes(d.size), d.fs_type, d.mounted ? t('bk.disk_mounted') : null].filter(Boolean).join(' · '),
      onChange: () => { disk = d.uuid; format = null; },
    })),
    connect ? null : free.map((d) => choice({
      type: 'radio', name: group, value: d.id, checked: false, label: t('bk.disk_format', { model: d.model || d.id }), testid: `backup-format-${d.id}`,
      hint: [bytes(d.size), (d.labels || []).join(', '), d.copies ? t('pool.has_copies') : null, t('bk.disk_format_hint')].filter(Boolean).join(' · '), onChange: () => { format = d; disk = null; },
    })),
    disks.length || (free.length && !connect) ? null : caption(t('bk.no_disks')));
  const s3Box = h('div.stack', w.endpoint, h('div.form-row', w.bucket, w.prefix), w.region, h('div.form-row', w.access_key, w.secret_key), connect ? null : caption(t('bk.s3_advice')));
  const sftpBox = h('div.stack', h('div.form-row', w.host, w.port), w.user, w.path, connect ? null : caption(t('bk.sftp_advice')));
  const kindName = uid('kind');
  const show = () => { usbBox.hidden = kind !== 'usb'; s3Box.hidden = kind !== 's3'; sftpBox.hidden = kind !== 'sftp'; };
  show();
  const sch = scheduleFields('daily', '03:00');
  const body = h('div.stack',
    connect ? h('p', t('bk.connect_text')) : null,
    w.name,
    h('div.stack.tight', { role: 'radiogroup', 'aria-label': t('bk.where') },
      h('h3', t('bk.where')),
      choice({ type: 'radio', name: kindName, value: 'usb', checked: kind === 'usb', label: t('bk.kind_usb'), hint: connect ? null : t('bk.kind_usb_hint'), testid: 'kind-usb', onChange: () => { kind = 'usb'; show(); } }),
      choice({ type: 'radio', name: kindName, value: 'sftp', checked: kind === 'sftp', label: t('bk.kind_sftp'), hint: connect ? null : t('bk.kind_sftp_hint'), testid: 'kind-sftp', onChange: () => { kind = 'sftp'; show(); } }),
      choice({ type: 'radio', name: kindName, value: 's3', checked: kind === 's3', label: t('bk.kind_s3'), hint: connect ? null : t('bk.kind_s3_hint'), testid: 'kind-s3', onChange: () => { kind = 's3'; show(); } })),
    usbBox, sftpBox, s3Box,
    connect ? w.key : [sourcesList(bk.sources || [], picked), sch.el], err);
  const check = () => {
    for (const x of Object.values(w)) x.setError('');
    err.hidden = true;
    const need = ['name', ...(kind === 's3' ? ['endpoint', 'bucket', 'prefix', 'access_key', 'secret_key'] : kind === 'sftp' ? ['host', 'user', 'path'] : []), ...(connect ? ['key'] : [])];
    const bad = need.filter((k) => !f[k].value.trim());
    for (const k of bad) w[k].setError(t('common.required'));
    if (kind === 'sftp' && !(Number(f.port.value || 22) >= 1 && Number(f.port.value || 22) <= 65535)) { bad.push('port'); w.port.setError(t('bk.number_range', { min: 1, max: 65535 })); }
    const msg = kind === 'usb' && !disk && !format ? t('bk.pick_disk') : !connect && !picked.size ? t('bk.pick_source') : '';
    if (msg) { err.textContent = msg; err.hidden = false; }
    return !bad.length && !msg;
  };
  const go = await dialog({
    title: connect ? t('bk.connect') : t('bk.add'), testid: 'backup-wizard', wide: true, body,
    buttons: [{ label: t('common.cancel'), value: null }, { label: t('common.continue'), kind: 'primary', testid: 'confirm', onClick: check }],
  });
  if (!go) return null;
  const v = Object.fromEntries(Object.entries(f).map(([k, x]) => [k, x.value.trim()]));
  let folder = '';
  if (connect && kind === 'usb') {
    let found = [];
    try { found = (await post('/api/v1/backups/disks/scan', { disk }, { label: t('bk.task_scan'), timeout: SLOW })).folders; } catch (e) { rethrow(e); }
    if (!found.length) { toast(t('bk.scan_none'), 'bad'); return null; }
    folder = found[0];
    if (found.length > 1) {
      const r = await formDialog({ title: t('bk.scan_pick'), fields: [{ name: 'folder', label: t('bk.scan_nas'), type: 'select', options: found.map((x) => ({ value: x, label: x })) }], submit: { label: t('common.continue') } });
      if (!r) return null;
      folder = r.folder;
    }
  }
  let made = null;
  let sftp = null;
  if (kind === 'sftp') {
    sftp = { host: v.host, port: Number(v.port || 22), user: v.user, path: v.path.replace(/\/+$/, '') };
    try { sftp.seen = await post('/api/v1/backups/host', { host: sftp.host, port: sftp.port }, { label: t('bk.task_host', { host: sftp.host }), timeout: SLOW }); } catch (e) { toast(placeError(e), 'bad'); return null; }
  }
  const copies = format ? await askCopies([format]) : {};
  if (!copies) return null;
  const make = () => withAdminPassword({
    intro: format ? t('bk.format_confirm', { model: format.model || format.id }) : connect ? t('bk.connect_confirm') : t('bk.add_confirm', { name: v.name }),
    submit: format ? t('bk.format_and_add') : connect ? t('bk.connect_do') : t('bk.add_do'),
    run: async (pw) => {
      try {
        if (format) {
          disk = (await post('/api/v1/backups/disks/format', { disk: format.id, ...copies, admin_password: pw }, { label: t('bk.task_format'), timeout: SLOW })).uuid;
          format = null;
        }
        const place = kind === 's3' ? { endpoint: v.endpoint, bucket: v.bucket, prefix: v.prefix, region: v.region, access_key: v.access_key, secret_key: v.secret_key }
          : kind === 'sftp' ? { host: sftp.host, port: sftp.port, user: sftp.user, path: sftp.path, host_key: sftp.seen.host_key, password: sftp.password } : { disk, folder };
        const req = { name: v.name, kind, ...place, sources: [...picked], every: sch.ev.value, at: sch.tm.value || '03:00', enabled: !connect, admin_password: pw };
        if (connect) req.recovery_key = v.key;
        made = await post(connect ? '/api/v1/backups/connect' : '/api/v1/backups', req, { label: connect ? t('bk.task_connect', { name: v.name }) : t('bk.task_add', { name: v.name }), timeout: SLOW });
      } catch (e) { rethrow(e); }
    },
  });
  // After a refusal the owner comes back to the password of the other NAS, not to an empty form.
  for (;;) {
    if (kind === 'sftp') {
      sftp.password = await askOtherHost(sftp);
      if (sftp.password === null) return null;
    }
    await make();
    if (made || kind !== 'sftp') break;
  }
  await store.refresh(['backups']);
  return made;
}

/**
 * The other NAS before it is trusted: its fingerprint, and how it lets us in.
 * Resolves the password ('' when our key is already there) or null.
 */
async function askOtherHost(o) {
  const pass = h('input', { type: 'password', autocomplete: 'new-password', maxlength: 256, 'data-testid': 'sftp-password' });
  const ok = await dialog({
    title: t('bk.sftp_check', { host: o.host }), testid: 'sftp-check', wide: true,
    body: h('div.stack',
      h('p', t('bk.sftp_finger')),
      h('p.mono.wrap-any', { 'data-testid': 'sftp-fingerprint' }, o.seen.fingerprint),
      field({ label: t('bk.sftp_password', { user: o.user }), control: pass, hint: t('bk.sftp_password_hint') }),
      h('details', h('summary', t('bk.sftp_by_hand')),
        h('div.stack.tight', h('p', t('bk.sftp_by_hand_text', { user: o.user })),
          h('div.row', h('code.mono.wrap-any', { 'data-testid': 'sftp-key' }, `restrict ${o.seen.public_key}`), copyButton(`restrict ${o.seen.public_key}`, t('bk.sftp_our_key')))))),
    buttons: [{ label: t('common.cancel'), value: null }, { label: t('bk.sftp_trust'), kind: 'primary', testid: 'confirm', value: true }],
  });
  return ok ? pass.value : null;
}

async function addBackup(ctx) {
  const r = await placeWizard(false);
  if (!r) return;
  const sure = await showKey(r.target, r.recovery_key);
  if (sure) { await runNow(r.target); }
  if (ctx.alive()) ctx.navigate(targetHref(r.target.id));
}

async function connectBackup(ctx) {
  const r = await placeWizard(true);
  if (!r) return;
  toast(tn('bk.connected', r.target.status.copies.length), 'ok');
  if (ctx.alive()) ctx.navigate(targetHref(r.target.id));
}

async function runNow(b) {
  await post(`/api/v1/backups/${enc(b.id)}/run`, undefined, { label: t('bk.task_run', { name: b.name }) });
  toast(t('bk.started', { name: b.name }), 'ok');
  setTimeout(() => store.refresh(['backups']), 1500);
}

async function stopNow(b) {
  await post(`/api/v1/backups/${enc(b.id)}/stop`, undefined, { label: t('bk.task_stop', { name: b.name }) });
  toast(t('bk.stopping'), 'info');
  setTimeout(() => store.refresh(['backups']), 2500);
}

// --- restoring from a copy -------------------------------------------------------------------

async function restoreCopy(b, copy) {
  let info;
  try { info = await get(`/api/v1/backups/${enc(b.id)}/copies/${enc(copy.id)}`, { timeout: SLOW }); } catch (e) { rethrow(e); }
  const missing = info.missing_users || [];
  const folders = (store.data('snapshots') || {}).subvolumes || [];
  let source = copy.sources[0];
  const dest = h('div');
  let destSel = null;
  const draw = () => {
    if (source === 'users') { destSel = null; dest.replaceChildren(caption(t('bk.restore_users_to'))); return; }
    if (!folders.length) { destSel = null; dest.replaceChildren(alert('warn', t('bk.restore_no_pool'), ' ', h('a', { href: '#/storage' }, t('tree.storage')))); return; }
    const sv = source.split('/')[1];
    const first = folders.find((s) => `${s.pool}/${s.subvolume}` === source) || folders.find((s) => s.subvolume === sv) || folders[0];
    destSel = select({
      options: folders.map((s) => ({ value: `${s.pool}/${s.subvolume}`, label: folderWord(s) })),
      value: first && `${first.pool}/${first.subvolume}`,
      testid: 'restore-dest',
    });
    dest.replaceChildren(field({ label: t('bk.restore_to'), control: destSel }));
  };
  draw();
  const name = uid('rs');
  const err = h('div.field-err', { role: 'alert', hidden: true });
  const ok = await dialog({
    title: t('bk.restore_title', { time: dateTime(copy.time) }), testid: 'restore-wizard', wide: true,
    body: h('div.stack',
      missing.length ? alert('warn', h('p', t('bk.restore_missing', { names: missing.map((p) => p.name).join(', ') })), h('a', { href: '#/node/users' }, t('bk.restore_missing_link'))) : null,
      h('div.stack.tight', { role: 'radiogroup', 'aria-label': t('bk.what') }, copy.sources.map((s) => choice({
        type: 'radio', name, value: s, checked: s === source, label: sourceWord(s), testid: `restore-${s.replace('/', '-')}`, onChange: () => { source = s; draw(); },
      }))),
      dest, caption(t('bk.restore_how')), err),
    buttons: [{ label: t('common.cancel'), value: null }, {
      label: t('common.continue'), kind: 'primary', testid: 'confirm',
      onClick: () => {
        const bad = source === 'users' ? (missing.length ? t('bk.need_users', { names: missing.map((p) => p.name).join(', ') }) : '') : destSel ? '' : t('bk.restore_no_pool');
        err.textContent = bad;
        err.hidden = !bad;
        return !bad;
      },
    }],
  });
  if (!ok) return;
  const [pool, subvolume] = source === 'users' ? ['', ''] : destSel.value.split('/');
  await withAdminPassword({
    intro: t('bk.restore_confirm', { what: sourceWord(source) }), submit: t('bk.restore'),
    run: async (pw) => {
      try {
        await post('/api/v1/restore/backup', { target: b.id, copy: copy.id, source, pool, subvolume, admin_password: pw }, { label: t('bk.task_restore', { name: b.name }), timeout: SLOW });
      } catch (e) { rethrow(e); }
      toast(t('bk.restore_started'), 'ok');
      await store.refresh(['backups']);
    },
  });
}

/** Where to restore from: versions on this NAS, a backup, or the copies of a NAS that is gone. */
async function restoreMenu(ctx) {
  const subs = ((store.data('snapshots') || {}).subvolumes || []).filter((s) => s.snapshots.length);
  const targets = ((store.data('backups') || {}).targets || []).filter((b) => b.status.copies.length);
  let to = null;
  const name = uid('from');
  const go = (label, hint, href, testid) => choice({ type: 'radio', name, value: href, checked: false, label, hint, testid, onChange: () => { to = href; err.hidden = true; } });
  const err = h('div.field-err', { role: 'alert', hidden: true }, t('bk.pick_from'));
  const ok = await dialog({
    title: t('bk.restore_from'), testid: 'restore-menu', wide: true,
    body: h('div.stack', { role: 'radiogroup', 'aria-label': t('bk.restore_from') },
      subs.length ? [h('h3', t('bk.versions')), h('div.stack.tight', subs.map((s) => go(folderWord(s), tn('bk.versions_n', s.snapshots.length), versionsHref(s), `from-${s.pool}-${s.subvolume}`)))] : null,
      targets.length ? [h('h3', t('bk.title')), h('div.stack.tight', targets.map((b) => go(b.name, t('bk.last_copy', { time: at(b.status.copies[0].time) }), targetHref(b.id), `from-${b.id}`)))] : null,
      h('h3', t('bk.other_nas')), go(t('bk.connect'), t('bk.connect_hint'), 'connect', 'from-connect'), err),
    buttons: [{ label: t('common.cancel'), value: null }, { label: t('common.continue'), testid: 'confirm', kind: 'primary', onClick: () => { err.hidden = Boolean(to); return Boolean(to); } }],
  });
  if (!ok) return;
  if (!to || !ctx.alive()) return;
  if (to === 'connect') await connectBackup(ctx); else ctx.navigate(to);
}

// --- tables ----------------------------------------------------------------------------------

function targetsTable(rows) {
  return table({
    testid: 'backups', label: t('bk.title'),
    columns: [
      { key: 'name', label: t('bk.name'), render: (b) => b.name },
      { key: 'kind', label: t('bk.where'), opt: true, render: kindWord },
      { key: 'success', label: t('bk.last_good'), render: (b) => (b.status.success ? relTime(b.status.success) : t('bk.never')) },
      { key: 'copies', label: t('bk.copies'), num: true, opt: true, render: (b) => num(b.status.copies.length), meta: (b) => tn('bk.copies_n', b.status.copies.length) },
      { key: 'state', label: t('disk.state'), status: true, render: (b) => status(levels.backup(b), targetWord(b)) },
    ],
    rows, key: (b) => b.id, href: (b) => targetHref(b.id),
  });
}

function foldersTable(rows) {
  return table({
    testid: 'versions', label: t('bk.versions'),
    columns: [
      { key: 'name', label: t('bk.folder'), render: folderWord },
      { key: 'last', label: t('bk.newest'), render: (s) => (s.snapshots[0] ? relTime(s.snapshots[0].time) : t('bk.no_versions')) },
      { key: 'n', label: t('bk.versions'), num: true, opt: true, render: (s) => num(s.snapshots.length), meta: (s) => tn('bk.versions_n', s.snapshots.length) },
      { key: 'state', label: t('disk.state'), status: true, render: (s) => status(levels.versions(s), s.paused ? t('bk.paused') : s.policy.enabled ? t('bk.on') : t('bk.off')) },
    ],
    rows, key: (s) => `${s.pool}/${s.subvolume}`, href: (s) => versionsHref(s), empty: t('bk.no_pools'),
  });
}

function restoresPanel(list) {
  return panel({ title: t('bk.restores'), testid: 'restores-panel' }, h('div.stack', list.map((r) => {
    const what = `${sourceWord(r.source)} · ${r.name}`;
    if (r.state === 'running' || r.state === 'queued') {
      return h('div.stack.tight', { 'data-testid': `restore-row-${r.state}` }, h('span', what),
        meter({ value: r.percent || 0, warnAt: 2, badAt: 2, label: t('bk.restore_progress'), valuetext: percent(r.percent || 0) }),
        h('span.num', r.state === 'queued' ? t('bk.queued') : percent(r.percent || 0)));
    }
    return h('div.stack.tight', { 'data-testid': `restore-row-${r.state}` }, status(r.state === 'done' ? 'ok' : 'bad', what),
      h('span.field-hint', r.state === 'done' ? t('bk.restore_done', { n: num(r.files || 0), where: r.where || '—' }) : reasonWord(r.error)),
      r.details ? h('span.field-hint.mono', r.details) : null);
  })));
}

// --- #/backups -------------------------------------------------------------------------------

export async function group(main, ctx) {
  await ready(ctx, KEYS);
  if (!ctx.alive()) return;
  const setHead = liveHeader(main, ctx);
  const content = h('div.content');
  const [stale, rest, targets, versions] = [slot(content), slot(content), slot(content), slot(content)];
  ctx.watch(KEYS, (s) => {
    const [bk, sn] = [s.get('backups'), s.get('snapshots')];
    const list = (bk.data && bk.data.targets) || [];
    const subs = (sn.data && sn.data.subvolumes) || [];
    const lv = bk.data || sn.data ? worst(...list.map(levels.backup), ...subs.map(levels.versions)) : 'unknown';
    const good = list.map((b) => b.status.success).filter(Boolean).sort().pop();
    setHead({
      level: list.length || subs.length ? lv : 'off', levelLabel: levelWord(lv), name: t('tree.backups'),
      fact: bk.data ? (good ? t('bk.last_copy', { time: at(good) }) : t('bk.no_copies_yet')) : '',
      actions: [
        { label: t('bk.restore'), icon: 'undo', kind: 'primary', testid: 'restore', onClick: () => restoreMenu(ctx) },
        { label: t('bk.add'), icon: 'plus', testid: 'backup-add', disabled: !bk.data, busy: inflight.has('backup'), onClick: () => exclusive('backup', () => addBackup(ctx)) },
      ],
    });
    const note = staleNote(s, KEYS);
    stale(note ? note.key : null, note && note.node);
    const rs = ((bk.data && bk.data.restores) || []).filter((r) => !r.finished || Date.now() - Date.parse(r.finished) < 7 * 86400e3).slice(0, 5);
    rest(rs.length ? JSON.stringify(rs) : null, () => restoresPanel(rs));
    if (!bk.data && bk.error) targets(`err:${bk.error.code}`, () => panel({ title: t('bk.title') }, errorBox(bk.error, retry('backups'))));
    else if (!list.length) {
      targets('none', () => panel({ title: t('bk.title'), testid: 'backups-panel' },
        empty(t('bk.none'), button({ label: t('bk.add'), icon: 'plus', testid: 'backup-add-empty', onClick: () => exclusive('backup', () => addBackup(ctx)) }))));
    } else {
      targets('table', () => { const tb = targetsTable(list); const p = panel({ title: t('bk.title'), testid: 'backups-panel' }, tb); p.tbl = tb; return p; }, (n) => n.tbl.update(list));
    }
    if (!sn.data && sn.error) versions(`err:${sn.error.code}`, () => panel({ title: t('bk.versions') }, errorBox(sn.error, retry('snapshots'))));
    else versions('table', () => { const tb = foldersTable(subs); const p = panel({ title: t('bk.versions'), testid: 'versions-panel' }, tb, caption(t('bk.versions_text'))); p.tbl = tb; return p; }, (n) => n.tbl.update(subs));
  });
  main.append(content);
}

// --- #/backups/to/<id> -----------------------------------------------------------------------

async function changeBackup(b) {
  const picked = new Set(b.sources);
  const all = [...new Set([...((store.data('backups') || {}).sources || []), ...b.sources])];
  const sch = scheduleFields(b.every, b.at);
  let on = b.enabled;
  const err = h('div.field-err', { role: 'alert', hidden: true });
  const ok = await dialog({
    title: t('bk.settings_of', { name: b.name }), testid: 'backup-settings', wide: true,
    body: h('div.stack', choice({ type: 'checkbox', value: 'on', checked: on, label: t('bk.enabled'), testid: 'backup-enabled', onChange: (v) => { on = v; } }), sourcesList(all, picked), sch.el, err),
    buttons: [{ label: t('common.cancel'), value: null }, { label: t('common.continue'), kind: 'primary', testid: 'confirm', onClick: () => { err.textContent = t('bk.pick_source'); err.hidden = Boolean(picked.size); return Boolean(picked.size); } }],
  });
  if (!ok) return;
  await withAdminPassword({
    intro: t('bk.change_confirm', { name: b.name }), submit: t('common.save'),
    run: async (pw) => {
      try { await put(`/api/v1/backups/${enc(b.id)}`, { sources: [...picked], every: sch.ev.value, at: sch.tm.value || b.at, enabled: on, admin_password: pw }, { label: t('bk.task_change', { name: b.name }) }); } catch (e) { rethrow(e); }
      toast(t('common.saved'), 'ok');
      await store.refresh(['backups']);
    },
  });
}

async function forgetBackup(b, ctx) {
  await withAdminPassword({
    intro: t('bk.delete_text', { name: b.name }), submit: t('bk.delete'),
    run: async (pw) => {
      try { await del(`/api/v1/backups/${enc(b.id)}`, { admin_password: pw }, { label: t('bk.task_delete', { name: b.name }) }); } catch (e) { rethrow(e); }
      await store.refresh(['backups']);
      if (ctx.alive()) ctx.navigate('#/backups');
    },
  });
}

function warningWord(w) {
  return ({ http: t('bk.warn_http'), unversioned: t('bk.warn_unversioned'), can_delete_versions: t('bk.warn_can_delete'), can_delete_copies: t('bk.warn_can_delete_copies') })[w] || w;
}

function targetSummary(b) {
  const st = b.status;
  return h('div.stack',
    b.confirmed ? null : alert('warn', h('p', t('bk.unconfirmed_text')), button({ label: t('bk.renew'), icon: 'key', small: true, testid: 'renew-key-alert', onClick: () => renewKey(b) })),
    b.pending_key ? alert('warn', h('p', t('bk.renew_waits')), button({ label: t('bk.renew'), icon: 'key', small: true, testid: 'renew-key-alert', onClick: () => renewKey(b) })) : null,
    !b.pending_key && (b.retired_keys || []).length ? alert('warn', t('bk.old_key_works')) : null,
    st.check_error ? alert('bad', h('p', t('bk.damaged_text')), h('p.mono', st.check_error)) : null,
    st.error && !st.check_error ? alert(st.error === 'canceled' ? 'warn' : 'bad', h('p', reasonWord(st.error)), st.details ? h('p.mono', st.details) : null) : null,
    (b.warnings || []).length ? alert('warn', b.warnings.map((w) => h('p', warningWord(w)))) : null,
    panel({ title: t('tab.summary'), testid: 'backup-summary' }, kv([
      [t('disk.state'), status(levels.backup(b), targetWord(b))],
      st.running && st.phase === 'backup' ? [t('bk.progress'), meter({ value: st.percent, warnAt: 2, badAt: 2, label: t('bk.progress'), valuetext: percent(st.percent), testid: 'backup-progress' })] : null,
      [t('bk.last_good'), at(st.success)],
      [t('bk.checked'), at(st.checked)],
      [t('bk.trial'), at(st.trial)],
      [t('bk.contents'), b.sources.map(sourceWord).join(', ')],
      [t('bk.when'), b.enabled ? whenWord(b) : t('bk.off')],
      [t('bk.place'), placeWord(b), { mono: true }],
      b.kind === 's3' ? [t('bk.s3_endpoint'), b.endpoint, { mono: true }] : null,
      b.kind === 'sftp' ? [t('bk.sftp_host'), `${b.user}@${b.host}${b.port && b.port !== 22 ? `:${b.port}` : ''}`, { mono: true }] : null,
    ].filter(Boolean), { testid: 'backup-kv' })));
}

function copiesTable(b) {
  const tb = table({
    testid: 'copies', label: t('bk.copies'),
    columns: [
      { key: 'time', label: t('bk.time'), render: (c) => dateTime(c.time) },
      { key: 'what', label: t('bk.contents'), opt: true, render: (c) => c.sources.map(sourceWord).join(', ') },
      { key: 'files', label: t('bk.files'), num: true, opt: true, render: (c) => num(c.files), meta: (c) => tn('bk.files_n', c.files) },
      { key: 'bytes', label: t('disk.size'), num: true, render: (c) => bytes(c.bytes, { zero: true }) },
    ],
    rows: b.status.copies, key: (c) => c.id, empty: t('bk.no_copies_yet'),
    actions: (c) => button({ label: t('bk.restore'), small: true, testid: `restore-copy-${c.id.slice(0, 8)}`, ariaLabel: t('bk.restore_of', { time: dateTime(c.time) }), onClick: () => restoreCopy(b, c) }),
  });
  return tb;
}

export async function target(main, ctx) {
  const id = ctx.params.id;
  await ready(ctx, KEYS);
  if (!ctx.alive()) return;
  const setHead = liveHeader(main, ctx);
  const content = h('div.content');
  const [stale, summary, copies] = [slot(content), slot(content), slot(content)];
  ctx.watch(KEYS, (s) => {
    const bk = s.get('backups');
    const b = ((bk.data && bk.data.targets) || []).find((x) => x.id === id);
    if (!b) {
      setHead({ level: 'unknown', levelLabel: levelWord('unknown'), name: t('bk.one') });
      copies(null);
      summary(bk.error ? `err:${bk.error.code}` : `no:${Boolean(bk.data)}`, () => (bk.error ? errorBox(bk.error, retry('backups')) : !bk.data ? skeleton({ rows: 4 })
        : panel({ title: t('bk.one') }, empty(t('bk.not_found'), linkButton({ label: t('tree.backups'), href: '#/backups', icon: 'back' })))));
      return;
    }
    const lv = levels.backup(b);
    setHead({
      level: lv, levelLabel: targetWord(b), name: b.name, fact: [kindWord(b), targetWord(b)].join(' · '),
      actions: [
        { label: t('bk.run'), icon: 'play', kind: 'primary', testid: 'backup-run', disabled: !b.confirmed, busy: b.status.running, onClick: () => runNow(b) },
        b.status.running ? { label: t('bk.stop'), testid: 'backup-stop', onClick: () => stopNow(b) } : null,
        { label: t('bk.settings'), icon: 'settings', testid: 'backup-change', onClick: () => changeBackup(b) },
        { label: t('bk.renew'), testid: 'backup-renew', disabled: b.status.running, onClick: () => renewKey(b) },
        { label: t('bk.delete'), kind: 'danger', testid: 'backup-delete', disabled: b.status.running, onClick: () => forgetBackup(b, ctx) },
      ].filter(Boolean),
    });
    const note = staleNote(s, ['backups']);
    stale(note ? note.key : null, note && note.node);
    summary(JSON.stringify(b), () => targetSummary(b));
    copies(`copies:${b.confirmed}`, () => { const tb = copiesTable(b); const p = panel({ title: t('bk.copies'), testid: 'copies-panel' }, tb); p.tbl = tb; return p; }, (n) => n.tbl.update(b.status.copies));
  });
  main.append(content);
}

// --- #/backups/versions/<pool>/<subvolume> ---------------------------------------------------

const find = (s, p) => ((s.data('snapshots') || {}).subvolumes || []).find((x) => x.pool === p.pool && x.subvolume === p.subvolume);

async function snapshotNow(v) {
  await post('/api/v1/snapshots', { pool: v.pool, subvolume: v.subvolume }, { label: t('bk.task_snapshot') });
  toast(t('bk.snapshot_made'), 'ok');
  await store.refresh(['snapshots']);
}

async function changePolicy(v) {
  const p = v.policy;
  const n = (name, label, value, min, max, hint) => ({
    name, label, type: 'number', value, hint, attrs: { min, max }, testid: `policy-${name}`,
    validate: (x) => (/^\d+$/.test(x) && Number(x) >= min && Number(x) <= max ? '' : t('bk.number_range', { min, max })),
  });
  const r = await formDialog({
    title: t('bk.policy_of', { name: folderWord(v) }), testid: 'policy', wide: true,
    fields: [
      { name: 'enabled', label: t('bk.policy_on'), type: 'checkbox', value: p.enabled, testid: 'policy-enabled' },
      n('hourly', t('bk.policy_hourly'), p.hourly, 0, 168, t('bk.policy_hourly_hint')), n('daily', t('bk.policy_daily'), p.daily, 1, 90),
      n('weekly', t('bk.policy_weekly'), p.weekly, 0, 104), n('protect', t('bk.policy_protect'), p.protect, 1, 30, t('bk.policy_protect_hint')),
    ],
    submit: { label: t('common.continue') },
  });
  if (!r) return;
  await withAdminPassword({
    intro: t('bk.policy_confirm'), submit: t('common.save'),
    run: async (pw) => {
      await put(`/api/v1/snapshots/${enc(v.pool)}/${enc(v.subvolume)}/policy`,
        { enabled: r.enabled, hourly: Number(r.hourly), daily: Number(r.daily), weekly: Number(r.weekly), protect: Number(r.protect), admin_password: pw }, { label: t('bk.task_policy') });
      toast(t('common.saved'), 'ok');
      await store.refresh(['snapshots']);
    },
  });
}

async function resume(v) {
  await withAdminPassword({
    intro: t('bk.resume_confirm'), submit: t('bk.resume'),
    run: async (pw) => {
      await post(`/api/v1/snapshots/${enc(v.pool)}/resume`, { admin_password: pw }, { label: t('bk.task_resume') });
      await store.refresh(['snapshots', 'notices']);
    },
  });
}

async function deleteVersion(v, x) {
  await withAdminPassword({
    intro: t('bk.version_delete_text', { time: dateTime(x.time) }), submit: t('bk.version_delete'),
    run: async (pw) => {
      await del(`/api/v1/snapshots/${enc(v.pool)}/${enc(v.subvolume)}/${enc(x.id)}`, { admin_password: pw }, { label: t('bk.task_version_delete') });
      await store.refresh(['snapshots', 'storage']);
    },
  });
}

async function rollback(v, x) {
  const go = await confirmDialog({ title: t('bk.rollback_title', { name: folderWord(v) }), text: t('bk.rollback_text', { time: dateTime(x.time) }), ok: t('common.continue'), testid: 'rollback' });
  if (!go) return;
  await withAdminPassword({
    intro: t('bk.rollback_confirm'), submit: t('bk.rollback'),
    run: async (pw) => {
      await post('/api/v1/restore/subvolume', { pool: v.pool, subvolume: v.subvolume, snapshot: x.id, admin_password: pw }, { label: t('bk.task_rollback'), timeout: SLOW });
      toast(t('bk.rolled_back', { time: dateTime(x.time) }), 'ok');
      await store.refresh(['snapshots', 'storage']);
    },
  });
}

export async function versions(main, ctx) {
  await ready(ctx, KEYS);
  if (!ctx.alive()) return;
  const setHead = liveHeader(main, ctx);
  const content = h('div.content');
  const [stale, alerts, body, policy] = [slot(content), slot(content), slot(content), slot(content)];
  ctx.watch(['snapshots'], (s) => {
    const sn = s.get('snapshots');
    const v = find(s, ctx.params);
    const name = sourceWord(`${ctx.params.pool}/${ctx.params.subvolume}`);
    if (!v) {
      setHead({ level: 'unknown', levelLabel: levelWord('unknown'), name });
      alerts(null); policy(null);
      body(sn.error ? `err:${sn.error.code}` : `no:${Boolean(sn.data)}`, () => (sn.error ? errorBox(sn.error, retry('snapshots')) : !sn.data ? skeleton({ rows: 4 })
        : panel({ title: t('bk.versions') }, empty(t('bk.no_folder'), linkButton({ label: t('tree.backups'), href: '#/backups', icon: 'back' })))));
      return;
    }
    const lv = levels.versions(v);
    setHead({
      level: lv, levelLabel: levelWord(lv), name, fact: tn('bk.versions_n', v.snapshots.length),
      actions: [
        { label: t('bk.snapshot_now'), icon: 'plus', kind: 'primary', testid: 'snapshot-now', onClick: () => snapshotNow(v) },
        { label: t('bk.settings'), icon: 'settings', testid: 'policy-change', onClick: () => changePolicy(v) },
      ],
    });
    const note = staleNote(s, ['snapshots']);
    stale(note ? note.key : null, note && note.node);
    alerts(v.paused ? JSON.stringify(v.paused) : null, () => alert('bad', h('p', t('bk.paused_text', { percent: percent(v.paused.percent / 100), files: num(v.paused.files) })),
      button({ label: t('bk.resume'), small: true, testid: 'resume', onClick: () => resume(v) })));
    body('table', () => {
      const tb = table({
        testid: 'version-list', label: t('bk.versions'),
        columns: [
          { key: 'time', label: t('bk.time'), render: (x) => h('span', dateTime(x.time), x.protected ? [' ', tag(t('bk.protected'))] : null) },
          { key: 'ago', label: t('bk.age'), opt: true, render: (x) => relTime(x.time) },
        ],
        rows: v.snapshots, key: (x) => x.id, href: (x) => versionsHref(v, x.id), empty: t('bk.no_versions'),
        actionsLabel: (x) => t('common.actions_for', { name: dateTime(x.time) }),
        actions: (x) => [
          { label: t('bk.open_files'), onSelect: () => ctx.navigate(versionsHref(v, x.id)) },
          { label: t('bk.rollback'), onSelect: () => rollback(find(store, ctx.params) || v, x).catch((e) => toast(errText(e), 'bad')) },
          { label: t('bk.version_delete'), danger: true, onSelect: () => deleteVersion(v, x).catch((e) => toast(errText(e), 'bad')) },
        ],
      });
      const p = panel({ title: t('bk.versions'), testid: 'version-list-panel' }, tb, v.subvolume === 'media' ? caption(t('bk.windows_hint')) : null);
      p.tbl = tb;
      return p;
    }, (n) => n.tbl.update(v.snapshots));
    const p = v.policy;
    policy(JSON.stringify(p), () => panel({ title: t('bk.kept'), testid: 'policy-panel' }, kv([
      [t('bk.policy_on'), p.enabled ? t('bk.on') : t('bk.off')], p.hourly ? [t('bk.policy_hourly'), num(p.hourly)] : null,
      [t('bk.policy_daily'), num(p.daily)], [t('bk.policy_weekly'), num(p.weekly)], [t('bk.policy_protect'), num(p.protect)],
    ].filter(Boolean)), caption(t('bk.kept_text'))));
  });
  main.append(content);
}

// --- #/backups/versions/<pool>/<subvolume>/<id>: files ----------------------------------------

const nowWord = (n) => ({ same: t('bk.now_same'), changed: t('bk.now_changed'), missing: t('bk.now_missing') })[n] || n;
const nowLevel = (n) => ({ same: 'ok', changed: 'warn', missing: 'bad' })[n] || 'unknown';

export async function files(main, ctx) {
  const { pool, subvolume, snapshot } = ctx.params;
  const v = { pool, subvolume };
  await ready(ctx, ['snapshots']);
  if (!ctx.alive()) return;
  const m = /^(\d{4})(\d\d)(\d\d)T(\d\d)(\d\d)(\d\d)Z$/.exec(snapshot);
  const when = m ? dateTime(`${m[1]}-${m[2]}-${m[3]}T${m[4]}:${m[5]}:${m[6]}Z`) : snapshot;
  liveHeader(main, ctx)({ level: 'ok', levelLabel: levelWord('ok'), name: when, fact: folderWord(v), actions: [{ label: t('bk.all_versions'), icon: 'back', href: versionsHref(v), testid: 'versions-back' }] });
  const box = h('div.content', skeleton({ rows: 5 }));
  main.append(box);
  const base = `/api/v1/snapshots/${enc(pool)}/${enc(subvolume)}/${enc(snapshot)}/files`;
  let seq = 0;

  const restore = async (path, e) => {
    const name = uid('how');
    let replace = false;
    if (e.now !== 'missing') {
      const ok = await dialog({
        title: t('bk.restore_file', { name: e.name }), testid: 'restore-file', wide: true,
        body: h('div.stack.tight', { role: 'radiogroup' },
          choice({ type: 'radio', name, value: 'beside', checked: true, label: t('bk.beside'), hint: t('bk.beside_hint'), testid: 'restore-beside', onChange: () => { replace = false; } }),
          choice({ type: 'radio', name, value: 'replace', checked: false, label: t('bk.replace'), hint: t('bk.replace_hint'), testid: 'restore-replace', onChange: () => { replace = true; } })),
        buttons: [{ label: t('common.cancel'), value: null }, { label: t('bk.restore'), kind: 'primary', testid: 'confirm', value: true }],
      });
      if (!ok) return;
    }
    const run = async (pw) => {
      const r = await post('/api/v1/restore/file', { pool, subvolume, snapshot, path, replace, ...(pw ? { admin_password: pw } : {}) }, { label: t('bk.task_file', { name: e.name }), timeout: SLOW });
      toast(t('bk.file_restored', { path: r.path }), 'ok', { ms: 10000 });
      if (r.kept) toast(t('bk.file_kept', { path: r.kept }), 'info', { ms: 20000 });
    };
    if (replace) await withAdminPassword({ intro: t('bk.replace_confirm', { name: e.name }), submit: t('bk.replace_do'), run }); else await run();
    await open(path.split('/').slice(0, -1).join('/'));
  };

  const open = async (path) => {
    const mine = ++seq;
    let l;
    try { l = await get(`${base}?path=${enc(path)}`); } catch (e) {
      if (mine === seq && ctx.alive()) box.replaceChildren(errorBox(e, () => open(path)));
      return;
    }
    if (mine !== seq || !ctx.alive()) return;
    const parts = path.split('/').filter(Boolean);
    const step = (label, to, last) => (last ? h('span', { 'aria-current': 'true' }, label) : button({ label, kind: 'ghost', small: true, onClick: () => open(to) }));
    const trail = h('nav.row', { 'aria-label': t('bk.path'), 'data-testid': 'file-path' }, step(folderWord(v), '', !parts.length),
      parts.map((x, i) => [h('span.faint', { 'aria-hidden': 'true' }, '/'), step(x, parts.slice(0, i + 1).join('/'), i === parts.length - 1)]));
    const full = (e) => [...parts, e.name].join('/');
    box.replaceChildren(panel({ title: t('bk.files'), testid: 'files-panel' }, trail, table({
      testid: 'files', label: t('bk.files'),
      columns: [
        { key: 'name', label: t('bk.name'), render: (e) => (e.dir ? button({ label: e.name, icon: 'folder', kind: 'ghost', small: true, testid: `open-${e.name}`, onClick: () => open(full(e)) }) : e.name) },
        { key: 'size', label: t('disk.size'), num: true, render: (e) => (e.dir ? '—' : bytes(e.size, { zero: true })) },
        { key: 'time', label: t('bk.changed'), opt: true, render: (e) => dateTime(e.time) },
        { key: 'now', label: t('bk.now'), status: true, render: (e) => (e.dir && e.now === 'same' ? '—' : status(nowLevel(e.now), nowWord(e.now))) },
      ],
      rows: l.entries, key: (e) => e.name, empty: t('bk.empty_folder'),
      actions: (e) => button({ label: t('bk.restore'), small: true, testid: `restore-${e.name}`, ariaLabel: t('bk.restore_file', { name: e.name }), onClick: () => restore(full(e), e) }),
    }), l.truncated ? caption(t('bk.truncated')) : null));
  };
  await open('');
}
