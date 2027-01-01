// SPDX-License-Identifier: MPL-2.0
// What the pages of containers share: words of the catalogue, ports, folders, requests and
// what the server finds wrong with an app (internal/apps: Problem).

import { ApiError, get, post, put } from '../api.js';
import { poolTitle, store } from '../store.js';
import { bytes, button, currentLang, dialog, errText, formDialog, h, num, obj, percent, shareTitle, t, uid } from '../ui.js';

export const enc = encodeURIComponent;
export const apps = () => store.data('apps')?.apps || [];
export const appOf = (id) => apps().find((a) => a.id === id) || null;
export const title = (a) => a.title || a.id;

/* ---- the catalogue ---- */

export const entries = () => store.data('catalog')?.apps || [];
export const entry = (id) => entries().find((x) => x.id === id) || null;
/** A text of the catalogue in the language of the page. */
export const words = (m) => m?.[currentLang()] || m?.en || '';
export const about = (a) => words(entry(a.catalog)?.about);
export const what = (a) => (a.catalog ? words(entry(a.catalog)?.what) : t('app.own'));
/** "4g" of a Compose file in bytes. */
export function sizeOf(text) {
  const m = /^([\d.]+)\s*([kmgt]?)b?$/i.exec(String(text || '').trim());
  return m ? Math.round(Number(m[1]) * 1024 ** ' kmgt'.indexOf(m[2].toLowerCase() || ' ')) : 0;
}

/* ---- where an app opens ---- */

export const urlOf = (a) => (a.web?.port ? `${a.web.https ? 'https' : 'http'}://${location.hostname}:${a.web.port}${a.web.path || '/'}` : '');
export const doorOf = (port) => `${location.hostname}:${port}`;
/** The container behind the page of an app, else its first one. */
export const front = (a) => a.services?.find((s) => s.ports?.some((p) => p.host === a.web?.port && (p.proto || 'tcp') === 'tcp')) || a.services?.[0];

// The same list as ReservedPorts of internal/apps; the server has the last word.
const SYSTEM = [22, 80, 443, 445, 3702, 5353, 5355, 5357, 8487, 9090];
/** Who has a port: 'system', the app itself or null. */
function holder(port, self, proto = 'tcp') {
  if (SYSTEM.includes(port)) return 'system';
  return apps().find((a) => a.id !== self && a.services?.some((s) => s.ports?.some((p) => p.host === port && (p.proto || 'tcp') === proto))) || null;
}
export function freePort(from, self, also = []) {
  let p = from < 1024 ? from + 8000 : from; // 80 → 8080, 443 → 8443
  while (p < 65535 && (holder(p, self) || also.includes(p))) p += 1;
  return p;
}
/** What is wrong with a port a person typed, '' when nothing is. */
export function portError(text, self, proto) {
  const port = Number(text);
  if (!/^\d+$/.test(String(text).trim()) || port < 1 || port > 65535) return t('app.port_bad');
  const who = holder(port, self, proto);
  if (!who) return '';
  const free = String(freePort(port + 1, self));
  return who === 'system' ? t('app.port_system', { port, free }) : t('app.port_taken', { port, name: title(who), free });
}

/* ---- load ---- */

const samples = new Map(); // id → { at, cpu, v }
/** The share of the whole processor since the reading before, or null while there was only one. */
export function cpuOf(a) {
  const at = store.get('apps').at;
  const now = a.status?.cpu;
  const was = samples.get(a.id);
  if (!now || a.status.state !== 'running') { samples.delete(a.id); return null; }
  if (!was || now < was.cpu) { samples.set(a.id, { at, cpu: now, v: null }); return null; }
  if (at - was.at >= 2000) samples.set(a.id, { at, cpu: now, v: Math.min(1, (now - was.cpu) / 1e6 / (at - was.at) / (store.data('system')?.cpus || 1)) });
  return samples.get(a.id).v;
}
/** The second reading comes soon: nobody waits for the usual turn to see the first number. */
export const secondReading = (ctx) => { const id = setTimeout(() => { if (ctx.alive()) ctx.refresh(['apps']); }, 2200); ctx.onCleanup(() => clearTimeout(id)); };
export const share = (v) => (v === null || v === undefined ? '—' : percent(v, v > 0 && v < 0.01 ? 1 : 0));

