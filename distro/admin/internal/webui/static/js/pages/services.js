// SPDX-License-Identifier: MPL-2.0
// The system (#/services): its version, load and facts, updates, services, access, notices, settings;
// and one service with its journal (#/services/<unit>).

import { register } from '../actions.js';
import { get, post, waitForService } from '../api.js';
import { noticeWords } from '../notices.js';
import { levels, store } from '../store.js';
import {
  blank, button, confirmDialog, copyText, currentLang, date, dateTime, duration, errorBox, facts, fold, h, kv, linkButton, live, nameCell, num, obj, osName, page, panel,
  relTime, say, select, sr, svcTitle, switchEl, t, table, time, tn, toast, uid, when, withMark,
} from '../ui.js';
import { access } from './server-access.js';
import { waves } from './server-load.js';
import { nextName, updates } from './server-updates.js';
import { timeRow } from './system-machine.js';
import { notifySettings, notifyWord, toNotices } from './system-notify.js';
import { settings } from './system-settings.js';
import { upsWord } from './system-ups.js';

const ADMIN_UNIT = 'alpha-admin.service';
const hrefOf = (unit, tab) => `#/services/${encodeURIComponent(unit)}${tab ? `/${tab}` : ''}`;

// --- words ----------------------------------------------------------------------------------

/** What a service does for the home, and the sign it is known by in the tree. */
const ABOUT = {
  'alpha-media.service': () => ['library', t('svc.what.media')],
  'alpha-admin.service': () => ['system', t('svc.what.admin')],
  'alpha-updated.service': () => ['system', t('svc.what.updated')],
  'smb.service': () => ['folder', t('svc.what.smb')],
  'wsdd.service': () => ['network', t('svc.what.wsdd')],
  'avahi-daemon.service': () => ['network', t('svc.what.avahi')],
  'smartd.service': () => ['disk', t('svc.what.smartd')],
  'chronyd.service': () => ['system', t('svc.what.chronyd')],
  'NetworkManager.service': () => ['network', t('svc.what.network')],
  'firewalld.service': () => ['network', t('svc.what.firewalld')],
  'sshd.service': () => ['server', t('svc.what.sshd')],
  'cockpit.socket': () => ['server', t('svc.what.cockpit')],
};
const about = (unit) => ABOUT[unit]?.() || ['system', ''];

function stateWord(u) {
  if (u.load_state === 'not-found') return t('svc.missing');
  return { active: t('svc.active'), failed: t('svc.failed'), activating: t('svc.starting'), reloading: t('svc.starting'), deactivating: t('svc.stopping') }[u.active_state] || t('svc.inactive');
}
/** unit_file_state: does it start with the server. */
function startWord(s) {
  if (!s) return '—';
  if (s.startsWith('enabled') || s.startsWith('linked') || s === 'alias') return t('svc.yes');
  if (s === 'disabled') return t('svc.no');
  if (['static', 'indirect', 'generated', 'transient'].includes(s)) return t('svc.static');
  return s.startsWith('masked') ? t('svc.masked') : s;
}
/** Result of systemd; unknown values stay as they are. */
const resultWord = (r) => ({
  success: t('svc.result.success'), 'exit-code': t('svc.result.exit_code'), signal: t('svc.result.signal'), 'core-dump': t('svc.result.core_dump'), timeout: t('svc.result.timeout'),
  watchdog: t('svc.result.watchdog'), 'start-limit-hit': t('svc.result.start_limit_hit'), 'oom-kill': t('svc.result.oom_kill'), resources: t('svc.result.resources'),
}[r] || r);

// --- actions --------------------------------------------------------------------------------

