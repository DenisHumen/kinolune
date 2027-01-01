// SPDX-License-Identifier: MPL-2.0
// Files of a person over the API (DIST-049): addresses, kinds of files, the words of errors and
// long work as a task of the dock. A place is one of GET /api/v1/files, a path goes from its top.

import { ApiError, del, get, post } from '../api.js';
import { currentLang, has, t, time } from '../i18n.js';
import { onSignOut, store } from '../store.js';
import { tasks } from '../tasks.js';
import { errText } from '../words.js';

const enc = encodeURIComponent;
const API = '/api/v1/files';
const url = (place, what, query = {}) => {
  const q = new URLSearchParams();
  for (const [k, v] of Object.entries(query)) for (const x of [v].flat()) if (x !== undefined && x !== '') q.append(k, x);
  return `${API}/${enc(place)}/${what}${q.size ? `?${q}` : ''}`;
};

export const join = (...parts) => parts.filter(Boolean).join('/');
export const dirOf = (path) => path.split('/').slice(0, -1).join('/');
export const baseOf = (path) => path.split('/').pop();

export const places = () => store.data('places')?.places || [];
export const placeOf = (id) => places().find((p) => p.id === id) || null;
/** The name of a place for a person. */
export const placeName = (p) => ({ home: t('files.home'), media: t('share.name.Media') })[p.kind] || p.name;
export const placeGlyph = (p) => ({ home: 'profile', media: 'movie' })[p.kind] || '';

export const fileUrl = (place, path, { version, download } = {}) => url(place, 'file', { path, version, download: download ? '1' : undefined });
export const uploadUrl = (place, x, offset) => url(place, 'upload', { path: x.path, size: x.size, time: x.time, taken: x.taken, offset });
export const list = (place, path, trash) => get(url(place, 'list', { path, trash: trash ? '1' : undefined }), { timeout: 60000 });
export const versions = (place, path) => get(url(place, 'versions', { path }), { timeout: 60000 }).then((r) => r.versions || []);
export const makeFolder = (place, path, name) => post(url(place, 'folder'), { path, name }, { label: t('files.task_folder', { name }) });

/** Saves through the browser: one file as it is, several things or a folder as one archive. */
export function download(place, dir, entries) {
  const one = entries.length === 1 && !entries[0].dir;
  const a = document.createElement('a');
  a.href = one ? fileUrl(place, join(dir, entries[0].name), { download: true }) : url(place, 'zip', { path: dir, name: entries.map((e) => e.name) });
  a.download = '';
  a.click();
}

/* ---- kinds: what the server shows in the page, the rest is only saved ---- */

const KINDS = {
  photo: 'jpg jpeg png gif webp avif bmp', movie: 'mp4 m4v webm mov mkv', music: 'mp3 m4a aac ogg opus flac wav', text: 'txt log md srt vtt nfo json csv yaml yml',
};
const SHOWN = new Map(Object.entries(KINDS).flatMap(([kind, list]) => list.split(' ').map((x) => [x, kind])));
const SIGNS = { photo: 'photo', movie: 'movie', music: 'music', text: 'doc' };
const ALSO = { heic: 'photo', heif: 'photo', raw: 'photo', dng: 'photo', tif: 'photo', tiff: 'photo', avi: 'movie', ts: 'movie', wmv: 'movie', mpg: 'movie', iso: 'hard-drive', zip: 'queue', '7z': 'queue', rar: 'queue', tar: 'queue', gz: 'queue', epub: 'book', fb2: 'book' };
const ext = (name) => (/\.([a-z0-9]+)$/i.exec(name)?.[1] || '').toLowerCase();
/** photo, movie, music, text or '' for what a browser is not given. */
export const shownAs = (name) => SHOWN.get(ext(name)) || '';
export const glyphOf = (e) => (e.dir ? 'folder' : SIGNS[shownAs(e.name)] || ALSO[ext(e.name)] || 'doc');

/* ---- errors ---- */

/** What went wrong with a file, and whether it is safe. */
export function fileError(e) {
  const code = typeof e === 'string' ? e : e instanceof ApiError ? e.code : '';
  return has(`files.err.${code}`) ? t(`files.err.${code}`) : typeof e === 'string' ? t('files.err.failed') : errText(e);
}

/* ---- work that may take long ---- */

