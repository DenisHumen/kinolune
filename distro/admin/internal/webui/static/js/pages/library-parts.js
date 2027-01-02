// SPDX-License-Identifier: MPL-2.0
// What the pages of the library share: covers, the films that were shown, the news of a change.

import { ApiError } from '../api.js';
import { onSignOut, store } from '../store.js';
import { errText, h, has, icon, t } from '../ui.js';
import { MEDIA } from './library-ask.js';

const enc = encodeURIComponent;
export const itemUrl = (id) => `${MEDIA}/items/${enc(id)}`;
/** A picture of an item, in the size the server keeps that covers `width` pixels of the screen. */
export const image = (id, kind = 'poster', width = 0) => `${itemUrl(id)}/images/${kind}${width ? `?width=${Math.ceil(width * Math.min(devicePixelRatio || 1, 2))}` : ''}`;

/** The place of a cover that is not there: the sign and the name. */
export const noCover = (title, show = false) => h('span.nopic', { 'aria-hidden': 'true' }, icon(show ? 'library' : 'movie'), title ? h('i', title) : null);
/** A cover; when its picture does not come, the same place without it. */
export const cover = (x, { width = 240, alt = '', lazy = true } = {}) => (x.has_poster
  ? h('img', { src: image(x.id, 'poster', width), alt, width: 240, height: 360, loading: lazy ? 'lazy' : null, decoding: 'async', onerror: (ev) => ev.target.replaceWith(noCover(x.title, x.kind === 'show')) })
  : noCover(x.title, x.kind === 'show'));

/** Why a page could not be read: the media server itself answers in English. */
export const mediaError = (e) => (e instanceof ApiError && e.status && !has(`err.${e.code}`) ? t('library.err_failed') : errText(e));

/** Who is connected: the devices of the answer but those that were removed and this server itself (another one is a device as any other). */
export const devicesOf = (all) => (all?.devices || []).filter((d) => !d.revoked_ms && (all.server_id ? d.device_id !== all.server_id : d.kind !== 'server'));

/* ---- the films that were shown: a page opens with what is known, a right click knows its film ---- */

const films = new Map();
onSignOut(() => films.clear());
export const keep = (items) => { for (const x of items) films.set(x.id, x); return items; };
export const kept = (id) => films.get(id) || null;
export const forget = (id) => films.delete(id);
export const allKept = () => [...films.values()];

/* ---- a film was corrected, deleted or came back: every list reads itself again ---- */

const watchers = new Set();
export const onChanged = (ctx, fn) => { watchers.add(fn); ctx.onCleanup(() => watchers.delete(fn)); };
/** changed('m12') or changed(): also the numbers of the tabs. */
export function changed(id) {
  store.refresh(['libraries', 'review', 'deletions', 'recent'].filter((k) => store.get(k).status !== 'off')).catch(() => {});
  for (const fn of [...watchers]) fn(id);
}
