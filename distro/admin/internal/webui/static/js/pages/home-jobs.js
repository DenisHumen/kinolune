// SPDX-License-Identifier: MPL-2.0
// What people come for: put films in, let a phone in, get a file back, call somebody.
// The windows of the first page and its list "To do"; the rest of the list is the same as "Create".

import { createItems, register } from '../actions.js';
import { get } from '../api.js';
import { hostname, refs } from '../objects.js';
import { isTouch } from '../dom.js';
import { art, copyButton, dialog, draw, fold, h, linkButton, t } from '../ui.js';
import { store } from '../store.js';
import { filmPlace } from './film-place.js';

/** The code our media server drew for its own page: numbers and a path, set as attributes, never as markup. */
export function qrOf(code) {
  const el = draw('<svg class="qr" aria-hidden="true"><path/></svg>');
  const size = Number(code.size) || 1;
  el.setAttribute('viewBox', `0 0 ${size} ${size}`);
  el.firstElementChild.setAttribute('d', String(code.path));
  return el;
}
const line = (name, text) => { const code = h('code', text); return h('div.place', h('span', name), h('div.addr', code, copyButton(text, name))); };

/**
 * The code for the camera of a phone. Who reads this on a phone or a tablet cannot point its camera at
 * its own screen: there a button opens the same page, and the code waits below for another phone.
 */
export function codeOf(net) {
  const how = (...list) => h('ol.how', list.map((x) => h('li', h('span', x))));
  const code = h('div.qrs', qrOf(net.qr), how(t('connect.step_camera'), t('connect.step_page'), t('connect.step_sign')));
  if (!isTouch() || !net.app_page) return code;
  return h('div.stack', linkButton({ label: t('connect.here'), href: net.app_page, kind: 'primary', external: true, testid: 'connect-here' }), how(t('connect.step_page'), t('connect.step_sign')), fold(t('connect.other'), code));
}

/** What the media server says about its address and its code; null when it does not. */
export const serverAddress = () => get('/api/v1/media/system/network').catch(() => null);
/** For those without a camera: the address to type. */
export const addressOf = (net) => h('div.stack', h('p.mut', net?.announced ? t('connect.by_name', { name: hostname() }) : t('connect.by_address')), line(t('connect.address'), net?.app_address || location.hostname));

/** How a phone, a television or a computer finds this server. */
export async function connectDialog() {
  const net = await serverAddress();
  const closed = net && !net.open_to_lan;
  await dialog({
    title: t('act.device'), testid: 'connect', buttons: [{ label: t('common.done'), kind: 'primary' }],
    body: h('div.stack',
      closed ? h('p', t('connect.closed')) : null,
      net?.qr && !closed ? codeOf(net) : null,
      closed ? null : addressOf(net)),
  });
}

/** The film folder ("tank/Films") as the computers of the home write it. */
export function filmPlaces(at) {
  const host = hostname();
  return h('div.stack', line(t('share.col.windows'), `\\\\${host}\\Media\\${at.replaceAll('/', '\\')}`), line(t('home.mac_linux'), `smb://${host.includes('.') ? host : `${host}.local`}/Media/${at}`), h('p.mut', t('home.films_sign')));
}
/** Where films go from a computer. */
export async function filmsDialog() {
  const at = await filmPlace();
  await dialog({
    title: t('home.films_add'), testid: 'films-add', buttons: [{ label: t('common.close'), kind: 'primary' }],
    body: h('div.stack', h('div.into', h('div.pic', art.folder([], 'movie')), h('p', t('home.films_how'))), filmPlaces(at)),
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

/** No film yet, as far as the media server says. */
export const noFilms = () => store.get('libraries').status === 'ok' && store.get('libraryStatus').status === 'ok'
  && !(store.data('libraries').libraries || []).some((l) => l.movies || l.shows) && !(store.data('libraryStatus').libraries || []).some((l) => l.files);
