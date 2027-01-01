// SPDX-License-Identifier: MPL-2.0
// Wi-Fi of the server (DIST-071): the window to choose a network, the card of a network on trial,
// saved networks. Beside a cable a new network stays as soon as it works. Without one it goes back
// by itself unless somebody confirms it within a minute, just like an address (address.js).

import { ApiError, del, post } from '../api.js';
import { hostname } from '../objects.js';
import { store } from '../store.js';
import {
  alert, button, confirmDialog, dialog, errText, field, h, icon, keepFocus, linkButton, mark, num, ring, spinner, t, toast,
} from '../ui.js';

const PATH = '/api/v1/network/wifi';
export const wifiPending = (x) => Boolean(x && (x.state === 'connecting' || x.state === 'waiting'));
// Every page tells of a network on trial, so this source is always read, seldom without need.
store.define('wifi', { path: PATH, lazy: false, every: (d) => (wifiPending(d?.trial) ? 2000 : d && !d.device ? 60000 : 15000) });

/* ---- words ---- */

const signal = (n) => (n >= 67 ? t('wifi.strong') : n >= 40 ? t('wifi.medium') : t('wifi.weak'));
const bands = (list) => t('wifi.ghz', { list: list.map((b) => num(b, b.includes('.') ? 1 : 0)).join(' / ') });
const why = (x) => ({ password: t('wifi.why_password'), not_found: t('wifi.why_not_found'), no_address: t('wifi.why_no_address') }[x?.why] || t('wifi.why_failed'));
const networks = () => store.data('wifi')?.networks || [];
/** The network the server is in: its signal for the row of Wi-Fi. */
export const wifiSignal = () => { const n = networks().find((x) => x.active); return n ? signal(n.strength) : ''; };
/** Without Wi-Fi the server stays in the home network. */
const otherWay = () => (store.data('network')?.devices || []).some((d) => d.type !== 'wifi' && d.type !== 'loopback' && d.state === 'activated' && d.gateway4);
export const wifiIsOnlyWay = () => (store.data('network')?.devices || []).some((d) => d.type === 'wifi' && d.state === 'activated') && !otherWay();

const turning = () => { const s = spinner(); s.classList.add('on'); return s; };

/* ---- joining ---- */

const wait = (ms) => new Promise((r) => { setTimeout(r, ms); });

/** Asks to join and waits for the end. → the trial: kept, failed, returned, or still pending when a person has to confirm. */
async function join(body, name) {
  let trial = await post(`${PATH}/connect`, body, { label: t('wifi.task', { name }) });
  note(trial);
  store.touch(['wifi']);
  while (trial.state === 'connecting' && !trial.confirm) {
    await wait(1000);
    const st = (await store.refresh(['wifi']))[0];
    if (st.error) { if (trialLeft() === 0) throw st.error; } else if (st.data?.trial) trial = st.data.trial; else break;
  }
  await store.refresh(['wifi', 'network', 'connections']);
  return trial;
}

const tooLong = (s) => new TextEncoder().encode(s).length > 32;
const badPassword = (p) => !(p.length >= 8 && p.length <= 63) && !/^[0-9a-f]{64}$/i.test(p);

