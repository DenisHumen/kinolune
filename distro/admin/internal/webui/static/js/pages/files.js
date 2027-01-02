// SPDX-License-Identifier: MPL-2.0
// Files in the browser (DIST-049). browser() is the tab "Files" of a shared folder; the pages
// #/files are the same for the own folder and for a person who is not an administrator.

import { art, blank, button, closeMenus, failed, ghosts, h, icon, obj, openMenu, panel, seek, stale, t, tn, uid, bytes, keepFocus } from '../ui.js';
import { busy } from '../controls.js';
import { currentLang, time } from '../i18n.js';
import { nav } from '../dom.js';
import { onSignOut, store } from '../store.js';
import { adoptWorks, baseOf, day, download, fileError, fileUrl, glyphOf, join, list, placeGlyph, placeName, placeOf, places, shownAs } from './files-api.js';
import { erase, move, newFolder, past, remove, rename, restore } from './files-do.js';
import { addFiles, dropped, onUploaded, onUploads, pick, sheetHidden, showSheet, uploading } from './files-upload.js';
import { view } from './files-view.js';

const enc = encodeURIComponent;
const PART = 200; // things drawn at once
const PICTURE_MAX = 12 * 1024 * 1024; // the server makes no small pictures: larger ones get a sign

/** Lists seen in this session, so that going back is at once: key → { entries, more, at }. */
const kept = new Map();
onSignOut(() => kept.clear());
const keep = (key, x) => { kept.delete(key); kept.set(key, x); if (kept.size > 30) kept.delete(kept.keys().next().value); };

const compare = (key, dir) => {
  const names = new Intl.Collator(currentLang(), { numeric: true, sensitivity: 'base' });
  const by = { name: () => 0, size: (a, b) => a.size - b.size, time: (a, b) => new Date(a.time) - new Date(b.time) }[key];
  return (a, b) => (b.dir - a.dir) || (dir * (by(a, b) || names.compare(a.name, b.name)));
};

/** Pictures or a list: what the person chose, else by what is inside. */
const lookOf = (entries) => localStorage.getItem('files.look') || (entries.length && entries.filter((e) => e.dir || ['photo', 'movie'].includes(shownAs(e.name))).length * 2 > entries.length ? 'grid' : 'list');

const sign = (e) => (e.dir ? art.folder([]) : icon(glyphOf(e)));
const hasPicture = (e) => !e.dir && shownAs(e.name) === 'photo' && e.size <= PICTURE_MAX;
/** The picture itself; when it cannot be drawn, the sign of its kind. */
const picture = (id, path, e, big) => h('img', { src: `${fileUrl(id, join(path, e.name))}&t=${new Date(e.time).getTime()}`, alt: '', loading: 'lazy', decoding: 'async', onerror: (ev) => ev.target.replaceWith(big ? h('span.sign', sign(e)) : sign(e)) });
const note = (e) => (e.dir ? day(e.time) : t('files.note', { size: bytes(e.size, { zero: true }), when: day(e.time) }));

/** What changed last at the top of a place: a row of five for the page of a folder. An empty folder asks for files. */
export function newest(ctx, place, href) {
  const box = h('div');
  const write = place.write && !place.moving;
  list(place.id, '').then((r) => {
    if (!ctx.alive()) return;
    const all = r.entries.filter((e) => !e.hidden);
    const five = [...(all.some((e) => !e.dir) ? all.filter((e) => !e.dir) : all)].sort((a, b) => new Date(b.time) - new Date(a.time)).slice(0, 5);
    const open = (e) => { const shown = five.filter((x) => !x.dir); return view({ place: place.id, dir: '', entries: shown, at: shown.indexOf(e) }); };
    const inside = (e) => [h('span.im', hasPicture(e) ? picture(place.id, '', e, true) : h('span.sign', sign(e))), h('b', e.name), h('small', day(e.time))];
    if (five.length) box.replaceChildren(panel({ title: t('files.newest'), tools: h('a.ln', { href: href('') }, t('files.all'), icon('chevron-right')) }, h('ul.grid.five', five.map((e) => h('li', e.dir ? h('a.tile', { href: href(e.name) }, inside(e)) : h('button.tile', { type: 'button', onclick: () => open(e) }, inside(e)))))));
    else if (write) box.replaceChildren(h('div.drop-box.low', h('h2', t('files.first')), h('p.mut', t('files.first_add')), h('a.btn', { href: href('') }, t('files.to_files'))));
  }, () => { /* the tab "Files" says what is wrong */ });
  return box;
}

