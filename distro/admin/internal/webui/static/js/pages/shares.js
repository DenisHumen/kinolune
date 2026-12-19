// SPDX-License-Identifier: MPL-2.0
// Shared folders (DIST-040 spec §4.6), feature "sharing": the group (all
// shares with their addresses) and one share (Summary: path, addresses, its
// setting). Data: the `sharing` and `services` store sources; changes go
// through PUT /api/v1/sharing.

import { put } from '../api.js';
import {
  alert, caption, copyButton, empty, errText, errorBox, h, has, kv, linkButton,
  objectPage, panel, settingRow, skeleton, status, t, table, tn, toast,
} from '../ui.js';

/** The localized label of a share by its name (never the server comment). */
export const shareLabel = (name) => (has(`share.name.${name}`) ? t(`share.name.${name}`) : name);

// The shares the server can export (openapi Sharing.shares[].name). TimeMachine
// leaves the server list when it is turned off; we keep it in the table (and its
// page reachable) so it can be turned back on.
const KNOWN = ['Media', 'Users', 'TimeMachine'];

const SMB_UNIT = 'smb.service';

/** The SMB service unit from the services source, or null. */
function smbUnit(store) {
  const s = store.data('services');
  return ((s && s.services) || []).find((u) => u.name === SMB_UNIT) || null;
}

/** Group lamp, the same rule as the tree (app.js) so both always agree. */
function groupLevel(store) {
  const smb = smbUnit(store);
  const sh = store.get('sharing');
  if (smb) return smb.active_state === 'active' ? 'ok' : smb.active_state === 'failed' ? 'bad' : 'off';
  return sh.data ? 'ok' : 'unknown';
}

/** Host part of the addresses: the hostname, "<host>.local" for the Mac when it is a bare name. */
function hosts(ctx) {
  const host = (ctx.host && ctx.host()) || 'kinolune';
  return { win: host, mac: host.includes('.') ? host : `${host}.local` };
}

const winAddr = (ctx, name) => `\\\\${hosts(ctx).win}\\${name}`;
const macAddr = (ctx, name) => `smb://${hosts(ctx).mac}/${name}`;

/** Rows for the known shares, merged with what the server returned (+ unknown extra shares). */
function shareRows(data) {
  const list = (data && data.shares) || [];
  const rows = KNOWN.map((name) => {
    const s = list.find((x) => x.name === name);
    return s ? { ...s, on: true } : (name === 'TimeMachine' ? { name, on: false } : null);
  }).filter(Boolean);
  for (const s of list) if (!KNOWN.includes(s.name)) rows.push({ ...s, on: true });
  return rows;
}

/** Who can open a share, as a short phrase. */
function accessText(row, data) {
  if (!row.on) return t('share.access.off');
  if (row.name === 'Media') return data && data.media_guest_read ? t('share.access.guest') : t('share.access.users');
  if (row.name === 'Users') return t('share.access.own');
  return row.guest ? t('share.access.guest') : t('share.access.users');
}

/** A share's lamp follows the SMB service too: it never reads healthy while sharing is stopped. */
const accessLevel = (row, st) => {
  if (!row.on) return 'off';
  const smb = smbUnit(st);
  return !smb || smb.active_state === 'active' ? 'ok' : smb.active_state === 'failed' ? 'bad' : 'off';
};

/** An address with its copy button; plain text so it can be selected. */
const address = (text, what) => h('span.row', h('span', text), copyButton(text, what));

/** The "file sharing is stopped" alert with a link to the SMB service. */
function smbAlert(store) {
  const smb = smbUnit(store);
  if (!smb || smb.active_state !== 'failed') return null;
  return alert('bad', h('span', t('share.smb_failed')), ' ',
    h('a', { href: `#/services/${encodeURIComponent(SMB_UNIT)}`, 'data-testid': 'share-smb-link' }, t('share.smb_open')));
}

/** Data-state banner of the sharing source: error box, stale warning, or null. */
function sourceState(store, ctx) {
  const st = store.get('sharing');
  if (!st.data && st.error) return { box: errorBox(st.error, () => ctx.refresh(['sharing'])) };
  if (!st.data) return { loading: true };
  if (st.error) return { warn: alert('warn', errText(st.error)) };
  return {};
}

/** PUT one sharing setting, refresh the source, confirm. */
async function setSetting(ctx, key, on, label) {
  await put('/api/v1/sharing', { [key]: on }, { label });
  toast(t('common.saved'), 'ok');
  await ctx.refresh(['sharing']);
}

/** The settings rows a share owns (Media: guest read; TimeMachine: on/off). Built once. */
function settingFor(ctx, name, data) {
  if (name === 'Media') {
    return settingRow({
      title: t('share.guest'), description: t('share.guest_hint'), testid: 'share-guest',
      checked: Boolean(data && data.media_guest_read),
      onChange: (on) => setSetting(ctx, 'media_guest_read', on, on ? t('share.task.guest_on') : t('share.task.guest_off')),
    });
  }
  if (name === 'TimeMachine') {
    return settingRow({
      title: t('share.tm'), description: t('share.tm_hint'), testid: 'share-tm',
      checked: Boolean(data && data.time_machine),
      onChange: (on) => setSetting(ctx, 'time_machine', on, on ? t('share.task.tm_on') : t('share.task.tm_off')),
    });
  }
  return null;
}

/** Sync a switch built by settingRow with the server value, unless the user is on it or it is saving. */
function syncSwitch(row, value) {
  const input = row && row.querySelector('input');
  if (!input || input.disabled || input.getAttribute('aria-busy') === 'true' || document.activeElement === input) return;
  input.checked = Boolean(value);
}

