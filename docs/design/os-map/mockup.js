// SPDX-License-Identifier: MPL-2.0
// Kinolune OS, web control: the shell and the way screens plug into it (DIST-053). Made-up data, no server.
//
// HOW TO ADD A SCREEN. Create screens/<id>.js, nothing else. The address #<id>/<object>/<tab> loads it by name;
// no list to edit, so two people never touch one file. The file has one default export:
//
//   import { page, table, btn } from '../kit.js';
//   export default {
//     title:  (ctx) => 'media',                              // the last crumb and the tab of the browser
//     crumbs: (ctx) => [['kinolune', '#server/kinolune']],   // between "Датацентр" and the title; optional
//     node:   (ctx) => 'pool/media',                         // which row of the tree is chosen; optional, '<id>/<object>'
//     body:   (ctx) => '<html>',                             // <main>; drawn again after every change of data
//     ready:  (main, ctx) => {},                             // after drawing; optional
//     dialogs: { swap: (ctx) => ({ title, body, bar, size, ready }) },  // size: '' 520 px | 'wide' 640 px
//     on:     { hello(arg, button, ctx) {} },                // own handlers of data-do, while the screen is open
//     css:    true,                                          // also load screens/<id>.css
//   };
//
// ctx  = { home, id, arg: ['media', 'disks'], object: 'media', tab: 'disks', state: '' | 'loading' | 'error' | 'offline', set, draw() }
// home = data.js (find, all, problems, tb…). Change it and call ctx.draw().
//
// WHAT A CLICK DOES: data-do="<handler>:<argument>"
//   dialog:<screen>/<name>/<object>  a window from screens/<screen>.js, from anywhere      close:  shut the window
//   menu:<kind>/<id>  sheet:<kind>/<id>  the list of actions, at the button or as a sheet
//   confirm:<what>/<kind>/<id>  a question of actions.js    say:<text>  a message below    start:<job>/<kind>/<id>  a new task
//   sort: filter: many: unpick:  of table()   power: fix: update: swap:  changes of the made-up home   again:  reload
// A missing screen shows "ещё не нарисован", a missing window says so in a message: nothing is a dead end.
// The actions of an object are in actions.js only. Do not draw a list of actions by hand.
import { SPRITE, icon, obj, mark, worst, SAID } from './icons.js';
import { DEFS } from './art.js';
import { load, settle, all, find, problems, nameOf, signOf, hrefOf, pct, startSwap, diskName, KIND, UPDATE_AT, listHref, many, serverBy } from './data.js';
import { actions, create, question } from './actions.js';
import { search } from './search.js';
import { btn, go, seek, ring, actList, tableDo, pickBar, esc, failed, loading } from './kit.js';

const $ = (s, e = document) => e.querySelector(s), $$ = (s, e = document) => [...e.querySelectorAll(s)];
const ask = new URLSearchParams(location.search);
const home = load(ask.get('set') || ''), state = ask.get('state') || '';
const mem = { get: (k, d) => { try { return JSON.parse(localStorage.getItem(`os-map.${k}`)) ?? d; } catch { return d; } }, set: (k, v) => { try { localStorage.setItem(`os-map.${k}`, JSON.stringify(v)); } catch { /* private window */ } } };
const phone = matchMedia('(max-width: 899px)');
const plural = (n, a, b, c) => (n % 10 === 1 && n % 100 !== 11 ? a : n % 10 > 1 && n % 10 < 5 && (n % 100 < 10 || n % 100 > 20) ? b : c);

/* ---- where we are ---- */
const screens = new Map();
let ctx = null, screen = null;
async function get(id) {
  if (!/^[a-z-]+$/.test(id)) return null;
  if (!screens.has(id)) {
    try { const m = (await import(`./screens/${id}.js`)).default; if (m.css) { const l = document.createElement('link'); l.rel = 'stylesheet'; l.href = `screens/${id}.css`; document.head.append(l); } screens.set(id, m); } catch (e) { if (!/fetch|import/i.test(e.message)) console.error(e); screens.set(id, null); }
  }
  return screens.get(id);
}
const context = () => { const [id, ...arg] = decodeURIComponent(location.hash.slice(1) || 'home').split('/'); return { home, id, arg, object: arg[0] || '', tab: arg[1] || '', state, set: home.set, draw }; };
const missing = { title: () => 'Страница', body: () => `<section class="blank"><div class="pic">${obj('system', 'ok', 'x40')}</div><h1 class="t2">Этот экран ещё не нарисован</h1><p class="mut">Файл screens/${esc(ctx.id)}.js появится вместе с ним</p>${btn('На главную', '#home')}</section>` };

