// SPDX-License-Identifier: MPL-2.0
// Kinolune OS admin (DIST-014, design v2 DIST-040): shell, login and the hash router.
// Pages are in pages.js.

import { ApiError, activity, detectFeatures, get, login, logout, onLoggedOut, session } from './api.js';
import { LANGS, currentLang, initI18n, setLang, t } from './i18n.js';
import { chip, errText, h, icon, stopTimer } from './ui.js';
import { PAGES } from './pages.js';

const app = document.getElementById('app');
const state = { session: null, features: null, system: null, page: null };

// --- login -------------------------------------------------------------------------------

function renderLogin(message) {
  stopTimer();
  app.className = 'app bare';
  const user = h('input', { name: 'username', autocomplete: 'username', required: true, autocapitalize: 'none', spellcheck: 'false', 'data-testid': 'login-user' });
  const pass = h('input', { name: 'password', type: 'password', autocomplete: 'current-password', required: true, 'data-testid': 'login-password' });
  const err = h('div.alert.bad', { hidden: !message, role: 'alert', 'data-testid': 'login-error' }, message || '');
  const btn = h('button.primary', { type: 'submit', 'data-testid': 'login-submit' }, t('login.submit'));
  const form = h('form.login.glass', {
    onsubmit: async (ev) => {
      ev.preventDefault();
      btn.disabled = true;
      err.hidden = true;
      try {
        state.session = await login(user.value.trim(), pass.value);
        await start();
      } catch (e) {
        err.textContent = errText(e);
        err.hidden = false;
        pass.select();
      } finally {
        btn.disabled = false;
      }
    },
  },
  h('div.brand', icon('mark'), h('div', 'Kinolune OS', h('small', t('login.subtitle')))),
  h('label.field', t('login.username'), user),
  h('label.field', t('login.password'), pass),
  err,
  btn,
  h('p.caption', t('login.hint')),
  langPicker());
  app.replaceChildren(form);
  user.focus();
}

// --- shell (DIST-040): header, resource tree, the node's page, task dock ---------------

const TASK_LABELS = [
  [/^\/api\/v1\/system\/update\/check/, 'task.update_check'],
  [/^\/api\/v1\/system\/update\/download/, 'task.update_download'],
  [/^\/api\/v1\/system\/update\/apply/, 'task.update_apply'],
  [/^\/api\/v1\/system\/update\/rollback/, 'task.update_rollback'],
  [/^\/api\/v1\/system\/update/, 'task.update_settings'],
  [/^\/api\/v1\/storage\/pools\/[^/]+\/replace/, 'task.pool_replace'],
  [/^\/api\/v1\/storage\/pools/, 'task.pool_create'],
  [/^\/api\/v1\/disks\/[^/]+\/mount/, 'task.disk_mount'],
  [/^\/api\/v1\/disks\/[^/]+\/unmount/, 'task.disk_unmount'],
  [/^\/api\/v1\/network\/connections\/[^/]+\/up/, 'task.net_up'],
  [/^\/api\/v1\/network\/connections\/[^/]+\/down/, 'task.net_down'],
  [/^\/api\/v1\/network/, 'task.network'],
  [/^\/api\/v1\/firewall/, 'task.firewall'],
  [/^\/api\/v1\/services\/[^/]+\/restart/, 'task.service_restart'],
  [/^\/api\/v1\/users/, 'task.users'],
  [/^\/api\/v1\/sharing/, 'task.sharing'],
  [/^\/api\/v1\/ssh/, 'task.ssh'],
  [/^\/api\/v1\/power/, 'task.power'],
  [/^\/api\/v1\/notices/, 'task.notice_read'],
];
const taskLabel = (task) => {
  const hit = TASK_LABELS.find(([re]) => re.test(task.path));
  return hit ? t(hit[1]) : `${task.method} ${task.path}`;
};
const tasks = [];
const timeOf = (ms) => new Date(ms).toLocaleTimeString(currentLang(), { hour: '2-digit', minute: '2-digit', second: '2-digit' });

activity.addEventListener('task', (ev) => {
  const d = ev.detail;
  const i = tasks.findIndex((x) => x.id === d.id);
  if (i >= 0) tasks[i] = d; else tasks.unshift(d);
  tasks.length = Math.min(tasks.length, 50);
  renderDock();
});

let dockOpen = false;
function renderDock() {
  const dock = document.getElementById('dock');
  if (!dock || !state.session) return;
  const last = tasks[0];
  const status = (x) => x.state === 'running' ? chip(t('task.running'), 'warn')
    : x.state === 'ok' ? chip(t('task.ok'), 'ok') : chip(t('task.failed') + (x.code ? ` · ${x.code}` : ''), 'bad');
  const running = tasks.filter((x) => x.state === 'running').length;
  dock.className = `dock glass bend${dockOpen ? ' open' : ''}`;
  dock.replaceChildren(
    h('button.bar', { type: 'button', 'aria-expanded': String(dockOpen), 'data-testid': 'dock-toggle', onclick: () => { dockOpen = !dockOpen; renderDock(); } },
      h('b', t('task.title')),
      running ? h('span.badge', String(running)) : null,
      h('span.last', last ? `${timeOf(last.at)}  ${taskLabel(last)} — ${t(`task.${last.state}`)}` : t('task.none')),
      h('span.chev', icon('chevron'))),
    h('div.log', { 'data-testid': 'dock-log' }, tasks.length
      ? h('table.table', h('thead', h('tr', h('th', t('task.when')), h('th', t('task.what')), h('th', t('task.status')))),
        h('tbody', tasks.map((x) => h('tr', h('td.mono', timeOf(x.at)), h('td', taskLabel(x)), h('td', status(x))))))
      : h('p.empty', t('task.none_long'))));
}

