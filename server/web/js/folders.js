// SPDX-License-Identifier: MPL-2.0
// Picking media folders on the server's disks.

import * as api from './api.js';
import { t } from './i18n.js';
import { el, errorText, folderIcon, lockIcon } from './ui.js';

const leaf = (path) => path.split(/[/\\]/).filter(Boolean).pop() ?? path;
const musical = (name) => /music|musik|музык|музик/i.test(name);

/** What a folder holds, in words. */
const KINDS = () => [['video', t('kind.video')], ['music', t('kind.music')], ['personal', t('kind.personal')]];

/** What opens a closed folder: a command, or the disk connected another way. */
export const howToOpen = (command, disk = false) => {
  if (disk) return [el('p', { class: 'small muted', 'data-test': 'open-disk' }, t('folders.disk.closed'))];
  return command
    ? [el('p', { class: 'small muted' }, t('folders.allow')), el('code', { class: 'mono', 'data-test': 'open-command' }, command),
      command.includes('setfacl') ? el('p', { class: 'small muted' }, t('folders.allow.acl')) : null].filter(Boolean)
    : [];
};

/** A container that was given no folder sees none of the computer. */
const noFolders = () => [
  el('p', {}, t('folders.container')),
  el('p', { class: 'small muted' }, t('folders.container.compose')),
  el('code', { class: 'mono', 'data-test': 'compose-command' }, 'curl -fsSLO https://raw.githubusercontent.com/DenisHumen/kinolune/main/packaging/server/docker/compose.yaml && docker compose up -d'),
  el('p', { class: 'small muted' }, t('folders.container.run')),
  el('code', { class: 'mono', 'data-test': 'volume-option' }, `-v ${t('folders.example')}:${t('folders.example')}:ro`),
];

/**
 * The folder browser. `taken(path)` tells whether a folder is chosen already,
 * `add(folder)` gets `{ path, name, content }`.
 */
export function picker({ taken, add }) {
  let shortcuts = [];
  /** The folder on the screen, null at the first step. */
  let here = null;
  const list = el('div', { class: 'picker' });
  const where = el('p', { class: 'grow small muted', 'data-test': 'where' });
  const up = el('button', { type: 'button', class: 'text', 'data-test': 'up' }, t('folders.up'));
  const choose = el('button', { type: 'button', class: 'primary', 'data-test': 'choose' }, t('folders.choose'));
  const missing = el('div', { 'data-test': 'missing' });
  // On the page all the time: a screen reader says what appears in it.
  const why = el('p', { class: 'error', role: 'status', 'data-test': 'closed' });
  const node = el('section', { class: 'panel', 'aria-label': t('folders.browse') },
    el('div', { class: 'row' }, where, up), why, list, missing, el('div', { class: 'actions' }, choose));

  const entry = (f, hint) => el('button', { type: 'button', class: 'folder', 'data-path': f.path, 'data-closed': f.closed ? '' : null, onclick: () => (f.closed ? closed(f) : open(f.path)) },
    f.closed ? lockIcon() : folderIcon(), el('span', { class: 'grow' }, f.name,
      hint ? el('span', { class: 'muted' }, ` ${hint}`) : null,
      f.closed ? el('span', { class: 'muted' }, ` ${t('folders.closed')}`) : null));

  // The button that was pressed goes away with its list: whoever has no mouse
  // goes on from `next` (or the first row) instead of the top of the page.
  // «Up» stays, but the way goes on from the folder that was left.
  function fill(rows, empty, next = null) {
    const inside = node.contains(document.activeElement);
    queueMicrotask(() => {
      if (!inside) return;
      const row = next && [...list.querySelectorAll('button')].find((b) => b.dataset.path === next || b.dataset.test === next);
      if (!row && node.contains(document.activeElement)) return;
      (row ?? list.querySelector('button') ?? up).focus();
    });
    why.textContent = '';
    list.replaceChildren(...(rows.length ? rows : [el('p', { class: 'muted' }, empty)]));
    list.scrollTop = 0;
  }

  async function top(from = null) {
    here = null;
    up.hidden = true;
    choose.hidden = true;
    where.textContent = t('folders.where');
    try {
      const answer = await api.roots();
      shortcuts = answer.roots;
      // The end of the command that installed the server; without one there
      // is nothing to run again.
      const lost = answer.not_there ?? [];
      missing.replaceChildren(...(lost.length ? [
        el('p', { class: 'error small', 'data-test': 'not-there' }, t(answer.container ? 'folders.notthere.container' : 'folders.notthere', { paths: lost.join(', ') })),
      ] : []), ...(answer.install_command ? [
        el('p', { class: 'small muted' }, answer.limited ? t('folders.missing.limited') : t('folders.missing')),
        el('code', { class: 'mono', 'data-test': 'install-command' }, `${answer.install_command} --whole-computer${answer.limited ? '' : ` --media ${t('folders.example')}`}`),
      ] : []));
      // A name with a mistake is the reason then, not a container without folders.
      if (!shortcuts.length && answer.container && !lost.length) { list.replaceChildren(...noFolders()); return; }
      fill(shortcuts.map((r) => (r.path === '/' ? entry({ ...r, name: t('folders.disk') }) : entry(r, r.real_path ? `${r.path} · ${t('folders.real', { path: r.real_path })}` : leaf(r.path) === r.path ? '' : r.path))), lost.length ? '' : t('folders.noroots'), from);
    } catch (e) {
      fill([el('p', { class: 'error' }, errorText(e))]);
    }
  }

  /** A folder the server may not read: what to do, and once more. */
  function closed(f) {
    where.textContent = f.path;
    choose.hidden = true;
    up.onclick = () => (here ? open(here, null, f.path) : top(f.path));
    up.hidden = false;
    fill([
      ...howToOpen(f.open_command, f.closed_disk),
      el('p', {}, el('button', { type: 'button', class: 'text', 'data-test': 'again', onclick: () => open(f.path, f) }, t('retry'))),
    ], '', 'again');
    why.textContent = t('folders.unreadable');
  }

  async function open(path, was = null, from = null) {
    where.textContent = path;
    up.hidden = false;
    try {
      const got = await api.folders(path);
      here = got.path;
      const parent = shortcuts.some((r) => r.path === got.path) && got.path !== '/' ? null : got.parent;
      where.textContent = got.real_path ? `${got.path} · ${t('folders.real', { path: got.real_path })}` : got.path;
      up.onclick = () => (parent ? open(parent, null, got.path) : top(got.path));
      choose.hidden = got.path === '/';
      choose.disabled = taken(got.path);
      choose.textContent = choose.disabled ? t('folders.chosen') : t('folders.add', { name: leaf(got.path) });
      choose.onclick = () => {
        const name = leaf(got.path);
        add({ path: got.path, name, content: musical(name) ? 'music' : 'video' });
        choose.disabled = true;
        choose.textContent = t('folders.chosen');
      };
      fill(got.folders.map((f) => entry(f)), t('folders.nofolders'), from);
    } catch (e) {
      up.onclick = () => top();
      choose.hidden = true;
      if (e.status === 403) closed(was ?? { path, open_command: null });
      else fill([el('p', { class: 'error' }, errorText(e, { 404: t('folders.gone') }))]);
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
