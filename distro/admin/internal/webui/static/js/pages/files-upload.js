// SPDX-License-Identifier: MPL-2.0
// Uploads: one file after another, each goes on from the byte the server has. They live as long as
// this tab, on every page; the sheet at the lower right shows them and the work of the server.
//   addFiles(place, dir, [{ file, rel }])   pick(place, dir) asks for files   dropped(event) → files and folders
//   onUploaded(fn(place, dir))              a file has come into that folder

import { ApiError, del, get, send } from '../api.js';
import { button } from '../controls.js';
import { h } from '../dom.js';
import { bytes, percent, t, tn } from '../i18n.js';
import { icon } from '../icons.js';
import { bar } from '../kit.js';
import { onSignOut } from '../store.js';
import { tasks } from '../tasks.js';
import { dirOf, fileError, glyphOf, join, onWorks, stopWork, uploadUrl, works } from './files-api.js';

const PART = 32 * 1024 * 1024;
const JUNK = /^(\.DS_Store|Thumbs\.db|desktop\.ini|\._.*)$/i;
const SHOWN = 40; // rows of the sheet
const ACTIVE = ['wait', 'run', 'lost'];

let items = []; // { id, place, path, name, file, size, time, taken, state, have, error }
let seq = 0;
let pumping = false;
let hidden = false;
let dock = null;
const done = new Set();
export const onUploaded = (fn) => { done.add(fn); return () => done.delete(fn); };
const changed = new Set();
/** fn() runs when uploads start, end or the sheet is hidden. */
export const onUploads = (fn) => { changed.add(fn); return () => changed.delete(fn); };
export const uploading = () => items.filter((x) => ACTIVE.includes(x.state) || x.state === 'taken').length;
export const sheetHidden = () => hidden;
export function showSheet() { hidden = false; draw(true); sheet?.querySelector('button')?.focus(); }

const wait = (ms) => new Promise((r) => { setTimeout(r, ms); });

/* ---- one file ---- */

const set = (x, state, error = '') => { x.state = state; x.error = error; draw(true); };

async function run(x) {
  for (;;) {
    x.stop = new AbortController();
    try {
      let r = await get(uploadUrl(x.place, x), { timeout: 30000, signal: x.stop.signal });
      x.have = r.have || 0;
      if (x.state !== 'run') set(x, 'run');
      while (!r.done) {
        const from = x.have;
        r = await send(uploadUrl(x.place, x, from), x.file.slice(from, from + PART), { signal: x.stop.signal, onProgress: (n) => { x.have = from + n; draw(); } });
        x.have = r.have ?? x.size;
      }
      x.have = x.size;
      set(x, 'done');
      for (const fn of done) fn(x.place, dirOf(x.path));
      return;
    } catch (e) {
      if (x.state === 'gone') return;
      if (!(e instanceof ApiError) || e.status === 401) { set(x, 'failed', fileError(e)); return; }
      if (e.code === 'exists') { set(x, 'taken'); return; }
      if (e.code === 'offset' && ++x.odd < 5) continue;
      // The same file is coming from another window: wait for it as for the connection.
      if (!['network', 'timeout', 'busy', 'http_502', 'http_504'].includes(e.code)) { set(x, 'failed', fileError(e)); return; }
      // The browser says "network" for a file it cannot read any more, too.
      try { await x.file.slice(0, 1).arrayBuffer(); } catch { set(x, 'failed', t('files.err.unreadable')); return; }
      set(x, 'lost');
      await wait(3000);
      if (x.state !== 'lost') return;
    }
  }
}

async function pump() {
  if (pumping) return;
  pumping = true;
  for (let x; (x = items.find((y) => y.state === 'wait'));) { x.state = 'run'; draw(true); await run(x); }
  pumping = false;
  draw(true);
}

/** Puts files into the line. rel is the path from the folder, for a folder that was dropped. */
export function addFiles(place, dir, files) {
  const good = files.filter(({ file }) => !JUNK.test(file.name));
  if (!good.length) return;
  if (!uploading()) items = [];
  for (const { file, rel } of good) {
    items.push({ id: ++seq, place, path: join(dir, rel || file.name), name: file.name, file, size: file.size, time: file.lastModified || 0, taken: '', state: 'wait', have: 0, error: '', odd: 0 });
  }
  hidden = false;
  draw(true);
  pump();
}

