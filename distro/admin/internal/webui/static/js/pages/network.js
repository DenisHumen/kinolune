// SPDX-License-Identifier: MPL-2.0
// The network (#/network): how the home is joined, what the server opens to it, details;
// and one port of the server (#/network/<iface>).

import { register } from '../actions.js';
import { ApiError, post, put } from '../api.js';
import { hostname } from '../objects.js';
import { levels, store } from '../store.js';
import {
  alert, art, blank, button, confirmDialog, copyButton, facts, fold, h, icon, keepFocus, kv, linkButton, live, nameCell, obj, page, panel, points, say, settingRow, switchEl, t, table, uid, withMark,
} from '../ui.js';
import { addressPanel, changeAddress, pending } from './address.js';
import { checkNetwork } from './network-check.js';
import { chooseWifi, forgetWifi, joinSaved, wifiIsOnlyWay, wifiPanel, wifiSignal } from './network-wifi.js';

// --- words ----------------------------------------------------------------------------------

/** Type of NetworkManager → ethernet | wifi | bridge | other. */
const kindOf = (type) => ({ ethernet: 'ethernet', '802-3-ethernet': 'ethernet', wifi: 'wifi', '802-11-wireless': 'wifi', bridge: 'bridge' }[type] || 'other');
const kindWord = (type) => ({ ethernet: t('net.kind.ethernet'), wifi: t('net.kind.wifi'), bridge: t('net.kind.bridge'), other: t('net.kind.other') }[kindOf(type)]);
function stateWord(state) {
  if (['prepare', 'config', 'need-auth', 'ip-config', 'ip-check', 'secondaries'].includes(state)) return t('net.st.connecting');
  return { activated: t('net.st.connected'), disconnected: t('net.st.disconnected'), unavailable: t('net.st.unavailable'), unmanaged: t('net.st.unmanaged'), deactivating: t('net.st.disconnecting'), failed: t('net.st.failed') }[state] || t('net.st.unknown');
}
const methodWord = (m) => ({ auto: t('net.method.auto'), manual: t('net.method.manual'), 'link-local': t('net.method.link_local'), shared: t('net.method.shared'), disabled: t('net.method.disabled') }[m] || m || '—');

/** Names of networks belong to the person, except the automatic "Wired connection N" in our languages. */
const WIRED = /^(Wired connection|Проводное подключение|Дротове з’єднання|Дротове підключення) (\d+)$/;
const connName = (id) => { const m = WIRED.exec(String(id || '')); return m ? t('net.wired_n', { n: m[2] }) : id || '—'; };
const listOr = (a) => (a?.length ? a.join(', ') : '—');
const bare = (a) => String(a || '').replace(/\/\d+$/, '');

// --- what there is ----------------------------------------------------------------------------

const real = (list) => (list || []).filter((x) => x.type !== 'loopback');
const devices = () => real(store.data('network')?.devices);
const connections = () => real(store.data('connections')?.connections);
/** The port the home reaches the server by. */
const mainDevice = () => devices().find((d) => d.state === 'activated' && d.gateway4) || devices().find((d) => d.ipv4?.length) || null;
/** The connection whose address can be changed here. */
const editable = (name) => connections().find((c) => c.device === name && c.address_editable) || null;
const mayChange = (d) => d && editable(d.interface) && !pending(store.data('network')?.address_change);
/** Wi-Fi is there and on: a network can be chosen. */
const wifiReady = () => { const n = store.data('network'); return Boolean(n?.wireless_enabled && n.wireless_hardware_enabled !== false && devices().some((d) => kindOf(d.type) === 'wifi' && d.state !== 'unmanaged')); };
const change = (ctx, d) => changeAddress(ctx, editable(d.interface), d);

// --- actions --------------------------------------------------------------------------------

const again = (ctx) => (ctx.alive() ? ctx.refresh(['network', 'connections']) : null);
async function connUp(ctx, c) {
  await post(`/api/v1/network/connections/${encodeURIComponent(c.uuid)}/up`, undefined, { label: t('net.up_named', { name: connName(c.id) }) });
  await again(ctx);
}
async function connDown(ctx, c) {
  const label = t('net.down_named', { name: connName(c.id) });
  if (!(await confirmDialog({ title: `${label}?`, ok: t('net.down'), danger: true, testid: 'confirm-down', points: [['offline', t('net.down_warn')], ['check', t('net.down_files')]] }))) return;
  await post(`/api/v1/network/connections/${encodeURIComponent(c.uuid)}/down`, undefined, { label });
  await again(ctx);
}

