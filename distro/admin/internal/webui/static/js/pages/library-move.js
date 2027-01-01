// SPDX-License-Identifier: MPL-2.0
// A library of films goes to another storage (DIST-048): the window that starts it, its progress
// on the page of the library and in the dock, and how it ended.

import { ApiError, del, get, post } from '../api.js';
import { onSignOut, poolTitle, store } from '../store.js';
import { tasks } from '../tasks.js';
import { alert, bar, button, bytes, closeMenus, confirmDialog, errText, h, icon, obj, panel, percent, t, tn } from '../ui.js';
import { picks } from './folders.js';

const API = '/api/v1/library-move';
const MEDIA = '/var/srv/media/';
const TASK = 'library-move';

let move = null; // the move the server told of last
let timer = 0;
const watchers = new Set();
onSignOut(() => { clearTimeout(timer); move = null; });
const going = (m) => Boolean(m) && !['done', 'failed'].includes(m.phase);

const libraries = () => store.data('libraryStatus')?.libraries || [];
/** A whole share, a folder elsewhere and a library of the config file stay where they are. */
const canMove = (l) => l.path?.startsWith(MEDIA) && l.managed !== 'config';
const pools = () => (store.data('storage')?.pools || []).filter((p) => p.mounted);
/** The storage a library lies on, '' when it is the disk of the system. */
export const poolOf = (l) => { const first = (l.path || '').startsWith(MEDIA) ? l.path.slice(MEDIA.length).split('/')[0] : ''; return (store.data('storage')?.pools || []).some((p) => p.name === first) ? first : ''; };

function take(m) {
  const was = move;
  move = m;
  tasks.upsert(TASK, going(m) ? { label: t('library.task_move', { name: m.title }), progress: m.phase === 'copying' ? m.moved || 0 : undefined } : null, { error: m?.phase === 'failed' ? failedWord(m) : '' });
  clearTimeout(timer);
  if (going(m)) timer = setTimeout(() => look().catch(() => {}), 3000);
  if (going(was) !== going(m)) store.refresh(['libraryStatus', 'storage']);
  if (JSON.stringify(was) !== JSON.stringify(m)) for (const fn of [...watchers]) fn();
}
async function look() {
  try { take((await get(API)).move); } catch (e) {
    clearTimeout(timer);
    if (going(move) && e.status !== 401) timer = setTimeout(() => look().catch(() => {}), 6000);
    throw e;
  }
}

const failedWord = (m) => ({ no_room: t('library.move_no_room', { pool: poolTitle(m.pool) }), refused: t('library.move_refused') })[m.error] || t('library.move_failed');
function startError(e) {
  return ({ moving: t('library.err_moving'), library_fixed: t('library.err_fixed'), library_there: t('library.err_there'), archive: t('library.err_archive'), pool_away: t('folder.err_away') })[e.message] || errText(e);
}

/** Why no library can go elsewhere now; '' when one can, null when the server does not know how. */
export function whyNot() {
  if (!store.features.libraryMove) return null;
  if (going(move)) return t('library.err_moving');
  const some = libraries().filter(canMove);
  if (!some.length) return libraries().length ? t('library.err_fixed') : null;
  return some.some((l) => pools().some((p) => p.name !== poolOf(l))) ? '' : t('library.no_pool');
}