/** Steps of a limit of memory that make sense on this computer, with the one that is set now. */
export function memorySteps(now = 0) {
  const total = store.data('system')?.memory_total || 0;
  const list = [256, 512, 1024, 2048, 4096, 8192, 16384, 32768, 65536].map((m) => m * 2 ** 20).filter((m) => !total || m < total * 1.1);
  if (now && !list.includes(now)) list.push(now);
  return [...list.sort((a, b) => a - b), 0];
}
// Limits are set in binary steps, as Compose files do: 4g is "4 GB" here too.
export const limitSize = (m) => bytes(m / 1.073741824);
export const limitWord = (m) => (m ? limitSize(m) : t('app.no_limit'));
export const coresWord = (n) => (n ? t('app.cores', { n: num(n, Number.isInteger(n) ? 0 : 1) }) : t('app.no_limit'));

/* ---- requests ---- */

const refused = (code) => ({
  busy: t('app.busy'), pool_away: t('trouble.app_pool_away'), no_before: t('app.no_before'), no_job: t('app.no_job'), not_installed: t('app.not_installed'),
  name_taken: t('app.name_taken'), too_many: t('app.too_many'), files_there: t('app.files_there'), same_pool: t('app.move_here'),
})[code];
/** An error of a request with words a person can use. Problems of the app stay on it as `problems`. */
export function worded(e, self) {
  if (!(e instanceof ApiError)) return e;
  if (e.body?.problems?.length) {
    const out = new Error([...new Set(e.body.problems.map((p) => problemText(p, self)))].join(' '));
    out.problems = e.body.problems;
    return out;
  }
  const text = e.status === 409 && refused(e.message);
  return text ? new Error(text) : e;
}
/** A request about an app; the list is read again whatever came of it. */
export async function ask(run) {
  try { return await run(); } catch (e) { throw worded(e); } finally { await store.refresh(['apps']); }
}
export const act = (a, action, label, body = {}) => ask(() => post(`/api/v1/apps/${enc(a.id)}/${action}`, body, { label }));

/** The record of an app, to change and to send back: save(a, (record) => …). */
export function copyOf(a) {
  const { status, ...rest } = structuredClone(a);
  return rest;
}
/**
 * Sends a changed app; it starts again with the change. When the change could show the
 * passwords of the app, the administrator's own password is asked for first.
 * Resolves false when the person gave up at that question.
 */
export async function save(a, change, label = t('app.task_change', { name: title(a) })) {
  const next = copyOf(a);
  change(next);
  const send = (pw) => put(`/api/v1/apps/${enc(a.id)}`, pw ? { ...next, admin_password: pw } : next, { label });
  try { await send(); } catch (e) {
    if (!(e.status === 409 && e.message === 'password_needed')) { await store.refresh(['apps']); throw worded(e, a.id); }
    if (!await withPassword(t('app.password_why', { name: title(a) }), send)) return false;
  }
  await store.refresh(['apps']);
  return true;
}
/** Asks for the password of the administrator and runs with it; a wrong one is told at the field. */
export const withPassword = (intro, run) => formDialog({
  title: t('users.confirm_title'), intro, submit: { label: t('common.continue') }, testid: 'app-password',
  fields: [{ name: 'pw', label: t('users.your_password'), type: 'password', autocomplete: 'current-password', testid: 'admin-password', validate: (v) => (v ? '' : t('users.password_required')) }],
  onSubmit: async (v, f) => {
    try { return { done: await run(v.pw) }; } catch (e) {
      if (e.code !== 'wrong_admin_password') throw worded(e);
      f.setError('pw', errText(e));
      return false;
    }
  },
});

/* ---- what is wrong with an app ---- */

