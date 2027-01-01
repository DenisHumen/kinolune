// SPDX-License-Identifier: MPL-2.0
// Shared folders people make on the storages (DIST-047): who may open them, and the windows that
// make, rename, move and remove one. The pages are in shares.js and folder-tabs.js.

import { register, registerCreate } from '../actions.js';
import { ApiError, del, post, put } from '../api.js';
import { poolTitle, store } from '../store.js';
import { art, bytes, button, closeMenus, confirmDialog, copyText, dialog, errText, facts, field, fold, formDialog, h, icon, obj, percent, t, tn, toast, uid } from '../ui.js';
import { placeOf } from './files-api.js';

const enc = encodeURIComponent;
const API = '/api/v1/sharing/folders';
/** The helper may make a subvolume on an old pool first. */
const SLOW = 5 * 60 * 1000;
export const href = (name, tab) => `#/shares/${enc(name)}${tab ? `/${tab}` : ''}`;

/* ---- controls of these windows ---- */

/** A few words to choose from, side by side: seg({ label, options: [[value, word]], value, onChange, disabled, testid }). */
export function seg({ label, options, value, onChange, disabled, testid }) {
  const name = uid('seg');
  return h('fieldset.seg', { 'data-testid': testid }, h('legend.vh', label),
    options.map(([v, word]) => h('label', h('input', { type: 'radio', name, value: v, checked: v === value, disabled, onchange: () => onChange(v) }), h('span', word))));
}
/** One of several lines: picks({ label, options: [{ value, label, note, sign, why }], value, onChange, testid }). */
export function picks({ label, options, value, onChange, testid }) {
  const name = uid('pick');
  return h('fieldset.choose', { 'data-testid': testid }, h('legend', label), h('ul.picks', options.map((o) => h('li', h('label', { class: o.why ? 'no' : null },
    h('input', { type: 'radio', name, value: o.value, checked: o.value === value, disabled: Boolean(o.why), onchange: () => onChange(o.value) }), o.sign || null,
    h('span', h('b', o.label), o.why || o.note ? h('small', o.why || o.note) : null))))));
}

/* ---- who may open a folder ---- */

/** People with a place in the files of the server; null while they are not known. */
export const nasUsers = () => (store.data('users') ? (store.data('users').users || []).filter((u) => u.nas) : null);
export const personName = (u) => u.full_name || u.name;
export const mayOf = (f, name) => f.people?.[name] || f.everyone;
const MAY = () => [['none', t('folder.may_none')], ['read', t('folder.may_read')], ['write', t('folder.may_write')]];
export const mayWord = (a) => ({ write: t('folder.may_write'), read: t('folder.may_read'), none: t('folder.may_none') })[a] || a;

/** Names of those who can open a share: { users, all, text }. */
export function whoOpens(share, data) {
  const all = nasUsers();
  if (share.name === 'Users') return { users: [], text: t('folder.who_own') };
  if (share.name === 'Media' && data?.media_guest_read) return { users: [], text: t('folder.who_guest') };
  if (!all) return { users: [], text: share.folder ? folderAccess(share.folder) : t('share.access.users') };
  const users = share.folder ? all.filter((u) => mayOf(share.folder, u.name) !== 'none') : all;
  const text = !users.length ? t('folder.who_nobody') : users.length === all.length && users.length > 1 ? t('folder.who_all') : users.length > 3 ? tn('folder.who_n', users.length) : users.map(personName).join(', ');
  return { users, text };
}
/** The same in faces; the words say it too. */
export const faces = ({ users, text }) => h('span.faces', users.slice(0, 4).map((u) => art.person(personName(u))), h('span', text));

function folderAccess(f) {
  const people = Object.values(f.people || {});
  if (f.everyone === 'none' && people.some((a) => a !== 'none')) return t('folder.access_some');
  return people.some((a) => a !== f.everyone) ? t('folder.access_people', { everyone: mayWord(f.everyone) }) : mayWord(f.everyone);
}

/** One line for each person and one for those who come later: mayList({ value, onChange }); value is { everyone, people }. */
export function mayList({ value, onChange }) {
  const users = nasUsers() || [];
  const now = { everyone: value.everyone, people: Object.fromEntries(users.map((u) => [u.name, mayOf(value, u.name)])) };
  // What is set for those who are no longer here stays as it was.
  const gone = Object.entries(value.people || {}).filter(([n]) => !users.some((u) => u.name === n));
  const tell = () => onChange({ everyone: now.everyone, people: Object.fromEntries([...gone, ...Object.entries(now.people).filter(([, a]) => a !== now.everyone)]) });
  return h('ul.may', users.map((u) => h('li', art.person(personName(u)), h('span', h('b', personName(u)), h('small', u.admin ? t('node.role_admin') : t('node.role_user'))),
    seg({ label: t('folder.may_of', { name: personName(u) }), options: MAY(), value: now.people[u.name], testid: `folder-user-${u.name}`, onChange: (v) => { now.people[u.name] = v; tell(); } }))),
  h('li', h('span.newcomer', icon('profiles')), h('span', h('b', t('folder.newcomers')), h('small', t('folder.newcomers_text'))),
    seg({ label: t('folder.newcomers'), options: MAY(), value: now.everyone, testid: 'folder-everyone', onChange: (v) => { now.everyone = v; tell(); } })));
}

