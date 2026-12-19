// SPDX-License-Identifier: MPL-2.0
// Services (DIST-040 spec §4.8): the group (#/services) and one service
// (#/services/<unit>) with the tabs Summary and Log. Power actions are not here:
// they live only in the node header.

import { get, post, waitForService } from '../api.js';
import { levels, worst } from '../store.js';
import {
  button, currentLang, date, dateTime, empty, errorBox, fail, h, has, kv, linkButton, lamp, num, objectPage, panel, relTime, select,
  sr, status, switchEl, t, table, time, tn, toast, uid, confirmDialog, alert, errText, copyText,
} from '../ui.js';

/** The localized title of a unit (svc.name.<unit>), else the unit name. */
export const serviceTitle = (u) => (has(`svc.name.${u.name || u}`) ? t(`svc.name.${u.name || u}`) : (u.name || u));

const ADMIN_UNIT = 'alpha-admin.service';
const svcHref = (unit, tab) => `#/services/${encodeURIComponent(unit)}${tab ? `/${tab}` : ''}`;

// --- words ----------------------------------------------------------------------------------

/** Lamp level names for the header dot (keys written literally for the i18n check). */
const LEVEL_WORD = {
  ok: () => t('level.ok'), warn: () => t('level.warn'), bad: () => t('level.bad'), off: () => t('level.off'), unknown: () => t('level.unknown'),
};
const levelWord = (lv) => (LEVEL_WORD[lv] || LEVEL_WORD.unknown)();

/** "Running" / "Failed" / "Starting…" / "Stopping…" / "Stopped" / "Not installed". */
function stateWord(u) {
  if (!u) return t('level.unknown');
  if (u.load_state === 'not-found') return t('svc.missing');
  switch (u.active_state) {
    case 'active': return t('svc.active');
    case 'failed': return t('svc.failed');
    case 'activating':
    case 'reloading': return t('svc.starting');
    case 'deactivating': return t('svc.stopping');
    default: return t('svc.inactive');
  }
}

/** unit_file_state → "Yes" / "No" / "Static" / "Masked" (raw value only for unknown states). */
function enabledWord(s) {
  if (!s) return '—';
  if (s.startsWith('enabled') || s.startsWith('linked') || s === 'alias') return t('svc.yes');
  if (s === 'disabled') return t('svc.no');
  if (s === 'static' || s === 'indirect' || s === 'generated' || s === 'transient') return t('svc.static');
  if (s.startsWith('masked')) return t('svc.masked');
  return s;
}

/** The service Result property (systemd) in words; unknown values stay raw. */
const RESULT = {
  success: () => t('svc.result.success'),
  'exit-code': () => t('svc.result.exit_code'),
  signal: () => t('svc.result.signal'),
  'core-dump': () => t('svc.result.core_dump'),
  timeout: () => t('svc.result.timeout'),
  watchdog: () => t('svc.result.watchdog'),
  'start-limit-hit': () => t('svc.result.start_limit_hit'),
  'oom-kill': () => t('svc.result.oom_kill'),
  resources: () => t('svc.result.resources'),
};
const resultWord = (r) => (r ? (RESULT[r] ? RESULT[r]() : r) : '');

/** "Running since 25 Nov" (or only the state when the time is unknown). */
const stateSince = (u) => (u && u.since ? t('svc.state_since', { state: stateWord(u), date: date(u.since) }) : stateWord(u));

/** A relative time with the full date as a tooltip. */
const since = (s) => (s ? h('span', { title: dateTime(s) }, relTime(s)) : '—');

/** Restarts: plain number, highlighted above 2 (CSSOM colour from the status token, never a literal). */
function restartsCell(n) {
  const v = Number(n) || 0;
  return h(v > 2 ? 'span.warn-text' : 'span', v > 2 ? { title: t('svc.restarts_often') } : {}, num(v));
}

// --- actions --------------------------------------------------------------------------------

/**
 * Restarts a unit. The web admin itself asks first ("The admin page will
 * reload."), then waits for the service to come back and reloads the page.
 */