/**
 * browser(host, ctx, { id, path, bin, href(path, bin), top, go }) draws a folder of the place `id` into host.
 *   href  the address of a folder, or of a folder in the trash     top  the name of the first step
 *   go    an element of the head for the buttons "New folder" and "Upload"
 */
export function browser(host, ctx, { id, path = '', bin = false, href, top, go }) {
  const key = `${id}|${bin}|${path}`;
  let place = placeOf(id);
  let data = kept.get(key) || null;
  let error = null;
  let text = '';
  let hidden = false;
  let limit = PART;
  let choosing = false;
  let order = { key: 'name', dir: 1 };
  let last = null; // the thing ticked last, for a tick with Shift
  const chosen = new Set();

  const box = h('section.files', { 'aria-label': t('files.title'), 'data-testid': 'files' });
  const strip = h('div');
  const line = h('div.way-line');
  const body = h('div.files-body');
  const over = h('div.drop-over', { 'aria-hidden': 'true' }, h('p', icon('upload'), t('files.drop_here')));
  const bar = h('div');
  box.append(line, strip, body, bar, over);
  host.append(box);

  const all = () => (data?.entries || []).filter((e) => hidden || !e.hidden);
  const shown = () => all().filter((e) => !text || e.name.toLowerCase().includes(text)).sort(compare(order.key, order.dir));
  const write = () => Boolean(place?.write) && !place.moving && (bin || path || !place.top_closed);
  const look = () => (bin ? 'list' : lookOf(all()));
  const picked = () => all().filter((e) => chosen.has(e.name));
  /** A pool inside Media has a trash of its own: it is opened, not brought back. */
  const fixed = (e) => bin && place.kind === 'media' && !path && e.dir;

  /* ---- reading ---- */

  let reading = 0;
  async function read() {
    const mine = ++reading;
    try {
      const r = await list(id, path, bin);
      if (mine !== reading || !ctx.alive()) return;
      const same = data && !error && JSON.stringify(r) === JSON.stringify({ entries: data.entries, more: data.more });
      data = { entries: r.entries, more: r.more, at: Date.now() };
      keep(key, data);
      error = null;
      for (const n of chosen) if (!r.entries.some((e) => e.name === n)) chosen.delete(n);
      if (!same) draw(); else strip.replaceChildren();
    } catch (e) {
      if (mine !== reading || !ctx.alive() || e.status === 401) return;
      error = e;
      if (e.code === 'not_found' || e.code === 'gone' || e.code === 'denied') { data = null; kept.delete(key); }
      draw();
    }
  }

  /* ---- the line above: the way, search, look, trash ---- */

  const step = (label, to, here) => h('li', here ? h('span', { 'aria-current': 'page', 'data-testid': 'files-here', tabIndex: -1 }, label) : h('a', { href: to, onclick: () => { nav.focus = '.path [aria-current]'; } }, label), here ? null : icon('chevron-right'));
  function drawLine() {
    const parts = path.split('/').filter(Boolean);
    const way = h('nav', { 'aria-label': t('files.path') }, h('ol.path', step(top || placeName(place), href('', false), !bin && !parts.length),
      bin ? step(t('files.trash'), href('', true), !parts.length) : null,
      parts.map((p, i) => step(p, href(parts.slice(0, i + 1).join('/'), bin), i === parts.length - 1))));
    const now = look();
    const name = uid('look');
    const one = (v, label, ic) => h('label', { title: label }, h('input', { type: 'radio', name, value: v, checked: now === v, 'aria-label': label, onchange: () => { localStorage.setItem('files.look', v); draw(); line.querySelector(`input[value="${v}"]`)?.focus(); } }), h('span', icon(ic)));
    const find = seek({ label: t('files.find'), value: text, testid: 'files-find', onInput: (v) => { text = v.trim().toLowerCase(); limit = PART; drawBody(); } });
    find.addEventListener('keydown', (ev) => {
      if (ev.key !== 'Escape' || !text) return;
      ev.preventDefault();
      ev.stopPropagation();
      text = ev.target.value = '';
      drawBody();
    });
    line.replaceChildren(way, h('div.tools', find,
      bin ? null : h('button.chip.only-phone', { type: 'button', 'aria-pressed': String(choosing), onclick: (ev) => { choosing = !choosing; if (!choosing) chosen.clear(); ev.currentTarget.setAttribute('aria-pressed', String(choosing)); drawBody(); } }, icon('check'), t('files.choose')),
      bin || !place?.trash ? null : h('a.chip.bin', { href: href('', true), 'data-testid': 'files-trash' }, icon('delete'), t('files.trash')),
      bin ? null : h('fieldset.seg', h('legend.vh', t('files.look_as')), one('grid', t('files.as_pictures'), 'photo'), one('list', t('files.as_list'), 'list'))));
  }

  /* ---- a thing ---- */

  const files = () => shown().filter((e) => !e.dir);
  const act = async (fn) => { if (await fn()) { await read(); } };
  async function open(e) {
    if (e.dir) { nav.focus = '.path [aria-current]'; ctx.navigate(href(join(path, e.name), bin)); return; }
    const inRow = files();
    await view({ place: id, dir: path, entries: inRow, at: inRow.findIndex((x) => x.name === e.name) });
  }
  const isPool = (e) => place.kind === 'media' && !path && e.dir;
  function groups(e) {
    if (bin) {
      return [[
        e.dir ? { id: 'open', label: t('act.open'), icon: 'folder', onSelect: () => open(e) } : null,
        write() && !fixed(e) ? { id: 'restore', label: t('files.bring_back'), icon: 'history', onSelect: () => act(() => restore(place, path, [e])) } : null,
      ].filter(Boolean), write() ? [{ id: 'erase', label: t('files.erase'), icon: 'delete', danger: true, onSelect: () => act(() => erase(place, path, [e])) }] : []].filter((g) => g.length);
    }
    return [
      [{ id: 'open', label: t('act.open'), icon: glyphOf(e), onSelect: () => open(e) }, { id: 'download', label: t('files.download'), hint: e.dir ? t('files.as_zip') : undefined, icon: 'download', onSelect: () => download(id, path, [e]) }],
      [
        write() && !isPool(e) ? { id: 'rename', label: t('files.rename'), icon: 'edit', onSelect: () => act(() => rename(place, path, e)) } : null,
        write() && !isPool(e) ? { id: 'move', label: t('files.move'), icon: 'swap', onSelect: () => act(() => move(place, path, [e])) } : null,
        places().some((p) => p.write) ? { id: 'copy', label: t('files.copy'), icon: 'copy', onSelect: () => act(() => move(place, path, [e], true)) } : null,
        place.versions && !e.dir ? { id: 'past', label: t('files.past'), icon: 'history', onSelect: () => act(() => past(place, path, e)) } : null,
      ].filter(Boolean),
      write() && !isPool(e) ? [{ id: 'delete', label: t('files.delete'), hint: place.trash ? t('files.to_trash_hint') : undefined, icon: 'delete', danger: true, onSelect: () => act(() => remove(place, path, [e])) }] : [],
    ].filter((g) => g.length);
  }
  const menu = (at, e) => openMenu(at, groups(e), { title: e.name, label: t('common.actions_for', { name: e.name }), cls: 'acts-menu' });
  const more = (e) => {
    const b = button({ label: t('common.actions_for', { name: e.name }), icon: 'more', iconOnly: true, expanded: false, onClick: (_, el) => { if (el.getAttribute('aria-expanded') === 'true') closeMenus(); else menu(el, e); } });
    b.setAttribute('aria-haspopup', 'menu');
    return b;
  };
  function tick(e, on, shift) {
    const names = shown().slice(0, limit).map((x) => x.name);
    const a = names.indexOf(last), b = names.indexOf(e.name);
    for (const n of shift && a >= 0 ? names.slice(Math.min(a, b), Math.max(a, b) + 1) : [e.name]) chosen[on ? 'add' : 'delete'](n);
    last = e.name;
    for (const el of body.querySelectorAll('[data-key]')) {
      const yes = chosen.has(el.dataset.key);
      el.classList.toggle('on', yes);
      const box1 = el.querySelector('input[type="checkbox"]');
      if (box1) box1.checked = yes;
    }
    drawBar();
  }
  const check = (e) => {
    let shift = false;
    return h('label.check', { onclick: (ev) => { shift = ev.shiftKey; } }, h('input', { type: 'checkbox', checked: chosen.has(e.name), 'aria-label': t('table.pick_one', { name: e.name }), onclick: (ev) => { shift = ev.shiftKey; }, onchange: (ev) => tick(e, ev.target.checked, shift) }));
  };
  const img = (e, big) => picture(id, path, e, big);
  const canShow = (e) => !bin && hasPicture(e);
  const link = (e, cls, ...kids) => (e.dir ? h(`a${cls}`, { href: href(join(path, e.name), bin), 'data-testid': 'file', onclick: () => { nav.focus = '.path [aria-current]'; } }, kids) : h(`button${cls}`, { type: 'button', 'data-testid': 'file', onclick: () => { if (bin) return; open(e); }, 'aria-disabled': bin ? 'true' : null }, kids));
  const ctxMenu = (e) => (ev) => { ev.preventDefault(); ev.stopPropagation(); menu({ x: ev.clientX, y: ev.clientY }, e); };

  const tile = (e) => h('li', { 'data-key': e.name, class: chosen.has(e.name) ? 'on' : null, oncontextmenu: ctxMenu(e) },
    link(e, '.tile', h('span.im', canShow(e) ? img(e, true) : h('span.sign', sign(e))), h('b', e.name), h('small', note(e))), check(e), more(e));
  const row = (e) => h('tr', { role: 'row', 'data-key': e.name, class: chosen.has(e.name) ? 'on' : null, oncontextmenu: ctxMenu(e) },
    bin ? null : h('td.pick', { role: 'cell' }, check(e)),
    h('td.first', { role: 'cell', title: e.name }, link(e, '.nm', h('span.pic', e.dir ? obj('folder', 'ok', 'x24') : canShow(e) ? img(e) : icon(glyphOf(e))), h('span', h('b', e.name), h('small.only-phone', note(e))))),
    h('td', { role: 'cell' }, day(e.time)), h('td.n', { role: 'cell' }, e.dir ? '—' : bytes(e.size, { zero: true })),
    h('td.acts', { role: 'cell' }, h('span', bin && write() && !fixed(e) ? button({ label: t('files.bring_back'), small: true, testid: 'file-restore', ariaLabel: `${t('files.bring_back')}: ${e.name}`, onClick: () => act(() => restore(place, path, [e])) }) : null, more(e))));
  const sortable = (k, label, cls) => h('th', { role: 'columnheader', scope: 'col', class: cls, 'aria-sort': order.key === k ? (order.dir > 0 ? 'ascending' : 'descending') : null },
    h('button', { type: 'button', 'data-testid': `sort-${k}`, onclick: () => { order = { key: k, dir: order.key === k ? -order.dir : k === 'name' ? 1 : -1 }; drawBody(); body.querySelector(`[data-testid="sort-${k}"]`)?.focus(); } }, label, icon(order.key === k && order.dir < 0 ? 'chevron-down' : 'chevron-up', 'dir')));

  /* ---- the place itself ---- */

  const empty = () => {
    if (bin) return blank({ art: art.folder([], 'delete'), title: t('files.trash_empty'), text: t('files.trash_text') });
    if (!write()) return blank({ art: art.folder([]), title: t('files.nothing') });
    return h('div.drop-box', h('div.pic', art.folder([])), h('h2', path ? t('files.nothing') : t('files.first')), h('p.mut', ctx.isPhone() ? t('files.first_phone') : t('files.first_text')), button({ label: t('files.pick'), onClick: () => pick(id, path), testid: 'files-pick' }));
  };
  const up = () => h('a.btn', { href: href(path.split('/').slice(0, -1).join('/'), bin) }, t('files.up'));
  function trouble() {
    const c = error.code;
    if (path && (c === 'not_found' || c === 'gone')) return blank({ art: art.folder([]), title: t('files.gone'), text: t('files.gone_text'), action: up() });
    if (c === 'denied') return blank({ art: art.folder([], 'lock'), title: t('files.closed'), text: t('files.closed_text'), action: path ? up() : null });
    return failed({ title: t('files.failed'), text: `${t('files.safe')} ${fileError(error)}`, onRetry: () => read() });
  }
  function drawBody() {
    if (!data) { body.replaceChildren(error ? trouble() : ghosts(4)); return; }
    const entries = shown();
    const part = entries.slice(0, limit);
    const now = look();
    const secret = data.entries.length - data.entries.filter((e) => !e.hidden).length;
    const main = !entries.length ? (text ? h('p.none.mut', t('files.not_found')) : empty())
      : now === 'grid' ? h(`ul.grid${choosing ? '.choosing' : ''}`, part.map(tile))
        : h(`div.tbl.list${choosing ? '.choosing' : ''}`, h('table', { role: 'table', 'aria-label': t('files.title') },
          h('thead', { role: 'rowgroup' }, h('tr', { role: 'row' }, bin ? null : h('td.pick', { role: 'columnheader' }, h('span.vh', t('table.pick'))), sortable('name', t('files.name')), sortable('time', t('files.changed')), sortable('size', t('files.size'), 'n'), h('td.acts', { role: 'columnheader' }, h('span.vh', t('common.actions'))))),
          h('tbody', { role: 'rowgroup' }, part.map(row))));
    const rest = entries.length - part.length;
    keepFocus(body, () => body.replaceChildren(...[
      bin && entries.length ? h('div.bin-note', h('p.mut', t('files.trash_text')), write() && !path ? button({ label: t('files.empty'), kind: 'danger', testid: 'files-empty', onClick: () => act(() => erase(place, '', null)) }) : null) : null,
      main,
      rest > 0 ? button({ label: tn('files.show_more', rest), testid: 'files-more', onClick: () => { limit += PART; drawBody(); } }) : null,
      data.more ? h('p.mut', t('files.too_many')) : null,
      secret && !bin ? h('p.mut.secret', hidden ? t('files.hidden_shown') : tn('files.hidden', secret), ' ', h('button.ln', { type: 'button', onclick: () => { hidden = !hidden; draw(); } }, hidden ? t('files.hide_hidden') : t('files.show_hidden'))) : null,
    ].filter(Boolean)));
    drawBar();
  }
  function drawBar() {
    const now = picked();
    if (!now.length) { bar.replaceChildren(); return; }
    const one = (label, ic, fn, testid, danger) => h(`button${danger ? '.danger' : ''}`, { type: 'button', 'aria-label': label, 'data-testid': testid, onclick: (ev) => busy(ev.currentTarget, () => act(async () => { const ok = await fn(picked()); if (ok) chosen.clear(); return ok; })) }, icon(ic), h('span', label));
    const pool = now.some(isPool);
    keepFocus(bar, () => bar.replaceChildren(h('div.pickbar.glass', { role: 'toolbar', 'aria-label': t('table.picked_label') }, h('b', { 'aria-live': 'polite' }, t('table.picked', { n: now.length })),
      one(t('files.download'), 'download', async (x) => { download(id, path, x); return false; }, 'picked-download'),
      write() && !pool ? one(t('files.move'), 'swap', (x) => move(place, path, x), 'picked-move') : null,
      places().some((p) => p.write) ? one(t('files.copy'), 'copy', (x) => move(place, path, x, true), 'picked-copy') : null,
      write() && !pool ? one(t('files.delete'), 'delete', (x) => remove(place, path, x), 'picked-delete', true) : null,
      button({ label: t('table.unpick'), icon: 'close', iconOnly: true, onClick: () => { chosen.clear(); drawBody(); body.querySelector('[data-testid="file"]')?.focus(); } }))));
  }
  function drawGo() {
    if (!go) return;
    const nodes = bin || !write() ? [] : [
      button({ label: t('files.upload'), icon: 'upload', kind: 'primary', testid: 'upload', onClick: () => pick(id, path) }),
      button({ label: t('files.new_folder'), testid: 'folder-new', onClick: async () => { const name = await newFolder(id, path); if (name) { await read(); } } }),
      uploading() && sheetHidden() ? button({ label: tn('files.uploading', uploading()), testid: 'uploads-show', onClick: () => showSheet() }) : null,
    ].filter(Boolean);
    keepFocus(go, () => go.replaceChildren(...nodes));
  }
  function draw() {
    const a = document.activeElement;
    const inFind = a?.dataset.testid === 'files-find' ? [a.selectionStart, a.selectionEnd] : null;
    keepFocus(line, drawLine);
    if (inFind) line.querySelector('[data-testid="files-find"]').setSelectionRange(...inFind);
    strip.replaceChildren(...(error && data && !store.health.offline ? [stale({ title: t('state.stale'), text: t('state.stale_text', { time: time(data.at) }), onRetry: read })] : place?.moving ? [h('p.mut.moving', icon('lock'), t('files.moving_text'))] : []));
    drawBody();
  }

  /* ---- files dropped from the computer ---- */

  let depth = 0;
  const has = (ev) => write() && !bin && [...ev.dataTransfer.types].includes('Files');
  const light = (on) => { depth = on ? depth : 0; box.classList.toggle('over', on); };
  box.addEventListener('dragenter', (ev) => { if (has(ev)) { ev.preventDefault(); depth++; light(true); } });
  box.addEventListener('dragover', (ev) => { if (has(ev)) { ev.preventDefault(); ev.dataTransfer.dropEffect = 'copy'; } });
  box.addEventListener('dragleave', () => { if (--depth <= 0) light(false); });
  box.addEventListener('drop', async (ev) => { if (!has(ev)) return; ev.preventDefault(); light(false); addFiles(id, path, await dropped(ev)); });
  // A file dropped past the place must not replace the page.
  const past1 = (ev) => { if ([...ev.dataTransfer.types].includes('Files')) ev.preventDefault(); };
  for (const type of ['dragover', 'drop']) { addEventListener(type, past1); ctx.onCleanup(() => removeEventListener(type, past1)); }

  let later = 0;
  const soon = () => { clearTimeout(later); later = setTimeout(() => { if (ctx.alive()) read(); }, 400); };
  ctx.onCleanup(() => clearTimeout(later));
  ctx.onCleanup(onUploaded((p, dir) => { if (p === id && !bin && (dir === path || dir.startsWith(path ? `${path}/` : ''))) soon(); }));
  let busyNow = '';
  ctx.onCleanup(onUploads(() => { const s = `${uploading() > 0}${sheetHidden()}`; if (s !== busyNow) { busyNow = s; drawGo(); } }));
  addEventListener('files-changed', soon);
  ctx.onCleanup(() => removeEventListener('files-changed', soon));
  ctx.every(20000, () => { if (!document.querySelector('dialog[open], .menu')) return read(); return null; });
  ctx.watch(['places'], () => {
    const now = placeOf(id);
    if (!now || JSON.stringify(now) === JSON.stringify(place)) return;
    place = now;
    drawGo();
    draw();
  });

  adoptWorks();
  drawGo();
  draw();
  read();
}

