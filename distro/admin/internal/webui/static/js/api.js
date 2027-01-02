// SPDX-License-Identifier: MPL-2.0
// REST client of alpha-admin (internal/server/openapi.yaml). Only documented endpoints.

let csrf = '';
const listeners = new Set();

/** Error of an API call: `code` is the API error code (or "network"), `status` the HTTP status. */
export class ApiError extends Error {
  constructor(status, code, message, body = {}, retryAfter = 0) {
    super(message || code);
    this.status = status;
    this.code = code;
    this.body = body;
    this.retryAfter = retryAfter;
  }
}

/** Called with no arguments when the session is gone (401). */
export function onLoggedOut(fn) { listeners.add(fn); }

export function setCsrf(token) { csrf = token || ''; }

/**
 * Every change made through the API, for the task dock (DIST-040): fired as
 * "task" events with {id, method, path, label, state: running|ok|failed,
 * status, code, message, at, end}. Sign-in and sign-out are not tasks.
 * `label` is opts.label of the call (a localized sentence naming the object,
 * e.g. "Restart Media server"); without it the dock words the path itself.
 */
export const activity = new EventTarget();
let taskSeq = 0;
const isTask = (method, path) => method !== 'GET' && method !== 'HEAD' && path !== '/api/v1/session';
const emit = (detail) => activity.dispatchEvent(new CustomEvent('task', { detail }));

/** Reads stay short; changes may take a while on the server (pool creation, updates). */
export const TIMEOUT_READ = 15000;
export const TIMEOUT_WRITE = 120000;

/**
 * Calls the API. `body` is sent as JSON. Returns the parsed body (or null).
 * opts: {label, timeout (ms), quiet401, signal, task}. `task: false` keeps a
 * change out of the task log (previews such as the storage plan, and the first
 * step of a two-step confirmation, which always answers 409).
 */
export async function api(method, path, body, opts = {}) {
  if (opts.task === false || !isTask(method, path)) return call(method, path, body, opts);
  const task = { id: `api-${++taskSeq}`, method, path, label: opts.label || '', state: 'running', at: Date.now() };
  emit({ ...task });
  try {
    const r = await call(method, path, body, opts);
    emit({ ...task, state: 'ok', status: 200, end: Date.now() });
    return r;
  } catch (e) {
    emit({ ...task, state: 'failed', status: e.status || 0, code: e.code || '', message: e.message || '', error: e, end: Date.now() });
    throw e;
  }
}

async function call(method, path, body, { quiet401 = false, timeout, signal } = {}) {
  const headers = { Accept: 'application/json' };
  const ctl = new AbortController();
  const ms = timeout || (method === 'GET' || method === 'HEAD' ? TIMEOUT_READ : TIMEOUT_WRITE);
  let timedOut = false;
  const timer = setTimeout(() => { timedOut = true; ctl.abort(); }, ms);
  if (signal) signal.addEventListener('abort', () => ctl.abort(), { once: true });
  const opts = { method, headers, credentials: 'same-origin', cache: 'no-store', signal: ctl.signal };
  if (method !== 'GET' && method !== 'HEAD') headers['X-CSRF-Token'] = csrf;
  if (body !== undefined) {
    headers['Content-Type'] = 'application/json';
    opts.body = JSON.stringify(body);
  }
  let res, text;
  try {
    res = await fetch(path, opts);
    text = await res.text();
  } catch (e) {
    if (timedOut) throw new ApiError(0, 'timeout', 'timeout');
    if (signal && signal.aborted) throw new ApiError(0, 'aborted', 'aborted');
    throw new ApiError(0, 'network', String(e && e.message || e));
  } finally {
    clearTimeout(timer);
  }
  let data = null;
  if (text) {
    try { data = JSON.parse(text); } catch { data = { raw: text }; }
  }
  if (!res.ok) {
    const code = (data && data.error) || `http_${res.status}`;
    const err = new ApiError(res.status, code, data && data.message, data || {}, Number(res.headers.get('Retry-After')) || 0);
    if (res.status === 401 && path !== '/api/v1/session' && !quiet401) for (const fn of listeners) fn();
    throw err;
  }
  return data;
}

export const get = (p, o) => api('GET', p, undefined, o);
export const post = (p, b, o) => api('POST', p, b, o);
export const put = (p, b, o) => api('PUT', p, b, o);
export const del = (p, b, o) => api('DELETE', p, b, o);

