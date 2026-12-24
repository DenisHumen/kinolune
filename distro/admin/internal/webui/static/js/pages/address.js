// SPDX-License-Identifier: MPL-2.0
// The server's address (DIST-039): the form, and the panel of a new address on
// trial. The server goes back to the old one by itself unless somebody confirms
// within a minute; this page may lose its connection meanwhile and says so.

import { ApiError, del, post, put } from '../api.js';
import { alert, button, caption, confirmDialog, errText, formDialog, h, linkButton, num, panel, status, t } from '../ui.js';

export const pending = (c) => Boolean(c && (c.state === 'applying' || c.state === 'waiting'));

/** Which field of the form a refused value belongs to. */
const FIELD = {
  address_invalid: 'address', address_taken: 'address', prefix_invalid: 'prefix',
  gateway_invalid: 'gateway', dns_invalid: 'dns', dns_required: 'dns',
};

/** The change this page saw last: {change, until}; the countdown goes on without the server. */
let seen = null;

/** Asks for new settings of connection `c` on port `d` and starts their trial. */
export async function changeAddress(ctx, c, d) {
  const now = (c.ipv4 && c.ipv4.method === 'manual') ? c.ipv4 : null;
  const saved = c.ipv4 || {};
  const extra = saved.extra || [];
  const [addr, prefix] = String(((d && d.ipv4) || []).find((a) => !extra.includes(a)) || '').split('/');
  // What this form does not change is told, not lost.
  const stays = [
    extra.length ? t('net.addr.extra', { list: extra.join(', ') }) : '',
    saved.method === 'auto' && saved.dns && saved.dns.length ? t('net.addr.own_dns', { list: saved.dns.join(', ') }) : '',
  ];
  const manual = (v) => v.method === 'manual';
  const v6 = [{ value: 'auto', label: t('net.addr.v6_auto') }, { value: 'disabled', label: t('net.method.disabled') }];
  // A setting this form does not have stays as it is.
  if (!v6.some((o) => o.value === c.ipv6_method)) v6.push({ value: '', label: t('net.addr.v6_keep') });
  const path = `/api/v1/network/connections/${encodeURIComponent(c.uuid)}/address`;
  const label = t('net.addr.change');
  const r = await formDialog({
    title: t('net.addr.title'), intro: t('net.addr.intro'), testid: 'address-form',
    fields: [
      { name: 'method', label: t('net.col.ipv4'), type: 'select', value: now ? 'manual' : 'auto', testid: 'address-method', hint: stays.filter(Boolean).join(' '),
        options: [{ value: 'auto', label: t('net.method.auto') }, { value: 'manual', label: t('net.method.manual') }] },
      { name: 'address', label: t('net.col.address'), value: now ? now.address : addr, show: manual, testid: 'address-address', attrs: { inputmode: 'decimal' } },
      { name: 'prefix', label: t('net.addr.prefix'), value: String((now && now.prefix) || prefix || 24), show: manual, testid: 'address-prefix',
        hint: t('net.addr.manual_hint'), attrs: { inputmode: 'numeric' } },
      { name: 'gateway', label: t('net.gateway'), value: (now ? now.gateway : d && d.gateway4) || '', show: manual, testid: 'address-gateway', attrs: { inputmode: 'decimal' } },
      { name: 'dns', label: t('net.kv.dns'), value: ((now ? now.dns : d && d.dns4) || []).join(', '), show: manual, testid: 'address-dns', hint: t('net.addr.dns_hint') },
      { name: 'ipv6', label: 'IPv6', type: 'select', value: v6.some((o) => o.value === c.ipv6_method) ? c.ipv6_method : '', options: v6, testid: 'address-ipv6' },
    ],
    submit: { label: t('common.continue'), testid: 'address-next' },
    onSubmit: async (v, form) => {
      const body = { ipv4: { method: v.method } };
      if (manual(v)) {
        Object.assign(body.ipv4, {
          address: v.address.trim(), prefix: Number.parseInt(v.prefix.replace('/', ''), 10) || 0, gateway: v.gateway.trim(),
          dns: v.dns.split(/[\s,;]+/).filter(Boolean),
        });
      }
      if (v.ipv6) body.ipv6 = v.ipv6;
      try {
        // The server checks the values and answers 409 by design: a step, not a task.
        await put(path, body, { label, task: false });
      } catch (e) {
        if (!(e instanceof ApiError)) throw e;
        if (e.code === 'confirmation_required') return { body, token: e.body.confirm_token };
        if (!FIELD[e.code]) throw e;
        form.setError(FIELD[e.code], errText(e));
      }
      return false;
    },
  });
  if (!r || !ctx.alive()) return;
  const text = r.body.ipv4.address ? t('net.addr.q_manual', { address: r.body.ipv4.address }) : t('net.addr.q_auto');
  if (!(await confirmDialog({ title: t('net.addr.q'), text, extra: [h('p', t('net.addr.q_work')), h('p', t('net.addr.q_after'))], ok: t('net.addr.try'), danger: true, testid: 'confirm-address' }))) return;
  if (!ctx.alive()) return;
  const got = await put(path, { ...r.body, confirm: r.token }, { label });
  if (got && got.address_change) note(got.address_change);
  if (!ctx.alive()) return;
  ctx.navigate('#/network');
  await ctx.refresh(['network']);
}

