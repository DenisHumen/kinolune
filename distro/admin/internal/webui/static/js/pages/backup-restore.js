// SPDX-License-Identifier: MPL-2.0
// Bringing files back from a copy on another disk or in the cloud, and how it goes.

import { get, post } from '../api.js';
import { store } from '../store.js';
import { bar, bytes, dateTime, field, h, icon, num, obj, percent, say, select, t, toast, uid, when } from '../ui.js';
import { sourceWord } from '../words.js';
import { enc, folders, folderWord, pick, placeError, reasonWord, secured, SLOW } from './backup-words.js';

const WEEK = 7 * 864e5;

export async function restoreCopy(b, copy) {
  let info;
  try { info = await get(`/api/v1/backups/${enc(b.id)}/copies/${enc(copy.id)}`, { timeout: SLOW }); } catch (e) { toast(placeError(e), 'bad', { ms: 10000 }); return; }
  const missing = (info.missing_users || []).map((p) => p.name).join(', ');
  let source = copy.sources[0];
  let dest = null;
  const to = h('div');
  const draw = () => {
    dest = null;
    if (source === 'users') { to.replaceChildren(h('p.mut', t('bk.restore_users_to'))); return; }
    if (!folders().length) { to.replaceChildren(h('p.st-warn', icon('info'), h('span', t('bk.restore_no_pool'), ' ', h('a.ln', { href: '#/storage' }, t('tree.pools'))))); return; }
    const key = (v) => `${v.pool}/${v.subvolume}`;
    const first = folders().find((v) => key(v) === source) || folders().find((v) => v.subvolume === source.split('/')[1]) || folders()[0];
    dest = select({ options: folders().map((v) => ({ value: key(v), label: folderWord(v) })), value: key(first), testid: 'restore-dest' });
    to.replaceChildren(field({ label: t('bk.restore_to'), control: dest }));
  };
  draw();
  const name = uid('what');
  const done = await secured({
    title: t('bk.restore_q'), testid: 'restore-wizard', wide: true, ok: t('bk.restore'),
    body: [h('p.mut', `${b.name}, ${dateTime(copy.time)}, ${bytes(copy.bytes, { zero: true })}`),
      missing ? h('p.st-warn', { 'data-testid': 'restore-missing' }, icon('info'), h('span', t('bk.restore_missing', { names: missing }), ' ', h('a.ln', { href: '#/people' }, t('tree.people')))) : null,
      h('ul.picks', { role: 'radiogroup', 'aria-label': t('bk.contents') }, copy.sources.map((s) => pick({
        name, value: s, checked: s === source, title: sourceWord(s), sign: obj(s === 'users' ? 'person' : 'folder', 'ok', 'x24'), testid: `restore-${s.replace('/', '-')}`, onChange: () => { source = s; draw(); },
      }))), to, h('p.mut', t('bk.restore_how'))],
    check: () => (source === 'users' ? (missing ? t('bk.need_users', { names: missing }) : '') : dest ? '' : t('bk.restore_no_pool')),
    run: (pw) => {
      const [pool, subvolume] = source === 'users' ? ['', ''] : dest.value.split('/');
      return post('/api/v1/restore/backup', { target: b.id, copy: copy.id, source, pool, subvolume, admin_password: pw }, { label: t('bk.task_restore', { name: b.name }), timeout: SLOW });
    },
  });
  if (!done) return;
  toast(t('bk.restore_started'), 'ok');
  await store.refresh(['backups']);
}

/** What is brought back now and how the last ones ended; nothing when there is nothing to tell. */
export function restores() {
  const fresh = (r) => !r.finished || Date.now() - Date.parse(r.finished) < WEEK;
  const list = (store.data('backups')?.restores || []).filter(fresh).slice(0, 5);
  if (!list.length) return null;
  const word = (r) => (r.state === 'queued' ? t('bk.queued') : r.state === 'running' ? `${t('bk.restoring')}, ${percent(r.percent || 0)}` : r.state === 'failed' || r.error ? reasonWord(r.error) : t('bk.restore_done', { n: num(r.files || 0), where: r.where || '—' }));
  const level = (r) => (r.state === 'failed' || r.error ? 'bad' : r.state === 'running' ? 'busy' : r.state === 'queued' ? 'off' : 'ok');
  return h('ul.b-back', { 'data-testid': 'restores' }, list.map((r) => h('li', obj(r.source === 'users' ? 'person' : 'folder', 'ok', 'x24'),
    h('span', h('b', sourceWord(r.source)), h('small.mut', [r.name, r.finished ? when(r.finished) : ''].filter(Boolean).join(', '))),
    h('div', say(level(r), word(r)), r.state === 'running' ? bar(r.percent || 0) : null, r.details ? h('p.mono', r.details) : null))));
}
