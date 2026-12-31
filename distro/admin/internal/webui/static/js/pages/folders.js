// SPDX-License-Identifier: MPL-2.0
// Shared folders people make on the pools (DIST-047): the form (name, who may
// what, trash, versions), the move to another pool and the removal. The page
// of a folder is in shares.js; the pool page has the button that makes one.

import { ApiError, del, post, put } from '../api.js';
import { poolTitle, store } from '../store.js';
import {
  alert, bytes, button, confirmDialog, copyButton, dialog, errText, formDialog, h, has, kv, percent, t, toast,
} from '../ui.js';
import { ready, withAdminPassword } from './storage.js';

const enc = encodeURIComponent;
const API = '/api/v1/sharing/folders';
/** The helper may make a subvolume on an old pool first. */
const SLOW = 5 * 60 * 1000;

/** The localized label of a share by its name (never the server comment). */
export const shareLabel = (name) => (has(`share.name.${name}`) ? t(`share.name.${name}`) : name);

/** Host part of the addresses: the hostname, "<host>.local" for the Mac when it is a bare name. */
export function hosts(ctx) {
  const host = (ctx.host && ctx.host()) || 'kinolune';
  return { win: host, mac: host.includes('.') ? host : `${host}.local` };
}
export const winAddr = (ctx, name) => `\\\\${hosts(ctx).win}\\${name}`;
export const macAddr = (ctx, name) => `smb://${hosts(ctx).mac}/${name}`;
/** An address with its copy button. A link (smb://) is shown readable and copied with its spaces and letters encoded. */
export const address = (text, what) => h('span.row.addr', h('span', text), copyButton(text.startsWith('smb:') ? encodeURI(text) : text, what));

export const folderWord = (a) => ({ write: t('folder.write'), read: t('folder.read'), none: t('folder.none') })[a] || a;

/** Who can open a folder, as a short phrase. */
export function folderAccess(f) {
  const people = Object.values(f.people || {});
  if (f.everyone === 'none' && people.some((a) => a !== 'none')) return t('folder.access_some');
  return people.some((a) => a !== f.everyone) ? t('folder.access_people', { everyone: folderWord(f.everyone) }) : folderWord(f.everyone);
}

/** What a folder needs to say about itself: moving, the last move failed, the pool is away. */
export function folderState(share) {
  const f = share.folder, st = share.state || {};
  if (!f) return null;
  if (f.move_to) return { level: 'warn', word: st.moved ? t('folder.moving_n', { p: percent(st.moved) }) : t('folder.moving'), text: t('folder.moving_text', { pool: poolTitle(f.move_to) }) };
  if (st.away) return { level: 'bad', word: t('folder.away'), text: t('folder.away_text', { pool: poolTitle(f.pool) }) };
  if (f.move_error) return { level: 'warn', word: folderAccess(f), text: f.move_error === 'no_room' ? t('folder.no_room') : t('folder.move_failed') };
  return null;
}

function folderError(e) {
  if (!(e instanceof ApiError)) return errText(e);
  return ({
    name: t('folder.err_name'), name_taken: t('folder.err_taken'), pool_away: t('folder.err_away'), moving: t('folder.err_moving'),
    too_many: t('folder.err_many'), trash_name: t('folder.err_trash'),
  })[e.message] || errText(e);
}

/** Runs a change of a folder with its errors in words. */
async function call(fn) {
  try {
    return await fn();
  } catch (e) {
    if (e instanceof ApiError && e.code !== 'wrong_admin_password' && e.status !== 401) throw Object.assign(new Error(folderError(e)), { code: e.message });
    throw e;
  }
}

const pools = () => ((store.data('storage') || {}).pools || []).filter((p) => p.mounted);
const poolOption = (p) => ({ value: p.name, label: t('folder.pool_free', { name: p.title || p.name, free: bytes(p.free, { zero: true }) }) });

/** The fields both forms share; f is the folder being changed or null. */
function fields(f) {
  const users = ((store.data('users') || {}).users || []).filter((u) => u.nas);
  const levels = ['write', 'read', 'none'].map((a) => ({ value: a, label: folderWord(a) }));
  return [
    { name: 'everyone', label: t('folder.everyone'), type: 'select', options: levels, value: f ? f.everyone : 'write', testid: 'folder-everyone' },
    ...users.map((u) => ({
      name: `u:${u.name}`, label: u.full_name && u.full_name !== u.name ? `${u.full_name} (${u.name})` : u.name, type: 'select', testid: `folder-user-${u.name}`,
      options: [{ value: '', label: t('folder.as_everyone') }, ...levels], value: ((f && f.people) || {})[u.name] || '',
    })),
    { name: 'trash', label: t('folder.trash'), hint: t('folder.trash_hint'), type: 'checkbox', value: f ? f.trash : true, testid: 'folder-trash' },
    { name: 'versions', label: t('folder.versions'), hint: t('folder.versions_hint'), type: 'checkbox', value: f ? f.versions : true, testid: 'folder-versions' },
  ];
}

const body = (v) => ({
  name: v.name.trim(), everyone: v.everyone, trash: v.trash, versions: v.versions,
  people: Object.fromEntries(Object.entries(v).filter(([k, a]) => k.startsWith('u:') && a).map(([k, a]) => [k.slice(2), a])),
});

const nameField = (value) => ({
  name: 'name', label: t('folder.name'), hint: t('folder.name_hint'), value, required: true, testid: 'folder-name', attrs: { maxlength: 40 },
});