/* ---- pages #/files ---- */

const placeHref = (p) => `#/files/${enc(p.id)}`;
export const hrefIn = (base) => (path, bin) => (bin ? `${base}/bin${path ? `/${enc(path)}` : ''}` : path ? `${base}/at/${enc(path)}` : base);

/** The head of a folder with its files: a small picture, the name, a line, the buttons. */
export const filesHead = ({ picture, title, note }) => {
  const go = h('div.go');
  return { el: h('section.fhead', h('div.pic', picture), h('div.words', h('h1', { tabIndex: -1 }, title), h('p.mut', note)), go), go };
};
const placeNote = (p) => (p.kind === 'home' ? t('files.home_note') : p.moving ? t('files.moving') : p.write ? t('files.can_write') : t('files.only_look'));
const placeArt = (p) => art.folder([], placeGlyph(p) || undefined);

/** Waits for the places; false when there is nothing to show (then it has said why). */
export async function needPlaces(main, ctx) {
  if (store.get('places').status === 'loading' || !store.data('places')) await store.refresh(['places']);
  if (!ctx.alive()) return false;
  const s = store.get('places');
  if (s.data) return true;
  main.append(s.status === 'off' ? blank({ art: art.folder([]), title: t('files.no_helper'), text: t('files.no_helper_text'), level: 1 })
    : failed({ title: t('files.failed'), text: t('files.safe'), error: s.error, onRetry: () => ctx.navigate(location.hash) }));
  return false;
}

