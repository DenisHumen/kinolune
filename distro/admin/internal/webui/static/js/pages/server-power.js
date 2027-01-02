// SPDX-License-Identifier: MPL-2.0
// Restart, power off, and the whole screen while the server is away: the logo and one line, like at boot.
// The same screen stands while the system changes its version (server-updates.js).

import { register } from '../actions.js';
import { ApiError, post, waitForService } from '../api.js';
import { store } from '../store.js';
import { baysItem } from './disk-actions.js';
import { accessActions } from './server-access.js';
import { serverActions, systemActions } from './system-settings.js';
import { art, button, closeAllDialogs, confirmDialog, h, has, percent, svcTitle, t, tasks } from '../ui.js';

// --- work that a restart would stop -----------------------------------------------------------

const who = (x) => { const w = String(x || ''); return has(`svc.name.${w}.service`) ? svcTitle(`${w}.service`) : svcTitle(w) || '—'; };

/** One line of it. Our own reasons are known cases; any other is a raw English string of systemd. */
function workLine(i) {
  const pool = i.who === 'kinolune-storage' && /^(.+): (rebuilding|checking|changing)$/.exec(String(i.why || ''));
  if (pool) return h('li', t(`power.inhibit_${pool[2]}`, { pool: pool[1] }));
  if (i.who === 'alpha-media') return h('li', t(i.why === 'recording' ? 'power.inhibit_recording' : 'power.inhibit_watching'));
  return h('li', who(i.who), i.why ? [' ', h('span.mono', i.why)] : null);
}
const workList = (list) => (list.length ? h('div.s-work', h('b', t('power.inhibitors')), h('ul', list.map(workLine))) : null);

// --- the question ------------------------------------------------------------------------------

/** What the server wants confirmed (409 by design: a step, not a task), or null when it did it at once. */
async function ask(path, body, label) {
  try {
    await post(path, body, { label, task: false });
    return null;
  } catch (e) {
    if (!(e instanceof ApiError) || e.body?.error !== 'confirmation_required') throw e;
    return e.body;
  }
}

/**
 * A request that stops the server: confirmed(ctx, path, body, label, question) → false when the person
 * said no. question(list) → the fields of confirmDialog; list is the work it would stop.
 * The window may stay open longer than the token of the server lives: then there is a new token with
 * the work of that moment, and when it is other work, the person is asked again.
 */
export async function confirmed(ctx, path, body, label, question) {
  const work = (x) => JSON.stringify((x.inhibitors || []).map((i) => [i.who, i.why, i.mode]).sort());
  let first = await ask(path, body, label);
  let agreed = null;
  while (first && work(first) !== agreed) {
    const until = Date.now() + (first.expires_in || 60) * 1000;
    if (!(await confirmDialog({ ...question(), extra: workList(first.inhibitors || []) })) || !ctx.alive()) return false;
    agreed = work(first);
    if (Date.now() > until - 2000) first = await ask(path, body, label);
  }
  if (first) await post(path, { ...body, confirm: first.confirm_token }, { label });
  return true;
}

export async function power(ctx, action) {
  const reboot = action === 'reboot';
  const label = reboot ? t('power.reboot') : t('power.poweroff');
  const yes = await confirmed(ctx, `/api/v1/power/${action}`, undefined, label, () => ({
    title: reboot ? t('node.reboot_q') : t('node.poweroff_q'), ok: reboot ? t('power.reboot_ok') : t('power.poweroff_ok'), danger: true, testid: `confirm-${action}`,
    points: reboot
      ? [['clock', t('power.reboot_time')], ['television', t('power.stops_films')], ['check', t('power.reboot_files')]]
      : [['power', t('power.poweroff_back')], ['television', t('power.stops_films')], ['check', t('power.reboot_files')]],
  }));
  if (!yes) return;
  if (reboot) await wait(ctx, { title: t('power.reboot_going'), what: 'reboot' });
  else screen({ art: art.server('off'), title: t('power.poweroff_going'), text: t('power.poweroff_done'), testid: 'poweroff' });
}

// --- the screen without the frame ----------------------------------------------------------------

