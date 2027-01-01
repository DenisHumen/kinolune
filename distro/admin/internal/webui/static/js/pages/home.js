// SPDX-License-Identifier: MPL-2.0
// The first page: how things are in one sentence, the open server, new films, what people come
// to do, and everything there is. Also "Everything" and "Tasks" of a phone.

import { actionsOf } from '../actions.js';
import { taskTable } from '../dock.js';
import { troubleButtons, troubleWords, unreadWords, unreadWhy } from '../notices.js';
import { find, hostname, hrefOf, levelOf, nameOf, parse, refs, signOf } from '../objects.js';
import {
  appWord, archiveWord, button, bytes, caseOf, driveWord, h, icon, keepFocus, linkButton, membersOf, nameCell, num, obj, osFullName, osVersion, percent, poolWord, say, t, table, tailOf, tasks, tn, when,
} from '../ui.js';
import { connectDialog, filmsDialog, firstDay, jobs } from './home-jobs.js';
import { placesPage } from './files.js';
import { poster } from './library.js';

const HEALTH = ['system', 'notices', 'services', 'disks', 'storage', 'network', 'sharing', 'backups', 'snapshots', 'apps', 'libraryStatus', 'users', 'places'];

/** One sentence about the home and what to do now: the worst trouble, the first day, or "all is well". */
function phrase(ctx) {
  const { store } = ctx;
  const { health } = store;
  const [x, ...rest] = health.troubles;
  if (health.offline) return { title: t('home.offline'), text: t('home.offline_text'), acts: [], rest: [] };
  if (!health.loaded && !x) return { title: t('home.checking'), text: '', acts: [], rest: [] };
  const first = x?.level === 'bad' ? null : firstDay(ctx);
  if (first) return { ...first, acts: [first.main], rest: health.troubles };
  if (!x && health.failed.length) {
    return { title: t('home.unread'), text: [unreadWords(health), unreadWhy(health)].filter(Boolean).join(' '), acts: [button({ label: t('common.retry'), icon: 'refresh', kind: 'primary', onClick: () => store.refresh(health.failed) })], rest: [] };
  }
  if (!x) {
    const good = (store.data('backups')?.targets || []).map((b) => b.status?.success).filter(Boolean).sort().pop();
    return { title: t('home.fine'), text: good ? t('home.fine_copy', { time: when(good) }) : t('home.fine_text'), acts: [ctx.features.media && ctx.features.sharing ? button({ label: t('home.films_add'), kind: 'primary', onClick: () => filmsDialog() }) : null], rest: [] };
  }
  const w = troubleWords(x);
  return { title: w.title, text: w.text, acts: troubleButtons(x, { small: false, testid: 'home-fix' }), rest };
}

const fact = (name, value, testid) => h('span', name ? `${name} ` : null, h('b', { 'data-testid': testid }, value));
/** "5 devices, 2 watching", from the media server; nothing when it does not say. */
function around(store) {
  const list = store.data('devices')?.devices;
  if (!list) return null;
  const n = list.filter((d) => !d.revoked_ms && d.kind !== 'server').length;
  const on = store.data('activity')?.sessions || 0;
  return h('span.seen', [n ? tn('home.devices', n) : on ? '' : t('home.no_devices'), on ? tn('home.watching', on) : ''].filter(Boolean).join(', '));
}
function caseHead(ctx) {
  const { store } = ctx;
  const sys = store.data('system');
  const pts = store.data('history')?.points || [];
  const cpu = pts.length ? pts.at(-1).cpu : sys?.cpus ? (sys.load?.[0] || 0) / sys.cpus : null;
  const total = sys?.memory_total;
  const ip = (store.data('network')?.devices || []).find((d) => d.ipv4?.length && d.type !== 'loopback')?.ipv4[0].replace(/\/\d+$/, '');
  return [
    h('a.nm', { href: '#/node' }, obj('server', levelOf('server/all'), 'x24'), h('b', hostname())), ip ? h('span.wide', ip) : null,
    fact(t('node.cpu'), cpu === null ? '…' : percent(Math.min(cpu, 1)), 'cpu'),
    total ? fact(t('node.memory'), t('home.of', { used: bytes(total - (sys.memory_available || 0)), total: bytes(total) })) : null,
    store.data('update')?.available ? null : h('a.ver', { href: '#/node/updates', 'data-testid': 'nav-updates' }, sys ? `Kinolune OS ${osVersion(sys.os_version).release || ''}` : t('tab.updates')),
    h('span.spacer'), around(store),
    ctx.features.media ? button({ label: t('home.connect'), icon: 'qr-code', small: true, testid: 'connect-device', onClick: connectDialog }) : null,
  ];
}

