// SPDX-License-Identifier: MPL-2.0
// The server's API with the session of this tab. The access token lives in memory, the
// single-use refresh token in sessionStorage: a reload keeps the session, closing the tab
// ends it. Tokens travel only in headers and bodies, never in an address or a cookie, so
// another site cannot make a request with them.

const KEY = 'kinolune.session';
let access = null;
let refreshing = null;

export class ApiError extends Error {
  constructor(status, message, retryAfter) {
    super(message);
    this.status = status;
    this.retryAfter = retryAfter;
  }
}

async function request(method, path, body, token) {
  const headers = {};
  if (body !== undefined) headers['Content-Type'] = 'application/json';
  if (token) headers.Authorization = `Bearer ${token}`;
  let response;
  try {
    response = await fetch(path, { method, headers, cache: 'no-store', body: body === undefined ? undefined : JSON.stringify(body) });
  } catch {
    throw new ApiError(0, 'network');
  }
  const text = await response.text();
  let data = null;
  try { data = text ? JSON.parse(text) : null; } catch { /* not ours */ }
  if (!response.ok) {
    throw new ApiError(response.status, data?.error ?? `HTTP ${response.status}`, Number(response.headers.get('Retry-After')) || 0);
  }
  return data;
}

function adopt(tokens) {
  access = tokens.access_token;
  sessionStorage.setItem(KEY, tokens.refresh_token);
}

export const signedIn = () => sessionStorage.getItem(KEY) !== null;

export function forget() {
  access = null;
  sessionStorage.removeItem(KEY);
}

async function renew() {
  refreshing ??= (async () => {
    const token = sessionStorage.getItem(KEY);
    if (!token) throw new ApiError(401, 'sign-in required');
    try {
      adopt(await request('POST', '/api/v1/auth/refresh', { refresh_token: token }));
    } catch (e) {
      if (e.status === 401) forget();
      throw e;
    } finally {
      refreshing = null;
    }
  })();
  return refreshing;
}

async function call(method, path, body) {
  if (!access) await renew();
  try {
    return await request(method, path, body, access);
  } catch (e) {
    if (e.status !== 401) throw e;
    await renew();
    return request(method, path, body, access);
  }
}

export const info = () => request('GET', '/api/v1/web/info');
export async function setup(name, password, code) {
  const body = { name, password };
  if (code) body.setup_code = code;
  adopt((await request('POST', '/api/v1/auth/setup', body)).tokens);
}
export async function signIn(name, password) {
  adopt(await request('POST', '/api/v1/auth/login', { name, password }));
}
export async function signOut() {
  const token = sessionStorage.getItem(KEY);
  forget();
  if (token) await request('POST', '/api/v1/auth/logout', { refresh_token: token }).catch(() => {});
}
export const me = () => call('GET', '/api/v1/auth/me');
export const roots = () => call('GET', '/api/v1/folders/roots');
export const folders = (path) => call('GET', `/api/v1/folders?path=${encodeURIComponent(path)}`);
export const libraries = () => call('GET', '/api/v1/libraries/status');
export const addLibrary = (name, path, content) => call('POST', '/api/v1/libraries', { name, path, content });
export const removeLibrary = (id) => call('DELETE', `/api/v1/libraries/${id}`);
export const rescan = () => call('POST', '/api/v1/libraries/scan');
export const trash = () => call('GET', '/api/v1/deletions');
const trashed = (library, id) => `/api/v1/deletions/${library}/${encodeURIComponent(id)}`;
export const restore = (library, id) => call('POST', `${trashed(library, id)}/restore`);
export const purge = (library, id) => call('DELETE', trashed(library, id));
export const installCount = () => call('GET', '/api/v1/system/install-count');
export const nightUpdate = () => call('GET', '/api/v1/system/night-update');
export const setNightUpdate = (enabled) => call('PUT', '/api/v1/system/night-update', { enabled });
export const setInstallCount = (on) => call('PUT', '/api/v1/system/install-count', { on });
export const network = () => call('GET', '/api/v1/system/network');
export const pairRequests = () => call('GET', '/api/v1/pair/requests');
export const allowPairing = (id) => call('POST', `/api/v1/pair/requests/${encodeURIComponent(id)}/allow`);
export const declinePairing = (id) => call('POST', `/api/v1/pair/requests/${encodeURIComponent(id)}/decline`);
export const users = () => call('GET', '/api/v1/users');
export const addUser = (name, password) => call('POST', '/api/v1/users', { name, password });
export const setPassword = (id, password) => call('PATCH', `/api/v1/users/${encodeURIComponent(id)}`, { password });
export const removeUser = (id) => call('DELETE', `/api/v1/users/${encodeURIComponent(id)}`);
export const twitch = () => call('GET', '/api/v1/twitch');
export const twitchLogin = () => call('POST', '/api/v1/twitch/login');
export const twitchSignOut = () => call('DELETE', '/api/v1/twitch');
export const twitchRules = () => call('GET', '/api/v1/twitch/rules');
export const setTwitchRule = (login) => call('PUT', `/api/v1/twitch/rules/${encodeURIComponent(login)}`, {});
export const removeTwitchRule = (id) => call('DELETE', `/api/v1/twitch/rules/${encodeURIComponent(id)}`);
