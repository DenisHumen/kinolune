// SPDX-License-Identifier: MPL-2.0
// Words for what the API answers by code: errors, disks, pools, archives.

import { ApiError } from './api.js';
import { poolTitle, store } from './store.js';
import { has, osFullName, percent, t } from './i18n.js';

/** Error text for the user: by API code, else what the server says, named as its answer. */
export function errText(e) {
  if (e instanceof ApiError) {
    const k = `err.${e.code}`;
    const s = t(k);
    if (s !== k) return e.code === 'locked' && e.retryAfter ? `${s} ${t('err.retry_in', { s: e.retryAfter })}` : s;
    return t('err.answer', { text: e.message || e.code });
  }
  return String((e && e.message) || e);
}

/** last_error of the update agent: what it says by a code is said in the person's language. */
export function updErrText(e) {
  const key = `upd.err.${e.code}`;
  return e.code && has(key) ? t(key, { v: osFullName(e.version) }) : e.message || '';
}

/** A drive's name everywhere (tree, tables, notices): vendor + model unless the model already names the vendor. */
export function driveName(d) {
  if (!d) return '';
  const v = (d.vendor || '').trim();
  const m = (d.model || '').trim();
  if (!m) return v || d.id || '';
  return v && !m.toLowerCase().startsWith(v.toLowerCase()) ? `${v} ${m}` : m;
}

/**
 * The one word for a drive's health (spec §4.7), used by every table, tree
 * label, header and summary, so the same drive never reads two ways.
 */
export function driveWord(d) {
  const s = d && d.health && d.health.status;
  return ({ ok: t('disk.health.ok'), warning: t('disk.health.warning'), failing: t('disk.health.failing') })[s] || t('disk.health.unknown');
}

/** The one word for a pool's state (same rule as driveWord): "A disk is missing", "Rebuilding · 42 %". */
export function poolWord(p) {
  if (!p) return t('pool.health_unknown');
  if (p.mounted === false) return t('pool.not_mounted');
  const hl = p.health;
  if (!hl) return t('pool.health_ok');
  const w = ({ ok: t('pool.health_ok'), degraded: t('pool.health_degraded'), rebuilding: t('pool.health_rebuilding'), checking: t('pool.health_checking'), changing: hl.change && hl.change.error ? t('pool.health_change_stopped') : t('pool.health_changing'), down: t('pool.not_mounted') })[hl.state] || t('pool.health_unknown');
  const done = hl.change ? (hl.change.error ? -1 : hl.change.progress) : hl.rebuild;
  return done >= 0 ? `${w} · ${percent(done)}` : w;
}

/** The one word for the state of a media archive (DIST-023). */
export function archiveWord(a) {
  const w = ({
    ok: t('archive.state_ok'), protecting: t('archive.state_protecting'), checking: t('pool.health_checking'), held: t('archive.state_held'), failed: a && a.last && a.last.restore ? t('archive.state_restore_waits') : t('archive.state_failed'),
    degraded: t('pool.health_degraded'), rebuilding: t('pool.health_rebuilding'), down: t('pool.not_mounted'),
  })[a && a.state] || t('pool.health_unknown');
  return a && a.job && a.progress >= 0 ? `${w} · ${percent(a.progress)}` : w;
}

/** The name of a system service in words; an unknown one keeps its unit name. */
export const svcTitle = (name) => (has(`svc.name.${name}`) ? t(`svc.name.${name}`) : name);
/** The name of a shared folder of ours in words; a person's folder keeps its name. */
export const shareTitle = (name) => (has(`share.name.${name}`) ? t(`share.name.${name}`) : name);

/** What a copy or a version is of: "users", "tank/photos" → words. */
export function sourceWord(src) {
  if (src === 'users' || src === '@system/users') return t('bk.src_users');
  if (src === 'server') return t('bk.src_server');
  const [name, sv] = String(src).split('/');
  // The storage is named only when several have such a folder.
  const all = (store.data('snapshots')?.subvolumes || []).filter((x) => x.subvolume === sv);
  if (all.length === 1 && all[0].pool === name) return ({ media: t('bk.src_media_only'), photos: t('bk.src_photos_only'), shares: t('bk.src_shares_only') })[sv] || src;
  const pool = poolTitle(name);
  return ({ media: t('bk.src_media', { pool }), photos: t('bk.src_photos', { pool }), shares: t('bk.src_shares', { pool }) })[sv] || src;
}

/** The state of a container in a word or two. */
export function appWord(a) {
  if (a.error) return t('app.state.failed');
  if (a.phase === 'installing' && a.has_data) return t('app.state.starting'); // with other settings, or on another storage
  if (a.phase) return { installing: t('app.phase.installing'), updating: t('app.phase.updating'), undoing: t('app.phase.undoing'), moving: t('app.phase.moving'), removing: t('app.phase.removing') }[a.phase] || t('mark.busy');
  return { running: t('app.state.running'), starting: t('app.state.starting'), restarting: t('app.state.restarting'), stopped: t('app.state.stopped'), away: t('app.state.away') }[a.status?.state] || t('level.unknown');
}

/** Why a copy failed, by the code of the server. */
export const reasonWord = (code) => ({
  full: t('bk.err_full'), auth: t('bk.err_auth'), network: t('bk.err_network'), disk: t('bk.err_disk'), key: t('bk.err_key'), missing: t('bk.err_missing'),
  host_key: t('bk.err_host_key'), no_shell: t('bk.err_no_shell'),
  partial: t('bk.err_partial'), stopped: t('bk.err_stopped'), canceled: t('bk.err_canceled'), damaged: t('bk.err_damaged'), mismatch: t('bk.err_mismatch'),
}[code] || t('bk.err_other'));
