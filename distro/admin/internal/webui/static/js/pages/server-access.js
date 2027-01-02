// SPDX-License-Identifier: MPL-2.0
// Who may manage the server: the password of this account, the command line (SSH), Cockpit, the certificate.
// What the home network may open is on the page of the network.

import { ApiError, put } from '../api.js';
import { store } from '../store.js';
import { confirmDialog, copyButton, errorBox, facts, h, icon, keepFocus, linkButton, num, panel, say, settingRow, t, tn } from '../ui.js';
import { keys as sshKeys, keysPanel, keysWord, addKey } from './access-keys.js';
import { endOthers, loginsPanel, sessionsPanel } from './access-sessions.js';
import { cockpitUrl, openingOf } from './server-power.js';

const sshWord = (d) => {
  if (!d.enabled) return say('off', t('node.ssh_off'));
  if (!d.active) return say('warn', t('node.ssh_stopped'));
  return d.port_open ? say('ok', t('node.ssh_on_open')) : say('warn', t('node.ssh_on_closed'));
};

function ssh(ctx) {
  const state = h('span', { 'data-testid': 'ssh-state' });
  const keys = h('span');
  const row = settingRow({
    title: t('ssh.title'), description: h('span.s-words', state, keys), testid: 'ssh',
    onChange: async (on) => {
      if (on && !(await confirmDialog({
        title: t('node.ssh_on_q'), text: t('ssh.confirm_text'), ok: t('node.ssh_turn_on'), testid: 'confirm-ssh',
        points: [['key', t('ssh.point_key')], ['home', t('ssh.point_home')], sshKeys().length ? null : ['info', t('ssh.point_none')]],
      }))) throw new ApiError(0, 'aborted', 'aborted'); // the switch goes back without a message
      await put('/api/v1/ssh', { enabled: on }, { label: on ? t('node.task_ssh_on') : t('node.task_ssh_off') });
      await store.refresh(['ssh', 'firewall']);
    },
  });
  row.prepend(icon('terminal'));
  const input = row.querySelector('input');
  const box = h('div', { 'data-testid': 'ssh-panel' });
  ctx.watch(['ssh'], (s) => {
    const st = s.get('ssh');
    if (!st.data) { if (st.error) box.replaceChildren(errorBox(st.error, () => store.refresh(['ssh']))); return; }
    if (row.parentNode !== box) box.replaceChildren(row);
    state.replaceChildren(sshWord(st.data));
    keys.textContent = keysWord(st.data);
    if (input.getAttribute('aria-busy') !== 'true') input.checked = Boolean(st.data.enabled);
  });
  return box;
}

/** Cockpit: the way to it when the home network may open it, else the way to the switch. */
function cockpit(ctx) {
  const unit = store.define('svc:cockpit.socket', { path: '/api/v1/services/cockpit.socket' });
  const box = h('div', { 'data-testid': 'cockpit' });
  ctx.watch(['firewall', unit], (s) => {
    const open = Boolean(openingOf('cockpit')?.open);
    const bad = s.data(unit)?.active_state === 'failed';
    const next = h('div.setting', icon('settings'),
      h('div.setting-text', h('div.setting-title', t('fw.cockpit')), h('div.setting-desc', bad ? [say('bad', t('node.cockpit_failed')), ' '] : null, open ? t('adv.cockpit_text') : t('adv.cockpit_closed'))),
      h('div.setting-ctl', open ? linkButton({ label: t('adv.open'), href: cockpitUrl(), external: true, small: true, testid: 'cockpit-open' })
        : linkButton({ label: t('node.cockpit_enable'), href: '#/network/doors', small: true, testid: 'cockpit-enable' })));
    if (!box.firstChild?.isEqualNode(next)) keepFocus(box, () => box.replaceChildren(next));
  });
  return box;
}

const short = (fp) => (fp.length > 24 ? `${fp.slice(0, 11)}…${fp.slice(-11)}` : fp);
function certificate(ctx) {
  const box = h('div');
  ctx.watch(['system'], (s) => {
    const fp = s.data('system')?.tls_fingerprint;
    if (!fp || box.firstChild) return;
    box.append(h('div.setting', icon('shield-check'), h('div.setting-text', h('div.setting-title', t('node.tls')), h('div.setting-desc', t('node.tls_text'), ' ', h('code', { title: fp }, short(fp)))), h('div.setting-ctl', copyButton(fp, t('node.tls'), 'tls-copy'))));
  });
  return box;
}

/** Found by the search and in the list of what can be done with the system. */
export const accessActions = (ctx) => [[
  ctx.features.ssh ? { id: 'ssh-key', label: t('key.add'), hint: t('key.add_hint'), icon: 'key', run: () => addKey(ctx) } : null,
  { id: 'sign-out', label: t('ses.others_act'), hint: t('ses.others_hint'), icon: 'sign-out', run: () => endOthers(ctx) },
]];

/** The tab: access(body, ctx). */
export function access(body, ctx) {
  const me = ctx.session?.user;
  const password = me && ctx.features.users ? ['key', t('acc.password'), t('acc.password_text', { name: me }), linkButton({ label: t('act.open'), href: `#/people/${encodeURIComponent(me)}`, small: true })] : null;
  const first = h('div');
  const draw = (rows) => { const next = facts(rows.filter(Boolean)); if (!first.firstChild?.isEqualNode(next)) keepFocus(first, () => first.replaceChildren(next)); };
  draw([password]);
  ctx.watch(['firewall'], () => {
    const list = (store.data('firewall')?.openings || []).filter((o) => o.name !== 'ssh');
    if (!list.length) return;
    draw([password, ['globe', t('net.doors'), tn('net.doors_n', list.filter((o) => o.open).length), linkButton({ label: t('act.open'), href: '#/network/doors', small: true })]]);
  });
  body.append(
    panel({ title: t('acc.sign_in') }, first),
    sessionsPanel(ctx), loginsPanel(ctx),
    panel({ title: t('acc.master') }, h('div.s-rows', ctx.features.ssh ? ssh(ctx) : null, ctx.features.desktop ? null : cockpit(ctx), certificate(ctx))),
    ...(ctx.features.ssh ? [keysPanel(ctx)] : []),
  );
}
