// SPDX-License-Identifier: MPL-2.0
// Tasks: the corner under the tree, the panel it opens, the table on the page "Tasks" of a phone,
// and the work the server does on its own (updates, rebuilds) as tasks of the same list.

import { button, say } from './controls.js';
import { dialog } from './dialog.js';
import { h, isPhone } from './dom.js';
import { osFullName, percent, t, time, tn, when } from './i18n.js';
import { icon, mark } from './icons.js';
import { bar, ring } from './kit.js';
import { kv } from './pieces.js';
import { store } from './store.js';
import { table } from './table.js';
import { taskError, taskLabel, tasks } from './tasks.js';
import { updErrText } from './words.js';

const running = () => tasks.list().filter((x) => x.state === 'running');
const share = (x) => (Number.isFinite(x.progress) ? percent(x.progress) : '');

function details(x) {
  dialog({
    title: taskLabel(x), testid: 'task-details', wide: true, buttons: [{ label: t('common.close') }],
    body: h('div.stack', taskError(x) ? h('p', taskError(x)) : null, kv([
      [t('task.col_start'), time(x.start, { seconds: true })], [t('task.col_end'), x.end ? time(x.end, { seconds: true }) : '—'],
      [t('task.d_method'), x.method], [t('task.d_path'), x.path, { mono: true }], [t('task.d_status'), x.status ? String(x.status) : ''], [t('task.d_code'), x.code, { mono: true }],
    ])),
  });
}

/** The table of tasks, live: { el, stop }. */
export function taskTable(testid = 'tasks') {
  const el = table({
    testid, label: t('task.title'), key: (x) => String(x.id), empty: t('task.none_long'),
    columns: [
      { key: 'what', label: t('task.what'), render: taskLabel },
      { key: 'when', label: t('task.when'), render: (x) => when(x.start) },
      { key: 'user', label: t('task.col_user'), opt: true, render: (x) => x.user },
      {
        key: 'state', label: t('task.status'), status: true,
        render: (x) => (x.state === 'running' ? h('span', say('busy', share(x) || t('task.running')), Number.isFinite(x.progress) ? bar(x.progress) : null)
          : x.state === 'ok' ? h('span.say', icon('check'), h('span', t('task.ok'))) : h('span', say('bad', t('task.failed')), taskError(x) ? h('small', taskError(x)) : null)),
      },
    ],
    actions: (x) => button({ label: t('task.more'), small: true, testid: 'task-more', onClick: () => details(x) }),
  });
  el.classList.add('log');
  const draw = () => el.update(tasks.list());
  draw();
  return { el, stop: tasks.subscribe(draw) };
}

