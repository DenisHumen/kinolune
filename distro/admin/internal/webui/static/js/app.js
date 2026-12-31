// SPDX-License-Identifier: MPL-2.0
// Kinolune OS admin (DIST-014, rewritten for DIST-040): login, the persistent
// shell (header, resource tree, main, task dock), the hash router and the
// phone push pattern. Pages live in pages/*.js (route table: pages/index.js);
// shared pieces in ui.js and store.js. Contract: .shots/CONTRACT.md.

import { pending as addressPending } from './pages/address.js';
import { ApiError, detectFeatures, get, info, login, logout, onLoggedOut, session } from './api.js';
import { LANGS, currentLang, has, initI18n, langSaved, osFullName, setLang, t, tn } from './i18n.js';
import { buildLens } from './glass.js';
import { levels, store, worst } from './store.js';
import {
  button, driveName, closeAllDialogs, closeMenus, errText, errorBox, h, icon, isPhone, lamp, nav, phoneQuery, skeleton,
  spinner, sr, switchEl, taskLabel, tasks, time, uid, updErrText,
} from './ui.js';
import { REDIRECTS, match } from './pages/index.js';
import { sourceWord } from './pages/backups.js';

const app = document.getElementById('app');
const root = document.documentElement;
const state = { session: null, features: {}, info: {}, shell: null };
const LANG_NAMES = { ru: 'Русский', en: 'English', uk: 'Українська' };

// --- appearance: blur and refraction (spec §3.9) ---------------------------------------------

function applyGlass() {
  const saved = localStorage.getItem('kinolune-admin-no-blur');
  const noBlur = saved === null ? (navigator.hardwareConcurrency || 4) <= 2 : saved === '1';
  root.classList.toggle('no-blur', noBlur);
  const mq = (q) => matchMedia(q).matches;
  const refract = !noBlur && Boolean(navigator.userAgentData) && CSS.supports('backdrop-filter', 'url(#a)')
    && !mq('(prefers-reduced-motion: reduce)') && !mq('(prefers-reduced-transparency: reduce)') && !mq('(prefers-contrast: more)');
  root.classList.toggle('lg-refract', refract);
}
applyGlass();

function langSelect(testid = 'lang', ghost = false) {
  const sel = h('select', { 'aria-label': t('common.language'), 'data-testid': testid, class: ghost ? 'ghost' : null },
    LANGS.map((l) => h('option', { value: l, selected: l === currentLang(), lang: l }, LANG_NAMES[l])));
  sel.addEventListener('change', async () => {
    await setLang(sel.value);
    // The whole shell is rebuilt in the new language: focus goes back to the user menu.
    if (state.session) { nav.focus = '[data-testid="user-menu"]'; buildShell(); route(); } else renderLogin();
  });
  return sel;
}

// --- login (spec §4.1) -----------------------------------------------------------------------

function renderLogin(message) {
  closeAllDialogs();
  closeMenus();
  teardownShell();
  app.className = 'app bare';
  document.title = 'Kinolune OS';
  const user = h('input', { id: 'login-user', name: 'username', autocomplete: 'username', required: true, autocapitalize: 'none', spellcheck: 'false', 'data-testid': 'login-user' });
  const pass = h('input', { id: 'login-pass', name: 'password', type: 'password', autocomplete: 'current-password', required: true, 'data-testid': 'login-password' });
  const err = h('div.login-error', { role: 'alert', 'data-testid': 'login-error', hidden: !message }, message || '');
  const btn = button({ label: t('login.submit'), kind: 'primary', type: 'submit', testid: 'login-submit' });
  const form = h('form.login-card', { 'aria-labelledby': 'login-title', novalidate: true },
    h('div.login-head', icon('mark', 'brand-mark'),
      h('div.login-title', h('h1#login-title', 'Kinolune OS'), state.info.hostname ? h('span.login-host', state.info.hostname) : null),
      langSelect('lang', true)),
    h('p.caption', t('login.hint')),
    h('div.field', h('label', { for: 'login-user' }, t('login.username')), user),
    h('div.field', h('label', { for: 'login-pass' }, t('login.password')), pass),
    btn,
    err);
  form.addEventListener('submit', async (ev) => {
    ev.preventDefault();
    if (btn.getAttribute('aria-busy') === 'true') return;
    if (!user.value.trim()) { user.focus(); return; }
    btn.disabled = true;
    btn.setAttribute('aria-busy', 'true');
    err.hidden = true;
    try {
      state.session = await login(user.value.trim(), pass.value);
      await start();
    } catch (e) {
      let text;
      if (e instanceof ApiError && e.status === 401) text = t('err.invalid_credentials');
      else if (e instanceof ApiError && (e.status === 403 || e.code === 'not_admin')) text = t('err.not_admin');
      else if (e instanceof ApiError && (e.code === 'network' || e.code === 'timeout')) text = t('err.network');
      else text = errText(e);
      err.textContent = text;
      err.hidden = false;
      pass.select();
    } finally {
      if (btn.isConnected) { btn.disabled = false; btn.removeAttribute('aria-busy'); }
    }
  });
  app.replaceChildren(h('main.login-page', form));
  user.focus();
}

// --- the shell (built once per session and language) -----------------------------------------

const TREE_OPEN_KEY = 'tree.open';
const treeOpen = (() => { try { return JSON.parse(localStorage.getItem(TREE_OPEN_KEY) || '{}') || {}; } catch { return {}; } })();
const DEFAULT_OPEN = { storage: true, 'storage/drives': true };
const isOpen = (route) => (route in treeOpen ? treeOpen[route] : Boolean(DEFAULT_OPEN[route]));
const setOpen = (route, v) => { treeOpen[route] = v; localStorage.setItem(TREE_OPEN_KEY, JSON.stringify(treeOpen)); };

