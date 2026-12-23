// SPDX-License-Identifier: MPL-2.0
// The first run: your account, your folders, your devices.

import * as api from './api.js';
import { installCount } from './count.js';
import { createLibrary, kindSelect, picker } from './folders.js';
import { t } from './i18n.js';
import { linkPanel, scanPanel } from './link.js';
import { act, el, errorLine, errorText, field, passwordField, show } from './ui.js';

const STEP = 'kinolune.step';
export const unfinished = () => sessionStorage.getItem(STEP);

/** Groups of four, as the code is printed. */
function groupCode(input) {
  const clean = input.value.toUpperCase().replace(/[^A-Z0-9]/g, '').slice(0, 16);
  input.value = clean.match(/.{1,4}/g)?.join('-') ?? '';
}

export function account(info, done) {
  const error = errorLine();
  const code = info.code_required ? field(t('account.code'), { class: 'code', name: 'code', autocomplete: 'off', autocapitalize: 'characters', spellcheck: 'false', placeholder: 'XXXX-XXXX-XXXX-XXXX', required: true, autofocus: true }) : null;
  code?.input.addEventListener('input', () => groupCode(code.input));
  const name = field(t('account.name'), { name: 'name', autocomplete: 'username', required: true, maxlength: 64, autofocus: !code });
  const password = passwordField(t('account.password'), 'new-password');
  const submit = el('button', { class: 'primary', type: 'submit' }, t('next'));
  show({ server: info.name, step: 1, title: t('account.title'), text: t('account.text') },
    el('form', { class: 'panel', onsubmit: (e) => {
      e.preventDefault();
      act(submit, error, async () => {
        await api.setup(name.input.value.trim(), password.input.value, code?.input.value);
        sessionStorage.setItem(STEP, 'folders');
        folders(info, done);
      }, { 403: t('account.badcode'), 409: t('account.taken'), 400: t('account.invalid') });
    } },
    code ? el('div', { class: 'head' }, code.node, el('p', { class: 'small muted' }, t('account.code.text')),
      el('details', { class: 'small muted' }, el('summary', {}, t('account.code.where')),
        el('p', {}, t('account.code.docker')),
        el('code', { class: 'mono' }, 'docker exec kinolune-server cat /var/lib/kinolune-server/setup-code.txt'),
        el('p', {}, t('account.code.linux')),
        el('code', { class: 'mono' }, 'sudo cat /var/lib/kinolune-server/setup-code.txt'))) : null,
    name.node, password.node, el('p', { class: 'small muted' }, t('account.local')), error,
    el('div', { class: 'actions' }, submit)));
}

export function folders(info, done) {
  const chosen = [];
  const error = errorLine();
  const list = el('ul', { class: 'list' });
  const next = el('button', { class: 'primary', type: 'button', 'data-test': 'finish-folders' }, t('folders.next'));
  const later = el('button', { class: 'text', type: 'button', onclick: () => { forward(); } }, t('folders.later'));
  const browser = picker({
    taken: (path) => chosen.some((c) => c.path === path),
    add: (f) => { chosen.push(f); render(); },
  });
  const panel = el('section', { class: 'panel', 'aria-label': t('folders.chosenlist') }, list);

  function forward() {
    sessionStorage.setItem(STEP, 'app');
    devices(info, done);
  }
  function render() {
    panel.hidden = chosen.length === 0;
    next.disabled = chosen.length === 0;
    // One loud button at a time: first add a folder, then go on.
    next.classList.toggle('primary', chosen.length > 0);
    browser.quiet(chosen.length > 0);
    list.replaceChildren(...chosen.map((c) => el('li', { 'data-chosen': c.path },
      el('div', { class: 'row' }, el('div', { class: 'grow' }, c.name, el('p', { class: 'small muted' }, c.path)),
        kindSelect(c.content, (v) => { c.content = v; }),
        el('button', { type: 'button', class: 'text', onclick: () => {
          chosen.splice(chosen.indexOf(c), 1);
          render();
          browser.refresh();
        } }, t('remove'))),
      c.error ? el('p', { class: 'error small' }, c.error) : null)));
  }
  next.addEventListener('click', () => act(next, error, async () => {
    const names = (await api.libraries()).libraries.map((l) => l.name);
    for (const c of [...chosen]) {
      try {
        await createLibrary(c, names);
        chosen.splice(chosen.indexOf(c), 1);
      } catch (e) {
        c.error = errorText(e, { 409: t('folders.overlap'), 403: t('folders.unreadable'), 404: t('folders.gone') });
      }
    }
    render();
    if (chosen.length === 0) forward();
  }).then(() => { next.disabled = chosen.length === 0; }));

  show({ server: info.name, step: 2, title: t('folders.title'), text: t('folders.text') },
    browser.node, panel, error, el('div', { class: 'actions' }, next, later));
  render();
}

export async function devices(info, done) {
  const user = (await api.me()).user?.name;
  const count = await installCount();
  const error = errorLine();
  show({ server: info.name, step: 3, title: t('link.title'), text: t('link.text') },
    linkPanel(user), scanPanel(), count?.node, error,
    el('div', { class: 'actions' }, el('button', { class: 'primary', type: 'button', 'data-test': 'finish', onclick: (e) => act(e.currentTarget, error, async () => {
      await count?.save();
      sessionStorage.removeItem(STEP);
      done();
    }) }, t('finish'))));
}
