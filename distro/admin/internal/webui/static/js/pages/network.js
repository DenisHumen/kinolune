// SPDX-License-Identifier: MPL-2.0
// Network (DIST-040 spec §4.4): the group (#/network: ports + saved networks,
// Wi-Fi switch in the header) and one interface (#/network/<iface>: Summary ·
// Saved networks). Firewall openings live in Node › Access (§4.9).

import { post, put } from '../api.js';
import { levels } from '../store.js';
import { addressPanel, changeAddress, pending } from './address.js';
import {
  alert, button, confirmDialog, copyButton, empty, errText, errorBox, h, kv, lamp, linkButton, objectPage, panel,
  status, switchEl, t, table, uid,
} from '../ui.js';

const ifaceHref = (name, tab) => `#/network/${encodeURIComponent(name)}${tab ? `/${tab}` : ''}`;

// --- words ----------------------------------------------------------------------------------

const LEVEL_WORD = {
  ok: () => t('level.ok'), warn: () => t('level.warn'), bad: () => t('level.bad'), off: () => t('level.off'), unknown: () => t('level.unknown'),
};
const levelWord = (lv) => (LEVEL_WORD[lv] || LEVEL_WORD.unknown)();

/** NM device / connection type → kind id (ethernet | wifi | bridge | other). */
function kindId(type) {
  switch (type) {
    case 'ethernet':
    case '802-3-ethernet': return 'ethernet';
    case 'wifi':
    case '802-11-wireless': return 'wifi';
    case 'bridge': return 'bridge';
    default: return 'other';
  }
}
const KIND = {
  ethernet: () => t('net.kind.ethernet'), wifi: () => t('net.kind.wifi'), bridge: () => t('net.kind.bridge'), other: () => t('net.kind.other'),
};
const kindWord = (type) => KIND[kindId(type)]();

/** NM device state → localized word (sentence case). */
function stateWord(state) {
  switch (state) {
    case 'activated': return t('net.st.connected');
    case 'disconnected': return t('net.st.disconnected');
    case 'unavailable': return t('net.st.unavailable');
    case 'unmanaged': return t('net.st.unmanaged');
    case 'prepare': case 'config': case 'need-auth': case 'ip-config': case 'ip-check': case 'secondaries':
      return t('net.st.connecting');
    case 'deactivating': return t('net.st.disconnecting');
    case 'failed': return t('net.st.failed');
    default: return t('net.st.unknown');
  }
}

/** Connectivity chip text (net.conn.* are listed in webui_test.go dyn). */
const connWord = (net) => t(`net.conn.${(net && net.connectivity) || 'unknown'}`);

/** ipv4.method of a saved connection → "Automatic (DHCP)" etc. */
const METHOD = {
  auto: () => t('net.method.auto'), manual: () => t('net.method.manual'), 'link-local': () => t('net.method.link_local'),
  shared: () => t('net.method.shared'), disabled: () => t('net.method.disabled'),
};
const methodWord = (m) => (m ? (METHOD[m] ? METHOD[m]() : m) : '—');

/**
 * Connection ids are user data and stay as they are, except NetworkManager's
 * auto-generated "Wired connection N" in any of our languages.
 */
const WIRED_RE = /^(Wired connection|Проводное подключение|Дротове з’єднання|Дротове підключення) (\d+)$/;
const connName = (id) => {
  const m = WIRED_RE.exec(String(id || ''));
  return m ? t('net.wired_n', { n: m[2] }) : (id || '—');
};

const listOr = (a) => ((a && a.length) ? a.join(', ') : '—');

// --- header helpers -------------------------------------------------------------------------

/** Replaces the header dot and fact in place (the header is built once). */
function patchHeader(main, level, fact) {
  const head = main.querySelector('header.objhead');
  if (!head) return;
  const dot = head.querySelector(':scope > .dot');
  if (dot) dot.replaceWith(lamp(level, levelWord(level)));
  const f = head.querySelector(':scope > .fact');
  if (f && f.textContent !== fact) f.textContent = fact;
}

/**
 * The Wi-Fi switch for the object header (spec §4.4: a header action). The
 * header actions only take buttons, so this is placed after the header spacer.
 * Returns {el, sync(net)}. INTEGRATOR: may become an `objectHeader` "control" action.
 */
