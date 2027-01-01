// SPDX-License-Identifier: MPL-2.0
// Containers: the list (#/apps) and one of them (#/apps/<id> and its tabs). Installing is in
// catalog.js, the form and the Compose file in compose.js, words and requests in apps-parts.js.

import { register } from '../actions.js';
import { del, get, post } from '../api.js';
import { appError } from '../notices.js';
import { levelOf } from '../objects.js';
import {
  appGlyph, appLevel, appWord, art, bar, blank, button, bytes, confirmDialog, copyButton, date, dialog, errText, facts, formDialog, h, icon, kv, linkButton,
  listPage, live, nameCell, obj, page, panel, percent, say, settingRow, t, table, time, tn, toast, withMark,
} from '../ui.js';
import { poolTitle, store } from '../store.js';
import {
  about, act, appOf, apps, ask, coresWord, cpuOf, doorOf, enc, entry, folderWords, front, limitSize, limitWord, logLines, memorySteps, pickFolder, picks, poolOptions, pools, portError,
  save, secondReading, share, title, urlOf, what, withPassword, words,
} from './apps-parts.js';
import { fewCrates, openInstaller } from './catalog.js';
import { appEditor } from './compose.js';

const pageOf = (a, tab = '') => `#/apps/${enc(a.id)}${tab ? `/${tab}` : ''}`;
const isOn = (a) => Boolean(a.status) && !['stopped', 'away'].includes(a.status.state);
const runs = (a) => a.status?.state === 'running' && !a.phase;
const busyNow = (a) => (a.phase ? t('app.busy') : undefined);
const firstFolder = (a) => a.services?.flatMap((s) => s.mounts || []).find((m) => m.folder);
const foldersOf = (a) => (a.services || []).flatMap((s) => (s.mounts || []).filter((m) => m.folder).map((m) => ({ ...m, service: s.name })));
const gpuOf = (a) => (a.services || []).some((s) => s.gpu);

/* ---- what can be done ---- */

const start = (a) => act(a, 'start', t('app.task_start', { name: title(a) }));
const stop = (a) => act(a, 'stop', t('app.task_stop', { name: title(a) }));
/** The first installation came to nothing: there is no data and nothing to start, it is installed anew as it was set. */
const never = (a) => !a.has_data && !a.phase;
const installAgain = (a) => save(a, () => {}, t('app.task_install', { name: title(a) }));
const restart = async (a) => { await stop(a); await start(a); };

async function update(a) {
  const name = title(a);
  await confirmDialog({
    title: t('app.update_q', { name }), testid: 'app-update', ok: t('app.update'),
    points: [['copy', t('app.update_p1')], ['clock', t('app.update_p2', { name })], ['history', t('app.update_p3')]],
    run: () => act(a, 'update', t('app.task_update', { name })),
  });
}

async function undo(a) {
  const name = title(a);
  await confirmDialog({
    title: t('app.undo_q', { name }), testid: 'app-undo', ok: t('app.undo_ok'), danger: true,
    points: [['history', t('app.undo_p1', { when: a.before_at ? date(a.before_at) : '' })], ['info', t('app.undo_p2')], ['clock', t('app.update_p2', { name })]],
    run: () => act(a, 'undo', t('app.task_undo', { name })),
  });
}

async function remove(a) {
  const name = title(a);
  const r = await formDialog({
    title: t('app.remove_q', { name }), intro: t('app.remove_text'), testid: 'app-remove', submit: { label: t('app.remove'), kind: 'danger' },
    fields: [
      { name: 'erase', label: t('app.erase'), type: 'checkbox', value: false, testid: 'app-erase' },
      { name: 'pw', label: t('users.your_password'), type: 'password', autocomplete: 'current-password', testid: 'admin-password', show: (v) => v.erase, validate: (v) => (v ? '' : t('users.password_required')) },
    ],
    onSubmit: async (v, f) => {
      try { await ask(() => del(`/api/v1/apps/${enc(a.id)}`, { erase_data: v.erase, admin_password: v.erase ? v.pw : undefined }, { label: t('app.task_remove', { name }) })); } catch (e) {
        if (e.code !== 'wrong_admin_password') throw e;
        f.setError('pw', errText(e));
        return false;
      }
      return true;
    },
  });
  if (r) toast(t('app.removing', { name }), 'ok');
}

async function changePort(a) {
  const name = title(a);
  const old = a.web.port;
  const r = await formDialog({
    title: t('app.port_title', { name }), testid: 'app-port', submit: { label: t('app.port_change') }, intro: t('app.port_text'),
    fields: [{ name: 'port', label: t('app.port'), value: String(old), hint: t('app.port_hint', { door: doorOf(old) }), attrs: { inputmode: 'numeric' }, testid: 'port', validate: (v) => (Number(v) === old ? '' : portError(v, a.id)) }],
    onSubmit: async (v) => {
      const port = Number(v.port);
      if (port === old) return { same: true };
      return save(a, (x) => { const p = front(x).ports.find((y) => y.host === old); p.host = port; x.web.port = port; });
    },
  });
  if (r && !r.same) toast(t('app.port_done', { name, door: doorOf(Number(r.port || 0) || appOf(a.id)?.web?.port) }), 'ok');
}