/* ---- the state of a folder, its addresses ---- */

/** What a folder needs to say about itself: moving, the last move failed, its files are away. */
export function folderState(share) {
  const f = share.folder, st = share.state || {};
  if (!f) return null;
  if (f.move_to) return { level: 'busy', word: st.moved ? t('folder.moving_n', { p: percent(st.moved) }) : t('folder.moving'), text: t('folder.moving_text', { pool: poolTitle(f.move_to) }), part: st.moved || 0 };
  if (st.away) return { level: 'bad', word: t('folder.away'), text: t('folder.away_text', { pool: poolTitle(f.pool) }) };
  if (f.move_error) return { level: 'warn', word: t('folder.not_moved'), text: f.move_error === 'no_room' ? t('folder.no_room') : t('folder.move_failed') };
  return null;
}

/** The host in an address: "<host>.local" for a Mac when it is a bare name. */
function hosts(ctx) {
  const host = ctx.host?.() || 'kinolune';
  return { win: host, mac: host.includes('.') ? host : `${host}.local` };
}
/** The ways into a share from other devices, or into the server itself without a name. */
export function ways(ctx, name = '', label = name) {
  const win = `\\\\${hosts(ctx).win}${name ? `\\${name}` : ''}`;
  const mac = `smb://${hosts(ctx).mac}${name ? `/${name}` : ''}`;
  const copy = (text, what) => button({ label: t('folder.copy'), small: true, ariaLabel: t('common.copy_x', { what }), onClick: () => copyText(text) });
  const el = facts([
    ['television', 'Windows', h('span', t('share.way_win'), ' ', h('code', win)), copy(win, t('share.what.windows', { name: label || hosts(ctx).win }))],
    ['laptop', 'Mac', h('span', t('share.way_mac'), ' ', h('code', mac)), copy(encodeURI(mac), t('share.what.mac', { name: label || hosts(ctx).win }))],
    ['smartphone', t('share.phone'), t('share.way_phone')],
  ]);
  el.classList.add('ways');
  return el;
}

/* ---- errors ---- */

function folderError(e) {
  if (!(e instanceof ApiError)) return errText(e);
  return ({
    name: t('folder.err_name'), name_taken: t('folder.err_taken'), pool_away: t('folder.err_away'), moving: t('folder.err_moving'),
    too_many: t('folder.err_many'), trash_name: t('folder.err_trash'),
  })[e.message] || errText(e);
}
/** Runs a change of a folder with its errors in words; the code of the server stays in e.code. */
async function call(fn) {
  try { return await fn(); } catch (e) {
    if (e instanceof ApiError && e.code !== 'wrong_admin_password' && e.status !== 401) throw Object.assign(new Error(folderError(e)), { code: e.message });
    throw e;
  }
}
const ofName = (e) => ['name', 'name_taken'].includes(e.code);
/** Changes some settings of a folder; the API wants all of them. */
export async function saveFolder(f, part) {
  const all = { name: f.name, everyone: f.everyone, people: f.people || {}, trash: f.trash, versions: f.versions, ...part };
  await call(() => put(`${API}/${f.id}`, all, { label: t('folder.task_change', { name: f.name }), timeout: SLOW }));
  await store.refresh(['sharing', 'places']);
}

/* ---- windows ---- */

const pools = () => (store.data('storage')?.pools || []).filter((p) => p.mounted);
const poolPick = (p) => ({ value: p.name, label: p.title || p.name, note: t('folder.free', { free: bytes(p.free, { zero: true }) }), sign: obj('pool', 'ok', 'x24') });
const known = (ctx, keys) => Promise.all(keys.filter((k) => !store.data(k)).map((k) => ctx.refresh([k])));

