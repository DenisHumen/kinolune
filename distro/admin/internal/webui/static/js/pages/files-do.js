// SPDX-License-Identifier: MPL-2.0
// What can be done with chosen files: each function asks what it must, does it and tells how it
// ended. They resolve with true when something has changed.

import { ApiError } from '../api.js';
import { button } from '../controls.js';
import { confirmDialog, dialog, formDialog } from '../dialog.js';
import { h } from '../dom.js';
import { bytes, t, tn } from '../i18n.js';
import { icon, obj } from '../icons.js';
import { toast } from '../toast.js';
import { act, baseOf, day, failedWords, fileError, fileUrl, join, list, makeFolder, moment, placeName, placeOf, places, shownAs, versions } from './files-api.js';
import { view } from './files-view.js';

const wordOf = (entries) => (entries.length === 1 ? t('files.quoted', { name: entries[0].name }) : tn('files.things', entries.length));
const pathsOf = (dir, entries) => entries.map((e) => join(dir, e.name));

/** Says what did not work; true when anything did. */
function told(work, ok, undo) {
  if (work.failed.length) toast(failedWords(work.failed), 'bad');
  else if (ok) toast(ok, 'ok', { undo });
  return true;
}

export async function newFolder(place, dir) {
  const r = await formDialog({
    title: t('files.new_folder'), testid: 'new-folder', submit: { label: t('files.create') },
    fields: [{ name: 'name', label: t('files.folder_name'), required: true, testid: 'new-folder-name', attrs: { maxlength: 255 } }],
    onSubmit: async (v, { setError }) => { try { await makeFolder(place, dir, v.name.trim()); } catch (e) { if (e.status === 401) throw e; setError('name', fileError(e)); return false; } return v; },
  });
  return r ? r.name.trim() : null;
}

export async function rename(place, dir, e) {
  const r = await formDialog({
    title: t('files.rename_title', { name: e.name }), testid: 'rename', submit: { label: t('files.rename') },
    fields: [{ name: 'name', label: t('files.new_name'), value: e.name, required: true, testid: 'rename-name', attrs: { maxlength: 255 } }],
    onSubmit: async (v, { setError }) => {
      const name = v.name.trim();
      if (name === e.name) return v;
      const w = await act(place.id, 'move', { paths: [join(dir, e.name)], to: place.id, dir, name }, { name: e.name, word: 'rename' });
      if (w.failed.length) { setError('name', fileError(w.failed[0].error)); return false; }
      return v;
    },
  });
  return r ? r.name.trim() : null;
}

/** To the trash, with a way back; for good where the folder has no trash. */
export async function remove(place, dir, entries) {
  const paths = pathsOf(dir, entries);
  const word = wordOf(entries);
  if (!place.trash) {
    const ok = await confirmDialog({
      title: t('files.delete_title', { what: word }), danger: true, ok: t('files.delete'), testid: 'delete-files',
      points: [['delete', t('files.no_trash')], ['history', place.versions ? t('files.in_versions') : t('files.no_way_back')]],
    });
    if (!ok) return false;
    return told(await act(place.id, 'delete', { paths }, { name: word }), t('files.deleted', { what: word }));
  }
  const back = async () => {
    const w = await act(place.id, 'restore', { paths }, { name: word });
    told(w, t('files.restored', { what: word }));
    window.dispatchEvent(new CustomEvent('files-changed'));
  };
  return told(await act(place.id, 'delete', { paths }, { name: word }), t('files.in_trash', { what: word }), back);
}

export async function restore(place, dir, entries) {
  const word = wordOf(entries);
  return told(await act(place.id, 'restore', { paths: pathsOf(dir, entries) }, { name: word }), t('files.restored', { what: word }));
}
export async function erase(place, dir, entries) {
  const word = entries ? wordOf(entries) : t('files.whole_trash');
  const ok = await confirmDialog({
    title: entries ? t('files.erase_title', { what: word }) : t('files.empty_title'), danger: true, ok: entries ? t('files.erase') : t('files.empty'), testid: 'erase-files',
    points: [['delete', t('files.erase_text')], place.versions ? ['history', t('files.in_versions')] : null],
  });
  return ok ? told(await act(place.id, 'erase', { paths: entries ? pathsOf(dir, entries) : [''] }, { name: word }), t('files.erased')) : false;
}

