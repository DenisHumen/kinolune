// SPDX-License-Identifier: MPL-2.0
// What people come for: put films in, let a phone in, get a file back, call somebody.
// The windows of the first page and its list "To do"; the rest of the list is the same as "Create".

import { createItems, register } from '../actions.js';
import { get } from '../api.js';
import { hostname, refs } from '../objects.js';
import { art, button, copyButton, dialog, draw, h, t } from '../ui.js';
import { store } from '../store.js';

/** The code our media server drew for its own page: numbers and a path, set as attributes, never as markup. */
function qrOf(code) {
  const el = draw('<svg class="qr" aria-hidden="true"><path/></svg>');
  const size = Number(code.size) || 1;
  el.setAttribute('viewBox', `0 0 ${size} ${size}`);
  el.firstElementChild.setAttribute('d', String(code.path));
  return el;
}
const line = (name, text) => { const code = h('code', text); return h('div.place', h('span', name), h('div.addr', code, copyButton(text, name))); };

/** How a phone, a television or a computer finds this server. */
export async function connectDialog() {
  let net = null;
  try { net = await get('/api/v1/media/system/network'); } catch { /* the address below is enough */ }
  const address = net?.app_address || location.hostname;
  const closed = net && !net.open_to_lan;
  await dialog({
    title: t('act.device'), testid: 'connect', buttons: [{ label: t('common.done'), kind: 'primary' }],
    body: h('div.stack',
      closed ? h('p', t('connect.closed')) : null,
      net?.qr && !closed ? h('div.qrs', qrOf(net.qr), h('ol.how', h('li', h('span', t('connect.step_camera'))), h('li', h('span', t('connect.step_page'))), h('li', h('span', t('connect.step_sign'))))) : null,
      closed ? null : h('p.mut', net?.announced ? t('connect.by_name', { name: hostname() }) : t('connect.by_address')),
      closed ? null : line(t('connect.address'), address)),
  });
}

/** Where films go from a computer. */
export function filmsDialog() {
  const host = hostname();
  return dialog({
    title: t('home.films_add'), testid: 'films-add', buttons: [{ label: t('common.close'), kind: 'primary' }],
    body: h('div.stack', h('div.into', h('div.pic', art.folder([], 'movie')), h('p', t('home.films_how'))),
      line(t('share.col.windows'), `\\\\${host}\\Media`), line(t('home.mac_linux'), `smb://${host.includes('.') ? host : `${host}.local`}/Media`),
      h('p.mut', t('home.films_sign'))),
  });
}

const device = () => ({ id: 'device', label: t('act.device'), hint: t('act.device_hint'), icon: 'qr-code', run: connectDialog });
register('person', (ctx) => [[ctx.features.media ? device() : null]]);

/** In the menu "Create" a noun is enough, in a list of jobs it is said what to do. */
const longer = (x) => x && { ...x, label: x.long };
/** The list "To do": the useful first, what makes new things after it. */
export function jobs(ctx) {
  const make = Object.fromEntries(createItems().filter((x) => !x.why).map((x) => [x.id, x]));
  return [
    ctx.features.media && ctx.features.sharing ? { id: 'films', label: t('home.films_add'), hint: t('home.films_hint'), sign: 'library', run: filmsDialog } : null,
    ctx.features.media ? { ...device(), sign: 'network' } : null,
    longer(make.person),
    ctx.features.backups && refs('versions').length ? { id: 'back', label: t('home.back'), hint: t('home.back_hint'), sign: 'backup', href: '#/backups' } : null,
    longer(make.container), longer(make.share), longer(make.backup), longer(make.storage),
  ].filter(Boolean).slice(0, 6);
}

/* ---- the first day ---- */

/**
 * firstDay(ctx) → null, or what is left until the first film:
 * { title, text, main, steps: [[done, words]] }. Only from answers of the server, never by guess.
 */
export function firstDay(ctx) {
  const libs = store.get('libraries');
  const st = store.get('storage');
  if (!ctx.features.media || libs.status !== 'ok' || st.status !== 'ok' || store.get('libraryStatus').status !== 'ok') return null;
  const list = libs.data.libraries || [];
  if (list.some((l) => l.movies || l.shows) || (store.data('libraryStatus').libraries || []).some((l) => l.files)) return null;
  const pool = Boolean(refs('pool').length || refs('archive').length || store.data('system')?.install?.data_pool_path);
  const phones = (store.data('devices')?.devices || []).some((d) => !d.revoked_ms && d.kind !== 'server');
  const make = createItems().find((x) => x.id === 'storage' && !x.why);
  const steps = [[pool, t('first.pool')], [list.length > 0, t('first.library')], [false, t('first.films')], [phones, t('first.device')]];
  if (!pool) return { title: t('first.pool_title'), text: make ? t('first.pool_text') : t('first.no_disk'), main: make ? button({ label: t('pool.create'), kind: 'primary', onClick: () => make.run() }) : null, steps };
  return { title: t('first.title'), text: t('first.text'), main: button({ label: t('home.films_add'), kind: 'primary', onClick: () => filmsDialog() }), steps };
}