function header(page) {
  const host = state.system?.hostname || 'Kinolune OS';
  return h('header.head.glass.bend',
    h('button.ghost.menu-btn', { type: 'button', 'data-testid': 'menu', 'aria-label': t('nav.label'), onclick: () => document.querySelector('.tree')?.classList.toggle('open') }, icon('menu')),
    h('a.brand', { href: '#/dashboard' }, icon('mark'), 'Kinolune OS'),
    h('nav.crumbs', { 'aria-label': t('shell.where') },
      h('span', t('shell.cluster')), h('span.sep', '›'), h('span', host), h('span.sep', '›'), h('span', t(PAGES[page].title))),
    h('div.tools',
      h('details.user-menu',
        h('summary', { 'data-testid': 'user-menu', 'aria-label': t('nav.signed_in', { user: state.session.user }) }, h('span.avatar', (state.session.user || '?').slice(0, 1).toUpperCase()), h('span.who', state.session.user), icon('chevron')),
        h('div.menu.glass',
          h('p.caption', t('nav.signed_in', { user: state.session.user })),
          h('label.field', t('common.language'), langPicker()),
          h('button.ghost', { type: 'button', 'data-testid': 'logout', onclick: async () => { await logout(); state.session = null; renderLogin(); } }, icon('logout'), t('nav.logout'))))));
}

function tree(active) {
  const host = state.system?.hostname || 'Kinolune OS';
  const leaf = ([id, p]) => h(`a.leaf`, { href: `#/${id}`, 'aria-current': id === active ? 'page' : null, 'data-testid': `nav-${id}` }, icon(p.icon), t(p.title));
  const pages = Object.entries(PAGES).filter(([id, p]) => id !== 'dashboard' && (!p.feature || state.features[p.feature]));
  return h('nav.tree', { 'aria-label': t('nav.label') },
    h('div.group', icon('cluster'), t('shell.cluster')),
    h('a.node', { href: '#/dashboard', 'aria-current': active === 'dashboard' ? 'page' : null, 'data-testid': 'nav-dashboard' },
      h('span.chip.ok', { 'aria-hidden': 'true' }), host, h('span.count', state.system?.os_version || '')),
    pages.map(leaf),
    h('div.tree-lang', langPicker('lang-drawer')));
}

function langPicker(testid = 'lang') {
  const names = { ru: 'Русский', en: 'English', uk: 'Українська' };
  const sel = h('select', { 'aria-label': t('common.language'), 'data-testid': testid, onchange: async () => { await setLang(sel.value); route(); } },
    LANGS.map((l) => h('option', { value: l, selected: l === currentLang() }, names[l])));
  return sel;
}

export async function route() {
  if (!state.session) return renderLogin();
  stopTimer();
  const id = (location.hash.replace(/^#\/?/, '') || 'dashboard').split('/')[0];
  const page = PAGES[id] && (!PAGES[id].feature || state.features[PAGES[id].feature]) ? id : 'dashboard';
  state.page = page;
  app.className = 'app';
  const main = h('main.main', { 'data-page': page });
  main.id = 'main';
  main.tabIndex = -1;
  app.replaceChildren(h('a.skip', { href: '#main', onclick: (e) => { e.preventDefault(); main.focus(); } }, t('shell.skip')), header(page), tree(page), main, h('div#dock'));
  renderDock();
  document.title = `${t(PAGES[page].title)} — ${state.system?.hostname || 'Kinolune OS'}`;
  // Skeletons until the page puts in its first part: never a blank page.
  const skel = h('div.skeletons', { 'aria-hidden': 'true' }, h('div.skeleton.head'), h('div.skeleton'), h('div.skeleton'));
  main.append(skel);
  new MutationObserver((_, o) => { if (main.childElementCount > 1) { skel.remove(); o.disconnect(); } }).observe(main, { childList: true });
  try {
    await PAGES[page].render(main, { state, route });
  } catch (e) {
    if (e instanceof ApiError && e.status === 401) return;
    main.append(h('div.alert.bad', errText(e)));
  }
}

async function start() {
  state.features = await detectFeatures();
  try { state.system = await get('/api/v1/system'); } catch { state.system = null; }
  route();
}

onLoggedOut(() => {
  if (!state.session) return;
  state.session = null;
  renderLogin(t('login.expired'));
});
window.addEventListener('hashchange', () => { if (state.session) route(); });

// Weak devices and "less transparency": no blur (palette v2, req. 2).
if (localStorage.getItem('kinolune-admin-no-blur') === '1' || (navigator.hardwareConcurrency || 4) <= 2) {
  document.documentElement.classList.add('no-blur');
} else if (CSS.supports('backdrop-filter', 'url(#lg-bend)')) {
  document.documentElement.classList.add('lg-refract');
}

(async () => {
  let installLang = '';
  state.session = await session().catch(() => null);
  if (state.session) {
    try { state.system = await get('/api/v1/system'); installLang = state.system?.install?.language || ''; } catch { /* shown later */ }
  }
  await initI18n(installLang);
  if (state.session) await start();
  else renderLogin();
})();
