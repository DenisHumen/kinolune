// SPDX-License-Identifier: MPL-2.0
// Pages of the admin UI. Each page: {title, icon, feature?, render(main, ctx)}.
// Data only from the documented API (internal/server/openapi.yaml; users, sharing and SSH
// from DIST-018 when /api/v1/openapi.yaml lists them).

import { ApiError, del, get, post, put, waitForService } from './api.js';
import { bytes, currentLang, dateTime, duration, num, t } from './i18n.js';
import { askAdminPassword, chip, confirmDialog, dialog, errText, every, fail, graph, h, icon, kv, meter, stopTimer, switchEl, toast } from './ui.js';

const RELEASES_URL = 'https://github.com/DenisHumen/kinolune/releases';

const head = (title, sub, ...actions) => h('div.page-head', h('div', h('h1', title), sub ? h('p.muted', sub) : null), actions.length ? h('div.row', actions) : null);
const panel = (title, ...kids) => h('section.panel', title ? h('h3', title) : null, ...kids);
/** A panel whose title opens the page with the details (no extra «more» buttons). */
const linkPanel = (title, href, testid, ...kids) => h('section.panel', h('h3', h('a.title-link', { href, 'data-testid': testid }, title)), ...kids);
const tryGet = (p) => get(p).catch((e) => (e instanceof ApiError && e.status !== 401 ? { __error: e } : Promise.reject(e)));
const failed = (x) => x && x.__error;
const errBox = (x) => h('div.alert.bad', errText(x.__error));

function activeChip(u) {
  if (u.active_state === 'active') return chip(t('svc.active'), 'ok');
  if (u.active_state === 'failed') return chip(t('svc.failed'), 'bad');
  if (u.active_state === 'activating' || u.active_state === 'reloading') return chip(t('svc.starting'), 'warn');
  if (u.load_state === 'not-found') return chip(t('svc.missing'));
  return chip(t('svc.inactive'));
}

function healthChip(hl) {
  const s = (hl && hl.status) || 'unknown';
  return chip(t(`disk.health.${s}`), s === 'ok' ? 'ok' : s === 'warning' ? 'warn' : s === 'failing' ? 'bad' : '');
}

const updateStateChip = (u) => {
  const s = u && u.state;
  const kind = { 'up-to-date': 'ok', available: 'warn', downloaded: 'warn', staged: 'warn', 'rollback-queued': 'warn' }[s] || '';
  return chip(t(`upd.state.${s || 'unknown'}`), kind);
};

/** Reboot-like action: waits for the machine to come back, then reloads to the login page. */
async function waitReboot(main, text) {
  stopTimer(); // the page's own refresh would only show errors while the server is down
  const status = h('p.muted.busy', text);
  main.replaceChildren(head(t('reboot.title')), panel(null, status, h('p.caption', t('reboot.hint'))));
  const back = await waitForService({
    onTick: ({ up, wentDown }) => { status.textContent = !wentDown ? text : up ? t('reboot.back') : t('reboot.down'); },
  });
  if (back) location.reload();
  else status.replaceWith(h('div.alert.warn', t('reboot.timeout')));
}

/** Reboot or power off with the server's one-time confirmation (also on the node summary). */
async function powerAction(main, action) {
  // Step 1 without a token: the server answers 409 with a one-time token and the inhibitors.
  let first;
  try {
    await post(`/api/v1/power/${action}`);
    return waitReboot(main, t(`power.${action}_going`));
  } catch (e) {
    if (!(e instanceof ApiError) || e.body.error !== 'confirmation_required') return fail(e);
    first = e.body;
  }
  const inh = (first.inhibitors || []);
  const ok = await confirmDialog({
    title: t(`power.${action}`), text: t(`power.${action}_text`), ok: t(`power.${action}`), danger: true,
    extra: inh.length ? h('div.alert.warn', t('power.inhibitors'), h('ul', inh.map((i) => h('li', `${i.who}: ${i.why}`)))) : null,
  });
  if (!ok) return;
  try {
    await post(`/api/v1/power/${action}`, { confirm: first.confirm_token });
  } catch (e) { return fail(e); }
  if (action === 'reboot') await waitReboot(main, t('power.reboot_going'));
  else main.replaceChildren(head(t('power.poweroff')), panel(null, h('p', t('power.poweroff_done'))));
}

// --- dashboard ---------------------------------------------------------------------------

