// SPDX-License-Identifier: MPL-2.0
// What is wrong, once, and where to put the mark (DIST-064). Pure: no imports, no words, no page.
// One cause gives one trouble and one mark, on its culprit: a sick disk marks the disk, not its
// storage; a stopped media service marks the library, not "System". Tested by health_test.mjs.
//
//   examine(slots)  → { level, bad, warn, troubles, marks, full, failed, loaded }
//     slots         { disks: { data, status }, storage: …, … } (status: 'loading' | 'ok' | 'error' | 'off')
//     troubles      [{ ref, family, level: 'bad' | 'warn', code, item, device?, notices: [] }], the worst first
//     marks         { 'disk/WDC-1': 'warn', 'container/kavita': 'off', 'pool/media': 'busy', … }; fine has no entry
//     full          { 'pool/media': 'bad' }: storages with almost no room, also when the message was hidden
//     failed        keys of sources that could not be read

const RANK = { ok: 0, off: 0, unknown: 1, busy: 1, warn: 2, bad: 3 };
/** The worse of levels (ok < unknown, busy < warn < bad). */
export const worst = (...list) => list.reduce((a, b) => ((RANK[b] ?? 0) > (RANK[a] ?? 0) ? b : a), 'ok');

/** The level of one thing of the API by its own state, for its own page and table row. */
export const levels = {
  drive: (d) => ({ ok: 'ok', warning: 'warn', failing: 'bad' }[d?.health?.status] || 'unknown'),
  pool: (p) => {
    const s = p?.health?.state;
    if (s === 'changing' && p.health.change?.error) return 'warn';
    const own = { ok: 'ok', degraded: 'bad', rebuilding: 'busy', checking: 'busy', changing: 'busy', down: 'bad' }[s];
    if (p?.mounted === false && (!own || own === 'ok')) return 'bad';
    return own || (p?.health ? 'unknown' : 'ok');
  },
  archive: (a) => ({ ok: 'ok', protecting: 'ok', checking: 'ok', held: 'warn', failed: 'warn', rebuilding: 'busy', degraded: 'bad', down: 'bad' }[a?.state] || 'unknown'),
  service: (u) => ({ active: 'ok', failed: 'bad', activating: 'busy', reloading: 'busy', deactivating: 'busy' }[u?.active_state] || 'off'),
  device: (d) => (d?.state === 'activated' ? 'ok' : 'off'),
  connectivity: (n) => ({ full: 'ok', limited: 'warn', portal: 'warn', none: 'bad' }[n?.connectivity] || 'unknown'),
  backup: (b) => {
    const st = b.status;
    if (st.check_error || (st.error && st.error !== 'canceled' && !st.running)) return 'bad';
    if (!b.confirmed || b.pending_key || st.error) return 'warn';
    if (st.running) return 'busy';
    if (!b.enabled) return 'off';
    return st.success ? 'ok' : 'unknown';
  },
  versions: (s) => (s.paused ? 'bad' : s.policy.enabled ? 'ok' : 'off'),
  app: (a) => {
    if (a.error) return 'bad';
    if (a.phase) return 'busy';
    return { running: 'ok', starting: 'busy', restarting: 'bad', stopped: 'off', away: 'bad' }[a.status?.state] || 'unknown';
  },
  library: (l) => (l.last_error || l.closed_disk || l.closed_folder ? 'warn' : 'ok'),
  notice: (n) => ({ critical: 'bad', warning: 'warn' }[n?.level] || 'ok'),
};

/** Services with a place of their own in the tree; the rest are in "System". */
export const SERVICE_OF = { 'alpha-media.service': 'library/all', 'smb.service': 'group/shares' };
/** Which group of the tree a source fills. */
const GROUP_OF = { disks: 'group/pools', storage: 'group/pools', sharing: 'group/shares', apps: 'group/containers', services: 'system/all', network: 'network/all', backups: 'group/backups', libraryStatus: 'library/all', users: 'group/people' };