/** Makes a folder; pool is chosen already on the page of a storage. */
export async function createFolder(ctx, pool = '') {
  closeMenus();
  await known(ctx, ['storage', 'users']);
  const all = pools();
  if (!all.length) {
    if (await confirmDialog({ title: t('folder.create'), text: t('folder.need_pool'), ok: t('folder.to_storage') })) ctx.navigate('#/storage');
    return;
  }
  const me = (nasUsers() || []).find((u) => u.name === ctx.session?.user);
  const want = { pool: all.some((p) => p.name === pool) ? pool : all[0].name, who: 'all', may: { everyone: 'write', people: {} } };
  const input = h('input', { type: 'text', maxlength: 40, autocomplete: 'off', spellcheck: 'false', 'data-testid': 'folder-name' });
  const name = field({ label: t('folder.name'), control: input, hint: t('folder.name_hint') });
  const taken = new Set((store.data('sharing')?.shares || []).map((s) => s.name.toLowerCase()));
  const ideas = [t('folder.idea_music'), t('folder.idea_books'), t('folder.idea_work'), t('folder.idea_downloads')].filter((x) => !taken.has(x.toLowerCase()));
  const people = h('div', { hidden: true }, mayList({ value: want.may, onChange: (v) => { want.may = v; } }));
  const box = (label, hint, testid) => h('label.tick', h('input', { type: 'checkbox', checked: true, 'data-testid': testid }), h('span', h('b', label), h('small', hint)));
  const trash = box(t('folder.trash'), t('folder.trash_hint'), 'folder-trash');
  const versions = box(t('folder.versions'), t('folder.versions_hint'), 'folder-versions');
  const err = h('p.er', { role: 'alert', hidden: true });
  const access = () => (want.who === 'all' ? { everyone: 'write', people: {} } : want.who === 'me' ? { everyone: 'none', people: { [me.name]: 'write' } } : want.may);
  const send = (adopt) => post(API, { name: input.value.trim(), pool: want.pool, ...access(), trash: trash.querySelector('input').checked, versions: versions.querySelector('input').checked, adopt },
    { label: t('folder.task_create', { name: input.value.trim() }), timeout: SLOW });
  const ok = await dialog({
    title: t('folder.create'), testid: 'folder-form',
    body: h('div.stack.form', name,
      ideas.length ? h('div.ideas', { role: 'group', 'aria-label': t('folder.ideas') }, ideas.map((x) => h('button.chip', { type: 'button', onclick: () => { input.value = x; name.setError(''); input.focus(); } }, x))) : null,
      all.length > 1 ? picks({ label: t('folder.where'), options: all.map(poolPick), value: want.pool, testid: 'folder-pool', onChange: (v) => { want.pool = v; } }) : h('p.mut', t('folder.lies_in', { pool: poolTitle(want.pool) })),
      picks({
        label: t('folder.who'), value: 'all', testid: 'folder-who', onChange: (v) => { want.who = v; people.hidden = v !== 'some'; },
        options: [{ value: 'all', label: t('folder.for_all'), note: t('folder.for_all_note') }, me ? { value: 'me', label: t('folder.for_me') } : null, nasUsers()?.length ? { value: 'some', label: t('folder.for_some'), note: t('folder.for_some_note') } : null].filter(Boolean),
      }), people, fold(t('folder.more'), trash, versions), err),
    buttons: [{ label: t('common.cancel'), value: null }, {
      label: t('folder.create_ok'), kind: 'primary', testid: 'confirm',
      onClick: async () => {
        err.hidden = true;
        if (!input.value.trim()) { name.setError(t('common.required')); return false; }
        try {
          try { await call(() => send(false)); } catch (e) {
            if (e.code !== 'files_there') throw e;
            if (!await confirmDialog({ title: t('folder.adopt_title'), text: t('folder.adopt_text', { name: input.value.trim(), pool: poolTitle(want.pool) }), ok: t('folder.adopt_ok'), testid: 'folder-adopt' })) return false;
            await call(() => send(true));
          }
        } catch (e) {
          if (e.status === 401) return false;
          if (ofName(e)) name.setError(e.message); else { err.textContent = errText(e); err.hidden = false; }
          return false;
        }
        return input.value.trim();
      },
    }],
  });
  if (!ok) return;
  await store.refresh(['sharing', 'places']);
  const f = (store.data('sharing')?.shares || []).find((s) => s.name === ok)?.folder;
  const files = f && placeOf(f.id)?.write;
  const next = await dialog({
    title: t('folder.done_title', { name: ok }), testid: 'folder-done',
    body: h('div.stack', h('div.done-pic', art.folder([])), h('p', t('folder.done_text')), ways(ctx, ok)),
    buttons: [files ? { label: t('folder.add_files'), value: 'files', testid: 'folder-add-files' } : { label: t('folder.open'), value: 'open', testid: 'folder-open' }, { label: t('common.done'), kind: 'primary', value: null }],
  });
  if (next) ctx.navigate(href(ok, next === 'files' ? 'files' : ''));
}

export const createButton = (ctx) => button({ label: t('folder.create_short'), icon: 'add', kind: 'primary', testid: 'folder-create', onClick: () => createFolder(ctx) });