async function dashboard(main) {
  const body = h('div.stack');
  const nodeBtn = (action, ic, kind = '') => h(`button${kind}`, { type: 'button', 'data-testid': `node-${action}`, onclick: () => powerAction(main, action) }, icon(ic), t(`power.${action}`));
  main.append(head(t('dash.title'), null, nodeBtn('reboot', 'refresh'), nodeBtn('poweroff', 'power', '.danger')), body);
  body.append(...[1, 2, 3].map(() => h('div.skeleton')));
  const draw = async () => {
    const [sys, disks, svcs, upd, net, nts, hist] = await Promise.all([
      tryGet('/api/v1/system'), tryGet('/api/v1/disks'), tryGet('/api/v1/services'), tryGet('/api/v1/system/update'), tryGet('/api/v1/network'),
      tryGet('/api/v1/notices'), tryGet('/api/v1/system/history'),
    ]);
    const parts = [];
    const unread = failed(nts) ? [] : (nts.notices || []).filter((n) => !n.read);
    const list = failed(svcs) ? [] : (svcs.services || []);
    const badSvcs = list.filter((u) => u.active_state === 'failed');
    const drives = failed(disks) ? [] : (disks.drives || []);
    const sick = drives.filter((d) => d.health && (d.health.status === 'warning' || d.health.status === 'failing'));

    // The focal point: is this machine all right?
    const issues = unread.length + badSvcs.length + sick.length;
    const worst = unread.some((n) => n.level === 'critical') || drives.some((d) => d.health?.status === 'failing') ? 'bad' : issues ? 'warn' : '';
    parts.push(h(`div.health${worst ? '.' + worst : ''}`, { 'data-testid': 'health' },
      h('span.lamp', { 'aria-hidden': 'true' }),
      h('strong', issues ? t('dash.health_issues', { n: issues }) : t('dash.health_ok')),
      issues ? h('span.why', [unread.length ? t('dash.why_notices', { n: unread.length }) : null,
        badSvcs.length ? t('dash.why_services', { n: badSvcs.length }) : null,
        sick.length ? t('dash.why_disks', { n: sick.length }) : null].filter(Boolean).join('  ·  ')) : null,
      failed(sys) ? null : h('span.meta', [sys.os_version ? `Kinolune OS ${sys.os_version}` : null, sys.uptime_seconds ? t('dash.up_for', { d: duration(sys.uptime_seconds) }) : null].filter(Boolean).join('  ·  '))));

    // Notices (DIST-016): unread ones, worded here from their code.
    if (unread.length) {
      const level = { critical: 'bad', warning: 'warn', info: 'ok' };
      parts.push(panel(t('notice.title'),
        h('ul.notices', { 'data-testid': 'notices' }, unread.map((n) => h(`li.${level[n.level] || 'info'}`, { 'data-notice': n.code },
          h('span.lamp', { 'aria-hidden': 'true' }),
          h('div.what',
            h('strong', t(`notice.${n.code}.title`, n.params || {})),
            h('span', t(`notice.${n.code}.text`, n.params || {}))),
          h('span.when', [dateTime(n.last), n.count > 1 ? t('notice.count', { n: n.count }) : null].filter(Boolean).join(' · ')),
          h('button.small.ghost', { type: 'button', onclick: async () => {
            try { await post(`/api/v1/notices/${encodeURIComponent(n.id)}/read`); } catch (e) { fail(e); }
            draw().catch(fail);
          } }, t('notice.read')))))));
    }

    const top = h('div.stack');
    let sysPanel = null;
    if (failed(sys)) top.append(panel(t('dash.system'), errBox(sys)));
    else {
      const load = (sys.load || [0, 0, 0]);
      const cpuFrac = sys.cpus ? load[0] / sys.cpus : 0;
      const used = sys.memory_total ? (sys.memory_total - sys.memory_available) : 0;
      const gauge = (label, value, frac, testid, warn, bad) => h('div.gauge', h('div.label', h('span', label), h('b', { 'data-testid': testid }, value)), meter(frac, warn, bad));
      const pts = failed(hist) ? [] : (hist.points || []);
      const last = pts[pts.length - 1] || {};
      const rate = (v) => `${v >= 1 ? bytes(v) : `0 ${t('graph.b')}`}/${t('graph.sec')}`;
      const card = (title, now, g) => h('div.graph-card', h('div.graph-head', h('span', title), h('b', now)), g);
      top.append(panel(t('dash.load_hour'),
        h('div.graphs',
          card(t('dash.cpu'), h('span', { 'data-testid': 'cpu' }, `${num(Math.min(cpuFrac, 9.99) * 100)} %`),
            graph({ points: pts, series: [{ key: 'cpu', label: t('graph.cpu') }], fmt: (v) => `${num((v || 0) * 100)} %`, max: 1, testid: 'graph-cpu' })),
          card(t('dash.ram'), h('span', { 'data-testid': 'ram' }, `${bytes(used)} / ${bytes(sys.memory_total)}`),
            graph({ points: pts, series: [{ key: 'mem_used', label: t('graph.used') }], fmt: (v) => bytes(v || 0), max: sys.memory_total || last.mem_total, testid: 'graph-ram' })),
          card(t('dash.network'), `↑ ${rate(last.net_tx)}  ↓ ${rate(last.net_rx)}`,
            graph({ points: pts, series: [{ key: 'net_tx', label: t('graph.out') }, { key: 'net_rx', label: t('graph.in') }], fmt: rate, testid: 'graph-net' })),
          card(t('dash.disks'), `${t('graph.read').toLowerCase()} ${rate(last.disk_read)} · ${t('graph.write').toLowerCase()} ${rate(last.disk_write)}`,
            graph({ points: pts, series: [{ key: 'disk_read', label: t('graph.read') }, { key: 'disk_write', label: t('graph.write') }], fmt: rate, testid: 'graph-disk' }))),
        h('p.caption', t('dash.load', { a: num(load[0], 2), b: num(load[1], 2), c: num(load[2], 2), n: sys.cpus || '?' }))));
      sysPanel = panel(t('dash.system'), kv([
        [t('dash.host'), sys.hostname],
        [t('dash.os'), sys.os_version ? `Kinolune OS ${sys.os_version}` : '—'],
        [t('dash.kernel'), h('span.mono', sys.kernel || '—')],
        [t('dash.uptime'), duration(sys.uptime_seconds)],
      ]));
    }
    parts.push(top);

    // The signature: the node's drive bays with their lamps.
    if (failed(disks)) parts.push(panel(t('dash.disks'), errBox(disks)));
    else {
      const lamp = (d) => ({ ok: 'ok', warning: 'warn', failing: 'bad' }[d.health?.status] || '');
      parts.push(linkPanel(t('dash.disks'), '#/disks', null,
        drives.length ? h('div.bays', { 'data-testid': 'bays' }, drives.map((d) => h(`a.bay${lamp(d) ? '.' + lamp(d) : ''}`, { href: '#/disks', title: t(`disk.health.${d.health?.status || 'unknown'}`) },
          h('span.lamp', { 'aria-hidden': 'true' }),
          h('b', [d.vendor, d.model].filter(Boolean).join(' ') || d.id),
          h('small', [bytes(d.size), d.system ? t('disk.system') : null,
            d.health && Number.isFinite(d.health.temperature_c) && d.health.temperature_c > 0 ? `${num(d.health.temperature_c)} °C` : null,
            t(`disk.health.${d.health?.status || 'unknown'}`)].filter(Boolean).join(' · ')))))
          : h('p.muted', t('disk.none'))));
    }

    const bottom = h('div.grid');
    if (sysPanel) bottom.append(sysPanel);
    if (failed(upd)) bottom.append(panel(t('dash.updates'), errBox(upd)));
    else {
      bottom.append(linkPanel(t('dash.updates'), '#/updates', 'dash-updates',
        h('div.stack',
          h('div.row', updateStateChip(upd), upd.operation ? chip(t(`upd.op.${upd.operation.kind}`), 'warn') : null),
          kv([
            [t('upd.current'), h('span.mono', upd.current_version || '—')],
            upd.available ? [t('upd.available'), h('span.mono', upd.available.version || upd.available.digest)] : null,
            [t('upd.last_check'), dateTime(upd.last_check)],
          ]))));
    }
    if (!failed(svcs)) {
      bottom.append(linkPanel(t('dash.services'), '#/system', null,
        h('div.stack',
          h('div.row', chip(t('dash.services_count', { n: list.filter((u) => u.active_state === 'active').length, all: list.length }), badSvcs.length ? 'bad' : 'ok')),
          badSvcs.length ? h('table.table', h('tbody', badSvcs.map((u) => h('tr', h('td', u.title || u.name), h('td.actions', activeChip(u)))))) : null)));
    }
    if (!failed(net)) {
      const devs = (net.devices || []).filter((d) => (d.ipv4 || []).length);
      bottom.append(linkPanel(t('dash.network'), '#/network', null,
        h('div.stack',
          h('div.row', chip(t(`net.conn.${net.connectivity || 'unknown'}`), net.connectivity === 'full' ? 'ok' : net.connectivity === 'none' ? 'bad' : 'warn')),
          kv(devs.map((d) => [h('span.mono', d.interface), h('span.mono', (d.ipv4 || []).join(', '))])))));
    }
    parts.push(bottom);
    body.replaceChildren(...parts);
  };
  await draw();
  every(5000, () => draw().catch(fail));
}