/* ---- tree ---- */
const shut = new Set(mem.get('shut', null) || []), opened = new Set(mem.get('open', []));
function nodes() {
  const out = [], put = (lv, key, o, name, { end = '', kids, href, sign } = {}) => { const big = kids && kids.length > 8, leafy = lv === 4; const open = kids?.length ? (big || leafy ? opened.has(key) : !shut.has(key)) : undefined; const n = { lv, key, s: o.s || 'ok', sign: sign || signOf(o), name, end, open, href: href || hrefOf(o), obj: o.id !== undefined && KIND[o.kind] ? `${o.kind}/${o.id}` : '' }; out.push(n); return n; };
  const climb = (n, list) => { if (!n.open) n.s = worst([n.s, ...list.map((x) => x.s)]); };
  const o = (k) => find(home, k);
  const root = put(1, 'home', o('datacenter'), 'Датацентр', { end: home.name, href: '#home' });
  home.servers.forEach((s, i) => {
    if (s.s !== 'ok') { put(2, `server/${s.id}`, s, s.name, { end: s.s === 'off' ? 'выключен' : '' }); return; }
    const own = (k) => (many(home) ? `${k}/${s.id}` : k);   // with several servers every list has its own address
    const kids = [...s.pools, ...s.free], n = put(2, `server/${s.id}`, { ...s, s: 'ok' }, s.name, { kids: [1] });
    if (!n.open) { climb(n, [...kids, ...s.containers, ...(i ? [] : [home.backups])]); return; }
    if (!i) put(3, 'library', o('library'), 'Медиатека', { end: home.library.count || '' });
    const g = put(3, own('pools'), { kind: 'pool', s: 'ok' }, 'Хранилища', { kids, href: listHref(home, 'pools', s), end: s.pools.length }); climb(g, kids);
    if (g.open) { s.pools.forEach((p) => { const pn = put(4, `pool/${p.id}`, { ...p, s: 'ok' }, p.name, { kids: p.disks, end: state === 'error' ? '…' : `${pct(p)} %` }); climb(pn, p.disks); if (p.swap) pn.s = 'busy'; if (pn.open) p.disks.forEach((d) => put(5, `disk/${d.id}`, d, diskName(d), { end: `${d.temp} °C` })); }); s.free.filter((d) => d.s !== 'busy').forEach((d) => put(4, `disk/${d.id}`, d, diskName(d), { end: d.gone ? 'вынуть' : 'свободен' })); }
    if (s.folders.length) { const f = put(3, own('shares'), { kind: 'share', s: 'ok' }, 'Общие папки', { kids: s.folders, href: listHref(home, 'shares', s), end: s.folders.length }); climb(f, s.folders); if (f.open) s.folders.forEach((x) => put(4, `share/${x.id}`, x, x.name)); }
    const c = put(3, own('containers'), { kind: 'container', s: 'ok' }, 'Контейнеры', { kids: s.containers, href: listHref(home, 'containers', s), end: s.containers.length || '' }); climb(c, s.containers); if (c.open) s.containers.forEach((x) => put(4, `container/${x.id}`, x, x.name));
    if (!i) { put(3, 'network', o('network'), 'Сеть'); put(3, 'backups', o('backup'), 'Копии', { end: home.backups.end }); }
    put(3, i ? `system/${s.id}` : 'system', o('system'), 'Система', { end: s.version, ...(i ? { href: `#server/${s.id}/updates` } : {}) });
  });
  put(2, 'people', { kind: 'person', s: 'ok' }, 'Люди', { end: home.people.length, href: '#people' });
  root.open = undefined; return out;
}
let filterText = '';
export function tree(chosen) {
  let list = nodes(); const long = list.length > 30;
  if (filterText) list = list.filter((n) => n.name.toLowerCase().includes(filterText));
  const at = list.some((n) => n.key === chosen) ? chosen : list[0]?.key;
  return `${long || filterText ? seek('Найти в дереве', 'data-tree-filter', filterText) : ''}<ul role="tree" aria-label="Что есть в доме" class="tree">${list.map((n) => `<li role="none"><a role="treeitem" href="${n.href}" aria-level="${n.lv}" class="lv${n.lv}" data-key="${n.key}" ${n.obj ? `data-obj="${n.obj}"` : ''} ${n.open === undefined ? '' : `aria-expanded="${n.open}"`} ${n.key === chosen ? 'aria-current="page" aria-selected="true"' : 'aria-selected="false"'} tabindex="${n.key === at ? 0 : -1}"><i class="tw">${n.open === undefined || n.lv === 1 ? '' : icon('chevron-right')}</i>${obj(n.sign, n.s)}<span class="name">${esc(n.name)}</span>${n.s === 'ok' ? '' : `<span class="vh">, ${SAID[n.s]}</span>`}${n.end === '' ? '' : `<span class="end">${n.end}</span>`}</a></li>`).join('')}</ul>`;
}
function toggle(a, want) {
  const key = a.dataset.key, now = a.getAttribute('aria-expanded') === 'true'; if (!a.hasAttribute('aria-expanded') || now === want) return false;
  (now ? shut : opened).add(key); (now ? opened : shut).delete(key); mem.set('shut', [...shut]); mem.set('open', [...opened]);
  drawTree(key); return true;
}
function drawTree(focus) {
  $$('[data-tree]').forEach((e) => { const at = e.scrollTop; e.innerHTML = tree(ctx.node); e.scrollTop = at; });
  if (focus) { const e = $$(`[data-key="${CSS.escape(focus)}"]`).find((x) => x.offsetParent); e?.focus({ preventScroll: true }); e?.scrollIntoView({ block: 'nearest' }); }
}

