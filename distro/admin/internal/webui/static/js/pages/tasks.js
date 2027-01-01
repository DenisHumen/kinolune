// SPDX-License-Identifier: MPL-2.0
// Tasks (DIST-066): one row of the history in words, the table of the page and of the panel below, and the stop.

import { register } from '../actions.js';
import { ApiError, post } from '../api.js';
import { define, find, hrefOf, nameOf, parse, refs, signOf } from '../objects.js';
import { poolTitle, store } from '../store.js';
import { bar, button, confirmDialog, currentLang, dateTime, dialog, duration, failed, ghosts, h, has, icon, kv, listPage, nameCell, percent, say, shareTitle, svcTitle, t, table, taskLabel, tasks, time, toast } from '../ui.js';

/* ---- what a task is about ---- */
const ABOUT = [
  [/^(user_|ssh_key)/, 'person'], [/^(pool_|snapshot_|restore_f)/, 'pool', 'archive'], [/^archive_/, 'archive'], [/^folder_/, 'share'], [/^app_/, 'container'],
  [/^(backup|restore$)/, 'backup'], [/^disk_/, 'disk'], [/^service_/, 'service'], [/^(net_|wi|firewall)/, 'network'], [/^library_/, 'library'],
];
const SIGN = { share: 'folder', archive: 'pool', service: 'system' };
const kindsOf = (x) => ABOUT.find(([re]) => re.test(x.kind || ''))?.slice(1) || [];
const isDisk = (d, x) => [d.check?.id, d.erase?.id].includes(x.id) || (d.blocks || []).some((b) => b.device === x.object || b.device === `/dev/${x.object}`);
/** The object as the pages know it, or null: it may be gone, or never had a page. */
function refOf(x) {
  if (!x.object) return null;
  for (const k of kindsOf(x).filter((y) => !['network', 'library'].includes(y))) {
    const r = refs(k).find((y) => parse(y)[1] === x.object || nameOf(y) === x.object || (k === 'disk' && isDisk(find(y), x)));
    if (r) return r;
  }
  return null;
}
function aboutWord(x) {
  if (!x.object) return '';
  const r = refOf(x);
  if (r) return nameOf(r);
  if (x.kind === 'power') return { reboot: t('power.reboot_ok'), poweroff: t('power.poweroff_ok') }[x.object] || '';
  if (x.kind === 'firewall') return has(`fw.${x.object}`) ? t(`fw.${x.object}`) : x.object;
  return { share: shareTitle, service: svcTitle, pool: poolTitle }[kindsOf(x)[0]]?.(x.object) ?? x.object;
}
/** "Backup: Family" */
export const taskName = (x) => [taskLabel(x), x.label ? '' : aboutWord(x)].filter(Boolean).join(': ');
const signOfTask = (x) => { const r = refOf(x); const k = kindsOf(x)[0]; return r ? signOf(r) : SIGN[k] || k || (/^(ui|files)/.test(x.id) ? 'folder' : 'system'); };
const whoOf = (x) => (x.user ? nameOf(`person/${x.user}`) : t('task.by_server'));
const share = (x) => (Number.isFinite(x.progress) ? percent(x.progress) : '');
/** How it goes or how it ended, in a few words. */
export const taskState = (x) => ({ running: share(x) || t('task.running'), ok: t('task.ok'), failed: t('task.failed'), stopped: t('task.stopped'), cut: t('task.cut') })[x.state] || x.state;
/** "14:05" today, "30 Dec, 14:05" before: the history is half a year long, so no year. */
function at(x) {
  const d = new Date(x.start);
  return d.toDateString() === new Date().toDateString() ? time(d) : new Intl.DateTimeFormat(currentLang(), { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' }).format(d);
}
/** In the corner: what it is about and how far. */
export const taskNote = (x) => [x.label ? '' : aboutWord(x), share(x) || (x.object ? '' : t('task.running'))].filter(Boolean).join(', ');

/* ---- what can be done with one ---- */
const took = (x) => { const sec = ((x.end || Date.now()) - x.start) / 1000; return sec < 60 ? t('task.took_less') : duration(sec); };
/** Why it failed, in the language of the person; '' when only the program has words for it. */
const reason = (x) => { const k = [`err.${x.code}`, `upd.err.${x.code}`].find((y) => x.code && !/^(system$|version-)/.test(x.code) && has(y)); return k ? t(k) : ''; };
const details = (x) => dialog({
  title: taskName(x), testid: 'task-details', wide: true,
  buttons: [refOf(x) ? { label: t('task.open', { name: aboutWord(x) }), onClick: () => { location.hash = hrefOf(refOf(x)); return true; } } : null, { label: t('common.close'), kind: 'primary' }].filter(Boolean),
  body: h('div.stack', x.state === 'cut' ? h('p', t('task.cut_text')) : null, x.error && !x.server ? h('p', x.error) : null, x.server && reason(x) ? h('p', reason(x)) : null,
    kv([[t('task.status'), taskState(x)], [t('task.col_user'), whoOf(x)], [t('task.col_start'), dateTime(x.start)], [t('task.col_end'), x.end ? dateTime(x.end) : '—'], [t('task.took'), took(x)],
      x.status ? [t('task.d_status'), String(x.status)] : null, x.code ? [t('task.d_code'), x.code, { mono: true }] : null]),
    x.error && x.server ? h('div', h('p.mut', t('task.said')), h('pre.code', x.error)) : null),
});
async function stop(x) {
  const ok = await confirmDialog({
    title: t('task.stop_q'), text: `${taskName(x)}. ${t('task.stop_text')}`, ok: t('task.stop'), testid: 'task-stop-ask',
    run: async () => {
      try { await post(`/api/v1/tasks/${encodeURIComponent(x.id)}/stop`, undefined, { task: false }); } catch (e) { throw e instanceof ApiError && e.code === 'conflict' ? new Error(t('task.stop_late')) : e; }
    },
  });
  if (!ok) return;
  toast(t('task.stopping'), 'ok');
  await store.refresh(['tasks']);
}
define('task', { list: () => tasks.list(), id: (x) => String(x.id), name: taskName, sign: (x) => (x ? signOfTask(x) : 'system'), href: () => '#/tasks' });
register('task', (ctx, x) => {
  const r = refOf(x);
  return [
    [x.can_stop && x.state === 'running' ? { id: 'stop', label: t('task.stop'), icon: 'stop', hint: t('task.stop_hint'), testid: 'task-stop', run: () => stop(x) } : null],
    [r ? { id: 'object', label: t('task.open', { name: nameOf(r) }), icon: 'info', href: hrefOf(r) } : null, { id: 'details', label: t('task.more'), icon: 'list', run: () => { details(x); } }],
  ];
});

/* ---- the table ---- */
const PART = 50;
/** The tasks, live: { el, stop }. `chips`: also only what runs or what went wrong. */
export function taskTable(testid = 'tasks', { chips = false } = {}) {
  const TESTS = { all: null, running: (x) => x.state === 'running', bad: (x) => ['failed', 'cut'].includes(x.state) };
  const WORDS = { all: t('home.f_all'), running: t('task.f_running'), bad: t('task.f_bad') };
  let only = 'all';
  let shown = PART;
  let drawn = '';
  const tbl = table({
    testid, label: t('task.title'), key: (x) => String(x.key || x.id), obj: (x) => `task/${x.id}`, empty: t('task.none_long'),
    actions: (x) => (x.can_stop && x.state === 'running' ? button({ label: t('task.stop'), small: true, testid: 'task-stop-now', onClick: () => stop(x) })
      : ['failed', 'cut'].includes(x.state) ? button({ label: t('task.more'), small: true, testid: 'task-more', onClick: () => { details(x); } }) : null),
    columns: [
      { key: 'when', label: t('task.when'), cls: 'when', primary: false, meta: false, render: (x) => h('span', at(x), h('span.only-phone', `, ${whoOf(x)}`)) },
      { key: 'what', label: t('task.what'), primary: true, render: (x) => { const about = x.label ? '' : aboutWord(x); return nameCell({ name: about || taskLabel(x), note: about ? taskLabel(x) : '', sign: signOfTask(x) }); } },
      { key: 'user', label: t('task.col_user'), opt: true, meta: false, render: whoOf },
      {
        key: 'state', label: t('task.status'), status: true,
        render: (x) => (x.state === 'running' ? h('span', say('busy', taskState(x)), Number.isFinite(x.progress) ? bar(x.progress) : null)
          : x.state === 'ok' ? h('span.say', icon('check'), h('span', taskState(x))) : h('span', say({ failed: 'bad', cut: 'warn' }[x.state] || 'off', taskState(x)), x.error && !x.server ? h('small', x.error) : null)),
      },
    ],
  });
  const row = chips ? h('div.chips', { role: 'group', 'aria-label': t('table.show') }) : null;
  const more = button({ label: t('task.show_more'), testid: 'tasks-older', onClick: () => { shown += PART; draw(); } });
  const wait = ghosts(3);
  tbl.classList.add('log');
  const el = h('div.tasks', row, wait, tbl, more);
  function draw() {
    const all = tasks.list();
    const loading = !all.length && store.get('tasks').status === 'loading';
    wait.hidden = !loading;
    tbl.hidden = loading;
    if (only !== 'all' && !all.some(TESTS[only])) only = 'all';
    if (row) {
      const list = Object.keys(TESTS).filter((k) => k === 'all' || all.some(TESTS[k]));
      const at = row.contains(document.activeElement);
      row.hidden = list.length < 2;
      row.replaceChildren(...list.map((k) => h('button.chip', { type: 'button', 'aria-pressed': String(k === only), onclick: () => { only = k; shown = PART; draw(); } }, WORDS[k], h('span', String(TESTS[k] ? all.filter(TESTS[k]).length : all.length)))));
      if (at) row.querySelector('[aria-pressed="true"]').focus();
    }
    const list = TESTS[only] ? all.filter(TESTS[only]) : all;
    more.hidden = list.length <= shown;
    const now = list.slice(0, shown);
    const sig = JSON.stringify(now.map((x) => [x.key, x.id, x.state, share(x), x.error, x.can_stop, taskName(x), at(x), whoOf(x)]));
    if (sig !== drawn) { drawn = sig; tbl.update(now); }
  }
  const stops = [tasks.subscribe(draw), store.subscribe(['users', 'storage', 'sharing', 'apps', 'backups', 'disks'], draw, { now: false })];
  draw();
  return { el, stop: () => stops.forEach((fn) => fn()) };
}

/** #/tasks: on a computer the panel below has the same rows. */
export function view(main, ctx) {
  const body = listPage(main, { ctx, title: t('task.title'), lead: t('task.lead'), testid: 'tasks-head' });
  const log = taskTable('tasks-page', { chips: true });
  ctx.onCleanup(log.stop);
  const note = h('div.live');
  body.append(note, log.el);
  ctx.watch(ctx.features.tasks ? ['tasks'] : [], () => {
    const s = store.get('tasks');
    const bad = s.status === 'error' && !s.data && !store.health.offline;
    note.replaceChildren(...[bad ? failed({ title: t('task.unread'), error: s.error, onRetry: () => store.refresh(['tasks']) }) : s.status === 'off' ? h('p.mut', t('task.local_only')) : null].filter(Boolean));
    log.el.hidden = bad && !tasks.list().length;
  });
}
