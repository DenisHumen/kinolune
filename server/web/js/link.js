// SPDX-License-Identifier: MPL-2.0
// Linking the apps: the QR code, «does the network see the server», the scan; and the page a
// phone opens from the QR code.

import * as api from './api.js';
import { t, tn } from './i18n.js';
import { el, every, show, svg } from './ui.js';

const DOWNLOADS = 'https://github.com/DenisHumen/kinolune/releases';

function status(kind, title, text) {
  return el('div', { class: `status ${kind}`, 'data-status': kind }, el('div', {}, el('p', {}, title), text ? el('p', { class: 'small muted' }, text) : null));
}

/** The panel with the QR code and the live network check. */
export function linkPanel(user) {
  const state = el('div', { 'data-test': 'network' });
  const code = el('div', { class: 'link' });
  const node = el('section', { class: 'panel' }, code, state);
  let drawn = null;
  every(2000, node, async () => {
    const n = await api.network();
    if (drawn !== (n.app_page ?? '')) {
      drawn = n.app_page ?? '';
      code.replaceChildren(...[
        n.qr ? svg('svg', { class: 'qr', viewBox: `0 0 ${n.qr.size} ${n.qr.size}`, 'shape-rendering': 'crispEdges', role: 'img', 'aria-label': t('link.qr') },
          svg('path', { fill: 'currentColor', d: n.qr.path })) : null,
        el('div', {},
          el('ol', { class: 'how' },
            el('li', {}, t('link.phone')),
            el('li', {}, n.announced ? t('link.tv') : t('link.address')),
            el('li', {}, user ? t('link.signin', { name: user }) : t('link.signin.any'))),
          n.app_address ? el('code', { class: 'mono', 'data-test': 'address' }, n.app_address) : null),
      ].filter(Boolean));
    }
    const seen = n.last_device;
    state.replaceChildren(
      !n.open_to_lan ? status('bad', t('net.closed'), t('net.closed.text'))
        : seen?.app ? status('ok', t('net.app'))
          : seen ? status('ok', t('net.seen'))
            : status('wait', t('net.wait'), t('net.wait.text')));
  });
  return node;
}

/** The panel with the running scan; `onchange` gets every answer. */
export function scanPanel(onchange) {
  const title = el('p', {});
  const detail = el('p', { class: 'small muted' });
  const bar = el('progress', { max: 1 });
  const node = el('section', { class: 'panel', 'data-test': 'scan', 'aria-live': 'polite' }, title, bar, detail);
  every(1000, node, async () => {
    const s = await api.libraries();
    const files = s.libraries.reduce((n, l) => n + l.files, 0);
    const running = s.scan || s.queued_scans > 0;
    node.dataset.state = running ? 'running' : 'done';
    const library = s.scan && s.libraries.find((l) => l.id === s.scan.library_id);
    title.textContent = running ? (library ? t('scan.running', { name: library.name }) : t('scan.queued')) : files ? tn('scan.files', files) : t('scan.empty');
    bar.hidden = !running;
    if (s.scan?.total) bar.value = s.scan.processed / s.scan.total; else bar.removeAttribute('value');
    const failed = s.libraries.find((l) => l.last_error);
    detail.textContent = running ? tn('scan.files', Math.max(files, s.scan?.files_found ?? 0))
      : failed ? t('scan.failed', { name: failed.name, message: failed.last_error })
        : s.metadata ? t('scan.metadata') : files ? t('scan.ready') : t('scan.empty.text');
    onchange?.(s);
  });
  return node;
}

/** `/app` on a phone: the phone sees the server; the way into the app. */
export function phonePage(info) {
  const link = new URL('kinolune://setup');
  link.searchParams.set('server', info.server_id);
  link.searchParams.set('address', location.host);
  show({ server: info.name, title: t('phone.title'), text: t('phone.text', { name: info.name }) },
    el('section', { class: 'panel' },
      el('a', { class: 'btn primary', href: link.href, 'data-test': 'open-app' }, t('phone.open')),
      el('p', { class: 'small muted' }, t('phone.then')),
      el('p', { class: 'small' }, el('a', { href: DOWNLOADS, rel: 'noreferrer' }, t('phone.get')))),
    el('section', { class: 'panel' },
      el('p', { class: 'small muted' }, t('phone.manual')),
      el('code', { class: 'mono' }, location.host)));
}