/** A code of a notice → [what it is about, its family]. */
function aboutNotice(n, { disk, pool }) {
  const p = n.params || {};
  const family = {
    disk_smart: 'health', raid_disk_failed: 'health', raid_degraded: 'health', scrub_errors: 'errors', archive_degraded: 'health', archive_held: 'health', archive_lost: 'lost', archive_failed: 'health',
    space_low: 'space', space_full: 'space', pool_full_of_files: 'space', snapshots_floor: 'space', no_reserve: 'space', snapshots_pruned: 'space',
    pool_change: 'change', snapshot_failed: 'versions', mass_change: 'mass', clock_wrong: 'clock',
    backup_failed: 'health', backup_check_failed: 'health', backup_stale: 'health', backup_key_waits: 'health', restore_failed: 'restore',
  }[n.code] || n.code;
  if (n.code === 'disk_smart' && disk(p.disk)) return [`disk/${disk(p.disk).id}`, family];
  if (n.code === 'disk_check_failed' && disk(p.disk)) return [`disk/${disk(p.disk).id}`, 'health'];
  if (n.code === 'raid_disk_failed' && disk(p.disk)) return [`disk/${disk(p.disk).id}`, family];
  if (p.pool || p.array) return [pool(p.pool || p.array), family];
  // The part of the disk for the system: no storage is full, and nothing in a storage makes room there.
  if (p.path === '/var') return ['system/all', family];
  if (n.code.startsWith('space_')) return [pool(String(p.path || '').split('/').pop()), family];
  if (n.code.startsWith('backup_')) return [`backup/${p.id}`, family];
  if (n.code === 'restore_failed') return ['group/backups', family];
  return ['system/all', family];
}

const FULL = ['space_low', 'space_full', 'pool_full_of_files', 'snapshots_floor'];
/** How bad it is that a storage is nearly full: 'warn', 'bad' or ''. A message put away by a person does not make room. */
export const tight = (health, ref) => health.full[ref] || '';

