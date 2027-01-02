// SPDX-License-Identifier: MPL-2.0
// Linking the apps: the QR code, «does the network see the server», the scan; and the page a
// phone opens from the QR code.

import * as api from './api.js';
import { lang, t, tn } from './i18n.js';
import { howToOpen } from './folders.js';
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

/** When the copy a repair rolled back to was made: the time, and the day if not today. */
function copyTime(ms) {
  const at = new Date(ms);
  const today = at.toDateString() === new Date().toDateString();
  return new Intl.DateTimeFormat(lang, today ? { hour: '2-digit', minute: '2-digit' }
    : { day: 'numeric', month: 'long', hour: '2-digit', minute: '2-digit' }).format(at);
}

/**
 * How much a rollback took back: minutes under an hour, hours under two
 * days, then days; under a minute is said so, never rounded up to one.
 */
export function lossWindow(ms) {
  const minutes = Math.round(Math.max(0, ms) / 60000);
  if (minutes < 1) return t('library.window.underMinute');
  if (minutes < 60) return tn('library.window.minutes', minutes);
  const hours = Math.round(ms / 3600000);
  if (hours < 48) return tn('library.window.hours', hours);
  return tn('library.window.days', Math.round(ms / 86400000));
}

/** LIB-030: the library database was repaired since the server started. */
function repairNotice(r) {
  const text = r.restored_from_ms != null
    ? t('library.restoredFromCopy', { time: copyTime(r.restored_from_ms), window: lossWindow(r.repaired_at_ms - r.restored_from_ms) })
    : r.user_data_lost ? t('library.restoredWithLoss') : t('library.restoredWhole');
  const notice = status('wait', t('library.restoredTitle'), text);
  notice.dataset.test = 'repair';
  return notice;
}

/**
 * The panel with the running scan; `onchange` gets every answer. `help`: it
 * also says which folder is closed (the list of folders does that itself).
 */
export function scanPanel(onchange, help = true) {
  const repair = el('div', { hidden: true });
  const title = el('p', {});
  const detail = el('p', { class: 'small muted' });
  const bar = el('progress', { max: 1 });
  const open = el('div', { 'data-command': '' });
  const node = el('section', { class: 'panel', 'data-test': 'scan', 'aria-live': 'polite' }, repair, title, bar, detail, open);
  let shown = null;
  every(1000, node, async () => {
    const s = await api.libraries();
    if (shown !== (s.repair?.repaired_at_ms ?? null)) {
      shown = s.repair?.repaired_at_ms ?? null;
      repair.replaceChildren(...(s.repair ? [repairNotice(s.repair)] : []));
      repair.hidden = !s.repair;
    }
    const files = s.libraries.reduce((n, l) => n + l.files, 0);
    const running = s.scan || s.queued_scans > 0;
    node.dataset.state = running ? 'running' : 'done';
    const library = s.scan && s.libraries.find((l) => l.id === s.scan.library_id);
    // SRV-028: nothing found for lack of rights is not «nothing found».
    const closed = help && s.libraries.find((l) => l.closed_folders > 0);
    title.textContent = running ? (library ? t('scan.running', { name: library.name }) : t('scan.queued')) : closed && !files ? t('library.closed') : files ? tn('scan.files', files) : t('scan.empty');
    bar.hidden = !running;
    if (s.scan?.total) bar.value = s.scan.processed / s.scan.total; else bar.removeAttribute('value');
    const failed = s.libraries.find((l) => l.last_error);
    detail.textContent = running ? tn('scan.files', Math.max(files, s.scan?.files_found ?? 0))
      : closed ? t('library.closed.text', { path: closed.closed_folder })
      : failed ? (/^not found|os error 2\b/i.test(failed.last_error)
        ? t('scan.gone', { name: failed.name, path: failed.real_path ?? failed.path })
        : t('scan.failed', { name: failed.name, message: failed.last_error }))
        : s.metadata ? t('scan.metadata') : files ? t('scan.ready') : t('scan.empty.text');
    const command = (!running && closed && closed.open_command) || '';
    const disk = !running && !!closed && closed.closed_disk;
    if (open.dataset.command !== `${disk}${command}`) {
      open.dataset.command = `${disk}${command}`;
      open.replaceChildren(...howToOpen(command, disk));
    }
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
