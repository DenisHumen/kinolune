// SPDX-License-Identifier: MPL-2.0
// Who may open what (DIST-075): the rights of one person in every folder at once.

import { put } from '../api.js';
import { store } from '../store.js';
import { art, fail, h, icon, t, toast, uid } from '../ui.js';

export const MAY = ['none', 'read', 'write'];
export const mayWord = (v) => ({ none: t('may.none'), read: t('may.read'), write: t('may.write') })[v];
export const nameOf = (u) => u.full_name || u.name;
/** The folders whose rights can be set: those people made. Media and the own folders are open to everybody here. */
export const folders = () => (store.data('sharing')?.shares || []).map((s) => s.folder).filter(Boolean);
export const mayOf = (f, u) => (u.nas ? f.people?.[u.name] ?? f.everyone : 'none');
/** What the server is told: the same as for everybody is no setting of its own. */
const told = (f, v) => (v === f.everyone ? '' : v);

let line = Promise.resolve();
/** Gives u the rights { id: 'none'|'read'|'write' }, in one request; changes go one after another. */
export function setMay(u, want) {
  const run = line.then(async () => {
    await store.refresh(['sharing']);
    const list = folders().filter((f) => want[f.id] && !f.move_to && mayOf(f, u) !== want[f.id]);
    if (!list.length) return;
    const was = Object.fromEntries(list.map((f) => [f.id, mayOf(f, u)]));
    await put(`/api/v1/users/${encodeURIComponent(u.name)}/folders`, { folders: Object.fromEntries(list.map((f) => [f.id, told(f, want[f.id])])) },
      { label: list.length > 1 ? t('people.task_all', { name: nameOf(u) }) : t('people.task_may', { name: nameOf(u), folder: list[0].name }), timeout: 5 * 60 * 1000 });
    const may = mayWord(want[list[0].id]);
    toast(list.length > 1 ? t('people.all_saved', { name: nameOf(u), may }) : t('people.may_saved', { name: nameOf(u), folder: list[0].name, may }), 'ok', { undo: () => setMay(u, was) });
  });
  line = run.catch(() => {});
  return run.catch(fail).then(() => store.refresh(['sharing']));
}

/** The small choice in a cell of the list of people. */
export function maySelect(f, u) {
  const now = mayOf(f, u);
  const el = h('select', { 'aria-label': t('people.may_label', { name: nameOf(u), folder: f.name }), 'data-testid': `may-${u.name}-${f.id}`, disabled: !u.nas || Boolean(f.move_to), title: f.move_to ? t('folder.err_moving') : null },
    MAY.map((v) => h('option', { value: v, selected: v === now }, mayWord(v))));
  el.addEventListener('change', () => { el.setAttribute('aria-busy', 'true'); setMay(u, { [f.id]: el.value }); });
  return h(`span.maysel${now === 'none' ? '.no' : ''}`, el, icon('chevron-down'));
}

const segment = (label, now, testid, onPick, disabled) => {
  const name = uid('may');
  return h('div.seg', { role: 'radiogroup', 'aria-label': label }, MAY.map((v) => h('label',
    h('input', { type: 'radio', name, value: v, checked: v === now, disabled, 'data-testid': `${testid}-${v}`, onchange: () => onPick(v) }), h('span', mayWord(v)))));
};

/**
 * All the folders, each with its choice, and above them one choice for all.
 * accessList({ name, of(f) → now, note(f) → words, closed, links, onChange({ id: value }) })
 */
export function accessList({ name, of, note, closed = false, links = false, onChange }) {
  const list = folders();
  const free = list.filter((f) => !f.move_to);
  const same = free.length && free.every((f) => of(f) === of(free[0])) ? of(free[0]) : '';
  return h('ul.maylist', { 'data-testid': 'may-list' },
    free.length > 1 ? h('li.everything', h('span.pic', icon('folder')), h('span', h('b', t('people.may_every')), h('small', same ? '' : t('people.may_mixed'))),
      segment(t('people.may_label', { name, folder: t('people.may_every') }), same, 'may-all', (v) => onChange(Object.fromEntries(free.map((f) => [f.id, v]))), closed)) : null,
    list.map((f) => h('li', h('span.pic', art.folder([], '', of(f) === 'none' ? 'off' : 'ok')),
      h('span', h('b', links ? h('a', { href: `#/shares/${encodeURIComponent(f.name)}` }, f.name) : f.name), h('small', f.move_to ? t('folder.err_moving') : note?.(f) || '')),
      segment(t('people.may_label', { name, folder: f.name }), of(f), `may-${f.id}`, (v) => onChange({ [f.id]: v }), closed || Boolean(f.move_to)))));
}

/** The same list for a person who is not there yet: { el, value() → what the server is told }. */
export function accessChoice() {
  const want = {};
  const of = (f) => want[f.id] ?? f.everyone;
  const el = h('div');
  const show = (focus) => {
    el.replaceChildren(accessList({ name: t('people.new_one'), of, onChange: (v) => { Object.assign(want, v); show(document.activeElement?.dataset.testid); } }));
    if (focus) el.querySelector(`[data-testid="${CSS.escape(focus)}"]`)?.focus();
  };
  show();
  return { el, value: () => Object.fromEntries(folders().filter((f) => told(f, of(f))).map((f) => [f.id, of(f)])) };
}