/** The window: a network in reach or a hidden one, its password, and the wait for the result. */
export async function chooseWifi(ctx, { pick = '', wrong = false } = {}) {
  let chosen = pick;
  let again = wrong; // the saved password did not fit: ask for it
  let first = true;
  let touched = false; // until then the focus follows the choice made here
  const list = h('ul.picks', { role: 'radiogroup', 'aria-label': t('wifi.networks') });
  const told = h('p.mut', { role: 'status' });
  const name = field({ label: t('wifi.name'), control: h('input', { type: 'text', autocomplete: 'off', autocapitalize: 'none', spellcheck: 'false', 'data-testid': 'wifi-name' }), hint: t('wifi.name_hint') });
  const input = h('input', { type: 'password', autocomplete: 'off', 'data-testid': 'wifi-password' });
  const pass = field({ label: t('wifi.password'), control: input });
  const eye = button({ label: t('login.show'), icon: 'visible', iconOnly: true, onClick: () => { const on = input.type === 'password'; input.type = on ? 'text' : 'password'; eye.setAttribute('aria-pressed', String(on)); } });
  eye.setAttribute('aria-pressed', 'false');
  eye.classList.add('eye');
  const both = h('span.withbtn');
  input.replaceWith(both);
  both.append(input, eye);
  const other = button({ label: t('wifi.other_password'), kind: 'quiet', small: true, testid: 'wifi-other-password', onClick: () => { again = true; sync(); input.focus(); } });
  const err = h('p.er', { role: 'alert', 'data-testid': 'wifi-error' });
  const look = button({ label: t('wifi.look_again'), icon: 'refresh', small: true, testid: 'wifi-scan', onClick: () => scan() });
  const info = h('p.caption', otherWay() ? t('wifi.beside_cable') : '');
  const only = otherWay() ? null : alert('warn', t('wifi.only_way'));

  const net = () => networks().find((n) => n.id === chosen);
  const secret = () => (chosen === '*' ? 'maybe' : net()?.security === 'password' && (again || !net().saved) ? 'yes' : '');
  function sync() {
    name.hidden = chosen !== '*';
    pass.hidden = !secret();
    other.hidden = !(net()?.security === 'password' && net().saved && !again);
    const ok = list.closest('dialog')?.querySelector('[data-testid="wifi-connect"]');
    if (ok) ok.disabled = !chosen || Boolean(net()?.active && !again);
  }
  const choose = (id) => { if (id === chosen) return; chosen = id; again = false; input.value = ''; err.textContent = ''; pass.setError(''); name.setError(''); sync(); };
  const row = (id, title, text, { off = false, sign = 'wifi' } = {}) => h(`li${off ? '.no' : ''}`, h('label', h('input', {
    type: 'radio', name: 'wifi', value: id, checked: id === chosen, disabled: off, 'data-testid': id === '*' ? 'wifi-hidden' : 'wifi-pick', onchange: () => { touched = true; choose(id); },
    onclick: (ev) => { if (ev.detail) [name, pass].findLast((x) => !x.hidden)?.scrollIntoView({ block: 'nearest' }); }, // below a long list; not for the arrow keys
  }), icon(sign), h('span', h('b', h('bdi', title)), h('small', text))));
  const about = (n) => (n.security === 'enterprise' ? t('wifi.enterprise') : n.security === 'wep' ? t('wifi.wep')
    : [signal(n.strength), bands(n.bands), n.active ? t('wifi.on_now') : n.saved ? t('wifi.known') : n.security === 'open' ? t('wifi.open') : ''].filter(Boolean).join(', '));
  function draw() {
    const all = networks();
    // What cannot be joined here goes last; it is shown so that nobody looks for it.
    const can = (n) => n.security === 'open' || n.security === 'password';
    if (chosen && chosen !== '*' && !net()) chosen = '';
    if (!chosen && (all.length || !first)) chosen = all.find((n) => can(n) && n.active)?.id || all.find((n) => can(n) && n.saved)?.id || all.find((n) => n.security === 'password')?.id || (all.some(can) ? '' : '*');
    const at = list.contains(document.activeElement) ? (!touched && chosen) || document.activeElement.value : null;
    list.replaceChildren(...[...all.filter(can), ...all.filter((n) => !can(n))].map((n) => row(n.id, n.ssid, about(n), { off: !can(n) })), row('*', t('wifi.hidden'), t('wifi.hidden_text'), { sign: 'search' }));
    if (at) [...list.querySelectorAll('input')].find((i) => i.value === at)?.focus({ preventScroll: true });
    sync();
  }
  async function scan() {
    told.replaceChildren(turning(), t('wifi.looking'));
    look.hidden = true;
    err.textContent = '';
    try {
      await post(`${PATH}/scan`, undefined, { task: false });
      await store.refresh(['wifi']);
      told.textContent = networks().length ? '' : t('wifi.nothing');
    } catch (e) { told.textContent = ''; err.textContent = `${t('wifi.look_failed')} ${errText(e)}`; }
    first = false;
    look.hidden = false;
    told.hidden = !told.textContent;
    draw();
  }

  const connect = async () => {
    err.textContent = '';
    name.setError('');
    pass.setError('');
    const n = net();
    const ssid = name.control.value.trim();
    const password = secret() ? input.value : '';
    if (chosen === '*' && (!ssid || tooLong(ssid))) { name.setError(ssid ? t('wifi.name_long') : t('common.required')); return false; }
    if (secret() === 'yes' && !password) { pass.setError(t('common.required')); return false; }
    if (password && badPassword(password)) { pass.setError(t('err.password_invalid')); return false; }
    try {
      const trial = await join({ ...(chosen === '*' ? { ssid } : { id: n.id }), ...(password ? { password } : {}) }, chosen === '*' ? ssid : n.ssid);
      if (wifiPending(trial)) { if (ctx.alive()) ctx.navigate('#/network'); return true; }
      if (trial.state === 'kept') { toast(t('wifi.kept', { name: trial.ssid }), 'ok'); return true; }
      if (trial.why === 'password') { again = true; sync(); pass.setError(t('wifi.why_password')); } else err.textContent = why(trial);
    } catch (e) {
      if (e instanceof ApiError && e.status === 401) return true;
      if (['password_invalid', 'password_required'].includes(e.code) && secret()) pass.setError(errText(e)); else err.textContent = errText(e);
    }
    return false;
  };
  setTimeout(() => { if (again) input.focus(); scan(); });
  const head = h('div.w-look', told, look);
  draw();
  return dialog({
    title: t('wifi.connect'), testid: 'wifi-form',
    body: h('div.stack.st-win', head, list, name, pass, other, err, only || info),
    buttons: [{ label: t('common.cancel'), value: null }, { label: t('net.up_btn'), kind: 'primary', testid: 'wifi-connect', onClick: connect }],
  });
}

