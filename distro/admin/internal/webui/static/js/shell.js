// SPDX-License-Identifier: MPL-2.0
// The frame round every page: the tree, the line on top (where you are, "Create", notices, you),
// the corner of tasks, and on a phone the bar below. Built once per sign-in and language.

import { createItems, openActions } from './actions.js';
import { post } from './api.js';
import { button, field, linkButton, select, switchEl } from './controls.js';
import { createDock, syncServerWork } from './dock.js';
import { h, isPhone, keepFocus, phoneQuery, uid } from './dom.js';
import { LANGS, currentLang, num, t, tn, when } from './i18n.js';
import { findButton, findKeys } from './find.js';
import { icon, obj } from './icons.js';
import { fold } from './kit.js';
import { actRow, closeMenus, float, openMenu } from './menu.js';
import { noticeWords, troubleButtons, troubleWords } from './notices.js';
import { find, hostname, hrefOf, nameOf, refAt, refs, signOf } from './objects.js';
import { store } from './store.js';

import { createTree } from './tree.js';
import { membersOf } from './case.js';
import { pending } from './pages/address.js';
import { wifiUntil } from './pages/network-wifi.js';
import { placeGlyph, placeName } from './pages/files-api.js';

const LANG_NAMES = { ru: 'Русский', en: 'English', uk: 'Українська' };
const BLUR = 'kinolune-admin-no-blur';

/** The choice "without transparency": kept in this browser; on by itself on a weak computer. */
export function applyBlur() {
  const saved = localStorage.getItem(BLUR);
  document.documentElement.classList.toggle('no-blur', saved === null ? (navigator.hardwareConcurrency || 4) <= 2 : saved === '1');
}
export const langSelect = (onChange) => select({ options: LANGS.map((l) => ({ value: l, label: LANG_NAMES[l] })), value: currentLang(), testid: 'lang', onChange });

/* ---- where we are ---- */
const LISTS = { storage: 'group/pools', shares: 'group/shares', apps: 'group/containers', backups: 'group/backups', people: 'group/people', services: 'system/all', network: 'network/all', library: 'library/all' };
/** The way down to the page at `path`, without the page itself: [{ name, href }]. */
function wayTo(path) {
  const [first, second] = path.split('/');
  const ref = refAt(path);
  const steps = [];
  if (!['home', 'all', 'tasks', ''].includes(first)) steps.push('datacenter/all');
  if (!['home', 'all', 'tasks', 'people', 'node', 'setup', ''].includes(first)) steps.push('server/all');
  if (['catalog', 'build'].includes(first)) steps.push('group/containers');
  // Tabs of the system and of the network are the list itself.
  if (LISTS[first] && second && ref !== LISTS[first]) steps.push(LISTS[first]);
  if (ref?.startsWith('disk/')) {
    const pool = [...refs('pool'), ...refs('archive')].find((r) => membersOf(r).some((m) => m.ref === ref));
    if (pool) steps.push(pool);
  }
  // A page deeper than its object ("files of one version").
  if (ref && hrefOf(ref).slice(2) !== path && path.startsWith('backups/versions/')) steps.push(ref);
  const way = steps.map((r) => ({ name: nameOf(r), href: hrefOf(r) }));
  if (first === 'catalog' && second) way.push({ name: t('cat.title'), href: '#/catalog' });
  return way;
}