const KIND = () => ({ pool: t('kind.pool'), archive: t('kind.pool'), disk: t('kind.disk'), share: t('kind.share'), container: t('kind.container'), person: t('kind.person') });
const kindOf = (ref) => parse(ref)[0];
/** One or two words of state for any object of the list. */
function stateWord(ref) {
  const x = find(ref);
  return { pool: () => poolWord(x), archive: () => archiveWord(x), disk: () => driveWord(x), container: () => appWord(x), person: () => (x.admin ? t('node.role_admin') : t('node.role_user')) }[kindOf(ref)]?.() ?? t(`level.${levelOf(ref)}`);
}
const filled = (x) => (x.size && x.free !== undefined ? t('home.of', { used: bytes(x.size - x.free, { zero: true }), total: bytes(x.size) }) : x.size ? bytes(x.size) : '');
/** What the object takes: [number to sort by, words]. */
function takes(ref) {
  const x = find(ref) || {};
  const memory = x.status?.memory || 0;
  return kindOf(ref) === 'container' ? [memory, memory ? t('home.memory', { n: bytes(memory) }) : ''] : [x.size || 0, filled(x)];
}
/** The small line under a name: what tells it from the others. */
function noteOf(ref, homes) {
  const x = find(ref) || {};
  const disks = () => { const n = membersOf(ref).length; return n ? tn('case.disks', n) : ''; };
  return {
    pool: disks, archive: disks, person: () => (x.full_name && x.full_name !== x.name ? x.name : ''),
    disk: () => [tailOf(x) ? t('home.disk_no', { n: tailOf(x) }) : '', x.system ? t('case.system_short') : homes.get(ref) || t('case.free_short')].filter(Boolean).join(', '),
    share: () => (x.folder ? nameOf(`pool/${x.folder.pool}`) : ''),
  }[kindOf(ref)]?.() || '';
}
/** The one action a row offers by itself: start what stands still, replace what is broken. */
function quick(ref) {
  const level = levelOf(ref);
  const want = kindOf(ref) === 'container' && level !== 'ok' ? /^start$/ : ['bad', 'warn'].includes(level) ? /replace|swap/ : kindOf(ref) === 'share' ? /^files$/ : null;
  const it = want && actionsOf(ref).flat().find((a) => want.test(a.id) && !a.why && (a.run || a.href));
  return it ? (it.href ? linkButton({ label: it.label, href: it.href, small: true }) : button({ label: it.label, small: true, onClick: () => it.run() })) : null;
}

function everyTable() {
  const is = (...kinds) => (ref) => kinds.includes(kindOf(ref));
  let homes = new Map(); // disk → the name of its storage
  const el = table({
    label: t('home.all'), testid: 'everything', key: (r) => r, obj: (r) => r, select: true, actions: quick,
    filters: [
      { id: 'all', label: t('home.f_all') }, { id: 'bad', label: t('home.f_bad'), test: (r) => ['bad', 'warn'].includes(levelOf(r)) },
      { id: 'pool', label: t('tree.pools'), test: is('pool', 'archive') }, { id: 'disk', label: t('home.f_disks'), test: is('disk') }, { id: 'share', label: t('home.f_shares'), test: is('share') },
      { id: 'container', label: t('tree.containers'), test: is('container') }, { id: 'person', label: t('tree.people'), test: is('person') },
    ],
    columns: [
      { key: 'name', label: t('home.col_name'), sortable: true, value: nameOf, render: (r) => nameCell({ name: nameOf(r), note: noteOf(r, homes), sign: signOf(r), level: levelOf(r), href: hrefOf(r) }) },
      { key: 'kind', label: t('home.col_kind'), opt: true, sortable: true, value: (r) => KIND()[kindOf(r)], render: (r) => KIND()[kindOf(r)] },
      { key: 'state', label: t('disk.state'), status: true, sortable: true, value: (r) => ['bad', 'warn', 'busy', 'unknown', 'off', 'ok'].indexOf(levelOf(r)), render: (r) => say(levelOf(r), stateWord(r)) },
      { key: 'size', label: t('home.col_takes'), num: true, sortable: true, value: (r) => takes(r)[0], render: (r) => takes(r)[1] || h('span') },
    ],
  });
  const put = el.update;
  el.update = (list) => {
    homes = new Map([...refs('pool'), ...refs('archive')].flatMap((p) => membersOf(p).map((m) => [m.ref, nameOf(p)])));
    put(list);
  };
  return el;
}