/* ---- saved networks ---- */

/** A known network again. Its password may have been changed since: then the window asks for it. */
export async function joinSaved(ctx, uuid, ssid) {
  const n = networks().find((x) => x.saved === uuid);
  toast(t('wifi.trying', { name: ssid }));
  const trial = await join(n ? { id: n.id } : { ssid }, ssid);
  if (wifiPending(trial)) { if (ctx.alive()) ctx.navigate('#/network'); return; }
  if (trial.state === 'kept') { toast(t('wifi.kept', { name: trial.ssid }), 'ok'); return; }
  if (trial.why === 'password' && n && ctx.alive()) { await chooseWifi(ctx, { pick: n.id, wrong: true }); return; }
  toast(why(trial), 'bad');
}

export async function forgetWifi(ctx, uuid, ssid) {
  await confirmDialog({
    title: t('wifi.forget_q', { name: ssid }), ok: t('wifi.forget'), danger: true, testid: 'confirm-forget',
    points: [['key', t('wifi.forget_password')], ['offline', t('wifi.forget_now')]],
    run: () => del(`${PATH}/saved/${encodeURIComponent(uuid)}`, undefined, { label: t('wifi.forget_named', { name: ssid }) }),
  });
  if (ctx.alive()) await ctx.refresh(['wifi', 'connections', 'network']);
}

/* ---- the trial ---- */

/** The trial this page saw last; the countdown goes on without the server. */
let seen = null; // { trial, until, whole }
function note(trial) {
  const left = trial.expires_in || 0;
  // The minute starts anew when the network works and waits for a person.
  const same = seen && wifiPending(seen.trial) && seen.trial.state === trial.state;
  seen = { trial, until: Date.now() + left * 1000, whole: Math.max(left, same ? seen.whole : 0) };
}
/** Seconds until the old network comes back, or null. */
const trialLeft = () => (seen && wifiPending(seen.trial) ? Math.max(0, Math.ceil((seen.until - Date.now()) / 1000)) : null);
/** When the old network comes back (ms), for the line on every page; 0 when nobody has to confirm anything. */
export const wifiUntil = () => { const x = store.data('wifi')?.trial; return wifiPending(x) && x.confirm ? store.get('wifi').at + (x.expires_in || 0) * 1000 : 0; };