register('network', (ctx) => {
  const d = mainDevice();
  return [[
    mayChange(d) ? { id: 'address', label: t('net.addr.change'), hint: t('net.addr.change_hint'), icon: 'globe', run: () => change(ctx, d) } : null,
    wifiReady() ? { id: 'wifi', label: t('wifi.connect'), hint: t('wifi.connect_hint'), icon: 'wifi', run: () => chooseWifi(ctx) } : null,
  ], [
    { id: 'check', label: t('chk.title'), hint: t('chk.hint'), icon: 'pulse', run: () => checkNetwork() },
    { id: 'doors', label: t('net.doors'), hint: t('net.doors_hint'), icon: 'shield', href: '#/network/doors' },
  ]];
});
register('device', (ctx, d) => {
  const on = connections().find((c) => c.device === d.interface && c.active);
  return [
    [mayChange(d) ? { id: 'address', label: t('net.addr.change'), hint: t('net.addr.change_hint'), icon: 'globe', testid: 'address-change', run: () => change(ctx, d) } : null,
      kindOf(d.type) === 'wifi' && wifiReady() ? { id: 'choose', label: t('wifi.connect'), hint: t('wifi.connect_hint'), icon: 'wifi', run: () => chooseWifi(ctx) } : null],
    [on ? { id: 'down', label: t('net.down'), hint: connName(on.id), icon: 'offline', danger: true, run: () => connDown(ctx, on) } : null],
  ];
});

/** Wi-Fi of the server on and off; a hardware switch has the last word. */
function wifiRow(ctx, net) {
  const id = uid('wifi');
  const noteId = uid('wifin');
  const hw = net.wireless_hardware_enabled !== false;
  const d = devices().find((x) => kindOf(x.type) === 'wifi');
  const note = !hw ? t('net.wifi_hw_off') : !net.wireless_enabled ? t('net.wifi_off_text') : d?.state === 'activated' ? [connName(d.connection), wifiSignal().toLowerCase(), bare(listOr(d.ipv4))].filter(Boolean).join(', ') : t('net.wifi_idle');
  return h('li', { 'data-testid': 'wifi-control' }, icon('wifi'), h('span', h('b', { id }, t('net.wifi')), h('small', { id: noteId }, note)),
  wifiReady() ? button({ label: t('wifi.choose'), small: true, testid: 'wifi-choose', onClick: () => chooseWifi(ctx) }) : null, switchEl({
    checked: Boolean(net.wireless_enabled), disabled: !hw, labelledby: id, describedby: noteId, testid: 'wifi',
    onChange: async (on) => {
      if (!on && wifiIsOnlyWay() && !(await confirmDialog({ title: t('wifi.off_q'), ok: t('net.wifi_off'), danger: true, testid: 'confirm-wifi-off', points: [['offline', t('wifi.off_lost')], ['server', t('wifi.off_back')]] }))) throw new ApiError(0, 'aborted', 'aborted');
      await put('/api/v1/network/wireless', { enabled: on }, { label: on ? t('net.wifi_on') : t('net.wifi_off') });
      await again(ctx);
    },
  }));
}

// --- the way from the internet to the server ------------------------------------------------------

/** Where the way is broken: between us and the router, or beyond it. */
const cutAt = (net, d) => (['none', 'limited', 'portal'].includes(net.connectivity) ? (d?.gateway4 ? 'net' : 'router') : '');
function way(net) {
  const d = mainDevice();
  const cut = cutAt(net, d);
  const step = (picture, name, note, cls = '') => h('li', { class: cls }, h('span.pic', picture), h('b', name), h('small', note));
  const wire = (broken) => h('li.wire', { 'aria-hidden': 'true', class: broken ? 'broken' : null });
  return h('ol.way4',
    step(art.globe(), t('net.internet'), net.connectivity === 'full' ? t('net.there') : net.connectivity === 'portal' ? t('net.conn.portal') : cut ? t('net.not_there') : t('net.conn.unknown'), `net${cut ? ' cut' : ''}`), wire(cut),
    step(art.router(), t('net.router'), d?.gateway4 || t('net.no_router'), d?.gateway4 ? '' : 'cut'), wire(cut === 'router'),
    step(art.server(), hostname(), bare(d?.ipv4?.[0]) || t('net.no_address')));
}