/* ---- shell ---- */
const mark32 = '<img src="../../../distro/admin/internal/webui/static/icon.svg" alt="" width="26" height="26">';
const shell = () => `${SPRITE}${DEFS}<a class="skip" href="#main" data-do="main:">К содержанию</a><div class="app">
  <nav class="rail" aria-label="Дерево"><a class="logo" href="#home">${mark32}<b>Kinolune</b> OS</a><div class="scroll" data-tree></div><div class="foot"><button class="job" type="button" data-do="dock:" aria-controls="dock" aria-expanded="false"></button></div></nav>
  <header class="top"><div class="where"></div>
    <button class="find glass" type="button" data-do="find:" aria-label="Найти или сделать">${icon('search')}<span>Найти или сделать</span><kbd>Ctrl K</kbd></button>
    <div class="caps glass"><button class="new" type="button" data-do="create:" aria-haspopup="menu" aria-expanded="false">${icon('add')}<span>Создать</span></button><button class="bell" type="button" data-do="bell:" aria-haspopup="dialog" aria-expanded="false"></button><button class="me" type="button" data-do="me:" aria-haspopup="menu" aria-expanded="false" aria-label="Анна, ваш аккаунт">А</button></div></header>
  <div class="offline" role="status" hidden>${icon('offline')}<span>Нет связи с сервером. Показаны данные на ${home.lastSeen}, пробуем снова</span></div>
  <main id="main" tabindex="-1"></main></div>
  <section class="dock" id="dock" aria-label="Задачи" hidden></section>
  <nav class="dockbar" aria-label="Разделы"><div class="glass">${[['home', 'home', 'Дом'], ['all', 'list', 'Всё']].map(([id, i, t]) => `<a href="#${id}" data-at="${id}">${icon(i)}${t}</a>`).join('')}<a href="#tasks" data-at="tasks"><span class="jobring"></span>Задачи</a></div><button class="glass plus" type="button" data-do="create:" aria-haspopup="menu" aria-label="Создать">${icon('add')}</button></nav>
  <div class="over"></div><div class="toasts" role="status" aria-live="polite"></div>
  <dialog class="win glass" id="win" aria-labelledby="win-t"></dialog><dialog class="win finder glass" id="finder" aria-label="Найти или сделать"></dialog>`;

const running = () => home.tasks.filter((t) => t.s === 'busy');
const signOfTask = (t) => (t.kind === 'share' ? 'folder' : t.kind);
export const taskState = (t) => (t.s === 'busy' ? `<span class="say busy">${mark('busy')}<span>${Math.round(t.v * 100)} %</span></span><small>${t.note}</small>${`<svg class="bar" viewBox="0 0 100 4" preserveAspectRatio="none" aria-hidden="true"><rect class="u0" width="100" height="4"/><rect class="u9" width="${t.v * 100}" height="4"/></svg>`}` : t.s === 'ok' ? `<span class="say done">${icon('check')}${t.note}</span>` : `<span class="say bad">${mark('bad')}Сбой</span><small>${t.note}</small>`);
export const taskRows = () => home.tasks.map((t, i) => `<tr><td class="when">${t.at}</td><td class="first"><span class="nm">${obj(signOfTask(t))}<span><b>${esc(t.name)}</b><small>${t.what}</small></span></span></td><td class="opt">${t.who}</td><td class="state">${taskState(t)}</td><td class="acts"><span>${t.s === 'busy' ? btn('Остановить', `stoptask:${i}`, { c: 'small' }) : t.s === 'bad' ? btn('Подробности', `dialog:tasks/details/${i}`, { c: 'small' }) : ''}</span></td></tr>`).join('');
export function drawJobs() {
  const r = running(), last = home.tasks[0], bad = last?.s === 'bad';
  $('.job').innerHTML = r.length ? `${ring(r[0].v)}<span><b>${esc(r[0].what.split(' на ')[0])}</b><small>${esc(r[0].name)}, ${Math.round(r[0].v * 100)} %${r.length > 1 ? `, ещё ${r.length - 1}` : ''}</small></span>${icon('chevron-up')}` : `${bad ? mark('bad', 'lg') : icon('check')}<span><b>${bad ? 'Сбой задачи' : 'Задач сейчас нет'}</b><small>${last ? `${esc(last.name)}, ${last.at.toLowerCase()}` : ''}</small></span>${icon('chevron-up')}`;
  $('.jobring').innerHTML = r.length ? ring(r[0].v, 's') : icon('clock');
  const d = $('#dock'), pin = mem.get('pin', false);
  d.innerHTML = `<header><h2>Задачи</h2><span class="mut">${r.length ? `Идёт ${r.length}` : 'Сейчас ничего не идёт'}</span><button class="ico${pin ? ' on' : ''}" type="button" data-do="pin:" aria-pressed="${pin}" aria-label="Закрепить">${icon('pin')}</button><button class="ico" type="button" data-do="dock:" aria-label="Закрыть">${icon('close')}</button></header><div class="tbl log"><table aria-label="Задачи"><thead><tr><th scope="col">Время</th><th scope="col">Предмет и дело</th><th scope="col">Кто начал</th><th scope="col">Ход или итог</th><td></td></tr></thead><tbody>${taskRows()}</tbody></table></div>`;
}
function drawBell() { const n = problems(home).length; $('.bell').innerHTML = `${icon('notification')}${n ? `<i>${n}</i>` : ''}`; $('.bell').setAttribute('aria-label', n ? `Уведомления: ${n}` : 'Уведомления: новых нет'); }

