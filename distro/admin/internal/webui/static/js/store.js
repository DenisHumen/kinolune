// SPDX-License-Identifier: MPL-2.0
// The shared polling store (DIST-040 spec §3.3, §3.11). One poller per API
// source, paused while the tab is hidden; each source keeps {data, error, at}.
// Pages subscribe instead of fetching what the store already has, and call
// store.refresh(keys) after a change. A late answer never overwrites a newer one.

import { ApiError, get } from './api.js';

/**
 * Sources. `every` is ms or a function of the current data (faster while an
 * operation runs). `lazy` sources are polled only while someone subscribes.
 * `feature` gates a source on the API parts detected from openapi.yaml.
 */
const SOURCES = {
  system: { path: '/api/v1/system', every: 10000 },
  notices: { path: '/api/v1/notices', every: 10000 },
  services: { path: '/api/v1/services', every: 10000 },
  disks: { path: '/api/v1/disks', every: 10000 },
  storage: { path: '/api/v1/storage', every: 10000 },
  network: { path: '/api/v1/network', every: (d) => (d && d.address_change && ['applying', 'waiting'].includes(d.address_change.state) ? 2000 : 10000) },
  connections: { path: '/api/v1/network/connections', every: 10000 },
  sharing: { path: '/api/v1/sharing', every: (d) => (d && (d.shares || []).some((x) => x.folder && x.folder.move_to) ? 3000 : 10000), feature: 'sharing' },
  backups: { path: '/api/v1/backups', every: (d) => (d && ((d.targets || []).some((b) => b.status.running) || (d.restores || []).some((r) => r.state === 'running' || r.state === 'queued')) ? 3000 : 15000), feature: 'backups' },
  snapshots: { path: '/api/v1/snapshots', every: 30000, feature: 'backups' },
  update: { path: '/api/v1/system/update', every: (d) => (d && d.operation ? 2000 : 10000) },
  users: { path: '/api/v1/users', every: 30000, feature: 'users' },
  // Lazy: only while a page shows them.
  firewall: { path: '/api/v1/firewall', every: 10000, lazy: true },
  ssh: { path: '/api/v1/ssh', every: 10000, lazy: true, feature: 'ssh' },
  history: { path: '/api/v1/system/history', every: 10000, lazy: true },
  updateStatus: { path: '/api/v1/system/update/status', every: (d) => (d && d.update && d.update.operation ? 2000 : 10000), lazy: true },
  power: { path: '/api/v1/power', every: 30000, lazy: true },
};

const state = new Map(); // key → {def, data, error, at, loading, seq, applied, timer, subs, json, promise}
const listeners = new Set(); // {keys:Set, fn}
let features = {};
let running = false;
let version = 0;
let healthCache = null;
let healthVersion = -1;
const pendingNotify = new Set();
let notifyQueued = false;

function slot(key) {
  let s = state.get(key);
  if (!s) {
    const def = SOURCES[key];
    if (!def) throw new Error(`store: unknown source ${key}`);
    s = { def, data: null, error: null, at: 0, loading: false, seq: 0, applied: 0, timer: 0, subs: 0, json: '', promise: null };
    state.set(key, s);
  }
  return s;
}

const enabled = (s) => !s.def.feature || features[s.def.feature];
const active = (s) => running && enabled(s) && (!s.def.lazy || s.subs > 0);

function schedule(key) {
  const s = slot(key);
  clearTimeout(s.timer);
  s.timer = 0;
  if (!active(s) || document.hidden) return;
  const ms = typeof s.def.every === 'function' ? s.def.every(s.data) : s.def.every;
  s.timer = setTimeout(() => { fetchOne(key).catch(() => {}); }, ms);
}

function queueNotify(key) {
  pendingNotify.add(key);
  if (notifyQueued) return;
  notifyQueued = true;
  queueMicrotask(() => {
    notifyQueued = false;
    const keys = [...pendingNotify];
    pendingNotify.clear();
    for (const l of [...listeners]) {
      if (listeners.has(l) && keys.some((k) => l.keys.has(k))) {
        try { l.fn(store); } catch (e) { console.error(e); }
      }
    }
  });
}

