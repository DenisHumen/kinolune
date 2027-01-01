// SPDX-License-Identifier: MPL-2.0
// The tab "Trash" of the library (#/library/trash): films deleted in the application.
//   trashCount()  how many films and folders lie there, null while it is not known; comes with the source 'deletions'
//   trashAction() the line of "What you can do", null when the trash is empty

import { del, post } from '../api.js';
import { store } from '../store.js';
import { tasks } from '../tasks.js';
import { button, confirmDialog, h, icon, live, t, tn, toast } from '../ui.js';
import { baseOf, day, dirOf } from './files-api.js';
import { ask, MEDIA } from './library-ask.js';
import { changed, mediaError } from './library-parts.js';

/* Read only while the library is on the screen. */
store.define('deletions', { path: `${MEDIA}/deletions`, every: 30000, lazy: true, feature: 'media' });

const DAY = 864e5;
const AT_ONCE = 100;
const EXTRA = /\.(srt|ass|ssa|sub|idx|vtt|sup|smi|ttml|lrc|nfo|xml|bif|jpe?g|png|webp|gif|bmp|tbn)$/i;

/** A film with its subtitles and pictures is one line, as it was one film. */
function lines(items) {
  const main = [], extra = [];
  for (const i of items) (!i.folder && EXTRA.test(i.path) ? extra : main).push({ ...i, with: [] });
  const films = new Map(); // folder and library → films in it: a long trash must not freeze the page
  const at = (i) => `${i.library_id}/${dirOf(i.path)}`;
  for (const f of main) if (!f.folder) films.set(at(f), [...(films.get(at(f)) || []), f]);
  const alone = extra.filter((i) => {
    const of = (films.get(at(i)) || []).find((f) => {
      const stem = f.path.replace(/\.[^./]+$/, '');
      return Math.abs(f.deleted_ms - i.deleted_ms) < 60000 && i.path.startsWith(stem) && '.-_'.includes(i.path[stem.length]);
    });
    of?.with.push(i);
    return !of;
  });
  return [...main, ...alone].sort((a, b) => b.deleted_ms - a.deleted_ms);
}
let seen = null, seenLines = [];
const rows = () => { const d = store.data('deletions'); if (d !== seen) { seen = d; seenLines = d ? lines(d) : []; } return seenLines; };

export const trashCount = () => (store.data('deletions') ? rows().length : null);
export const trashAction = () => (trashCount() ? { id: 'trash', label: t('library.trash_open'), hint: tn('library.trash_n', trashCount()), icon: 'delete', href: '#/library/trash' } : null);

const nameOf = (i) => baseOf(i.path);
const url = (x) => `${MEDIA}/deletions/${x.library_id}/${encodeURIComponent(x.id)}`;
const WORDS = () => ({ 403: t('library.trash_locked'), 409: t('library.trash_taken') });
/** What is gone already is as good as done. */
const each = async (list, fn) => { for (const x of list) await ask(() => fn(x), WORDS()).catch((e) => { if (e.status !== 404) throw e; }); };
const erase = (x, opts) => del(url(x), undefined, opts);

/** The line that was pressed is gone: on to the one in its place, or to the title. */
function goOn(at) {
  if (document.querySelector('dialog[open]')) return;
  const next = [...document.querySelectorAll('[data-testid^="trash-back-"]')];
  (next[Math.min(at, next.length - 1)] || document.querySelector('#main h1'))?.focus({ preventScroll: true });
}
const placeIn = (i) => rows().findIndex((x) => x.id === i.id);

async function putBack(i, ctx) {
  const at = placeIn(i);
  const label = t('library.task_back', { name: nameOf(i) });
  try { await each([i, ...i.with], (x) => post(`${url(x)}/restore`, undefined, x === i ? { label } : { task: false })); } finally { changed(); await ctx.refresh(['deletions']); }
  goOn(at);
  toast(t('files.restored', { what: nameOf(i) }), 'ok');
}

async function eraseOne(i, ctx) {
  const at = placeIn(i);
  const yes = await confirmDialog({
    title: t('library.erase_title', { name: nameOf(i) }), danger: true, ok: t('library.erase'), testid: 'trash-erase',
    points: [['delete', i.folder ? t('library.erase_folder') : t('library.erase_text')]],
    run: () => each([i, ...i.with], (x) => erase(x, x === i ? { label: t('library.task_erase', { name: nameOf(i) }) } : { task: false })),
  });
  await ctx.refresh(['deletions']);
  if (!yes) return;
  goOn(at);
  toast(t('files.erased'), 'ok');
}

const TASK = 'library-trash';
async function empty(ctx) {
  const list = rows();
  const all = list.flatMap((i) => [i, ...i.with]);
  const yes = await confirmDialog({
    title: t('library.trash_empty_title'), danger: true, ok: tn('library.trash_empty_ok', list.length), testid: 'trash-empty',
    points: [['delete', t('library.trash_empty_text')]],
    // The server takes them one by one; the dock shows how far it is.
    run: async () => {
      let n = 0;
      const told = () => tasks.upsert(TASK, { label: t('library.task_empty'), progress: n / all.length });
      told();
      try { await each(all, async (x) => { await erase(x, { task: false }); n++; told(); }); tasks.upsert(TASK, null); } catch (e) {
        tasks.upsert(TASK, null, { error: e.message });
        throw e;
      }
    },
  });
  await ctx.refresh(['deletions']);
  if (!yes) return;
  goOn(0);
  toast(t('library.emptied'), 'ok');
}

function when(i) {
  const days = Math.ceil((i.expires_ms - Date.now()) / DAY);
  return `${days > 0 ? tn('library.gone_in', days) : t('library.gone_soon')}, ${t('library.gone_at', { when: day(i.deleted_ms) })}`;
}
const row = (i, ctx) => h('li', { 'data-key': i.id, 'data-testid': `trash-${i.id}` }, icon(i.folder ? 'folder' : 'movie'),
  h('span', h('b', nameOf(i)), h('small', when(i)), dirOf(i.path) ? h('small', dirOf(i.path)) : null),
  h('span.two', button({ label: t('files.bring_back'), ariaLabel: t('library.back_x', { name: nameOf(i) }), small: true, testid: `trash-back-${i.id}`, onClick: () => putBack(i, ctx) }),
    button({ label: t('library.erase_x', { name: nameOf(i) }), title: t('library.erase'), icon: 'delete', iconOnly: true, testid: `trash-erase-${i.id}`, onClick: () => eraseOne(i, ctx) })));

export function trash(body, ctx) {
  let most = AT_ONCE;
  body.append(h('div.part', live(ctx, 'deletions', () => {
    const list = rows();
    if (!list.length) return h('p.mut', t('library.trash_none'));
    return [
      h('p.mut', t('library.trash_lead')),
      h('ul.facts.bin', { 'data-testid': 'library-trash' }, list.slice(0, most).map((i) => row(i, ctx))),
      h('div.under', list.length > most ? button({ label: tn('files.show_more', list.length - most), small: true, testid: 'trash-more', onClick: () => { most += AT_ONCE * 2; store.touch(['deletions']); } }) : null,
        button({ label: t('library.trash_empty'), kind: 'danger', small: true, testid: 'trash-empty-open', onClick: () => empty(ctx) })),
    ];
  }, { title: t('library.trash_failed'), text: mediaError })));
}