async function renameFolder(ctx, f) {
  const v = await formDialog({
    title: t('folder.rename_title', { name: f.name }), intro: t('folder.rename_intro'), testid: 'folder-form', submit: { label: t('files.rename') },
    fields: [{ name: 'name', label: t('folder.name'), hint: t('folder.name_hint'), value: f.name, required: true, testid: 'folder-name', attrs: { maxlength: 40 } }],
    onSubmit: async (x, { setError }) => {
      const name = x.name.trim();
      if (name === f.name) return { name };
      try { await saveFolder(f, { name }); } catch (e) { if (!ofName(e)) throw e; setError('name', e.message); return false; }
      return { name };
    },
  });
  if (v && v.name !== f.name && ctx.alive() && location.hash.startsWith(href(f.name))) ctx.navigate(href(v.name));
}

async function moveFolder(f) {
  const to = pools().filter((p) => p.name !== f.pool);
  let pool = to[0]?.name;
  await confirmDialog({
    title: t('folder.move_title', { name: f.name }), ok: t('folder.move'), testid: 'folder-move-form',
    extra: h('div.stack', picks({ label: t('folder.move_to'), options: to.map(poolPick), value: pool, testid: 'folder-pool', onChange: (v) => { pool = v; } }),
      h('ul.points', [['check', t('folder.move_same')], ['lock', t('folder.move_read')], ['history', t('folder.move_versions')]].map(([i, x]) => h('li', icon(i), h('span', x))))),
    run: async () => { await call(() => post(`${API}/${f.id}/move`, { pool }, { label: t('folder.task_move', { name: f.name }), timeout: SLOW })); await store.refresh(['sharing', 'places']); },
  });
}

async function removeFolder(ctx, f) {
  let files = 'keep';
  const go = await dialog({
    title: t('folder.remove_title', { name: f.name }), testid: 'folder-remove-form',
    body: h('div.stack', h('p', t('folder.remove_text')), picks({
      label: t('folder.remove_files'), value: files, testid: 'folder-files', onChange: (v) => { files = v; },
      options: [{ value: 'keep', label: t('folder.files_keep'), note: t('folder.remove_hint', { pool: poolTitle(f.pool) }) }, { value: 'erase', label: t('folder.files_erase'), note: t('folder.erase_note') }],
    })),
    buttons: [{ label: t('common.cancel'), value: null }, { label: t('folder.remove'), kind: 'danger', testid: 'confirm', value: true }],
  });
  if (!go) return;
  const run = (extra) => call(() => del(`${API}/${f.id}`, extra, { label: t('folder.task_remove', { name: f.name }), timeout: SLOW }));
  if (files === 'erase') {
    const ok = await confirmDialog({
      title: t('folder.erase_title', { name: f.name }), text: t('folder.erase_intro', { name: f.name }), ok: t('folder.erase_ok'), danger: true, password: true, testid: 'folder-erase',
      run: (pw) => run({ erase_files: true, admin_password: pw }),
    });
    if (!ok) return;
  } else await run({});
  toast(files === 'erase' ? t('folder.erased') : t('folder.removed'), 'ok');
  if (location.hash.startsWith(href(f.name))) ctx.navigate('#/shares');
  await store.refresh(['sharing', 'places']);
}

/* ---- what can be done with a share ---- */

/** The place of a share among the files of this person, if it has one. */
export const placeFor = (s) => placeOf(s.folder ? s.folder.id : { Media: 'media', Users: 'home' }[s.name] || '');

register('share', (ctx, s) => {
  const f = s.folder;
  const wait = f?.move_to ? t('folder.err_moving') : undefined;
  const files = placeFor(s);
  return [
    files ? [{ id: 'files', label: t('folder.open_files'), icon: 'folder', href: href(s.name, 'files') }] : null,
    [
      f ? { id: 'access', label: t('folder.set_access'), icon: 'profiles', href: href(s.name, 'access') } : null,
      (f?.versions || s.name === 'Media') && store.features.backups ? { id: 'versions', label: t('folder.back_file'), hint: t('folder.back_file_hint'), icon: 'history', href: href(s.name, 'versions') } : null,
    ],
    f ? [
      { id: 'rename', label: t('files.rename'), icon: 'edit', why: wait, testid: 'folder-change', run: () => renameFolder(ctx, f) },
      { id: 'move', label: t('folder.move_other'), icon: 'hard-drive', why: wait || (pools().some((p) => p.name !== f.pool) ? undefined : t('folder.move_one_pool')), testid: 'folder-move', run: () => moveFolder(f) },
    ] : null,
    f ? [{ id: 'remove', label: t('folder.remove_it'), icon: 'delete', danger: true, why: wait, testid: 'folder-remove', run: () => removeFolder(ctx, f) }] : null,
  ];
});
registerCreate(20, (ctx) => (ctx.features.sharing ? { id: 'share', label: t('create.share'), long: t('folder.create'), hint: t('create.share_hint'), sign: 'folder', run: () => createFolder(ctx) } : null));