async function restart(ctx, u) {
  const name = serviceTitle(u);
  const label = t('sys.restart_named', { name });
  const isAdmin = (u.name || u) === ADMIN_UNIT;
  if (isAdmin && !(await confirmDialog({ title: label, text: t('sys.restart_admin'), ok: label }))) return;
  try {
    await post(`/api/v1/services/${encodeURIComponent(u.name || u)}/restart`, undefined, { label });
  } catch (e) {
    // Restarting the admin may cut the answer off: that is the expected outcome.
    if (!(isAdmin && e && (e.code === 'network' || e.code === 'timeout'))) throw e;
  }
  if (isAdmin) {
    await waitForService({ timeoutMs: 90 * 1000 });
    location.reload();
    return;
  }
  toast(t('sys.restarted', { name }), 'ok');
  if (ctx.alive()) await ctx.refresh(['services', `svc:${u.name || u}`]);
}

function rowActions(ctx, u) {
  const name = serviceTitle(u);
  return [
    u.restartable ? {
      label: t('sys.restart_named', { name }), icon: 'refresh',
      onSelect: () => restart(ctx, u).catch(fail),
    } : null,
    { label: t('sys.open_log'), icon: 'list', onSelect: () => { location.hash = svcHref(u.name, 'journal'); } },
  ].filter(Boolean);
}

// --- header helpers (kept local; the header is built once, then patched) ---------------------

/** Replaces the header dot and fact in place (objectPage builds the header only once). */
function patchHeader(main, level, fact) {
  const head = main.querySelector('header.objhead');
  if (!head) return;
  const dot = head.querySelector(':scope > .dot');
  if (dot) dot.replaceWith(lamp(level, levelWord(level)));
  const f = head.querySelector(':scope > .fact');
  if (f && f.textContent !== fact) f.textContent = fact;
}

/** Shows `node` in `slot` unless it is already there (keeps tables and focus between polls). */
const show = (slot, node) => { if (slot.firstChild !== node || slot.childNodes.length !== 1) slot.replaceChildren(node); };

// --- #/services -----------------------------------------------------------------------------

const groupFact = (list) => {
  const failed = list.filter((u) => u.active_state === 'failed').length;
  const all = tn('svc.count', list.length);
  return failed ? `${all} · ${tn('svc.failed_n', failed)}` : all;
};

export async function group(main, ctx) {
  const first = ctx.store.data('services');
  const list0 = (first && first.services) || [];
  objectPage(main, {
    ctx,
    level: first ? worst(...list0.map(levels.service)) : 'unknown',
    levelLabel: levelWord(first ? worst(...list0.map(levels.service)) : 'unknown'),
    name: t('tree.services'),
    fact: first ? groupFact(list0) : t('common.loading'),
    testid: 'services-head',
  });
  const content = main.querySelector('.content');

  const tbl = table({
    testid: 'services',
    label: t('tree.services'),
    columns: [
      { key: 'name', label: t('svc.col.name'), render: (u) => serviceTitle(u), value: (u) => serviceTitle(u) },
      { key: 'unit', label: t('svc.col.unit'), mono: true, opt: true, render: (u) => u.name },
      { key: 'state', label: t('sys.state'), status: true, render: (u) => status(levels.service(u), stateWord(u)) },
      { key: 'enabled', label: t('svc.col.enabled'), opt: true, meta: false, render: (u) => enabledWord(u.unit_file_state) },
      { key: 'since', label: t('svc.col.since'), opt: true, render: (u) => since(u.since) },
      { key: 'pid', label: t('svc.col.pid'), num: true, opt: true, meta: false, render: (u) => (u.main_pid ? String(u.main_pid) : '—') },
      { key: 'restarts', label: t('svc.col.restarts'), num: true, render: (u) => restartsCell(u.restarts), meta: (u) => (Number(u.restarts) > 0 ? tn('svc.restarts_meta', Number(u.restarts)) : null) },
    ],
    rows: [],
    key: (u) => u.name,
    href: (u) => svcHref(u.name),
    actions: (u) => rowActions(ctx, u),
    actionsLabel: (u) => t('common.actions_for', { name: serviceTitle(u) }),
    empty: t('svc.none'),
  });
  const slot = h('div.stack.tight');
  const warnSlot = h('div');
  content.append(panel({ title: t('sys.services'), testid: 'services-panel' }, warnSlot, slot));

  ctx.watch(['services'], (s) => {
    const st = s.get('services');
    if (!st.data && st.error) {
      patchHeader(main, 'unknown', t('status.unknown'));
      show(slot, errorBox(st.error, () => ctx.refresh(['services'])));
      warnSlot.replaceChildren();
      return;
    }
    if (!st.data) return;
    const list = [...(st.data.services || [])];
    // Failed first, then the rest in their usual order (alphabetical by title).
    list.sort((a, b) => (b.active_state === 'failed') - (a.active_state === 'failed')
      || serviceTitle(a).localeCompare(serviceTitle(b), currentLang()));
    patchHeader(main, list.length ? worst(...list.map(levels.service)) : 'ok', groupFact(list));
    warnSlot.replaceChildren(...(st.error ? [alert('warn', errText(st.error))] : []));
    tbl.update(list);
    show(slot, tbl);
  });
}