export async function startMove(id) {
  closeMenus();
  const some = libraries().filter((l) => canMove(l) && pools().some((p) => p.name !== poolOf(l)));
  if (!some.length) return;
  let lib = some.find((l) => l.id === id) || some[0];
  let pool = '';
  const where = h('div');
  const draw = () => {
    const all = pools().filter((p) => p.name !== poolOf(lib));
    pool = all.some((p) => p.name === pool) ? pool : all[0].name;
    where.replaceChildren(picks({
      label: t('library.move_to'), value: pool, testid: 'library-pool', onChange: (v) => { pool = v; },
      options: all.map((p) => ({ value: p.name, label: p.title || p.name, note: t('folder.free', { free: bytes(p.free, { zero: true }) }), sign: obj('pool', 'ok', 'x24') })),
    }));
  };
  draw();
  await confirmDialog({
    title: some.length > 1 && !id ? t('library.move_title') : t('library.move_title_one', { name: lib.name }), testid: 'library-move', ok: t('library.move_ok'),
    extra: h('div.stack', some.length > 1 && !id ? picks({ label: t('library.move_which'), value: String(lib.id), testid: 'library-which', options: some.map((l) => ({ value: String(l.id), label: l.name, note: tn('library.files_n', l.files || 0) })), onChange: (v) => { lib = some.find((l) => String(l.id) === v); draw(); } }) : null,
      where, h('ul.points', [['movie', t('library.move_watch')], ['check', t('library.move_same')], ['folder', t('library.move_old')]].map(([i, x]) => h('li', icon(i), h('span', x))))),
    run: async () => {
      try { take((await post(API, { library: lib.id, pool }, { label: t('library.task_ask', { name: lib.name }) })).move); } catch (e) {
        if (e.status === 401 || !(e instanceof ApiError)) throw e;
        throw new Error(startError(e));
      }
    },
  });
}

/** The button that was pressed is gone with the move. */
const toHead = () => { if (document.activeElement === document.body) document.querySelector('#main h1')?.focus({ preventScroll: true }); };

async function stop() {
  const m = move;
  if (!await confirmDialog({ title: t('library.stop_title'), points: [['folder', t('library.stop_text', { name: m.title })]], ok: t('library.stop'), testid: 'library-stop-ask' })) return;
  take((await del(API, undefined, { label: t('library.task_stop') })).move);
  toHead();
}
const putAway = async () => {
  take((await del(API, undefined, { label: t('library.task_away') })).move);
  toHead();
};

const said = (level, text, b) => { const el = alert(level, text); el.classList.add('said'); el.append(b); return el; };
function view() {
  const m = move;
  if (!m) return null;
  const words = { name: m.title, pool: poolTitle(m.pool) };
  if (m.phase === 'done') {
    return said('ok', [t('library.moved', words), m.left ? ` ${tn('library.moved_left', m.left)}` : ''], button({ label: t('common.done'), small: true, testid: 'library-move-ok', onClick: putAway }));
  }
  if (m.phase === 'failed') {
    return said('bad', [h('b', t('library.not_moved', words)), ' ', failedWord(m), ' ', t('library.old_place')], button({ label: t('common.close'), small: true, testid: 'library-move-ok', onClick: putAway }));
  }
  const last = m.phase !== 'copying';
  return panel({ title: t('library.moving', words), testid: 'library-moving', tools: m.phase === 'cleaning' ? null : button({ label: t('library.stop'), small: true, testid: 'library-stop', onClick: stop }) },
    h('div.stack.tight', bar(last ? 1 : m.moved || 0), h('p', last ? t('library.move_last') : t('library.move_n', { p: percent(m.moved || 0) })), h('p.mut', t('library.move_watch'))));
}

/** The place on the page for a move that runs or has ended. */
export function moveBox(ctx) {
  const box = h('div.live', { 'aria-live': 'polite' });
  if (!store.features.libraryMove) return box;
  let was = '';
  const draw = () => {
    const sig = JSON.stringify(move);
    if (sig === was || !ctx.alive()) return;
    // Only the numbers change while it copies: the button that stops it stays where it is.
    const focus = box.contains(document.activeElement) ? document.activeElement.dataset.testid : null;
    was = sig;
    const v = view();
    box.replaceChildren(...(v ? [v] : []));
    if (focus) box.querySelector(`[data-testid="${CSS.escape(focus)}"]`)?.focus({ preventScroll: true });
  };
  watchers.add(draw);
  ctx.onCleanup(() => watchers.delete(draw));
  draw();
  const read = () => look().catch(() => {});
  read();
  ctx.every(15000, () => { if (!going(move)) read(); });
  return box;
}
export const onMove = (ctx, fn) => { watchers.add(fn); ctx.onCleanup(() => watchers.delete(fn)); };