function overview(body, ctx) {
  body.append(live(ctx, ['network', 'connections', 'system'], (net) => {
    const d = mainDevice();
    const c = d && connections().find((x) => x.device === d.interface && x.active);
    const cut = cutAt(net, d);
    const ip = bare(d?.ipv4?.[0]);
    const name = store.data('system')?.hostname;
    return [
      panel({ title: cut ? t('net.where_cut') : t('net.way'), tools: cut ? null : button({ label: t('chk.title'), small: true, testid: 'net-check', onClick: () => checkNetwork() }) }, way(net)),
      cut ? panel({ title: t('net.what_check') }, points(cut === 'net'
        ? [['check', t('net.check_home')], ['refresh', t('net.check_router')], ['clock', t('net.check_call')]]
        : [['server', t('net.check_cable')], ['refresh', t('net.check_router')]])) : null,
      panel({ title: t('net.joined'), testid: 'net-ports' }, h('ul.facts', devices().filter((x) => kindOf(x.type) !== 'wifi').map((x) => h('li', icon('server'),
        h('span', h('b', kindWord(x.type)), h('small', [x.interface, stateWord(x.state).toLowerCase()].join(', '))), linkButton({ label: t('act.open'), href: `#/network/${encodeURIComponent(x.interface)}`, small: true }))),
      devices().some((x) => kindOf(x.type) === 'wifi') ? wifiRow(ctx, net) : null,
      ip ? h('li', icon('globe'), h('span', h('b', t('net.addr.title')), h('small', `${ip}. ${c?.ipv4_method === 'manual' ? t('net.addr.is_manual') : t('net.addr.is_auto')}`)),
        mayChange(d) ? button({ label: t('net.addr.change_short'), small: true, testid: 'address-change', ariaLabel: t('net.addr.change'), onClick: () => change(ctx, d) }) : null) : null,
      name ? h('li', icon('link'), h('span', h('b', t('net.local_name')), h('small', `${name}.local. ${t('net.local_name_text')}`)), copyButton(`${name}.local`, t('net.local_name'), 'net-copy-name')) : null)),
    ];
  }, { title: t('net.unread'), text: t('net.unread_text'), rows: 6 }));
}

// --- what is open to the home ------------------------------------------------------------------------

const DOOR = {
  media: () => ['library', t('fw.media'), t('fw.media_who')], smb: () => ['folder', t('fw.smb'), t('fw.smb_who')],
  discovery: () => ['network', t('fw.discovery'), t('fw.discovery_who')], cockpit: () => ['server', t('fw.cockpit'), t('fw.cockpit_who')],
};
const portsOf = (o) => [...(o.ports || []), ...(o.services || [])].join(', ');

function doors(body, ctx) {
  const list = h('div.s-rows', { 'data-testid': 'fw-openings' });
  const rows = new Map();
  let drawn = '';
  const set = (o, name) => async (on) => {
    await put(`/api/v1/firewall/openings/${encodeURIComponent(o.name)}`, { open: on }, { label: on ? t('node.task_fw_open', { name }) : t('node.task_fw_close', { name }) });
    await store.refresh(['firewall']);
  };
  const zones = table({
    testid: 'fw-zones', label: t('fw.zones'), key: (z) => z.name, empty: t('common.none'),
    columns: [
      { key: 'name', label: t('node.fw_zone'), render: (z) => z.title },
      { key: 'interfaces', label: t('node.fw_ifaces'), render: (z) => listOr(z.interfaces) },
      { key: 'services', label: t('node.fw_services'), render: (z) => listOr(z.services) },
      { key: 'ports', label: t('node.fw_ports'), render: (z) => listOr(z.ports) },
    ],
  });
  const folded = fold(t('fw.zones'), zones);
  body.append(h('p.mut', t('fw.subtitle')), live(ctx, 'firewall', (fw) => {
    const open = (fw.openings || []).filter((o) => o.name !== 'ssh');
    const key = JSON.stringify(open.map((o) => [o.name, portsOf(o)]));
    if (key !== drawn) {
      drawn = key;
      rows.clear();
      keepFocus(list, () => list.replaceChildren(...(open.length ? open.map((o) => {
        const [sign, name, whom] = DOOR[o.name]?.() || ['network', o.title || o.name, ''];
        const row = settingRow({ title: name, description: [whom, t('fw.ports', { list: portsOf(o) || '—' })].filter(Boolean).join(' '), checked: o.open, testid: `fw-${o.name}`, onChange: set(o, name) });
        row.prepend(obj(sign, 'ok', 'x24'));
        rows.set(o.name, row.querySelector('input'));
        return row;
      }) : [h('p.mut', t('node.fw_none'))])));
    }
    // The same doors: only their switches, never one that is being changed.
    for (const o of open) { const i = rows.get(o.name); if (i && i.getAttribute('aria-busy') !== 'true') i.checked = Boolean(o.open); }
    zones.update((fw.zones || []).map((z) => ({ ...z, title: z.name === fw.default_zone ? `${z.name} (${t('node.fw_default')})` : z.name })));
    return [fw.running ? null : alert('warn', t('fw.not_running')), list, folded];
  }, { title: t('fw.unread') }));
}