// --- #/services/<unit> ----------------------------------------------------------------------

export async function service(main, ctx) {
  const unit = ctx.params.unit;
  const tab = ctx.params.tab === 'journal' ? 'journal' : 'summary';
  const detailKey = ctx.store.define(`svc:${unit}`, { path: `/api/v1/services/${encodeURIComponent(unit)}` });
  const fromList = () => ((ctx.store.data('services') || {}).services || []).find((x) => x.name === unit) || null;
  const current = () => ctx.store.data(detailKey) || fromList();

  // The list says whether the unit can be restarted: make sure it is in before the header is built.
  if (!current()) await ctx.refresh(['services']);
  if (!ctx.alive()) return;
  const u0 = current();
  const name = serviceTitle(unit);
  const lv0 = u0 ? levels.service(u0) : 'unknown';
  const restartable = Boolean(u0 ? u0.restartable : false);
  objectPage(main, {
    ctx,
    level: lv0,
    levelLabel: levelWord(lv0),
    name,
    fact: u0 ? `${unit} · ${stateSince(u0)}` : unit,
    actions: restartable ? [{ label: t('sys.restart'), icon: 'refresh', testid: 'svc-restart', onClick: () => restart(ctx, current() || { name: unit }) }] : [],
    tabs: [
      { id: 'summary', label: t('tab.summary'), href: svcHref(unit) },
      { id: 'journal', label: t('sys.journal_tab'), href: svcHref(unit, 'journal') },
    ],
    active: tab,
    testid: 'service-head',
  });
  const content = main.querySelector('.content');

  // Header follows both sources (the detail is fresher; the list arrives first).
  ctx.watch(['services', detailKey], () => {
    const u = current();
    if (u) patchHeader(main, levels.service(u), `${unit} · ${stateSince(u)}`);
  });

  if (tab === 'journal') {
    logTab(content, ctx, unit, name);
    return;
  }

  const slot = h('div.stack');
  content.append(slot);
  const sheet = h('div');
  const pnl = panel({ title: t('svc.details'), testid: 'service-summary' }, sheet);
  ctx.watch(['services', detailKey], (s) => {
    const d = s.get(detailKey);
    const u = current();
    if (!u) {
      if (d.error && d.error.status === 404) {
        show(slot, panel({ title: t('svc.details') }, empty(t('svc.not_found'), linkButton({ label: t('svc.all'), href: '#/services', small: true }))));
      } else if (d.error) {
        show(slot, panel({ title: t('svc.details') }, errorBox(d.error, () => ctx.refresh([detailKey]))));
      }
      return;
    }
    const lv = levels.service(u);
    const stateVal = h('span.row', status(lv, stateWord(u)), u.sub_state ? h('span.muted.mono', u.sub_state) : null);
    sheet.replaceChildren(h('div.stack.tight',
      d.error && d.data ? alert('warn', errText(d.error)) : null,
      kv([
        [t('sys.state'), stateVal, { testid: 'svc-state' }],
        [t('sys.since'), u.since ? `${dateTime(u.since)} (${relTime(u.since)})` : '—'],
        [t('svc.kv.pid'), u.main_pid ? String(u.main_pid) : '—'],
        [t('svc.col.restarts'), restartsCell(u.restarts)],
        u.result ? [t('svc.kv.result'), resultWord(u.result)] : null,
        [t('svc.kv.enabled'), enabledWord(u.unit_file_state)],
        [t('svc.col.unit'), u.name, { mono: true }],
      ])));
    show(slot, pnl);
  });
}