/* ---- drawing ---- */
let drawn = '';
export async function draw() {
  const want = context(), m = await get(want.id) || missing; if (want.id !== context().id) return;
  ctx = want; screen = m; ctx.node = m.node?.(ctx) || [ctx.id, ctx.object].filter(Boolean).join('/');
  const title = m.title(ctx), crumbs = [...(ctx.id === 'home' ? [] : [['Датацентр', '#home']]), ...(m.crumbs?.(ctx) || [])], up = crumbs.at(-1);
  document.title = `${title}: Kinolune OS`;
  const way = ['home', 'all', 'tasks'].includes(ctx.id) ? null : up;
  $('.where').innerHTML = `${way ? `<a class="back" href="${way[1]}">${icon('back')}<span>${esc(way[0])}</span></a>` : `<span class="back here">${mark32}<b>${ctx.id === 'home' ? esc(home.name) : esc(title)}</b></span>`}<ol class="crumbs" aria-label="Где вы">${crumbs.map(([t, h]) => `<li><a href="${h}">${esc(t)}</a>${icon('chevron-right')}</li>`).join('')}<li><span aria-current="page">${esc(title)}</span></li></ol>`;
  const main = $('#main'); main.className = `s-${ctx.id}`;
  const held = document.activeElement?.closest?.('.tabs') && document.activeElement.getAttribute('href');
  main.innerHTML = state === 'loading' ? loading(ctx.id === 'home' ? 'Главная' : title) : m.body(ctx);
  document.body.classList.toggle('no-link', state === 'offline'); $('.offline').hidden = state !== 'offline';
  if (state === 'offline') $$('#main .btn,#main .act').forEach((e) => e.setAttribute('aria-disabled', 'true'));
  $$('.dockbar a').forEach((a) => (a.dataset.at === (ctx.id === 'home' || ctx.id === 'tasks' ? ctx.id : 'all') ? a.setAttribute('aria-current', 'page') : a.removeAttribute('aria-current')));
  drawTree(); drawJobs(); drawBell(); m.ready?.(main, ctx);
  const here = location.hash; if (drawn !== here) { const tabTo = held && $$('.tabs a').find((a) => a.getAttribute('href') === held && a.hasAttribute('aria-current')), same = drawn !== '' && (!!tabTo || drawn.split('/').slice(0, 2).join('/') === here.split('/').slice(0, 2).join('/')); if (drawn && !same) { scrollTo(0, 0); const h = $('h1', main); if (h) h.tabIndex = -1; (h || main).focus({ preventScroll: true }); main.classList.add('come'); setTimeout(() => main.classList.remove('come'), 200); } drawn = here; tabTo?.focus({ preventScroll: true }); $('.tabs [aria-current]')?.scrollIntoView({ block: 'nearest', inline: 'center' }); }
}