function drop(x) {
  const ours = ['run', 'lost', 'taken', 'wait'].includes(x.state);
  x.state = 'gone';
  x.stop?.abort();
  items = items.filter((y) => y !== x);
  // What has arrived is forgotten; if it cannot be said now, the server does it in a week.
  if (ours && x.have) del(uploadUrl(x.place, x), undefined, { task: false }).catch(() => {});
  draw(true);
}
const answer = (list, taken) => { for (const x of list) Object.assign(x, { taken, state: 'wait', error: '' }); draw(true); pump(); };
const again = (x) => { Object.assign(x, { state: 'wait', error: '', odd: 0 }); draw(true); pump(); };

/** Asks for files; resolves at once, the line goes on by itself. */
export function pick(place, dir) {
  const input = h('input', { type: 'file', multiple: true });
  input.addEventListener('change', () => addFiles(place, dir, [...input.files].map((file) => ({ file }))));
  input.click();
}

/** The files and folders of a drop, with their paths. Call it inside the event. */
export async function dropped(ev) {
  const roots = [...ev.dataTransfer.items].filter((i) => i.kind === 'file').map((i) => i.webkitGetAsEntry?.() || i.getAsFile());
  const out = [];
  const walk = async (e, at) => {
    if (e instanceof File) { out.push({ file: e }); return; }
    if (e.isFile) { out.push({ file: await new Promise((ok, no) => { e.file(ok, no); }), rel: join(at, e.name) }); return; }
    const reader = e.createReader();
    for (;;) { // it gives a hundred at a time
      const part = await new Promise((ok, no) => { reader.readEntries(ok, no); });
      if (!part.length) break;
      for (const x of part) await walk(x, join(at, e.name));
    }
  };
  for (const e of roots) if (e) await walk(e, '').catch(() => {});
  return out;
}

/* ---- the sheet ---- */

let sheet = null;
let drawnAt = 0;
let later = 0;
let leave = 0;
const rows = new Map(); // id → { el, sig }

const count = (...states) => items.filter((x) => states.includes(x.state)).length;
const total = () => { const live = items.filter((x) => x.state !== 'failed'); const all = live.reduce((n, x) => n + x.size, 0); return all ? live.reduce((n, x) => n + (x.state === 'taken' ? 0 : x.have), 0) / all : 0; };
const title = () => {
  const now = count(...ACTIVE);
  if (now) return tn('files.uploading', now);
  if (count('taken')) return t('files.need_answer');
  if (count('failed')) return tn('files.not_uploaded', count('failed'));
  return items.length ? tn('files.uploaded', count('done')) : t('files.server_works');
};
const small = (x) => ({
  wait: t('files.in_line'), lost: t('files.lost'), taken: t('files.taken'), failed: x.error, done: bytes(x.size, { zero: true }),
  run: t('files.part_of', { p: percent(x.size ? x.have / x.size : 1), size: bytes(x.size, { zero: true }) }),
}[x.state]);

function rowOf(x) {
  const ico = (label, ic, onClick, testid) => button({ label: `${label}: ${x.name}`, icon: ic, iconOnly: true, onClick, testid });
  return h(`li.${x.state}`, { 'data-key': String(x.id) }, icon(x.state === 'done' ? 'check' : glyphOf({ name: x.name })),
    h('span', h('b', x.name), h('small', small(x)), ['run', 'lost'].includes(x.state) ? bar(0) : null,
      x.state === 'taken' ? h('span.up-two', button({ label: t('files.replace'), small: true, testid: 'upload-replace', onClick: () => answer([x], 'replace') }), button({ label: t('files.keep_both'), small: true, testid: 'upload-keep', onClick: () => answer([x], 'keep') })) : null),
    x.state === 'failed' ? ico(t('common.retry'), 'refresh', () => again(x), 'upload-retry') : null,
    x.state === 'done' ? null : ico(x.state === 'failed' ? t('files.forget') : t('files.stop'), 'close', () => drop(x), 'upload-stop'));
}
const workRow = (w) => h('li.work', { 'data-key': w.id }, icon('swap'), h('span', h('b', w.label), h('small', w.stopping ? t('files.stopping') : percent(w.progress) === '—' ? t('task.running') : percent(w.progress)), bar(0)),
  w.stopping ? null : button({ label: `${t('files.stop')}: ${w.label}`, icon: 'close', iconOnly: true, testid: 'work-stop', onClick: () => stopWork(w.id) }));

