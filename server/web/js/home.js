// SPDX-License-Identifier: MPL-2.0
// After the first run: sign-in and one page with the folders, the devices and the people.

import * as api from './api.js';
import { countSection } from './count.js';
import { nightSection } from './night.js';
import { createLibrary, howToOpen, kindSelect, picker } from './folders.js';
import { t, tn } from './i18n.js';
import { joinSection } from './join.js';
import { linkPanel, scanPanel } from './link.js';
import { trashSection } from './trash.js';
import { twitchSection } from './twitch.js';
import { act, el, errorLine, field, passwordField, show } from './ui.js';

export function signIn(info, done) {
  const error = errorLine();
  const name = field(t('account.name'), { name: 'name', autocomplete: 'username', required: true, autofocus: true });
  const password = passwordField(t('account.password'), 'current-password');
  const submit = el('button', { class: 'primary', type: 'submit' }, t('signin.go'));
  show({ server: info.name, title: t('signin.title'), text: t('signin.text') },
    el('form', { class: 'panel', onsubmit: (e) => {
      e.preventDefault();
      act(submit, error, async () => {
        await api.signIn(name.input.value.trim(), password.input.value);
        if (!(await api.me()).user || (await api.me()).scope !== 'admin') {
          await api.signOut();
          throw Object.assign(new Error('member'), { text: t('signin.member') });
        }
        done();
      }, { 401: t('signin.wrong') });
    } }, name.node, password.node, error, el('div', { class: 'actions' }, submit)));
}

function foldersSection() {
  const error = errorLine();
  const list = el('ul', { class: 'list' });
  const place = el('div', {});
  const unguarded = el('p', { class: 'small error', hidden: true, 'data-test': 'may-change' }, t('home.maychange'));
  const add = el('button', { type: 'button', 'data-test': 'add-folder' }, t('home.addfolder'));
  const again = el('button', { type: 'button', class: 'text' }, t('home.rescan'));
  let known = '';
  let current = [];
  const scan = scanPanel((s) => {
    current = s.libraries;
    const key = JSON.stringify(s.libraries.map((l) => [l.id, l.name, l.files, l.closed_folders, l.closed_folder, l.open_command]).concat([s.may_change_files]));
    if (key === known) return;
    known = key;
    unguarded.hidden = !s.may_change_files;
    list.replaceChildren(...s.libraries.map((l) => {
      const remove = el('button', { type: 'button', class: 'text' }, t('remove'));
      remove.addEventListener('click', () => {
        if (window.confirm(t('home.removefolder', { name: l.name }))) act(remove, error, () => api.removeLibrary(l.id));
      });
      return el('li', { class: 'row', 'data-library': l.name }, el('div', { class: 'grow' }, l.name,
        el('p', { class: 'small muted' }, `${l.real_path ? `${l.path} (${t('folders.real', { path: l.real_path })})` : l.path} · ${l.closed_folders && !l.files ? t('library.closed') : tn('scan.files', l.files)}`),
        l.closed_folders ? el('p', { class: 'small error', 'data-test': 'library-closed' }, t('library.closed.text', { path: l.closed_folder }),
          l.closed_folders > 1 ? ` ${t('library.closed.more', { n: l.closed_folders })}` : null) : null,
        ...howToOpen(l.open_command, l.closed_disk)), l.managed === 'config' ? null : remove);
    }));
  }, false);
  add.addEventListener('click', () => {
    add.hidden = true;
    let chosen = null;
    const save = el('button', { type: 'button', class: 'primary', 'data-test': 'save-folder', hidden: true }, t('home.savefolder'));
    const kind = el('div', { class: 'row' });
    const close = () => { place.replaceChildren(); add.hidden = false; };
    const browser = picker({
      taken: (path) => chosen?.path === path || current.some((l) => l.path === path),
      add: (f) => {
        chosen = f;
        save.hidden = false;
        kind.replaceChildren(el('div', { class: 'grow' }, f.name, el('p', { class: 'small muted' }, f.path)), kindSelect(f.content, (v) => { f.content = v; }));
      },
    });
    save.addEventListener('click', () => act(save, error, async () => {
      await createLibrary(chosen, current.map((l) => l.name));
      close();
    }, { 409: t('folders.overlap'), 403: t('folders.unreadable'), 404: t('folders.gone') }));
    place.replaceChildren(browser.node, kind, el('div', { class: 'actions' }, save, el('button', { type: 'button', class: 'text', onclick: close }, t('cancel'))));
  });
  again.addEventListener('click', () => act(again, error, () => api.rescan()));
  return [el('h2', {}, t('home.folders')), scan, el('section', { class: 'panel' }, unguarded, list, place, error, el('div', { class: 'actions' }, add, again))];
}