/** Fetches one source now. Resolves with its slot; never rejects except on 401. */
function fetchOne(key) {
  const s = slot(key);
  if (!enabled(s)) return Promise.resolve(view(key));
  const mine = ++s.seq;
  s.loading = true;
  const p = get(s.def.path).then((data) => {
    if (mine < s.applied) return;
    s.applied = mine;
    const json = JSON.stringify(data);
    const changed = json !== s.json || s.error !== null;
    s.data = data;
    s.json = json;
    s.error = null;
    s.at = Date.now();
    if (changed) { version++; queueNotify(key); }
  }, (e) => {
    if (mine < s.applied) return;
    s.applied = mine;
    if (e instanceof ApiError && e.status === 401) return; // the shell goes to the login page
    const was = s.error && `${s.error.code}`;
    s.error = e;
    if (was !== `${e.code}`) { version++; queueNotify(key); }
  }).finally(() => {
    if (mine === s.seq) { s.loading = false; s.promise = null; }
    schedule(key);
  }).then(() => view(key));
  s.promise = p;
  return p;
}

/** A read-only snapshot of a source. */
function view(key) {
  const s = slot(key);
  return { data: s.data, error: s.error, at: s.at, loading: s.loading || (!s.at && !s.error && enabled(s)), enabled: enabled(s) };
}

function onVisibility() {
  if (!running) return;
  for (const key of state.keys()) {
    const s = slot(key);
    if (document.hidden) { clearTimeout(s.timer); s.timer = 0; } else if (active(s)) fetchOne(key).catch(() => {});
  }
}

export const store = {
  /** Starts polling the base sources; `feats` = detectFeatures(). */
  start(feats) {
    features = feats || {};
    running = true;
    for (const key of Object.keys(SOURCES)) {
      const s = slot(key);
      if (active(s)) fetchOne(key).catch(() => {});
    }
  },

  /** Stops polling and forgets all data (sign-out). */
  stop() {
    running = false;
    for (const s of state.values()) clearTimeout(s.timer);
    state.clear();
    listeners.clear();
    version++;
  },

  get features() { return features; },

  /** {data, error, at, loading, enabled} of one source. `data` stays the last good answer when `error` is set. */
  get(key) { return view(key); },

  /** Shortcut: the data of a source or null. */
  data(key) { return slot(key).data; },

  /**
   * Calls fn(store) now and whenever one of `keys` changes (data or error).
   * Subscribing to a lazy source starts its polling; a source never loaded is
   * fetched. Returns the unsubscribe function.
   */
  subscribe(keys, fn, { now = true } = {}) {
    keys = [].concat(keys);
    const l = { keys: new Set(keys), fn };
    listeners.add(l);
    for (const k of keys) {
      const s = slot(k);
      s.subs++;
      if (running && enabled(s) && !s.at && !s.promise) fetchOne(k).catch(() => {});
      else if (s.def.lazy && s.subs === 1 && running && !s.promise) fetchOne(k).catch(() => {});
    }
    if (now) { try { fn(store); } catch (e) { console.error(e); } }
    let done = false;
    return () => {
      if (done) return;
      done = true;
      listeners.delete(l);
      for (const k of keys) {
        const s = state.get(k);
        if (!s) continue;
        s.subs = Math.max(0, s.subs - 1);
        if (s.def.lazy && !s.subs) { clearTimeout(s.timer); s.timer = 0; }
      }
    };
  },

  /** Calls the subscribers of `keys` again without fetching (a page's own state changed, e.g. a request in flight). */
  touch(keys) {
    for (const k of [].concat(keys)) queueNotify(k);
  },

  /** Fetches `keys` (all active sources when omitted) now; resolves when they are in. */
  refresh(keys) {
    const list = keys ? [].concat(keys) : [...state.keys()].filter((k) => active(slot(k)));
    return Promise.all(list.map((k) => fetchOne(k).catch(() => view(k))));
  },

  /**
   * Adds a source at run time (e.g. one service's detail): store.define('svc:x', {path, every, lazy: true}).
   * Defining an existing key with the same path is a no-op.
   */
  define(key, def) {
    if (SOURCES[key] && SOURCES[key].path === def.path) return key;
    SOURCES[key] = { every: 10000, lazy: true, ...def };
    const s = state.get(key);
    if (s) s.def = SOURCES[key];
    return key;
  },

  /** The computed health of the node (tree dot, header pill, health strip). */
  get health() {
    if (healthVersion !== version || !healthCache) {
      healthCache = computeHealth();
      healthVersion = version;
    }
    return healthCache;
  },
};

document.addEventListener('visibilitychange', onVisibility);

// --- health (§4.2) --------------------------------------------------------------------------

const RANK = { ok: 0, off: 0, unknown: 1, warn: 2, bad: 3 };
/** The worse of two levels (ok < unknown < warn < bad). */
export const worst = (...levels) => levels.reduce((a, b) => ((RANK[b] ?? 0) > (RANK[a] ?? 0) ? b : a), 'ok');

/** Lamp levels of API states, shared by the tree, tables and headers. */
/** What people call the storage `name` (DIST-046); its folder keeps the name. */
export const poolTitle = (name) => ((((store.data('storage') || {}).pools || []).find((p) => p.name === name)) || {}).title || name;