/** Draws at most five times a second; rows stay in place, so that a click never misses its button. */
function draw(now = false) {
  if (!now && Date.now() - drawnAt < 200) { later ||= setTimeout(() => { later = 0; draw(true); }, 200); return; }
  drawnAt = Date.now();
  sync();
  for (const fn of changed) fn();
  if (hidden || (!items.length && !works.size)) { sheet?.remove(); sheet = null; rows.clear(); return; }
  if (!sheet) {
    sheet = h('section.sending.glass', { 'aria-label': t('files.sheet'), 'data-testid': 'uploads' },
      h('header', h('h2', { 'aria-live': 'polite' }), button({ label: t('files.hide'), icon: 'close', iconOnly: true, testid: 'uploads-hide', onClick: hide })), h('div.up-all'), h('ul'), h('p.mut.up-more', { hidden: true }));
    sheet.addEventListener('keydown', (ev) => { if (ev.key === 'Escape') { ev.preventDefault(); ev.stopPropagation(); hide(); } });
    document.body.append(sheet);
  }
  // All is well and nobody looks at it: the sheet leaves by itself.
  const well = !works.size && items.every((x) => x.state === 'done');
  if (!well) { clearTimeout(leave); leave = 0; } else leave ||= setTimeout(goAway, 6000);
  const head = sheet.querySelector('h2');
  if (head.textContent !== title()) head.textContent = title();
  const asked = items.filter((x) => x.state === 'taken');
  const all = sheet.querySelector('.up-all');
  if (all.childElementCount !== (asked.length > 1 ? 2 : 0)) {
    all.replaceChildren(...(asked.length > 1 ? [button({ label: t('files.replace_all'), small: true, onClick: () => answer(items.filter((x) => x.state === 'taken'), 'replace') }),
      button({ label: t('files.keep_all'), small: true, onClick: () => answer(items.filter((x) => x.state === 'taken'), 'keep') })] : []));
  }
  const rank = { taken: 0, failed: 1, lost: 2, run: 2, wait: 3, done: 4 };
  const list = [...works.values(), ...[...items].sort((a, b) => rank[a.state] - rank[b.state] || a.id - b.id)];
  const keep = new Set();
  const ul = sheet.querySelector('ul');
  list.slice(0, SHOWN).forEach((x, i) => {
    const sig = x.label ? `w${x.stopping}` : `${x.state}${x.error}`;
    let r = rows.get(x.id);
    if (!r || r.sig !== sig) {
      const el = x.label ? workRow(x) : rowOf(x);
      const had = r?.el.contains(document.activeElement);
      r?.el.replaceWith(el);
      r = { el, sig };
      rows.set(x.id, r);
      if (had) (el.querySelector('button') || sheet.querySelector('button')).focus();
    }
    const v = x.label ? x.progress : x.size ? x.have / x.size : 0;
    r.el.querySelector('.bar .u9')?.setAttribute('width', (Math.min(1, v || 0) * 100).toFixed(1));
    if (x.state === 'run') r.el.querySelector('small').textContent = small(x);
    else if (x.label && !x.stopping && v !== undefined) r.el.querySelector('small').textContent = percent(v);
    if (ul.children[i] !== r.el) ul.insertBefore(r.el, ul.children[i] || null);
    keep.add(x.id);
  });
  for (const [id, r] of rows) if (!keep.has(id)) { r.el.remove(); rows.delete(id); }
  const more = sheet.querySelector('.up-more');
  more.hidden = list.length <= SHOWN;
  more.textContent = list.length > SHOWN ? t('files.and_more', { n: list.length - SHOWN }) : '';
}
function goAway() {
  leave = 0;
  if (!sheet || works.size || items.some((x) => x.state !== 'done')) return;
  if (sheet.matches(':hover, :focus-within')) { leave = setTimeout(goAway, 2000); return; }
  items = [];
  draw(true);
}
function hide() {
  if (!uploading()) items = [];
  hidden = Boolean(items.length || works.size);
  draw(true);
  document.querySelector('[data-testid="upload"]')?.focus({ preventScroll: true });
}

/** One task of the dock for the whole line. */
function sync() {
  const now = count(...ACTIVE);
  if (now && !dock) dock = tasks.start({ label: tn('files.task_upload', now) });
  if (!dock) return;
  if (now) tasks.update(dock, { label: tn('files.task_upload', now), progress: total() });
  else {
    const bad = items.filter((x) => x.state === 'failed');
    tasks.update(dock, { label: tn('files.task_upload', Math.max(1, items.length)) });
    tasks.finish(dock, bad.length ? { error: `${bad[0].name}: ${bad[0].error}` } : {});
    dock = null;
  }
}

// New work of the server opens the sheet; work that only goes on leaves it as the person set it.
const seen = new Set();
onWorks(() => { for (const id of works.keys()) if (!seen.has(id)) { seen.add(id); hidden = false; } draw(true); });
onSignOut(() => { for (const x of items) { x.state = 'gone'; x.stop?.abort(); } items = []; draw(true); });
addEventListener('beforeunload', (ev) => { if (count(...ACTIVE)) ev.preventDefault(); });