export async function placesPage(main, ctx) {
  if (!await needPlaces(main, ctx)) return;
  const box = h('div.live');
  main.append(h('section.hero', { 'data-testid': 'places' }, h('div.words', h('h1.t2', { tabIndex: -1 }, t('files.title')), h('p.mut', t('files.lead')))), h('div.body', box));
  ctx.setTitle(t('files.title'));
  let drawn = '';
  ctx.watch(['places'], () => {
    const all = places();
    const sig = JSON.stringify(all);
    if (sig === drawn) return;
    drawn = sig;
    keepFocus(box, () => box.replaceChildren(all.length ? h('ul.places', all.map((p) => h('li', h('a', { href: placeHref(p), 'data-testid': `place-${p.id}` }, placeArt(p), h('b', placeName(p)), h('small', placeNote(p)))))) : blank({ art: art.folder([]), title: t('files.no_places'), text: t('files.no_places_text') })));
  });
}

export async function placePage(main, ctx, { bin = false } = {}) {
  if (!await needPlaces(main, ctx)) return;
  const p = placeOf(ctx.params.place);
  if (!p) { main.append(blank({ art: art.folder([]), title: t('files.no_place'), text: t('files.no_place_text'), action: h('a.btn', { href: '#/files' }, t('files.places')), level: 1 })); ctx.setTitle(t('files.title')); return; }
  const head = filesHead({ picture: placeArt(p), title: placeName(p), note: placeNote(p) });
  const body = h('div.body');
  main.append(head.el, body);
  ctx.setTitle(placeName(p), ctx.params.path ? baseOf(ctx.params.path) : bin ? t('files.trash') : '');
  browser(body, ctx, { id: p.id, path: ctx.params.path || '', bin, href: hrefIn(placeHref(p)), go: head.go });
}
export const placeBin = (main, ctx) => placePage(main, ctx, { bin: true });
