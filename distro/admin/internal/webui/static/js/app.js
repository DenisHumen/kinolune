// SPDX-License-Identifier: MPL-2.0
// Kinolune OS admin: sign-in, the shell, the router. Pages live in pages/*.js (the table of
// routes: pages/index.js), the frame round them in shell.js, what they are built from in ui.js.

import { ctx as actCtx } from './actions.js';
import { ApiError, detectFeatures, get, info, logout, onLoggedOut, session } from './api.js';
import { defs } from './art.js';
import { closeAllDialogs } from './dialog.js';
import { h, isPhone, nav } from './dom.js';
import { initI18n, langSaved, setLang } from './i18n.js';
import { sprite } from './icons.js';
import { ghosts } from './kit.js';
import { loginPage } from './login.js';
import { closeMenus } from './menu.js';
import { hostname, hrefOf, refAt } from './objects.js';
import { pending as addressPending } from './pages/address.js';
import { REDIRECTS, match } from './pages/index.js';
import { wifiUntil } from './pages/network-wifi.js';
import { errorBox } from './pieces.js';
import { applyBlur, buildShell } from './shell.js';
import { store } from './store.js';
import { tasks } from './tasks.js';

const app = document.getElementById('app');
const state = { session: null, info: {}, shell: null };
const HOME = '#/home';

const announce = (text) => { const a = document.getElementById('announce'); a.textContent = ''; setTimeout(() => { a.textContent = text; }, 30); };

/* ---- sign-in and the shell ---- */

function showLogin(expired = false) {
  closeAllDialogs();
  closeMenus();
  leave();
  state.shell?.cleanup();
  state.shell = null;
  document.title = 'Kinolune OS';
  loginPage(app, {
    host: state.info.hostname, expired,
    onLang: async (l) => { await setLang(l); showLogin(expired); },
    // Whoever cannot see the page hears where the sign-in led.
    onLogin: async (s) => { state.session = s; first = false; await start(); },
  });
}

function frame() {
  state.shell?.cleanup();
  state.shell = buildShell({
    app, session: state.session,
    // The whole frame is drawn again in the new language; focus goes back to where it was chosen.
    onLang: async (l) => { await setLang(l); nav.focus = '[data-testid="user-menu"]'; leave(); frame(); route(); },
    onLogout: async () => { await logout(); state.session = null; actCtx.session = null; store.stop(); showLogin(); },
  });
}

async function start() {
  actCtx.session = state.session;
  store.host = state.info.hostname;
  store.start(state.session.role === 'user' ? { files: true, only: true } : await detectFeatures(state.info.edition));
  frame();
  // Whoever signs in while a new address waits for its confirmation came for it.
  for (const [key, waits] of [['network', (d) => addressPending(d.address_change)], ['wifi', () => wifiUntil() > 0]]) {
    const stop = store.subscribe([key], (s) => {
      if (!s.data(key)) return;
      setTimeout(() => stop());
      if (waits(s.data(key)) && !location.hash.startsWith('#/network')) go('#/network');
    });
  }
  // The first page waits a moment for the name of the server.
  await Promise.race([store.refresh([state.session.role === 'user' ? 'places' : 'system']), new Promise((r) => { setTimeout(r, 1500); })]);
  tasks.setContext(state.session);
  route();
}

/* ---- router ---- */

let turn = 0;
let current = null; // { cleanups, object }
let first = true;