/** Restarts a unit. This web control asks first, then waits for itself and opens the page again. */
async function restart(ctx, unit) {
  const name = svcTitle(unit);
  const label = t('sys.restart_named', { name });
  const own = unit === ADMIN_UNIT;
  const stops = { [ADMIN_UNIT]: t('sys.restart_admin'), 'alpha-media.service': t('svc.stops_films'), 'smb.service': t('svc.stops_copies'), 'NetworkManager.service': t('svc.stops_link') }[unit];
  if (stops && !(await confirmDialog({ title: t('svc.restart_q', { name }), points: [['clock', t('svc.few_seconds')], ['info', stops]], ok: t('sys.restart'), testid: 'confirm-restart' }))) return;
  try {
    await post(`/api/v1/services/${encodeURIComponent(unit)}/restart`, undefined, { label });
  } catch (e) {
    // This service may cut its own answer off: that is what was asked for.
    if (!(own && ['network', 'timeout'].includes(e?.code))) throw e;
  }
  if (own) {
    await waitForService({ timeoutMs: 90 * 1000 });
    location.reload();
    return;
  }
  toast(t('sys.restarted', { name }), 'ok');
  if (ctx.alive()) await ctx.refresh(['services', `svc:${unit}`]);
}

register('service', (ctx, u) => [[
  u.restartable ? { id: 'restart', label: t('sys.restart'), hint: t('svc.few_seconds'), icon: 'refresh', testid: 'svc-restart', run: () => restart(ctx, u.name) } : null,
  location.hash === hrefOf(u.name, 'journal') ? null : { id: 'log', label: t('sys.open_log'), icon: 'list', href: hrefOf(u.name, 'journal') },
]]);

// --- the table of services --------------------------------------------------------------------

/** The tab: serviceTable(body, ctx). */
export function serviceTable(body, ctx) {
  const tbl = table({
    testid: 'services', label: t('tree.services'), obj: (u) => `service/${u.name}`, href: (u) => hrefOf(u.name), empty: t('svc.none'),
    columns: [
      { key: 'name', label: t('svc.col.service'), render: (u) => { const [sign, what] = about(u.name); return nameCell({ name: svcTitle(u.name), note: what || u.name, sign, level: levels.service(u), href: hrefOf(u.name) }); } },
      { key: 'state', label: t('sys.state'), status: true, render: (u) => say(levels.service(u), stateWord(u)) },
      { key: 'since', label: t('svc.col.since'), opt: true, meta: false, render: (u) => (u.since ? h('span', { title: dateTime(u.since) }, relTime(u.since)) : '') },
    ],
    actions: (u) => (u.restartable ? button({ label: t('sys.restart'), small: true, ariaLabel: t('sys.restart_named', { name: svcTitle(u.name) }), onClick: () => restart(ctx, u.name) }) : null),
  });
  body.append(h('p.mut', t('svc.lead')), live(ctx, 'services', (d) => {
    // The failed ones first, the stopped last.
    const rank = (u) => ({ bad: 0, off: 2 }[levels.service(u)] ?? 1);
    tbl.update([...(d.services || [])].sort((a, b) => rank(a) - rank(b) || svcTitle(a.name).localeCompare(svcTitle(b.name), currentLang())));
    return tbl;
  }, { title: t('svc.unread'), text: t('files.safe'), rows: 8 }));
}

// --- the system --------------------------------------------------------------------------------

const logo = () => h('img.osmark', { src: '/static/icon.svg', alt: '', width: 88, height: 88 });
function head() {
  const s = store.data('system');
  const upd = store.data('update');
  const now = s?.os_version ? `Kinolune OS ${osName(s.os_version)}` : 'Kinolune OS';
  if (store.health.offline) return { art: logo(), level: 'bad', state: t('srv.silent'), text: t('srv.silent_text'), blind: t('srv.blind'), tech: now };
  const next = upd?.available;
  return {
    art: logo(), level: 'ok', state: next ? t('os.has_next', { now, v: nextName(store) }) : upd ? t('os.latest', { now }) : now, text: t('os.text'),
    main: next && !location.hash.endsWith('/updates') ? linkButton({ label: t('upd.look'), href: '#/services/updates', kind: 'primary' }) : null,
  };
}

