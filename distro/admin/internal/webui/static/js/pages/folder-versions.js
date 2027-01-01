// SPDX-License-Identifier: MPL-2.0
// A shared folder as it was: a day, an hour, its files then, and "Bring back" (DIST-045, DIST-049).
// The versions are those of the whole storage; only the files of this folder are shown.

import { ApiError, get, post } from '../api.js';
import { store } from '../store.js';
import { art, blank, button, bytes, confirmDialog, failed, ghosts, h, icon, keepFocus, linkButton, live, panel, say, t, table, time, toast, tn } from '../ui.js';
import { act, day as dayName, failedWords, glyphOf, join, placeOf } from './files-api.js';
import { saveFolder } from './folders.js';

const enc = encodeURIComponent;
const DAYS = 14;
const nowWord = (e) => ({ same: t('bk.now_same'), changed: t('bk.now_changed'), missing: t('bk.now_missing') })[e.now] || '';
const dayOf = (s) => new Date(s.time).toDateString();

/** Where the versions of a share are: [{ pool, subvolume, dir, place, prefix }]. */
function sourcesOf(s) {
  const all = store.data('snapshots')?.subvolumes || [];
  if (s.folder) return all.filter((v) => v.pool === s.folder.pool && v.subvolume === 'shares').map((v) => ({ v, dir: s.folder.dir, place: s.folder.id, prefix: '' }));
  return all.filter((v) => v.subvolume === 'media').map((v) => ({ v, dir: '', place: 'media', prefix: v.pool }));
}

