// SPDX-License-Identifier: MPL-2.0
// One film, show or episode as an object of the page: its address, its cover on a wall, what can be
// done with it. The page of it is library-film.js.

import { register } from '../actions.js';
import { get, post } from '../api.js';
import { define, hrefOf } from '../objects.js';
import { poolTitle, store } from '../store.js';
import { bytes, closeMenus, confirmDialog, dialog, fail, fold, h, icon, t, tn, toast } from '../ui.js';
import { dirOf, placeOf } from './files-api.js';
import { ask, MEDIA } from './library-ask.js';
import { poolOf } from './library-move.js';
import { shown } from './library-places.js';
import { allKept, changed, cover, forget } from './library-parts.js';
import { askWhat } from './library-unknown.js';

const enc = encodeURIComponent;
const ROOT = '/var/srv/media/';

/** "S2, 4. The name": an episode says where it stands. */
export const nameOfItem = (x) => (x.kind === 'episode' && x.episode ? `${x.episode}. ${x.title || t('film.episode')}` : x.title);
define('film', { list: allKept, id: (x) => x.id, name: nameOfItem, sign: () => 'library', href: (id) => `#/library/${enc(id)}` });

/** A cover with its name on a wall; `note` stands under it instead of the year. */
export const poster = (x, { note, width = 240, away = false } = {}) => h('li', { class: away ? 'away' : null, 'data-key': x.id, 'data-obj': `film/${x.id}` }, h('a', { href: hrefOf(`film/${x.id}`) },
  cover(x, { width }), h('b', x.title), note || x.year ? h('small', note || String(x.year)) : null));

/* ---- where its file lies ---- */

export const libraryOf = (x) => (store.data('libraryStatus')?.libraries || []).find((l) => l.id === x.library_id) || null;
/** The folder of a file in the browser of files; '' when people do not reach it from here. */
export function folderHref(x, path = x.path) {
  const root = libraryOf(x)?.path || '';
  if (!store.features.sharing || !placeOf('media') || !`${root}/`.startsWith(ROOT)) return '';
  const dir = [root.slice(ROOT.length), x.kind === 'show' ? path : dirOf(path)].filter(Boolean).join('/');
  return `#/shares/Media/files${dir ? `/${enc(dir)}` : ''}`;
}

/** Storages that are not connected now though libraries lie on them: [{ library, pool }]. */
export const away = () => (store.data('libraryStatus')?.libraries || []).map((library) => ({ library, pool: (store.data('storage')?.pools || []).find((p) => p.name === poolOf(library)) })).filter((x) => x.pool && !x.pool.mounted);

/* ---- this is another film ---- */

/** From the page of a film that is gone. */
const leave = (x) => { if (x.kind !== 'episode' && location.hash === hrefOf(`film/${x.id}`)) location.hash = '#/library'; };

/** The number a decision names is that of the item: m12, s3 (ItemRef of the server). */
export async function fix(x) {
  closeMenus();
  const r = await askWhat({ work: Number(x.id.slice(1)), kind: x.kind, title: x.title, local_title: x.title, sample_path: x.path, files: 1, look: true });
  if (!r) return;
  toast(r.own ? t('library.now_own') : t('library.now_is', { title: [r.title, r.year].filter(Boolean).join(', ') }), 'ok');
  // A video of one's own is no film any more: the server has no page of it.
  if (r.own) { forget(x.id); leave(x); }
  changed(x.id);
}

/* ---- to the trash ---- */

const LISTED = 60;
const plan = (x) => post(`${MEDIA}/deletions/plan`, { items: [x.id] }, { task: false });
const whole = (path) => path.split('/').pop();

/** Brings back what one deletion took: what is in the trash now and was not before it. */
async function bringBack(x, before, entries) {
  const was = new Set(before.map((e) => `${e.library_id}/${e.id}`));
  const took = new Set(entries.map((e) => `${e.library_id}/${e.path}`));
  const mine = (await get(`${MEDIA}/deletions`)).filter((e) => !was.has(`${e.library_id}/${e.id}`) && took.has(`${e.library_id}/${e.path}`));
  for (const e of mine) await ask(() => post(`${MEDIA}/deletions/${e.library_id}/${enc(e.id)}/restore`, undefined, { label: t('film.task_back', { name: x.title }) }), { 409: t('film.err_taken') });
  toast(t('film.back', { name: nameOfItem(x) }), 'ok');
  changed();
  // The button that was pressed went away with its message.
  if (document.activeElement === document.body) document.querySelector('#main h1, main h1')?.focus({ preventScroll: true });
}

export async function remove(x) {
  closeMenus();
  const p = await ask(() => plan(x), { 404: t('film.err_no_files') });
  const name = nameOfItem(x);
  if (p.blocked) {
    await dialog({ title: t('film.cannot'), testid: 'film-blocked', body: h('div.stack', h('p', p.blocked === 'off' ? t('film.blocked_off') : t('film.blocked_closed')), p.blocked_folder ? h('p', h('code', shown(p.blocked_folder))) : null), buttons: [{ label: t('common.close') }] });
    return;
  }
  const files = p.entries.filter((e) => !e.folder);
  const before = await get(`${MEDIA}/deletions`).catch(() => null);
  let sent = null;
  const yes = await confirmDialog({
    title: t('film.del_title', { name }), testid: 'film-delete', danger: true, ok: t('film.del_ok'),
    points: [['movie', t('film.del_what', { files: tn('library.files_n', files.length), size: bytes(p.size, { zero: true }) })], ['history', tn('film.del_days', p.trash_days)], ['check', t('film.del_keep')]],
    extra: files.length > 1 ? fold(t('film.del_list'), h('ul.del-list', files.slice(0, LISTED).map((e) => h('li', h('span', whole(e.path)), h('small', bytes(e.size, { zero: true })))), files.length > LISTED ? h('li', h('small', tn('film.more', files.length - LISTED))) : null)) : h('p.mut.file', files[0] ? whole(files[0].path) : ''),
    run: () => (sent = ask(() => post(`${MEDIA}/deletions`, { items: [x.id] }, { label: t('film.task_delete', { name }) }), { 403: t('film.blocked_closed') })),
  });
  // Closing the window does not call back what was sent.
  if (!yes && !(sent && await sent.then(() => true, () => false))) return;
  forget(x.id);
  toast(t('film.gone', { name }), 'ok', { ms: 10000, undo: before ? () => bringBack(x, before, p.entries).catch(fail) : undefined });
  leave(x);
  changed(x.id);
}

register('film', (ctx, x) => {
  const show = x.kind === 'show';
  const gone = away().find((a) => a.library.id === x.library_id);
  const folder = gone ? '' : folderHref(x);
  const searches = store.data('libraryStatus')?.metadata_enabled !== false;
  return [
    [x.kind === 'episode' ? null : { id: 'open', label: t('act.open'), icon: 'info', href: hrefOf(`film/${x.id}`) }, folder ? { id: 'files', label: t('film.show_file'), hint: t('film.show_file_hint'), icon: 'folder', href: folder } : null],
    [x.kind === 'episode' ? null : { id: 'fix', label: show ? t('film.other_show') : t('film.other'), hint: t('film.other_hint'), verb: t('film.fix'), icon: 'edit', testid: 'film-fix', why: searches ? undefined : t('film.no_catalog'), run: () => fix(x) }],
    [{ id: 'delete', label: t('film.remove'), hint: t('film.remove_hint'), verb: t('files.delete'), icon: 'delete', danger: true, testid: 'film-remove', why: gone ? t('library.away', { pool: poolTitle(gone.pool.name) }) : undefined, run: () => remove(x) }],
  ];
});