function peopleSection(me) {
  const error = errorLine();
  const list = el('ul', { class: 'list' });
  const load = async () => {
    const { users } = await api.users();
    list.replaceChildren(...users.map((u) => {
      const place = el('div', {});
      const change = el('button', { type: 'button', class: 'text', onclick: () => {
        const p = passwordField(t('people.newpassword'), 'new-password');
        const save = el('button', { type: 'submit', class: 'primary' }, t('people.savepassword'));
        place.replaceChildren(el('form', { class: 'head', onsubmit: (e) => {
          e.preventDefault();
          act(save, error, async () => { await api.setPassword(u.id, p.input.value); place.replaceChildren(); }, { 400: t('account.invalid') });
        } }, p.node, save));
        p.input.focus();
      } }, t('people.password'));
      const remove = u.id === me.id ? null : el('button', { type: 'button', class: 'text' }, t('remove'));
      remove?.addEventListener('click', () => {
        if (window.confirm(t('people.remove', { name: u.name }))) act(remove, error, async () => { await api.removeUser(u.id); await load(); });
      });
      return el('li', { 'data-user': u.name }, el('div', { class: 'row' }, el('div', { class: 'grow' }, u.name,
        el('p', { class: 'small muted' }, u.role === 'admin' ? t('people.owner') : t('people.member'))), change, remove), place);
    }));
  };
  const name = field(t('account.name'), { name: 'person', autocomplete: 'off', required: true, maxlength: 64 });
  const password = passwordField(t('account.password'), 'new-password');
  const submit = el('button', { type: 'submit', class: 'primary' }, t('people.add'));
  const form = el('form', { class: 'head', hidden: true, onsubmit: (e) => {
    e.preventDefault();
    act(submit, error, async () => {
      await api.addUser(name.input.value.trim(), password.input.value);
      form.reset();
      form.hidden = true;
      open.hidden = false;
      await load();
    }, { 409: t('people.exists'), 400: t('account.invalid') });
  } }, name.node, password.node, submit);
  const open = el('button', { type: 'button', 'data-test': 'add-person', onclick: () => { form.hidden = false; open.hidden = true; name.input.focus(); } }, t('people.add'));
  load().catch((e) => console.error(e));
  return [el('h2', {}, t('people.title')), el('section', { class: 'panel' }, el('p', { class: 'muted small' }, t('people.text')), list, form, error, el('div', { class: 'actions' }, open))];
}

export async function home(info, signedOut) {
  const { user } = await api.me();
  const count = el('div', {});
  const night = el('div', {});
  show({ server: info.name, wide: true, title: t('home.title'), text: t('home.text') },
    joinSection(),
    foldersSection(),
    trashSection(),
    el('h2', {}, t('home.devices')), linkPanel(null),
    peopleSection(user),
    twitchSection(),
    night,
    count,
    el('div', { class: 'row small muted' }, el('span', { class: 'grow' }, t('home.version', { version: info.version })),
      el('button', { type: 'button', class: 'text', 'data-test': 'sign-out', onclick: async () => { await api.signOut(); signedOut(); } }, t('home.signout'))));
  await nightSection(night);
  await countSection(count);
}