export function versionsTab(body, ctx, now) {
  let day = '';
  let id = '';
  let pool = '';
  let path = '';
  let seq = 0;
  const strip = h('div.days', { role: 'group', 'aria-label': t('folder.day') });
  const hours = h('div.chips', { role: 'group', 'aria-label': t('folder.hour') });
  const place = h('div');
  const box = h('div.stack', strip, hours, place);

  const source = () => { const all = sourcesOf(now() || {}); return all.find((x) => x.v.pool === pool) || all[0]; };

  async function files(quiet = false) {
    const src = source();
    if (!src || !id) return;
    const mine = ++seq;
    if (!quiet) place.replaceChildren(ghosts(4));
    let r;
    try { r = await get(`/api/v1/snapshots/${enc(src.v.pool)}/${enc(src.v.subvolume)}/${enc(id)}/files?path=${enc(join(src.dir, path))}`); } catch (e) {
      if (mine !== seq || !ctx.alive() || e.status === 401) return;
      // The folder was made after this version.
      place.replaceChildren(e instanceof ApiError && e.status === 404 ? h('p.none.mut', t('folder.not_yet')) : failed({ title: t('folder.past_failed'), text: t('files.safe'), error: e, onRetry: () => files() }));
      return;
    }
    if (mine !== seq || !ctx.alive()) return;
    const parts = path.split('/').filter(Boolean);
    const go = (to) => { path = to; files().then(() => place.querySelector('.path [aria-current]')?.focus()); };
    const step = (label, to, last) => h('li', last ? h('span', { 'aria-current': 'true', tabIndex: -1 }, label) : h('button', { type: 'button', onclick: () => go(to) }, label), last ? null : icon('chevron-right'));
    const entries = r.entries.filter((e) => !e.name.startsWith('.'));
    place.replaceChildren(h('div.stack',
      parts.length ? h('nav', { 'aria-label': t('files.path') }, h('ol.path', step(t('folder.whole'), '', false), parts.map((x, i) => step(x, parts.slice(0, i + 1).join('/'), i === parts.length - 1)))) : null,
      table({
        testid: 'folder-past', label: t('files.title'), rows: entries, key: (e) => e.name, empty: t('files.nothing'), sort: { key: 'name', dir: 'asc' },
        filters: [{ id: 'all', label: t('folder.all_files') }, { id: 'other', label: t('folder.only_changed'), test: (e) => e.now !== 'same' }],
        columns: [
          { key: 'name', label: t('files.name'), sortable: true, value: (e) => `${e.dir ? 0 : 1}${e.name}`, render: (e) => h(e.dir ? 'button.nm' : 'span.nm', e.dir ? { type: 'button', onclick: () => go(join(path, e.name)) } : {}, icon(e.dir ? 'folder' : glyphOf(e), 'o'), h('span', h('b', e.name))) },
          { key: 'now', label: t('folder.now'), status: true, render: (e) => (e.dir && e.now === 'same' ? '—' : say(e.now === 'same' ? 'ok' : 'off', nowWord(e))) },
          { key: 'size', label: t('files.size'), num: true, render: (e) => (e.dir ? '—' : bytes(e.size, { zero: true })) },
        ],
        actions: (e) => (e.now === 'same' ? null : e.dir && e.now !== 'missing' ? null : button({ label: t('files.bring_back'), small: true, testid: 'past-back', ariaLabel: `${t('files.bring_back')}: ${e.name}`, onClick: () => back(src, e) })),
      }), r.truncated ? h('p.mut', t('files.too_many')) : null));
  }

  async function back(src, e) {
    const rel = join(path, e.name);
    const p = placeOf(src.place);
    const own = p?.write && p.versions && !e.dir; // as this person; else the administrator puts a copy beside
    const ok = await confirmDialog({
      title: t('files.revert_title', { name: e.name }), ok: t('files.bring_back'), testid: 'past-ask',
      points: [e.now === 'missing' ? ['folder', t('folder.back_missing')] : own ? ['history', p.trash ? t('files.revert_kept') : t('files.revert_lost')] : ['copy', t('folder.back_beside')]],
    });
    if (!ok) return;
    if (own) {
      const w = await act(src.place, 'revert', { paths: [join(src.prefix, rel)], version: id }, { name: e.name });
      if (w.failed.length) { toast(failedWords(w.failed), 'bad'); return; }
      toast(t('files.reverted', { name: e.name }), 'ok');
    } else {
      const r = await post('/api/v1/restore/file', { pool: src.v.pool, subvolume: src.v.subvolume, snapshot: id, path: join(src.dir, rel), replace: false }, { label: t('files.task_revert', { name: e.name }), timeout: 5 * 60 * 1000 });
      toast(t('bk.file_restored', { path: r.path }), 'ok', { ms: 10000 });
    }
    await files(true);
  }

  function draw() {
    const s = now();
    if (!s) return null;
    if (s.folder && !s.folder.versions) {
      return blank({ art: art.folder([], 'history'), title: t('folder.past_off'), text: t('folder.past_off_text'), action: button({ label: t('folder.past_on'), testid: 'past-on', onClick: () => saveFolder(now().folder, { versions: true }) }) });
    }
    const all = sourcesOf(s);
    const src = source();
    const list = src?.v.snapshots || [];
    if (!list.length) return blank({ art: art.folder([], 'history'), title: t('folder.no_past'), text: src?.v.policy.enabled ? t('folder.no_past_text') : t('folder.no_policy'), action: linkButton({ label: t('folder.to_versions'), href: '#/backups' }) });
    pool = src.v.pool;
    const days = [...new Set(list.map(dayOf))].slice(0, DAYS);
    if (!days.includes(day)) day = days[0];
    const today = list.filter((x) => dayOf(x) === day);
    const was = id;
    if (!today.some((x) => x.id === id)) id = today[0].id;
    keepFocus(box, () => {
      strip.replaceChildren(...days.map((d) => h('button', { type: 'button', 'aria-pressed': String(d === day), 'data-testid': `day-${days.indexOf(d)}`, onclick: () => { day = d; id = ''; draw(); } },
        h('b', d === new Date().toDateString() ? t('folder.today') : dayName(new Date(d))), h('small', tn('bk.versions_n', list.filter((x) => dayOf(x) === d).length)))));
      hours.replaceChildren(...today.map((x) => h('button.chip', { type: 'button', 'aria-pressed': String(x.id === id), 'data-testid': `hour-${x.id}`, onclick: () => { id = x.id; draw(); } }, time(x.time))));
    });
    if (was !== id) files();
    return [all.length > 1 ? h('div.chips', { role: 'group', 'aria-label': t('folder.pool') }, all.map((x) => h('button.chip', { type: 'button', 'aria-pressed': String(x.v.pool === pool), onclick: () => { pool = x.v.pool; id = ''; path = ''; wrap.replaceChildren(...[draw()].flat()); } }, store.data('storage')?.pools?.find((p) => p.name === x.v.pool)?.title || x.v.pool))) : null, box].filter(Boolean);
  }
  const wrap = h('div.stack');
  body.append(panel({ title: t('folder.past_title'), testid: 'folder-versions-panel' }, h('p.mut', t('folder.past_text')),
    live(ctx, ['snapshots', 'sharing'], () => { const next = [draw()].flat().filter(Boolean); if (next.length !== wrap.childElementCount || next.at(-1) !== wrap.lastElementChild) wrap.replaceChildren(...next); return wrap; }, { title: t('folder.past_failed'), text: t('files.safe') })));
}
