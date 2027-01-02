// SPDX-License-Identifier: MPL-2.0
// The wall of covers (#/library): films and shows, what came last first. The media server lists them
// apart, so "All" is two lists merged by the day a thing was added. Only what is on the screen is read:
// a page of each list, more on a button.

import { get } from '../api.js';
import { onSignOut, store } from '../store.js';
import { button, failed, h, keepFocus, num, seek, stale, t, tally, time, toast } from '../ui.js';
import { away, poster } from './library-item.js';
import { MEDIA } from './library-ask.js';
import { image, itemUrl, keep, kept, mediaError, noCover, onChanged } from './library-parts.js';

const PAGE = 30;
const FOUND = 100; // what one search gives at most
const EPISODES = 12; // episodes among them, each with the name of its show

/* ---- the lists ---- */

/** { all, film, show } → how many; null while not known. Home videos are never among them: they are seen in the app. */
export function counts() {
  const all = store.data('libraries')?.libraries;
  if (!all) return null;
  const sum = (key) => all.reduce((n, l) => n + (l[key] || 0), 0);
  const n = { film: sum('movies'), show: sum('shows') };
  return { ...n, all: n.film + n.show };
}
const KIND = { film: 'movie', show: 'show' }; // as the server calls them

/** One kind of the wall: shown so far, and the heads of its lists that wait for their turn. */
function listOf(kind) {
  const from = (kind === 'all' ? ['movie', 'show'] : [KIND[kind]]).map((what) => ({ what, rest: [], read: 0, total: Infinity }));
  const seen = new Set();
  const me = { items: [], get total() { return from.reduce((n, s) => n + (Number.isFinite(s.total) ? s.total : 0), 0); }, get more() { return from.some((s) => s.rest.length || s.read < s.total); }, at: 0 };
  const fill = async (s, limit) => {
    const r = await get(`${MEDIA}/items?kind=${s.what}&sort=added&desc=true&offset=${s.read}&limit=${limit}`);
    s.total = r.total;
    s.read += r.items.length;
    if (!r.items.length) s.total = s.read; // the library became smaller while it was read
    s.rest.push(...keep(r.items));
  };
  /** Shows `n` more: the newest head of all lists each time, so every list has to have one. */
  me.next = async (n) => {
    for (let got = 0; got < n;) {
      await Promise.all(from.filter((s) => !s.rest.length && s.read < s.total).map((s) => fill(s, Math.min(500, Math.max(PAGE, n - got)))));
      let best = null;
      for (const s of from) if (s.rest.length && (!best || (s.rest[0].added_ms || 0) > (best.rest[0].added_ms || 0))) best = s;
      if (!best) break;
      const x = best.rest.shift();
      if (seen.has(x.id)) continue;
      seen.add(x.id);
      me.items.push(x);
      got += 1;
    }
    me.at = Date.now();
    return me;
  };
  return me;
}

/* What was read stays while the person looks at a film and comes back. */
const lists = new Map();
const fresh = { kind: 'all', text: '', hits: null, y: 0, film: '' };
const seat = { ...fresh };
onSignOut(() => { lists.clear(); Object.assign(seat, fresh); });
/** The film a person came back from: its cover takes the focus again. */
export const leaveFor = (id) => { seat.film = id; };

/* ---- the wall ---- */

const KINDS = () => [['all', t('library.kind_all')], ['film', t('library.kind_films')], ['show', t('library.kind_shows')]];
const fits = (x, kind) => kind === 'all' || x.kind === KIND[kind];
const soon = () => h('div.soon', { 'aria-busy': 'true' }, h('p.vh', { role: 'status' }, t('common.loading')), h('ul.posters.wall', { 'aria-hidden': 'true' }, Array.from({ length: 10 }, () => h('li', noCover()))));