function teardownShell() {
  if (!state.shell) return;
  for (const fn of state.shell.cleanups) fn();
  state.shell = null;
  cleanupRoute();
}

function buildShell() {
  const prev = state.shell;
  if (prev) for (const fn of prev.cleanups) fn();
  const sh = {
    cleanups: [], crumbs: null, title: null, tabTitle: null, objTitle: null, treeKey: '', selected: '', focusRoute: '',
    dockOpen: sessionStorage.getItem('dock.open') === '1',
  };
  state.shell = sh;
  app.className = 'app';

  // Header.
  sh.back = h('button.back', { type: 'button', 'aria-label': t('shell.back'), 'data-testid': 'menu', onclick: goBack }, icon('chevron-left'), h('span.back-dot'));
  sh.brand = h('a.brand', { href: '#/node' }, icon('mark', 'brand-mark'), h('span.brand-text', 'Kinolune OS'));
  sh.crumbs = h('nav.crumbs', { 'aria-label': t('shell.where') });
  sh.phoneTitle = h('span.head-title');
  sh.pill = h('button.pill', { type: 'button', 'data-testid': 'status-pill', onclick: () => { nav.focus = '[data-anchor="notices"]'; go('#/node'); } });
  sh.taskBtn = h('button.tasks-btn', { type: 'button', hidden: true, 'data-testid': 'tasks-running', onclick: () => setDock(true) });
  sh.user = userMenu();
  sh.cleanups.push(sh.user.cleanup);
  sh.head = h('header.head.glass', { id: 'head' },
    h('div.head-brand', sh.back, sh.brand),
    sh.crumbs, sh.phoneTitle,
    h('div.head-tools', sh.pill, sh.taskBtn, sh.user));
  sh.cleanups.push(buildLens(sh.head, 'lg-head', 14));

  // Tree.
  sh.treeList = h('ul.tree-list', { role: 'tree', 'aria-label': t('tree.label') });
  // The phone's first screen is the tree: it gets the view's one H1 (visually hidden).
  sh.treeH1 = h('h1.tree-h1', { tabIndex: -1 });
  sh.tree = h('nav.tree', { 'aria-label': t('tree.label') }, sh.treeH1, sh.treeList);
  sh.treeList.addEventListener('keydown', onTreeKey);
  sh.treeList.addEventListener('click', onTreeClick);
  sh.treeList.addEventListener('focusin', (ev) => {
    const li = ev.target.closest('[role=treeitem]');
    if (li) { sh.focusRoute = li.dataset.route; setRoving(li); }
  });

  // Main.
  sh.main = h('main.main', { id: 'main', tabIndex: -1 });

  // Dock.
  sh.dock = buildDock(sh);

  const skip = h('a.skip', { href: '#main', onclick: (e) => { e.preventDefault(); sh.main.focus(); } }, t('shell.skip'));
  sh.skip = skip;
  app.replaceChildren(skip, sh.head, sh.tree, sh.main, sh.dock.el);
  dockModal();

  sh.cleanups.push(store.subscribe(['system', 'notices', 'services', 'disks', 'storage', 'network', 'sharing', 'connections', 'backups', 'snapshots'], () => { renderTree(); renderHeader(); }));
  sh.cleanups.push(store.subscribe(['update', 'storage'], syncSyntheticTasks));
  // Whoever logs in while a new address waits for its confirmation came for it.
  let first = !prev;
  sh.cleanups.push(store.subscribe(['network'], (s) => {
    const net = s.data('network');
    if (!net || !first) return;
    first = false;
    if (addressPending(net.address_change) && !location.hash.startsWith('#/network')) go('#/network');
  }));
  sh.cleanups.push(tasks.subscribe(() => renderDock()));
  renderDock();
  const onPhone = () => { dockModal(); route(); };
  phoneQuery.addEventListener('change', onPhone);
  sh.cleanups.push(() => phoneQuery.removeEventListener('change', onPhone));
  tasks.setContext({ user: state.session.user });
}

function userMenu() {
  const name = state.session.user || '?';
  const details = h('details.user-menu');
  const noBlur = root.classList.contains('no-blur');
  const tid = uid('ub');
  const menu = h('div.menu.glass.dense.user-pop',
    h('div.menu-head', h('span.menu-name', name), h('span.menu-sub', t('nav.administrator'))),
    h('div.menu-row', h('span', { id: tid }, t('menu.reduce_transparency')), switchEl({
      checked: noBlur, testid: 'no-blur', labelledby: tid,
      onChange: (on) => { localStorage.setItem('kinolune-admin-no-blur', on ? '1' : '0'); applyGlass(); },
    })),
    h('label.menu-row', h('span', t('common.language')), langSelect('lang')),
    h('a.menu-item', { href: '/api/v1/openapi.yaml', target: '_blank', rel: 'noopener' }, icon('book'), h('span', t('menu.api'))),
    h('div.sep', { role: 'separator' }),
    h('button.menu-item', { type: 'button', 'data-testid': 'logout', onclick: async () => { await logout(); state.session = null; store.stop(); renderLogin(); } }, icon('logout'), h('span', t('nav.logout'))));
  const summary = h('summary', { 'data-testid': 'user-menu' },
    h('span.avatar', { 'aria-hidden': 'true' }, name.slice(0, 1).toUpperCase()), h('span.who', name), sr(t('menu.account')), icon('chevron-down', 'trail'));
  details.append(summary, menu);
  const close = (refocus) => { if (!details.open) return; details.open = false; if (refocus) summary.focus(); };
  details.addEventListener('keydown', (ev) => { if (ev.key === 'Escape') { ev.preventDefault(); close(true); } });
  const onDown = (ev) => { if (!details.contains(ev.target)) close(false); };
  document.addEventListener('pointerdown', onDown, true);
  details.closeMenu = close;
  details.cleanup = () => document.removeEventListener('pointerdown', onDown, true);
  return details;
}