/* ---- notices ---- */
const hide = async (list) => { for (const n of list) await post(`/api/v1/notices/${encodeURIComponent(n.id)}/read`, undefined, { label: t('task.notice_read') }); await store.refresh(['notices']); };
function bellBody(close) {
  const hl = store.health;
  const calm = (store.data('notices')?.notices || []).filter((n) => !n.read && !['critical', 'warning'].includes(n.level));
  const row = (sign, level, title, text, at, acts, details) => h('li', obj(sign, level, 'x24'), h('span', h('b', title), h('small', [text, at].filter(Boolean).join(' ')),
    details ? fold(t('node.details'), h('code', details)) : null, h('span.go', acts)));
  return [
    h('h2', h('span', hl.troubles.length ? t('bell.attention') : t('notice.title'))),
    hl.troubles.length ? h('ul.news', hl.troubles.map((x) => {
      const w = troubleWords(x);
      return row(signOf(x.ref), x.level, w.title, w.text, w.at, [
        ...troubleButtons(x, { before: () => close(false) }),
        // What the server still sees is not hidden; a message that has been read is.
        x.item || !x.notices.length ? null : button({ label: t('notice.read'), small: true, testid: 'notice-read', onClick: async () => { await hide(x.notices); close(); } }),
      ], w.details);
    })) : calm.length ? null : h('p.none.mut', t('bell.none')),
    calm.length ? h('ul.news', calm.map((n) => { const w = noticeWords(n, store); return row('system', 'ok', h('span', w.title), w.body, when(n.last), button({ label: t('notice.read'), small: true, testid: 'notice-read', onClick: async () => { await hide([n]); close(); } }), w.details); })) : null,
  ];
}

/**
 * buildShell({ app, session, onLang, onLogout }) → the frame:
 *   main            <main>, for the router          tree     the tree, for the page "Everything"
 *   draw(path)      after a change of page          setName  the last crumb, from the page
 *   cleanup()       stops everything it started
 */