/** Opens one more folder: for the one the catalogue speaks of the place inside is known, else it is asked. */
async function addFolder(a) {
  const name = title(a);
  const used = foldersOf(a).map((m) => m.target);
  const known = Object.values(entry(a.catalog)?.folders || {}).map((f) => ({ ...f, mounts: (f.mounts || []).filter((m) => !used.includes(m.target)) })).find((f) => f.mounts.length);
  const pick = await pickFolder({ title: t('app.folder_title', { name }), write: Boolean(known?.write), submit: known ? t('app.folder_open') : t('common.continue') });
  if (!pick) return;
  const give = (list) => save(a, (x) => { for (const m of list) { const s = x.services.find((y) => y.name === m.service); s.mounts = [...(s.mounts || []), { folder: pick.path, target: m.target, write: pick.write }]; } });
  const dir = folderWords(pick.path).name;
  let done;
  if (known) done = await give(known.mounts);
  else {
    let guess = `/mnt/${dir.toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '') || 'files'}`;
    for (let n = 2; used.includes(guess); n += 1) guess = guess.replace(/(-\d+)?$/, `-${n}`);
    done = await formDialog({
      title: t('app.target_title', { dir }), intro: t('app.target_text'), submit: { label: t('app.folder_open') }, testid: 'app-target',
      fields: [{ name: 'target', label: t('app.target'), value: guess, hint: t('app.target_hint'), validate: (v) => (!/^\/[^:,\\]+$/.test(v) ? t('app.p.path', { v }) : used.includes(v) ? t('app.p.twice', { v }) : '') },
        ...(a.services.length > 1 ? [{ name: 'service', label: t('app.target_part'), type: 'select', value: front(a).name, options: a.services.map((s) => ({ value: s.name, label: s.name })) }] : [])],
      onSubmit: (v) => give([{ service: v.service || front(a).name, target: v.target }]),
    });
  }
  if (done) toast(t('app.folder_done', { name, dir }), 'ok');
}

const sameMount = (m) => (x) => x.folder === m.folder && x.target === m.target;
async function closeFolder(a, m) {
  const dir = folderWords(m.folder).name;
  await confirmDialog({
    title: t('app.folder_close_q', { name: title(a), dir }), ok: t('app.folder_close'), testid: 'app-folder-close', points: [['lock', t('app.folder_close_p1')], ['clock', t('app.again_p')]],
    run: () => save(a, (x) => { const s = x.services.find((y) => y.name === m.service); s.mounts = s.mounts.filter((y) => !sameMount(m)(y)); }),
  });
}
const writeFolder = (a, m) => save(a, (x) => { const y = x.services.find((s) => s.name === m.service).mounts.find(sameMount(m)); y.write = !y.write; });

async function move(a) {
  const name = title(a);
  const others = pools().filter((p) => p.name !== a.pool);
  const choice = picks(poolOptions(a.pool), others[0].name, t('app.move_title', { name }));
  await confirmDialog({
    title: t('app.move_title', { name }), extra: choice, points: [['clock', t('app.move_p1')], ['check', t('app.move_p2')], a.before ? ['history', t('app.move_p3')] : null], ok: t('app.move_ok'), testid: 'app-move',
    run: () => act(a, 'move', t('app.task_move', { name }), { pool: choice.value() }),
  });
}

async function secrets(a) {
  const r = await withPassword(t('app.secrets_why'), (pw) => post(`/api/v1/apps/${enc(a.id)}/secrets`, { admin_password: pw }, { label: t('app.task_secrets', { name: title(a) }) }));
  if (!r) return;
  const list = Object.entries(r.done?.secrets || {});
  await dialog({
    title: t('app.secrets_title', { name: title(a) }), testid: 'app-secrets', wide: true, buttons: [{ label: t('common.close') }],
    body: list.length ? kv(list.map(([k, v]) => [k, h('span.app-copy', h('code', v), copyButton(v, k)), { mono: true }])) : h('p.mut', t('app.secrets_none')),
  });
}

