// SPDX-License-Identifier: MPL-2.0
// People: the list and one person. Nobody changes an account without the administrator's own password.

import { register, registerCreate } from '../actions.js';
import { ApiError, del, post, put } from '../api.js';
import { store } from '../store.js';
import {
  art, blank, button, confirmDialog, errText, facts, fail, failed, formDialog, h, icon, listPage, live, nameCell, num, page, panel, say, t, table, toast, uid,
} from '../ui.js';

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

async function addUser() {
  const r = await adminForm({
    title: t('people.add'),
    fields: [
      { name: 'username', label: t('users.login'), hint: t('users.login_hint'), testid: 'new-user', required: true, validate: (v) => (LOGIN_RE.test(v) ? '' : t('users.bad_login')) },
      { name: 'full_name', label: t('users.full_name'), attrs: { maxlength: 64 } },
      { name: 'password', label: t('users.password'), type: 'password', autocomplete: 'new-password', hint: t('users.password_hint'), testid: 'new-pass', validate: pwCheck },
      { name: 'admin', label: t('node.user_make_admin'), type: 'checkbox', value: false },
    ],
    submit: { label: t('people.add_ok'), kind: 'primary', testid: 'confirm' },
    run: (v) => post('/api/v1/users', {
      username: v.username, full_name: v.full_name || undefined, password: v.password, admin: v.admin, admin_password: v.admin_password,
    }, { label: t('node.task_user_create', { name: v.username }) }),
    conflict: (f) => f.setError('username', t('node.user_exists')),
  });
  if (!r) return;
  toast(t('people.created', { name: r.full_name || r.username }), 'ok');
  await store.refresh(['users']);
}