// --- updates -----------------------------------------------------------------------------

async function updates(main) {
  const body = h('div.stack');
  main.append(head(t('upd.title'), t('upd.subtitle'), h('a.btn', { href: RELEASES_URL, target: '_blank', rel: 'noopener noreferrer' }, t('upd.notes'))), body);
  let busyUntil = 0;
  let last = '';

  const act = async (fn, okText) => {
    busyUntil = Date.now() + 2500;
    try {
      await fn();
      if (okText) toast(okText, 'ok');
    } catch (e) {
      if (e instanceof ApiError && (e.code === 'busy' || e.status === 409)) toast(errText(e) || t('upd.busy'), 'bad');
      else fail(e);
    }
    await draw(true);
  };

  const inhibitorsNote = async () => {
    try {
      const p = await get('/api/v1/power');
      const list = (p.inhibitors || []).filter((i) => i.mode === 'block' || /alpha|kinolune|media/i.test(`${i.who} ${i.why}`));
      if (!list.length) return null;
      return h('div.alert.warn', t('power.inhibitors'), h('ul', list.map((i) => h('li', `${i.who}: ${i.why}`))));
    } catch { return null; }
  };

  const applyNow = async () => {
    const ok = await confirmDialog({ title: t('upd.apply_now'), text: t('upd.apply_now_text'), ok: t('upd.apply_now_ok'), extra: await inhibitorsNote(), testid: 'confirm-apply' });
    if (!ok) return;
    try {
      await post('/api/v1/system/update/apply', { when: 'now' });
    } catch (e) { fail(e); return draw(true); }
    await waitReboot(main, t('upd.applying'));
  };

  const rollback = async (s) => {
    const to = s.rollback && (s.rollback.version || s.rollback.digest);
    const ok = await confirmDialog({ title: t('upd.rollback'), text: t('upd.rollback_text', { v: to || '—' }), ok: t('upd.rollback_ok'), danger: true, extra: await inhibitorsNote(), testid: 'confirm-rollback' });
    if (!ok) return;
    try {
      await post('/api/v1/system/update/rollback', { reboot: true });
    } catch (e) { fail(e); return draw(true); }
    await waitReboot(main, t('upd.rolling_back'));
  };

  const settingsForm = (st) => {
    const channel = h('select', { 'data-testid': 'upd-channel' }, ['stable', 'beta'].map((c) => h('option', { value: c, selected: st.channel === c }, t(`upd.channel.${c}`))));
    const auto = h('select', { 'data-testid': 'upd-auto' }, ['off', 'download', 'install'].map((c) => h('option', { value: c, selected: st.auto === c }, t(`upd.auto.${c}`))));
    const win = h('input', { value: st.window || '', placeholder: '03:00-05:00', pattern: '^\\d{2}:\\d{2}-\\d{2}:\\d{2}$', 'data-testid': 'upd-window' });
    const save = h('button.primary', {
      type: 'button',
      'data-testid': 'upd-save',
      onclick: async () => {
        const body = {};
        if (channel.value !== st.channel) body.channel = channel.value;
        if (auto.value !== st.auto) body.auto = auto.value;
        if (win.value !== (st.window || '')) body.window = win.value;
        if (!Object.keys(body).length) return;
        if (body.channel && !(await confirmDialog({ title: t('upd.channel'), text: t('upd.channel_text'), ok: t('common.save') }))) return;
        await act(() => put('/api/v1/system/update/settings', body), t('common.saved'));
      },
    }, t('common.save'));
    return panel(t('upd.settings'),
      h('div.form-row', h('label.field', t('upd.channel'), channel), h('label.field', t('upd.auto'), auto), h('label.field', t('upd.window'), win)),
      h('p.caption', t('upd.settings_hint')),
      h('div.row', save));
  };

  async function draw(force) {
    let s;
    try {
      s = await get('/api/v1/system/update/status');
    } catch (e) {
      if (e instanceof ApiError && e.status === 401) throw e;
      body.replaceChildren(h('div.alert.bad', errText(e)));
      return;
    }
    const key = JSON.stringify(s);
    if (!force && key === last) return;
    last = key;
    const u = s.update || {};
    const op = u.operation;
    const busy = Boolean(op) || Date.now() < busyUntil;
    const canInstall = ['available', 'downloaded', 'staged'].includes(u.state);
    const btn = (label, testid, onclick, kind = '', ic = null) => h(`button${kind}`, { type: 'button', disabled: busy, 'data-testid': testid, onclick }, ic ? icon(ic) : null, label);

    const notes = u.rollout?.notes || {};
    const noteText = notes[currentLang()] || notes.en || Object.values(notes)[0] || '';
    const status = panel(t('upd.status'),
      h('div.toolbar', { role: 'toolbar', 'aria-label': t('upd.status') },
        btn(t('upd.check'), 'upd-check', () => act(() => post('/api/v1/system/update/check'), t('upd.checking')), '', 'refresh'),
        u.state === 'available' ? btn(t('upd.download'), 'upd-download', () => act(() => post('/api/v1/system/update/download'), t('upd.downloading')), '', 'download') : null,
        canInstall ? btn(t('upd.apply_now'), 'upd-apply', applyNow, '.primary', 'install') : null,
        canInstall && !u.pending_apply ? btn(t('upd.apply_window'), 'upd-apply-window', () => act(() => post('/api/v1/system/update/apply', { when: 'maintenance' }), t('upd.scheduled')), '', 'clock') : null,
        u.pending_apply ? btn(t('upd.cancel_window'), 'upd-cancel-window', () => act(() => del('/api/v1/system/update/apply'), t('common.done')), '', 'stop') : null,
        s.rollback ? btn(t('upd.rollback'), 'upd-rollback', () => rollback(s), '.danger', 'undo') : null),
      h('div.row', { 'data-testid': 'upd-state', 'data-state': u.state || 'unknown' }, updateStateChip(u),
        op ? h('span.muted.busy', { 'data-testid': 'upd-op' }, t(`upd.op.${op.kind}`)) : null,
        u.pending_apply ? chip(t('upd.pending'), 'warn') : null),
      kv([
        [t('upd.current'), h('span.version', { 'data-testid': 'upd-current' }, s.booted?.version || u.current_version || s.os_version || '—')],
        u.available ? [t('upd.available'), h('span.version', { 'data-testid': 'upd-available' }, u.available.version || (u.available.digest || '').slice(0, 19))] : null,
        s.staged ? [t('upd.staged'), s.staged.version || (s.staged.digest || '').slice(0, 19)] : null,
        s.rollback ? [t('upd.previous'), h('span', { 'data-testid': 'upd-previous' }, s.rollback.version || (s.rollback.digest || '').slice(0, 19))] : null,
        [t('upd.channel'), t(`upd.channel.${s.settings?.channel || 'stable'}`)],
        [t('upd.last_check'), dateTime(u.last_check)],
        s.next_window ? [t('upd.next_window'), dateTime(s.next_window)] : null,
        s.last_apply ? [t('upd.last_apply'), `${s.last_apply.version || s.last_apply.digest || ''} · ${dateTime(s.last_apply.at)}${s.last_apply.result ? ` · ${t(`upd.result.${s.last_apply.result}`)}` : ''}`] : null,
      ]),
      u.last_error ? h('div.alert.bad', { 'data-testid': 'upd-error' }, `${t(`upd.op.${u.last_error.op}`)}: ${u.last_error.message}`) : null,
      s.bootc_error ? h('div.alert.warn', s.bootc_error) : null,
      u.state === 'rollback-queued' ? h('div.alert.warn', t('upd.rollback_queued')) : null
    );
    const whatsNew = noteText && u.available ? panel(t('upd.whats_new', { v: u.available.version || '' }),
      h('p', { 'data-testid': 'upd-notes' }, noteText),
      u.rollout?.size ? h('p.caption.after', t('upd.size', { size: bytes(u.rollout.size) })) : null) : null;
    body.replaceChildren(h('div.grid.two', status, h('div.stack', whatsNew, panel(t('upd.about'), h('p.muted', t('upd.about_text'))))), settingsForm(s.settings || {}));
  }

  await draw(true);
  every(3000, () => draw().catch(fail));
}