// --- tree model (spec §3.3) ------------------------------------------------------------------

const svcTitle = (name) => (has(`svc.name.${name}`) ? t(`svc.name.${name}`) : name);
const shareTitle = (name) => (has(`share.name.${name}`) ? t(`share.name.${name}`) : name);
const enc = encodeURIComponent;

function treeModel() {
  const d = (k) => store.data(k);
  const health = store.health;
  const sys = d('system') || {};
  const host = sys.hostname || state.info.hostname || 'Kinolune OS';
  const pools = (d('storage') && d('storage').pools) || [];
  const archives = (d('storage') && d('storage').archives) || [];
  const drives = (d('disks') && d('disks').drives) || [];
  const svcs = (d('services') && d('services').services) || [];
  const net = d('network');
  const devs = ((net && net.devices) || []).filter((x) => x.type !== 'loopback');
  const items = [];
  // Everything that needs attention, from the one rollup (store.health) the
  // header pill ("3 problems, 2 warnings") and the Summary health strip use.
  const problems = health.problems.length;
  items.push({ route: 'node', label: host, level: health.level, meta: problems ? String(problems) : '', metaLevel: problems ? health.level : '' });

  const driveItems = drives.map((x) => {
    const tc = x.health && x.health.temperature_c;
    return { route: `storage/drive/${enc(x.id)}`, label: driveName(x), level: levels.drive(x), meta: tc > 0 ? `${Math.round(tc)} °C` : '—' };
  });
  const driveLevel = drives.length ? worst(...drives.map(levels.drive).map((l) => (l === 'unknown' ? 'ok' : l))) : (store.get('disks').error ? 'unknown' : 'ok');
  const poolItems = pools.map((p) => ({ route: `storage/pool/${enc(p.name)}`, label: p.title || p.name, level: levels.pool(p), meta: p.free ? fmtBytes(p.free) : '' }))
    .concat(archives.map((a) => ({ route: `storage/archive/${enc(a.name)}`, label: a.title || a.name, level: levels.archive(a), meta: a.free ? fmtBytes(a.free) : '' })));
  items.push({
    route: 'storage', label: t('tree.storage'), level: store.get('storage').data || store.get('disks').data ? worst(driveLevel, ...poolItems.map((x) => x.level)) : 'unknown', meta: String(poolItems.length),
    children: [...poolItems, { route: 'storage/drives', label: t('tree.drives'), level: driveLevel, meta: String(drives.length), children: driveItems }],
  });

  if (state.features.sharing) {
    const sh = d('sharing');
    const smb = svcs.find((u) => u.name === 'smb.service');
    const shares = (sh && sh.shares) || [];
    items.push({
      route: 'shares', label: t('tree.shares'), level: smb ? (smb.active_state === 'active' ? 'ok' : smb.active_state === 'failed' ? 'bad' : 'off') : (sh ? 'ok' : 'unknown'), meta: String(shares.length),
      children: [
        ...shares.map((s) => ({ route: `shares/${enc(s.name)}`, label: shareTitle(s.name), meta: s.name === 'Media' && sh.media_guest_read ? t('tree.guest') : '' })),
        // The server drops TimeMachine from its list while it is off; keep it reachable to turn it back on.
        ...(sh && !shares.some((s) => s.name === 'TimeMachine') ? [{ route: 'shares/TimeMachine', label: shareTitle('TimeMachine'), meta: t('share.access.off') }] : []),
      ],
    });
  }

  if (state.features.backups) {
    const bk = d('backups');
    const targets = (bk && bk.targets) || [];
    const subs = (d('snapshots') && d('snapshots').subvolumes) || [];
    items.push({
      route: 'backups', label: t('tree.backups'), level: targets.length || subs.length ? worst(...targets.map(levels.backup), ...subs.map(levels.versions)) : bk ? 'off' : 'unknown', meta: String(targets.length),
      children: [
        ...targets.map((b) => ({ route: `backups/to/${enc(b.id)}`, label: b.name, level: levels.backup(b), meta: b.status.running && b.status.percent ? `${Math.round(b.status.percent * 100)} %` : '' })),
        ...subs.map((s) => ({ route: `backups/versions/${enc(s.pool)}/${enc(s.subvolume)}`, label: sourceWord(`${s.pool}/${s.subvolume}`), level: levels.versions(s), meta: String(s.snapshots.length) })),
      ],
    });
  }

  const failed = svcs.filter((u) => u.active_state === 'failed').length;
  items.push({
    route: 'services', label: t('tree.services'), level: store.get('services').data ? (failed ? 'bad' : 'ok') : 'unknown',
    meta: failed ? tn('tree.failed_n', failed) : String(svcs.length), metaLevel: failed ? 'bad' : '',
    children: [...svcs].sort((a, b) => svcTitle(a.name).localeCompare(svcTitle(b.name), currentLang()))
      .map((u) => ({ route: `services/${enc(u.name)}`, label: svcTitle(u.name), level: levels.service(u) })),
  });

  items.push({
    route: 'network', label: t('tree.network'), level: net ? levels.connectivity(net) : 'unknown', meta: String(devs.length),
    children: devs.map((x) => ({ route: `network/${enc(x.interface)}`, label: x.interface, level: levels.device(x), meta: ((x.ipv4 || [])[0] || '—').replace(/\/\d+$/, '') })),
  });
  return items;
}

