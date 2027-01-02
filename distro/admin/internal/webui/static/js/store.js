// SPDX-License-Identifier: MPL-2.0
// The shared polling store. One poller per API source, paused while the tab is
// hidden; each source keeps its last good data and a status: 'loading', 'ok',
// 'error' (old data stays) or 'off' (this server does not have the feature).
// Pages subscribe instead of fetching what the store already has, and call
// store.refresh(keys) after a change. A late answer never overwrites a newer one.
// What is wrong is worked out in health.js, in one place.

import { ApiError, get } from './api.js';
import { examine, levels, tight, worst } from './health.js';

export { levels, tight, worst };

const ADDED = '/api/v1/media/items?sort=added&desc=true&limit=7';
/** The media server lists films or shows, not both: the newest seven of the two lists. */
const newest = async () => {
  const [films, shows] = await Promise.all([get(ADDED), get(`${ADDED}&kind=show`)]);
  return { items: [...films.items, ...shows.items].sort((a, b) => (b.added_ms || 0) - (a.added_ms || 0)).slice(0, 7) };
};

/** A storage is being filled or changed: its progress is on every page (dock.js). */
const working = (d) => [...(d?.pools || []), ...(d?.archives || [])].some((p) => p.health?.rebuild >= 0 || (p.health?.change && !p.health.change.error) || (p.job && p.last?.restore));

/**
 * Sources. `every` is ms or a function of the current data (faster while an
 * operation runs). `lazy` sources are polled only while someone subscribes.
 * `calm`: the shortest wait while nothing runs and no page shows the source, only
 * the frame around the pages (BUG-875), ms or a function as well: each answer starts a helper on the server.
 * `load` asks itself instead of `path`. `feature` gates a source on the API parts detected from openapi.yaml.
 */
const SOURCES = {
  system: { path: '/api/v1/system', every: 10000 },
  notices: { path: '/api/v1/notices', every: 10000 },
  services: { path: '/api/v1/services', every: 10000 },
  disks: { path: '/api/v1/disks', every: (d) => (d && (d.drives || []).some((x) => [x.check, x.erase].some((y) => y && y.state === 'running')) ? 5000 : 10000) },
  storage: { path: '/api/v1/storage', every: 10000, calm: (d) => (working(d) ? 10000 : 30000) },
  network: { path: '/api/v1/network', every: (d) => (d && d.address_change && ['applying', 'waiting'].includes(d.address_change.state) ? 2000 : 10000) },
  connections: { path: '/api/v1/network/connections', every: 10000 },
  sharing: { path: '/api/v1/sharing', every: (d) => (d && (d.shares || []).some((x) => x.folder && (x.folder.move_to || x.folder.carry)) ? 3000 : 10000), calm: 30000, feature: 'sharing' },
  backups: { path: '/api/v1/backups', every: (d) => (d && ((d.targets || []).some((b) => b.status.running) || (d.restores || []).some((r) => r.state === 'running' || r.state === 'queued')) ? 3000 : 15000), calm: 30000, feature: 'backups' },
  snapshots: { path: '/api/v1/snapshots', every: 30000, calm: 60000, feature: 'backups' },
  update: { path: '/api/v1/system/update', every: (d) => (d && d.operation ? 2000 : 10000) },
  users: { path: '/api/v1/users', every: 30000, calm: 60000, feature: 'users' },
  apps: { path: '/api/v1/apps', every: (d) => (d && (d.apps || []).some((a) => a.phase || (a.status && ['starting', 'restarting'].includes(a.status.state))) ? 3000 : 10000), calm: 30000, feature: 'apps' },
  places: { path: '/api/v1/files', every: 30000, calm: 60000, feature: 'files', off: (e) => e.status === 503 },
  // The media server answers through the admin; the same rights as the app.
  libraryStatus: { path: '/api/v1/media/libraries/status', every: (d) => (d && (d.scan || d.metadata) ? 3000 : 15000), feature: 'media' },
  tasks: { path: '/api/v1/tasks', every: (d) => (d && d.tasks.some((x) => x.state === 'running') ? 3000 : 15000), feature: 'tasks' },
  // Lazy: only while a page shows them.
  firstSteps: { path: '/api/v1/first-steps', every: (d) => (d && (d.finished || d.hidden) ? 300000 : 10000), lazy: true, feature: 'firstSteps' },
  recent: { load: newest, every: 60000, lazy: true, feature: 'media' },
  libraries: { path: '/api/v1/media/libraries', every: 30000, lazy: true, feature: 'media' },
  activity: { path: '/api/v1/media/system/activity', every: 10000, lazy: true, feature: 'media' },
  account: { path: '/api/v1/media/system/account', every: 15000, lazy: true, feature: 'media' },
  devices: { path: '/api/v1/media/devices', every: 15000, lazy: true, feature: 'media' },
  review: { path: '/api/v1/media/review', every: 30000, lazy: true, feature: 'media' },
  catalog: { path: '/api/v1/apps/catalog', every: 300000, lazy: true, feature: 'apps' },
  firewall: { path: '/api/v1/firewall', every: 10000, lazy: true },
  ssh: { path: '/api/v1/ssh', every: 10000, lazy: true, feature: 'ssh' },
  history: { path: '/api/v1/system/history', every: 10000, lazy: true },
  load: { path: '/api/v1/system/load', every: 60000, lazy: true },
  machine: { path: '/api/v1/machine', every: 30000, lazy: true },
  ups: { path: '/api/v1/ups', every: 10000, lazy: true },
  notify: { path: '/api/v1/notify', every: 30000, lazy: true },
  updateStatus: { path: '/api/v1/system/update/status', every: (d) => (d && d.update && d.update.operation ? 2000 : 10000), lazy: true },
  power: { path: '/api/v1/power', every: 30000, lazy: true },
};