register('container', (ctx, a) => {
  const wait = busyNow(a);
  const on = isOn(a);
  const n = foldersOf(a).length;
  const main = front(a);
  if (a.phase) {
    return [[
      { id: 'log', label: t('app.log'), icon: 'list', href: pageOf(a, 'log') },
      a.step === 'fetch' ? { id: 'cancel', label: a.phase === 'installing' && !a.has_data ? t('app.cancel_install') : t('app.cancel'), hint: t('app.cancel_hint'), icon: 'close', run: () => act(a, 'cancel', t('app.task_change', { name: title(a) })) } : null,
    ]];
  }
  return [
    never(a) ? [{ id: 'again', label: t('app.install_again'), icon: 'download', run: () => installAgain(a) }] : [
      urlOf(a) ? { id: 'open-web', label: t('app.open_x', { name: title(a) }), hint: doorOf(a.web.port), icon: 'external-link', href: urlOf(a), external: true, why: on ? undefined : t('app.off_now') } : null,
      on ? { id: 'stop', label: t('app.stop'), many: t('app.stop'), hint: t('app.stop_hint'), icon: 'stop', why: wait, run: () => stop(a) }
        : { id: 'start', label: t('app.start'), many: t('app.start'), icon: 'play', why: a.status?.state === 'away' ? t('app.state.away') : wait, run: () => start(a) },
      on ? { id: 'restart', label: t('app.restart'), many: t('app.restart'), hint: t('app.restart_hint'), icon: 'refresh', why: wait, run: () => restart(a) } : null,
    ],
    [
      { id: 'folder', label: t('app.folder_more'), hint: n ? t('app.sees', { dir: folderWords(firstFolder(a).folder).name }) : t('app.sees_own'), icon: 'folder', run: () => addFolder(a) },
      a.web?.port && main?.ports?.length ? { id: 'port', label: t('app.port_change'), hint: t('app.port_n', { port: a.web.port }), icon: 'globe', run: () => changePort(a) } : null,
      { id: 'limits', label: t('app.limits_change'), hint: main?.memory ? t('app.memory_to', { v: limitSize(main.memory) }) : t('app.no_limits'), icon: 'cpu', href: pageOf(a, 'limits') },
    ],
    [
      a.newer ? { id: 'update', label: t('app.update'), hint: t('app.update_hint'), icon: 'download', run: () => update(a) } : null,
      a.before ? { id: 'undo', label: t('app.undo'), hint: t('app.undo_hint'), icon: 'history', run: () => undo(a) } : null,
      { id: 'log', label: t('app.log'), icon: 'list', href: pageOf(a, 'log') },
      { id: 'settings', label: t('app.settings_change'), hint: t('app.settings_hint'), icon: 'edit', href: pageOf(a, 'settings') },
      pools().length > 1 && !never(a) ? { id: 'move', label: t('app.move'), hint: t('app.move_hint', { pool: poolTitle(a.pool) }), icon: 'swap', run: () => move(a) } : null,
    ],
    [{ id: 'remove', label: t('app.remove'), hint: t('app.remove_hint'), icon: 'delete', danger: true, run: () => remove(a) }],
  ];
});

/* ---- #/apps ---- */

const doorLink = (a) => (runs(a) && urlOf(a)
  ? h('a.door', { href: urlOf(a), target: '_blank', rel: 'noopener noreferrer', 'aria-label': t('app.open_x', { name: title(a) }) }, h('span.ip', `${location.hostname}:`), String(a.web.port), icon('external-link'))
  : a.web?.port ? h('span.mut', String(a.web.port)) : '');
/** The one thing to do with it now, beside its "…". */
const urgent = (a) => {
  const b = (label, onClick, id) => button({ label, small: true, onClick, testid: `${id}-${a.id}` });
  if (a.phase) return null;
  if (never(a)) return b(t('app.install_again'), () => installAgain(a), 'again');
  if (!isOn(a) && a.status?.state !== 'away') return b(t('app.start'), () => start(a), 'start');
  return a.newer ? b(t('app.update'), () => update(a), 'update') : null;
};

function sum(list, ctx) {
  const mem = list.reduce((n, a) => n + (a.status?.memory || 0), 0);
  const total = ctx.store.data('system')?.memory_total;
  const ill = list.filter((a) => appLevel(a) === 'bad').map(title);
  return [
    tn('app.count', list.length, { host: ctx.host?.() || store.data('system')?.hostname || '' }),
    mem && total ? t('app.take', { v: bytes(mem), total: bytes(total) }) : '',
    ill.length ? t('app.ill', { names: ill.length > 3 ? `${ill.slice(0, 3).join(', ')}…` : ill.join(', ') }) : '',
  ].filter(Boolean).join(' ');
}

/** Data of apps that were removed, or that came with a disk: they can be installed on it again. */
const leftovers = (left) => panel({ title: t('app.left_title'), testid: 'apps-left' }, h('p.mut', t('app.left_text')), facts(left.map((l) => [
  obj('container', 'off', 'x24'), l.title || l.id, [t('app.left_on', { pool: poolTitle(l.pool) }), l.here ? t('app.left_from', { date: date(l.created) }) : t('app.left_other')].join(' '),
  button({ label: t('app.left_again'), small: true, testid: `again-${l.id}`, onClick: async () => { const a = await ask(() => post('/api/v1/apps', { pool: l.pool, left: l.id }, { label: t('app.task_install', { name: l.title || l.id }) })); location.hash = pageOf(a || l); } }),
])));