export function examine(slots) {
  const data = (k) => slots[k]?.data;
  const troubles = [];
  const marks = {};
  const full = {};
  const mark = (ref, level) => { if (level !== 'ok') marks[ref] = marks[ref] ? worst(marks[ref], level) : level; };
  const add = (ref, family, level, code, item, more = {}) => {
    const was = troubles.find((x) => x.ref === ref && x.family === family);
    if (was) { was.level = worst(was.level, level); mark(ref, level); return was; }
    const x = { ref, family, level, code, item, notices: [], ...more };
    troubles.push(x);
    mark(ref, level);
    return x;
  };

  const drives = data('disks')?.drives || [];
  const pools = data('storage')?.pools || [];
  const archives = data('storage')?.archives || [];
  const bare = (x) => String(x || '').replace(/^\/dev\//, '');
  const said = (d) => `${[d.vendor, d.model].filter(Boolean).join(' ')} …${String(d.serial || '').slice(-4)}`; // the name a notice has for a disk
  const disk = (dev) => (dev ? drives.find((d) => String(dev).includes('…') && said(d).endsWith(dev) || [d.id, ...(d.devices || []), ...(d.blocks || []).map((b) => b.device)].some((x) => bare(x) === bare(dev))) : undefined);
  const pool = (name) => {
    const is = (x) => x.name === name || x.title === name; // a notice may have the name people gave
    const a = archives.find(is), p = pools.find(is);
    return a ? `archive/${a.name}` : p ? `pool/${p.name}` : 'group/pools';
  };

  for (const d of drives) {
    const level = levels.drive(d);
    if (level === 'warn' || level === 'bad') add(`disk/${d.id}`, 'health', level, level === 'bad' ? 'disk_failing' : 'disk_wearing', d);
  }
  for (const p of pools) {
    const ref = `pool/${p.name}`;
    const hl = p.health || {};
    const members = hl.members || [];
    // A pool that lost a present disk is not a second trouble: the mark is on that disk.
    const broken = members.find((m) => m.state === 'failed' && disk(m.device));
    if (hl.state === 'degraded' && broken) add(`disk/${disk(broken.device).id}`, 'health', 'bad', 'disk_out', disk(broken.device), { pool: p });
    else if (hl.state === 'degraded') add(ref, 'health', 'bad', 'pool_degraded', p);
    else if (levels.pool(p) === 'bad') add(ref, 'health', 'bad', 'pool_down', p);
    if (hl.interrupted) add(ref, 'change', 'warn', 'pool_interrupted', p);
    if (hl.change?.error) add(ref, 'change', 'warn', 'pool_change', p);
    if (levels.pool(p) === 'busy') mark(ref, 'busy');
    for (const m of members) {
      if (!(m.errors > 0) || m.state === 'failed') continue;
      const d = disk(m.device);
      if (d) add(`disk/${d.id}`, 'health', 'warn', 'disk_errors', d, { pool: p, errors: m.errors });
      else add(ref, 'errors', 'warn', 'pool_errors', p, { errors: m.errors });
    }
  }
  for (const a of archives) {
    const level = levels.archive(a);
    const broken = (a.disks || []).find((m) => m.state !== 'ok' && m.state !== 'missing' && disk(m.device));
    if (level === 'bad' && a.state === 'degraded' && broken) add(`disk/${disk(broken.device).id}`, 'health', 'bad', 'disk_out', disk(broken.device), { pool: a });
    else if (level === 'bad' || level === 'warn') add(`archive/${a.name}`, 'health', level, `archive_${a.state}`, a);
    else if (level === 'busy') mark(`archive/${a.name}`, 'busy');
  }
  for (const u of data('services')?.services || []) {
    if (u.active_state !== 'failed') continue;
    add(SERVICE_OF[u.name] || `service/${u.name}`, 'service', 'bad', 'service_failed', u);
  }
  for (const b of data('backups')?.targets || []) {
    const level = levels.backup(b);
    if (level === 'bad') add(`backup/${b.id}`, 'health', 'bad', b.status.check_error ? 'backup_damaged' : 'backup_failed', b);
    else if (level === 'warn') add(`backup/${b.id}`, 'health', 'warn', !b.confirmed || b.pending_key ? 'backup_key' : 'backup_stopped', b);
    else if (level !== 'unknown') mark(`backup/${b.id}`, level);
  }
  for (const s of data('snapshots')?.subvolumes || []) {
    const ref = `versions/${s.pool}/${s.subvolume}`;
    if (s.paused) add(ref, 'versions', 'bad', 'versions_paused', s);
    else if (!s.policy.enabled) mark(ref, 'off');
  }
  for (const a of data('apps')?.apps || []) {
    const level = levels.app(a);
    if (level === 'bad') add(`container/${a.id}`, 'health', 'bad', a.error ? `app_${a.error}` : a.status.state === 'away' ? 'app_pool_away' : 'app_start', a);
    else if (level !== 'unknown') mark(`container/${a.id}`, level);
  }
  const net = data('network');
  if (net && ['bad', 'warn'].includes(levels.connectivity(net))) add('network/all', 'health', levels.connectivity(net), `net_${net.connectivity}`, net);
  for (const l of data('libraryStatus')?.libraries || []) {
    if (levels.library(l) === 'warn' && marks['library/all'] !== 'bad') add('library/all', `folder ${l.id}`, 'warn', l.last_error ? 'library_error' : 'library_closed', l);
  }

  for (const n of data('notices')?.notices || []) {
    const level = levels.notice(n);
    if (level === 'ok') continue;
    const [ref, family] = aboutNotice(n, { disk, pool });
    if (FULL.includes(n.code)) full[ref] = worst(full[ref] || 'ok', level);
    if (n.read) continue;
    // Pending and failed copies are known from their own state; a notice of a copy deleted since says nothing new.
    if (n.code.startsWith('backup_') && slots.backups?.status === 'ok' && !(data('backups').targets || []).some((b) => `backup/${b.id}` === ref)) continue;
    // A storage that is whole again knows it before its notice is taken back (BUG-855).
    if (n.code === 'raid_degraded' && pools.some((p) => `pool/${p.name}` === ref && levels.pool(p) === 'ok')) continue;
    add(ref, family, level, n.code, null).notices.push(n);
  }

  const weight = (x) => (x.level !== 'bad' ? 2 : /^(disk|pool|archive)\//.test(x.ref) ? 0 : 1);
  troubles.sort((a, b) => weight(a) - weight(b));

  const failed = Object.keys(GROUP_OF).filter((k) => slots[k]?.status === 'error' && !slots[k].data);
  for (const k of failed) mark(GROUP_OF[k], 'unknown');
  const loaded = ['notices', 'services', 'disks'].every((k) => slots[k] && slots[k].status !== 'loading');
  const bad = troubles.filter((x) => x.level === 'bad').length;
  const warn = troubles.length - bad;
  const level = bad ? 'bad' : warn ? 'warn' : failed.length || !loaded ? 'unknown' : 'ok';
  return { level, bad, warn, troubles, marks, full, failed, loaded };
}
