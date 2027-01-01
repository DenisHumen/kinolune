// SPDX-License-Identifier: MPL-2.0
// The tab "Folders" of the library (#/library/folders): where the server looks for films, how a
// search goes, and everything that can be done with one of these folders.
//   folderCount()  how many there are, null while it is not known; comes with the source 'libraryStatus'
//   folderAction() the line of "What you can do"

import { api, del, post } from '../api.js';
import { poolTitle, store } from '../store.js';
import { art, bar, blank, button, confirmDialog, copyButton, dialog, formDialog, h, keepFocus, live, menuButton, num, obj, panel, say, t, tn, toast } from '../ui.js';
import { baseOf, day } from './files-api.js';
import { picks } from './folders.js';
import { ask, MEDIA } from './library-ask.js';
import { addFolder } from './library-folder-add.js';
import { folderHref } from './library-item.js';
import { moveBox, onMove, poolOf, startMove, whyNot } from './library-move.js';
import { mediaError } from './library-parts.js';
import { kinds, kindWord, shown } from './library-places.js';

const libs = () => store.data('libraryStatus')?.libraries || [];
export const folderCount = () => (store.data('libraryStatus') ? libs().length : null);
export const folderAction = () => (store.data('libraryStatus') ? { id: 'folder', label: t('library.folder_add'), hint: libs().length ? t('library.folder_hint') : '', icon: 'folder', testid: 'library-folder', run: addFolder } : null);

const url = (l, more = '') => `${MEDIA}/libraries/${l.id}${more}`;
const GONE = () => ({ 404: t('library.folder_gone') });
const again = () => store.refresh(['libraryStatus', 'libraries']);

/* ---- what can be done with one ---- */

async function check(l) {
  await ask(() => post(url(l, '/scan'), undefined, { label: t('library.task_check', { name: l.name }) }), GONE());
  await again();
}

async function rename(l) {
  const r = await formDialog({
    title: t('library.rename_title', { name: l.name }), testid: 'library-rename', submit: { label: t('common.save') },
    fields: [{ name: 'name', label: t('folder.name'), value: l.name, hint: t('library.rename_hint'), required: true, testid: 'library-name', attrs: { maxLength: 100 } }],
    onSubmit: async (v, { setError }) => {
      const name = v.name.trim();
      if (!name) { setError('name', t('common.required')); return; }
      try { await ask(() => api('PATCH', url(l), { name }, { label: t('library.task_rename', { name: l.name }) }), { ...GONE(), 400: t('library.err_name') }); } catch (e) {
        if (e.status !== 400) throw e;
        setError('name', e.message);
      }
    },
  });
  if (r) { await again(); toast(t('common.saved'), 'ok'); }
}

async function setKind(l) {
  let kind = l.content;
  const yes = await confirmDialog({
    title: t('library.kind_title', { name: l.name }), testid: 'library-kind', ok: t('common.save'),
    extra: h('div.stack.bare', picks({ label: t('library.kind_label'), value: kind, testid: 'library-kinds', options: kinds(), onChange: (v) => { kind = v; } }), h('p.mut', t('library.kind_again'))),
    run: async () => { if (kind !== l.content) await ask(() => api('PATCH', url(l), { content: kind }, { label: t('library.task_kind', { name: l.name }) }), GONE()); },
  });
  if (yes && kind !== l.content) { await again(); toast(t('common.saved'), 'ok'); }
}

async function forget(l) {
  const yes = await confirmDialog({
    title: t('library.forget_title', { name: l.name }), danger: true, ok: t('library.forget'), testid: 'library-forget',
    points: [['folder', t('library.forget_files')], ['movie', t('library.forget_films')], ['refresh', t('library.forget_back')]],
    run: () => ask(() => del(url(l), undefined, { label: t('library.task_forget', { name: l.name }) })).catch((e) => { if (e.status !== 404) throw e; }),
  });
  if (yes) { await again(); toast(t('library.forgotten', { name: l.name }), 'ok'); }
}

export const trouble = (l) => (l.closed_folder ? t('library.folder_closed') : l.last_error || l.closed_disk ? t('library.not_read') : '');
export const canOpen = (l) => Boolean(l.open_command || l.closed_disk);
/** A command of the server opens a folder that is shut to it; nothing of ours runs it by itself. */
export const howToOpen = (l) => dialog({
  title: t('library.open_title', { name: baseOf(l.closed_folder || l.path || '') }), testid: 'library-open',
  buttons: [{ label: t('common.close') }, { label: t('library.check'), kind: 'primary', testid: 'confirm', onClick: async () => { await check(l); return true; } }],
  body: h('div.stack', h('p', l.closed_disk ? t('library.open_disk') : t('library.open_text')),
    l.open_command && !l.closed_disk ? h('div.addr', h('code', l.open_command), copyButton(l.open_command, t('library.open_command'))) : null,
    h('p.mut', t('library.open_then'))),
});

