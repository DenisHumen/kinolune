// SPDX-License-Identifier: MPL-2.0
// The server's address (DIST-039): the window, and the card of a new address on
// trial. The server goes back to the old one by itself unless somebody confirms
// within a minute; this page may lose its connection meanwhile and says so.

import { ApiError, del, post, put } from '../api.js';
import { hostname } from '../objects.js';
import { onSignOut } from '../store.js';
import { button, confirmDialog, dialog, errText, field, fold, h, icon, keepFocus, linkButton, mark, num, ring, say, select, t } from '../ui.js';

export const pending = (c) => Boolean(c && (c.state === 'applying' || c.state === 'waiting'));

/** Which field of the form a refused value belongs to. */
const FIELD = {
  address_invalid: 'address', address_taken: 'address', prefix_invalid: 'prefix',
  gateway_invalid: 'gateway', dns_invalid: 'dns', dns_required: 'dns',
};

/** The change this page saw last: {change, until, whole}; the countdown goes on without the server. */
let seen = null;
onSignOut(() => { seen = null; });

const url = (a) => `https://${a.includes(':') ? `[${a}]` : a}`;
const V6 = () => [{ value: 'auto', label: t('net.addr.v6_auto') }, { value: 'disabled', label: t('net.method.disabled') }];

/** The window: keep the address of now, let the router decide, or an address of one's own. → { body, token } or null */
function askAddress(c, d, path) {
  const saved = c.ipv4 || {};
  const now = saved.method === 'manual' ? saved : null;
  const extra = saved.extra || [];
  const [addr = '', prefix = ''] = String((d?.ipv4 || []).find((a) => !extra.includes(a)) || '').split('/');
  const text = (value, testid, inputmode = 'decimal') => h('input', { type: 'text', value: value || '', inputmode, autocomplete: 'off', spellcheck: 'false', 'data-testid': testid });
  const fields = {
    address: field({ label: t('net.addr.field'), control: text(now ? now.address : addr, 'address-address') }),
    prefix: field({ label: t('net.addr.prefix'), control: text(String(now?.prefix || prefix || 24), 'address-prefix', 'numeric'), hint: t('net.addr.prefix_hint') }),
    gateway: field({ label: t('net.addr.router'), control: text(now ? now.gateway : d?.gateway4, 'address-gateway') }),
    dns: field({ label: t('net.addr.dns'), control: text(((now ? now.dns : d?.dns4) || []).join(', '), 'address-dns'), hint: t('net.addr.dns_hint') }),
  };
  const own = h('div.s-own', fields.address, h('div.s-pair', fields.gateway, fields.prefix), fields.dns);
  const v6 = V6();
  // A setting this window does not have stays as it is.
  if (!v6.some((o) => o.value === c.ipv6_method)) v6.push({ value: '', label: t('net.addr.v6_keep') });
  const ipv6 = select({ options: v6, value: v6.some((o) => o.value === c.ipv6_method) ? c.ipv6_method : '', testid: 'address-ipv6' });
  const choices = [
    !now && addr && d?.gateway4 ? ['pin', t('net.addr.pin', { address: addr }), t('net.addr.pin_text')] : null,
    ['auto', t('net.addr.auto'), t('net.addr.auto_text')],
    ['own', now ? t('net.addr.own_now') : t('net.addr.own'), now ? t('net.addr.own_now_text', { address: now.address }) : t('net.addr.own_text')],
  ].filter(Boolean);
  let pick = now ? 'own' : 'auto';
  const sync = () => { own.hidden = pick !== 'own'; };
  const list = h('ul.picks', { role: 'radiogroup', 'aria-label': t('net.addr.title') }, choices.map(([id, name, note]) => h('li', h('label',
    h('input', { type: 'radio', name: 'address', value: id, checked: id === pick, 'data-testid': `address-pick-${id}`, onchange: () => { pick = id; sync(); } }), h('span', h('b', name), h('small', note))))));
  sync();
  const err = h('p.er', { role: 'alert' });
  // What this window does not change is told, not lost.
  const stays = [
    extra.length ? t('net.addr.extra', { list: extra.join(', ') }) : '', saved.method === 'auto' && saved.dns?.length ? t('net.addr.own_dns', { list: saved.dns.join(', ') }) : '',
  ].filter(Boolean).join(' ');

  const next = async () => {
    err.textContent = '';
    for (const f of Object.values(fields)) f.setError('');
    const v = (k) => fields[k].control.value.trim();
    const body = { ipv4: { method: pick === 'auto' ? 'auto' : 'manual' } };
    if (pick === 'pin') Object.assign(body.ipv4, { address: addr, prefix: Number(prefix) || 24, gateway: d.gateway4, dns: d.dns4 || [] });
    if (pick === 'own') Object.assign(body.ipv4, { address: v('address'), prefix: Number.parseInt(v('prefix').replace('/', ''), 10) || 0, gateway: v('gateway'), dns: v('dns').split(/[\s,;]+/).filter(Boolean) });
    if (ipv6.value) body.ipv6 = ipv6.value;
    try {
      // The server checks the values and answers 409 by design: a step, not a task.
      await put(path, body, { label: t('net.addr.change'), task: false });
      return { body, done: true };
    } catch (e) {
      if (e instanceof ApiError && e.code === 'confirmation_required') return { body, token: e.body.confirm_token };
      if (e instanceof ApiError && FIELD[e.code] && pick === 'own') fields[FIELD[e.code]].setError(errText(e)); else err.textContent = errText(e);
      return false;
    }
  };
  return dialog({
    title: t('net.addr.title'), testid: 'address-form',
    body: h('div.stack.st-win', list, own, stays ? h('p.caption', stays) : null, fold(t('net.addr.more'), field({ label: 'IPv6', control: ipv6 })), h('p.caption', t('net.addr.intro')), err),
    buttons: [{ label: t('common.cancel'), value: null }, { label: t('common.continue'), kind: 'primary', testid: 'address-next', onClick: next }],
  });
}