const here = () => location.hash.replace(/^#\/?/, '').replace(/\/+$/, '');
const go = (hash) => { if (location.hash === hash) route(); else location.hash = hash; };
const lostFocus = () => { const a = document.activeElement; return !a || a === document.body || !a.isConnected; };
function leave() { for (const fn of current?.cleanups.splice(0) || []) { try { fn(); } catch (e) { console.error(e); } } }

/** An old address → the new one, by its longest known beginning; null when it is not old. */
function redirected(path) {
  const from = Object.keys(REDIRECTS).sort((a, b) => b.length - a.length).find((x) => path === x || path.startsWith(`${x}/`));
  return from ? `#/${REDIRECTS[from]}${path.slice(from.length)}` : null;
}

async function route() {
  if (!state.session) { showLogin(); return; }
  const my = ++turn;
  const focused = document.activeElement;
  closeMenus();
  const path = here();
  const to = path ? redirected(path) : HOME;
  const m = to ? null : match(path);
  const closed = state.session.role === 'user' && !['home', 'files'].includes(m?.route.page);
  if (to || !m || closed || (m.route.feature && !store.features[m.route.feature]) || (m.route.phone && !isPhone())) { location.replace(to || HOME); return; }

  if (!history.state?.seen) history.replaceState({ seen: true }, '');
  leave();
  const object = refAt(path) ? hrefOf(refAt(path)) : path;
  const sameObject = current?.object === object;
  const cleanups = [];
  current = { cleanups, object };
  const { shell } = state;
  const { main } = shell;
  main.dataset.page = m.route.page;
  let name = '';
  let tab = '';
  const title = () => { const text = shell.setName(name); document.title = [tab, text, path === 'home' ? '' : hostname()].filter(Boolean).join(' · '); return text; };
  const ctx = {
    path, params: m.params, page: m.route.page, store, features: store.features, session: state.session, shell,
    alive: () => my === turn && main.isConnected && Boolean(state.session),
    host: hostname,
    isPhone,
    onCleanup: (fn) => { cleanups.push(fn); },
    /** Runs fn(store) now and after every change of these sources, while the page is open. */
    watch: (keys, fn, opts) => { const un = store.subscribe(keys, (s) => { if (ctx.alive()) fn(s); }, opts); cleanups.push(un); return un; },
    /** Runs fn every ms while the page is open and visible. */
    every: (ms, fn) => {
      const id = setInterval(() => { if (ctx.alive() && !document.hidden) Promise.resolve().then(fn).catch((e) => console.error(e)); }, ms);
      cleanups.push(() => clearInterval(id));
      return id;
    },
    setTitle: (n, tb) => { if (!ctx.alive()) return; if (n !== undefined) name = n; if (tb !== undefined) tab = tb; title(); },
    navigate: (hash, { focus } = {}) => { if (focus) nav.focus = focus; go(hash); },
    refresh: (keys) => store.refresh(keys),
  };
  shell.draw(path);
  const wait = ghosts();
  main.replaceChildren(wait);
  if (!sameObject) scrollTo(0, 0);
  // Pages add to main; the quiet places go as soon as there is anything else.
  const seen = new MutationObserver(() => { if (main.childElementCount > 1) { wait.remove(); seen.disconnect(); } });
  seen.observe(main, { childList: true });
  cleanups.push(() => seen.disconnect());
  try { await m.route.view(main, ctx); } catch (e) {
    if (!ctx.alive() || (e instanceof ApiError && e.status === 401)) return;
    console.error(e);
    main.replaceChildren(errorBox(e, () => route()));
  }
  if (!ctx.alive()) return;
  if (main.childElementCount > 1) wait.remove();
  const text = title();
  const want = nav.focus && document.querySelector(nav.focus);
  nav.focus = null;
  if (want) {
    if (want.tabIndex < 0 && !want.matches('a, button, input, select, textarea')) want.tabIndex = -1;
    want.focus();
  } else if (focused && focused !== document.body && lostFocus()) main.querySelector('h1')?.focus({ preventScroll: true });
  if (!first) announce([text, tab].filter(Boolean).join(', '));
  first = false;
}

/* ---- start ---- */

onLoggedOut(() => {
  if (!state.session) return;
  state.session = null;
  actCtx.session = null;
  store.stop();
  showLogin(true);
});
addEventListener('hashchange', () => {
  // The arrow back of the browser comes to a page seen before: windows of the page left behind go with it.
  if (history.state?.seen) closeAllDialogs();
  if (state.session) route();
});

(async () => {
  applyBlur();
  document.body.append(h('div.defs', sprite(), defs()));
  const [s, inf] = await Promise.all([session().catch(() => null), info()]);
  state.session = s;
  state.info = inf || {};
  let lang = state.info.language || '';
  if (s && !lang && !langSaved()) { try { lang = (await get('/api/v1/system')).install?.language || ''; } catch { /* the page will say it */ } }
  await initI18n(lang);
  if (s) await start(); else showLogin();
})();