/** Replace the header lamp when the level changes (the header is built once). */
function syncLamp(main, level) {
  const head = main.querySelector('.objhead');
  if (head && head.setLevel) head.setLevel(level, t(`level.${level}`));
}

// --- the group: #/shares ---------------------------------------------------------------------

export async function group(main, ctx) {
  const store = ctx.store;
  const level0 = groupLevel(store);
  const content = objectPage(main, {
    ctx, level: level0, levelLabel: t(`level.${level0}`), name: t('tree.shares'), fact: t('common.loading'),
    testid: 'shares',
  });
  const head = main.querySelector('.objhead');
  const factEl = head && head.querySelector('.fact');

  const top = h('div.stack.tight');
  const tbl = table({
    testid: 'shares-table', label: t('tree.shares'),
    columns: [
      { key: 'name', label: t('share.col.name'), render: (r) => shareLabel(r.name) },
      { key: 'win', label: t('share.col.windows'), meta: false, render: (r) => (r.on ? address(winAddr(ctx, r.name), t('share.what.windows', { name: shareLabel(r.name) })) : '—') },
      { key: 'mac', label: t('share.col.mac'), opt: true, meta: false, render: (r) => (r.on ? address(macAddr(ctx, r.name), t('share.what.mac', { name: shareLabel(r.name) })) : '—') },
      { key: 'access', label: t('share.col.access'), status: true, render: (r) => status(accessLevel(r, store), accessText(r, store.data('sharing'))) },
    ],
    rows: [],
    key: (r) => r.name,
    href: (r) => `#/shares/${encodeURIComponent(r.name)}`,
    empty: t('share.none'),
  });
  const tablePanel = panel({ title: t('share.folders'), testid: 'shares-panel' }, tbl);
  const how = caption(t('share.how'));
  let built = false;

  ctx.watch(['sharing', 'services'], (s) => {
    const level = groupLevel(s);
    syncLamp(main, level);
    const st = sourceState(s, ctx);
    const data = s.data('sharing');
    if (factEl) {
      factEl.textContent = data ? `${tn('share.count', (data.shares || []).length)} · \\\\${hosts(ctx).win}` : (st.box ? t('status.unknown') : t('common.loading'));
    }
    top.replaceChildren(...[smbAlert(s), st.warn].filter(Boolean));
    if (st.box || st.loading) {
      built = false;
      content.replaceChildren(top, st.box || skeleton({ rows: 3 }));
      return;
    }
    tbl.update(shareRows(data));
    if (!built) {
      content.replaceChildren(top, tablePanel, how);
      built = true;
    }
  });
}

// --- one share: #/shares/<name> --------------------------------------------------------------

export async function share(main, ctx) {
  const store = ctx.store;
  const name = ctx.params.name;
  const label = shareLabel(name);
  const known = KNOWN.includes(name);
  const levelOf = (s) => {
    const data = s.data('sharing');
    const g = groupLevel(s);
    if (!data) return g;
    const row = shareRows(data).find((r) => r.name === name);
    if (!row) return 'unknown';
    return row.on ? g : 'off';
  };
  const level0 = levelOf(store);
  const content = objectPage(main, {
    ctx, level: level0, levelLabel: t(`level.${level0}`), name: label, fact: winAddr(ctx, name),
    testid: 'share', tabs: [], active: 'summary',
  });

  const top = h('div.stack.tight');
  const infoBody = h('div');
  const infoPanel = panel({ title: t('share.folder'), testid: 'share-info' }, infoBody);
  let setting = null;
  let settingPanel = null;
  let built = false;
  let lastInfo = '';

  ctx.watch(['sharing', 'services'], (s) => {
    syncLamp(main, levelOf(s));
    const st = sourceState(s, ctx);
    top.replaceChildren(...[smbAlert(s), st.warn].filter(Boolean));
    if (st.box || st.loading) {
      built = false;
      content.replaceChildren(top, st.box || skeleton({ rows: 4 }));
      return;
    }
    const data = s.data('sharing');
    const row = shareRows(data).find((r) => r.name === name);
    if (!row && !known) {
      built = false;
      content.replaceChildren(top, panel({ title: t('share.folder') },
        empty(t('share.unknown', { name }), linkButton({ label: t('share.back'), href: '#/shares', icon: 'back', small: true }))));
      return;
    }
    const r = row || { name, on: false };

    // Rebuild the kv only when what it shows changed (keeps copy-button focus stable).
    const sig = JSON.stringify([r.on, r.path, data.media_guest_read, hosts(ctx)]);
    if (sig !== lastInfo) {
      lastInfo = sig;
      const what = (k) => t(k, { name: label });
      infoBody.replaceChildren(kv([
        [t('share.path'), r.path || '—', { mono: Boolean(r.path) }],
        [t('share.col.windows'), r.on ? address(winAddr(ctx, name), what('share.what.windows')) : t('share.access.off')],
        [t('share.col.mac'), r.on ? address(macAddr(ctx, name), what('share.what.mac')) : t('share.access.off')],
        [t('share.col.access'), accessText(r, data)],
      ], { testid: 'share-kv' }));
    }

    if (!built) {
      setting = settingFor(ctx, name, data);
      settingPanel = setting ? panel({ title: t('share.settings'), testid: 'share-settings' }, setting) : null;
      content.replaceChildren(...[top, infoPanel, settingPanel, caption(t('share.how'))].filter(Boolean));
      built = true;
    } else if (setting) {
      syncSwitch(setting, name === 'Media' ? data.media_guest_read : data.time_machine);
    }
  });
}