/** The corner and the panel: createDock() → { corner, panel, mini, show(open), cleanup }. mini is the ring of the phone bar. */
export function createDock() {
  const corner = h('button.job', { type: 'button', 'aria-controls': 'dock', 'aria-expanded': 'false', 'data-testid': 'dock-toggle', onclick: () => show(panel.hidden) });
  const mini = h('span.jobring');
  const count = h('span.mut');
  const pinned = () => localStorage.getItem('dock.pin') === '1';
  const pin = button({ label: t('task.pin'), icon: 'pin', iconOnly: true, onClick: () => { localStorage.setItem('dock.pin', pinned() ? '0' : '1'); drawPin(); } });
  const drawPin = () => { pin.setAttribute('aria-pressed', String(pinned())); pin.classList.toggle('on', pinned()); };
  const log = taskTable();
  const grip = h('div.grip', { role: 'separator', 'aria-orientation': 'horizontal', 'aria-label': t('task.resize'), tabIndex: 0 });
  const live = h('p.vh', { role: 'status' });
  const panel = h('section.dock#dock', { 'aria-label': t('task.title'), hidden: true }, grip,
    h('header', h('h2', t('task.title')), count, pin, button({ label: t('common.close'), icon: 'close', iconOnly: true, onClick: () => show(false) })),
    log.el);

  const size = (px) => { const v = Math.round(Math.max(140, Math.min(innerHeight * 0.6, px))); localStorage.setItem('dock.h', String(v)); document.documentElement.style.setProperty('--dock', `${v}px`); };
  if (Number(localStorage.getItem('dock.h'))) size(Number(localStorage.getItem('dock.h')));
  grip.addEventListener('pointerdown', (ev) => { ev.preventDefault(); grip.setPointerCapture(ev.pointerId); });
  grip.addEventListener('pointermove', (ev) => { if (grip.hasPointerCapture(ev.pointerId)) size(innerHeight - ev.clientY); });
  grip.addEventListener('keydown', (ev) => { const d = { ArrowUp: 24, ArrowDown: -24 }[ev.key]; if (d) { ev.preventDefault(); size(panel.offsetHeight + d); } });

  function show(open) {
    if (open && isPhone()) { location.hash = '#/tasks'; return; }
    const back = panel.contains(document.activeElement);
    panel.hidden = !open;
    document.body.classList.toggle('docked', open);
    corner.setAttribute('aria-expanded', String(open));
    if (!open && back) corner.focus();
  }
  panel.addEventListener('keydown', (ev) => { if (ev.key === 'Escape') { ev.preventDefault(); show(false); } });
  const outside = (ev) => { if (!panel.hidden && !pinned() && ev.target instanceof Element && !ev.target.closest('.dock, .job, .menu, .win, .toast')) show(false); };
  document.addEventListener('click', outside);

  let was = new Map();
  const draw = () => {
    const all = tasks.list();
    const now = running();
    const last = now[0] || all[0];
    corner.replaceChildren(...(now.length
      ? [Number.isFinite(last.progress) ? ring(last.progress) : mark('busy', 'lg'), h('span', { 'data-testid': 'tasks-running' }, h('b', taskLabel(last)), h('small', [share(last) || t('task.running'), now.length > 1 ? t('task.and_more', { n: now.length - 1 }) : ''].filter(Boolean).join(', ')))]
      : [last?.state === 'failed' ? mark('bad', 'lg') : icon('check'), h('span', h('b', last?.state === 'failed' ? t('task.last_failed') : t('task.title')), h('small', last ? `${taskLabel(last)}, ${when(last.start)}` : t('task.idle')))]), icon('chevron-up'));
    mini.replaceChildren(now.length ? ring(now[0].progress || 0.1, 's') : icon('clock'));
    count.textContent = now.length ? tn('task.running_n', now.length) : t('task.idle');
    for (const x of all) if (was.get(x.id) === 'running' && x.state !== 'running') live.textContent = `${taskLabel(x)}: ${x.state === 'ok' ? t('task.ok') : t('task.failed')}`;
    was = new Map(all.map((x) => [x.id, x.state]));
  };
  const stop = tasks.subscribe(draw);
  draw();
  drawPin();
  return { corner, panel, mini, live, show, cleanup: () => { stop(); log.stop(); document.removeEventListener('click', outside); document.body.classList.remove('docked'); } };
}

/** The update agent's operation seen last (kind, start in ms): its end is judged by last_error. */
let lastOp = null;
/** Work the server runs on its own, as tasks: call it when `update` or `storage` changes. */
export function syncServerWork() {
  const upd = store.data('update');
  const op = upd?.operation;
  if (op) {
    const p = Number(op.progress);
    lastOp = { kind: op.kind, at: Date.parse(op.started_at) || Date.now() };
    tasks.upsert('sys-update', { label: t(`task.op.${op.kind}`, { v: osFullName(upd.available?.version) }), progress: Number.isFinite(p) ? (p > 1 ? p / 100 : p) : undefined });
  } else if (upd) {
    // The agent keeps its last failure: it is of this run when the kind is the same and it is not older than the start.
    const e = upd.last_error || upd.update?.last_error;
    const failed = lastOp && e && e.op === lastOp.kind && !(Date.parse(e.at) < lastOp.at - 1000);
    tasks.upsert('sys-update', null, failed ? { error: updErrText(e) || t('task.failed') } : {});
    lastOp = null;
  }
  const st = store.data('storage');
  if (!st) return;
  const part = (v) => (v >= 0 ? v : undefined);
  for (const p of st.pools || []) {
    const name = p.title || p.name;
    const r = p.health?.rebuild;
    const c = p.health?.change;
    tasks.upsert(`sys-rebuild-${p.name}`, r >= 0 ? { label: t('task.rebuild', { name }), progress: r } : null);
    tasks.upsert(`sys-change-${p.name}`, c && !c.error ? { label: t('poolact.task_change', { name }), progress: part(c.progress) } : null, { error: c?.error ? t(c.error === 'no_room' ? 'poolact.stopped_no_room' : 'poolact.stopped') : '' });
  }
  for (const a of st.archives || []) tasks.upsert(`sys-archive-${a.name}`, a.job && a.last?.restore ? { label: t('task.rebuild', { name: a.title || a.name }), progress: part(a.progress) } : null);
  // Work on a storage that was deleted or disconnected meanwhile is over.
  const known = new Set([...(st.pools || []).flatMap((p) => [`sys-rebuild-${p.name}`, `sys-change-${p.name}`]), ...(st.archives || []).map((a) => `sys-archive-${a.name}`)]);
  for (const x of tasks.list()) if (x.state === 'running' && /^sys-(rebuild|change|archive)-/.test(x.id) && !known.has(x.id)) tasks.upsert(x.id, null);
}
