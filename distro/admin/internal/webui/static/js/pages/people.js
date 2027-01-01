// SPDX-License-Identifier: MPL-2.0
// People: the list and the windows that change an account; one person is in person.js.
// Nobody changes an account without the administrator's own password.

import { register, registerCreate } from '../actions.js';
import { ApiError, del, post, put } from '../api.js';
import { store } from '../store.js';
import { art, button, confirmDialog, errText, formDialog, h, listPage, live, nameCell, num, panel, t, table, toast } from '../ui.js';
import { accessChoice, folders, mayOf, maySelect, mayWord, nameOf } from './people-access.js';

/**
 * A dialog that asks for the change and the administrator's own password at
 * once; a wrong password stays in the dialog under its field.
 */
function adminForm({ title, intro, fields = [], submit, run, conflict }) {
  return formDialog({
    title, intro, testid: 'user-dialog', submit,
    fields: [...fields, {
      name: 'admin_password', label: t('users.your_password'), type: 'password', autocomplete: 'current-password',
      testid: 'admin-password', validate: (v) => (v ? '' : t('users.password_required')),
    }],
    onSubmit: async (v, f) => {
      try {
        await run(v);
        return true;
      } catch (e) {
        if (!(e instanceof ApiError)) throw e;
        if (e.code === 'wrong_admin_password') { f.setError('admin_password', errText(e)); return false; }
        if (e.code === 'conflict' && conflict) { conflict(f); return false; }
        throw e;
      }
    },
  });
}

const LOGIN_RE = /^[a-z_][a-z0-9_-]{0,31}$/;
const pwCheck = (v) => (v.length >= 8 ? '' : t('users.short_password'));

export async function addUser() {
  if (store.features.sharing && !store.data('sharing')) await store.refresh(['sharing']);
  const access = store.features.sharing && folders().length ? accessChoice() : null;
  const r = await adminForm({
    title: t('people.add'),
    fields: [
      { name: 'username', label: t('users.login'), hint: t('users.login_hint'), testid: 'new-user', required: true, validate: (v) => (LOGIN_RE.test(v) ? '' : t('users.bad_login')) },
      { name: 'full_name', label: t('users.full_name'), attrs: { maxlength: 64 } },
      { name: 'password', label: t('users.password'), type: 'password', autocomplete: 'new-password', hint: t('users.password_hint'), testid: 'new-pass', validate: pwCheck },
      { name: 'admin', label: t('node.user_make_admin'), type: 'checkbox', value: false },
      access ? { name: 'folders', node: h('fieldset.access', h('legend', t('people.open_folders')), h('p.mut', t('people.open_folders_text')), access.el) } : null,
    ].filter(Boolean),
    submit: { label: t('people.add_ok'), kind: 'primary', testid: 'confirm' },
    run: (v) => post('/api/v1/users', {
      username: v.username, full_name: v.full_name || undefined, password: v.password, admin: v.admin, folders: access?.value(), admin_password: v.admin_password,
    }, { label: t('node.task_user_create', { name: v.username }) }),
    conflict: (f) => f.setError('username', t('node.user_exists')),
  });
  if (!r) return null;
  toast(t('people.created', { name: r.full_name || r.username }), 'ok');
  await store.refresh(['users', 'sharing']);
  return r;
}

export async function setPassword(u) {
  const r = await adminForm({
    title: t('node.user_password_for', { name: nameOf(u) }), intro: t('people.password_out'),
    fields: [{ name: 'password', label: t('users.new_password'), type: 'password', autocomplete: 'new-password', hint: t('users.password_hint'), testid: 'new-pass', validate: pwCheck }],
    submit: { label: t('node.user_password'), kind: 'primary', testid: 'confirm' },
    run: (v) => put(`/api/v1/users/${encodeURIComponent(u.name)}/password`, { password: v.password, admin_password: v.admin_password },
      { label: t('node.task_user_password', { name: u.name }) }),
  });
  if (r) toast(t('common.saved'), 'ok');
}

async function toggleAdmin(u) {
  const grant = !u.admin;
  const r = await adminForm({
    title: grant ? t('users.grant') : t('users.revoke'),
    intro: grant ? t('users.grant_text', { name: u.name }) : t('users.revoke_text', { name: u.name }),
    submit: { label: grant ? t('users.grant') : t('users.revoke'), kind: grant ? 'primary' : 'danger', testid: 'confirm' },
    run: (v) => put(`/api/v1/users/${encodeURIComponent(u.name)}/admin`, { admin: grant, admin_password: v.admin_password },
      { label: grant ? t('node.task_user_grant', { name: u.name }) : t('node.task_user_revoke', { name: u.name }) }),
    conflict: (f) => f.formError(t('node.user_last_admin')),
  });
  if (!r) return;
  toast(t('common.saved'), 'ok');
  await store.refresh(['users']);
}

async function removeUser(u) {
  const ok = await confirmDialog({
    title: t('people.delete_q', { name: u.full_name || u.name }), ok: t('people.delete_ok'), danger: true, testid: 'confirm-user-delete', typeToConfirm: u.name, password: true,
    points: [['lock', t('people.delete_in')], ['folder', t('people.delete_files', { name: u.name })], ['info', t('people.delete_shared')]],
    run: async (admin_password) => {
      try { await del(`/api/v1/users/${encodeURIComponent(u.name)}`, { admin_password }, { label: t('node.user_delete_named', { name: u.name }) }); } catch (e) {
        throw e instanceof ApiError && e.code === 'conflict' ? new Error(t('node.user_last_admin')) : e;
      }
    },
  });
  if (!ok) return;
  toast(t('people.deleted', { name: u.full_name || u.name }), 'ok');
  if (location.hash.startsWith(`#/people/${encodeURIComponent(u.name)}`)) location.hash = '#/people';
  await store.refresh(['users']);
}

