// SPDX-License-Identifier: MPL-2.0
// Words for what health.js found and for the notices of the server: what happened,
// whether files are safe, what to do. The bell, the home page and the pages of objects
// say the same thing because they ask here.

import { actionsOf } from './actions.js';
import { button, linkButton } from './controls.js';
import { driveName, errText, reasonWord, svcTitle } from './words.js';
import { bytes, num, percent, t, when } from './i18n.js';
import { h } from './dom.js';
import { hrefOf, nameOf, parse, refs } from './objects.js';
import { poolTitle, store } from './store.js';

/** The media library root of Kinolune OS (storage/create.go, samba.MediaDir). */
const MEDIA_ROOT = '/var/srv/media';
const stripDev = (x) => String(x || '').replace(/^\/dev\//, '');
const isMediaPath = (path, sys) => Boolean(path) && (path === MEDIA_ROOT || path === sys?.install?.data_pool_path);
/** Replaces {name} placeholders of an already translated string with nodes or text. */
const fill = (text, vars) => String(text).split(/(\{\w+\})/).filter(Boolean).map((part) => {
  const m = /^\{(\w+)\}$/.exec(part);
  return m && m[1] in vars ? vars[m[1]] : part;
});
const plain = (parts) => h('span', parts).textContent;

/** The reason of a failed copy after its text; the words of the programs stay in the details (BUG-970). */
const withReason = (text, p, word = reasonWord) => (p.reason && p.reason !== 'other' ? `${text} ${word(p.reason)}` : text);
/** For a storage of this server: "the place for backups" is not what is full there. */
const ownReason = (code) => (code === 'full' ? t('notice.no_room') : reasonWord(code));

/** The drive of a kernel device name ("/dev/sdb", "sdb1"), from /disks. */
export function driveByDevice(disks, dev) {
  const k = stripDev(dev);
  return (k && (disks?.drives || []).find((d) => [d.id, ...(d.devices || []), ...(d.blocks || []).map((b) => b.device)].some((x) => x && stripDev(x) === k))) || null;
}

/** A notice of the server → { title: nodes, body, details?, link? }. */
export function noticeWords(n, s) {
  const p = n.params || {};
  switch (n.code) {
    case 'disk_smart': {
      const d = driveByDevice(s.data('disks'), p.disk);
      const model = d ? driveName(d) : stripDev(p.disk) || '—';
      return { title: [t('node.n_smart_title', { model })], body: t('node.n_smart_text'), details: p.message || '' };
    }
    case 'space_low':
    case 'space_full': {
      const fb = Number(p.free_bytes);
      const free = p.free_bytes !== undefined && p.free_bytes !== '' && Number.isFinite(fb) ? bytes(fb, { zero: true }) : (p.free || '—');
      const room = { percent: Number.isFinite(parseFloat(p.percent)) ? percent(parseFloat(p.percent) / 100) : '—', free };
      if (p.path === '/var') {
        const apps = s.data('apps')?.apps?.length > 0; // only they can be taken out of there by a person
        return { title: [t('node.n_system_space_title')], body: t(apps ? 'node.n_system_space_text' : 'node.n_system_space_bare', room), link: apps ? '#/apps' : null };
      }
      const own = /^\/var\/srv\/(?:pools|media)\/([^/]+)$/.exec(p.path || '')?.[1];
      const title = isMediaPath(p.path, s.data('system')) ? fill(t('node.n_space_title'), { name: t('node.media_library') })
        : own ? [t('node.n_pool_space_title', { name: poolTitle(own) })] : fill(t('node.n_space_title'), { name: h('span.mono', p.path || '—') });
      return { title, body: t('node.n_space_text', room) };
    }
    case 'scrub_errors': {
      const units = ((s.data('services') || {}).services || []).map((u) => u.name);
      return {
        title: [t('notice.scrub_errors.title', { pool: p.pool || '—' })],
        body: t('node.n_scrub_text', { errors: p.errors || '—' }),
        link: units.includes('alpha-scrub.service') ? '#/services/alpha-scrub.service/journal' : null,
      };
    }
    case 'raid_disk_failed':
      return { title: [t('notice.raid_disk_failed.title', { array: p.array || '—' })], body: t('notice.raid_disk_failed.text', { disk: stripDev(p.disk) || '—' }) };
    case 'raid_degraded':
      return { title: [t('notice.raid_degraded.title', { array: p.array || '—' })], body: t('notice.raid_degraded.text') };
    case 'raid_rebuilt':
      return { title: [t('notice.raid_rebuilt.title', { array: p.array || '—' })], body: t('notice.raid_rebuilt.text') };
    case 'ups_on_battery': case 'ups_power_back': case 'ups_shutdown': case 'ups_battery_old': case 'ups_lost':
      return { title: [t(`notice.${n.code}.title`)], body: t(`notice.${n.code}.text`, { charge: p.charge || '—', minutes: p.minutes || '—' }), link: '#/services/settings' };
    case 'stopped_hard':
      return { title: [t('notice.stopped_hard.title')], body: t('notice.stopped_hard.text') };
    case 'crashed':
      return { title: [t('notice.crashed.title')], body: t('notice.crashed.text'), details: p.reason, link: '#/services/settings' };
    case 'disk_check_failed':
      return { title: [t('notice.disk_check_failed.title', { disk: p.disk || '—' })], body: t('notice.disk_check_failed.text'), link: '#/storage' };
    case 'spare_used': case 'spare_failed':
      return { title: [t(`notice.${n.code}.title`, { pool: p.pool || '—' })], body: t(`notice.${n.code}.text`, { disk: p.disk || '—' }), link: '#/storage' };
    case 'pool_change':
      return { title: [t('notice.pool_change.title', { pool: p.pool || '—' })], body: t('notice.pool_change.text'), link: '#/storage' };
    case 'archive_degraded':
      return { title: [t('notice.archive_degraded.title', { pool: p.pool || '—' })], body: t('notice.archive_degraded.text'), link: '#/storage' };
    case 'archive_held':
      return { title: [t('notice.archive_held.title', { pool: p.pool || '—', files: num(Number(p.files) || 0) })], body: t('notice.archive_held.text', { files: num(Number(p.files) || 0) }), link: '#/storage' };
    case 'archive_lost':
      return { title: [t('notice.archive_lost.title', { pool: p.pool || '—', files: num(Number(p.files) || 0) })], body: t('notice.archive_lost.text', { files: num(Number(p.files) || 0) }), link: '#/storage' };
    case 'archive_failed':
      return { title: [t('notice.archive_failed.title', { pool: p.pool || '—' })], body: withReason(t('notice.archive_failed.text'), p, ownReason), details: p.error, link: '#/storage' };
    case 'no_reserve':
      return { title: [t('notice.no_reserve.title', { pool: p.pool || '—' })], body: t('notice.no_reserve.text'), link: '#/backups' };
    case 'snapshot_failed':
      return { title: [t('notice.snapshot_failed.title', { pool: p.pool || '—' })], body: withReason(t('notice.snapshot_failed.text'), p, ownReason), details: p.error, link: '#/backups' };
    case 'snapshots_pruned':
      return { title: [t('notice.snapshots_pruned.title', { pool: p.pool || '—' })], body: t('notice.snapshots_pruned.text', { count: p.count || '—' }), link: '#/backups' };
    case 'snapshots_floor':
      return { title: [t('notice.snapshots_floor.title', { pool: p.pool || '—', percent: p.percent || '—' })], body: t('notice.snapshots_floor.text'), link: '#/backups' };
    case 'mass_change':
      return { title: [t('notice.mass_change.title', { pool: p.pool || '—' })], body: t('notice.mass_change.text', { percent: p.percent || '—', files: p.files || '—' }), link: `#/backups/versions/${encodeURIComponent(p.pool)}/${encodeURIComponent(p.subvolume)}` };
    case 'pool_full_of_files':
      return { title: [t('notice.pool_full_of_files.title', { pool: p.pool || '—', percent: p.percent || '—' })], body: t('notice.pool_full_of_files.text'), link: '#/backups' };
    case 'clock_wrong':
      return { title: [t('notice.clock_wrong.title', { now: p.now || '—' })], body: t('notice.clock_wrong.text', { last: p.last || '—' }), link: '#/backups' };
    case 'backup_key_waits':
      return { title: [t('notice.backup_key_waits.title', { name: p.name || '—' })], body: t('notice.backup_key_waits.text'), link: `#/backups/to/${encodeURIComponent(p.id)}` };
    case 'backup_failed':
      return { title: [t('notice.backup_failed.title', { name: p.name || '—' })], body: withReason(t('notice.backup_failed.text'), p), details: p.error, link: `#/backups/to/${encodeURIComponent(p.id)}` };
    case 'backup_stale':
      return { title: [t('notice.backup_stale.title', { name: p.name || '—' })], body: t('notice.backup_stale.text', { last: p.last || '—' }), link: `#/backups/to/${encodeURIComponent(p.id)}` };
    case 'backup_check_failed':
      return { title: [t('notice.backup_check_failed.title', { name: p.name || '—' })], body: withReason(t('notice.backup_check_failed.text'), p), details: p.error, link: `#/backups/to/${encodeURIComponent(p.id)}` };
    case 'backup_disk_done':
      return { title: [t('notice.backup_disk_done.title', { name: p.name || '—' })], body: t('notice.backup_disk_done.text') };
    case 'restore_done':
      return { title: [t('notice.restore_done.title', { name: p.name || '—' })], body: t('notice.restore_done.text', { files: p.files || '—', where: p.where || '—' }) };
    case 'restore_failed':
      return { title: [t('notice.restore_failed.title', { name: p.name || '—' })], body: withReason(t('notice.restore_failed.text'), p), details: p.error, link: '#/backups' };
    default:
      return { title: [t('node.n_other')], body: '' };
  }
}

/** Why an app does not work. */
export const appError = (code) => ({
  image: t('trouble.app_image'), no_room: t('trouble.app_no_room'), system_full: t('trouble.app_system_full'), folder_gone: t('trouble.app_folder_gone'), start: t('trouble.app_start'), undone: t('trouble.app_undone'),
  pool_away: t('trouble.app_pool_away'), stayed: t('trouble.app_stayed'), cancelled: t('trouble.app_cancelled'),
}[code] || t('trouble.app_failed'));

/** title and text of a trouble that has no notice, by its code. */
function own(x) {
  const name = nameOf(x.ref);
  const pool = x.pool ? x.pool.title || x.pool.name : '';
  const code = x.code;
  if (code.startsWith('app_')) return [t('trouble.app', { name }), appError(code.slice(4))];
  return {
    disk_failing: () => [t('trouble.disk_failing', { name: driveName(x.item) }), t('trouble.disk_failing_text')],
    disk_wearing: () => [t('trouble.disk_wearing', { name: driveName(x.item) }), t('trouble.disk_wearing_text')],
    disk_out: () => [t('trouble.disk_out', { name: driveName(x.item), pool }), t('trouble.disk_out_text')],
    disk_errors: () => [t('trouble.disk_errors', { name: driveName(x.item) }), t('trouble.disk_errors_text', { n: num(x.errors) })],
    pool_errors: () => [t('trouble.pool_errors', { name }), t('trouble.disk_errors_text', { n: num(x.errors) })],
    pool_degraded: () => [t('trouble.pool_degraded', { name }), t('trouble.pool_degraded_text')],
    pool_down: () => [t('trouble.pool_down', { name }), t('trouble.pool_down_text')],
    pool_interrupted: () => [t('trouble.pool_interrupted', { name }), t('trouble.pool_interrupted_text')],
    pool_change: () => [t('notice.pool_change.title', { pool: name }), t('trouble.pool_change_text')],
    archive_degraded: () => [t('notice.archive_degraded.title', { pool: name }), t('notice.archive_degraded.text')],
    archive_down: () => [t('trouble.pool_down', { name }), t('trouble.pool_down_text')],
    archive_held: () => [t('trouble.archive_held', { name }), t('notice.archive_held.text')],
    archive_failed: () => [t('notice.archive_failed.title', { pool: name }), t('trouble.archive_failed_text')],
    service_failed: () => [t('trouble.service', { name: svcTitle(x.item.name) }), x.ref === 'library/all' ? t('trouble.service_media') : x.ref === 'group/shares' ? t('trouble.service_smb') : t('trouble.service_text')],
    backup_failed: () => [t('notice.backup_failed.title', { name }), withReason(t('notice.backup_failed.text'), { reason: x.item?.status?.error })],
    backup_damaged: () => [t('notice.backup_check_failed.title', { name }), withReason(t('notice.backup_check_failed.text'), { reason: x.item?.status?.error })],
    backup_key: () => [t('notice.backup_key_waits.title', { name }), t('notice.backup_key_waits.text')],
    backup_stopped: () => [t('trouble.backup_stopped', { name }), t('notice.backup_failed.text')],
    versions_paused: () => [t('trouble.versions_paused', { name }), t('trouble.versions_paused_text')],
    net_none: () => [t('trouble.net_none'), t('trouble.net_none_text')],
    net_limited: () => [t('trouble.net_limited'), t('trouble.net_limited_text')],
    net_portal: () => [t('trouble.net_limited'), t('trouble.net_limited_text')],
    library_error: () => [t('trouble.library_error', { name: x.item.name }), t('trouble.library_text')],
    library_closed: () => [t('trouble.library_closed', { name: x.item.name }), t('trouble.library_text')],
  }[code]?.() || [t('node.n_other'), ''];
}

/**
 * troubleWords(x) → { title, text, href, go, at, details }: a trouble of store.health
 * in words. `go` names the button that leads to it, `at` is "today, 09:12" or ''.
 */
export function troubleWords(x) {
  const n = x.notices[0];
  // The state of an object says more than its notice; a notice alone speaks for itself.
  const [title, text, details, link] = x.code === n?.code && !x.item
    ? (() => { const w = noticeWords(n, store); return [plain(w.title), w.body, w.details, w.link]; })()
    : [...own(x), n ? noticeWords(n, store).details : '', null];
  return { title, text, details: details || '', href: link || hrefOf(x.ref), go: goWord(link ? refOfLink(link) : x.ref), at: n ? when(n.last) : '' };
}

/** The button that leads to an object, by its kind. */
const goWord = (ref) => ({
  disk: t('trouble.go_disk'), pool: t('trouble.go_pool'), archive: t('trouble.go_pool'), container: t('trouble.go_container'), service: t('trouble.go_service'), backup: t('trouble.go_backup'),
  versions: t('trouble.go_versions'), library: t('trouble.go_library'), network: t('trouble.go_network'), group: ref === 'group/containers' ? t('trouble.go_containers') : ref === 'group/shares' ? t('trouble.go_shares') : ref === 'group/backups' ? t('trouble.go_backup') : t('trouble.go_pools'),
}[parse(ref)[0]] || t('trouble.go_system'));
const refOfLink = (link) => ({ storage: 'group/pools', apps: 'group/containers', backups: 'group/backups', services: 'service/' }[link.slice(2).split('/')[0]] || 'system/all');

/**
 * The action that cures a trouble, or null: taken from the one list of actions, so it asks and
 * confirms exactly as it does on the page of the object.
 */
export function cureOf(x) {
  const code = x.code;
  const [places, want] = /^app_(start|failed|image|no_room|system_full|undone)$/.test(code) ? [[x.ref], /^(start|restart)$/]
    : code === 'service_failed' ? [[`service/${x.item.name}`], /^restart$/]
      : x.ref.startsWith('disk/') || /_degraded$/.test(code) ? [[x.pool && storageOf(x.pool), x.ref, holderOf(x.ref)], /replace|swap/]
        : code.startsWith('backup_') && code !== 'backup_key' && code !== 'backup_key_waits' ? [[x.ref], /^backup-run|^run$/] : [[], null];
  for (const ref of places.filter(Boolean)) {
    const it = actionsOf(ref).flat().find((a) => want.test(a.id) && a.run && !a.why);
    if (it) return it;
  }
  return null;
}
const storageOf = (p) => ['pool', 'archive'].map((k) => `${k}/${p.name}`).find((r) => refs(parse(r)[0]).includes(r));
/** The storage a disk is in, when it is in one. */
function holderOf(ref) {
  if (!ref.startsWith('disk/')) return null;
  const st = store.data('storage') || {};
  const mine = (m) => driveByDevice(store.data('disks'), m.device)?.id === parse(ref)[1];
  const p = (st.pools || []).find((y) => (y.health?.members || []).some(mine)) || (st.archives || []).find((y) => (y.disks || []).some(mine));
  return p ? storageOf(p) : null;
}

/** The buttons of a trouble: what cures it first, then the page where it is seen. before() runs at a click. */
export function troubleButtons(x, { small = true, before, testid } = {}) {
  const w = troubleWords(x);
  const it = cureOf(x);
  const link = linkButton({ label: w.go, href: w.href, small, kind: it || small ? '' : 'primary', testid: it ? undefined : testid });
  if (!it) return [link];
  const cure = button({ label: it.label, small, kind: small ? '' : 'primary', testid, onClick: () => { before?.(); return cureOf(x)?.run(); } });
  return [cure, link];
}

const SOURCE = () => ({
  disks: t('source.disks'), storage: t('source.storage'), sharing: t('source.sharing'), apps: t('source.apps'), services: t('source.services'),
  network: t('source.network'), backups: t('source.backups'), libraryStatus: t('source.library'), users: t('source.users'),
});
/** Sources that could not be read, as one sentence, or ''. */
export const unreadWords = (health) => (health.failed.length ? t('trouble.unread', { what: [...new Set(health.failed.map((k) => SOURCE()[k]))].filter(Boolean).join(', ') }) : '');
export const unreadWhy = (health) => (health.failed.length ? errText(store.get(health.failed[0]).error) : '');