/** The ways into a new folder, each with its copy button. */
export const addresses = (ctx, name) => [
  [t('share.col.windows'), address(winAddr(ctx, name), t('share.what.windows', { name }))],
  [t('folder.mac_phone'), address(macAddr(ctx, name), t('share.what.mac', { name }))],
];

/** Makes a folder; pool is chosen already on the page of a pool. */
export async function createFolder(ctx, pool = '') {
  await ready(ctx, ['storage', 'users']);
  const all = pools();
  if (!all.length) {
    if (await confirmDialog({ title: t('folder.create'), text: t('folder.need_pool'), ok: t('folder.to_storage') })) ctx.navigate('#/storage');
    return;
  }
  const send = (x, adopt) => post(API, { ...body(x), pool: x.pool, adopt }, { label: t('folder.task_create', { name: x.name.trim() }), timeout: SLOW });
  const v = await formDialog({
    title: t('folder.create'), testid: 'folder-form', wide: true, submit: { label: t('folder.create_ok') },
    fields: [
      nameField(''),
      { name: 'pool', label: t('folder.pool'), type: 'select', options: all.map(poolOption), value: pool || all[0].name, testid: 'folder-pool' },
      ...fields(null),
    ],
    onSubmit: async (x) => {
      try {
        await call(() => send(x, false));
      } catch (e) {
        if (e.code !== 'files_there') throw e;
        const yes = await confirmDialog({
          title: t('folder.adopt_title'), text: t('folder.adopt_text', { name: x.name.trim(), pool: poolTitle(x.pool) }), ok: t('folder.adopt_ok'), testid: 'folder-adopt',
        });
        if (!yes) return false;
        await call(() => send(x, true));
      }
      return x;
    },
  });
  if (!v) return;
  await store.refresh(['sharing']);
  const name = v.name.trim();
  const open = await dialog({
    title: t('folder.done_title', { name }), testid: 'folder-done', wide: true,
    body: h('div.stack', kv(addresses(ctx, name)), h('p', t('folder.done_text'))),
    buttons: [{ label: t('folder.open'), value: 'open', testid: 'folder-open' }, { label: t('common.close'), kind: 'primary', value: null }],
  });
  if (open) ctx.navigate(`#/shares/${enc(name)}`);
}

export const createButton = (ctx, { pool = '', kind = 'primary', small = false } = {}) => button({
  label: pool ? t('folder.create_here') : t('folder.create'), icon: 'plus', kind, small, testid: 'folder-create', onClick: () => createFolder(ctx, pool),
});

export async function changeFolder(ctx, f) {
  await ready(ctx, ['users']);
  const v = await formDialog({
    title: t('folder.change_title', { name: f.name }), intro: t('folder.change_intro'), testid: 'folder-form', wide: true, submit: { label: t('common.save') },
    fields: [nameField(f.name), ...fields(f)],
    onSubmit: (x) => call(() => put(`${API}/${f.id}`, body(x), { label: t('folder.task_change', { name: f.name }), timeout: SLOW })).then(() => x),
  });
  if (!v) return;
  toast(t('common.saved'), 'ok');
  await store.refresh(['sharing']);
  if (v.name.trim() !== f.name && ctx.alive()) ctx.navigate(`#/shares/${enc(v.name.trim())}`);
}

export async function moveFolder(ctx, f) {
  const to = pools().filter((p) => p.name !== f.pool);
  const v = await formDialog({
    title: t('folder.move_title', { name: f.name }), intro: t('folder.move_intro'), testid: 'folder-move-form', submit: { label: t('folder.move') },
    fields: [{ name: 'pool', label: t('folder.move_to'), type: 'select', options: to.map(poolOption), value: to[0] && to[0].name, testid: 'folder-pool' }],
    onSubmit: (x) => call(() => post(`${API}/${f.id}/move`, { pool: x.pool }, { label: t('folder.task_move', { name: f.name }), timeout: SLOW })).then(() => x),
  });
  if (v) await store.refresh(['sharing']);
}
export const canMove = (f) => pools().some((p) => p.name !== f.pool);

export async function removeFolder(ctx, f) {
  const v = await formDialog({
    title: t('folder.remove_title', { name: f.name }), testid: 'folder-remove-form', submit: { label: t('folder.remove'), kind: 'danger' },
    fields: [{
      name: 'files', label: t('folder.remove_files'), type: 'select', value: 'keep', testid: 'folder-files',
      hint: t('folder.remove_hint', { pool: poolTitle(f.pool) }),
      options: [{ value: 'keep', label: t('folder.files_keep') }, { value: 'erase', label: t('folder.files_erase') }],
    }],
  });
  if (!v) return;
  const run = (extra) => call(() => del(`${API}/${f.id}`, extra, { label: t('folder.task_remove', { name: f.name }), timeout: SLOW }));
  try {
    if (v.files === 'erase') {
      const ok = await withAdminPassword({
        intro: t('folder.erase_intro', { name: f.name }), submit: t('folder.erase_ok'),
        run: (pw) => run({ erase_files: true, admin_password: pw }),
      });
      if (!ok) return;
    } else await run({});
  } catch (e) {
    toast(errText(e), 'bad');
    return;
  }
  toast(v.files === 'erase' ? t('folder.erased') : t('folder.removed'), 'ok');
  if (ctx.alive()) ctx.navigate('#/shares');
  await store.refresh(['sharing']);
}

/** Alerts of a folder for its page. */
export function folderAlert(share) {
  const st = folderState(share);
  return st && st.text ? alert(st.level, st.text) : null;
}