function fmtBytes(n) {
  // Short form for the tree meta: "1.2 TB".
  const u = [t('unit.b'), t('unit.kb'), t('unit.mb'), t('unit.gb'), t('unit.tb')];
  let i = 0;
  while (n >= 1000 && i < u.length - 1) { n /= 1000; i++; }
  return `${new Intl.NumberFormat(currentLang(), { maximumFractionDigits: n < 10 && i ? 1 : 0 }).format(n)} ${u[i]}`;
}

function flatten(items, parent = null, out = []) {
  for (const it of items) {
    it.parent = parent;
    out.push(it);
    if (it.children) flatten(it.children, it, out);
  }
  return out;
}

/** The deepest tree item whose route is a prefix (by segments) of `path`. */
function selectedFor(model, path) {
  let best = null;
  for (const it of flatten(model)) {
    if (path === it.route || path.startsWith(`${it.route}/`)) {
      if (!best || it.route.length > best.route.length) best = it;
    }
  }
  return best;
}

function renderTree() {
  const sh = state.shell;
  if (!sh) return;
  const model = treeModel();
  const sel = selectedFor(model, currentPath());
  // Ancestors of a newly selected object open (once per selection, so the user
  // can still collapse them); a group holding a bad item opens until the user
  // has opened or closed it themselves.
  const selRoute = sel ? sel.route : '';
  if (selRoute !== sh.openedFor) {
    sh.openedFor = selRoute;
    for (let p = sel && sel.parent; p; p = p.parent) if (!isOpen(p.route)) setOpen(p.route, true);
  }
  const flat = flatten(model);
  const forced = new Set();
  for (const it of flat) {
    if (it.level === 'bad' && it.parent) for (let p = it.parent; p; p = p.parent) if (!(p.route in treeOpen)) forced.add(p.route);
  }
  const strip = (x) => ({ r: x.route, l: x.label, v: x.level, m: x.meta, ml: x.metaLevel, c: x.children && x.children.map(strip) });
  const key = JSON.stringify([model.map(strip), sel && sel.route, treeOpen, [...forced], currentLang()]);
  sh.selected = sel ? sel.route : '';
  if (key === sh.treeKey) return;
  sh.treeKey = key;
  const hadFocus = sh.treeList.contains(document.activeElement);
  const roving = sh.focusRoute && flat.some((x) => x.route === sh.focusRoute) ? sh.focusRoute : (sel ? sel.route : 'node');
  const row = (it, level) => {
    const open = it.children ? (isOpen(it.route) || forced.has(it.route)) : null;
    const li = h('li', {
      role: 'treeitem', 'aria-level': level, 'aria-expanded': it.children ? String(open) : null,
      'aria-selected': String(sel === it), 'aria-current': sel === it ? 'page' : null,
      tabIndex: it.route === roving ? 0 : -1, 'data-route': it.route, 'data-testid': `tree-${it.route.replace(/\//g, '-')}`,
      class: `ti lv${level}`,
    },
    h('div.ti-row',
      h('span.twist', it.children ? icon('chevron-right') : null),
      h('span.dotbox', it.level ? lamp(it.level) : null),
      h('span.ti-label', it.label),
      it.meta ? h(`span.ti-meta${it.metaLevel ? `.${it.metaLevel}` : ''}`, it.meta) : null,
      h('span.push', icon('chevron-right'))));
    // The state of the lamp for screen readers, next to the name.
    if (it.level && it.level !== 'ok') li.setAttribute('aria-label', `${it.label}, ${t(`level.${it.level}`)}${it.meta ? `, ${it.meta}` : ''}`);
    if (it.children && open) li.append(h('ul', { role: 'group' }, it.children.map((c) => row(c, level + 1))));
    return li;
  };
  sh.treeList.replaceChildren(...model.map((it) => row(it, 1)));
  if (hadFocus) {
    const li = sh.treeList.querySelector(`[data-route="${CSS.escape(roving)}"]`) || sh.treeList.querySelector('[tabindex="0"]');
    if (li) li.focus({ preventScroll: true });
  }
}

function setRoving(li) {
  for (const x of state.shell.treeList.querySelectorAll('[role=treeitem][tabindex="0"]')) if (x !== li) x.tabIndex = -1;
  li.tabIndex = 0;
}

const visibleItems = () => [...state.shell.treeList.querySelectorAll('[role=treeitem]')];

function activate(li) {
  state.shell.fromTree = true;
  const hash = `#/${li.dataset.route}`;
  if (location.hash === hash) route(); else location.hash = hash;
}

/** Opens or closes a group; returns whether it now is in the wanted state. */
function toggle(li, open) {
  const r = li.dataset.route;
  const cur = li.getAttribute('aria-expanded') === 'true';
  const want = open === undefined ? !cur : open;
  if (want === cur) return true;
  setOpen(r, want);
  state.shell.focusRoute = r;
  state.shell.treeKey = '';
  const had = state.shell.treeList.contains(document.activeElement);
  renderTree();
  const now = state.shell.treeList.querySelector(`[data-route="${CSS.escape(r)}"]`);
  if (had && now) now.focus();
  return Boolean(now) && (now.getAttribute('aria-expanded') === 'true') === want;
}

function onTreeClick(ev) {
  const li = ev.target.closest('[role=treeitem]');
  if (!li) return;
  ev.stopPropagation();
  if (ev.target.closest('.twist') && li.hasAttribute('aria-expanded')) { toggle(li); return; }
  if (ev.target.closest('.ti-row')) activate(li);
}

