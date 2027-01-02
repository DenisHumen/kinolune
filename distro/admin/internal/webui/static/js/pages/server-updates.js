// SPDX-License-Identifier: MPL-2.0
// Updates of the system: three versions side by side (the one that was, the one that runs, the one
// that can come), what is new, how to update. Shown by the page of the server and of the system.

import { ApiError, del, post, put } from '../api.js';
import { store } from '../store.js';
import {
  bar, buildDate, button, bytes, confirmDialog, currentLang, date, dateTime, errText, facts, failed, field, fold, ghosts, h, has, icon, keepFocus, nextVersion, osFullName, osVersion, panel,
  percent, say, select, settingRow, spinner, t, toast, updErrText, when,
} from '../ui.js';
import { confirmed, shareOf, wait } from './server-power.js';

const RELEASES_URL = 'https://github.com/DenisHumen/kinolune/releases';
const refresh = () => store.refresh(['update', 'updateStatus']);

const versionOf = (d) => (d ? d.version || (d.digest || '').slice(0, 19) : '');
/** The name inside a sentence: versions of one release differ by their build. */
export const fullName = (d) => (d?.version ? osFullName(d.version) : versionOf(d));
/** The short name of a version that can come. */
export const nextName = (store) => nextVersion(store.data('system')?.os_version, store.data('update')?.available?.version);

const LEVEL = { available: 'ok', downloaded: 'ok', staged: 'ok', 'rollback-queued': 'warn' };
const stateWord = (s) => t({
  'up-to-date': 'upd.state.up-to-date', available: 'upd.state.available', downloaded: 'upd.state.downloaded', staged: 'upd.state.staged', 'rollback-queued': 'upd.state.rollback-queued',
}[s] || 'upd.state.unknown');
const runningWord = (k) => ({ check: t('node.op_check'), download: t('node.op_download'), apply: t('node.op_apply'), switch: t('node.op_switch'), rollback: t('node.op_rollback') }[k] || t('node.op_other'));
const failWord = (k) => ({ check: t('upd.fail.check'), download: t('upd.fail.download'), apply: t('upd.fail.apply'), switch: t('upd.fail.switch'), rollback: t('upd.fail.rollback') }[k] || t('upd.not_done'));

/**
 * One request at a time. The page is drawn again at every answer of the server, so from the click until
 * the server shows its work (or 3 s after the answer) every button is held, and the one at work turns.
 */
function guard(ctx) {
  let key = '';
  let until = 0;
  let timer = 0;
  const redraw = () => { if (ctx.alive()) store.touch(['updateStatus']); };
  ctx.onCleanup(() => clearTimeout(timer));
  return {
    at: () => (key && (until === 0 || Date.now() < until) ? key : ''),
    seen: () => { if (until) key = ''; },
    run: (k, fn) => async () => {
      if (key && (until === 0 || Date.now() < until)) return;
      key = k;
      until = 0;
      let sent = false;
      try { sent = (await fn()) !== false; } finally {
        if (sent) { until = Date.now() + 3000; clearTimeout(timer); timer = setTimeout(redraw, 3050); } else key = '';
        redraw();
      }
    },
  };
}

// --- what can be done -------------------------------------------------------------------------------