async function setPassword(u) {
  const r = await adminForm({
    title: t('node.user_password_for', { name: u.name }),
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

// --- what can be done --------------------------------------------------------------------------

register('person', (ctx, u) => {
  const self = u.name === ctx.session.user;
  const own = self ? t('node.self_forbidden') : undefined;
  return [
    [
      { id: 'password', label: t('node.user_password'), icon: 'key', testid: 'user-password', run: () => setPassword(u) },
      { id: 'admin', label: u.admin ? t('users.revoke') : t('users.grant'), icon: u.admin ? 'shield' : 'shield-check', hint: u.admin ? t('people.revoke_hint') : t('people.grant_hint'), testid: 'user-admin', why: u.admin ? own : undefined, run: () => toggleAdmin(u) },
    ],
    [{ id: 'delete', label: t('people.delete'), icon: 'delete', danger: true, testid: 'user-delete', why: own, run: () => removeUser(u) }],
  ];
});
registerCreate(40, (ctx) => (ctx.features.users ? { id: 'person', label: t('create.person'), long: t('people.add'), hint: t('people.add_hint'), sign: 'person', run: () => addUser() } : null));

// --- who may open what -------------------------------------------------------------------------

const MAY = ['none', 'read', 'write'];
const mayWord = (v) => ({ none: t('may.none'), read: t('may.read'), write: t('may.write') })[v];
/** The folders whose rights can be set: those people made. Media and the own folders are open to everybody here. */
const folders = () => (store.data('sharing')?.shares || []).map((s) => s.folder).filter(Boolean);
const mayOf = (f, u) => (u.nas ? f.people?.[u.name] ?? f.everyone : 'none');

let line = Promise.resolve();
/** Changes one right. The server takes a folder whole, so changes go one after another, each from the newest state. */
function setMay(id, u, value) {
  const run = line.then(async () => {
    await store.refresh(['sharing']);
    const f = folders().find((x) => x.id === id);
    if (!f || mayOf(f, u) === value) return;
    await put(`/api/v1/sharing/folders/${id}`, { name: f.name, everyone: f.everyone, trash: f.trash, versions: f.versions, people: { ...f.people, [u.name]: value } },
      { label: t('people.task_may', { name: nameOf(u), folder: f.name }), timeout: 5 * 60 * 1000 });
    toast(t('people.may_saved', { name: nameOf(u), folder: f.name, may: mayWord(value) }), 'ok');
  });
  line = run.catch(() => {});
  return run.catch(fail).then(() => store.refresh(['sharing']));
}

function maySelect(f, u) {
  const now = mayOf(f, u);
  const el = h('select', { 'aria-label': t('people.may_label', { name: nameOf(u), folder: f.name }), 'data-testid': `may-${u.name}-${f.id}`, disabled: !u.nas || Boolean(f.move_to), title: f.move_to ? t('folder.err_moving') : null },
    MAY.map((v) => h('option', { value: v, selected: v === now }, mayWord(v))));
  el.addEventListener('change', () => { el.setAttribute('aria-busy', 'true'); setMay(f.id, u, el.value); });
  return h(`span.maysel${now === 'none' ? '.no' : ''}`, el, icon('chevron-down'));
}
function maySegment(f, u) {
  const now = mayOf(f, u);
  const name = uid('may');
  return h('div.seg', { role: 'radiogroup', 'aria-label': t('people.may_label', { name: nameOf(u), folder: f.name }) }, MAY.map((v) => h('label', h('input', {
    type: 'radio', name, value: v, checked: v === now, disabled: !u.nas || Boolean(f.move_to), 'data-testid': `may-${f.id}-${v}`, onchange: () => setMay(f.id, u, v),
  }), h('span', mayWord(v)))));
}

// --- #/people ----------------------------------------------------------------------------------

const nameOf = (u) => u.full_name || u.name;
const roleWord = (u) => (u.admin ? t('node.role_admin') : u.nas ? t('node.role_user') : t('users.no_nas'));
const link = (u) => `#/people/${encodeURIComponent(u.name)}`;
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
      ...list.map((f, i) => ({ key: `f-${f.id}`, label: f.name, cls: 'may', render: (u) => (u.nas ? maySelect(f, u) : h('span.mut', mayWord('none'))), meta: (u) => (i ? '' : openTo(u) || t('people.no_folders')) })),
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

// --- #/people/<name> ---------------------------------------------------------------------------

export async function person(main, ctx) {
  const ref = `person/${ctx.params.name}`;
  const find = () => (ctx.store.data('users')?.users || []).find((u) => u.name === ctx.params.name);
  if (!find()) await ctx.refresh(['users']);
  if (!ctx.alive()) return;
  if (!find()) {
    const bad = ctx.store.get('users').error;
    main.append(bad ? failed({ title: t('people.failed'), error: bad, onRetry: () => ctx.navigate(location.hash) })
      : blank({ level: 1, art: art.person('?'), title: t('people.gone', { name: ctx.params.name }), action: h('a.btn', { href: '#/people' }, h('span', t('tree.people'))) }));
    return;
  }
  const tab = ctx.params.tab === 'folders' && ctx.features.sharing ? 'folders' : 'summary';
  const body = page(main, {
    ctx, ref, keys: ['users'], testid: 'person', active: tab,
    tabs: [{ id: 'summary', label: t('tab.summary') }, ctx.features.sharing ? { id: 'folders', label: t('people.folders') } : null],
    head: () => { const u = find(); return u && { art: art.person(nameOf(u)), state: roleWord(u), text: u.name === ctx.session.user ? t('people.you_text') : u.nas ? '' : t('people.no_nas_text') }; },
  });
  const moving = (f) => (f.move_to ? t('folder.err_moving') : '');
  if (tab === 'folders') {
    body.append(live(ctx, ['sharing', 'users'], () => {
      const u = find();
      const list = folders();
      if (!u) return null;
      if (!list.length) return blank({ art: art.folder([]), title: t('people.none_yet'), text: t('people.none_yet_text'), action: h('a.btn', { href: '#/shares' }, h('span', t('tree.shares'))) });
      return [h('ul.maylist', list.map((f) => h('li', h('span.pic', art.folder([], '', mayOf(f, u) === 'none' ? 'off' : 'ok')), h('span', h('b', h('a', { href: `#/shares/${encodeURIComponent(f.name)}` }, f.name)), h('small', moving(f) || (f.people?.[u.name] ? t('people.may_own') : t('people.may_all')))), maySegment(f, u)))), h('p.tech', t('people.may_note'))];
    }, { title: t('people.folders_failed') }));
    return;
  }
  if (ctx.features.sharing) body.append(panel({ title: t('people.folders') }, live(ctx, ['sharing', 'users'], () => {
    const u = find();
    if (!u) return null;
    const list = folders();
    const tile = (name, glyph, v, href, word) => h('li', h(`a${v === 'none' ? '.shut' : ''}`, { href }, art.folder([], glyph, v === 'none' ? 'off' : 'ok'), h('b', name), h('small', word)));
    return h('ul.tiles', u.nas ? tile(t('share.name.Media'), 'movie', 'write', '#/shares/Media', t('people.media_all')) : null, list.map((f) => tile(f.name, '', mayOf(f, u), `${link(u)}/folders`, mayWord(mayOf(f, u)))));
  }, { title: t('people.folders_failed') })));
  body.append(panel({ title: t('people.sign_in') }, live(ctx, 'users', () => {
    const u = find();
    return u ? facts([
      ['profile', t('users.login'), u.name], ['key', t('node.role'), u.admin ? t('people.role_admin') : t('people.role_user')],
      ['folder', t('users.samba'), u.samba ? t('people.samba_on_text') : t('people.samba_off_text'), u.samba ? null : button({ label: t('node.user_password'), small: true, onClick: () => setPassword(u) })],
    ]) : null;
  })));
}