const label = (word, name) => ({
  delete: () => t('files.task_delete', { name }), restore: () => t('files.task_restore', { name }), erase: () => t('files.task_erase', { name }), revert: () => t('files.task_revert', { name }),
  move: () => t('files.task_move', { name }), copy: () => t('files.task_copy', { name }), rename: () => t('files.task_rename', { name }),
}[word]());

/** Works under way: { id, label, progress, stopping }; the sheet of uploads shows them too. */
export const works = new Map();
const watchers = new Set();
let person = 0; // grows when somebody signs out: the works of the one before are not followed
export const onWorks = (fn) => { watchers.add(fn); return () => watchers.delete(fn); };
const told = () => { for (const fn of watchers) fn(); };
const wait = (ms) => new Promise((r) => { setTimeout(r, ms); });

/** Follows a work of the server to its end, in the dock too. Resolves with the ended work. */
async function follow(work, text) {
  const id = tasks.start({ label: text });
  const mine = { id: work.id, label: text };
  const whose = person;
  let misses = 0;
  while (!work.ended) {
    const p = work.progress;
    mine.progress = p?.total > 0 ? p.done / p.total : undefined;
    works.set(work.id, mine);
    told();
    tasks.update(id, { progress: mine.progress });
    await wait(1000);
    if (whose !== person) return { ...work, failed: [] };
    try {
      const now = ((await get('/api/v1/file-tasks')).tasks || []).find((x) => x.id === work.id);
      misses = 0;
      if (!now) break;
      work = now;
    } catch (e) {
      if (e.status === 401 || ++misses > 60) break;
    }
  }
  works.delete(mine.id);
  told();
  const failed = work.failed || [];
  // A name that is taken is a question to the person, not a failure.
  const wrong = failed.filter((f) => f.error !== 'exists');
  tasks.finish(id, !work.ended ? { error: t('files.err.unknown_end') } : wrong.length ? { error: failedWords(wrong) } : {});
  return { ...work, failed };
}
/** "No room. And 3 more." */
export const failedWords = (failed) => [fileError(failed[0].error), failed.length > 1 ? t('files.and_more', { n: failed.length - 1 }) : ''].filter(Boolean).join(' ');

/** act(place, 'move', { paths, … }, { name }) → the ended work: { path, failed: [{ path, error }] }. Throws when it could not start. */
export async function act(place, op, body, { name = '', word = op } = {}) {
  const text = label(word, name);
  let work;
  try { work = await post(url(place, `do/${op}`), body, { label: text, task: false }); } catch (e) {
    // A name that does not suit is said in its window; the log keeps only what broke.
    if (!['exists', 'bad_name'].includes(e.code)) tasks.finish(tasks.start({ label: text }), { error: fileError(e), status: e.status, code: e.code });
    throw e instanceof ApiError && e.status !== 401 ? Object.assign(new Error(fileError(e)), { code: e.code }) : e;
  }
  return follow(work, text);
}
export async function stopWork(id) {
  const w = works.get(id);
  if (w) { w.stopping = true; told(); }
  await del(`/api/v1/file-tasks/${enc(id)}`, undefined, { task: false });
}

/** Works begun before this page was loaded come back to the dock. */
let adopted = false;
onSignOut(() => { person += 1; adopted = false; works.clear(); told(); });
export async function adoptWorks() {
  if (adopted) return;
  adopted = true;
  const all = (await get('/api/v1/file-tasks').catch(() => null))?.tasks || [];
  const known = ['delete', 'restore', 'erase', 'move', 'copy', 'revert'];
  for (const w of all) if (!w.ended && !works.has(w.id)) follow(w, label(known.includes(w.op) ? w.op : 'move', baseOf(w.path || w.progress?.name || ''))).catch(() => {});
}

/** When a file changed: the hour today, else the day; the year only when it is not clear without it. */
export function day(s) {
  const d = new Date(s);
  if (Number.isNaN(d.getTime())) return '—';
  const age = Date.now() - d;
  if (d.toDateString() === new Date().toDateString()) return time(d);
  return new Intl.DateTimeFormat(currentLang(), { day: 'numeric', month: 'short', ...(age > 300 * 864e5 || age < 0 ? { year: 'numeric' } : {}) }).format(d);
}
/** The day and the hour: several copies of one file may be of one day. */
export const moment = (s) => (new Date(s).toDateString() === new Date().toDateString() ? day(s) : `${day(s)}, ${time(s)}`);