// --- network -----------------------------------------------------------------------------

async function network(main) {
  const body = h('div.stack');
  main.append(head(t('net.title'), t('net.subtitle')), body);
  const draw = async () => {
    const [st, conns, fw] = await Promise.all([tryGet('/api/v1/network'), tryGet('/api/v1/network/connections'), tryGet('/api/v1/firewall')]);
    const parts = [];
    if (failed(st)) parts.push(errBox(st));
    else {
      parts.push(panel(t('net.devices'),
        h('div.row', chip(t(`net.conn.${st.connectivity || 'unknown'}`), st.connectivity === 'full' ? 'ok' : 'warn'),
          st.wireless_hardware_enabled ? switchEl({ label: t('net.wifi'), checked: st.wireless_enabled, testid: 'wifi', onChange: (on) => put('/api/v1/network/wireless', { enabled: on }).then(() => toast(t('common.saved'), 'ok')).catch((e) => { fail(e); throw e; }) }) : null),
        h('div.scroll', h('table.table',
          h('thead', h('tr', [t('net.iface'), t('net.type'), t('net.state'), 'IPv4', t('net.gateway'), 'DNS'].map((x) => h('th', x)))),
          h('tbody', (st.devices || []).filter((d) => d.type !== 'loopback').map((d) => h('tr',
            h('td', h('div', d.interface), h('div.caption.mono', d.hw_address || '')),
            h('td', d.type), h('td', d.state === 'activated' ? chip(t('net.up'), 'ok') : chip(((k) => (t(k) === k ? d.state : t(k)))(`net.dev_state.${d.state || 'unknown'}`))),
            h('td.mono', (d.ipv4 || []).join(', ') || '—'), h('td.mono', d.gateway4 || '—'), h('td.mono', (d.dns4 || []).join(', ') || '—'))))))));
    }
    if (!failed(conns)) {
      parts.push(panel(t('net.connections'), h('div.scroll', h('table.table',
        h('thead', h('tr', [t('net.name'), t('net.type'), 'IPv4', t('net.state'), ''].map((x) => h('th', x)))),
        h('tbody', (conns.connections || []).filter((c) => c.type !== 'loopback').map((c) => h('tr',
          h('td', c.id), h('td', c.type), h('td', c.ipv4_method === 'auto' ? 'DHCP' : c.ipv4_method || '—'),
          h('td', c.active ? chip(t('net.active'), 'ok') : chip(t('net.inactive'))),
          h('td.actions', c.active
            ? h('button.small', { type: 'button', onclick: async () => {
              if (!(await confirmDialog({ title: t('net.down'), text: t('net.down_text', { name: c.id }), ok: t('net.down'), danger: true }))) return;
              try { await post(`/api/v1/network/connections/${encodeURIComponent(c.uuid)}/down`); toast(t('common.done'), 'ok'); } catch (e) { fail(e); }
              draw().catch(fail);
            } }, t('net.down'))
            : h('button.small', { type: 'button', onclick: async () => {
              try { await post(`/api/v1/network/connections/${encodeURIComponent(c.uuid)}/up`); toast(t('common.done'), 'ok'); } catch (e) { fail(e); }
              draw().catch(fail);
            } }, t('net.up_btn'))))))))));
    }
    if (!failed(fw)) {
      const openings = (fw.openings || []).filter((o) => o.name !== 'cockpit' && o.name !== 'ssh');
      parts.push(panel(t('fw.title'),
        h('p.muted', t('fw.subtitle', { zone: fw.default_zone || '—' })),
        !fw.running ? h('div.alert.warn', t('fw.not_running')) : null,
        h('div.stack', openings.map((o) => h('div.row.between',
          h('div', h('div', t(`fw.${o.name}`)), h('div.caption.mono', [...(o.services || []), ...(o.ports || [])].join(', '))),
          switchEl({ checked: o.open, testid: `fw-${o.name}`, label: '', onChange: (on) => put(`/api/v1/firewall/openings/${o.name}`, { open: on }).then(() => toast(t('common.saved'), 'ok')).catch((e) => { fail(e); throw e; }) }))))));
    }
    body.replaceChildren(...parts);
  };
  await draw();
}