function wifiControl(ctx) {
  const id = uid('wifi');
  const sw = switchEl({
    checked: false, labelledby: id, testid: 'wifi',
    onChange: async (on) => {
      await put('/api/v1/network/wireless', { enabled: on }, { label: on ? t('net.wifi_on') : t('net.wifi_off') });
      if (ctx.alive()) await ctx.refresh(['network', 'connections']);
    },
  });
  const input = sw.querySelector('input');
  const el = h('span.row.net-wifi', { 'data-testid': 'wifi-control' }, h('span', { id }, t('net.wifi')), sw);
  return {
    el,
    sync(net) {
      if (!net || input.getAttribute('aria-busy') === 'true') return;
      input.checked = Boolean(net.wireless_enabled);
      const hwOff = net.wireless_hardware_enabled === false;
      input.disabled = hwOff;
      el.title = hwOff ? t('net.wifi_hw_off') : '';
    },
  };
}

/** Puts the Wi-Fi control into the header once a Wi-Fi port exists. */
function mountWifi(main, ctx, holder) {
  if (holder.ctl) return holder.ctl;
  const head = main.querySelector('header.objhead');
  if (!head || !head.addControl) return null;
  holder.ctl = wifiControl(ctx);
  head.addControl(holder.ctl.el);
  return holder.ctl;
}

// --- actions --------------------------------------------------------------------------------

async function connUp(ctx, c) {
  await post(`/api/v1/network/connections/${encodeURIComponent(c.uuid)}/up`, undefined, { label: t('net.up_named', { name: connName(c.id) }) });
  if (ctx.alive()) await ctx.refresh(['network', 'connections']);
}

async function connDown(ctx, c) {
  const label = t('net.down_named', { name: connName(c.id) });
  if (!(await confirmDialog({ title: label, text: t('net.down_warn'), ok: label, danger: true }))) return;
  await post(`/api/v1/network/connections/${encodeURIComponent(c.uuid)}/down`, undefined, { label });
  if (ctx.alive()) await ctx.refresh(['network', 'connections']);
}

/** Connect / Disconnect: the one inline non-destructive row action (button.small). */
const connAction = (ctx, c) => button({
  label: c.active ? t('net.down') : t('net.up_btn'), small: true,
  ariaLabel: c.active ? t('net.down_named', { name: connName(c.id) }) : t('net.up_named', { name: connName(c.id) }),
  testid: c.active ? 'conn-down' : 'conn-up',
  onClick: () => (c.active ? connDown(ctx, c) : connUp(ctx, c)),
});

// --- tables ---------------------------------------------------------------------------------

function portsTable() {
  return table({
    testid: 'net-ports',
    label: t('net.ports'),
    columns: [
      { key: 'interface', label: t('net.col.port'), render: (d) => d.interface },
      { key: 'kind', label: t('net.col.kind'), render: (d) => kindWord(d.type) },
      { key: 'state', label: t('net.state'), status: true, render: (d) => status(levels.device(d), stateWord(d.state)) },
      { key: 'ipv4', label: t('net.col.ipv4'), render: (d) => listOr(d.ipv4) },
      { key: 'gateway', label: t('net.gateway'), opt: true, render: (d) => d.gateway4 || '—' },
      { key: 'dns', label: t('net.col.dns'), opt: true, render: (d) => listOr(d.dns4) },
      { key: 'mac', label: t('net.col.mac'), mono: true, opt: true, meta: false, render: (d) => d.hw_address || '—' },
    ],
    rows: [],
    key: (d) => d.interface,
    href: (d) => ifaceHref(d.interface),
    empty: t('net.empty'),
  });
}

function savedTable(ctx, emptyText) {
  return table({
    testid: 'net-saved',
    label: t('net.saved'),
    columns: [
      { key: 'id', label: t('net.name'), render: (c) => connName(c.id) },
      { key: 'kind', label: t('net.col.kind'), render: (c) => kindWord(c.type) },
      { key: 'address', label: t('net.col.address'), cls: 'wrap', render: (c) => methodWord(c.ipv4_method) },
      { key: 'port', label: t('net.col.port'), opt: true, render: (c) => c.device || '—' },
      { key: 'state', label: t('net.state'), status: true, render: (c) => (c.active ? status('ok', t('net.active')) : status('off', t('net.inactive'))) },
    ],
    rows: [],
    key: (c) => c.uuid,
    actions: (c) => connAction(ctx, c),
    actionsLabel: (c) => t('common.actions_for', { name: connName(c.id) }),
    empty: emptyText || t('net.saved_empty'),
  });
}