function actionsOf(ctx, s) {
  const u = s.update || {};
  const v = fullName(u.available) || fullName(s.staged);
  const done = async (text) => { toast(text, 'ok'); await refresh(); };
  return {
    check: async () => { await post('/api/v1/system/update/check', undefined, { label: t('node.task_check') }); await refresh(); },
    download: async () => { await post('/api/v1/system/update/download', undefined, { label: t('node.task_download', { v }) }); await refresh(); },
    night: async () => { await post('/api/v1/system/update/apply', { when: 'maintenance' }, { label: t('node.task_apply_window', { v }) }); await done(t('upd.scheduled')); },
    cancel: async () => { await del('/api/v1/system/update/apply', undefined, { label: t('node.task_cancel_window') }); await done(t('common.done')); },
    apply: async () => {
      if (!(await confirmed(ctx, '/api/v1/system/update/apply', { when: 'now' }, t('node.task_apply', { v }), () => ({
        title: t('node.apply_q', { v }), ok: t('upd.apply_now_ok'), testid: 'confirm-apply',
        points: [['clock', t('upd.point_time')], ['television', t('power.stops_films')], ['history', t('upd.point_back')], ['check', t('upd.point_files')]],
      })))) return false;
      return wait(ctx, { title: t('upd.going', { v: osVersion(u.available?.version || s.staged?.version).release || v }), what: 'update' });
    },
    rollback: async () => {
      const to = fullName(s.rollback);
      if (!(await confirmed(ctx, '/api/v1/system/update/rollback', { reboot: true }, t('node.task_rollback', { v: to }), () => ({
        title: t('node.rollback_q', { v: to }), ok: t('upd.rollback_ok'), danger: true, testid: 'confirm-rollback',
        points: [['clock', t('upd.point_time')], ['television', t('power.stops_films')], ['check', t('upd.point_files_stay')], ['history', t('upd.point_settings_back')]],
      })))) return false;
      return wait(ctx, { title: t('upd.going_back', { v: osVersion(s.rollback?.version).release || to }), what: 'update' });
    },
  };
}

// --- the versions -------------------------------------------------------------------------------------

/** One version on the line: its name, what it is now, its build. */
function version(v, { cls, word, note, testid, action }) {
  const { release, build } = osVersion(v);
  const made = buildDate(v);
  const id = (el) => h(el, { 'data-testid': testid, title: release ? t('node.image') : null }, build || '—');
  return h('li', { class: cls }, h('b', release || (made ? t('node.build_of', { date: date(made) }) : id('span'))), h('span', word), note ? h('small', note) : null,
    release || made ? h('small', release && made ? `${t('node.build_of', { date: date(made) })}, ` : null, id('code')) : null, action || null);
}

function line(s, u, btn) {
  const same = s.staged && versionOf(s.staged) === versionOf(u.available);
  const size = u.rollout?.size ? t('upd.size_short', { size: bytes(u.rollout.size) }) : '';
  const ready = u.state === 'staged' ? t('upd.at_restart') : '';
  return h('ol.vers',
    s.rollback ? version(versionOf(s.rollback), {
      cls: '', testid: 'upd-previous', word: t('upd.was'), note: u.state === 'rollback-queued' ? t('upd.at_restart') : t('upd.kept'),
      action: btn('rollback', { label: t('upd.rollback'), small: true, testid: 'upd-rollback' }),
    }) : null,
    version(s.booted?.version || u.current_version || s.os_version || '', { cls: 'on', testid: 'upd-current', word: t('upd.runs') }),
    u.available ? version(versionOf(u.available), {
      cls: 'new', testid: 'upd-available', word: u.state === 'staged' ? t('upd.ready') : u.state === 'downloaded' ? t('upd.have') : t('upd.fresh'), note: ready || (u.state === 'available' ? size : ''),
    }) : null,
    s.staged && !same && u.state !== 'rollback-queued' ? version(versionOf(s.staged), { cls: 'new', testid: 'upd-staged', word: t('upd.ready'), note: t('upd.at_restart') }) : null);
}

/** What went wrong last time, above everything: what failed, that files are safe, what to do. */
function troubles(s, u) {
  // The system's own words are English and long: they are for whoever helps.
  const card = (title, text, testid, raw) => h('section.cause', { 'data-testid': testid }, h('h2', title), text ? h('p', text) : null, raw ? fold(t('upd.raw'), h('pre.code', raw)) : null);
  const e = u.last_error;
  const said = e && e.code && has(`upd.err.${e.code}`);
  const la = s.last_apply;
  return [
    e ? card(failWord(e.op), `${said ? updErrText(e) : t('upd.fail.later')} ${t('upd.fail.safe')}`, 'upd-error', said ? '' : e.message) : null,
    la?.result === 'not-booted' ? card(t('upd.not_booted', { v: fullName(la) }), t('upd.not_booted_text')) : u.failed && u.available ? card(t('upd.failed_title', { v: fullName(u.available) }), t('upd.failed_text')) : null,
    s.bootc_error ? card(t('upd.bootc'), t('upd.fail.later'), 'upd-bootc', s.bootc_error) : null,
    u.state === 'rollback-queued' ? card(t('upd.state.rollback-queued'), t('upd.rollback_queued')) : null,
  ];
}