let typeBuf = '';
let typeTimer = 0;
function onTreeKey(ev) {
  const li = ev.target.closest('[role=treeitem]');
  if (!li || ev.altKey || ev.ctrlKey || ev.metaKey) return;
  const items = visibleItems();
  const i = items.indexOf(li);
  const focus = (x) => { if (x) { setRoving(x); x.focus(); } };
  const expandable = li.hasAttribute('aria-expanded');
  const open = li.getAttribute('aria-expanded') === 'true';
  switch (ev.key) {
    case 'ArrowDown': focus(items[i + 1]); break;
    case 'ArrowUp': focus(items[i - 1]); break;
    case 'Home': focus(items[0]); break;
    case 'End': focus(items[items.length - 1]); break;
    case 'ArrowRight':
      if (expandable && !open) toggle(li, true);
      else if (expandable) focus(li.querySelector('[role=treeitem]'));
      break;
    case 'ArrowLeft':
      if (expandable && open && toggle(li, false)) break;
      focus(state.shell.treeList.querySelector(`[data-route="${CSS.escape(li.dataset.route)}"]`)?.parentElement.closest('[role=treeitem]'));
      break;
    case 'Enter': case ' ': activate(li); break;
    default:
      if (ev.key.length === 1 && /\S/.test(ev.key)) {
        clearTimeout(typeTimer);
        typeBuf += ev.key.toLowerCase();
        typeTimer = setTimeout(() => { typeBuf = ''; }, 700);
        const label = (x) => x.querySelector('.ti-label').textContent.toLowerCase();
        const order = [...items.slice(i + (typeBuf.length === 1 ? 1 : 0)), ...items.slice(0, i + 1)];
        focus(order.find((x) => label(x).startsWith(typeBuf)));
        break;
      }
      return;
  }
  ev.preventDefault();
}

// --- header ----------------------------------------------------------------------------------

function renderHeader() {
  const sh = state.shell;
  if (!sh) return;
  const hl = store.health;
  // Both levels are named, so the pill adds up to what the tree and the health strip count.
  const text = hl.bad && hl.warn ? `${tn('status.bad_n', hl.bad)}, ${tn('status.warn_n', hl.warn)}`
    : hl.bad ? tn('status.bad_n', hl.bad) : hl.warn ? tn('status.warn_n', hl.warn)
      : hl.level === 'unknown' ? t('status.unknown') : t('status.ok');
  sh.pill.replaceChildren(lamp(hl.level), h('span.pill-text', text));
  sh.pill.dataset.level = hl.level;
  sh.back.dataset.level = hl.level;
  // The back button's dot is colour only: its name carries the same status.
  sh.back.setAttribute('aria-label', hl.level === 'bad' || hl.level === 'warn' ? `${t('shell.back')}, ${text}` : t('shell.back'));
  renderCrumbs();
}

function renderCrumbs() {
  const sh = state.shell;
  if (!sh) return;
  const model = treeModel();
  const sel = selectedFor(model, currentPath());
  const host = model[0].label;
  const trail = [];
  if (sel) for (let p = sel; p; p = p.parent) trail.unshift({ label: p.label, href: `#/${p.route}` });
  if (!trail.length || trail[0].href !== '#/node') trail.unshift({ label: host, href: '#/node' });
  // An object the tree does not list (yet): its own crumb after the group.
  if (sh.objTitle && sh.objTitle !== trail[trail.length - 1].label && currentObjectPath() !== (sel ? sel.route : '')) {
    trail.push({ label: sh.objTitle, href: `#/${currentObjectPath()}` });
  }
  if (sh.tabTitle) trail.push({ label: sh.tabTitle });
  const nodes = [];
  trail.forEach((c, i) => {
    if (i) nodes.push(icon('chevron-right', 'crumb-sep'));
    const last = i === trail.length - 1;
    nodes.push(last ? h('span.crumb', { 'aria-current': 'page' }, c.label) : h('a.crumb', { href: c.href }, c.label));
  });
  sh.crumbs.replaceChildren(...nodes);
  const name = sh.objTitle || (sel ? sel.label : host);
  sh.phoneTitle.textContent = name;
  const title = `${name}${sh.tabTitle ? ` · ${sh.tabTitle}` : ''} — ${host}`;
  document.title = title;
  return title;
}

function goBack() {
  const model = treeModel();
  const path = currentPath();
  const sel = selectedFor(model, path);
  // Up one level: from a tab to its object, from an object to its group, from a group to the tree.
  const obj = currentObjectPath();
  if (sel && path !== sel.route && obj !== path) { go(`#/${obj}`); return; }
  if (sel && sel.parent) { go(`#/${sel.parent.route}`); return; }
  go('#/');
}

// --- task dock (spec §3.6) --------------------------------------------------------------------