// --- users (DIST-018) --------------------------------------------------------------------

async function users(main) {
  const body = h('div.stack');
  const add = h('button.primary', { type: 'button', 'data-testid': 'user-add', onclick: () => addUser() }, t('users.add'));
  main.append(head(t('users.title'), t('users.subtitle'), add), body);

  const withAdmin = async (intro, fn, okText) => {
    const pw = await askAdminPassword(intro);
    if (!pw) return;
    try {
      await fn(pw);
      toast(okText || t('common.done'), 'ok');
    } catch (e) { fail(e); }
    await draw();
  };

  const addUser = async () => {
    const name = h('input', { autocomplete: 'off', autocapitalize: 'none', spellcheck: 'false', pattern: '^[a-z_][a-z0-9_-]{0,31}$', 'data-testid': 'new-user' });
    const full = h('input', { autocomplete: 'off', maxlength: 64 });
    const pass = h('input', { type: 'password', autocomplete: 'new-password', minlength: 8, 'data-testid': 'new-pass' });
    const admin = h('input', { type: 'checkbox' });
    const err = h('div.alert.bad', { hidden: true });
    const r = await dialog({
      title: t('users.add'),
      body: h('div.stack', h('label.field', t('users.login'), name), h('p.caption', t('users.login_hint')), h('label.field', t('users.full_name'), full),
        h('label.field', t('users.password'), pass), h('p.caption', t('users.password_hint')), h('label.row', admin, t('users.make_admin')), err),
      buttons: [{ label: t('common.cancel'), kind: 'ghost', value: null }, {
        label: t('common.continue'), kind: 'primary', testid: 'confirm', onClick: () => {
          const bad = !/^[a-z_][a-z0-9_-]{0,31}$/.test(name.value) ? t('users.bad_login') : pass.value.length < 8 ? t('users.short_password') : '';
          err.textContent = bad; err.hidden = !bad;
          return !bad;
        },
      }],
    });
    if (!r) return;
    await withAdmin(null, (pw) => post('/api/v1/users', { username: name.value, full_name: full.value || undefined, password: pass.value, admin: admin.checked, admin_password: pw }), t('users.created', { name: name.value }));
  };

  const setPassword = async (u) => {
    const pass = h('input', { type: 'password', autocomplete: 'new-password', minlength: 8 });
    const err = h('div.alert.bad', { hidden: true });
    const r = await dialog({
      title: t('users.set_password', { name: u.name }),
      body: h('div.stack', h('label.field', t('users.new_password'), pass), h('p.caption', t('users.password_hint')), err),
      buttons: [{ label: t('common.cancel'), kind: 'ghost', value: null }, {
        label: t('common.continue'), kind: 'primary', onClick: () => { const bad = pass.value.length < 8; err.textContent = t('users.short_password'); err.hidden = !bad; return !bad; },
      }],
    });
    if (!r) return;
    await withAdmin(null, (pw) => put(`/api/v1/users/${encodeURIComponent(u.name)}/password`, { password: pass.value, admin_password: pw }), t('common.saved'));
  };

  async function draw() {
    const res = await tryGet('/api/v1/users');
    if (failed(res)) { body.replaceChildren(errBox(res)); return; }
    const list = res.users || [];
    body.replaceChildren(panel(null, h('div.scroll', h('table.table', { 'data-testid': 'users' },
      h('thead', h('tr', [t('users.login'), t('users.full_name'), t('users.rights'), t('users.samba'), ''].map((x) => h('th', x)))),
      h('tbody', list.map((u) => h('tr', { 'data-user': u.name },
        h('td.mono', u.name), h('td', u.full_name || '—'),
        h('td', u.admin ? chip(t('users.admin'), 'ok') : u.nas ? chip(t('users.member')) : chip(t('users.no_nas'))),
        h('td', u.samba ? chip(t('users.samba_on'), 'ok') : chip(t('users.samba_off'))),
        h('td.actions',
          h('button.small.ghost', { type: 'button', onclick: () => setPassword(u) }, t('users.password')),
          h('button.small.ghost', { type: 'button', onclick: () => withAdmin(t(u.admin ? 'users.revoke_text' : 'users.grant_text', { name: u.name }), (pw) => put(`/api/v1/users/${encodeURIComponent(u.name)}/admin`, { admin: !u.admin, admin_password: pw })) }, t(u.admin ? 'users.revoke' : 'users.grant')),
          h('button.small.danger', { type: 'button', onclick: async () => {
            if (!(await confirmDialog({ title: t('users.delete'), text: t('users.delete_text', { name: u.name }), ok: t('users.delete'), danger: true }))) return;
            await withAdmin(null, (pw) => del(`/api/v1/users/${encodeURIComponent(u.name)}`, { admin_password: pw }));
          } }, t('users.delete'))))))))),
    h('p.caption', t('users.footer')));
  }
  await draw();
}

// --- sharing and SSH (DIST-018) ----------------------------------------------------------