export const levels = {
  drive: (d) => ({ ok: 'ok', warning: 'warn', failing: 'bad' }[d && d.health && d.health.status] || 'unknown'),
  pool: (p) => ({ ok: 'ok', degraded: 'bad', rebuilding: 'warn', checking: 'warn', changing: 'warn', down: 'bad' }[p && p.health && p.health.state] || (p && p.health ? 'unknown' : (p && p.mounted === false ? 'bad' : 'ok'))),
  archive: (a) => ({ ok: 'ok', protecting: 'ok', checking: 'ok', held: 'warn', failed: 'warn', rebuilding: 'warn', degraded: 'bad', down: 'bad' }[a && a.state] || 'unknown'),
  service: (u) => ({ active: 'ok', failed: 'bad', activating: 'warn', reloading: 'warn', deactivating: 'warn' }[u && u.active_state] || 'off'),
  device: (d) => (d && d.state === 'activated' ? 'ok' : 'off'),
  connectivity: (n) => ({ full: 'ok', limited: 'warn', portal: 'warn', none: 'bad' }[n && n.connectivity] || 'unknown'),
  backup: (b) => (b.status.check_error || (b.status.error && b.status.error !== 'canceled' && !b.status.running) ? 'bad' : !b.confirmed || b.pending_key || b.status.error ? 'warn' : !b.enabled ? 'off' : b.status.success ? 'ok' : 'unknown'),
  versions: (s) => (s.paused ? 'bad' : s.policy.enabled ? 'ok' : 'off'),
  notice: (n) => ({ critical: 'bad', warning: 'warn' }[n && n.level] || 'ok'),
};

/**
 * {level: ok|warn|bad|unknown, warn, bad, problems: [{kind, id, level, href, item}], failed: [source keys]}.
 * Problems are distinct objects: a SMART or RAID notice about a drive that is
 * already counted as sick is not counted again.
 */
function computeHealth() {
  const g = (k) => (state.get(k) || {});
  const failed = ['notices', 'services', 'disks'].filter((k) => g(k).error && !g(k).data);
  const problems = [];
  const drives = (g('disks').data && g('disks').data.drives) || [];
  const sickDrives = new Set();
  for (const d of drives) {
    const lv = levels.drive(d);
    if (lv === 'warn' || lv === 'bad') {
      problems.push({ kind: 'drive', id: d.id, level: lv, href: `#/storage/drive/${encodeURIComponent(d.id)}`, item: d });
      for (const b of [d.id, d.device, ...(d.blocks || []).map((x) => x.device)]) if (b) sickDrives.add(String(b).replace(/^\/dev\//, ''));
    }
  }
  for (const p of ((g('storage').data && g('storage').data.pools) || [])) {
    const lv = levels.pool(p);
    if (lv === 'warn' || lv === 'bad') problems.push({ kind: 'pool', id: p.name, level: lv, href: `#/storage/pool/${encodeURIComponent(p.name)}`, item: p });
  }
  for (const a of ((g('storage').data && g('storage').data.archives) || [])) {
    const lv = levels.archive(a);
    if (lv === 'warn' || lv === 'bad') problems.push({ kind: 'pool', id: `archive:${a.name}`, level: lv, href: `#/storage/archive/${encodeURIComponent(a.name)}`, item: a });
  }
  for (const u of ((g('services').data && g('services').data.services) || [])) {
    if (u.active_state === 'failed') problems.push({ kind: 'service', id: u.name, level: 'bad', href: `#/services/${encodeURIComponent(u.name)}`, item: u });
  }
  for (const n of ((g('notices').data && g('notices').data.notices) || [])) {
    if (n.read) continue;
    const lv = levels.notice(n);
    if (lv === 'ok') continue;
    const disk = n.params && n.params.disk && String(n.params.disk).replace(/^\/dev\//, '');
    if (disk && /^(disk_smart|raid_)/.test(n.code) && sickDrives.has(disk)) continue;
    problems.push({ kind: 'notice', id: n.id, level: lv, href: '#/node', item: n });
  }
  const bad = problems.filter((p) => p.level === 'bad').length;
  const warn = problems.filter((p) => p.level === 'warn').length;
  let level = bad ? 'bad' : warn ? 'warn' : 'ok';
  if (level === 'ok' && failed.length) level = 'unknown';
  const loaded = ['notices', 'services', 'disks'].every((k) => g(k).at || g(k).error);
  if (!loaded && level === 'ok') level = 'unknown';
  return { level, bad, warn, problems, failed, loaded };
}