function buildDock(sh) {
  const d = {};
  d.bar = h('button.dock-bar', { type: 'button', 'aria-controls': 'dock-log', 'aria-expanded': String(sh.dockOpen), 'data-testid': 'dock-toggle', onclick: () => setDock(!state.shell.dockOpen) });
  d.grip = h('div.dock-grip', { role: 'separator', 'aria-orientation': 'horizontal', 'aria-label': t('task.resize'), tabIndex: 0 });
  d.tbody = h('tbody');
  d.detail = h('aside.dock-detail', { hidden: true, 'aria-label': t('task.details') });
  d.table = h('table.table.dock-table',
    h('thead', h('tr', ['task.col_start', 'task.col_end', 'task.col_node', 'task.col_user', 'task.col_desc', 'task.col_status'].map((k, i) => h('th', { class: i < 2 ? 'time' : (i === 2 || i === 3 ? 'opt' : null) }, t(k))))),
    d.tbody);
  d.empty = h('p.dock-empty', t('task.none_long'));
  d.log = h('div.dock-log#dock-log', { hidden: !sh.dockOpen },
    h('div.dock-split', h('div.dock-scroll', { tabIndex: 0, role: 'region', 'aria-label': t('task.title') }, d.table, d.empty), d.detail),
    h('p.caption.dock-foot', t('task.local_only')));
  d.live = h('div#dock-live.sr-only', { role: 'status' });
  d.el = h('section.dock', { 'aria-label': t('task.title') }, d.grip, d.bar, d.log, d.live);
  // Escape closes the phone's full-screen log (on wider screens the dock is part of the page).
  d.el.addEventListener('keydown', (ev) => {
    if (ev.key === 'Escape' && state.shell && state.shell.dockOpen && isPhone()) { ev.preventDefault(); setDock(false); }
  });
  d.prev = new Map(tasks.list().map((x) => [x.id, x.state]));
  d.picked = null;
  // Resizing by the top edge (pointer or Up/Down on the grip).
  const setH = (px) => {
    const hpx = Math.round(Math.max(120, Math.min(window.innerHeight * 0.5, px)));
    localStorage.setItem('dock.h', String(hpx));
    root.style.setProperty('--dock-open', `${hpx}px`);
  };
  const saved = Number(localStorage.getItem('dock.h'));
  if (saved) root.style.setProperty('--dock-open', `${Math.max(120, saved)}px`);
  d.grip.addEventListener('pointerdown', (ev) => {
    if (!state.shell.dockOpen) return;
    ev.preventDefault();
    d.grip.setPointerCapture(ev.pointerId);
    app.classList.add('dock-resizing');
    const move = (e) => setH(window.innerHeight - e.clientY);
    const up = () => { app.classList.remove('dock-resizing'); d.grip.removeEventListener('pointermove', move); d.grip.removeEventListener('pointerup', up); };
    d.grip.addEventListener('pointermove', move);
    d.grip.addEventListener('pointerup', up);
  });
  d.grip.addEventListener('keydown', (ev) => {
    if (ev.key !== 'ArrowUp' && ev.key !== 'ArrowDown') return;
    ev.preventDefault();
    if (!state.shell.dockOpen) setDock(true);
    const cur = d.el.getBoundingClientRect().height;
    setH(cur + (ev.key === 'ArrowUp' ? 24 : -24));
  });
  app.classList.toggle('dock-open', sh.dockOpen);
  return d;
}

function setDock(open) {
  const sh = state.shell;
  if (!sh) return;
  const was = sh.dockOpen;
  if (open && !was) sh.dockBack = document.activeElement;
  sh.dockOpen = open;
  sessionStorage.setItem('dock.open', open ? '1' : '0');
  app.classList.toggle('dock-open', open);
  sh.dock.bar.setAttribute('aria-expanded', String(open));
  sh.dock.log.hidden = !open;
  dockModal();
  if (open && isPhone()) sh.dock.bar.focus();
  if (!open && was && isPhone()) {
    const back = sh.dockBack;
    sh.dockBack = null;
    if (back && back.isConnected && back !== document.body) back.focus({ preventScroll: true });
    else sh.dock.bar.focus();
  }
}

/** On phones the open dock is a full-screen sheet: the page behind it is inert. */
function dockModal() {
  const sh = state.shell;
  if (!sh) return;
  const modal = sh.dockOpen && isPhone();
  for (const el of [sh.head, sh.tree, sh.main, sh.skip]) if (el) el.inert = modal;
}

function taskStatus(x) {
  if (x.state === 'running') {
    const pct = Number.isFinite(x.progress) ? ` ${Math.round(x.progress * 100)} %` : '';
    return h('span.status', spinner(), h('span', `${t('task.running')}${pct}`));
  }
  if (x.state === 'ok') return h('span.status', lamp('ok'), h('span', t('task.ok')));
  return h('span.status', lamp('bad'), h('span', `${t('task.failed')}${x.error ? `: ${x.error}` : ''}`));
}

function renderDock() {
  const sh = state.shell;
  if (!sh) return;
  const d = sh.dock;
  const list = tasks.list();
  const running = list.filter((x) => x.state === 'running');
  const last = running[0] || list[0];
  d.bar.replaceChildren(...[h('b', t('task.title')),
    last ? h('span.dock-last', `${taskLabel(last)} — ${last.state === 'running' ? t('task.running') + (Number.isFinite(last.progress) ? ` ${Math.round(last.progress * 100)} %` : '') : t(`task.${last.state}`)}`) : h('span.dock-last'),
    running.length ? h('span.dock-count', spinner(), String(running.length)) : null,
    icon('chevron-up', 'dock-chev')].filter(Boolean));
  sh.taskBtn.hidden = !running.length;
  sh.taskBtn.setAttribute('aria-label', tn('task.running_n', running.length));
  sh.taskBtn.replaceChildren(spinner(), h('span', String(running.length)));
  d.empty.hidden = list.length > 0;
  d.table.hidden = !list.length;
  d.tbody.replaceChildren(...list.map((x) => {
    const pick = h('button.linkish', { type: 'button', 'aria-pressed': String(d.picked === x.id), onclick: () => { d.picked = d.picked === x.id ? null : x.id; renderDock(); } }, taskLabel(x));
    return h(`tr${d.picked === x.id ? '.picked' : ''}`,
      h('td.time', time(x.start, { seconds: true })), h('td.time', x.end ? time(x.end, { seconds: true }) : '—'),
      h('td.opt', x.node || '—'), h('td.opt', x.user || '—'), h('td.desc', pick), h('td', taskStatus(x)));
  }));
  const p = list.find((x) => x.id === d.picked);
  d.detail.hidden = !p;
  if (p) {
    d.detail.replaceChildren(h('h2', taskLabel(p)), h('dl.kv',
      [[t('task.d_method'), p.method || '—'], [t('task.d_path'), p.path || '—', true], [t('task.d_status'), p.status ? String(p.status) : '—'],
        [t('task.d_code'), p.code || '—', true], [t('task.d_message'), p.error || '—']]
        .map(([k, v, mono]) => h('div.kv-row', h('dt', k), h(`dd${mono ? '.mono' : ''}`, { title: mono && v !== '—' ? v : null }, v)))));
  }
  // Announce transitions only (running → done / failed).
  for (const x of list) {
    const was = d.prev.get(x.id);
    if (was === 'running' && x.state !== 'running') d.live.textContent = `${taskLabel(x)}: ${x.state === 'ok' ? t('task.ok') : t('task.failed')}`;
  }
  d.prev = new Map(list.map((x) => [x.id, x.state]));
}

