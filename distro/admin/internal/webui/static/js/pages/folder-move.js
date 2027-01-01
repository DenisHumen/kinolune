// SPDX-License-Identifier: MPL-2.0
// A shared folder goes to another storage while people work in it (DIST-072): the window that asks
// where to, what the server does now, the way to stop it and to try again.

import { post } from '../api.js';
import { poolTitle, store } from '../store.js';
import { alert, bar, button, bytes, confirmDialog, h, obj, percent, t, toast } from '../ui.js';
import { call, picks, pools } from './folders.js';
import { ask, goalOf, guardWord, KEEPS, nowThen, SLOW, titleOf } from './storage-parts.js';

const enc = encodeURIComponent;
const yesNo = (x) => (x?.encrypted ? t('pool.encrypted') : t('folder.enc_off'));

/** Where the folder f may go. */
export async function moveFolder(f) {
  const was = (store.data('storage')?.pools || []).find((p) => p.name === f.pool);
  const to = pools().filter((p) => p.name !== f.pool);
  let pool = to[0];
  const ok = await ask({
    title: t('folder.move_where', { name: f.name }), ok: t('folder.move'), testid: 'folder-move-form', password: false,
    draw: (w) => {
      const safe = (p) => guardWord(KEEPS[goalOf(p)]);
      return [picks({
        label: t('folder.move_to'), value: pool?.name, testid: 'folder-pool', onChange: (v) => { pool = to.find((p) => p.name === v); w.redraw(); },
        options: to.map((p) => ({ value: p.name, label: titleOf(p), note: t('folder.free', { free: bytes(p.free, { zero: true }) }), sign: obj('pool', 'ok', 'x24') })),
      }), pool && was ? nowThen([
        [t('folder.storage'), titleOf(was), titleOf(pool)], [t('pools.survives'), safe(was), safe(pool)],
        was.encrypted || pool.encrypted ? [t('pool.encryption'), yesNo(was), yesNo(pool)] : null,
      ].filter(Boolean), 'folder-move-table') : null,
      h('p.mut', t('folder.move_intro')), h('p.mut', t('folder.move_room'))];
    },
    run: async () => {
      await call(() => post(`/api/v1/sharing/folders/${enc(f.id)}/move`, { pool: pool.name }, { label: t('folder.task_move', { name: f.name }), timeout: SLOW }));
      await store.refresh(['sharing', 'places', 'tasks']);
    },
  });
  if (ok) toast(t('folder.move_begun'), 'ok');
}

/** What the move of a folder has to say, for a row and for the head of its page; null when there is none. */
export function moveState(share) {
  const f = share.folder, part = share.state?.moved || 0;
  if (f.move_to && f.move_closed) return { level: 'busy', word: t('folder.closing'), text: t('folder.closing_text'), part };
  if (f.move_to) return { level: 'busy', word: part ? t('folder.moving_n', { p: percent(part) }) : t('folder.moving'), text: t('folder.moving_text', { pool: poolTitle(f.move_to) }), part };
  if (f.carry) return { level: 'busy', word: t('folder.carrying'), text: t('folder.carrying_text', { pool: poolTitle(f.pool), from: poolTitle(f.carry.pool) }), part };
  return null;
}

/** The task of the server that moves this folder. It knows the folder by the name it had when it began. */
async function taskOf(f) {
  await store.refresh(['tasks']);
  const all = (store.data('tasks')?.tasks || []).filter((x) => x.kind === 'folder_move' && x.state === 'running');
  return all.find((x) => x.object === f.name) || (all.length === 1 ? all[0] : null);
}
const stopMove = (f) => confirmDialog({
  title: f.carry ? t('folder.stop_carry_q') : t('folder.stop_q', { name: f.name }), ok: t('folder.stop'), testid: 'folder-move-stop-sure',
  text: f.carry ? t('folder.stop_carry_text', { from: poolTitle(f.carry.pool) }) : t('folder.stop_text', { pool: poolTitle(f.pool) }),
  run: async () => {
    const x = await taskOf(f);
    if (!x) throw new Error(t('folder.stop_late'));
    await post(`/api/v1/tasks/${enc(x.id)}/stop`, undefined, { task: false });
    await store.refresh(['sharing', 'places', 'tasks']);
    toast(t('folder.stopping'), 'ok');
  },
});

/** The lines over the page of the folder: how far it is, or why it did not go. own is folderState(share). */
export function moveNote(share, own) {
  const f = share.folder;
  if (own.level === 'busy') {
    return h('div.fm-run', { 'data-testid': 'folder-moving' }, h('div', h('p', own.text), bar(own.part)),
      f.move_closed || !store.features.tasks ? null : button({ label: t('folder.stop'), small: true, testid: 'folder-move-stop', onClick: () => stopMove(f) }));
  }
  const again = f?.move_error && !share.state?.away && pools().some((p) => p.name !== f.pool);
  return alert(own.level, h('div.dk-said', h('p', own.text), again ? button({ label: t('folder.move_again'), small: true, testid: 'folder-move-again', onClick: () => moveFolder(f) }) : null));
}