async function sharing(main, { state }) {
  const body = h('div.stack');
  main.append(head(t('share.title'), t('share.subtitle')), body);
  const draw = async () => {
    const parts = [];
    const sh = await tryGet('/api/v1/sharing');
    if (failed(sh)) parts.push(errBox(sh));
    else {
      const set = (k) => (on) => put('/api/v1/sharing', { [k]: on }).then(() => toast(t('common.saved'), 'ok')).catch((e) => { fail(e); throw e; });
      parts.push(panel(t('share.folders'),
        h('div.stack',
          h('div.row.between', h('div', h('div', t('share.guest')), h('div.caption', t('share.guest_hint'))), switchEl({ checked: sh.media_guest_read, onChange: set('media_guest_read'), testid: 'share-guest' })),
          h('div.row.between', h('div', h('div', t('share.tm')), h('div.caption', t('share.tm_hint'))), switchEl({ checked: sh.time_machine, onChange: set('time_machine'), testid: 'share-tm' }))),
        h('hr'),
        kv((sh.shares || []).map((s) => [s.name, h('span', h('span.mono', `\\\\${state.system?.hostname || 'kinolune'}\\${s.name}`), s.comment ? h('span.caption', ` — ${s.comment}`) : null)])),
        h('p.caption', t('share.how'))));
    }
    if (state.features.ssh) {
      const ssh = await tryGet('/api/v1/ssh');
      if (failed(ssh)) parts.push(errBox(ssh));
      else {
        parts.push(panel('SSH',
          h('div.row.between', h('div', h('div', t('ssh.enabled')), h('div.caption', t('ssh.hint', { n: ssh.authorized_keys ?? 0 }))),
            switchEl({ checked: ssh.enabled, testid: 'ssh', onChange: async (on) => {
              if (on && !(await confirmDialog({ title: 'SSH', text: t('ssh.confirm'), ok: t('ssh.turn_on') }))) throw new Error('cancelled');
              await put('/api/v1/ssh', { enabled: on }).then(() => toast(t('common.saved'), 'ok')).catch((e) => { fail(e); throw e; });
            } })),
          h('div.row', ssh.active ? chip(t('svc.active'), 'ok') : chip(t('svc.inactive')), ssh.port_open ? chip(t('ssh.port_open'), 'warn') : chip(t('ssh.port_closed')))));
      }
    }
    body.replaceChildren(...parts);
  };
  await draw();
}

// --- disks -------------------------------------------------------------------------------