/** The update agent's operation seen last (kind, start in ms): its end is judged by last_error. */
let lastUpdOp = null;

/** Rows for work the server runs on its own: the update agent and pool rebuilds. */
function syncSyntheticTasks() {
  const upd = store.data('update');
  const op = upd && upd.operation;
  if (op) {
    const v = osFullName(upd.available && upd.available.version);
    const prog = Number(op.progress);
    lastUpdOp = { kind: op.kind, at: Date.parse(op.started_at) || Date.now() };
    tasks.upsert('sys-update', { label: t(`task.op.${op.kind}`, { v }), progress: Number.isFinite(prog) ? (prog > 1 ? prog / 100 : prog) : undefined });
  } else if (upd) {
    // The agent keeps the last failure; it belongs to this run when the kind
    // matches and it is not older than the run's start.
    const le = upd.last_error || (upd.update && upd.update.last_error);
    const failed = lastUpdOp && le && le.op === lastUpdOp.kind && !(Date.parse(le.at) < lastUpdOp.at - 1000);
    tasks.upsert('sys-update', null, failed ? { error: updErrText(le) || t('task.failed') } : {});
    lastUpdOp = null;
  }
  const pools = (store.data('storage') && store.data('storage').pools) || [];
  for (const p of pools) {
    const r = p.health && p.health.rebuild;
    tasks.upsert(`sys-rebuild-${p.name}`, r >= 0 ? { label: t('task.rebuild', { name: p.title || p.name }), progress: r } : null);
    const c = p.health && p.health.change;
    tasks.upsert(`sys-change-${p.name}`, c && !c.error ? { label: t('poolact.task_change', { name: p.title || p.name }), progress: c.progress >= 0 ? c.progress : undefined } : null,
      { error: c && c.error ? t(c.error === 'no_room' ? 'poolact.stopped_no_room' : 'poolact.stopped') : '' });
  }
  const archives = (store.data('storage') && store.data('storage').archives) || [];
  for (const a of archives) {
    const on = a.job && a.last && a.last.restore;
    tasks.upsert(`sys-archive-${a.name}`, on ? { label: t('task.rebuild', { name: a.title || a.name }), progress: a.progress >= 0 ? a.progress : undefined } : null);
  }
  // Work on a pool that was deleted or disconnected meanwhile is over.
  if (store.data('storage')) {
    const gone = (id) => /^sys-(rebuild|change|archive)-/.test(id) && !archives.some((a) => id === `sys-archive-${a.name}`) && !pools.some((p) => id === `sys-rebuild-${p.name}` || id === `sys-change-${p.name}`);
    for (const x of tasks.list().filter((y) => y.state === 'running' && gone(y.id))) tasks.upsert(x.id, null);
  }
}

// --- router (spec §3.1, §3.11) ----------------------------------------------------------------

let routeGen = 0;
let current = null; // {cleanups, objectPath}
let firstRender = true;