export function wall(body, ctx) {
  // What was typed stays for the way back from a film only.
  if (!seat.film) Object.assign(seat, { text: '', hits: null });
  const chips = h('div.chips', { role: 'group', 'aria-label': t('library.show_kind') });
  const light = h('div.lamp', { 'aria-hidden': 'true' });
  const place = h('div.covers');
  const told = h('p.vh', { role: 'status' });
  let asked = 0;
  let timer = 0;
  let hits = seat.hits; // what the search gave, for seat.text
  let broke = null;
  let sig = '';

  const find = seek({ label: t('library.find'), value: seat.text, testid: 'library-find', onInput: (v) => { seat.text = v.trim(); hits = null; clearTimeout(timer); asked += 1; if (seat.text) timer = setTimeout(search, 250); else draw(); } });
  const input = find.querySelector('input');
  input.addEventListener('keydown', (ev) => { if (ev.key === 'Escape' && input.value) { ev.preventDefault(); input.value = ''; input.dispatchEvent(new Event('input')); } });

  const tools = h('div.bar2', chips, find);

  function drawChips() {
    const n = counts();
    const list = KINDS().filter(([id]) => n && (id === 'all' || n[id]));
    if (n && seat.kind !== 'all' && !n[seat.kind]) choose('all');
    chips.hidden = list.length < 3;
    keepFocus(chips, () => chips.replaceChildren(...list.map(([id, word]) => h('button.chip', { type: 'button', 'aria-pressed': String(id === seat.kind), 'data-testid': `library-kind-${id}`, onclick: () => choose(id) }, word, tally(num(n[id]))))));
  }
  function choose(kind) {
    if (seat.kind === kind) return;
    seat.kind = kind;
    drawChips();
    if (hits) { draw(); return; }
    if (lists.get(kind)?.at) draw(); else { place.replaceChildren(soon()); sig = ''; }
    load();
  }

  /** Reads the kind again as far as it is open; a late answer for another kind is dropped. */
  async function load() {
    const kind = seat.kind;
    const mine = ++asked;
    const open = lists.get(kind)?.items.length || 0;
    try {
      const again = await listOf(kind).next(Math.max(PAGE, open));
      // "Show more" may have opened the list further meanwhile.
      const grown = (lists.get(kind)?.items.length || 0) - Math.max(PAGE, open);
      if (grown > 0) await again.next(grown);
      if (!ctx.alive()) return;
      broke = null;
      lists.set(kind, again);
      if (mine === asked && !seat.text) draw();
    } catch (e) {
      if (!ctx.alive() || mine !== asked || e.status === 401) return;
      broke = e;
      if (!seat.text) draw();
    }
  }
  async function more() {
    const list = lists.get(seat.kind);
    const from = list.items.length;
    try { await list.next(PAGE); } catch (e) { if (e.status !== 401) toast(mediaError(e), 'bad'); return; }
    if (!ctx.alive() || lists.get(seat.kind) !== list || seat.text) return;
    draw();
    told.textContent = t('library.shown', { n: num(list.items.length), all: num(list.total) });
    // The keyboard goes on from the first new cover.
    place.querySelectorAll('.wall a')[from]?.focus({ preventScroll: true });
  }
  async function search() {
    const mine = ++asked;
    const text = seat.text;
    try {
      const r = await get(`${MEDIA}/search?q=${encodeURIComponent(text)}&limit=${FOUND}`);
      if (!ctx.alive() || mine !== asked) return;
      broke = null;
      const episodes = keep(r.items.filter((x) => x.kind === 'episode' && x.show_id)).slice(0, EPISODES);
      // An episode does not say of what show it is: those that were not on the screen yet are asked for.
      await Promise.all([...new Set(episodes.map((x) => x.show_id))].filter((id) => !kept(id)).map((id) => get(itemUrl(id)).then((d) => keep([d.item]), () => {})));
      if (!ctx.alive() || mine !== asked) return;
      hits = { films: keep(r.items.filter((x) => ['movie', 'show'].includes(x.kind))), episodes, many: r.items.length >= FOUND };
    } catch (e) {
      if (!ctx.alive() || mine !== asked || e.status === 401) return;
      broke = e;
      hits = { films: [], episodes: [] };
    }
    draw();
  }

  const covers = (items) => {
    const gone = new Set(away().map((x) => x.library.id));
    return h('ul.posters.wall', items.map((x) => poster(x, { note: x.kind === 'show' && !x.year ? t('library.a_show') : '', away: gone.has(x.library_id) })));
  };
  function found() {
    const films = hits.films.filter((x) => fits(x, seat.kind));
    const episodes = seat.kind === 'film' ? [] : hits.episodes;
    told.textContent = films.length || episodes.length ? t('library.found_count', { n: num(films.length + episodes.length) }) : '';
    if (broke) return [failed({ title: t('library.not_found_title'), text: mediaError(broke), onRetry: search })];
    if (!films.length && !episodes.length) return [h('p.none.mut', { role: 'status' }, t('library.not_found', { text: seat.text }))];
    return [films.length ? covers(films) : null,
      episodes.length ? h('section.panel', h('div.hd', h('h2', t('library.episodes'))), h('ul.facts', episodes.map((x) => h('li', h('a.row', { href: `#/library/${encodeURIComponent(x.show_id)}` }, h('span', h('b', x.title || t('film.episode')), h('small', [kept(x.show_id)?.title, x.season ? t('film.season', { n: x.season }) : '', x.episode ? t('film.episode_n', { n: x.episode }) : ''].filter(Boolean).join(', ')))))))) : null,
      hits.many ? h('p.mut', t('library.found_many')) : null];
  }
  function all() {
    const list = lists.get(seat.kind);
    if (!list) return broke ? [failed({ title: t('library.not_shown'), text: mediaError(broke), onRetry: load })] : null;
    return [broke && !store.health.offline ? stale({ title: t('library.silent'), text: t('state.stale_text', { time: time(list.at) }), onRetry: load }) : null, covers(list.items),
      list.more ? h('div.rest', h('span.mut', t('library.shown', { n: num(list.items.length), all: num(list.total) })), button({ label: t('library.more'), small: true, testid: 'library-more', onClick: more })) : null];
  }
  function draw() {
    if (seat.text && !hits) return;
    // Nothing was read, so there is nothing to look through.
    tools.hidden = Boolean(broke && !seat.text && !lists.get(seat.kind));
    const nodes = (seat.text ? found() : all())?.filter(Boolean);
    if (!nodes) return;
    const next = h('div', nodes);
    // Covers already on the screen are not drawn twice: pictures would blink.
    const now = next.innerHTML;
    if (now === sig && place.firstChild) return;
    sig = now;
    keepFocus(place, () => place.replaceChildren(next));
    const lit = (seat.text ? hits.films : lists.get(seat.kind)?.items || []).filter((x) => x.has_poster).slice(0, 4);
    const key = lit.map((x) => x.id).join();
    if (light.dataset.of !== key) { light.dataset.of = key; light.replaceChildren(...lit.map((x) => h('img', { src: image(x.id, 'poster', 240), alt: '' }))); }
  }

  body.append(h('section.wallbox', { 'data-testid': 'library-wall' }, light, tools, told, place));
  place.append(soon());
  draw();
  if (seat.text) search();
  let known = '';
  ctx.watch(['libraries', 'libraryStatus', 'storage'], () => {
    drawChips();
    draw();
    const now = JSON.stringify([store.data('libraries'), store.data('libraryStatus')?.libraries.map((l) => [l.id, l.files])]);
    if (now === known) return;
    known = now;
    load();
  });
  onChanged(ctx, (id) => {
    if (id && !kept(id)) for (const l of lists.values()) l.items = l.items.filter((x) => x.id !== id);
    hits = null;
    if (seat.text) search(); else { draw(); load(); }
  });
  // New covers come by themselves while the server looks for them; a long wall is not read again for that.
  ctx.every(60000, () => { if (!seat.text && (lists.get(seat.kind)?.items.length || 0) <= 300) load(); });

  ctx.onCleanup(() => { clearTimeout(timer); seat.y = window.scrollY; seat.hits = hits; });
  const back = seat.film;
  seat.film = '';
  if (back && place.querySelector('.wall a')) {
    const y = seat.y;
    requestAnimationFrame(() => { if (ctx.alive()) { place.querySelector(`[data-key="${CSS.escape(back)}"] a`)?.focus({ preventScroll: true }); scrollTo(0, y); } });
  }
}
