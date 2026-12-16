// SPDX-License-Identifier: MPL-2.0
// Picking media folders on the server's disks.

import * as api from './api.js';
import { t } from './i18n.js';
import { el, errorText, folderIcon } from './ui.js';

// Folders of the system at the top of a Linux disk: nobody keeps films there.
const SYSTEM = new Set(['bin', 'boot', 'dev', 'etc', 'lib', 'lib32', 'lib64', 'libx32', 'lost+found', 'proc', 'root', 'run', 'sbin', 'snap', 'sys', 'tmp', 'usr', 'var', 'cdrom']);

const leaf = (path) => path.split(/[/\\]/).filter(Boolean).pop() ?? path;
const musical = (name) => /music|musik|музык|музик/i.test(name);

/** What a folder holds, in words. */
const KINDS = () => [['video', t('kind.video')], ['music', t('kind.music')], ['personal', t('kind.personal')]];

const quote = (path) => `'${path.replaceAll("'", "'\\''")}'`;

/**
 * The folder browser. `taken(path)` tells whether a folder is chosen already,
 * `add(folder)` gets `{ path, name, content }`.
 */
export function picker({ taken, add }) {
  let shortcuts = [];
  let account = null;
  const list = el('div', { class: 'picker' });
  const where = el('p', { class: 'grow small muted', 'data-test': 'where' });
  const up = el('button', { type: 'button', class: 'text', 'data-test': 'up' }, t('folders.up'));
  const choose = el('button', { type: 'button', class: 'primary', 'data-test': 'choose' }, t('folders.choose'));
  const node = el('section', { class: 'panel', 'aria-label': t('folders.browse') },
    el('div', { class: 'row' }, where, up), list, el('div', { class: 'actions' }, choose));

  const entry = (f, hint) => el('button', { type: 'button', class: 'folder', 'data-path': f.path, onclick: () => open(f.path) },
    folderIcon(), el('span', { class: 'grow' }, f.name, hint ? el('span', { class: 'muted' }, ` ${hint}`) : null));

  function fill(rows, empty) {
    list.replaceChildren(...(rows.length ? rows : [el('p', { class: 'muted' }, empty)]));
    list.scrollTop = 0;
  }

  async function top() {
    up.hidden = true;
    choose.hidden = true;
    where.textContent = t('folders.where');
    try {
      const answer = await api.roots();
      shortcuts = answer.roots;
      account = answer.account ?? null;
      fill(shortcuts.map((r) => (r.path === '/' ? entry({ path: '/', name: t('folders.disk') }) : entry(r, leaf(r.path) === r.path ? '' : r.path))), t('folders.noroots'));
    } catch (e) {
      fill([el('p', { class: 'error' }, errorText(e))]);
    }
  }

  function refused(path, e) {
    fill([
      el('p', { class: 'error' }, e.status === 403 ? t('folders.unreadable') : errorText(e, { 404: t('folders.gone') })),
      e.status === 403 && account ? el('p', { class: 'small muted' }, t('folders.allow')) : null,
      e.status === 403 && account ? el('code', { class: 'mono' }, `sudo setfacl -m u:${account}:rx ${quote(path)}`) : null,
    ].filter(Boolean));
  }

  async function open(path) {
    where.textContent = path;
    up.hidden = false;
    try {
      const got = await api.folders(path);
      const parent = shortcuts.some((r) => r.path === got.path) && got.path !== '/' ? null : got.parent;
      where.textContent = got.path;
      up.onclick = () => (parent ? open(parent) : top());
      choose.hidden = got.path === '/';
      choose.disabled = taken(got.path);
      choose.textContent = choose.disabled ? t('folders.chosen') : t('folders.add', { name: leaf(got.path) });
      choose.onclick = () => {
        const name = leaf(got.path);
        add({ path: got.path, name, content: musical(name) ? 'music' : 'video' });
        choose.disabled = true;
        choose.textContent = t('folders.chosen');
      };
      const shown = got.path === '/' ? got.folders.filter((f) => !SYSTEM.has(f.name)) : got.folders;
      fill(shown.map((f) => entry(f)), t('folders.nofolders'));
    } catch (e) {
      up.onclick = top;
      choose.hidden = true;
      refused(path, e);
    }
  }

  top();
  return { node, refresh: top, quiet: (on) => choose.classList.toggle('primary', !on) };
}

/** The select of what a folder holds. */
export const kindSelect = (value, onchange) => {
  const s = el('select', { 'aria-label': t('kind.label'), onchange: () => onchange(s.value) },
    KINDS().map(([v, label]) => el('option', { value: v }, label)));
  s.value = value;
  return s;
};

/** Creates a library of `folder`; a name in use gets the folder above added. */
export function createLibrary(folder, names) {
  let name = folder.name;
  if (names.includes(name)) {
    const parts = folder.path.split(/[/\\]/).filter(Boolean);
    name = `${name} (${parts[parts.length - 2] ?? names.length + 1})`;
  }
  names.push(name);
  return api.addLibrary(name, folder.path, folder.content);
}