/* ---- to another folder ---- */

/** Asks where to: folders one inside another, from the places the person may write to. → { place, dir } */
async function askWhere({ title, ok, from, dir, skip }) {
  let at = { place: from, dir };
  const way = h('ol.path');
  const box = h('ul.picks.goes', { 'aria-live': 'polite' });
  const err = h('p.er', { role: 'alert', hidden: true });
  let turn = 0;
  const open = async (place, path, focus = true) => {
    at = { place, dir: path };
    const mine = ++turn;
    err.hidden = true;
    const win = box.closest('dialog');
    const okBtn = win?.querySelector('[data-testid="confirm"]');
    const same = place && place.id === from.id && path === dir;
    if (okBtn) okBtn.disabled = !place || !place.write || same;
    const step = (label, go, last) => h('li', last ? h('span', { 'aria-current': 'true' }, label) : h('button', { type: 'button', onclick: go }, label), last ? null : icon('chevron-right'));
    const parts = path.split('/').filter(Boolean);
    way.replaceChildren(...[step(t('files.places'), () => open(null, ''), !place), place ? step(placeName(place), () => open(place, ''), !parts.length) : null,
      ...parts.map((x, i) => step(x, () => open(place, parts.slice(0, i + 1).join('/')), i === parts.length - 1))].filter(Boolean));
    const line = (label, sign, go, why) => h('li', h('button.act', { type: 'button', 'aria-disabled': why ? 'true' : null, onclick: () => { if (!why) go(); } }, sign, h('span', h('b', label), why ? h('small', why) : null), icon('chevron-right', 'end')));
    if (!place) { box.replaceChildren(...places().map((p) => line(placeName(p), obj('folder', 'ok', 'x24'), () => open(p, ''), p.write ? '' : p.moving ? t('files.moving') : t('files.only_look')))); } else {
      box.setAttribute('aria-busy', 'true');
      try {
        const r = await list(place.id, path);
        if (mine !== turn) return;
        const dirs = r.entries.filter((e) => e.dir && !e.hidden);
        box.replaceChildren(...(dirs.length ? dirs.map((e) => line(e.name, obj('folder', 'ok', 'x24'), () => open(place, join(path, e.name)), place.id === from.id && skip.has(join(path, e.name)) ? t('files.itself') : '')) : [h('li.none.mut', t('files.no_folders'))]));
      } catch (e) {
        if (mine !== turn) return;
        box.replaceChildren();
        err.textContent = fileError(e);
        err.hidden = false;
      } finally { if (mine === turn) box.removeAttribute('aria-busy'); }
    }
    if (focus) box.querySelector('button:not([aria-disabled])')?.focus({ focusVisible: false });
  };
  const add = button({ label: t('files.new_folder'), icon: 'add', small: true, testid: 'where-new', onClick: async () => { if (!at.place?.write) return; const name = await newFolder(at.place.id, at.dir); if (name) await open(at.place, join(at.dir, name)); } });
  const body = h('div.stack', h('nav', { 'aria-label': t('files.path') }, way), box, err, h('div', add));
  const p = dialog({ title, testid: 'where', body, buttons: [{ label: t('common.cancel'), value: null }, { label: ok, kind: 'primary', testid: 'confirm', disabled: true, onClick: () => at }] });
  open(from, dir, false);
  return p;
}