/** Words for a problem of internal/apps, at the field or at the line of the file. */
export function problemText(p, self) {
  const v = p.value || '';
  if (p.code === 'port_taken') {
    const [port, who] = v.split(' ');
    return t('app.port_taken', { port, name: who === 'system' ? t('app.the_system') : title(appOf(who) || { id: who }), free: freePort(Number(port) + 1, self) });
  }
  if (p.code === 'port_system') return t('app.port_system', { port: v, free: freePort(Number(v), self) });
  return ({
    id: t('app.p.title'), title: t('app.p.title'), services: t('app.p.services'), password_missing: t('app.p.password', { v }), env_value: t('app.p.env_value', { v }),
    name: t('app.p.name', { v }), twice: t('app.p.twice', { v }), image: t('app.p.image'), user: t('app.p.user', { v }), path: t('app.p.path', { v }), command: t('app.p.command'),
    env_name: t('app.p.env_name', { v }), port: t('app.port_bad'), port_local: t('app.p.port_local', { v }), port_address: t('app.p.port_address'),
    folder_missing: t('app.p.folder'), folder_pick: t('app.p.folder_pick', { v }), folder_closed: t('app.p.folder_closed', { v }), folder_read_only: t('app.p.folder_read_only'),
    folder_gone: t('app.p.folder_gone', { v }), file_mount: t('app.p.file_mount', { v }), empty_folder: t('app.p.empty_folder', { v }), health: t('app.p.health'), memory: t('app.p.memory'),
    cpus: t('app.p.cpus'), time: t('app.p.time', { v }), too_many: t('app.p.too_many'), no_service: t('app.p.no_service', { v }), no_health: t('app.p.no_health', { v }), loop: t('app.p.loop', { v }),
    unsupported: t('app.p.unsupported', { v }), external: t('app.p.external', { v }), one_network: t('app.p.one_network'), profile: t('app.p.profile', { v }), env_file: t('app.p.env_file'),
    build: t('app.p.build'), refused: /docker\.sock|podman\.sock/.test(v) ? t('app.p.socket') : t('app.p.refused', { v }), device: t('app.p.device', { v }), left_out: t('app.p.left_out', { v }),
    value: t('app.p.value', { v }), variable: t('app.p.variable', { v }), one_shot: t('app.p.one_shot'), always_runs: t('app.p.always_runs'), too_long: t('app.p.too_long'),
  })[p.code] || t('app.p.odd', { v: [p.code, v].filter(Boolean).join(' ') });
}

/* ---- folders ---- */

