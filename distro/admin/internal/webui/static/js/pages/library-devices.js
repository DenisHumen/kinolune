// SPDX-License-Identifier: MPL-2.0
// The tab "Devices" of the library (#/library/devices): phones, televisions and computers with our
// application. Who watches what is not shown here and never will be.
//   deviceCount()  how many are connected, null while it is not known; comes with the source 'devices'
//   deviceAction() the line of "What you can do"

import { del, post } from '../api.js';
import { store } from '../store.js';
import { art, blank, button, confirmDialog, copyButton, dialog, h, icon, live, panel, t, toast } from '../ui.js';
import { day } from './files-api.js';
import { addressOf, qrOf, serverAddress } from './home-jobs.js';
import { accountPanel } from './library-account.js';
import { ask, MEDIA } from './library-ask.js';
import { devicesOf, mediaError } from './library-parts.js';

/** Those that were disconnected stay in the answer, and this server is one of its own family. Another server is shown. */
const connected = () => devicesOf(store.data('devices'));
export const deviceCount = () => (store.data('devices') ? connected().length : null);
export const deviceAction = () => ({ id: 'device', label: t('act.device'), hint: t('act.device_hint'), icon: 'qr-code', testid: 'library-device', run: connectDevice });

const SIGNS = { phone: 'smartphone', tablet: 'smartphone', tv: 'television', desktop: 'laptop', server: 'server' };
const kindWord = (d) => ({ phone: t('library.dev_phone'), tablet: t('library.dev_tablet'), tv: t('library.dev_tv'), desktop: t('library.dev_desktop'), server: t('library.dev_server') })[d.kind] || t('library.dev_other');

/* ---- connect another one ---- */

/** Six digits, how long they are good, and new ones. They live in this window only. */
function codeBox(onEnd) {
  const box = h('div.codebox', { 'aria-busy': 'true' }, h('p.mut', t('common.loading')));
  let timer = 0;
  const again = (text) => box.replaceChildren(h('p', { role: 'status' }, text), button({ label: t('library.code_new'), icon: 'refresh', small: true, testid: 'code-new', onClick: make }));
  async function make() {
    clearInterval(timer);
    let got;
    try { got = await ask(() => post(`${MEDIA}/pair/invite?kind=code`, undefined, { task: false })); } catch { if (box.isConnected) again(t('library.code_failed')); return; } finally { box.removeAttribute('aria-busy'); }
    if (!box.isConnected) return;
    const had = box.contains(document.activeElement);
    const left = h('p.mut');
    // The clock of this computer may be wrong, so the time is counted from the answer; the server gives five minutes.
    const ends = performance.now() + Math.min(5 * 60000, Math.max(0, got.expires_ms - Date.now()) || 5 * 60000);
    const tick = () => {
      const s = Math.ceil((ends - performance.now()) / 1000);
      if (!box.isConnected) { clearInterval(timer); return; }
      if (s <= 0) { clearInterval(timer); again(t('library.code_over')); return; }
      left.textContent = t('library.code_left', { time: `${Math.floor(s / 60)}:${String(s % 60).padStart(2, '0')}` });
    };
    const digits = h('output.pin', { 'data-testid': 'code', 'aria-label': [...got.code].join(' ') }, `${got.code.slice(0, 3)} ${got.code.slice(3)}`);
    box.replaceChildren(h('div.digits', digits, copyButton(got.code, t('library.code'))), left);
    tick();
    timer = setInterval(tick, 1000);
    if (had) box.querySelector('button')?.focus();
  }
  onEnd(() => clearInterval(timer));
  make();
  return box;
}

export async function connectDevice() {
  const [net] = await Promise.all([serverAddress(), store.refresh(['devices'])]);
  const closed = net && !net.open_to_lan;
  const before = new Set((store.data('devices')?.devices || []).map((d) => d.device_id));
  const news = h('div', { role: 'status' });
  const ends = [];
  // Whoever comes while the window is open is greeted in it.
  const off = store.subscribe(['devices'], () => {
    const came = connected().filter((d) => !before.has(d.device_id));
    if (came.length) news.replaceChildren(h('p.wait', icon('check'), t('library.dev_came', { name: came[0].name })));
  }, { now: false });
  const look = setInterval(() => { if (!document.hidden) store.refresh(['devices']).catch(() => {}); }, 3000);
  ends.push(off, () => clearInterval(look));
  const body = closed ? h('p', t('connect.closed')) : h('div.stack.connect',
    h('section', h('h3', t('library.dev_new')),
      net?.qr ? h('div.qrs', qrOf(net.qr), h('ol.how', h('li', h('span', t('connect.step_camera'))), h('li', h('span', t('connect.step_page'))), h('li', h('span', t('connect.step_sign'))))) : addressOf(net)),
    h('section', h('h3', t('library.dev_has')), h('p.mut', t('library.dev_has_how')), codeBox((fn) => ends.push(fn))), news);
  await dialog({ title: t('act.device'), testid: 'connect', body, buttons: [{ label: t('common.done'), kind: 'primary' }] });
  for (const fn of ends) fn();
}

/* ---- the list ---- */

async function disconnect(d, ctx) {
  const yes = await confirmDialog({
    title: t('library.dev_off_title', { name: d.name }), danger: true, ok: t('library.dev_off'), testid: 'device-off',
    points: [['offline', t('library.dev_off_now')], ['movie', t('library.dev_off_files')], ['qr-code', t('library.dev_off_back')]],
    run: () => ask(() => del(`${MEDIA}/devices/${encodeURIComponent(d.device_id)}`, undefined, { label: t('library.task_dev_off', { name: d.name }) }), { 400: t('library.dev_cannot') })
      .catch((e) => { if (![404, 410].includes(e.status)) throw e; }), // it is gone already, as was asked
  });
  if (!yes) return;
  toast(t('library.dev_gone', { name: d.name }), 'ok');
  await ctx.refresh(['devices']);
}

const row = (d, ctx) => h('li', { 'data-key': d.device_id, 'data-testid': `device-${d.device_id}` }, icon(SIGNS[d.kind] || 'cast'),
  h('span', h('b', d.name), h('small', t('library.dev_since', { kind: kindWord(d), when: day(d.added_ms) }))),
  button({ label: t('library.dev_off'), ariaLabel: t('library.dev_off_x', { name: d.name }), small: true, testid: `device-off-${d.device_id}`, onClick: () => disconnect(d, ctx) }));

export function devices(body, ctx) {
  const more = (kind) => button({ label: kind ? t('act.device') : t('library.dev_more'), icon: 'qr-code', small: !kind, kind, testid: 'device-add', onClick: () => connectDevice() });
  body.append(h('div.part', live(ctx, 'devices', () => {
    const list = connected();
    if (!list.length) return blank({ art: art.router(), title: t('library.dev_none'), text: t('library.dev_none_text'), action: more('primary') });
    return panel({ title: t('library.dev_title'), tools: more(), testid: 'library-devices' }, h('ul.facts', list.map((d) => row(d, ctx))), h('p.mut', t('library.dev_private')));
  }, { title: t('library.dev_failed'), text: mediaError })), accountPanel(ctx));
}