// --- Log tab --------------------------------------------------------------------------------

/** Priority 0–3 → bad, 4 → warn, others plain (spec §4.8). */
const prioLevel = (p) => (p <= 3 ? 'bad' : p === 4 ? 'warn' : '');

function lineTime(s) {
  const d = new Date(s);
  if (Number.isNaN(d.getTime())) return '';
  return d.toDateString() === new Date().toDateString() ? time(d, { seconds: true }) : `${date(d)} ${time(d, { seconds: true })}`;
}

function logTab(content, ctx, unit, name) {
  let lines = 200;
  let follow = false;
  let entries = [];
  let loading = false;
  let loaded = false;

  const box = h('div.journal', { tabIndex: 0, role: 'region', 'aria-label': t('svc.log_region', { name }), 'data-testid': 'journal' });
  const errSlot = h('div');

  const draw = () => {
    if (!entries.length) {
      box.replaceChildren(h('div', loaded ? t('sys.journal_empty') : t('common.loading')));
      return;
    }
    box.replaceChildren(...entries.map((e) => {
      const p = Number.isFinite(e.priority) ? e.priority : 6;
      const lv = prioLevel(p);
      return h('div.journal-line', { 'data-level': lv || null },
        lv ? sr(`${lv === 'bad' ? t('level.bad') : t('level.warn')}: `) : null,
        h('span.journal-time', lineTime(e.time)), '  ', e.message || '');
    }));
  };

  // A request asked for while one is in flight (other line count, Follow,
  // Refresh) runs once more when it ends: the newest settings always win.
  let again = false;
  let againEnd = false;
  const load = async (toEnd = false) => {
    if (loading) { again = true; againEnd = againEnd || toEnd; return; }
    loading = true;
    const atEnd = box.scrollTop + box.clientHeight >= box.scrollHeight - 8;
    try {
      const j = await get(`/api/v1/services/${encodeURIComponent(unit)}/journal?lines=${lines}`);
      if (!ctx.alive()) return;
      entries = (j && j.entries) || [];
      loaded = true;
      errSlot.replaceChildren();
      draw();
      if (toEnd || follow || atEnd) box.scrollTop = box.scrollHeight;
    } catch (e) {
      if (!ctx.alive() || (e && e.status === 401)) return;
      loaded = true;
      errSlot.replaceChildren(errorBox(e, () => load(true)));
      if (!entries.length) draw();
    } finally {
      loading = false;
      if (again && ctx.alive()) {
        const end = againEnd;
        again = false; againEnd = false;
        load(end);
      }
    }
  };

  const linesId = uid('jl');
  const followId = uid('jf');
  const tools = h('div.toolbar',
    h('span.muted', { id: linesId }, t('svc.lines')),
    (() => {
      const sel = select({
        options: [{ value: 200, label: num(200) }, { value: 1000, label: num(1000) }], value: lines,
        testid: 'journal-lines', onChange: (v) => { lines = Number(v) || 200; load(true); },
      });
      sel.setAttribute('aria-labelledby', linesId);
      return sel;
    })(),
    h('span.muted', { id: followId }, t('svc.follow')),
    switchEl({
      checked: false, labelledby: followId, testid: 'journal-follow',
      onChange: (on) => { follow = on; if (on) load(true); },
    }),
    button({ label: t('svc.refresh'), icon: 'refresh', small: true, kind: 'ghost', testid: 'journal-refresh', onClick: () => load(true) }),
    button({
      label: t('svc.copy_log'), icon: 'copy', small: true, kind: 'ghost', testid: 'journal-copy',
      onClick: () => copyText(entries.map((e) => `${lineTime(e.time)}  ${e.message || ''}`).join('\n')),
    }),
  );

  content.append(panel({ title: t('sys.journal_tab'), tools, testid: 'journal-panel' }, errSlot, box));
  draw();
  load(true);
  // "Follow": re-fetch every 5 s (paused while the browser tab is hidden; cleared on leave).
  ctx.every(5000, () => { if (follow) load(); });
}