export const pools = () => (store.data('storage')?.pools || []).filter((p) => p.mounted !== false);
const shares = () => (store.data('sharing')?.shares || []).filter((s) => s.folder && /^\/var\/srv\/pools\//.test(s.path || ''));

/** The name of a folder of the server for a person, and where it is: { name, note }. */
export function folderWords(path) {
  const own = shares().find((s) => path === s.path || path.startsWith(`${s.path}/`));
  const [, pool, kind, ...rest] = /^\/var\/srv\/pools\/([^/]+)\/([^/]+)(?:\/(.*))?$/.exec(path) || [];
  const media = /^\/var\/srv\/media(?:\/([^/]+)(?:\/(.*))?)?$/.exec(path);
  const top = own ? shareTitle(own.name) : kind === 'photos' ? t('app.dir_photos') : kind === 'media' || media ? t('app.dir_media') : '';
  const tail = own ? path.slice(own.path.length + 1) : media ? media[2] || '' : rest.filter(Boolean).join('/');
  const at = own?.folder.pool || pool || media?.[1];
  const last = tail ? tail.split('/').pop() : top;
  return { name: last || path, note: [at ? poolTitle(at) : '', ...(tail ? [top, ...tail.split('/').slice(0, -1)] : [])].filter(Boolean).join(' / ') };
}

/** Folders of a pool that an app may be given, with the place of "Files" that can show what is inside. */
function tops(pool) {
  const places = store.data('places')?.places || [];
  const media = places.find((p) => p.kind === 'media');
  return [
    { path: `/var/srv/pools/${pool}/media`, place: media?.id, at: pool },
    { path: `/var/srv/pools/${pool}/photos` },
    ...shares().filter((s) => s.folder.pool === pool).map((s) => ({ path: s.path, place: (places.find((p) => p.id === s.folder.id) || places.find((p) => p.kind === 'folder' && p.name === s.folder.name))?.id, at: '' })),
  ];
}

/**
 * The window "Which folder?": resolves a path, 'own' for the app's own folder, or null.
 *   own    offer a folder that nobody else sees      write   asks whether files may be changed
 * With `write` it resolves { path, write }.
 */
export async function pickFolder({ title: head, value = '', own = false, write, submit }) {
  await store.refresh(['storage', 'sharing', 'places'].filter((k) => !store.data(k)));
  const name = uid('dir');
  let chosen = value;
  const row = (path, { sign = 'folder', label, note, place, at, depth = 0 }) => {
    const kids = h('ul.picks', { hidden: true });
    const id = uid('d');
    const open = place ? button({
      label: t('app.dir_open', { name: label }), icon: 'chevron-right', iconOnly: true, expanded: false,
      onClick: async (_, b) => {
        const show = kids.hidden;
        if (show && !kids.childElementCount) {
          const r = await get(`/api/v1/files/${enc(place)}/list?path=${enc(at)}`);
          const dirs = (r.entries || []).filter((e) => e.dir && !e.name.startsWith('.'));
          kids.append(...(dirs.length ? dirs.map((e) => row(`${path}/${e.name}`, { label: e.name, place, at: [at, e.name].filter(Boolean).join('/'), depth: depth + 1 })) : [h('li.mut', t('app.dir_none'))]));
        }
        kids.hidden = !show;
        b.setAttribute('aria-expanded', String(show));
      },
    }) : null;
    return h('li', h('div.app-dir', h('label', { for: id }, h('input', { type: 'radio', name, id, checked: path === chosen, onchange: () => { chosen = path; err.hidden = true; } }), obj(sign, 'ok', 'x24'), h('span', h('b', label), note ? h('small', note) : null)), open), place ? kids : null);
  };
  const err = h('p.er', { role: 'alert', hidden: true }, t('app.dir_choose'));
  const may = write === undefined ? null : h('label.tog', h('span', h('b', t('app.may_write')), h('small', t('app.may_write_hint'))), h('input', { type: 'checkbox', role: 'switch', checked: write, 'data-testid': 'may-write' }));
  const body = h('div.browse',
    own ? h('ul.picks', row('own', { sign: 'container', label: t('app.dir_own'), note: t('app.dir_own_hint') })) : null,
    pools().map((p) => [h('h3', obj('pool'), poolTitle(p.name), p.free ? h('small', t('common.free_meta', { v: bytes(p.free) })) : null),
      h('ul.picks', tops(p.name).map((x) => { const w = folderWords(x.path); return row(x.path, { label: w.name, place: x.place, at: x.at }); }))]),
    pools().length ? null : h('p.mut', t('app.no_pools')));
  return dialog({
    title: head, testid: 'pick-folder', body: h('div.stack', body, may, err),
    buttons: [{ label: t('common.cancel') }, {
      label: submit || t('app.dir_pick'), kind: 'primary', testid: 'confirm',
      onClick: () => { if (!chosen) { err.hidden = false; return false; } return may ? { path: chosen, write: may.querySelector('input').checked } : chosen; },
    }],
  });
}

/** One of several, as a list of large rows: picks('pool', [{ value, sign, label, note }], value) with .value(). */
export function picks(options, value, label) {
  const name = uid('pick');
  const el = h('ul.picks', { role: 'radiogroup', 'aria-label': label }, options.map((o) => h('li', h(`label${o.off ? '.no' : ''}`, h('input', { type: 'radio', name, value: o.value, checked: o.value === value, disabled: o.off }),
    o.sign ? obj(o.sign, 'ok', 'x24') : null, h('span', h('b', o.label), o.note ? h('small', o.note) : null)))));
  el.value = () => el.querySelector('input:checked')?.value || '';
  return el;
}
export const poolOptions = (here) => pools().map((p) => ({ value: p.name, sign: 'pool', label: poolTitle(p.name), off: p.name === here, note: p.name === here ? t('app.move_here') : p.free ? t('common.free_meta', { v: bytes(p.free) }) : '' }));

/** A line of a log is trouble when the program itself says so. */
export const lineLevel = (text) => (/\b(error|fatal|panic|critical|traceback|exception|exited with code [1-9])\b/i.test(text) || /Error:/.test(text) ? 'bad' : /\bwarn(ing)?\b/i.test(text) ? 'warn' : '');
export const logLines = (list, { service } = {}) => list.map((x) => h('li', { class: lineLevel(x.text) || null }, h('time', x.time || ''),
  h('span', lineLevel(x.text) === 'bad' ? h('span.vh', `${t('app.log_bad_mark')}: `) : null, service && x.service ? h('b', `${x.service} `) : null, x.text)));

/** A closing of the window a node is in, as if Esc was pressed. */
export const shut = (node) => node.closest('dialog')?.dispatchEvent(new Event('cancel', { cancelable: true }));