/** Sends raw bytes, a part of a file (DIST-049): send(path, blob, { onProgress(bytes), signal }). Errors are those of api(). */
export function send(path, blob, { onProgress, signal } = {}) {
  return new Promise((resolve, reject) => {
    const x = new XMLHttpRequest();
    x.open('PUT', path);
    x.setRequestHeader('X-CSRF-Token', csrf);
    x.setRequestHeader('Content-Type', 'application/octet-stream');
    x.upload.onprogress = (ev) => { if (onProgress) onProgress(ev.loaded); };
    x.onerror = () => reject(new ApiError(0, 'network', 'network'));
    x.onabort = () => reject(new ApiError(0, 'aborted', 'aborted'));
    x.onload = () => {
      let data = {};
      try { data = JSON.parse(x.responseText); } catch { /* an answer without a body */ }
      if (x.status >= 200 && x.status < 300) { resolve(data); return; }
      if (x.status === 401) for (const fn of listeners) fn();
      reject(new ApiError(x.status, data.error || `http_${x.status}`, data.message, data));
    };
    if (signal) signal.addEventListener('abort', () => x.abort(), { once: true });
    x.send(blob);
  });
}

/** The unauthenticated /api/v1/info (hostname and install language once the server sends them). */
export async function info() {
  try { return await call('GET', '/api/v1/info', undefined, { quiet401: true, timeout: 5000 }); } catch { return {}; }
}

/** Logs in; returns the session ({user, role, csrf_token}). Who is no administrator gets role "user": only their own files. */
export async function login(username, password) {
  const s = await post('/api/v1/session', { username, password, files: true });
  setCsrf(s.csrf_token);
  return s;
}

/** The current session or null. */
export async function session() {
  try {
    const s = await get('/api/v1/session', { quiet401: true });
    setCsrf(s.csrf_token);
    return s;
  } catch (e) {
    if (e.status === 401) return null;
    throw e;
  }
}

export async function logout() {
  try { await del('/api/v1/session'); } catch { /* the session may be gone already */ }
  setCsrf('');
}

let features = null;
/**
 * Optional parts of the API, detected from /api/v1/openapi.yaml:
 * {users, sharing, ssh, backups, apps, files, media, libraryMove, tasks, firstSteps}.
 * desktop: the server inside Kinolune OS Desktop (DIST-062), without apps in containers.
 */
export async function detectFeatures(edition) {
  if (features) return features;
  let doc = '';
  try {
    const res = await fetch('/api/v1/openapi.yaml', { cache: 'no-store' });
    if (res.ok) doc = await res.text();
  } catch { /* offline: no optional pages */ }
  const has = (p) => doc.includes(`\n  ${p}:\n`);
  features = { users: has('/api/v1/users'), sharing: has('/api/v1/sharing'), ssh: has('/api/v1/ssh'), backups: has('/api/v1/backups'),
    desktop: edition === 'desktop', apps: edition !== 'desktop' && has('/api/v1/apps'), files: has('/api/v1/files'), media: doc.includes('\n  /api/v1/media'), libraryMove: has('/api/v1/library-move'),
    tasks: has('/api/v1/tasks'), firstSteps: has('/api/v1/first-steps') };
  return features;
}

/** Resolves when the admin service answers again (after a reboot), or after `timeoutMs`. */
export async function waitForService({ timeoutMs = 15 * 60 * 1000, onTick } = {}) {
  const start = Date.now();
  let wentDown = false;
  while (Date.now() - start < timeoutMs) {
    await new Promise((r) => setTimeout(r, 3000));
    let up = false;
    // A request to a machine that is going down can hang for minutes: give up after 5 s.
    const ctl = new AbortController();
    const timer = setTimeout(() => ctl.abort(), 5000);
    try {
      const res = await fetch('/healthz', { cache: 'no-store', signal: ctl.signal });
      up = res.ok;
    } catch { up = false; } finally { clearTimeout(timer); }
    if (!up) wentDown = true;
    if (onTick) onTick({ up, wentDown, elapsed: Date.now() - start });
    if (up && wentDown) return true;
    // A fast reboot may slip between two polls: sessions live in memory, so a lost
    // session after the first minute also means the machine has restarted.
    if (up && Date.now() - start > 60 * 1000 && (await session().catch(() => 'error')) === null) return true;
  }
  return false;
}