// --- details --------------------------------------------------------------------------------------------

const sheetOf = (d) => kv([
  [t('net.state'), say(levels.device(d), stateWord(d.state)), { testid: 'iface-state' }],
  [t('net.addr.mask'), d.ipv4?.length ? [h('code', listOr(d.ipv4)), copyButton(bare(d.ipv4[0]), t('net.kv.ipv4'), 'iface-copy-ip')] : '—'],
  [t('net.gateway'), d.gateway4 ? h('code', d.gateway4) : '—'],
  [t('net.kv.dns'), d.dns4?.length ? h('code', listOr(d.dns4)) : '—'],
  [t('net.kv.ipv6'), d.ipv6?.length ? h('code', listOr(d.ipv6)) : '—'],
  [t('net.kv.connection'), d.connection ? connName(d.connection) : '—'],
  [t('net.kv.mac'), d.hw_address ? [h('code', d.hw_address), copyButton(d.hw_address, t('net.kv.mac'), 'iface-copy-mac')] : '—'],
], { testid: 'iface-summary' });

function savedTable(ctx) {
  return table({
    testid: 'net-saved', label: t('net.saved'), key: (c) => c.uuid, empty: t('net.saved_empty'),
    columns: [
      { key: 'id', label: t('net.name'), render: (c) => nameCell({ name: connName(c.id), note: `${kindWord(c.type)}${c.device ? `, ${c.device}` : ''}` }) },
      { key: 'state', label: t('net.state'), status: true, render: (c) => say(c.active ? 'ok' : 'off', c.active ? t('net.active') : t('net.inactive')) },
      { key: 'address', label: t('net.col.address'), opt: true, render: (c) => methodWord(c.ipv4_method) },
    ],
    actions: (c) => (kindOf(c.type) === 'wifi' ? [
      c.active ? { id: 'down', label: t('net.down'), icon: 'offline', testid: 'conn-down', onSelect: () => connDown(ctx, c) }
        : wifiReady() ? { id: 'up', label: t('net.up_btn'), icon: 'wifi', testid: 'conn-up', onSelect: () => joinSaved(ctx, c.uuid, c.id) } : null,
      { id: 'forget', label: t('wifi.forget'), icon: 'delete', danger: true, testid: 'wifi-forget', onSelect: () => forgetWifi(ctx, c.uuid, c.id) },
    ].filter(Boolean) : button({
      label: c.active ? t('net.down') : t('net.up_btn'), small: true, testid: c.active ? 'conn-down' : 'conn-up', ariaLabel: c.active ? t('net.down_named', { name: connName(c.id) }) : t('net.up_named', { name: connName(c.id) }),
      onClick: () => (c.active ? connDown(ctx, c) : connUp(ctx, c)),
    })),
  });
}
/** Saved networks, all or those a port can use (NetworkManager names a port only for the ones in use). */
function saved(ctx, device) {
  const tbl = savedTable(ctx);
  return panel({ title: t('net.saved'), testid: 'net-saved-panel' }, live(ctx, ['connections', 'network'], () => {
    const d = device && devices().find((x) => x.interface === device);
    tbl.update(connections().filter((c) => !device || c.device === device || (!c.device && !c.active && d && kindOf(c.type) === kindOf(d.type))));
    return tbl;
  }, { title: t('net.unread') }));
}