/**
 * Fills `slot` from a store source: error box when there is no data, a small
 * warning above the data when a later poll failed, else the node from `build`.
 */
function fill(ctx, slot, st, key, build) {
  if (!st.data && st.error) {
    slot.replaceChildren(errorBox(st.error, () => ctx.refresh([key])));
    return;
  }
  if (!st.data) return;
  const node = build(st.data);
  const warn = st.error ? alert('warn', errText(st.error)) : null;
  const want = [warn, node].filter(Boolean);
  if (want.length !== slot.childNodes.length || want.some((n, i) => slot.childNodes[i] !== n)) slot.replaceChildren(...want);
}

/** The host name for https://<name>.local, "" while it is not known. */
const hostOf = (ctx) => { const s = ctx.store.data('system'); return (s && s.hostname) || ''; };

const nonLoop = (list) => (list || []).filter((x) => x.type !== 'loopback');

// --- #/network ------------------------------------------------------------------------------

export async function group(main, ctx) {
  const net0 = ctx.store.data('network');
  const lv0 = net0 ? levels.connectivity(net0) : 'unknown';
  const content = objectPage(main, {
    ctx, level: lv0, levelLabel: levelWord(lv0), name: t('tree.network'),
    fact: net0 ? connWord(net0) : t('common.loading'), testid: 'network-head',
  });
  const wifi = {};

  const ports = portsTable();
  const portsSlot = h('div.stack.tight');
  const saved = savedTable(ctx);
  const savedSlot = h('div.stack.tight');
  content.append(
    addressPanel(ctx, () => hostOf(ctx)),
    panel({ title: t('net.ports'), testid: 'net-ports-panel' }, portsSlot),
    panel({ title: t('net.saved'), testid: 'net-saved-panel' }, savedSlot),
  );

  ctx.watch(['network'], (s) => {
    const st = s.get('network');
    if (st.data) {
      patchHeader(main, levels.connectivity(st.data), connWord(st.data));
      if (nonLoop(st.data.devices).some((d) => kindId(d.type) === 'wifi')) {
        const c = mountWifi(main, ctx, wifi);
        if (c) c.sync(st.data);
      }
    } else if (st.error) patchHeader(main, 'unknown', t('status.unknown'));
    fill(ctx, portsSlot, st, 'network', (d) => { ports.update(nonLoop(d.devices)); return ports; });
  });
  ctx.watch(['connections'], (s) => {
    fill(ctx, savedSlot, s.get('connections'), 'connections', (d) => { saved.update(nonLoop(d.connections)); return saved; });
  });
}

// --- #/network/<iface> ----------------------------------------------------------------------

