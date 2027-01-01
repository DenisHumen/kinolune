// SPDX-License-Identifier: MPL-2.0
// The task log of this browser: every change through the API, and the work the server does on its own.

import { ApiError, activity } from './api.js';
import { t } from './i18n.js';
import { onSignOut } from './store.js';
import { errText } from './words.js';

const TASK_KEY = 'tasks';
const TASK_LABELS = [
  [/\/system\/update\/check/, 'task.update_check'],
  [/\/system\/update\/download/, 'task.update_download'],
  [/\/system\/update\/apply/, 'task.update_apply'],
  [/\/system\/update\/rollback/, 'task.update_rollback'],
  [/\/system\/update/, 'task.update_settings'],
  [/\/storage\/pools\/[^/]+\/replace/, 'task.pool_replace'],
  [/\/storage\/pools/, 'task.pool_create'],
  [/\/disks\/[^/]+\/mount/, 'task.disk_mount'],
  [/\/disks\/[^/]+\/unmount/, 'task.disk_unmount'],
  [/\/network\/connections\/[^/]+\/up/, 'task.net_up'],
  [/\/network\/connections\/[^/]+\/down/, 'task.net_down'],
  [/\/network/, 'task.network'],
  [/\/firewall/, 'task.firewall'],
  [/\/services\/[^/]+\/restart/, 'task.service_restart'],
  [/\/users/, 'task.users'],
  [/\/sharing/, 'task.sharing'],
  [/\/ssh/, 'task.ssh'],
  [/\/power/, 'task.power'],
  [/\/notices/, 'task.notice_read'],
];
let taskList = [];
try { taskList = JSON.parse(sessionStorage.getItem(TASK_KEY) || '[]').filter((x) => x && x.id); } catch { taskList = []; }
// A reload ends whatever was running in this browser: those rows cannot finish any more.
for (const x of taskList) if (x.state === 'running' && !x.synthetic) Object.assign(x, { state: 'failed', code: 'interrupted', end: x.end || Date.now() });
const taskSubs = new Set();
const taskCtx = { node: '', user: '' };
let taskSeq = 0;

function saveTasks() {
  taskList.sort((a, b) => b.start - a.start);
  taskList.length = Math.min(taskList.length, 50);
  try { sessionStorage.setItem(TASK_KEY, JSON.stringify(taskList.filter((x) => !x.synthetic))); } catch { /* full or blocked */ }
  for (const fn of [...taskSubs]) { try { fn(taskList); } catch (e) { console.error(e); } }
}

/** Why a task failed, or ''. What a reload has cut off is worded when it is shown: the strings are not there yet when this module starts. */
export const taskError = (x) => (x.code === 'interrupted' ? t('task.interrupted') : x.error || '');

/** The localized description of a task (its own label, else worded from the API path). */
export function taskLabel(x) {
  if (x.label) return x.label;
  const hit = TASK_LABELS.find(([re]) => re.test(x.path || ''));
  return hit ? t(hit[1]) : `${x.method || ''} ${x.path || ''}`.trim();
}

/**
 * The task log of the dock (this browser's tasks; sessionStorage, last 50).
 * Every mutating API call is logged by itself (pass {label} to post/put/del
 * to word it). For work that is not one API call:
 *   const id = tasks.start({label}); tasks.update(id, {progress: .42});
 *   tasks.finish(id) / tasks.finish(id, {error: 'text'}).
 */
export const tasks = {
  /** Sets the Node and User columns for new tasks (the shell does it). The log of somebody else who signed in here before goes away. */
  setContext(c) {
    Object.assign(taskCtx, c);
    taskList = taskList.filter((x) => !x.user || x.user === taskCtx.user);
    saveTasks();
  },
  start({ label, method = '', path = '', id } = {}) {
    const tid = id || `ui-${Date.now()}-${++taskSeq}`;
    taskList.unshift({ id: tid, label, method, path, state: 'running', start: Date.now(), node: taskCtx.node, user: taskCtx.user });
    saveTasks();
    return tid;
  },
  update(id, patch) {
    const x = taskList.find((y) => y.id === id);
    if (!x) return;
    Object.assign(x, patch);
    saveTasks();
  },
  finish(id, { error, status, code } = {}) {
    const x = taskList.find((y) => y.id === id);
    if (!x) return;
    Object.assign(x, { state: error ? 'failed' : 'ok', error: error || '', end: Date.now(), status, code, progress: undefined });
    saveTasks();
  },
  /**
   * A synthetic row kept in sync with server state (update agent, pool rebuild):
   * upsert(id, {label, progress}) while running, upsert(id, null) when it is over
   * (upsert(id, null, {error}) when the server says it failed).
   */
  upsert(id, fields, { error } = {}) {
    const x = taskList.find((y) => y.id === id);
    if (fields) {
      if (x) Object.assign(x, fields, { state: 'running' });
      else taskList.unshift({ id, synthetic: true, state: 'running', start: Date.now(), node: taskCtx.node, user: '', ...fields });
    } else if (x && x.state === 'running') Object.assign(x, { state: error ? 'failed' : 'ok', error: error || '', end: Date.now(), progress: undefined });
    else return;
    saveTasks();
  },
  list() { return taskList; },
  running() { return taskList.filter((x) => x.state === 'running').length; },
  subscribe(fn) { taskSubs.add(fn); return () => taskSubs.delete(fn); },
};

onSignOut(() => { taskList = taskList.filter((x) => !x.synthetic); });

activity.addEventListener('task', (ev) => {
  const d = ev.detail;
  const x = taskList.find((y) => y.id === d.id);
  if (!x) {
    taskList.unshift({ id: d.id, label: d.label, method: d.method, path: d.path, state: d.state, start: d.at, node: taskCtx.node, user: taskCtx.user });
  } else {
    Object.assign(x, { state: d.state, end: d.end, status: d.status, code: d.code, error: d.state === 'failed' ? errText(d.error || new ApiError(d.status, d.code, d.message)) : '' });
  }
  saveTasks();
});