/* ---- the list ---- */

/** What the search does now, and how far it is when the server knows. */
function progress(s) {
  const words = {
    listing: s.files_found ? tn('library.scan_found', s.files_found) : t('library.scanning'),
    analyzing: s.total ? t('library.scan_read', { n: num(s.processed), total: num(s.total) }) : t('library.scanning'),
    recognizing: t('library.scan_names'), finishing: t('library.scan_end'),
  };
  return [h('small', say('busy', words[s.stage] || t('library.scanning'))), s.total ? bar(s.processed / s.total) : null];
}

/** A folder the server looks in: where it lies, how much is there, when it was seen. */
function row(l, scan) {
  const pool = poolOf(l);
  const bad = trouble(l);
  const facts = [pool ? t('folder.in_pool', { pool: poolTitle(pool) }) : '', kindWord(l.content) === l.name ? '' : kindWord(l.content).toLowerCase(), l.files ? tn('library.files_n', l.files) : t('library.no_files'),
    l.last_scan_finished_ms ? t('library.seen_at', { when: day(l.last_scan_finished_ms) }) : t('library.never')].filter(Boolean);
  const fixed = l.managed === 'config' ? t('library.err_config') : undefined;
  const files = bad ? '' : folderHref({ library_id: l.id, kind: 'show' }, '');
  const shut = Boolean(bad) && !scan && canOpen(l);
  const items = () => [
    shut ? { label: t('library.check'), icon: 'refresh', testid: 'do-check', onSelect: () => check(l) } : null,
    files ? { label: t('library.show_files'), icon: 'folder', testid: 'do-files', href: files } : null,
    shut || files ? { separator: true } : null,
    { label: t('library.rename'), icon: 'edit', testid: 'do-rename', why: fixed, onSelect: () => rename(l) },
    { label: t('library.kind'), icon: 'movie', testid: 'do-kind', why: fixed, onSelect: () => setKind(l) },
    whyNot() === '' ? { label: t('library.move'), icon: 'swap', testid: 'do-move', onSelect: () => startMove(l.id) } : null,
    { separator: true },
    { label: t('library.forget_x'), icon: 'delete', danger: true, testid: 'do-forget', why: fixed, onSelect: () => forget(l) },
  ].filter(Boolean);
  return h('li', { 'data-testid': `library-${l.id}`, 'data-key': l.id }, obj('folder', bad ? 'warn' : 'ok', 'x24'),
    h('span', h('b', l.name), h('small', facts.join(', ')), h('small', h('code', shown(l.path))), scan ? progress(scan) : null,
      bad && !scan ? h('small', say('warn', l.closed_folder ? `${bad}: ${shown(l.closed_folder)}` : bad)) : null),
    h('span.two', shut ? button({ label: t('library.open_how'), ariaLabel: t('library.open_title', { name: l.name }), small: true, testid: `library-how-${l.id}`, onClick: () => howToOpen(l) })
      : button({ label: t('library.check'), ariaLabel: t('library.check_x', { name: l.name }), small: true, held: Boolean(scan), testid: `library-check-${l.id}`, onClick: () => check(l) }),
      menuButton({ label: t('common.actions_for', { name: l.name }), iconOnly: true, testid: `library-more-${l.id}`, items })));
}

/** The work that follows a search: names and covers. */
function after(s) {
  return [s.queued_scans ? t('library.scan_next', { n: num(s.queued_scans) }) : '', s.metadata ? t('library.covers', { n: num(s.metadata.done), total: num(s.metadata.total) }) : ''].filter(Boolean).map((x) => h('p', say('busy', x)));
}

export function folders(body, ctx) {
  const list = h('div');
  const draw = () => {
    const now = store.data('libraryStatus')?.scan;
    const next = h('ul.facts.libs', libs().map((l) => row(l, now?.library_id === l.id ? now : null)));
    if (list.firstChild?.isEqualNode(next) || list.querySelector('[aria-expanded="true"]')) return;
    keepFocus(list, () => list.replaceChildren(next));
  };
  onMove(ctx, draw);
  const add = (kind) => button({ label: t('library.folder_add'), icon: 'add', small: !kind, kind, testid: 'library-add-folder', onClick: () => addFolder() });
  body.append(
    moveBox(ctx),
    h('div.part', live(ctx, ['libraryStatus', 'storage'], (s) => {
      if (!libs().length) return blank({ art: art.folder([], 'movie'), title: t('library.none'), text: t('library.none_text'), action: add('primary') });
      draw();
      return panel({ title: t('library.where'), testid: 'library-panel', tools: add() }, list, after(s), h('p.mut', t('library.only_reads')));
    }, { title: t('library.failed'), text: mediaError })),
  );
}