export async function iface(main, ctx) {
  const name = ctx.params.iface;
  const tab = ctx.params.tab === 'connections' ? 'connections' : 'summary';
  const findDev = (net) => nonLoop(net && net.devices).find((x) => x.interface === name) || null;
  const factOf = (d) => [kindWord(d.type), (d.ipv4 && d.ipv4[0]) || stateWord(d.state)].join(' · ');

  const d0 = findDev(ctx.store.data('network'));
  const lv0 = d0 ? levels.device(d0) : 'unknown';
  const content = objectPage(main, {
    ctx, level: lv0, levelLabel: levelWord(lv0), name,
    fact: d0 ? factOf(d0) : t('common.loading'),
    tabs: [
      { id: 'summary', label: t('tab.summary'), href: ifaceHref(name) },
      { id: 'connections', label: t('net.saved'), href: ifaceHref(name, 'connections') },
    ],
    active: tab,
    testid: 'iface-head',
  });
  const wifi = {};
  const slot = h('div.stack.tight');
  const notFound = () => panel({ title: tab === 'summary' ? t('tab.summary') : t('net.saved') },
    empty(t('net.not_found', { name }), linkButton({ label: t('net.back'), href: '#/network', small: true })));

  // Header (and the Wi-Fi switch on a Wi-Fi port) follows the network source on both tabs.
  ctx.watch(['network'], (s) => {
    const st = s.get('network');
    const d = findDev(st.data);
    if (d) {
      patchHeader(main, levels.device(d), factOf(d));
      if (kindId(d.type) === 'wifi') {
        const c = mountWifi(main, ctx, wifi);
        if (c) c.sync(st.data);
      }
    } else if (st.data || st.error) patchHeader(main, 'unknown', st.data ? t('net.st.unknown') : t('status.unknown'));
  });

  if (tab === 'summary') {
    const active = (s) => ((s.data('connections') || {}).connections || []).find((c) => c.device === name && c.address_editable);
    const change = button({
      label: t('net.addr.change'), small: true, testid: 'address-change',
      onClick: () => changeAddress(ctx, active(ctx.store), findDev(ctx.store.data('network'))),
    });
    const pnl = panel({ title: t('net.details'), testid: 'iface-summary', tools: change }, slot);
    const partOf = h('p.caption', { hidden: true, 'data-testid': 'iface-controller' });
    content.append(addressPanel(ctx, () => hostOf(ctx)), pnl, partOf);
    ctx.watch(['connections', 'network'], (s) => {
      const part = ((s.data('connections') || {}).connections || []).find((c) => c.device === name && c.controller);
      partOf.hidden = !part;
      partOf.textContent = part ? t('net.addr.port_of', { name: part.controller }) : '';
      change.hidden = !active(s) || pending((s.data('network') || {}).address_change);
    });
    let shown = null;
    ctx.watch(['network'], (s) => {
      const st = s.get('network');
      if (!st.data && st.error) { slot.replaceChildren(errorBox(st.error, () => ctx.refresh(['network']))); shown = null; return; }
      if (!st.data) return;
      const d = findDev(st.data);
      if (!d) { if (shown !== 'missing') { content.replaceChildren(notFound()); shown = 'missing'; } return; }
      if (shown === 'missing') { content.replaceChildren(pnl); }
      shown = 'dev';
      const ip4 = d.ipv4 && d.ipv4[0];
      // Keep focus on the copy button between polls (it is rebuilt with the sheet).
      const hadFocus = slot.contains(document.activeElement) && document.activeElement.dataset.testid === 'iface-copy-ip';
      const copy = ip4 ? copyButton(ip4.replace(/\/\d+$/, ''), t('net.kv.ipv4')) : null;
      if (copy) copy.dataset.testid = 'iface-copy-ip';
      slot.replaceChildren(...[
        st.error ? alert('warn', errText(st.error)) : null,
        kv([
          [t('net.state'), status(levels.device(d), stateWord(d.state)), { testid: 'iface-state' }],
          [t('net.col.kind'), kindWord(d.type)],
          d.connection ? [t('net.kv.connection'), connName(d.connection)] : null,
          [t('net.kv.ipv4'), ip4 ? h('span.row', listOr(d.ipv4), copy) : '—'],
          [t('net.kv.ipv6'), listOr(d.ipv6)],
          [t('net.gateway'), d.gateway4 || '—'],
          [t('net.kv.dns'), listOr(d.dns4)],
          [t('net.kv.mac'), d.hw_address || '—', { mono: true }],
        ], { two: true }),
      ].filter(Boolean));
      if (hadFocus && copy) copy.focus({ preventScroll: true });
    });
    return;
  }

  // Saved networks of this port: the ones active on it, plus inactive ones of the
  // same kind (NetworkManager reports a device only for active connections).
  const saved = savedTable(ctx, t('net.saved_empty'));
  content.append(panel({ title: t('net.saved'), testid: 'iface-saved' }, slot), h('p.caption', t('net.saved_caption')));
  ctx.watch(['connections', 'network'], (s) => {
    const dev = findDev(s.data('network'));
    const kind = dev ? kindId(dev.type) : null;
    fill(ctx, slot, s.get('connections'), 'connections', (d) => {
      saved.update(nonLoop(d.connections).filter((c) => c.device === name || (!c.device && !c.active && kind && kindId(c.type) === kind)));
      return saved;
    });
  });
}
