// SPDX-License-Identifier: MPL-2.0
// Words of copies and versions, and the window that asks for the administrator's password.

import { ApiError } from '../api.js';
import { store } from '../store.js';
import { dialog, errText, field, h, percent, t } from '../ui.js';
import { sourceWord } from '../words.js';

export const enc = encodeURIComponent;
/** Opening copies on a slow disk or link takes longer than other calls. */
export const SLOW = 5 * 60 * 1000;
export const targetHref = (id) => `#/backups/to/${enc(id)}`;
export const versionsHref = (v) => `#/backups/versions/${enc(v.pool)}/${enc(v.subvolume)}`;
export const targets = () => store.data('backups')?.targets || [];
export const folders = () => store.data('snapshots')?.subvolumes || [];
export const folderWord = (v) => sourceWord(`${v.pool}/${v.subvolume}`);
/** "Photos, Shared folders and 2 more" */
export const sourcesWord = (list, n = 2) => list.slice(0, n).map(sourceWord).join(', ') + (list.length > n ? ` ${t('bk.and_more', { n: list.length - n })}` : '');

export const reasonWord = (code) => ({
  full: t('bk.err_full'), auth: t('bk.err_auth'), network: t('bk.err_network'), disk: t('bk.err_disk'), key: t('bk.err_key'), missing: t('bk.err_missing'),
  host_key: t('bk.err_host_key'), no_shell: t('bk.err_no_shell'),
  partial: t('bk.err_partial'), stopped: t('bk.err_stopped'), canceled: t('bk.err_canceled'), damaged: t('bk.err_damaged'), mismatch: t('bk.err_mismatch'),
}[code] || t('bk.err_other'));
const phaseWord = (p) => ({ backup: t('bk.phase_backup'), prune: t('bk.phase_prune'), check: t('bk.phase_check'), trial: t('bk.phase_trial') }[p] || t('bk.running'));

/** The state of a copy in two or three words. */
export function stateOf(b) {
  const st = b.status;
  if (st.running) return st.phase === 'backup' && st.percent > 0 ? `${phaseWord(st.phase)}, ${percent(st.percent)}` : phaseWord(st.phase);
  if (!b.confirmed) return t('bk.unconfirmed');
  if (st.check_error) return t('bk.damaged');
  if (st.error) return st.error === 'canceled' ? t('bk.canceled') : t('bk.failed');
  if (!b.enabled) return t('bk.off');
  return st.success ? t('bk.good') : t('bk.never');
}
export const whenWord = (b) => (!b.enabled ? t('bk.off') : b.every === 'weekly' ? t('bk.weekly_at', { at: b.at }) : t('bk.daily_at', { at: b.at }));
export const kindWord = (b) => ({ s3: t('bk.kind_s3'), sftp: t('bk.kind_sftp') }[b.kind] || t('bk.kind_usb'));
export const placeWord = (b) => (b.kind === 's3' ? `${b.bucket}/${b.prefix}` : b.kind === 'sftp' ? b.path : `Kinolune Backup/${b.folder}`);
/** "copies@192.168.1.20", with the port when it is not the usual one. */
export const hostWord = (b) => `${b.user}@${b.host}${b.port && b.port !== 22 ? `:${b.port}` : ''}`;
/** The address as restic takes it. */
export function repoWord(b) {
  if (b.kind === 's3') return `s3:${b.endpoint.replace(/\/$/, '')}/${placeWord(b)}`;
  if (b.kind === 'sftp') return `sftp://${b.user}@${b.host.includes(':') ? `[${b.host}]` : b.host}:${b.port || 22}/${b.path}`;
  return placeWord(b);
}

/** Errors of a request to a place: "backup_auth" → words. */
export function placeError(e) {
  if (!(e instanceof ApiError)) return errText(e);
  const m = String(e.message || '');
  if (String(e.code).startsWith('backup_')) return reasonWord(e.code.slice('backup_'.length));
  if (e.code === 'conflict' && /copies in this place/.test(m)) return t('bk.exists');
  if (e.code === 'conflict' && /mounted/.test(m)) return t('bk.mounted');
  if (e.code === 'conflict' && /create the users/.test(m)) return t('bk.need_users', { names: m.split(': ').pop() });
  if (e.code === 'bad_request' && m) return t('bk.bad_request', { text: m });
  return errText(e);
}

/** Where a window says what failed: [node, show(text)]. */
export function errorLine() {
  const el = h('div.alert.bad', { hidden: true, role: 'alert' });
  return [el, (text) => { el.textContent = text || ''; el.hidden = !text; if (text) el.scrollIntoView({ block: 'nearest' }); }];
}
export const passwordField = () => field({ label: t('users.your_password'), control: h('input', { type: 'password', autocomplete: 'current-password', 'data-testid': 'admin-password' }) });

/** Runs the work of a window: true or what it gave; false keeps the window open and says why. */
export async function attempt(run, pw, say) {
  const input = pw.control;
  say('');
  pw.setError('');
  if (!pw.hidden && !input.value) { pw.setError(t('users.password_required')); input.focus(); return false; }
  try { return (await run(pw.hidden ? undefined : input.value)) || true; } catch (e) {
    if (e instanceof ApiError && e.status === 401) return false;
    if (!pw.isConnected) throw e; // the window is closed: a message instead
    if (e?.code === 'wrong_admin_password') { pw.setError(errText(e)); input.focus(); } else say(placeError(e));
    return false;
  }
}

/**
 * A window with the administrator's password in it:
 *   secured({ title, testid, wide, ok, danger, body, check, run })
 * body: nodes, or (password field) => nodes for a window that needs it only sometimes.
 * check() → what is not filled in yet. Resolves what run(password) gave, or null.
 */
export function secured({ title, testid, wide, ok, danger = false, body, check, run }) {
  const pw = passwordField();
  const [err, say] = errorLine();
  return dialog({
    title, testid, wide, body: h('div.stack.st-win', typeof body === 'function' ? body(pw) : body, pw, err),
    buttons: [{ label: t('common.cancel'), value: null }, {
      label: ok, kind: danger ? 'danger' : 'primary', testid: 'confirm',
      onClick: () => { const no = check && check(); if (no) { say(no); return false; } return attempt(run, pw, say); },
    }],
  });
}

/** One line to choose: a radio or a checkbox, a picture, a name and a note. `off`: why it cannot be chosen. */
export function pick({ type = 'radio', name, value, checked, title, note, sign, testid, off = '', onChange }) {
  return h('li', h('label', { class: off ? 'no' : null },
    h('input', { type, name, value, checked, disabled: Boolean(off), 'data-testid': testid, onchange: (ev) => onChange(ev.target.checked) }), sign || null,
    h('span', h('b', title), off || note ? h('small', off || note) : null)));
}