export function home(main, ctx) {
  // Who is no administrator has come for their own files.
  if (ctx.session.role === 'user') return placesPage(main, ctx);
  ctx.setTitle(t('tree.datacenter'));
  const place = () => h('div.live');
  const [hero, also, steps, box, films, todo] = [place(), place(), place(), place(), h('section.films'), h('section.todo')];
  const every = everyTable();
  /** Draws a place again only when it changed, so a hover, a focus or an open "…" are not lost. */
  const put = (el, ...nodes) => {
    const next = h('div', nodes);
    if (el.childNodes.length === next.childNodes.length && [...el.childNodes].every((x, i) => x.isEqualNode(next.childNodes[i]))) return;
    keepFocus(el, () => el.replaceChildren(...next.childNodes));
  };
  let all = false;
  main.append(hero, also, steps, box, h('div.two', films, todo), h('section.whole', h('div.hd', h('h2', t('home.all'))), every));
  const draw = (s) => {
    const p = phrase(ctx);
    const upd = s.data('update')?.available;
    put(hero, h('section.hero', h('div.words', h('h1', { tabIndex: -1 }, p.title), p.text ? h('p', p.text) : null), h('div.go', p.acts)));
    const shown = all ? p.rest : p.rest.slice(0, 2);
    const more = p.rest.length - shown.length;
    put(also, p.rest.length || upd ? h('ul.also', { 'aria-label': t('common.more') }, shown.map((x) => {
      const w = troubleWords(x);
      return h('li', obj(signOf(x.ref), x.level, 'x24'), h('p', h('b', w.text ? `${w.title}:` : w.title), ' ', w.text), troubleButtons(x)[0]);
    }), more > 0 ? h('li', h('button.ln', { type: 'button', onclick: () => { all = true; draw(s); } }, t('home.more', { n: num(more) }))) : null,
    upd ? h('li.soft', obj('system', 'ok', 'x24'), h('p', h('b', t('home.update', { v: osFullName(upd.version) })), ' ', t('home.update_text')), linkButton({ label: t('home.update_go'), href: '#/node/updates', small: true, testid: 'nav-updates' })) : null) : null);
    put(steps, p.steps ? h('ol.steps', { 'aria-label': t('first.label') }, p.steps.map(([ok, text]) => h('li', { class: ok ? 'done' : null }, ok ? icon('check') : h('i'), text, h('span.vh', `, ${ok ? t('first.done') : t('first.left')}`)))) : null);
    put(box, caseOf({ header: caseHead(ctx), stale: s.health.offline }));
    put(todo, h('div.hd', h('h2', t('home.todo'))), h('ul', jobs(ctx).map((x) => h('li', h(x.href ? 'a.row' : 'button.row', x.href ? { href: x.href } : { type: 'button', 'aria-haspopup': 'dialog', onclick: () => x.run() },
      obj(x.sign, 'ok', 'x24'), h('span', h('b', x.label), x.hint ? h('small', x.hint) : null), icon('chevron-right'))))));
    every.update(['pool', 'archive', 'disk', 'share', 'container', 'person'].flatMap(refs));
  };
  ctx.watch([...HEALTH, 'update', 'history', ...(ctx.features.media ? ['libraries', 'devices', 'activity'] : [])], draw);
  films.hidden = true;
  films.parentElement.classList.add('one');
  if (!ctx.features.media) return undefined;
  ctx.watch(['recent', 'libraries', 'libraryStatus'], (s) => {
    const list = s.data('recent')?.items || [];
    const bare = !list.length && firstDay(ctx);
    films.hidden = !list.length && !bare;
    films.parentElement.classList.toggle('one', films.hidden);
    if (bare) { put(films, h('div.hd', h('h2', t('home.films_soon'))), h('div.drop', Array.from({ length: 6 }, () => h('i')), button({ label: t('home.films_add'), icon: 'upload', onClick: () => filmsDialog() }))); return; }
    const total = (s.data('libraries')?.libraries || []).reduce((n, l) => n + (l.movies || 0) + (l.shows || 0), 0);
    const light = list.filter((x) => x.has_poster).slice(0, 4);
    put(films, light.length ? h('div.lamp', { 'aria-hidden': 'true' }, light.map((x) => h('img', { src: `/api/v1/media/items/${encodeURIComponent(x.id)}/images/poster`, alt: '' }))) : null,
      h('div.hd', h('h2', t('home.films')), h('a.all', { href: '#/library' }, total ? t('home.library_all', { n: num(total) }) : t('home.library'), icon('chevron-right'))), h('ul.posters', list.slice(0, 7).map(poster)));
  });
  return undefined;
}

/** A phone: the whole tree. */
export function everything(main, ctx) {
  ctx.setTitle(t('shell.all'));
  main.append(h('section.hero', h('div.words', h('h1', { tabIndex: -1 }, t('shell.all')))), h('div.bigtree', ctx.shell.tree));
}

export function taskPage(main, ctx) {
  ctx.setTitle(t('task.title'));
  const log = taskTable('tasks-page');
  const note = h('p.tech', t('task.local_only'));
  ctx.onCleanup(log.stop);
  const empty = () => { note.hidden = !tasks.list().length; }; // then the list says it itself
  ctx.onCleanup(tasks.subscribe(empty));
  empty();
  main.append(h('section.hero', h('div.words', h('h1', { tabIndex: -1 }, t('task.title')))), log.el, note);
}