export function group(main, ctx) {
  const go = [button({ label: t('cat.install'), icon: 'add', kind: 'primary', onClick: openInstaller, testid: 'app-install' }), linkButton({ label: t('build.own'), href: '#/build', kind: 'quiet' })];
  const body = listPage(main, { ctx, title: t('tree.containers'), lead: '', action: go, testid: 'apps' });
  const hero = main.querySelector('.hero');
  const tbl = table({
    testid: 'apps-table', label: t('tree.containers'), obj: (a) => `container/${a.id}`, href: pageOf, select: true, actions: urgent,
    filters: [
      { id: 'all', label: t('app.f_all') }, { id: 'ok', label: t('app.f_ok'), test: (a) => appLevel(a) === 'ok' }, { id: 'bad', label: t('app.f_bad'), test: (a) => appLevel(a) === 'bad' },
      { id: 'off', label: t('app.f_off'), test: (a) => appLevel(a) === 'off' }, { id: 'new', label: t('app.f_new'), test: (a) => a.newer },
    ],
    columns: [
      { key: 'name', label: t('home.col_name'), sortable: true, value: title, render: (a) => nameCell({ name: title(a), note: what(a), sign: 'container', level: appLevel(a), href: pageOf(a) }) },
      { key: 'state', label: t('disk.state'), status: true, sortable: true, value: (a) => ['bad', 'busy', 'warn', 'ok', 'off'].indexOf(appLevel(a)), render: (a) => say(appLevel(a), appWord(a)) },
      { key: 'door', label: t('app.address'), sortable: true, value: (a) => a.web?.port || 0, render: doorLink },
      { key: 'cpu', label: t('app.cpu'), num: true, opt: true, sortable: true, value: (a) => cpuOf(a) || 0, render: (a) => (runs(a) ? share(cpuOf(a)) : ''), meta: false },
      { key: 'memory', label: t('node.memory'), num: true, sortable: true, value: (a) => a.status?.memory || 0, render: (a) => (a.status?.memory ? bytes(a.status.memory) : '') },
    ],
  });
  secondReading(ctx);
  const view = live(ctx, ['apps', 'catalog', 'system'], (d) => {
    const list = d.apps || [];
    const left = d.left?.length ? leftovers(d.left) : null;
    hero.hidden = !list.length;
    if (!list.length) {
      return [h('section.begin', { 'data-testid': 'apps-none' }, h('div.pic', art.container('home')), h('h1.t2', { tabIndex: -1 }, t('app.none')), h('p.mut', t('app.none_text')), fewCrates(6),
        h('div.go', linkButton({ label: t('cat.all'), href: '#/catalog', kind: 'primary' }), linkButton({ label: t('build.own'), href: '#/build' }))), left];
    }
    body.setLead(sum(list, ctx));
    tbl.update(list);
    return [tbl, left];
  }, { title: t('app.failed_list'), text: t('app.failed_list_text'), rows: 5, cls: 'wide' });
  body.append(view);
}

/* ---- #/apps/<id> ---- */

/** What it sees, the box, where it opens. What is shut has a lock. */
function plan(a) {
  const dirs = foldersOf(a);
  const level = appLevel(a);
  const line = (sign, name, note, shutIt) => h(`li${shutIt ? '.shut' : ''}`, sign, h('span', h('b', name), h('small', note)));
  return h('div.plan', { role: 'group', 'aria-label': t('app.plan') },
    h('ul', dirs.length ? line(obj('folder', 'ok', 'x24'), dirs.length > 1 ? tn('app.folders', dirs.length) : folderWords(dirs[0].folder).name, dirs.some((m) => m.write) ? t('app.changes') : t('app.looks'))
      : line(obj('folder', 'ok', 'x24'), t('app.own_data'), t('app.sees_it')), line(icon('lock'), t('app.the_rest'), t('app.shut'), true)),
    h('i'), withMark(art.container(appGlyph(a), level), level), h('i'),
    h('ul', a.web?.port ? line(icon('home'), t('app.port_n', { port: a.web.port }), runs(a) ? t('app.from_home') : t('app.shut_now')) : line(icon('home'), t('app.no_page'), t('app.works_quietly')),
      line(icon('lock'), t('app.other_ports'), t('app.shut'), true)));
}

const STAGES = {
  installing: (a) => (a.has_data ? [[t('app.st_check'), fetched(a)], [t('app.st_start'), a.web?.port ? t('app.st_start_note') : '']] : [[t('app.st_fetch'), fetched(a)], [t('app.st_folder'), t('app.st_folder_on', { pool: poolTitle(a.pool) })], [t('app.st_start'), a.web?.port ? t('app.st_start_note') : '']]),
  updating: (a) => [[t('app.st_fetch_new'), fetched(a)], [t('app.st_keep'), t('app.st_keep_note')], [t('app.st_start_new'), t('app.st_start_new_note')]],
  undoing: () => [[t('app.st_undo'), ''], [t('app.st_start'), '']],
  moving: (a) => [[t('app.st_move', { pool: poolTitle(a.move_to || a.pool) }), t('app.st_move_note')], [t('app.st_start'), '']],
  removing: () => [[t('app.st_stop'), ''], [t('app.st_remove'), '']],
};
const fetched = (a) => (a.of > 1 ? t('app.st_part', { n: Math.min(a.of, (a.done || 0) + 1), of: a.of }) : '');
/** Which of the stages is now, from the step of the job. */
const stageNow = (a) => ({
  installing: () => (a.step !== 'start' ? 0 : Math.min(1, STAGES.installing(a).length - 1)), updating: () => ({ start: 1, switch: 2 })[a.step] ?? 0,
})[a.phase]?.() ?? 0;