/** What a person may ask about the system, in short. */
function summary(body, ctx) {
  const open = (href) => linkButton({ label: t('act.open'), href, small: true, });
  body.append(waves(ctx, ['cpu', 'ram']), panel({ title: t('os.short'), testid: 'status-facts' }, live(ctx, ['system', 'update', 'services', 'machine', 'ups', 'notify'], (s) => {
    const list = store.data('services')?.services || [];
    const bad = list.filter((u) => levels.service(u) === 'bad').length;
    const on = list.filter((u) => levels.service(u) === 'ok').length;
    const next = store.data('update')?.available;
    const inst = s.install || {};
    return facts([
      ['download', t('os.version'), next ? t('os.version_next', { now: osName(s.os_version), v: nextName(store) }) : osName(s.os_version), open('#/services/updates')],
      list.length ? ['list', t('tree.services'), bad ? tn('svc.failed_n', bad) : t('os.services_on', { n: num(on) }), open('#/services/services')] : null,
      store.data('notify') ? ['notification', t('notice.title'), notifyWord(), toNotices()] : null,
      timeRow(),
      store.data('ups')?.ups ? ['power', t('ups.title'), upsWord(store.data('ups').ups), open('#/services/settings')] : null,
      ['pulse', t('node.uptime'), s.uptime_seconds ? duration(s.uptime_seconds) : '—'],
      ['cpu', t('node.g_cpu'), t('os.load_avg', { cores: tn('node.cores', s.cpus || 0), v: (s.load || []).slice(0, 3).map((x) => num(x, 2)).join(' / ') })],
      ['terminal', t('node.kernel'), h('code', s.kernel || '—')],
      inst.data_pool ? ['hard-drive', t('node.data_pool'), inst.data_pool, open(`#/storage/pool/${encodeURIComponent(inst.data_pool)}`)] : null,
      inst.installed_at ? ['clock', t('node.installed'), date(inst.installed_at)] : null,
    ]);
  }, { title: t('os.unread') })));
}

const RANK = { critical: 0, warning: 1, info: 2 };
const TABS = { summary, updates, services: serviceTable, access, notices, settings };

/** What the server has told since somebody last looked, with what the program itself said. */
function notices(body, ctx) {
  const open = new Set();
  const hide = async (list) => {
    for (const n of list) await post(`/api/v1/notices/${encodeURIComponent(n.id)}/read`, undefined, { label: t('task.notice_read') });
    await ctx.refresh(['notices']);
  };
  const row = (n) => {
    const w = noticeWords(n, store);
    const lv = levels.notice(n);
    const title = h('span', w.title);
    let more = null;
    if (w.details) {
      more = fold(t('node.details'), h('code', w.details));
      more.open = open.has(n.id);
      more.firstChild.dataset.testid = `notice-details-${n.id}`;
      more.addEventListener('toggle', () => { if (more.open) open.add(n.id); else open.delete(n.id); });
    }
    return h('li', { 'data-key': n.id, 'data-notice': n.code }, obj(w.link?.startsWith('#/backups') ? 'backup' : 'system', lv, 'x24'),
      h('div', h('b', title), w.body ? h('p', w.body) : null, more, h('small', [when(n.last), n.count > 1 ? t('notice.count', { n: num(n.count) }) : ''].filter(Boolean).join(', '))),
      h('span.go', w.link ? linkButton({ label: w.link.includes('/journal') ? t('node.open_log') : t('notice.open'), href: w.link, small: true, testid: `notice-log-${n.id}` }) : null,
        button({ label: t('notice.read'), small: true, kind: 'ghost', testid: 'notice-read', ariaLabel: `${t('notice.read')}: ${title.textContent}`, onClick: () => hide([n]) })));
  };
  body.append(live(ctx, ['notices', 'disks'], (d) => {
    const list = (d.notices || []).filter((n) => !n.read).sort((a, b) => (RANK[a.level] ?? 3) - (RANK[b.level] ?? 3) || String(b.last).localeCompare(String(a.last)));
    if (!list.length) return facts([['check', t('node.notices_none'), t('os.notices_none_text')]]);
    return panel({ title: tn('os.notices_n', list.length), testid: 'notices-panel', tools: list.length > 1 ? button({ label: t('os.hide_all'), small: true, kind: 'ghost', testid: 'notices-hide-all', onClick: () => hide(list) }) : null }, h('ul.s-news', { 'data-testid': 'notices' }, list.map(row)));
  }, { title: t('os.notices_unread') }));
  notifySettings(body, ctx);
}

