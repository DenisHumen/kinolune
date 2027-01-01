// SPDX-License-Identifier: MPL-2.0
// What lies on a storage. The server counts files for some seconds, so the answer is kept
// for a while and asked again only when a person is about to lose something.

import { ApiError, get } from '../api.js';
import { onSignOut } from '../store.js';
import { bytes, h, icon, num, obj, t, tn } from '../ui.js';
import { enc, warnLine } from './storage-parts.js';

const KEEP = 5 * 60 * 1000;
const kept = new Map(); // name → { at, c } or { wait }
onSignOut(() => kept.clear());

/** The contents, or null when the server cannot say: the storage may be broken. */
export async function contentsOf(name, { fresh = false } = {}) {
  const x = kept.get(name);
  if (x?.wait) return x.wait;
  if (x && !fresh && Date.now() - x.at < KEEP) return x.c;
  const wait = (async () => {
    try {
      const c = (await get(`/api/v1/storage/pools/${enc(name)}/contents`, { timeout: 30000 }))?.contents || null;
      kept.set(name, { at: Date.now(), c });
      return c;
    } catch (e) {
      kept.delete(name);
      if (e instanceof ApiError && e.status === 401) throw e;
      return null;
    }
  })();
  kept.set(name, { wait });
  return wait;
}
export const keptContents = (name) => kept.get(name)?.c || null;
export const forgetContents = (name) => kept.delete(name);

const count = (x) => (x.more ? t('poolact.more_than', { n: tn('poolact.files_n', x.files) }) : tn('poolact.files_n', x.files, { n: num(x.files) }));

/** [{ id, name, bytes, note }] of what has files. */
export function partsOf(c) {
  if (!c || c.away) return [];
  return [['media', t('poolact.c_media')], ['photos', t('poolact.c_photos')], ['shares', t('poolact.c_folders')], ['backups', t('poolact.c_backups')]]
    .filter(([id]) => c[id]?.files)
    .map(([id, name]) => ({ id, name, bytes: c[id].bytes, more: c[id].more, note: `${bytes(c[id].bytes, { zero: true })}, ${count(c[id])}`, names: id === 'shares' ? c.folders : c[id].names }));
}

const names = (l) => (l?.length ? `${l.slice(0, 5).join(', ')}${l.length > 5 ? '…' : ''}` : '');

/** The list in the window that disconnects or deletes a storage. `c` is undefined while it is counted, `used` in bytes. */
export function fate(c, { lost, used = 0 }) {
  if (c === undefined) return h('p.mut', { role: 'status', 'data-testid': 'pool-contents' }, t('pools.counting'));
  if (!c) return warnLine(t('poolact.contents_unknown'));
  if (c.away) return warnLine(t('poolact.contents_away'));
  const parts = partsOf(c);
  if (!parts.length && !c.versions && !c.folders.length) {
    // An empty file system takes a little room too.
    return used > 1e9 ? warnLine(t('pools.only_other', { size: bytes(used) })) : h('p', { 'data-testid': 'pool-contents' }, t('poolact.contents_empty'));
  }
  const word = lost ? h('span.say.bad', h('span', t('pools.lost'))) : h('span.mut', t('pools.stays'));
  return h('div.stack', { 'data-testid': 'pool-contents' },
    h('ul.st-fate', parts.map((p) => h('li', obj('folder', 'ok', 'x24'), h('span', h('b', p.name), h('small', [p.note, names(p.names)].filter(Boolean).join('. '))), word.cloneNode(true))),
      c.versions ? h('li', icon('history'), h('span', h('b', t('folder.versions')), h('small', num(c.versions))), word.cloneNode(true)) : null),
    c.copies.length ? h('p.mut', t('pools.in_copies', { names: c.copies.join(', ') })) : null,
    c.apps?.length ? h('p.st-note', icon('stop'), h('span', t('pools.apps_stop', { names: c.apps.join(', ') }))) : null);
}