/* ---- floating: menus, windows, messages ---- */
let back = null;
function closeMenu(focus) { const o = $('.over'); if (!o.firstChild) return; o.replaceChildren(); $$('[aria-expanded="true"][aria-haspopup]').forEach((b) => b.setAttribute('aria-expanded', 'false')); if (focus) back?.focus(); }
/** A menu at a button or a point; a sheet from below on a phone. */
export function menu(html, at, { label = 'Действия', role = 'menu', c = '', sheet = false } = {}) {
  closeMenu(); back = at instanceof Element ? at : document.activeElement;
  const box = document.createElement('div'), low = phone.matches || sheet; box.className = `menu glass ${c}${low ? ' low' : ''}`; box.setAttribute('role', role); box.setAttribute('aria-label', label); box.innerHTML = html;
  if (role === 'menu') { $$('ul', box).forEach((u) => u.setAttribute('role', 'group')); $$('li', box).forEach((u) => u.setAttribute('role', 'none')); $$('a,button', box).forEach((u) => u.setAttribute('role', u.hasAttribute('aria-checked') ? 'menuitemradio' : 'menuitem')); }
  if (low) { const s = document.createElement('div'); s.className = 'shade'; $('.over').append(s); }
  $('.over').append(box);
  if (!low) {
    const r = at instanceof Element ? at.getBoundingClientRect() : { left: at.x, right: at.x, top: at.y, bottom: at.y, point: 1 }, w = box.offsetWidth, h = box.offsetHeight, gap = r.point ? 2 : 8;
    const x = r.point ? r.left : r.right - w, below = r.bottom + gap + h < innerHeight - 8;
    const left = Math.min(Math.max(8, x), innerWidth - w - 8), top = below ? r.bottom + gap : r.point ? Math.max(8, innerHeight - h - 8) : Math.max(8, r.top - gap - h);
    box.style.left = `${left}px`; box.style.top = `${top}px`; box.style.transformOrigin = `${r.point ? 'left' : 'right'} ${below ? 'top' : 'bottom'}`;
  }
  if (at instanceof Element && at.hasAttribute('aria-expanded')) at.setAttribute('aria-expanded', 'true');
  $('a,button', box)?.focus({ focusVisible: false });
}
const objMenu = (o, at, sheet) => menu(`<h2>${obj(signOf(o), o.s || 'ok')}<span>${esc(nameOf(o))}</span></h2>${actList(actions(home, o))}`, at, { label: `Действия: ${nameOf(o)}`, c: 'acts-menu', sheet });
export function say(text, undo) {
  const t = document.createElement('div'); t.className = 'toast glass'; t.innerHTML = `<span>${esc(text)}</span>${undo ? '<button type="button">Вернуть</button>' : ''}`;
  if (undo) $('button', t).onclick = () => { undo(); t.remove(); };
  $('.toasts').replaceChildren(t); setTimeout(() => t.remove(), 6000);
}
let winBack = null;
export function open({ title, body, bar = '', size = '', ready, c = '' }) {
  const w = $('#win'); closeMenu(); if (!w.open) winBack = document.activeElement;
  w.className = `win glass ${size} ${c}`; w.innerHTML = `<h2 id="win-t">${title}</h2><div class="in">${body}</div>${bar ? `<div class="barrow">${bar}</div>` : ''}`; if (!w.open) w.showModal();
  (w.querySelector('[autofocus]') || w.querySelector('.main') || w.querySelector('button,a,input'))?.focus({ focusVisible: false }); ready?.(w, ctx);
}
const close = () => { $('#win').close(); $('#finder').close(); };

/* ---- search: objects, actions, films ---- */
let hits = [], hit = 0;
function look(q = '') {
  const groups = search(home, q);
  hits = groups.flatMap((g) => g[1]); hit = Math.min(hit, Math.max(hits.length - 1, 0)); let i = 0;
  return hits.length ? groups.filter((g) => g[1].length).map(([name, list]) => `<li role="presentation" class="gr">${name}</li>${list.map((x) => { const n = i; i += 1; return `<li role="option" id="hit-${n}" data-hit="${n}" aria-selected="${n === hit}" ${x.danger ? 'class="danger"' : ''}>${obj(x.sign, x.s || 'ok')}<b>${esc(x.name)}</b><small>${esc(x.note || '')}</small></li>`; }).join('')}`).join('') : `<li role="presentation" class="none mut">Ничего не нашлось: «${esc(q)}»</li>`;
}
const relook = () => { const q = $('#finder input').value; $('#hits').innerHTML = look(q); $('#finder input').setAttribute('aria-activedescendant', hits.length ? `hit-${hit}` : ''); $(`#hit-${hit}`)?.scrollIntoView({ block: 'nearest' }); };
const pickHit = (n) => { const x = hits[n]; if (!x) return; close(); run(x.do); };