export function system(main, ctx, tab = 'summary') {
  const unread = (store.data('notices')?.notices || []).filter((n) => !n.read).length;
  const body = page(main, {
    ctx, ref: 'system/all', keys: ['system', 'update', 'notices'], head, active: tab, testid: 'system-page',
    tabs: [
      { id: 'summary', label: t('tab.summary') }, { id: 'updates', label: t('tab.updates'), count: store.data('update')?.available ? 1 : null }, { id: 'services', label: t('tree.services') },
      { id: 'access', label: t('tab.access') }, { id: 'notices', label: t('notice.title'), count: unread || null }, { id: 'settings', label: t('set.tab') },
    ],
  });
  TABS[tab](body, ctx);
}

// --- one service ---------------------------------------------------------------------------------

export async function service(main, ctx) {
  const { unit } = ctx.params;
  const tab = ctx.params.tab === 'journal' ? 'journal' : 'summary';
  const key = ctx.store.define(`svc:${unit}`, { path: `/api/v1/services/${encodeURIComponent(unit)}` });
  // The answer about one service is fresher; the list is there first.
  const current = () => ctx.store.data(key) || (ctx.store.data('services')?.services || []).find((x) => x.name === unit) || null;
  if (!current()) await ctx.refresh(['services']);
  if (!ctx.alive()) return;
  const name = svcTitle(unit);
  if (ctx.store.data('services') && !current()) {
    main.append(blank({ level: 1, title: t('svc.not_found'), action: linkButton({ label: t('svc.all'), href: '#/services/services' }) }));
    return;
  }
  const body = page(main, {
    ctx, ref: `service/${unit}`, keys: ['services', key], active: tab, testid: 'service-page',
    tabs: [{ id: 'summary', label: t('tab.summary') }, { id: 'journal', label: t('sys.journal_tab') }],
    head: () => {
      const u = current();
      const [sign, what] = about(unit);
      if (!u) return { art: withMark(h('span.bigsign', obj(sign, 'ok')), 'unknown'), name, level: 'unknown', state: t('level.unknown'), tech: unit };
      const level = levels.service(u);
      const failed = level === 'bad';
      return {
        art: h('span.bigsign', obj(sign, level)), name, level, state: u.since && !failed ? t('svc.state_since', { state: stateWord(u), date: date(u.since) }) : stateWord(u),
        text: failed ? t('svc.failed_text') : what, tech: unit,
        main: failed && u.restartable ? button({ label: t('sys.restart'), icon: 'refresh', kind: 'primary', testid: 'svc-restart-main', onClick: () => restart(ctx, unit) }) : null,
      };
    },
  });
  if (tab === 'journal') { journal(body, ctx, unit, name); return; }
  body.append(live(ctx, [key, 'services'], (u) => [
    levels.service(u) === 'bad' ? cause(ctx, unit, u) : null,
    panel({ title: t('svc.details'), testid: 'service-summary' }, kv([
      [t('sys.state'), [say(levels.service(u), stateWord(u)), u.sub_state ? h('code', u.sub_state) : null], { testid: 'svc-state' }],
      [t('sys.since'), u.since ? `${dateTime(u.since)}, ${relTime(u.since)}` : '—'],
      [t('svc.kv.enabled'), startWord(u.unit_file_state)],
      [t('svc.col.restarts'), h(u.restarts > 2 ? 'span.warn-text' : 'span', u.restarts > 2 ? `${num(u.restarts)}. ${t('svc.restarts_often')}` : num(u.restarts || 0))],
      u.result ? [t('svc.kv.result'), resultWord(u.result)] : null,
      [t('svc.kv.pid'), u.main_pid ? h('code', String(u.main_pid)) : '—'],
    ])),
  ], { title: t('svc.unread'), text: t('files.safe'), rows: 5, cls: 'body' }));
}

