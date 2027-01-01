// SPDX-License-Identifier: MPL-2.0
// Who is in the web control now and who came before (DIST-067): open sessions, each can be ended,
// and the list of log-ins with the wrong passwords among them.

import { del } from '../api.js';
import { nameOf } from '../objects.js';
import { store } from '../store.js';
import { button, confirmDialog, dateTime, h, icon, live, nameCell, panel, relTime, say, t, table, tag, time, tn } from '../ui.js';

const PATH = '/api/v1/sessions';
store.define('sessions', { path: PATH, every: 10000 });

/* ---- words ---- */

const SCREEN = /^local:/;
const BROWSERS = [[/Edg(e|A|iOS)?\//, 'Edge'], [/OPR\//, 'Opera'], [/SamsungBrowser\//, 'Samsung Internet'], [/(Firefox|FxiOS)\//, 'Firefox'], [/(Chrome|CriOS|Chromium)\//, 'Chrome'], [/Version\/.*Safari\//, 'Safari']];
const SYSTEMS = [[/iPhone/, 'iPhone', 'smartphone'], [/iPad/, 'iPad', 'smartphone'], [/Tizen|Web0S|webOS|SmartTV|Android TV/i, 'TV', 'television'], [/Android/, 'Android', 'smartphone'],
  [/Windows/, 'Windows', 'laptop'], [/Mac OS X|Macintosh/, 'macOS', 'laptop'], [/CrOS/, 'ChromeOS', 'laptop'], [/Linux|X11/, 'Linux', 'laptop']];

/** What a browser calls itself → [name for a person, sign]. Only a hint: a browser may say anything. */
export function deviceOf(agent = '', addr = '') {
  if (SCREEN.test(addr)) return [t('ses.screen'), 'server'];
  const browser = BROWSERS.find(([re]) => re.test(agent))?.[1];
  const os = SYSTEMS.find(([re]) => re.test(agent));
  const sign = os?.[2] || 'globe';
  if (browser && os) return [t('ses.on', { browser, os: os[1] }), sign];
  return [browser || os?.[1] || (agent ? t('ses.program', { name: agent.split(/[\s/]/)[0] }) : t('ses.unknown_device')), sign];
}
const person = (name) => (name ? nameOf(`person/${name}`) : t('ses.unknown_name'));
const today = (s) => (new Date(s).toDateString() === new Date().toDateString() ? t('ses.today', { time: time(s) }) : dateTime(s));
const where = (addr) => (SCREEN.test(addr) ? '' : addr);

/* ---- ending ---- */

async function end(ctx, x) {
  const [device] = deviceOf(x.agent, x.addr);
  await confirmDialog({
    title: t('ses.end_q', { device }), text: [person(x.user), where(x.addr)].filter(Boolean).join(', '), ok: t('ses.end'), danger: true, testid: 'confirm-session',
    points: [['key', t('ses.end_password')], ['upload', t('ses.end_upload')]],
    run: () => del(`${PATH}/${encodeURIComponent(x.id)}`, undefined, { label: t('ses.task', { device }) }).catch((e) => { if (e.status !== 404) throw e; }), // it left by itself
  });
  if (ctx.alive()) await ctx.refresh(['sessions']);
}

const rest = () => (store.data('sessions')?.sessions || []).filter((x) => !x.current);
export async function endOthers(ctx) {
  await ctx.refresh(['sessions']);
  const list = rest();
  if (!list.length) return;
  const people = [...new Set(list.map((x) => x.user))];
  await confirmDialog({
    title: t('ses.others_q'), ok: t('ses.others'), danger: true, testid: 'confirm-sessions',
    text: tn('ses.others_n', list.length, { people: people.map(person).join(', ') }),
    points: [['check', t('ses.others_this')], ['key', t('ses.end_password')], ['upload', t('ses.end_upload')]],
    // The API ends all the sessions of one person at a time and never the one that asks.
    run: async () => { for (const user of people) await del(`${PATH}?user=${encodeURIComponent(user)}`, undefined, { label: t('ses.task_all', { name: person(user) }) }); },
  });
  if (ctx.alive()) await ctx.refresh(['sessions']);
}

/* ---- the panels ---- */

export function sessionsPanel(ctx) {
  const all = button({ label: t('ses.others'), small: true, testid: 'sessions-end-others', onClick: () => endOthers(ctx) });
  all.hidden = true;
  const box = live(ctx, ['sessions', 'users'], (d) => {
    const list = [...d.sessions].sort((a, b) => b.current - a.current || (a.last_seen < b.last_seen ? 1 : -1));
    all.hidden = list.length < 2;
    return h('ul.facts', list.map((x) => {
      const [device, sign] = deviceOf(x.agent, x.addr);
      const note = [person(x.user), where(x.addr), x.current || Date.now() - new Date(x.last_seen) < 60000 ? t('ses.now') : t('ses.seen', { when: relTime(x.last_seen) })].filter(Boolean).join(', ');
      return h('li', { 'data-key': x.id, 'data-testid': 'session', 'data-current': x.current ? 'true' : null }, icon(sign),
        h('span', h('b', device), h('small', { title: t('ses.since', { when: dateTime(x.created) }) }, note)),
        x.current ? tag(t('ses.this')) : button({ label: t('ses.end'), small: true, testid: 'session-end', ariaLabel: `${t('ses.end')}: ${device}, ${person(x.user)}`, onClick: () => end(ctx, x) }));
    }));
  }, { title: t('ses.unread'), rows: 2 });
  return panel({ title: t('ses.title'), tools: all, testid: 'sessions', anchor: 'sessions' }, box, h('p.caption', t('ses.stranger')));
}

const SHORT = 6; // the same number is in the css
export function loginsPanel(ctx) {
  const tbl = table({
    testid: 'logins', label: t('ses.logins'), key: (x) => x.key, empty: t('ses.logins_none'),
    columns: [
      { key: 'who', label: t('ses.who'), render: (x) => nameCell({ name: person(x.user), note: deviceOf(x.agent, x.addr)[0] }) },
      { key: 'state', label: t('ses.what'), status: true, render: (x) => (x.failed ? say('warn', tn('ses.failed', x.failed)) : t('ses.entered')) },
      { key: 'addr', label: t('ses.where'), render: (x) => where(x.addr) || '' },
      { key: 'time', label: t('ses.when'), render: (x) => today(x.time) },
    ],
  });
  tbl.classList.add('w-short');
  const more = button({ label: t('ses.more'), small: true, testid: 'logins-more', onClick: () => { whole = true; more.hidden = true; tbl.classList.remove('w-short'); } });
  let whole = false;
  let drawn = '';
  function draw() {
    const all = store.data('sessions')?.logins || [];
    more.hidden = whole || all.length <= SHORT;
    const key = JSON.stringify([all, (store.data('users')?.users || []).length]);
    if (key === drawn) return;
    drawn = key;
    tbl.update(all.map((x, i) => ({ ...x, key: `${x.time}|${x.user}|${x.addr}|${all.length - i}` })));
  }
  const el = panel({ title: t('ses.logins'), testid: 'logins-panel' }, live(ctx, ['sessions', 'users'], () => { draw(); return [tbl, more]; }, { title: t('ses.unread') }));
  // The panel above reads the same list and has told of the error.
  ctx.watch(['sessions'], () => { const s = store.get('sessions'); el.hidden = Boolean(s.error && !s.data); });
  return el;
}