function working(a) {
  const now = stageNow(a);
  return panel({ title: t('app.going_on'), testid: 'app-stages' }, h('ol.stages', STAGES[a.phase]?.(a).map(([name, note], i) => h('li', { class: i === now ? 'now' : i < now ? 'done' : null, 'aria-current': i === now ? 'step' : null },
      h('b', name), i < now ? h('span.vh', `, ${t('app.st_done')}`) : null, note ? h('small', note) : null, i === now && a.step === 'fetch' && a.of > 1 ? bar((a.done || 0) / a.of) : null))));
}

/** A day is enough to sign in for the first time; then this is no news. */
const fresh = (a) => Date.now() - new Date(a.created) < 7 * 864e5;
function overview(a, ctx) {
  const main = front(a);
  const sys = ctx.store.data('system');
  const e = entry(a.catalog);
  const dirs = foldersOf(a);
  const small = (label, run, testid) => button({ label, small: true, onClick: run, testid });
  const link = (label, href) => linkButton({ label, href, small: true });
  const cpu = cpuOf(a);
  return [
    a.error && a.detail ? h('section.cause', { 'data-testid': 'app-cause' }, h('h2', t('app.why')), a.detail ? h('ol.lines', a.detail.split('\n').filter(Boolean).slice(-6).map((x) => h('li.plain', h('span.bad', x)))) : null, link(t('app.open_log'), pageOf(a, 'log'))) : null,
    a.left_out?.length ? h('section.cause', h('h2', t('app.left_out')), h('p', t('app.left_out_text', { dirs: a.left_out.map((p) => `«${folderWords(p).name}»`).join(', ') })), small(t('app.folder_more'), () => addFolder(a))) : null,
    runs(a) ? h('div.cols.load2',
      panel({ title: t('app.cpu') }, h('p.app-big', h('b', share(cpu)), ` ${t('graph.now')}`), bar(cpu || 0), h('p.mut', cpu === null ? t('app.cpu_wait') : main?.cpus ? t('app.cpu_to', { v: coresWord(main.cpus) }) : t('app.cpu_all'))),
      panel({ title: t('node.memory') }, h('p.app-big', h('b', bytes(a.status.memory, { zero: true })), ' ', main?.memory && a.services.length === 1 ? t('app.of', { v: limitSize(main.memory) }) : sys ? t('app.of', { v: bytes(sys.memory_total) }) : ''),
        bar(a.status.memory / ((a.services.length === 1 && main?.memory) || sys?.memory_total || Infinity)), h('p.mut', main?.memory ? (a.services.length > 1 ? t('app.memory_part', { name: main.name, v: limitSize(main.memory) }) : a.status.memory > main.memory * 0.9 ? t('app.memory_near') : t('app.memory_far')) : t('app.memory_none')))) : null,
    panel({ title: t('app.short') }, facts([
      urlOf(a) ? ['globe', t('app.address'), runs(a) ? t('app.door_home', { door: doorOf(a.web.port) }) : t('app.door_later', { door: doorOf(a.web.port) }), small(t('app.change'), () => changePort(a), 'change-port')] : null,
      (e?.first || e?.password_in_log) && fresh(a) ? ['key', t('app.first'), [words(e.first), e.password_in_log ? t('app.first_log') : ''].filter(Boolean).join(' '), e.password_in_log ? link(t('app.open_log'), pageOf(a, 'log')) : null] : null,
      ['folder', t('app.dirs'), dirs.length ? t('app.dirs_and', { dirs: [...new Set(dirs.map((m) => `«${folderWords(m.folder).name}»`))].slice(0, 3).join(', ') }) : t('app.dirs_own'), link(t('app.show'), pageOf(a, 'access'))],
      ['hard-drive', t('app.data_on'), poolTitle(a.pool), pools().length > 1 && !never(a) ? small(t('app.move_short'), () => move(a)) : null],
      never(a) ? null : ['download', t('app.version'), a.newer ? t('app.version_new') : t('app.version_last'), a.newer ? small(t('app.update'), () => update(a), 'update') : null],
      a.before ? ['history', t('app.version_before'), a.before_at ? t('app.version_from', { date: date(a.before_at) }) : '', small(t('common.undo'), () => undo(a), 'undo')] : null,
    ])),
  ];
}

