// SPDX-License-Identifier: MPL-2.0
// The window "Add a folder" of the library: one folder inside another, as the media server sees
// them, then a name and what is in it. Nothing is moved or changed in the folder itself.

import { get, post } from '../api.js';
import { store } from '../store.js';
import { button, copyButton, dialog, field, h, icon, obj, t, toast } from '../ui.js';
import { seg } from './folders.js';
import { ask, MEDIA } from './library-ask.js';
import { kinds, poolAt, title, TOP } from './library-places.js';

const musical = (name) => /music|musik|музык|музик/i.test(name);
const libs = () => store.data('libraryStatus')?.libraries || [];
const inside = (a, b) => a === b || a.startsWith(b === '/' ? b : `${b}/`);

/** Why this folder cannot be added; '' when it can. The server would refuse it as well. */
function taken(path, real) {
  for (const l of libs()) {
    for (const [mine, theirs] of [[path, l.path], [real, l.real_path]]) {
      if (!mine || !theirs) continue;
      if (inside(mine, theirs)) return t('library.folder_taken', { name: l.name });
      if (inside(theirs, mine)) return t('library.folder_holds', { name: l.name });
    }
  }
  return '';
}

export async function addFolder() {
  let here = null; // the folder on the screen: { path, parent, folders, … }, null in the list of places
  let roots = [];
  let turn = 0;
  let named = false; // the person wrote a name of their own
  let kind = 'video';
  const way = h('ol.path');
  const list = h('ul.picks.goes');
  const note = h('p.mut', { role: 'status' });
  const err = h('p.er', { role: 'alert', hidden: true });
  const shut = h('div.stack');
  const name = h('input', { autocomplete: 'off', spellcheck: 'false', maxLength: 100, 'data-testid': 'folder-name', oninput: () => { named = true; ready(); } });
  const what = h('div.field', h('span.cap', { 'aria-hidden': 'true' }, t('library.kind_label')));
  const about = h('div.stack', field({ label: t('library.folder_name'), control: name }), what);
  const fault = (e) => { err.textContent = e ? e.message : ''; err.hidden = !e; };
  const why = () => (!here || here.path === '/' ? t('library.folder_choose') : taken(here.path, here.real_path));
  const ready = () => { const b = list.closest('dialog')?.querySelector('[data-testid="confirm"]'); if (b) b.disabled = Boolean(why()) || !name.value.trim(); };

  const line = (f) => h('li', h('button.act', { type: 'button', onclick: () => (f.closed ? closed(f) : open(f.path)) },
    poolAt(f.path) ? obj('pool', 'ok', 'x24') : obj('folder', f.closed ? 'off' : 'ok', 'x24'),
    h('span', h('b', title(f.path) || f.name), f.closed ? h('small', t('library.folder_closed')) : poolAt(f.path) ? h('small', t('library.in_pool')) : libs().some((l) => l.path && inside(f.path, l.path)) ? h('small', t('library.folder_in')) : null),
    icon('chevron-right', 'end')));
  const step = (label, go) => h('li', go ? h('button', { type: 'button', onclick: go }, label) : h('span', { 'aria-current': 'true' }, label), go ? icon('chevron-right') : null);

  function crumbs() {
    const top = roots.length > 1 ? [step(t('library.places'), here ? () => places() : null)] : [];
    if (!here) return top;
    const root = roots.map((r) => r.path).filter((r) => inside(here.path, r)).sort((a, b) => b.length - a.length)[0] || here.path;
    const rest = here.path.slice(root.length).split('/').filter(Boolean);
    const paths = [root, ...rest.map((_, i) => `${root === '/' ? '' : root}/${rest.slice(0, i + 1).join('/')}`)];
    return [...top, ...paths.map((p, i) => step(p === root && root !== TOP ? root : title(p), i < paths.length - 1 ? () => open(p) : null))];
  }
  function fill(items, empty, focus) {
    way.replaceChildren(...crumbs());
    list.replaceChildren(...(items.length ? items.map(line) : [h('li.none.mut', empty)]));
    list.scrollTop = 0;
    shut.replaceChildren();
    const no = why();
    note.textContent = no || (here?.truncated ? t('library.folder_many') : '');
    about.hidden = Boolean(no);
    if (!no && !named) {
      name.value = title(here.path);
      kind = musical(name.value) ? 'music' : 'video';
      what.replaceChildren(what.firstChild, seg({ label: t('library.kind_label'), options: kinds().map((k) => [k.value, k.label]), value: kind, onChange: (v) => { kind = v; }, testid: 'folder-kind' }));
    }
    ready();
    if (focus) (list.querySelector('button') || way.querySelector('button'))?.focus({ focusVisible: false });
  }
  const places = (focus = true) => { turn++; here = null; fault(null); fill(roots, t('library.no_places'), focus); };
  /** What the server may not read: how to let it in, and once more. */
  function closed(f) {
    fault(null);
    shut.replaceChildren(h('p', f.closed_disk ? t('library.open_disk') : t('library.open_text')),
      f.open_command && !f.closed_disk ? h('div.addr', h('code', f.open_command), copyButton(f.open_command, t('library.open_command'))) : null,
      h('div', button({ label: t('common.retry'), icon: 'refresh', small: true, onClick: () => open(f.path) })));
    shut.querySelector('button')?.focus();
  }
  async function open(path, focus = true) {
    const mine = ++turn;
    fault(null);
    list.setAttribute('aria-busy', 'true');
    try {
      const got = await ask(() => get(`${MEDIA}/folders?path=${encodeURIComponent(path)}`), { 403: t('library.folder_closed'), 404: t('library.folder_away') });
      if (mine !== turn) return;
      here = got;
      fill(got.folders, t('files.no_folders'), focus);
    } catch (e) { if (mine === turn) fault(e); } finally { if (mine === turn) list.removeAttribute('aria-busy'); }
  }
  async function first() {
    fault(null);
    try {
      roots = (await ask(() => get(`${MEDIA}/folders/roots`))).roots;
      // This system has one place for films; another computer may have several.
      if (roots.length === 1 && !roots[0].closed) await open(roots[0].path, false); else places(false);
    } catch (e) { fault(e); note.textContent = ''; }
  }

  about.hidden = true;
  const p = dialog({
    title: store.data('libraryStatus')?.libraries.length ? t('library.folder_title') : t('library.folder_title_first'), testid: 'library-folder-add',
    body: h('div.stack', h('p.mut', t('library.folder_lead')), h('nav', { 'aria-label': t('files.path') }, way), list, note, shut, about, err),
    buttons: [{ label: t('common.cancel'), value: null }, {
      label: t('library.folder_ok'), kind: 'primary', testid: 'confirm', disabled: true,
      onClick: async () => {
        if (why() || !name.value.trim()) return false;
        try {
          await ask(() => post(`${MEDIA}/libraries`, { name: name.value.trim(), path: here.path, content: kind }, { label: t('library.task_add', { name: name.value.trim() }) }),
            { 400: t('library.err_name'), 403: t('library.folder_closed'), 404: t('library.folder_away'), 409: t('library.err_overlap') });
        } catch (e) { fault(e); return false; }
        return true;
      },
    }],
  });
  first();
  if (!await p) return;
  await store.refresh(['libraryStatus', 'libraries']);
  toast(t('library.folder_added', { name: name.value.trim() }), 'ok');
}