const journalOf = (unit, n) => get(`/api/v1/services/${encodeURIComponent(unit)}/journal?lines=${n}`).then((j) => j?.entries || []);
const lineLevel = (e) => (!Number.isFinite(e.priority) ? '' : e.priority <= 3 ? 'bad' : e.priority === 4 ? 'warn' : '');
function lineTime(s) {
  const d = new Date(s);
  if (Number.isNaN(d.getTime())) return '';
  return d.toDateString() === new Date().toDateString() ? time(d, { seconds: true }) : `${date(d)} ${time(d, { seconds: true })}`;
}
const line = (e) => { const lv = lineLevel(e); return h(`li${lv ? `.${lv}` : ''}`, h('time', lineTime(e.time)), h('span', lv ? sr(`${lv === 'bad' ? t('level.bad') : t('level.warn')}: `) : null, e.message || '')); };

/** Why a service failed: the last words it said, without going to the journal. */
function cause(ctx, unit, u) {
  const box = h('section.cause', h('h2', t('svc.why')), h('p', u.result && u.result !== 'success' ? resultWord(u.result) : t('svc.failed_text')));
  journalOf(unit, 30).then((list) => {
    const last = list.filter(lineLevel).slice(-3);
    if (ctx.alive() && last.length) box.append(h('ol.lines', last.map(line)));
  }, () => {}).finally(() => box.append(h('div.go', linkButton({ label: t('sys.open_log'), href: hrefOf(unit, 'journal'), small: true }))));
  return box;
}

/** The journal: the last lines, the newest below; "Follow" reads it again every 5 s. */
function journal(body, ctx, unit, name) {
  let count = 200;
  let follow = false;
  let entries = null;
  let busy = false;
  let again = null; // asked for while one answer was on its way: { end }
  const box = h('ol.lines.s-log', { tabIndex: 0, role: 'log', 'aria-live': 'off', 'aria-label': t('svc.log_region', { name }), 'data-testid': 'journal' }, h('li', h('span', t('common.loading'))));
  const err = h('div');
  const load = async (end = false) => {
    if (busy) { again = { end: end || again?.end }; return; }
    busy = true;
    const atEnd = end || follow || box.scrollTop + box.clientHeight >= box.scrollHeight - 8;
    try {
      const got = await journalOf(unit, count);
      if (!ctx.alive()) return;
      entries = got;
      err.replaceChildren();
      box.replaceChildren(...(entries.length ? entries.map(line) : [h('li', h('span', t('sys.journal_empty')))]));
      if (atEnd) box.scrollTop = box.scrollHeight;
    } catch (e) {
      if (!ctx.alive() || e?.status === 401) return;
      err.replaceChildren(errorBox(e, () => load(true)));
      if (!entries) box.replaceChildren(h('li', h('span', t('sys.journal_empty'))));
    } finally {
      busy = false;
      if (again && ctx.alive()) { const { end: e } = again; again = null; load(e); }
    }
  };
  const id = uid('follow');
  const tools = h('div.s-tools',
    select({ options: [{ value: 200, label: t('svc.last_n', { n: num(200) }) }, { value: 1000, label: t('svc.last_n', { n: num(1000) }) }], value: count, label: t('svc.lines'), testid: 'journal-lines', onChange: (v) => { count = Number(v) || 200; load(true); } }),
    h('label.s-follow', h('span', { id }, t('svc.follow')), switchEl({ checked: false, labelledby: id, testid: 'journal-follow', onChange: (on) => { follow = on; if (on) load(true); } })),
    h('span.spacer'),
    button({ label: t('svc.refresh'), icon: 'refresh', small: true, testid: 'journal-refresh', onClick: () => load(true) }),
    button({ label: t('common.copy'), icon: 'copy', small: true, testid: 'journal-copy', onClick: () => copyText((entries || []).map((e) => `${lineTime(e.time)}  ${e.message || ''}`).join('\n')) }));
  body.append(h('section.s-journal', { 'data-testid': 'journal-panel' }, tools, err, box));
  load(true);
  ctx.every(5000, () => { if (follow) load(); });
}