export function buildShell({ app, session, onLang, onLogout }) {
  const cleanups = [];
  let path = '';
  let name = '';
  const tree = createTree();
  /** Who is no administrator sees their places and nothing of the server. */
  const only = session.role === 'user';
  const mine = h('ul.mine');
  const dock = createDock();
  cleanups.push(dock.cleanup);

  const where = h('div.whereline');
  const pop = (at, build, opts) => { if (at.getAttribute('aria-expanded') === 'true') { closeMenus(); return; } const f = float(at, [], opts); f.el.append(...build((...a) => f.close(...a)).flat().filter(Boolean)); (f.el.querySelector('a, button, select') || f.el).focus({ focusVisible: false }); };
  const openCreate = (_, at) => {
    if (at.getAttribute('aria-expanded') === 'true') { closeMenus(); return; }
    openMenu(at, createItems().map((x) => ({ ...x, icon: undefined, onSelect: () => x.run?.() })), { title: t('create.title'), label: t('create.title') });
  };
  const create = button({ label: t('create.title'), icon: 'add', onClick: openCreate, testid: 'create', expanded: false });
  create.className = 'new';
  const bell = h('button.bell', { type: 'button', 'aria-haspopup': 'dialog', 'aria-expanded': 'false', 'data-testid': 'bell', onclick: () => pop(bell, bellBody, { label: t('notice.title'), cls: 'wide' }) });
  const letter = [...(session.user || '?')][0].toUpperCase();
  const me = h('button.me', { type: 'button', 'aria-haspopup': 'dialog', 'aria-expanded': 'false', 'aria-label': t('me.label', { name: session.user }), 'data-testid': 'user-menu', onclick: () => pop(me, meBody, { label: t('me.title'), cls: 'narrow' }) }, letter);
  function meBody(close) {
    const id = uid('blur');
    return [
      h('h2', h('span', session.user), h('small', only ? hostname() : t('nav.administrator'))),
      store.features.files && !only ? h('ul', h('li', actRow({ label: t('me.files'), icon: 'folder', href: '#/files' }, { onPick: () => close(false) }))) : null,
      store.features.users ? h('ul', h('li', actRow({ label: t('me.account'), icon: 'profile', href: `#/people/${encodeURIComponent(session.user)}` }, { onPick: () => close(false) }))) : null,
      h('ul', h('li.pad', field({ label: t('common.language'), control: langSelect((l) => { close(false); onLang(l); }) })),
        h('li.pad.tog', h('span', { id }, t('menu.reduce_transparency')), switchEl({ checked: document.documentElement.classList.contains('no-blur'), testid: 'no-blur', labelledby: id, onChange: (on) => { localStorage.setItem(BLUR, on ? '1' : '0'); applyBlur(); } }))),
      h('ul', only ? null : h('li', actRow({ label: t('menu.api'), icon: 'book', href: '/api/v1/openapi.yaml', external: true }, { onPick: () => close(false) })),
        h('li', actRow({ label: t('nav.logout'), icon: 'sign-out', testid: 'logout' }, { onPick: () => { close(false); onLogout(); } }))),
    ];
  }

  const rail = h('nav.rail', { 'aria-label': t('tree.label') }, h('a.logo', { href: '#/home' }, h('img', { src: '/static/icon.svg', alt: '', width: 26, height: 26 }), h('b', 'Kinolune'), ' OS'), h('div.scroll'), only ? null : h('div.foot', dock.corner));
  const lost = h('div.offline', { role: 'status', hidden: true });
  // A new address goes back by itself in a minute: every page says so, the page of the network has the buttons.
  const left = h('span', { role: 'timer', 'aria-live': 'off' });
  const trial = h('div.offline', { hidden: true, 'data-testid': 'address-trial' }, icon('info'), left, linkButton({ label: t('shell.trial_go'), href: '#/network', small: true }));
  let until = 0;
  let wifi = 0;
  function drawTrial() {
    const s = Math.ceil((Math.max(until, wifi) - Date.now()) / 1000);
    trial.hidden = s <= 0 || path.startsWith('network');
    if (!trial.hidden) left.textContent = wifi > until ? t('shell.trial_wifi', { n: num(s) }) : t('shell.trial', { n: num(s) });
  }
  if (!only) {
    cleanups.push(store.subscribe(['network'], (s) => { const c = s.data('network')?.address_change; until = pending(c) ? s.get('network').at + (c.expires_in || 0) * 1000 : 0; drawTrial(); }), store.subscribe(['wifi'], () => { wifi = wifiUntil(); drawTrial(); }));
    const tick = setInterval(drawTrial, 1000);
    cleanups.push(() => clearInterval(tick));
  }
  const main = h('main#main', { tabIndex: -1 });
  const skip = h('a.skip', { href: '#main', onclick: (ev) => { ev.preventDefault(); main.focus(); } }, t('shell.skip'));
  const tab = (to, ic, label) => h('a', { href: `#/${to}`, 'data-at': to }, ic, label);
  const plus = button({ label: t('create.title'), icon: 'add', iconOnly: true, onClick: openCreate, expanded: false });
  plus.className = 'glass plus';
  const low = h('nav.dockbar', { 'aria-label': t('shell.sections') }, h('div.glass', tab('home', icon('home'), t('shell.home')), tab('all', icon('list'), t('shell.all')), tab('tasks', dock.mini, t('task.title'))), plus);
  app.className = 'app';
  app.replaceChildren(skip, rail, h('header.top', where, only ? null : findButton(), h('div.caps.glass', only ? null : [create, bell], me)), lost, trial, main, ...(only ? [] : [dock.panel, low]), dock.live);

  // The tree is in the rail on a computer and on the page "Everything" on a phone, never twice.
  const place = () => { if (only) rail.querySelector('.scroll').append(mine); else if (!isPhone()) rail.querySelector('.scroll').append(tree.el); else if (path !== 'all') tree.el.remove(); };
  const onSize = () => { closeMenus(); dock.show(false); place(); };
  phoneQuery.addEventListener('change', onSize);
  cleanups.push(() => phoneQuery.removeEventListener('change', onSize));

  // The right click, the menu key and a long press: the same menu everywhere.
  const onMenu = (ev) => {
    const at = ev.target.closest?.('[data-obj]');
    if (!at || ev.shiftKey || ev.target.closest('input, textarea, select, .menu, dialog') || String(getSelection() || '').length) return;
    if (!find(at.dataset.obj)) return;
    ev.preventDefault();
    const r = ev.target.getBoundingClientRect();
    openActions(ev.clientX || ev.clientY ? { x: ev.clientX, y: ev.clientY } : { x: r.left + 12, y: r.bottom }, at.dataset.obj);
  };
  document.addEventListener('contextmenu', onMenu);
  cleanups.push(() => document.removeEventListener('contextmenu', onMenu));

  if (!only) cleanups.push(findKeys());

  function drawMine() {
    const at = path.split('/')[1];
    const list = (store.data('places')?.places || []).map((p) => h('li', h('a', { href: `#/files/${encodeURIComponent(p.id)}`, 'aria-current': at === encodeURIComponent(p.id) ? 'page' : null }, icon(placeGlyph(p) || 'folder'), h('span', placeName(p)))));
    keepFocus(mine, () => mine.replaceChildren(h('li', h('a', { href: '#/home', 'aria-current': ['home', 'files'].includes(path) ? 'page' : null }, icon('home'), h('span', t('files.title')))), ...list));
  }
  function drawWhere() {
    const way = !only ? wayTo(path) : path.startsWith('files/') ? [{ name: t('files.title'), href: '#/home' }] : [];
    const ref = refAt(path);
    const title = name || (ref ? nameOf(ref) : LISTS[path.split('/')[0]] ? nameOf(LISTS[path.split('/')[0]]) : hostname());
    const bare = ['home', 'all', 'tasks'].includes(path) || (only && path === 'files');
    // Up on a phone: a list leads to "Everything", an object to its list.
    const up = only ? { name: t('files.title'), href: '#/home' } : way.length > 2 || (way.length === 2 && path.startsWith('people/')) ? way.at(-1) : { name: t('shell.all'), href: '#/all' };
    const next = h('div', bare ? h('span.back.here', h('img', { src: '/static/icon.svg', alt: '', width: 26, height: 26 }), h('b', path === 'home' ? hostname() : title))
      : h('a.back', { href: up.href, 'data-testid': 'menu' }, icon('back'), h('span', up.name)),
    h('ol.crumbs', { 'aria-label': t('shell.where') }, way.map((x) => h('li', h('a', { href: x.href }, x.name), icon('chevron-right'))), h('li', h('span', { 'aria-current': 'page' }, title))));
    if (!where.firstChild?.isEqualNode(next)) where.replaceChildren(next);
    return title;
  }
  function drawBell() {
    const n = store.health.troubles.length;
    bell.replaceChildren(icon('notification'), n ? h('i', String(n)) : '');
    bell.setAttribute('aria-label', n ? tn('bell.label', n) : t('bell.label_none'));
  }
  function drawLost() {
    const off = store.health.offline;
    lost.hidden = !off;
    document.body.classList.toggle('no-link', off);
    if (off) lost.replaceChildren(icon('offline'), h('span', store.lastSeen ? t('shell.offline', { when: when(store.lastSeen) }) : t('shell.offline_new')));
  }
  const redraw = () => { if (only) drawMine(); else tree.draw(); drawWhere(); drawBell(); drawLost(); };
  cleanups.push(store.subscribe(['system', 'notices', 'services', 'disks', 'storage', 'network', 'sharing', 'backups', 'snapshots', 'apps', 'libraryStatus', 'users', 'places', 'update'], redraw, { frame: true }));
  cleanups.push(store.subscribe(['update', 'storage'], syncServerWork, { frame: true }));

  return {
    main, tree: tree.el,
    draw(next) {
      path = next;
      name = '';
      place();
      if (only) drawMine(); else tree.draw(path);
      drawWhere();
      drawTrial();
      const at = ['home', 'tasks'].includes(path) ? path : 'all';
      for (const a of low.querySelectorAll('a')) if (a.dataset.at === at) a.setAttribute('aria-current', 'page'); else a.removeAttribute('aria-current');
    },
    setName(text) { name = text; return drawWhere(); },
    title: drawWhere,
    cleanup() { for (const fn of cleanups) fn(); closeMenus(); },
  };
}