/** Moves or copies; when names are taken there, asks once for all of them. */
export async function move(place, dir, entries, copy = false) {
  const word = wordOf(entries);
  const paths = pathsOf(dir, entries);
  const to = await askWhere({
    title: copy ? t('files.copy_title', { what: word }) : t('files.move_title', { what: word }), ok: copy ? t('files.copy_here') : t('files.move_here'),
    from: placeOf(place.id) || place, dir, skip: new Set(entries.filter((e) => e.dir).map((e) => join(dir, e.name))),
  });
  if (!to) return false;
  const send = (list, taken) => act(place.id, 'move', { paths: list, to: to.place.id, dir: to.dir, copy, taken }, { name: word, word: copy ? 'copy' : 'move' });
  let work = await send(paths);
  const taken = work.failed.filter((f) => f.error === 'exists');
  if (taken.length) {
    const how = await dialog({
      title: taken.length === 1 ? t('files.taken_one', { name: baseOf(taken[0].path) }) : t('files.taken_many', { n: taken.length }), testid: 'taken',
      body: h('p', t('files.taken_text', { where: to.dir ? baseOf(to.dir) : placeName(to.place) })),
      buttons: [{ label: t('common.cancel'), value: null }, { label: t('files.replace'), value: 'replace', testid: 'taken-replace' }, { label: t('files.keep_both'), kind: 'primary', value: 'keep', testid: 'taken-keep' }],
    });
    const rest = work.failed.filter((f) => f.error !== 'exists');
    if (!how) return told({ failed: rest });
    work = await send(taken.map((f) => f.path), how);
    work.failed.push(...rest);
  }
  return told(work, t(copy ? 'files.copied' : 'files.moved', { what: word, where: to.dir ? baseOf(to.dir) : placeName(to.place) }));
}

/* ---- as it was before ---- */

/** Older versions of a file: look, save, bring back. */
export async function past(place, dir, e) {
  const path = join(dir, e.name);
  const box = h('ul.facts.old-list', { 'data-testid': 'file-versions' }, h('li.none.mut', { role: 'status' }, t('common.loading')));
  let changed = false;
  const body = h('div.stack', h('p.mut', t('files.past_text')), box);
  const over = dialog({ title: t('files.past_title', { name: e.name }), testid: 'past', wide: true, body, buttons: [{ label: t('common.close'), kind: 'primary', value: null }] });
  const close = () => body.closest('dialog')?.dispatchEvent(new Event('cancel', { cancelable: true }));
  versions(place.id, path).then((all) => {
    box.replaceChildren(...(all.length ? all.map((v) => h('li', { 'data-key': v.id }, icon('history'), h('span', h('b', moment(v.taken || v.time)), h('small', t('files.past_line', { size: bytes(v.size, { zero: true }), when: day(v.time) }))),
      h('span.go', shownAs(e.name) ? button({ label: t('files.look'), small: true, ariaLabel: `${t('files.look')}: ${moment(v.taken || v.time)}`, onClick: () => view({ place: place.id, dir, entries: [{ ...e, size: v.size }], version: { id: v.id, time: v.taken || v.time } }) }) : null,
        button({ label: t('files.download'), icon: 'download', iconOnly: true, ariaLabel: `${t('files.download')}: ${moment(v.taken || v.time)}`, onClick: () => { location.assign(fileUrl(place.id, path, { version: v.id, download: true })); } }),
        place.write ? button({ label: t('files.bring_back'), small: true, testid: 'revert', ariaLabel: `${t('files.bring_back')}: ${moment(v.taken || v.time)}`, onClick: async () => {
          const ok = await confirmDialog({ title: t('files.revert_title', { name: e.name }), ok: t('files.bring_back'), testid: 'revert-ask', points: [['history', t('files.revert_text', { when: moment(v.taken || v.time) })], ['delete', place.trash ? t('files.revert_kept') : t('files.revert_lost')]] });
          if (!ok) return;
          const w = await act(place.id, 'revert', { paths: [path], version: v.id }, { name: e.name });
          changed = told(w, t('files.reverted', { name: e.name }));
          close();
        } }) : null))) : [h('li.none.mut', t('files.no_past'))]));
  }, (err) => { box.replaceChildren(h('li.none.er', { role: 'alert' }, err instanceof ApiError ? fileError(err) : String(err.message))); });
  await over;
  return changed;
}