async function disks(main) {
  const body = h('div.stack');
  main.append(head(t('disk.title'), t('disk.subtitle')), body);
  const blockRow = (b) => h('tr',
    h('td.mono', b.device), h('td', bytes(b.size)), h('td', [b.fs_type, b.label].filter(Boolean).join(' · ') || b.usage || '—'),
    h('td.mono', (b.mount_points || []).join(', ') || '—'),
    h('td.actions',
      b.mountable && !(b.mount_points || []).length ? h('button.small', { type: 'button', 'data-testid': `mount-${b.device}`, onclick: async () => {
        try { const r = await post(`/api/v1/disks/${encodeURIComponent(b.device)}/mount`); toast(t('disk.mounted', { p: r?.mount_point || '' }), 'ok'); } catch (e) { fail(e); }
        draw().catch(fail);
      } }, t('disk.mount')) : null,
      b.unmountable && (b.mount_points || []).length ? h('button.small', { type: 'button', onclick: async () => {
        if (!(await confirmDialog({ title: t('disk.unmount'), text: t('disk.unmount_text', { d: b.device }), ok: t('disk.unmount') }))) return;
        try { await post(`/api/v1/disks/${encodeURIComponent(b.device)}/unmount`); toast(t('common.done'), 'ok'); } catch (e) { fail(e); }
        draw().catch(fail);
      } }, t('disk.unmount')) : null));
  const blocks = (list) => (list && list.length ? h('div.scroll', h('table.table',
    h('thead', h('tr', [t('disk.device'), t('disk.size'), t('disk.fs'), t('disk.mount_point'), ''].map((x) => h('th', x)))),
    h('tbody', list.map(blockRow)))) : null);
  // Pools by goal (DIST-015): the panel on top, the wizard in a dialog.
  const goalText = (g) => t(`pool.goal_${g}`);
  const createPool = async (st) => {
    const name = h('input', { autocomplete: 'off', autocapitalize: 'none', spellcheck: 'false', value: (st.pools || []).length ? '' : 'media', 'data-testid': 'pool-name' });
    let goal = 'balanced';
    const picked = new Set();
    const planBox = h('div.stack', { 'data-testid': 'pool-plan' });
    const err = h('div.alert.bad', { hidden: true });
    const refresh = async () => {
      if (!picked.size) { planBox.replaceChildren(h('p.muted', t('pool.pick_disks'))); return; }
      try {
        const r = await post('/api/v1/storage/plan', { goal, disks: [...picked] });
        const p = r.plan;
        planBox.replaceChildren(kv([
          [t('pool.capacity'), bytes(p.capacity)],
          [t('pool.tolerates'), t('pool.tolerates_n', { n: p.tolerates })],
          p.unused ? [t('pool.unused'), bytes(p.unused)] : null,
          [t('pool.layout'), r.layout],
        ]));
      } catch (e) { planBox.replaceChildren(h('div.alert.warn', errText(e))); }
    };
    const goals = h('div.stack', (st.goals || []).map((g) => h('label.row',
      h('input', { type: 'radio', name: 'pool-goal', value: g, checked: g === goal, onchange: () => { goal = g; refresh(); } }),
      h('div', h('strong', goalText(g)), h('div.caption', t(`pool.goal_${g}_text`))))));
    const disksList = h('div.stack', (st.disks || []).map((d) => h('label.row',
      h('input', { type: 'checkbox', 'data-testid': `pool-disk-${d.id}`, onchange: (e) => { if (e.target.checked) picked.add(d.id); else picked.delete(d.id); refresh(); } }),
      h('div', h('strong', d.model || d.id), h('div.caption', [bytes(d.size), d.device, d.has_data ? t('pool.has_data') : null].filter(Boolean).join(' · '))),
      healthChip(d.health || {}))));
    await refresh();
    const ok = await dialog({
      title: t('pool.create'),
      testid: 'pool-wizard',
      body: h('div.stack', h('label.field', t('pool.name'), name), h('p.caption', t('pool.name_hint')),
        h('h4', t('pool.goal')), goals, h('h4', t('pool.disks')), disksList, planBox,
        h('div.alert.warn', t('pool.erase_warning')), err),
      buttons: [{ label: t('common.cancel'), kind: 'ghost', value: null }, {
        label: t('pool.create'), kind: 'danger', testid: 'confirm', onClick: () => {
          const bad = !/^[a-z][a-z0-9]{0,15}$/.test(name.value) ? t('pool.bad_name') : !picked.size ? t('pool.pick_disks') : '';
          err.textContent = bad; err.hidden = !bad;
          return !bad;
        },
      }],
    });
    if (!ok) return;
    const pw = await askAdminPassword(t('pool.erase_confirm', { n: picked.size }));
    if (!pw) return;
    toast(t('pool.creating'), 'info', 15000);
    try {
      await post('/api/v1/storage/pools', { name: name.value, goal, disks: [...picked], admin_password: pw });
      toast(t('pool.created', { name: name.value }), 'ok');
    } catch (e) { fail(e); }
    draw().catch(fail);
  };
  // Replacing a failed or missing disk (DIST-017).
  const replaceDisk = async (st, p) => {
    let picked = null;
    const list = h('div.stack', (st.disks || []).map((d) => h('label.row',
      h('input', { type: 'radio', name: 'replace-disk', 'data-testid': `replace-disk-${d.id}`, onchange: () => { picked = d.id; } }),
      h('div', h('strong', d.model || d.id), h('div.caption', [bytes(d.size), d.device, d.has_data ? t('pool.has_data') : null].filter(Boolean).join(' · '))),
      healthChip(d.health || {}))));
    const err = h('div.alert.bad', { hidden: true });
    const ok = await dialog({
      title: t('pool.replace_title', { name: p.name }),
      testid: 'replace-wizard',
      body: h('div.stack', h('p', t('pool.replace_text')), list, h('div.alert.warn', t('pool.replace_erase')), err),
      buttons: [{ label: t('common.cancel'), kind: 'ghost', value: null }, {
        label: t('pool.replace'), kind: 'danger', testid: 'confirm', onClick: () => { err.textContent = t('pool.pick_one'); err.hidden = !!picked; return !!picked; },
      }],
    });
    if (!ok) return;
    const pw = await askAdminPassword(t('pool.replace_confirm'));
    if (!pw) return;
    try {
      await post(`/api/v1/storage/pools/${encodeURIComponent(p.name)}/replace`, { disk: picked, admin_password: pw });
      toast(t('pool.replace_started'), 'ok');
    } catch (e) { fail(e); }
    draw().catch(fail);
  };
  const healthBox = (st, p) => {
    const hl = p.health;
    if (!hl) return null;
    const kind = { ok: 'ok', degraded: 'bad', rebuilding: 'warn', unknown: '' }[hl.state] || '';
    const bad = (hl.members || []).filter((m) => m.state !== 'ok');
    return h('div.stack', { 'data-testid': `pool-health-${p.name}` },
      h('div.row', chip(t(`pool.health_${hl.state}`), kind)),
      bad.length ? h('ul', bad.map((m) => h('li', t(`pool.member_${m.state}`, { disk: m.device || t('pool.unknown_disk') })))) : null,
      hl.rebuild >= 0 ? h('div', meter(hl.rebuild, 2, 2), h('div.caption', t('pool.rebuild', { p: num(hl.rebuild * 100) }))) : null,
      hl.state === 'degraded' && (st.disks || []).length ? h('div.row', h('button.danger', { type: 'button', 'data-testid': `pool-replace-${p.name}`, onclick: () => replaceDisk(st, p).catch(fail) }, t('pool.replace'))) : null,
      hl.state === 'degraded' && !(st.disks || []).length ? h('p.caption', t('pool.replace_need_disk')) : null);
  };
  const poolsPanel = (st) => {
    if (failed(st)) return null;
    const pools = st.pools || [];
    const add = (st.disks || []).length ? h('button.primary', { type: 'button', 'data-testid': 'pool-add', onclick: () => createPool(st).catch(fail) }, t('pool.create')) : null;
    return panel(t('pool.title'),
      pools.length ? h('div.stack', pools.map((p) => h('div.stack',
        h('div.row.between', h('div', h('strong', p.name), h('div.caption', p.layout)),
          p.mounted ? chip(t('pool.mounted'), 'ok') : chip(t('pool.not_mounted'), 'bad')),
        p.size ? h('div', meter(1 - p.free / p.size), h('div.caption', t('pool.usage', { free: bytes(p.free), size: bytes(p.size) }))) : null,
        healthBox(st, p))))
        : h('p.muted', (st.disks || []).length ? t('pool.none') : t('pool.no_disks')),
      add ? h('div.row', add) : null);
  };

  const openDrives = new Set();
  async function draw() {
    const [d, st] = await Promise.all([tryGet('/api/v1/disks'), tryGet('/api/v1/storage')]);
    if (failed(d)) { body.replaceChildren(errBox(d)); return; }
    const lampOf = (hl) => ({ ok: 'ok', warning: 'warn', failing: 'bad' }[hl.status] || '');
    const rows = (d.drives || []).flatMap((x) => {
      const hl = x.health || {};
      const id = x.id || x.serial || x.model;
      const isOpen = openDrives.has(id);
      const toggle = () => { if (isOpen) openDrives.delete(id); else openDrives.add(id); draw().catch(fail); };
      const main = h(`tr.drive${isOpen ? '.open' : ''}`, { tabindex: 0, 'aria-expanded': String(isOpen), 'data-testid': `drive-${id}`, onclick: toggle, onkeydown: (e) => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); toggle(); } } },
        h('td', h('span.drive-name', h(`span.lamp${lampOf(hl) ? '.' + lampOf(hl) : ''}`, { 'aria-hidden': 'true' }), h('span.chev', icon('chevron')),
          h('b', [x.vendor, x.model].filter(Boolean).join(' ') || x.id), x.system ? h('span.tag', t('disk.system')) : null, x.removable ? h('span.tag', t('disk.removable')) : null)),
        h('td.num', bytes(x.size)),
        h('td', [x.bus, x.rotation_rpm ? `${x.rotation_rpm} rpm` : 'SSD'].filter(Boolean).join(' · ')),
        h('td.num', hl.temperature_c ? `${num(hl.temperature_c)} °C` : '—'),
        h('td.num', hl.power_on_hours ? num(hl.power_on_hours) : '—'),
        h('td.num', hl.smart_supported ? num(hl.bad_sectors || 0) : '—'),
        h('td', healthChip(hl)));
      if (!isOpen) return [main];
      return [main, h('tr.drive-detail', h('td', { colspan: 7 },
        h('div.stack',
          kv([
            [t('disk.serial'), h('span.mono', x.serial || '—')],
            hl.smart_supported ? null : [t('disk.smart'), t('disk.smart_off')],
          ]),
          (hl.problems || []).length ? h('div.alert.warn', h('ul', hl.problems.map((p) => h('li', p)))) : null,
          blocks(x.blocks))))];
    });
    const drives = rows.length ? [panel(t('disk.drives'),
      h('div.scroll', h('table.table.drives', h('thead', h('tr', [t('disk.model'), t('disk.size'), t('disk.type'), t('disk.temp'), t('disk.hours'), t('disk.bad_sectors'), t('disk.state')].map((x, i) => h(i && i > 0 && i < 6 && i !== 2 ? 'th.num' : 'th', x)))),
        h('tbody', rows))))] : [];
    body.replaceChildren(...[poolsPanel(st), ...(drives.length ? drives : [panel(null, h('p.muted', t('disk.none')))]), (d.other || []).length ? panel(t('disk.other'), blocks(d.other)) : null].filter(Boolean));
  }
  await draw();
  // A rebuild moves on by itself: follow it.
  every(10000, () => draw().catch(fail));
}