/* ---- what a click does ---- */
const thing = (arg) => { const [kind, ...id] = arg.split('/'); return find(home, kind, id.join('/')); };
const DO = {
  none() {}, close, again: () => { const q = new URLSearchParams(location.search); q.delete('state'); location.search = q; }, main: () => $('#main').focus(), say: (t) => { close(); say(t); },
  menu: (arg, b) => objMenu(thing(arg), b), sheet: (arg, b) => objMenu(thing(arg), b, phone.matches),
  find: () => { const f = $('#finder'); closeMenu(); hit = 0; f.innerHTML = `<label class="q">${icon('search')}<input type="text" role="combobox" aria-expanded="true" aria-controls="hits" aria-autocomplete="list" placeholder="Например, заменить диск" aria-label="Найти или сделать" autocomplete="off"><kbd>Esc</kbd></label><ul id="hits" role="listbox" aria-label="Найдено">${look()}</ul>`; if (!f.open) f.showModal(); relook(); $('input', f).focus(); },
  create: (_, b) => menu(`<h2><span>Создать</span></h2><ul>${create(home).map((x) => `<li>${go(x.off ? '' : x.do, `${obj(x.sign, 'ok', 'x24')}<span><b>${x.name}</b><small>${x.off || x.hint}</small></span>`, 'act', x.off ? 'aria-disabled="true"' : '')}</li>`).join('')}</ul>`, b, { label: 'Создать' }),
  bell: (_, b) => { const p = problems(home); menu(`<h2><span>${p.length ? 'Требуют внимания' : 'Уведомления'}</span></h2>${p.length ? `<ul class="news">${p.map((x) => `<li>${obj(x.sign, x.s, 'x24')}<span><b>${esc(x.title)}</b><small>${esc(x.text)}. ${x.at}</small>${btn(x.act, x.go, { c: 'small' })}</span></li>`).join('')}</ul>` : '<p class="none mut">Всё в порядке. Когда что-то случится, скажем здесь</p>'}`, b, { label: 'Уведомления', role: 'dialog', c: 'wide' }); },
  me: (_, b) => { const d = document.documentElement.dataset.rows === 'dense'; menu(`<h2><span>Анна</span><small>Управляет системой</small></h2><ul><li><a class="act" href="#person/anna">${icon('profile')}<span><b>Ваш аккаунт</b></span></a></li></ul><ul>${[['', 'Обычные строки', !d], ['dense', 'Плотные строки', d]].map(([v, t, on]) => `<li><button class="act" type="button" data-do="rows:${v}" aria-checked="${on}">${on ? icon('check') : '<i class="i"></i>'}<span><b>${t}</b></span></button></li>`).join('')}</ul><ul><li><button class="act" type="button" data-do="#login">${icon('sign-out')}<span><b>Выйти</b></span></button></li></ul>`, b, { label: 'Ваш аккаунт', c: 'narrow' }); },
  rows: (v) => { mem.set('rows', v); document.documentElement.dataset.rows = v; closeMenu(1); },
  dock: () => { if (phone.matches) { location.hash = 'tasks'; return; } dock($('#dock').hidden); },
  pin: () => { mem.set('pin', !mem.get('pin', false)); drawJobs(); $('[data-do="pin:"]').focus(); },
  async dialog(arg) { const [id, name, ...rest] = arg.split('/'), m = await get(id), f = m?.dialogs?.[name]; if (!f) { close(); closeMenu(); say('Это окно ещё не нарисовано'); return; } open(f({ ...ctx, object: rest[0] || ctx.object, arg: rest })); },
  confirm(arg) {
    const [what, ...rest] = arg.split('/'), o = thing(rest.join('/')), q = question(home, what, o); if (!q) return;
    open({ title: q.title, c: q.danger ? 'grave' : '', body: `${q.lead ? `<p>${q.lead}</p>` : ''}<ul class="points">${q.lines.map(([i, t]) => `<li>${icon(i)}<span>${t}</span></li>`).join('')}</ul>${q.type ? `<label class="field"><span>Чтобы подтвердить, введите имя: <b>${esc(q.type)}</b></span><input type="text" data-must="${esc(q.type)}" autocomplete="off" spellcheck="false"></label>` : ''}${q.password ? '<label class="field"><span>Ваш пароль</span><input type="password" data-must="*" autocomplete="off"></label>' : ''}`,
      bar: `${btn('Отмена', 'close:', { more: 'autofocus' })}${btn(q.yes, `say:${q.done}`, { c: q.danger ? 'danger' : 'main', more: q.type ? 'aria-disabled="true" data-yes' : 'data-yes' })}` });
  },
  start(arg) { const [what, ...rest] = arg.split('/'), o = thing(rest.join('/')); home.tasks.unshift({ at: home.now, kind: o.kind, name: nameOf(o), what, who: 'Анна', s: 'busy', note: 'Только началось', v: .02 }); closeMenu(); draw(); say(`${what}: началось`); },
  stoptask(i) { const t = home.tasks[i], was = { ...t }; Object.assign(t, { s: 'ok', note: `Остановлено на ${Math.round(t.v * 100)} %` }); draw(); say(`${was.what}: остановлено`, () => { Object.assign(t, was); draw(); }); },
  power(arg) { const [to, id] = arg.split('/'), c = find(home, 'container', id), was = { ...c }; Object.assign(c, to === 'on' ? { s: 'ok', word: 'Работает', mem: .3, cpu: 1 } : { s: 'off', word: 'Выключен вами', mem: 0, cpu: 0 }); closeMenu(); draw(); say(`${c.name} ${to === 'on' ? 'запущен' : 'остановлен'}`, () => { Object.assign(c, was); draw(); }); },
  wake(id) { const s = serverBy(home, id), was = { ...s }; closeMenu(); close(); Object.assign(s, { s: 'busy', word: 'Включается, около минуты' }); draw(); say(`${s.name}: сигнал отправлен, включится за минуту`, () => { Object.assign(s, was); draw(); }); },
  fix(id) { const c = find(home, 'container', id); Object.assign(c, { s: 'ok', word: 'Работает', mem: .7, cpu: 2 }); const t = home.tasks.find((x) => x.s === 'bad' && x.name === c.name); if (t) Object.assign(t, { at: home.now, s: 'ok', note: 'Запущен, предел памяти 1 ГБ' }); closeMenu(); close(); draw(); say(`${c.name} запущен, память до 1 ГБ`); },
  update() { const was = home.update; home.update = null; closeMenu(); draw(); say(`Обновим ночью, в ${UPDATE_AT}`, () => { home.update = was; draw(); }); },
  swap(id) { startSwap(home, .01, id); settle(home); close(); draw(); say('Замена началась. Файлы доступны'); },
  sort: (a) => tableDo.sort(...a.split('/')), filter: (a) => tableDo.filter(...a.split('/')), unpick: () => { tableDo.clear(); picks(); },
  many(id) { const n = tableDo.picked(), x = actions(home, n[0]).flat().find((y) => y.id === id); tableDo.clear(); picks(); say(`${x.many}: ${n.length} ${plural(n.length, 'предмет', 'предмета', 'предметов')}`); },
};
function run(what, b) { if (!what) return; if (what[0] === '#') { closeMenu(); close(); location.hash = what; return; } const at = what.indexOf(':'), name = what.slice(0, at), f = screen?.on?.[name] || DO[name]; if (f) f(what.slice(at + 1), b, ctx); }
function dock(show) { const d = $('#dock'); d.hidden = !show; document.body.classList.toggle('docked', show); $('.job').setAttribute('aria-expanded', String(show)); if (!show && d.contains(document.activeElement)) $('.job').focus(); }
function picks() { $('.pickbar')?.remove(); const rows = tableDo.picked(); if (rows.length) $('.app').insertAdjacentHTML('beforeend', pickBar(home, rows)); }