/** Asks for new settings of connection `c` on port `d` and starts their trial. */
export async function changeAddress(ctx, c, d) {
  const path = `/api/v1/network/connections/${encodeURIComponent(c.uuid)}/address`;
  const r = await askAddress(c, d, path);
  if (!r || !ctx.alive()) return;
  if (!r.done) {
    const to = r.body.ipv4.address;
    if (!(await confirmDialog({
      title: t('net.addr.q'), text: to ? t('net.addr.q_manual', { address: to }) : t('net.addr.q_auto'), ok: t('net.addr.try'), danger: true, testid: 'confirm-address',
      points: [['info', t('net.addr.q_work')], ['history', t('net.addr.q_after')]],
    }))) return;
    if (!ctx.alive()) return;
    const got = await put(path, { ...r.body, confirm: r.token }, { label: t('net.addr.change') });
    if (got?.address_change) note(got.address_change);
  }
  if (!ctx.alive()) return;
  ctx.navigate('#/network');
  await ctx.refresh(['network']);
}

function note(change) {
  const left = change.expires_in || 0;
  seen = { change, until: Date.now() + left * 1000, whole: Math.max(left, seen?.whole || 0) };
}
/** Seconds until the old settings come back, or null: also for a line on other pages. */
export const addressLeft = () => (seen && pending(seen.change) ? Math.max(0, Math.ceil((seen.until - Date.now()) / 1000)) : null);

/** "The router 192.168.1.1 answers" and the other answers of the checks. */
function checkLine(x) {
  const level = { ok: 'ok', silent: 'warn', none: 'warn' }[x.state] || 'busy';
  const word = { ok: 'ok', silent: 'silent', none: 'none' }[x.state] || 'wait';
  return h('li', { 'data-testid': `address-${x.what}`, 'data-state': x.state }, level === 'ok' ? h('span.say', icon('check'), h('span', t(`net.addr.${x.what}_${word}`, { address: x.address || '' }))) : say(level, t(`net.addr.${x.what}_${word}`, { address: x.address || '' })));
}

