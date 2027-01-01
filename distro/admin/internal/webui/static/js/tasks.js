// SPDX-License-Identifier: MPL-2.0
// Tasks: the history of the server (DIST-066) and what only this browser knows: an upload, a change that
// has just been asked for, the part of an update that is done. tasks.list() is both, each task once.

import { ApiError, activity } from './api.js';
import { has, t } from './i18n.js';
import { store } from './store.js';
import { errText } from './words.js';

let mine = []; // rows of this browser, until it is reloaded
const subs = new Set();
let me = '';
let seq = 0;
let merged = null;

const tell = () => { merged = null; for (const fn of [...subs]) { try { fn(); } catch (e) { console.error(e); } } };
const add = (x) => { mine.unshift({ state: 'running', start: Date.now(), user: me, ...x }); mine.length = Math.min(mine.length, 50); tell(); };
const at = (id) => mine.find((x) => x.id === id);

/** What the server calls the work of a row of this browser: [kinds, name of the object]. */
const SAME = [
  [/^sys-update$/, ['update_check', 'update_download', 'update_apply', 'update_rollback', 'update_settings']],
  [/^sys-rebuild-(.+)$/, ['pool_replace']], [/^sys-change-(.+)$/, ['pool_change', 'pool_change_cancel']],
  [/^sys-archive-(.+)$/, ['archive_restore', 'archive_add', 'pool_replace']], [/^library-move$/, ['library_move']],
];
const SLACK = 2500; // the server keeps whole seconds

/** Is the row x of this browser the task s of the server? */
function same(x, s) {
  if (x.request) return s.user === x.user && Math.abs(s.start - x.start) < SLACK && !(x.state === 'failed' && s.state === 'ok');
  const hit = SAME.map(([re, kinds]) => [re.exec(x.id), kinds]).find(([m]) => m);
  if (!hit || !hit[1].includes(s.kind) || (hit[0][1] && ![hit[0][1], x.name].includes(s.object))) return false;
  if (x.state === 'running' && s.state !== 'running') return false;
  return s.start < (x.end || Infinity) + SLACK && (s.end || Infinity) > x.start - SLACK;
}

/** The server's tasks with what this browser knows better: how far, and an error in the language of the person. */
function merge() {
  const src = store.get('tasks');
  const heard = src.status === 'off' ? null : src.data;
  const shift = heard ? src.at - Date.parse(heard.now) : 0; // the clock of this computer may be off
  const ms = (v) => (v ? Date.parse(v) + shift : undefined);
  const theirs = (heard?.tasks || []).map((x) => ({ ...x, server: true, start: ms(x.start), end: ms(x.end) }));
  const taken = new Set();
  const own = mine.filter((x) => {
    const s = theirs.find((y) => !(x.request && taken.has(y)) && same(x, y));
    if (s) {
      taken.add(s);
      s.key = x.id; // one row all the time, so the focus stays and its end is told
      if (s.progress === undefined && s.state === 'running') s.progress = x.progress;
      if (s.state === 'failed' && x.error) Object.assign(s, { error: x.error, code: x.code, status: x.status, method: x.method, path: x.path });
      return false;
    }
    // A change that is done is the server's to tell about: it did, or it is no task (a notice that was read).
    return !(x.request && x.state === 'ok' && heard && src.at > x.end);
  });
  return [...own, ...theirs].sort((a, b) => (b.state === 'running') - (a.state === 'running') || b.start - a.start);
}

/** What is done, in words: of this browser, else by the kind of the server. */
export const taskLabel = (x) => x.label || (has(`task.k.${x.kind}`) ? t(`task.k.${x.kind}`) : x.kind || `${x.method || ''} ${x.path || ''}`.trim());

/**
 * tasks.list(): what runs first, then the newest.
 * { id, server?, kind | label, object?, disk?, user?, state: running|ok|failed|stopped|cut, start, end (ms), progress?, error?, can_stop? }
 * Every change through the API is here by itself (pass {label} to post/put/del to word it). For other work of this browser:
 *   const id = tasks.start({ label }); tasks.update(id, { progress: .42 }); tasks.finish(id) or tasks.finish(id, { error: 'text' })
 */
export const tasks = {
  /** Who is signed in: rows of somebody before are not theirs. */
  setContext({ user }) { if (user !== me) { me = user; mine = []; tell(); } },
  start({ label, id } = {}) {
    const tid = id || `ui-${Date.now()}-${++seq}`;
    add({ id: tid, label });
    return tid;
  },
  update(id, patch) { if (at(id)) { Object.assign(at(id), patch); tell(); } },
  finish(id, { error, status, code } = {}) { tasks.update(id, { state: error ? 'failed' : 'ok', error: error || '', end: Date.now(), status, code, progress: undefined }); },
  /**
   * A row kept in step with what the server says of its work (the update agent, a rebuild):
   * upsert(id, { label, progress }) while it runs, upsert(id, null) when it is over, upsert(id, null, { error }) when it failed.
   */
  upsert(id, fields, { error } = {}) {
    const x = at(id);
    if (!fields) { if (x?.state === 'running') tasks.finish(id, { error }); return; }
    if (x?.state === 'running') tasks.update(id, fields);
    else { mine = mine.filter((y) => y !== x); add({ id, user: '', ...fields }); }
  },
  list() { merged ||= merge(); return merged; },
  running() { return tasks.list().filter((x) => x.state === 'running'); },
  subscribe(fn) {
    subs.add(fn);
    const off = store.subscribe(['tasks'], () => { merged = null; fn(); }, { now: false });
    return () => { subs.delete(fn); off(); };
  },
};

// A change is in the history when it has ended; the work it began, a moment later.
let later = 0;
const look = () => { if (store.get('tasks').status !== 'off') store.refresh(['tasks']); };
activity.addEventListener('task', ({ detail: d }) => {
  const x = at(d.id);
  if (!x) { add({ id: d.id, request: true, label: d.label, method: d.method, path: d.path, start: d.at }); return; }
  // Refused at once: nothing was begun, and the page has said why.
  if (d.state === 'failed' && d.status >= 400 && d.status < 500 && store.get('tasks').status !== 'off') { mine = mine.filter((y) => y !== x); tell(); look(); return; }
  Object.assign(x, { state: d.state, end: d.end, status: d.status, code: d.code, error: d.state === 'failed' ? errText(d.error || new ApiError(d.status, d.code, d.message)) : '' });
  tell();
  look();
  clearTimeout(later);
  later = setTimeout(look, 2500);
});