addEventListener('click', (e) => {
  const tw = e.target.closest('.tw'); if (tw?.firstChild) { e.preventDefault(); toggle(tw.parentElement); return; }
  const h = e.target.closest('[data-hit]'); if (h) { pickHit(+h.dataset.hit); return; }
  const b = e.target.closest('[data-do],a[href^="#"]');
  if (b?.getAttribute('aria-disabled') === 'true') { e.preventDefault(); return; }
  if (b?.dataset.do) { e.preventDefault(); const own = b.getAttribute('aria-expanded') === 'true' && b.hasAttribute('aria-haspopup'); if (own) closeMenu(1); else { const inMenu = b.closest('.menu'); run(b.dataset.do, b); if (inMenu && inMenu.isConnected) closeMenu(); } return; }
  if (b) { closeMenu(); return; }
  if (e.target.id === 'finder' || (e.target.id === 'win' && !e.target.classList.contains('grave'))) { const r = e.target.getBoundingClientRect(); if (e.clientX < r.left || e.clientX > r.right || e.clientY < r.top || e.clientY > r.bottom) e.target.close(); return; }
  if (!e.target.closest('.menu')) closeMenu();
  if (!mem.get('pin', false) && !$('#dock').hidden && !e.target.closest('#dock,.job')) dock(false);
});
addEventListener('change', (e) => { const k = e.target.dataset?.pick; if (!k) return; const [id, what] = k.split('|'); tableDo.pick(id, what, e.target.checked); picks(); });
addEventListener('input', (e) => {
  if (e.target.closest('#finder')) { hit = 0; relook(); }
  if (e.target.dataset.must) { const w = $('#win'), ok = $$('[data-must]', w).every((i) => (i.dataset.must === '*' ? i.value : i.value === i.dataset.must)); $('[data-yes]', w).setAttribute('aria-disabled', String(!ok)); }
  if (e.target.matches('[data-tree-filter]')) { filterText = e.target.value.trim().toLowerCase(); const p = e.target.selectionStart, root = e.target.closest('[data-tree]'); root.innerHTML = tree(ctx.node); const i = $('[data-tree-filter]', root); i.focus(); i.setSelectionRange(p, p); }
});
addEventListener('contextmenu', (e) => { const r = e.target.closest('[data-obj]'); if (!r || e.shiftKey) return; e.preventDefault(); const o = thing(r.dataset.obj); if (o) { if (e.clientX || e.clientY) objMenu(o, { x: e.clientX, y: e.clientY }); else objMenu(o, e.target); } });
let typed = '', typedAt = 0;
addEventListener('keydown', (e) => {
  if ((e.ctrlKey || e.metaKey) && e.code === 'KeyK') { e.preventDefault(); DO.find(); return; }
  const inField = e.target.closest?.('input,textarea,select');
  if (e.key === '/' && !inField && !$('dialog[open]')) { e.preventDefault(); DO.find(); return; }
  if (e.target.closest?.('#finder')) { const step = { ArrowDown: 1, ArrowUp: -1 }[e.key]; if (step) { e.preventDefault(); hit = (hit + step + hits.length) % (hits.length || 1); relook(); } if (e.key === 'Enter') { e.preventDefault(); pickHit(hit); } return; }
  if (e.key === 'Escape') { if ($('.menu')) { e.preventDefault(); closeMenu(1); } else if (!$('dialog[open]') && !$('#dock').hidden) dock(false); return; }
  const m = e.target.closest?.('.menu'), step = { ArrowDown: 1, ArrowUp: -1 }[e.key];
  if (m) { if (e.key === 'Tab' && m.getAttribute('role') === 'menu') { closeMenu(1); e.preventDefault(); return; } if (step || e.key === 'Home' || e.key === 'End') { e.preventDefault(); const l = $$('a,button', m), i = l.indexOf(document.activeElement); l[e.key === 'Home' ? 0 : e.key === 'End' ? l.length - 1 : (i + step + l.length) % l.length].focus(); } return; }
  if (e.key === 'F10' && e.shiftKey) { const r = e.target.closest?.('[data-obj]'); if (r) { e.preventDefault(); objMenu(thing(r.dataset.obj), e.target); } return; }
  const a = e.target.closest?.('[role="treeitem"]'); if (!a || e.ctrlKey || e.metaKey || e.altKey) return;
  const l = $$('[role="treeitem"]', a.closest('.tree')), i = l.indexOf(a), to = (x) => { if (!x) return; l.forEach((y) => { y.tabIndex = -1; }); x.tabIndex = 0; x.focus(); };
  if (step) { e.preventDefault(); to(l[i + step]); } else if (e.key === 'Home') { e.preventDefault(); to(l[0]); } else if (e.key === 'End') { e.preventDefault(); to(l.at(-1)); }
  else if (e.key === 'ArrowRight') { e.preventDefault(); if (!toggle(a, true) && a.getAttribute('aria-expanded') === 'true') to(l[i + 1]); }
  else if (e.key === 'ArrowLeft') { e.preventDefault(); if (!toggle(a, false)) to(l.slice(0, i).reverse().find((x) => +x.ariaLevel < +a.ariaLevel)); }
  else if (e.key.length === 1 && e.key !== ' ') { typed = Date.now() - typedAt < 700 ? typed + e.key : e.key; typedAt = Date.now(); const t = typed.toLowerCase(); to([...l.slice(i + (typed.length > 1 ? 0 : 1)), ...l].find((x) => $('.name', x).textContent.toLowerCase().startsWith(t))); }
});
addEventListener('resize', () => closeMenu());
document.addEventListener('close', (e) => { if (e.target.id === 'win') winBack?.isConnected && winBack.focus(); }, true);