function access(a) {
  const own = { key: 'own', own: true, folder: `/var/srv/pools/${a.pool}/apps/${a.id}` };
  const tbl = table({
    label: t('app.dirs_see'), testid: 'app-folders', key: (r) => r.key || `${r.service}:${r.target}`, rows: [own, ...foldersOf(a)],
    columns: [
      { key: 'name', label: t('app.dir'), render: (r) => { const w = r.own ? { name: t('app.own_data'), note: r.folder } : folderWords(r.folder); return nameCell({ name: w.name, note: w.note, sign: r.own ? 'container' : 'folder' }); } },
      { key: 'inside', label: t('app.target'), opt: true, mono: true, render: (r) => r.target || '' },
      { key: 'can', label: t('app.can'), status: true, render: (r) => (r.own || r.write ? t('app.can_write') : t('app.can_read')) },
    ],
    actions: (r) => (r.own || a.phase ? null : [
      { id: 'write', label: r.write ? t('app.only_look') : t('app.let_write'), icon: r.write ? 'visible' : 'edit', onSelect: () => writeFolder(a, r) },
      { id: 'close', label: t('app.folder_close'), icon: 'lock', onSelect: () => closeFolder(a, r) },
    ]),
  });
  const ports = a.services.flatMap((s) => (s.ports || []).filter((p) => p.host !== a.web?.port).map((p) => `${p.host}${p.proto === 'udp' ? ' UDP' : ''}`));
  return [
    panel({ title: t('app.dirs_see'), tools: button({ label: t('app.folder_more'), small: true, onClick: () => addFolder(a), testid: 'add-folder', held: Boolean(a.phase) }) }, tbl),
    panel({ title: t('app.who_opens') }, facts([
      ['home', t('app.all_home'), a.web?.port ? t('app.by_door', { door: doorOf(a.web.port) }) : t('app.no_page_text'), a.web?.port ? button({ label: t('app.change'), small: true, onClick: () => changePort(a) }) : null],
      ports.length ? ['link', t('app.more_ports'), ports.join(', ')] : null,
    ])),
    panel({ title: t('app.also_may') }, settingRow({
      title: t('app.gpu'), description: `${t('app.gpu_hint')}. ${t('app.again_p')}.`, checked: gpuOf(a), testid: 'app-gpu',
      onChange: async (on) => { if (!await save(a, (x) => { if (on) front(x).gpu = true; else for (const s of x.services) s.gpu = false; })) throw new Error(t('app.not_changed')); },
    })),
    h('p.mut', t('app.rest_shut')),
  ];
}

/** A range over steps with its words beside it. */
function slide({ label, steps, value, word, onInput, testid }) {
  const out = h('output', word(value));
  const at = Math.max(0, steps.indexOf(value));
  const range = h('input', {
    type: 'range', min: 0, max: steps.length - 1, step: 1, 'aria-label': label, 'aria-valuetext': word(value), 'data-testid': testid,
    oninput: (ev) => { const v = steps[Number(ev.target.value)]; out.textContent = word(v); range.setAttribute('aria-valuetext', word(v)); onInput(v); },
  });
  range.value = at;
  return [h('div.slide', range, out), h('p.marks', { 'aria-hidden': 'true' }, h('span', word(steps[0])), h('span', word(steps.at(-1))))];
}

function limits(a, ctx) {
  const sys = ctx.store.data('system');
  const set = Object.fromEntries(a.services.map((s) => [s.name, { memory: s.memory || 0, cpus: s.cpus || 0 }]));
  let at = front(a).name;
  const box = h('div.stack.app-limits');
  const keep = button({
    label: t('common.save'), kind: 'primary', testid: 'app-limits-save', held: true,
    onClick: async () => { if (await save(a, (x) => { for (const s of x.services) Object.assign(s, set[s.name]); })) toast(t('app.limits_done', { name: title(a) }), 'ok'); },
  });
  const changed = () => { const same = a.services.every((s) => set[s.name].memory === (s.memory || 0) && set[s.name].cpus === (s.cpus || 0)); if (same) keep.setAttribute('aria-disabled', 'true'); else keep.removeAttribute('aria-disabled'); };
  const draw = () => {
    const now = set[at];
    const cores = [...new Set([...Array.from({ length: Math.min(sys?.cpus || 1, 16) }, (_, i) => i + 1), ...(now.cpus ? [now.cpus] : [])])].sort((x, y) => x - y);
    const mem = a.status?.services?.[at]?.memory;
    box.replaceChildren(
      ...(a.services.length > 1 ? [h('div.chips', { role: 'group', 'aria-label': t('app.part') }, a.services.map((s) => h('button.chip', { type: 'button', 'aria-pressed': String(s.name === at), onclick: () => { at = s.name; draw(); box.querySelector('.chip[aria-pressed=true]').focus(); } }, s.name)))] : []),
      panel({ title: t('node.memory') }, h('p.mut', [mem ? t('app.takes_now', { v: bytes(mem) }) : '', sys ? t('app.free_now', { v: bytes(sys.memory_available) }) : '', t('app.memory_over')].filter(Boolean).join(' ')),
        slide({ label: t('app.memory_max'), steps: memorySteps(now.memory), value: now.memory, word: limitWord, testid: 'app-memory', onInput: (v) => { now.memory = v; changed(); } })),
      panel({ title: t('app.cpu') }, h('p.mut', t('app.cpu_why')), slide({ label: t('app.cpu_max'), steps: [...cores, 0], value: now.cpus, word: coresWord, testid: 'app-cpus', onInput: (v) => { now.cpus = v; changed(); } })),
    );
  };
  draw();
  return [box,
    h('div.app-keep', keep, h('span.mut', t('app.again'))),
    panel({ title: t('app.starts') }, settingRow({
      title: t('app.autostart_on'), description: t('app.autostart_hint'), checked: a.autostart, testid: 'app-autostart',
      onChange: (on) => act(a, 'autostart', t('app.task_change', { name: title(a) }), { on }),
    }))];
}