function note(change) {
  seen = { change, until: Date.now() + (change.expires_in || 0) * 1000 };
}

/** "✓ The router 192.168.1.1 answers" and the other answers of the checks. */
function checkLine(x) {
  const level = { ok: 'ok', silent: 'warn', none: 'warn' }[x.state] || 'unknown';
  const word = { ok: 'ok', silent: 'silent', none: 'none' }[x.state] || 'wait';
  return h('p', { 'data-testid': `address-${x.what}`, 'data-state': x.state }, status(level, t(`net.addr.${x.what}_${word}`, { address: x.address || '' })));
}

/** The panel of the trial and of its end; an empty node without one. */
export function addressPanel(ctx, hostname) {
  const slot = h('div', { hidden: true });
  const left = h('span', { 'data-testid': 'address-left' });
  let sig = '';
  let ended = false; // an old end is news only to those who saw the trial
  const url = (a) => `https://${a.includes(':') ? `[${a}]` : a}`;
  const count = () => {
    if (!seen) return;
    const s = Math.ceil((seen.until - Date.now()) / 1000);
    // Without the server the page can only count.
    left.textContent = s > 0 ? t('net.addr.left', { s: num(s) }) : t('err.address_not_pending');
  };
  const act = (fn) => async () => {
    try { await fn(); } finally { if (ctx.alive()) await ctx.refresh(['network', 'connections']); }
  };
  const draw = (st) => {
    const c = st.data && st.data.address_change;
    const lost = Boolean(st.error) && Boolean(seen) && pending(seen.change);
    if (c && !lost) {
      if (pending(c)) ended = true;
      note(c);
    }
    const show = seen && (pending(seen.change) || ended) ? seen.change : null;
    const next = JSON.stringify(show && [show.state, show.address, show.ready, show.checks, lost]);
    count();
    if (next === sig) return;
    sig = next;
    slot.hidden = !show;
    if (!show) { slot.replaceChildren(); return; }
    const byName = hostname() ? `https://${hostname()}.local` : '';
    const parts = [];
    if (show.state === 'kept') {
      parts.push(alert('ok', h('strong', t('net.addr.kept')), h('p', show.address)), caption(t('net.addr.cert')));
    } else if (show.state === 'failed') {
      parts.push(alert('warn', t('net.addr.failed')));
    } else if (!pending(show)) {
      parts.push(alert('info', t('net.addr.returned')));
    } else {
      let head = t('net.addr.applying');
      if (lost) head = t('net.addr.lost');
      else if (show.ready) head = `${t('net.addr.new')}: ${show.address}`;
      else if (show.state === 'waiting') head = t('net.addr.not_ready', { port: show.device });
      parts.push(alert('warn', h('strong', { 'data-testid': 'address-head' }, head), h('p', left)));
      if (show.address) parts.push(h('p', lost ? t('net.addr.how_there', { url: url(show.address) }) : t('net.addr.how', { url: url(show.address) })));
      else if (byName) parts.push(h('p', t('net.addr.find', { url: byName })));
      // A port takes any address: the person sees what works with it.
      const checks = (show.ready && !lost && show.checks) || [];
      // DHCP has only just answered: its router is not known yet.
      parts.push(...checks.filter((x) => x.what !== 'router' || x.address || x.state === 'none').map(checkLine));
      const works = checks.every((x) => x.state === 'ok');
      parts.push(h('div.row',
        show.ready && !lost ? button({ label: t('net.addr.keep'), kind: works ? 'primary' : undefined, testid: 'address-keep',
          onClick: act(() => post('/api/v1/network/address-change/confirm', undefined, { label: t('net.addr.keep') })) }) : null,
        lost ? null : button({ label: t('net.addr.revert'), testid: 'address-revert',
          onClick: act(() => del('/api/v1/network/address-change', undefined, { label: t('net.addr.revert') })) }),
        show.address && show.address !== location.hostname
          ? linkButton({ label: t('net.addr.open'), href: `${url(show.address)}/#/network`, external: true, testid: 'address-open' }) : null));
      if (show.address) parts.push(caption(t('net.addr.cert')));
    }
    slot.replaceChildren(panel({ title: t('net.addr.title'), testid: 'address-panel' }, h('div.stack.tight', parts)));
  };
  ctx.watch(['network'], (s) => draw(s.get('network')));
  ctx.every(1000, count);
  return slot;
}