const PATH = (name) => `/api/v1/users/${encodeURIComponent(name)}`;
/** Who has the shared folders open now, as a source of the store. */
export const computersOf = (name) => store.define(`computers:${name}`, { path: `${PATH(name)}/computers`, every: 10000 });

// --- out everywhere ---
async function signOut(ctx, u) {
  const self = u.name === ctx.session.user;
  const name = nameOf(u);
  let answer = {};
  const ok = await confirmDialog({
    title: self ? t('people.out_self_q') : t('people.out_q', { name }), ok: t('people.out_ok'), danger: true, testid: 'confirm-sign-out',
    points: [self ? ['check', t('people.out_this')] : null, ['laptop', t('people.out_folders')], ['television', t('people.out_films')], ['key', t('people.out_again')]].filter(Boolean),
    run: async () => { answer = await post(`${PATH(u.name)}/sign-out`, undefined, { label: t('people.task_out', { name }) }) || {}; },
  });
  if (!ok) return;
  if (answer.media === false) toast(t('people.out_no_films', { name }), 'bad');
  else toast(t('people.out_done', { name }), 'ok');
  await store.refresh(['sessions', computersOf(u.name)]);
}
// --- what can be done --------------------------------------------------------------------------

register('person', (ctx, u) => {
  const self = u.name === ctx.session.user;
  const own = self ? t('node.self_forbidden') : undefined;
  return [
    [u.nas && ctx.features.sharing && folders().length ? { id: 'folders', label: t('people.change_access'), hint: t('people.change_access_hint'), icon: 'folder', testid: 'user-folders', href: `${link(u)}/folders` } : null],
    [
      { id: 'password', label: t('node.user_password'), icon: 'key', testid: 'user-password', run: () => setPassword(u) },
      { id: 'admin', label: u.admin ? t('users.revoke') : t('users.grant'), icon: u.admin ? 'shield' : 'shield-check', hint: u.admin ? t('people.revoke_hint') : t('people.grant_hint'), testid: 'user-admin', why: u.admin ? own : undefined, run: () => toggleAdmin(u) },
    ],
    [{ id: 'out', label: t('people.out'), hint: t('people.out_hint'), icon: 'sign-out', testid: 'user-sign-out', run: () => signOut(ctx, u) }],
    [{ id: 'delete', label: t('people.delete'), icon: 'delete', danger: true, testid: 'user-delete', why: own, run: () => removeUser(u) }],
  ];
});
registerCreate(40, (ctx) => (ctx.features.users ? { id: 'person', label: t('create.person'), long: t('people.add'), hint: t('people.add_hint'), sign: 'person', run: () => addUser() } : null));

// --- #/people ----------------------------------------------------------------------------------

export const roleWord = (u) => (u.admin ? t('node.role_admin') : u.nas ? t('node.role_user') : t('users.no_nas'));
export const link = (u) => `#/people/${encodeURIComponent(u.name)}`;
/** In one line for a phone: what is open to this person. */
const openTo = (u) => {
  const names = folders().filter((f) => mayOf(f, u) !== 'none').map((f) => f.name);
  const more = names.length > 4 ? names.splice(3).length : 0;
  return [...names, more && t('people.more_folders', { n: num(more) })].filter(Boolean).join(', ');
};

export function group(main, ctx) {
  const me = ctx.session.user;
  const body = listPage(main, {
    ctx, title: t('tree.people'), lead: t('people.lead'), testid: 'people',
    action: button({ label: t('people.add'), icon: 'add', kind: 'primary', testid: 'user-add', onClick: () => addUser() }),
  });
  let tbl = null;
  let drawn = '';
  const make = (list) => table({
    testid: 'users', label: t('tree.people'), key: (u) => u.name, obj: (u) => `person/${u.name}`, href: link, empty: t('people.none'),
    columns: [
      { key: 'name', label: t('people.name'), sortable: true, value: nameOf, render: (u) => { const c = nameCell({ name: nameOf(u), note: [u.full_name && u.full_name !== u.name ? u.name : '', u.name === me ? t('people.you') : ''].filter(Boolean).join(', '), href: link(u) }); c.classList.remove('plain'); c.prepend(h('span.face', art.person(nameOf(u)))); return c; } },
      { key: 'role', label: t('node.role'), status: true, render: (u) => h('span', roleWord(u), u.nas && !u.samba ? h('small', t('people.samba_off')) : null) },
      ...list.map((f, i) => ({ key: `f-${f.id}`, label: f.name, cls: 'may', render: (u) => (u.nas ? maySelect(folders().find((x) => x.id === f.id) || f, u) : h('span.mut', mayWord('none'))), meta: (u) => (i ? '' : openTo(u) || t('people.no_folders')) })),
    ],
  });
  body.append(panel({ testid: 'users-panel', cls: 'people-list' }, live(ctx, ['users', 'sharing'], (d) => {
    const list = folders();
    const sig = JSON.stringify(list.map((f) => [f.id, f.name]));
    if (!tbl || sig !== drawn) { drawn = sig; tbl = make(list); }
    const all = d.users || [];
    body.setLead(all.length === 1 && all[0].name === me ? t('people.alone') : t('people.lead'));
    tbl.update([...all].sort((a, b) => (b.name === me) - (a.name === me) || nameOf(a).localeCompare(nameOf(b))));
    return [tbl, h('p.tech', list.length ? `${t('people.may_note')} ${t('users.footer')}` : t('users.footer'))];
  }, { title: t('people.failed') })));
}