function details(a) {
  const e = entry(a.catalog);
  const hidden = a.secrets?.length || a.services.some((s) => s.env?.some((x) => x.secret));
  const code = (v, label) => h('span.app-copy', h('code', v), copyButton(v, label));
  return [
    kv([
      [t('app.data'), code(`/var/srv/pools/${a.pool}/apps/${a.id}`, t('app.data'))],
      [t('app.installed'), date(a.created)], [t('app.license'), e ? e.license : t('app.license_none')],
      e?.site ? [t('app.site'), h('a', { href: e.site, target: '_blank', rel: 'noopener noreferrer' }, e.site.replace(/^https?:\/\//, '').replace(/\/$/, ''), icon('external-link'))] : null,
      hidden ? [t('app.secrets'), button({ label: t('app.secrets_show'), small: true, onClick: () => secrets(a), testid: 'app-show-secrets' })] : null,
    ]),
    ...a.services.map((s) => {
      const st = a.status?.services?.[s.name];
      return panel({ title: a.services.length > 1 ? s.name : t('app.container') }, kv([
        [t('app.image'), code(s.image, t('app.image'))],
        s.digest ? [t('app.digest'), code(s.digest, t('app.digest'))] : null,
        [t('app.unit'), code(`kinolune-app-${a.id}.${s.name}.service`, t('app.unit'))],
        st ? [t('disk.state'), [appWord({ status: st }), st.memory ? bytes(st.memory) : '', st.restarts ? t('app.restarts', { n: st.restarts }) : ''].filter(Boolean).join(', ')] : null,
      ]));
    }),
  ];
}

const TABS = ['summary', 'access', 'limits', 'settings', 'log', 'details'];
const KEYS = ['apps', 'catalog', 'system', 'storage', 'sharing'];

export async function app(main, ctx) {
  const { id } = ctx.params;
  const ref = `container/${id}`;
  const find = () => (ctx.store.data('apps')?.apps || []).find((a) => a.id === id);
  if (!find()) await ctx.refresh(['apps']);
  if (!ctx.alive()) return;
  const gone = (level) => blank({ level, art: art.container('home', 'off'), title: t('app.gone', { name: id }), action: linkButton({ label: t('tree.containers'), href: '#/apps' }) });
  if (!find()) {
    if (ctx.store.data('apps')) main.append(gone(1));
    else main.append(h('h1.vh', { tabIndex: -1 }, id), live(ctx, 'apps', () => { ctx.navigate(`#/apps/${enc(id)}`); return null; }, { title: t('app.failed_list'), text: t('app.failed_list_text') }));
    return;
  }
  const tab = TABS.includes(ctx.params.tab) ? ctx.params.tab : 'summary';
  const names = { summary: t('tab.summary'), access: t('tab.access'), limits: t('app.limits'), settings: t('app.settings'), log: t('app.log'), details: t('node.details') };
  const body = page(main, {
    ctx, ref, keys: KEYS, active: tab, testid: 'app', tabs: TABS.map((x) => ({ id: x, label: names[x] })),
    head: () => {
      const a = find();
      if (!a) return null;
      const s = ctx.store.get('apps');
      if (s.status === 'error' && !ctx.store.health.offline) {
        return { art: plan(a), level: 'bad', state: t('app.failed_list'), text: t('app.maybe_works'), blind: t('app.blind'), main: button({ label: t('common.retry'), icon: 'refresh', kind: 'primary', onClick: () => ctx.refresh(['apps']) }) };
      }
      const quiet = ['limits', 'settings'].includes(tab); // those have a white button of their own
      const kind = quiet ? '' : 'primary';
      const undoes = a.error === 'undone' || a.error === 'stayed';
      return {
        art: plan(a), level: levelOf(ref), state: a.phase && a.of > 1 && a.step === 'fetch' ? `${appWord(a)}, ${percent((a.done || 0) / a.of)}` : appWord(a),
        text: a.phase ? t('app.may_leave') : a.error ? appError(a.error) : [about(a) || t('app.own_text'), a.status?.state === 'stopped' ? t('app.data_there') : ''].filter(Boolean).join(' '),
        main: a.phase || a.status?.state === 'away' ? null : never(a) ? button({ label: t('app.install_again'), icon: 'download', kind, onClick: () => installAgain(a), testid: 'app-again' }) : runs(a) && urlOf(a) && (!a.error || undoes) ? linkButton({ label: t('app.open_x', { name: title(a) }), href: urlOf(a), kind, external: true })
          : a.error || !isOn(a) ? button({ label: a.error ? t('app.start_again') : t('app.start'), icon: 'play', kind, onClick: () => (isOn(a) ? restart(a) : start(a)), testid: 'app-start' }) : null,
      };
    },
  });
  main.querySelector('.page').classList.add('app-page');
  const row = main.querySelector('.tabs');
  const { title: name } = find();
  // While it is being installed there is nothing to set up yet; a deleted one has no page.
  const tabs = () => {
    const a = find();
    if (!a && ctx.store.get('apps').status === 'ok') { toast(t('app.removed', { name: name || id }), 'ok'); ctx.navigate('#/apps'); return; }
    if (row) row.hidden = Boolean(a?.phase === 'installing' && !a.has_data);
  };
  ctx.watch(['apps'], tabs);

  if (tab === 'log') { await log(body, ctx, find()); return; }
  if (tab === 'settings') { await settings(body, ctx, find); return; }
  secondReading(ctx);
  // A slider that is being moved is not drawn again under the hand; only a change of the app itself does that.
  let was = '';
  if (tab === 'limits') {
    const box = h('div.live');
    body.append(box);
    ctx.watch(['apps', 'system'], () => {
      const a = find();
      const mark = a ? JSON.stringify([a.phase, a.autostart, a.services.map((s) => [s.name, s.memory, s.cpus]), Boolean(ctx.store.data('system'))]) : 'gone';
      if (mark === was) return;
      was = mark;
      box.replaceChildren(...[a ? (a.phase ? working(a) : limits(a, ctx)) : gone(2)].flat(3).filter(Boolean));
    });
    return;
  }
  body.append(live(ctx, KEYS, () => {
    const a = find();
    if (!a) return gone(2);
    if (a.phase && tab === 'summary') return working(a);
    return { access, details }[tab]?.(a) || overview(a, ctx);
  }));
}

async function settings(body, ctx, find) {
  const a = find();
  const data = await get(`/api/v1/apps/${enc(a.id)}/compose`);
  if (!ctx.alive()) return;
  body.append(appEditor(ctx, find, data));
}

async function log(body, ctx, a) {
  let service = '';
  let only = false;
  let list = [];
  let drawn = '';
  const box = h('ol.lines', { 'data-testid': 'app-log', tabIndex: 0, 'aria-label': t('app.log') });
  const note = h('p.mut', { role: 'status' }, t('common.loading'));
  const chip = (label, on, run) => h('button.chip', { type: 'button', 'aria-pressed': String(on), onclick: run }, label);
  const chips = h('div.chips', { role: 'group', 'aria-label': t('table.show') });
  const drawChips = () => {
    const i = [...chips.children].indexOf(document.activeElement);
    chips.replaceChildren(...[
      chip(t('app.log_all'), !only, () => { only = false; drawChips(); draw(); }), chip(t('app.log_bad'), only, () => { only = true; drawChips(); draw(); }),
      a.services.length > 1 ? h('i.app-cut') : null, ...(a.services.length > 1 ? a.services.map((s) => chip(s.name, service === s.name, () => { service = service === s.name ? '' : s.name; drawChips(); read(); })) : []),
    ].filter(Boolean));
    chips.children[i]?.focus?.();
  };
  const draw = () => {
    // Text that a person has selected stays while there is nothing new.
    const now = JSON.stringify([list, only, service]);
    if (now === drawn) return;
    drawn = now;
    const rows = logLines(list.map((x) => ({ ...x, time: x.at ? time(x.at, { seconds: true }) : '' })), { service: a.services.length > 1 && !service }).filter((li) => !only || li.className);
    const low = box.scrollTop + box.clientHeight >= box.scrollHeight - 30;
    note.hidden = rows.length > 0;
    box.hidden = !rows.length;
    note.textContent = list.length && only ? t('app.log_calm') : t('app.log_empty');
    box.replaceChildren(...rows);
    if (low) box.scrollTop = box.scrollHeight;
  };
  const read = async () => {
    const r = await get(`/api/v1/apps/${enc(a.id)}/log?lines=400${service ? `&service=${enc(service)}` : ''}`);
    if (!ctx.alive()) return;
    list = r?.lines || [];
    draw();
  };
  const keep = () => {
    const url = URL.createObjectURL(new Blob([`${list.map((x) => `${x.at || ''} ${x.service || ''} ${x.text}`).join('\n')}\n`], { type: 'text/plain' }));
    const link = h('a', { href: url, download: `${a.id}.log` });
    link.click();
    setTimeout(() => URL.revokeObjectURL(url), 1000);
  };
  drawChips();
  body.append(h('div.bar2', chips, h('span.app-tools', button({ label: t('app.log_save'), icon: 'download', small: true, onClick: keep, testid: 'app-log-save' }))), note, box, h('p.mut', t('app.log_note')));
  await read();
  ctx.every(5000, read);
}