const state = new Map(); // key → {def, data, error, at, loading, seq, applied, timer, subs, json, promise}
const listeners = new Set(); // {keys:Set, fn}
let features = {};
let running = false;
let version = 0;
let healthCache = null;
let lost = 0; // answers in a row that did not come: from LOST on there is no connection
const LOST = 3;
const IDLE = 10000; // asked more often than this: something runs, and it is being watched
let healthVersion = -1;
const forgets = new Set();
/** fn() runs when a person signs out or the session ends: a module drops what it keeps of theirs, the next one to sign in may be somebody else. */
export const onSignOut = (fn) => { forgets.add(fn); };
const pendingNotify = new Set();
let notifyQueued = false;

function slot(key) {
  let s = state.get(key);
  if (!s) {
    const def = SOURCES[key];
    if (!def) throw new Error(`store: unknown source ${key}`);
    s = { def, data: null, error: null, at: 0, loading: false, seq: 0, applied: 0, timer: 0, subs: 0, pages: 0, json: '', promise: null };
    state.set(key, s);
  }
  return s;
}

/** Who came for their files only (features.only) may read nothing else of the server. */
const enabled = (s) => (s.def.feature ? features[s.def.feature] : !features.only);
const active = (s) => running && enabled(s) && (!s.def.lazy || s.subs > 0);

/** The server does not have this part: not an error, its pages are simply not there. */
const absent = (s, e) => e.status === 404 || e.status === 403 || (e.status === 503 && /not (installed|available|configured)/.test(e.message)) || Boolean(s.def.off && s.def.off(e));

function schedule(key) {
  const s = slot(key);
  clearTimeout(s.timer);
  s.timer = 0;
  if (!active(s) || document.hidden) return;
  let ms = lost >= LOST && key === 'system' ? 3000 : s.error && absent(s, s.error) ? 60000 : typeof s.def.every === 'function' ? s.def.every(s.data) : s.def.every;
  if (s.def.calm && !s.pages && ms >= IDLE) ms = Math.max(ms, typeof s.def.calm === 'function' ? s.def.calm(s.data) : s.def.calm);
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

/** Counts answers that did not come. Both the loss and the return are news for everyone; after the return all is read again. */
function heard(ok) {
  const was = lost >= LOST;
  lost = ok ? 0 : lost + 1;
  const is = lost >= LOST;
  if (was === is) return;
  version++;
  for (const k of state.keys()) queueNotify(k);
  if (is) schedule('system');
  else store.refresh().catch(() => {});
}

/** Fetches one source now. Resolves with its slot; never rejects except on 401. */
function fetchOne(key) {
  const s = slot(key);
  if (!enabled(s)) return Promise.resolve(view(key));
  const mine = ++s.seq;
  s.loading = true;
  const p = (s.def.load ? s.def.load() : get(s.def.path)).then((data) => {
    heard(true);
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
    heard(!['network', 'timeout'].includes(e?.code));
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
  const off = !enabled(s) || Boolean(s.error && absent(s, s.error));
  return {
    data: s.data, error: s.error, at: s.at, loading: s.loading || (!s.at && !s.error && enabled(s)), enabled: enabled(s),
    status: off ? 'off' : s.error ? 'error' : s.at ? 'ok' : 'loading',
  };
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
    lost = 0;
    version++;
    for (const fn of forgets) fn();
  },

  get features() { return features; },

  /** {data, error, at, loading, enabled} of one source. `data` stays the last good answer when `error` is set. */
  get(key) { return view(key); },

  /** Shortcut: the data of a source or null. */
  data(key) { return slot(key).data; },

  /**
   * Calls fn(store) now and whenever one of `keys` changes (data or error).
   * Subscribing to a lazy source starts its polling; a source never loaded is
   * fetched. `frame`: what is there on every page, it does not hurry a calm
   * source. Returns the unsubscribe function.
   */
  subscribe(keys, fn, { now = true, frame = false } = {}) {
    keys = [].concat(keys);
    const l = { keys: new Set(keys), fn };
    listeners.add(l);
    for (const k of keys) {
      const s = slot(k);
      s.subs++;
      if (!frame) s.pages++;
      if (running && enabled(s) && !s.at && !s.promise) fetchOne(k).catch(() => {});
      else if (s.def.lazy && s.subs === 1 && running && !s.promise) fetchOne(k).catch(() => {});
      else if (s.def.calm && !frame && s.pages === 1 && running && !s.promise) { if (Date.now() - s.at >= IDLE) fetchOne(k).catch(() => {}); else schedule(k); }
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
        if (!frame) s.pages = Math.max(0, s.pages - 1);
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

  /** What is wrong now and where the marks go: see health.js. */
  get health() {
    if (healthVersion !== version || !healthCache) {
      healthCache = { ...examine(Object.fromEntries([...state.keys()].map((k) => [k, view(k)]))), offline: lost >= LOST };
      healthVersion = version;
    }
    return healthCache;
  },

  /** When the server last answered anything, ms (the strip "no connection"). */
  get lastSeen() { return Math.max(0, ...[...state.values()].map((s) => s.at)); },
};

document.addEventListener('visibilitychange', onVisibility);

/** What people call the storage `name` (DIST-046); its folder keeps the name. */
export const poolTitle = (name) => {
  const st = store.data('storage') || {};
  return [...(st.pools || []), ...(st.archives || [])].find((p) => p.name === name)?.title || name;
};