// --- system: services, journal, power ----------------------------------------------------

async function system(main) {
  const body = h('div.stack');
  const powerBtn = (action) => h(`button${action === 'poweroff' ? '.danger' : ''}`, { type: 'button', 'data-testid': `power-${action}`, onclick: () => power(action) }, t(`power.${action}`));
  main.append(head(t('sys.title'), t('sys.subtitle'), powerBtn('reboot'), powerBtn('poweroff')), body);

  const power = (action) => powerAction(main, action);

  const journal = async (u) => {
    const box = h('div.journal', { tabindex: 0 }, t('common.loading'));
    dialog({ title: t('sys.journal', { name: u.title || u.name }), body: box, buttons: [{ label: t('common.close'), kind: 'primary', value: true }] });
    try {
      const j = await get(`/api/v1/services/${encodeURIComponent(u.name)}/journal?lines=200`);
      box.replaceChildren(...(j.entries || []).map((e) => h(`div.p${e.priority ?? 6}`, `${dateTime(e.time)}  ${e.message}`)));
      if (!(j.entries || []).length) box.textContent = t('sys.journal_empty');
      box.scrollTop = box.scrollHeight;
    } catch (e) { box.textContent = errText(e); }
  };

  async function draw() {
    const s = await tryGet('/api/v1/services');
    if (failed(s)) { body.replaceChildren(errBox(s)); return; }
    body.replaceChildren(panel(t('sys.services'), h('div.scroll', h('table.table', { 'data-testid': 'services' },
      h('thead', h('tr', [t('sys.service'), t('sys.state'), t('sys.since'), ''].map((x) => h('th', x)))),
      h('tbody', (s.services || []).map((u) => h('tr',
        h('td', h('div', u.title || u.name), h('div.caption.mono', u.name)),
        h('td', activeChip(u), u.restarts ? h('span.caption', ` ${t('sys.restarts', { n: u.restarts })}`) : null),
        h('td', dateTime(u.since)),
        h('td.actions',
          h('button.small.ghost', { type: 'button', onclick: () => journal(u) }, t('sys.log')),
          u.restartable ? h('button.small', { type: 'button', onclick: async () => {
            if (u.name === 'alpha-admin.service' && !(await confirmDialog({ title: t('sys.restart'), text: t('sys.restart_admin'), ok: t('sys.restart') }))) return;
            try { await post(`/api/v1/services/${encodeURIComponent(u.name)}/restart`); toast(t('sys.restarted', { name: u.title || u.name }), 'ok'); } catch (e) { fail(e); }
            setTimeout(() => draw().catch(fail), 1500);
          } }, t('sys.restart')) : null))))))));
  }
  await draw();
  every(10000, () => draw().catch(fail));
}

// --- advanced mode (Cockpit) -------------------------------------------------------------

async function advanced(main) {
  const body = h('div.stack');
  main.append(head(t('adv.title'), t('adv.subtitle')), body);
  const draw = async () => {
    const [fw, unit] = await Promise.all([tryGet('/api/v1/firewall'), tryGet('/api/v1/services/cockpit.socket')]);
    const opening = !failed(fw) && (fw.openings || []).find((o) => o.name === 'cockpit');
    const running = !failed(unit) && unit.active_state === 'active';
    const url = `https://${location.hostname}:9090/`;
    const noBlur = document.documentElement.classList.contains('no-blur');
    body.replaceChildren(
      panel('Cockpit',
        h('p', t('adv.cockpit_text')),
        h('div.alert.warn', t('adv.lan_only')),
        failed(fw) ? errBox(fw) : opening ? h('div.row.between', h('div', t('adv.open_port')), switchEl({ checked: opening.open, testid: 'fw-cockpit', onChange: (on) => put('/api/v1/firewall/openings/cockpit', { open: on }).then(() => { toast(t('common.saved'), 'ok'); draw().catch(fail); }).catch((e) => { fail(e); throw e; }) })) : null,
        h('div.row', failed(unit) ? null : running ? chip(t('adv.running'), 'ok') : chip(t('adv.stopped'))),
        !running && !failed(unit) ? h('p.caption', t('adv.not_running')) : null,
        h('div.row', h('a.btn.primary', { href: url, target: '_blank', rel: 'noopener noreferrer', 'data-testid': 'cockpit-open', 'aria-disabled': opening && opening.open && running ? null : 'true' }, t('adv.open')))),
      panel(t('adv.ui'),
        h('div.row.between', h('div', h('div', t('adv.no_blur')), h('div.caption', t('adv.no_blur_hint'))),
          switchEl({ checked: noBlur, testid: 'no-blur', onChange: async (on) => { document.documentElement.classList.toggle('no-blur', on); localStorage.setItem('kinolune-admin-no-blur', on ? '1' : '0'); } }))),
      panel(t('adv.api'), h('p.muted', t('adv.api_text')), h('a', { href: '/api/v1/openapi.yaml', target: '_blank' }, '/api/v1/openapi.yaml')));
  };
  await draw();
}

export const PAGES = {
  dashboard: { title: 'nav.dashboard', icon: 'home', render: dashboard },
  updates: { title: 'nav.updates', icon: 'update', render: updates },
  network: { title: 'nav.network', icon: 'network', render: network },
  users: { title: 'nav.users', icon: 'users', feature: 'users', render: users },
  sharing: { title: 'nav.sharing', icon: 'share', feature: 'sharing', render: sharing },
  disks: { title: 'nav.disks', icon: 'disk', render: disks },
  system: { title: 'nav.system', icon: 'system', render: system },
  advanced: { title: 'nav.advanced', icon: 'advanced', render: advanced },
};