function news(u) {
  const notes = u.rollout?.notes || {};
  const text = notes[currentLang()] || notes.en || Object.values(notes)[0] || '';
  return text ? h('p.s-notes', { 'data-testid': 'upd-notes' }, text) : null;
}
const releases = () => h('a.ln', { href: RELEASES_URL, target: '_blank', rel: 'noopener noreferrer' }, t('upd.notes'), ' ', icon('external-link', 'trail'));

function view(ctx, s, error, g) {
  const u = s.update || {};
  const op = u.operation;
  const state = u.state || 'unknown';
  const acts = actionsOf(ctx, s);
  const at = g.at() || (op ? { switch: 'apply' }[op.kind] || op.kind : '');
  // Held, never disabled: a button keeps its focus while the page is drawn again.
  const btn = (k, opts) => button({ ...opts, onClick: g.run(k, acts[k]), held: Boolean(at), busyNow: at === k });
  const can = ['available', 'downloaded', 'staged'].includes(state);
  const share = op ? shareOf(op) : NaN;
  const night = s.settings?.window ? s.settings.window.split('-')[0] : '';

  const now = h('div.s-state', { 'data-testid': 'upd-state', 'data-state': state },
    op ? h('p.say', { 'data-testid': 'upd-op', role: 'status' }, spinner(), h('span', runningWord(op.kind)), Number.isFinite(share) ? h('span.num', percent(share)) : null)
      : h('p', say(LEVEL[state] || (state === 'up-to-date' ? 'ok' : 'unknown'), stateWord(state)), u.last_check ? h('small', ` ${t('upd.checked', { when: when(u.last_check) })}`) : null),
    btn('check', { label: t('node.check_now'), icon: 'refresh', small: true, testid: 'upd-check' }),
    Number.isFinite(share) ? bar(share) : null);

  return [
    ...troubles(s, u),
    error && !store.health.offline ? h('p.caption', { role: 'status' }, `${t('state.stale')}. ${errText(error)}`) : null,
    panel({ title: t('upd.versions'), testid: 'upd-panel', cls: 's-flat' }, now, line(s, u, btn), u.older ? h('p.caption', t('upd.older', { v: fullName(u.older) })) : null),
    can ? panel({ title: t('upd.whats_new', { v: nextVersion(s.booted?.version || s.os_version, u.available?.version || s.staged?.version) || fullName(u.available || s.staged) }), tools: releases(), testid: 'upd-whats-new', cls: 's-flat' }, news(u),
      u.pending_apply ? h('p.s-plan', icon('clock'), h('span', s.next_window ? t('upd.plan_at', { when: dateTime(s.next_window) }) : t('upd.scheduled'))) : null,
      h('div.go.s-after', btn('apply', { label: t('upd.apply_now'), kind: 'primary', testid: 'upd-apply' }),
        u.pending_apply ? btn('cancel', { label: t('upd.cancel_window'), kind: 'ghost', testid: 'upd-cancel-window' })
          : btn('night', { label: night ? t('upd.night_at', { time: night }) : t('upd.apply_window'), testid: 'upd-apply-window' }),
        state === 'available' ? btn('download', { label: t('upd.only_download'), kind: 'ghost', testid: 'upd-download' }) : null)) : null,
  ];
}

// --- how to update --------------------------------------------------------------------------------------