function details(body, ctx) {
  body.append(live(ctx, ['network'], () => devices().filter((d) => d.state === 'activated').map((d) => panel({ title: `${kindWord(d.type)}, ${d.interface}` }, sheetOf(d))), { title: t('net.unread'), rows: 6 }), saved(ctx));
}

// --- pages ----------------------------------------------------------------------------------------------

function head() {
  const st = store.get('network');
  const net = st.data;
  if (!net) return { art: withMark(art.router(), st.error ? 'unknown' : 'ok'), level: 'unknown', state: st.error ? t('status.unknown') : t('common.loading') };
  const d = mainDevice();
  const cut = cutAt(net, d);
  const tech = [bare(d?.ipv4?.[0]), d?.interface].filter(Boolean).join(', ');
  const retry = button({ label: t('chk.title'), icon: 'pulse', kind: 'primary', testid: 'net-retry', onClick: async () => { await checkNetwork(); await store.refresh(['network', 'connections']); } });
  if (cut === 'router') return { art: withMark(art.router(), 'bad'), level: 'bad', state: t('net.head_no_router'), text: t('net.head_no_router_text'), main: retry, tech };
  if (cut) return { art: withMark(art.router(), levels.connectivity(net)), level: levels.connectivity(net), state: net.connectivity === 'portal' ? t('net.conn.portal') : cut === 'net' ? t('trouble.net_limited') : t('trouble.net_none'), text: t('net.head_no_net_text'), main: retry, tech };
  return { art: art.router(), level: net.connectivity === 'full' ? 'ok' : 'unknown', state: net.connectivity === 'full' ? t('net.head_ok') : t('net.head_unsure'), text: t('net.head_text'), tech };
}

const TABS = { summary: overview, doors, details };
export function network(main, ctx, tab = 'summary') {
  const open = (store.data('firewall')?.openings || []).filter((o) => o.open).length;
  const body = page(main, {
    ctx, ref: 'network/all', keys: ['network', 'connections', 'system'], head, active: tab, testid: 'network-page',
    tabs: [{ id: 'summary', label: t('tab.summary') }, { id: 'doors', label: t('net.doors'), count: open || null }, { id: 'details', label: t('node.details') }],
  });
  if (tab === 'summary') body.append(addressPanel(ctx), wifiPanel(ctx));
  TABS[tab](body, ctx);
}

export async function iface(main, ctx) {
  const name = ctx.params.iface;
  const find = () => devices().find((x) => x.interface === name) || null;
  if (!store.data('network')) await ctx.refresh(['network']);
  if (!ctx.alive()) return;
  if (store.data('network') && !find()) {
    main.append(blank({ level: 1, art: withMark(art.router(), 'off'), title: t('net.not_found', { name }), action: linkButton({ label: t('tree.network'), href: '#/network' }) }));
    return;
  }
  const body = page(main, {
    ctx, ref: `device/${name}`, keys: ['network', 'connections'], testid: 'iface-page',
    head: () => {
      const d = find();
      if (!d) return { art: art.router(), name, level: 'unknown', state: t('status.unknown') };
      const level = levels.device(d);
      return { art: withMark(art.router(), level), name, level, state: stateWord(d.state), text: [kindWord(d.type), d.connection ? connName(d.connection) : ''].filter(Boolean).join(', '), tech: bare(d.ipv4?.[0]) };
    },
  });
  body.append(addressPanel(ctx), wifiPanel(ctx), panel({ title: t('net.details') }, live(ctx, ['network', 'connections'], (net) => {
    const d = find();
    const part = connections().find((c) => c.device === name && c.controller);
    return d ? [kindOf(d.type) === 'wifi' ? h('ul.facts', wifiRow(ctx, net)) : null, sheetOf(d), part ? h('p.caption', { 'data-testid': 'iface-controller' }, t('net.addr.port_of', { name: part.controller })) : null] : null;
  }, { title: t('net.unread'), rows: 6 })), saved(ctx, name));
}