/** The card of the trial and of its end; an empty hidden node without one. */
export function wifiPanel(ctx) {
  const slot = h('div', { hidden: true });
  const left = h('span', { 'data-testid': 'wifi-left' });
  const turn = h('span.s-ring');
  let sig = '';
  let ended = false; // an old end is news only to those who saw the trial
  const count = () => {
    const s = trialLeft();
    if (s === null) return;
    left.textContent = s > 0 ? t('wifi.left', { s: num(s) }) : t('err.wifi_not_pending');
    turn.replaceChildren(ring(s / (seen.whole || 60)));
  };
  const act = (fn) => async () => { try { await fn(); } finally { if (ctx.alive()) await ctx.refresh(['wifi', 'network', 'connections']); } };
  const keep = act(() => post(`${PATH}/trial/confirm`, undefined, { label: t('wifi.keep') }));
  const revert = act(() => del(`${PATH}/trial`, undefined, { label: t('wifi.revert') }));
  const choose = (x) => button({ label: t('wifi.choose_other'), testid: 'wifi-retry', onClick: () => chooseWifi(ctx, { pick: networks().find((n) => n.ssid === x.ssid)?.id || '', wrong: x.why === 'password' }) });

  const end = (x) => ({
    kept: [icon('check'), t('wifi.kept', { name: x.ssid }), [x.address ? h('p', x.address) : null]],
    failed: [mark('warn'), t('wifi.failed', { name: x.ssid }), [h('p', why(x)), h('p.caption', t('wifi.old_back')), choose(x)]],
  }[x.state] || [icon('history'), t('wifi.returned'), [h('p', t('wifi.returned_text'))]]);

  const trial = (x, lost) => {
    const url = x.address ? `https://${x.address}` : `https://${hostname()}.local`;
    const there = x.confirm && url !== location.origin && x.address !== location.hostname;
    const title = lost && x.confirm ? t('wifi.lost') : x.state === 'waiting' ? t('wifi.works', { name: x.ssid }) : t('wifi.trying', { name: x.ssid });
    const text = !x.confirm ? t('wifi.beside_cable') : lost ? t('wifi.lost_text', { name: x.ssid, url }) : x.state === 'waiting' ? t('wifi.works_text') : t('wifi.trying_text');
    return [
      h('h2', { 'data-testid': 'wifi-head' }, title), h('p', text),
      x.confirm ? h('p.wait', { role: 'timer', 'aria-live': 'off' }, turn, left) : h('p.wait', turning(), t('wifi.wait')),
      lost && !x.confirm ? null : h('div.go',
        x.state === 'waiting' && !lost ? button({ label: t('wifi.keep'), kind: 'primary', testid: 'wifi-keep', onClick: keep }) : null,
        lost ? null : button({ label: x.confirm ? t('wifi.revert') : t('common.cancel'), testid: 'wifi-revert', onClick: revert }),
        there && (lost || x.state === 'waiting') ? linkButton({ label: t('wifi.open_there'), href: `${url}/#/network`, external: true, kind: lost ? 'primary' : '', testid: 'wifi-open' }) : null),
    ];
  };
  ctx.watch(['wifi'], () => {
    const st = store.get('wifi');
    const x = st.data?.trial;
    const lost = Boolean(st.error) && Boolean(seen) && wifiPending(seen.trial);
    if (x && !lost) note(x);
    if (seen && wifiPending(seen.trial)) ended = true;
    // Beside a cable the window of the choice has told the good end already.
    const news = ended && x && (x.confirm || x.state === 'failed');
    const show = seen && (wifiPending(seen.trial) || news) ? seen.trial : null;
    const next = JSON.stringify(show && [show.state, show.why, show.address, show.ssid, show.confirm, lost]);
    count();
    if (next === sig) return;
    sig = next;
    slot.hidden = !show;
    if (!show) { slot.replaceChildren(); return; }
    const card = h(`section.cause${wifiPending(show) ? '.s-trial' : ''}`, { 'data-testid': 'wifi-panel', 'data-state': lost ? 'lost' : show.state });
    if (wifiPending(show)) card.append(...trial(show, lost).filter(Boolean)); else { const [sign, title, rest] = end(show); card.append(h('h2', sign, title), ...rest.filter(Boolean)); }
    keepFocus(slot, () => slot.replaceChildren(card));
  });
  ctx.every(1000, count);
  return slot;
}