const currentPath = () => location.hash.replace(/^#\/?/, '').replace(/\/+$/, '');
/** The route path without its tab ("storage/pool/media/members" → "storage/pool/media"). */
function currentObjectPath() {
  const m = match(currentPath());
  if (!m || !m.params.tab) return currentPath();
  return currentPath().split('/').slice(0, -1).join('/');
}

function go(hash) {
  if (location.hash === hash || (hash === '#/' && !location.hash)) route(); else location.hash = hash;
}

function cleanupRoute() {
  if (!current) return;
  for (const fn of current.cleanups.splice(0)) { try { fn(); } catch (e) { console.error(e); } }
}

async function route() {
  if (!state.session) return renderLogin();
  if (!state.shell) buildShell();
  const sh = state.shell;
  const gen = ++routeGen;
  // What had focus when the route started (a tab, a row link, a crumb…): it is
  // usually replaced below, and focus must not fall back to <body>.
  const focusedBefore = document.activeElement;
  closeMenus();
  if (sh.user && sh.user.closeMenu) sh.user.closeMenu(false);
  let path = currentPath();
  const head = path.split('/')[0];
  if (head in REDIRECTS) { location.replace(`#/${REDIRECTS[head]}${path.slice(head.length)}`); return; }
  const home = !path;
  if (home && !isPhone()) { location.replace('#/node'); return; }
  app.classList.toggle('is-home', home);
  const m = home ? null : match(path);
  if (!home && (!m || (m.route.feature && !state.features[m.route.feature]))) { location.replace('#/node'); return; }
  const prevObject = current && current.objectPath;
  cleanupRoute();
  const objectPath = currentObjectPath();
  current = { cleanups: [], objectPath };
  sh.objTitle = null;
  sh.tabTitle = null;
  const main = sh.main;
  main.dataset.page = home ? 'home' : m.route.page;
  renderTree();
  renderHeader();
  if (home) {
    main.replaceChildren();
    const host = treeModel()[0].label;
    document.title = host;
    sh.treeH1.textContent = host;
    // Back from a group lands here with focus on the (now hidden) Back button:
    // move it to the tree's current item and say where we are.
    if (!firstRender) {
      const li = sh.treeList.querySelector('[role=treeitem][tabindex="0"]') || sh.treeList.querySelector('[role=treeitem]');
      if (li) li.focus({ preventScroll: true });
      const a = document.getElementById('announce');
      if (a) { a.textContent = ''; setTimeout(() => { a.textContent = host; }, 30); }
    }
    firstRender = false;
    return;
  }
  const cleanups = current.cleanups;
  const ctx = {
    path, params: m.params, page: m.route.page, store, features: state.features, session: state.session,
    alive: () => gen === routeGen && main.isConnected && Boolean(state.session),
    host: () => treeModel()[0].label,
    isPhone,
    onCleanup: (fn) => { cleanups.push(fn); },
    watch: (keys, fn, opts) => {
      const un = store.subscribe(keys, (s) => { if (ctx.alive()) fn(s); }, opts);
      cleanups.push(un);
      return un;
    },
    every: (ms, fn) => {
      const id = setInterval(() => {
        if (!ctx.alive()) { clearInterval(id); return; }
        if (!document.hidden) Promise.resolve().then(fn).catch((e) => console.error(e));
      }, ms);
      cleanups.push(() => clearInterval(id));
      return id;
    },
    setTitle: (name, tab) => {
      if (!ctx.alive()) return;
      if (name !== undefined) sh.objTitle = name;
      if (tab !== undefined) sh.tabTitle = tab;
      renderCrumbs();
    },
    navigate: (hash, { focus } = {}) => { if (focus) nav.focus = focus; go(hash); },
    refresh: (keys) => store.refresh(keys),
  };
  const sk = skeleton({ rows: 4, panels: 2 });
  main.replaceChildren(sk);
  if (objectPath !== prevObject) main.scrollTop = 0;
  try {
    // Pages append to main; the skeleton goes as soon as the view has put anything in.
    const watcher = new MutationObserver(() => { if (main.childElementCount > 1 && sk.isConnected) { sk.remove(); watcher.disconnect(); } });
    watcher.observe(main, { childList: true });
    cleanups.push(() => watcher.disconnect());
    await m.route.view(main, ctx);
    if (sk.isConnected && main.childElementCount > 1) sk.remove();
  } catch (e) {
    if (!ctx.alive()) return;
    if (e instanceof ApiError && e.status === 401) return;
    console.error(e);
    main.replaceChildren(errorBox(e, () => route()));
  }
  if (!ctx.alive()) return;
  const title = renderCrumbs();
  if (nav.focus) {
    const el = document.querySelector(nav.focus);
    nav.focus = null;
    if (el) { if (el.tabIndex < 0 && !el.matches('a, button, input, select, textarea')) el.tabIndex = -1; el.focus({ preventScroll: false }); }
  } else if (sh.fromTree) {
    const h1 = main.querySelector('h1');
    if (h1) h1.focus({ preventScroll: true });
  } else if (focusedBefore && focusedBefore !== document.body && focusLost()) {
    // Enter on a tab, a row link, a crumb or a link button: the activated element
    // is gone. Focus the active tab when a tab was used, else the page's H1.
    const tab = focusedBefore.matches && focusedBefore.matches('.tab') ? main.querySelector('.tabs [aria-selected="true"]') : null;
    const target = tab || main.querySelector('h1');
    if (target) target.focus({ preventScroll: true });
  }
  sh.fromTree = false;
  if (!firstRender) {
    const a = document.getElementById('announce');
    if (a) { a.textContent = ''; setTimeout(() => { a.textContent = title; }, 30); }
  }
  firstRender = false;
}

/** True when focus fell back to <body> (or sits on a node no longer in the document). */
function focusLost() {
  const a = document.activeElement;
  return !a || a === document.body || !a.isConnected;
}

// --- start ------------------------------------------------------------------------------------

async function start() {
  state.features = await detectFeatures();
  store.start(state.features);
  buildShell();
  // The first paint waits a moment for the system source (hostname in the tree and crumbs).
  await Promise.race([store.refresh(['system']), new Promise((r) => setTimeout(r, 1500))]);
  const sys = store.data('system');
  tasks.setContext({ node: (sys && sys.hostname) || state.info.hostname || '', user: state.session.user });
  route();
}

onLoggedOut(() => {
  if (!state.session) return;
  state.session = null;
  store.stop();
  renderLogin(t('login.expired'));
});
window.addEventListener('hashchange', () => { if (state.session) route(); });

(async () => {
  const [s, inf] = await Promise.all([session().catch(() => null), info()]);
  state.session = s;
  state.info = inf || {};
  let installLang = state.info.language || '';
  if (state.session && !installLang && !langSaved()) {
    try { const sys = await get('/api/v1/system'); installLang = (sys && sys.install && sys.install.language) || ''; } catch { /* shown later */ }
  }
  await initI18n(installLang);
  if (state.session) await start();
  else renderLogin();
})();