if (phone.matches && !mem.get('open', null)) opened.clear();
document.documentElement.dataset.rows = mem.get('rows', '');
document.body.innerHTML = shell(); addEventListener('hashchange', () => { closeMenu(); close(); tableDo.clear(); picks(); draw(); }); draw().then(() => { if (mem.get('pin', false) && !phone.matches) dock(true); });

/* ---- part "system": a handler of any screen from any window, and a look at a password ---- */
// own:<screen>/<handler>/<argument>   on{} of a screen works only while it is open; a window opened elsewhere uses this
DO.own = async (arg, b) => { const [id, name, ...rest] = arg.split('/'); (await get(id))?.on?.[name]?.(rest.join('/'), b, ctx); };
DO.peek = (_, b) => { const i = b.parentElement.querySelector('input'), on = i.type === 'password'; i.type = on ? 'text' : 'password'; b.setAttribute('aria-pressed', String(on)); };

/* ---- storage, files, people and copies: screens/_storage.js ---- */
import { join } from './screens/_storage.js';
join({ home, DO, menu, draw, say });

/* ---- part "system": the sheet of a screen comes after its first drawing, the jump to the tabs made without it is undone ---- */
document.addEventListener('load', (e) => { if (e.target.rel === 'stylesheet') scrollTo(0, 0); }, true);
// .head.over of a wide page came first for $('.over'), so closing a menu emptied the head of the page: the place of the menus goes first.
document.body.prepend($('body > .over'));