/** Takes the whole window. Returns { title, text, bar(share | null), more(node) } to change it in place. */
function screen({ art: picture, title, text, progress = false, testid }) {
  closeAllDialogs();
  const h1 = h('h1', { tabIndex: -1 }, title);
  const line = h('p', { role: 'status' }, text);
  const fill = h('i');
  const pb = progress ? h('div.pb', { role: 'progressbar', 'aria-label': title }, fill) : null;
  const extra = h('div.more');
  document.getElementById('main').replaceChildren(h('div.up', { 'data-testid': testid }, picture || h('img', { src: '/static/icon.svg', alt: 'Kinolune OS', width: 120, height: 120 }), pb, h1, line, extra));
  h1.focus({ preventScroll: true });
  const put = (el, v) => { if (el.textContent !== v) el.textContent = v; };
  return {
    title: (v) => put(h1, v),
    text: (v) => put(line, v),
    bar: (v) => {
      const known = Number.isFinite(v);
      pb.classList.toggle('run', !known);
      fill.style.width = known ? percentOf(v) : '';
      if (known) { pb.setAttribute('aria-valuenow', String(Math.round(v * 100))); pb.setAttribute('aria-valuetext', percent(v)); } else { pb.removeAttribute('aria-valuenow'); pb.removeAttribute('aria-valuetext'); }
    },
    more: (node) => extra.replaceChildren(...(node ? [node] : [])),
  };
}
const percentOf = (v) => `${Math.round(Math.max(0, Math.min(1, v)) * 100)}%`;

/** How far the running operation of the updater is, 0..1, or NaN. */
export const shareOf = (op) => { const p = Number(op?.progress ?? NaN); return p > 1 ? p / 100 : p; };

const LONG = 5 * 60 * 1000;
/**
 * Waits for the server to come back and opens the page again: wait(ctx, { title, what: 'reboot' | 'update' }).
 * An update that failed before the restart gives the frame back: the page of updates says why.
 */
export async function wait(ctx, { title, what }) {
  const s = screen({ title, text: t('reboot.hint'), progress: true, testid: 'reboot' });
  s.bar(null);
  const id = tasks.start({ label: t('node.task_wait') });
  const errorOf = () => JSON.stringify(store.data('updateStatus')?.update?.last_error ?? null);
  const before = errorOf();
  let left = false;
  let downAt = 0;
  const giveUp = () => {
    left = true;
    tasks.finish(id, { error: t('upd.not_done') });
    dispatchEvent(new HashChangeEvent('hashchange'));
  };
  const look = async () => {
    await store.refresh(['updateStatus']);
    const op = store.data('updateStatus')?.update?.operation;
    if (left || downAt) return;
    if (op) s.bar(shareOf(op));
    if (op?.kind === 'download') s.text(t('upd.step_download')); else if (op) s.text(t('upd.step_install'));
    if (!op && errorOf() !== before) giveUp();
  };
  const back = await waitForService({
    onTick: ({ up, wentDown }) => {
      if (left) return;
      if (wentDown && !downAt) { downAt = Date.now(); s.bar(null); s.text(t('reboot.hint')); }
      if (!up && Date.now() - downAt > LONG) {
        s.title(t('reboot.long'));
        s.text(what === 'update' ? t('reboot.long_update') : t('reboot.timeout'));
        s.more(button({ label: t('reboot.check'), icon: 'refresh', onClick: () => location.reload() }));
      } else if (!wentDown && what === 'update') look().catch(() => {});
    },
  });
  if (left) return;
  if (back) { tasks.finish(id); location.reload(); return; }
  tasks.finish(id, { error: t('reboot.timeout') });
  s.title(t('reboot.long'));
  s.text(t('reboot.timeout'));
  s.more(button({ label: t('reboot.check'), icon: 'refresh', onClick: () => location.reload() }));
}

// --- what can be done with the server --------------------------------------------------------------

export const cockpitUrl = () => `https://${location.hostname}:9090/`;
export const openingOf = (name) => (store.data('firewall')?.openings || []).find((o) => o.name === name);

const powerGroups = (ctx) => [
  [{ id: 'reboot', label: t('power.reboot'), hint: t('node.reboot_hint'), icon: 'refresh', testid: 'node-reboot', run: () => power(ctx, 'reboot') }],
  [{ id: 'poweroff', label: t('power.poweroff'), hint: t('node.poweroff_hint'), icon: 'power', danger: true, testid: 'node-poweroff', run: () => power(ctx, 'poweroff') }],
];
register('server', (ctx) => [
  [
    { id: 'updates', label: t('tab.updates'), hint: t('node.updates_hint'), icon: 'download', href: '#/node/updates' },
    openingOf('cockpit')?.open ? { id: 'cockpit', label: t('adv.open'), hint: t('node.cockpit_hint'), icon: 'terminal', href: cockpitUrl(), external: true, testid: 'node-cockpit' } : null,
    baysItem(),
  ],
  ...serverActions(),
  ...powerGroups(ctx),
]);
register('system', (ctx) => [...systemActions(), ...accessActions(ctx), ...powerGroups(ctx)]);