/** Rows that save themselves. Answers of the server change a row only while nobody is at it. */
function settings() {
  const save = async (body) => { await put('/api/v1/system/update/settings', body, { label: t('node.task_upd_settings') }); toast(t('common.saved'), 'ok'); await refresh(); };
  let was = null;
  let saving = false;

  const auto = select({ options: [{ value: 'off', label: t('upd.auto.off') }, { value: 'download', label: t('upd.auto.download') }, { value: 'install', label: t('upd.auto.install') }], testid: 'upd-auto', label: t('node.upd_auto') });
  const from = h('input', { type: 'time', 'data-testid': 'upd-window-from' });
  const to = h('input', { type: 'time', 'data-testid': 'upd-window-to' });
  const [fromF, toF] = [field({ label: t('upd.from'), control: from }), field({ label: t('upd.to'), control: to })];
  const err = h('p.er', { role: 'alert' });
  const windowOf = () => (from.value && to.value ? `${from.value}-${to.value}` : '');

  const keep = async (what, body) => {
    if (saving) return;
    saving = true;
    err.textContent = '';
    try { await save(body); Object.assign(was, body); } catch (e) {
      err.textContent = what === 'window' && e instanceof ApiError && e.code === 'bad_request' ? t('node.window_bad') : errText(e);
      if (what === 'auto') auto.value = was.auto;
    } finally { saving = false; }
  };
  auto.addEventListener('change', () => keep('auto', { auto: auto.value }));
  // A time is complete only when the person leaves it: every key of it is a "change" in some browsers.
  const times = h('div.s-times', { role: 'group', 'aria-label': t('upd.window') }, fromF, toF);
  const commit = () => { const w = windowOf(); if (was && w !== was.window && (w || (!from.value && !to.value))) keep('window', { window: w }); };
  times.addEventListener('focusout', (ev) => { if (!times.contains(ev.relatedTarget)) commit(); });
  times.addEventListener('keydown', (ev) => { if (ev.key === 'Enter') commit(); });

  const beta = settingRow({
    title: t('upd.beta'), description: t('upd.beta_text'), testid: 'upd-beta',
    onChange: async (on) => {
      if (!(await confirmDialog({ title: on ? t('upd.beta_on_q') : t('upd.beta_off_q'), text: t('upd.channel_text'), ok: on ? t('upd.beta_on') : t('upd.beta_off'), testid: 'confirm-channel' }))) throw new ApiError(0, 'aborted', 'aborted');
      await save({ channel: on ? 'beta' : 'stable' });
    },
  });
  const betaInput = beta.querySelector('input');
  const el = panel({ title: t('upd.how'), testid: 'upd-settings', cls: 's-flat' },
    settingRow({ title: t('node.upd_auto'), control: auto }),
    settingRow({ title: t('upd.window'), description: t('upd.settings_hint'), control: times }), err, beta);
  el.hidden = true;
  return {
    el,
    sync(st) {
      const next = { auto: st.auto || 'off', window: st.window || '', channel: st.channel || 'stable' };
      el.hidden = false;
      if (betaInput.getAttribute('aria-busy') !== 'true') betaInput.checked = next.channel === 'beta';
      if (saving) return;
      if (document.activeElement !== auto) auto.value = next.auto;
      if (!times.contains(document.activeElement)) [from.value, to.value] = next.window.split('-').concat('').slice(0, 2);
      was = next;
    },
  };
}

const resultWord = (r) => ({ pending: t('upd.result.pending'), booted: t('upd.result.booted'), 'not-booted': t('upd.result.not-booted'), 'rolled-back': t('upd.result.rolled-back') }[r] || r || '');

/** The tab: updates(body, ctx). */
export function updates(body, ctx) {
  const top = h('div.body');
  const more = h('div.body');
  const form = settings();
  const g = guard(ctx);
  top.append(ghosts(5));
  body.append(top, form.el, more);
  ctx.watch(['updateStatus'], (store_) => {
    const st = store_.get('updateStatus');
    if (!st.data) {
      if (st.error) top.replaceChildren(failed({ title: t('upd.unread'), text: t('upd.unread_text'), error: st.error, onRetry: refresh }));
      return;
    }
    const s = st.data;
    if (s.update?.operation) g.seen();
    keepFocus(top, () => top.replaceChildren(...view(ctx, s, st.error, g).filter(Boolean)));
    form.sync(s.settings || {});
    const la = s.last_apply;
    more.replaceChildren(...(la ? [panel({ title: t('upd.last_apply') }, facts([[['not-booted', 'rolled-back'].includes(la.result) ? 'history' : 'check', fullName(la), `${dateTime(la.at)}, ${resultWord(la.result)}`]]))] : []));
  });
}