/** The card of the trial and of its end; an empty hidden node without one. */
export function addressPanel(ctx) {
  const slot = h('div', { hidden: true });
  const left = h('span', { 'data-testid': 'address-left' });
  const turn = h('span.s-ring');
  let sig = '';
  let ended = false; // an old end is news only to those who saw the trial
  const count = () => {
    const s = addressLeft();
    if (s === null || (seen.change.state === 'applying' && !seen.change.expires_in)) { left.textContent = ''; turn.replaceChildren(); return; }
    // Without the server the page can only count.
    left.textContent = s > 0 ? t('net.addr.left', { s: num(s) }) : t('err.address_not_pending');
    turn.replaceChildren(ring(s / (seen.whole || 60)));
  };
  const act = (fn) => async () => { try { await fn(); } finally { if (ctx.alive()) await ctx.refresh(['network', 'connections']); } };
  const keep = act(() => post('/api/v1/network/address-change/confirm', undefined, { label: t('net.addr.keep') }));
  const revert = act(() => del('/api/v1/network/address-change', undefined, { label: t('net.addr.revert') }));

  const end = (c) => ({
    kept: [icon('check'), t('net.addr.kept'), [h('p', c.address), h('p.caption', t('net.addr.cert'))]],
    failed: [mark('warn'), t('net.addr.failed'), [h('p', t('net.addr.failed_text'))]],
  }[c.state] || [icon('history'), t('net.addr.returned'), [h('p', t('net.addr.returned_text'))]]);

  const trial = (c, lost) => {
    let title = t('net.addr.applying');
    if (lost) title = t('net.addr.lost_title'); else if (c.ready) title = t('net.addr.opened'); else if (c.state === 'waiting') title = t('net.addr.not_ready', { port: c.device });
    const byName = `https://${hostname()}.local`;
    // DHCP has only just answered: its router is not known yet.
    const checks = ((c.ready && !lost && c.checks) || []).filter((x) => x.what !== 'router' || x.address || x.state === 'none');
    const works = checks.every((x) => x.state === 'ok');
    const there = c.address && c.address !== location.hostname;
    return [
      h('h2', { 'data-testid': 'address-head' }, title),
      h('p', lost ? t('net.addr.lost') : '', lost ? ' ' : '', c.address ? (lost ? t('net.addr.how_there', { url: url(c.address) }) : t('net.addr.how', { url: url(c.address) })) : t('net.addr.find', { url: byName })),
      checks.length ? h('ul.s-checks', checks.map(checkLine)) : null,
      h('p.wait', { role: 'timer', 'aria-live': 'off' }, turn, left),
      h('div.go', c.ready && !lost ? button({ label: t('net.addr.keep'), kind: works ? 'primary' : '', testid: 'address-keep', onClick: keep }) : null,
        lost ? null : button({ label: t('net.addr.revert'), testid: 'address-revert', onClick: revert }),
        there ? linkButton({ label: t('net.addr.open'), href: `${url(c.address)}/#/network`, external: true, kind: lost ? 'primary' : '', testid: 'address-open' }) : null),
      there ? h('p.caption', t('net.addr.cert')) : null,
    ];
  };
  ctx.watch(['network'], (store) => {
    const st = store.get('network');
    const c = st.data?.address_change;
    const lost = Boolean(st.error) && Boolean(seen) && pending(seen.change);
    if (c && !lost) { if (pending(c)) ended = true; note(c); }
    const show = seen && (pending(seen.change) || ended) ? seen.change : null;
    const next = JSON.stringify(show && [show.state, show.address, show.ready, show.checks, lost]);
    count();
    if (next === sig) return;
    sig = next;
    slot.hidden = !show;
    if (!show) { slot.replaceChildren(); return; }
    const card = h(`section.cause${pending(show) ? '.s-trial' : ''}`, { 'data-testid': 'address-panel', 'data-state': lost ? 'lost' : show.state });
    if (pending(show)) card.append(...trial(show, lost).filter(Boolean)); else { const [sign, title, rest] = end(show); card.append(h('h2', sign, title), ...rest); }
    keepFocus(slot, () => slot.replaceChildren(card));
  });
  ctx.every(1000, count);
  return slot;
}
