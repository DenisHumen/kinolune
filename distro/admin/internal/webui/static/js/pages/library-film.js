// SPDX-License-Identifier: MPL-2.0
// The page of a film or a show (#/library/m12, #/library/s3): its pictures and words, the files it
// lies in, the episodes by season, and what to do when something is wrong. Only what the media server
// tells: it knows no sound tracks and no subtitles inside a file, so nothing is said of them.

import { actionsOf, moreButton } from '../actions.js';
import { ApiError, get, post } from '../api.js';
import { poolTitle } from '../store.js';
import { art, blank, button, bytes, currentLang, date, duration, facts, failed, h, icon, keepFocus, linkButton, mark, num, stale, t, tally, tn } from '../ui.js';
import { baseOf } from './files-api.js';
import { away, folderHref, libraryOf, nameOfItem } from './library-item.js';
import { MEDIA } from './library-ask.js';
import { leaveFor } from './library-wall.js';
import { cover, image, itemUrl, keep, kept, mediaError, onChanged } from './library-parts.js';

const EPISODES = 60; // rows of one season at once

/** What the name of a file says of its picture; the server itself keeps no such number. */
const sharp = (path) => { const m = /(?:^|[^a-z0-9])(2160p|4k|uhd|1440p|1080[pi]|720p)(?![a-z0-9])/i.exec(baseOf(path)); return m ? { 2160: '4K', '4k': '4K', uhd: '4K', 1440: '2K', 1080: 'Full HD', 720: 'HD' }[m[1].toLowerCase().replace(/[pi]$/, '')] : ''; };

const SUBTITLE = /\.(srt|ass|ssa|vtt|sub|sup)$/i;
/** "Film.uk.forced.srt" → "украинский"; a name without a language stays a name. */
function language(path) {
  const code = baseOf(path).split('.').slice(1, -1).reverse().find((x) => /^[a-z]{2,3}(-[a-z]{2,4})?$/i.test(x) && !/^(sdh|cc|hi)$/i.test(x));
  try { const word = code && new Intl.DisplayNames([currentLang()], { type: 'language', fallback: 'none' }).of(code); if (word) return word; } catch { /* not a language */ }
  return baseOf(path);
}
const capital = (s) => s.charAt(0).toUpperCase() + s.slice(1);
function subtitles(files) {
  const all = [...new Set(files.filter((e) => SUBTITLE.test(e.path)).map((e) => language(e.path)))];
  return all.length > 6 ? `${all.slice(0, 5).join(', ')}, ${t('film.more_short', { n: all.length - 5 })}` : all.join(', ');
}

/** The line under the name: how long, when, of what kind. */
function about(d) {
  const x = d.item;
  const ms = x.duration_ms || d.runtime_ms;
  const seasons = new Set(d.episodes.filter((e) => e.season > 0).map((e) => e.season)).size;
  const first = x.kind === 'show' ? [seasons > 1 ? tn('film.seasons', seasons) : '', d.episodes.length ? tn('film.episodes', d.episodes.length) : ''] : [ms ? duration(ms / 1000) : ''];
  return [...first, x.year ? String(x.year) : '', ...d.genres.slice(0, 3)].filter(Boolean).join(', ');
}

function hero(d) {
  const x = d.item;
  const wide = x.has_backdrop;
  const el = h('section.film', { 'data-obj': `film/${x.id}`, 'data-testid': 'film', class: wide ? '' : 'plain' });
  const back = wide ? h('img.back2', { src: image(x.id, 'backdrop', 1280), alt: '', onerror: (ev) => { ev.target.remove(); el.classList.add('plain'); } }) : null;
  const score = d.ratings.find((r) => r.value > 0);
  el.append(...[back, wide ? h('div.veil') : x.has_poster ? h('div.lamp', { 'aria-hidden': 'true' }, h('img', { src: image(x.id, 'poster', 240), alt: '' })) : null,
    h('div.on', cover(x, { width: 240, alt: t('film.cover_of', { name: x.title }), lazy: false }),
      h('div.words', h('h1', { tabIndex: -1, class: x.title.length > 48 ? 'long' : null }, x.title), h('p.len', about(d)), x.original_title && x.original_title !== x.title ? h('p.orig', x.original_title) : null,
        x.overview ? h('p.plot', x.overview) : null, score ? h('p.score', t('film.score', { name: score.provider.toUpperCase(), value: num(score.value, 1) })) : null))].filter(Boolean));
  return el;
}

/** The files: from the plan of a deletion, the only place where the server tells their sizes. It changes nothing. */
function fileRows(d, plan) {
  const x = d.item;
  const lib = libraryOf(x);
  const files = (plan?.entries || []).filter((e) => !e.folder);
  const films = files.filter((e) => e.reason === 'media');
  const href = (path) => { const to = away().some((a) => a.library.id === x.library_id) ? '' : folderHref(x, path); return to ? linkButton({ label: t('film.show'), href: to, small: true, testid: 'film-files' }) : null; };
  const at = (path) => { const dir = path.split('/').slice(0, -1).join('/'); return [lib?.name, dir].filter(Boolean).join(', '); };
  const rows = [];
  if (x.kind === 'show') {
    rows.push(['folder', baseOf(x.path) || lib?.name || x.title, [lib?.name, films.length ? tn('library.files_n', films.length) : '', plan ? bytes(plan.size, { zero: true }) : ''].filter(Boolean).join(', '), href(x.path)]);
  } else {
    const list = films.length ? films : [{ path: x.path }];
    for (const [i, e] of list.entries()) rows.push(['movie', baseOf(e.path), [at(e.path), sharp(e.path), e.size === undefined ? '' : bytes(e.size, { zero: true })].filter(Boolean).join(', '), i ? null : href(e.path)]);
  }
  const subs = subtitles(files);
  if (subs) rows.push(['subtitles', t('film.subtitles'), capital(subs)]);
  if (x.added_ms) rows.push(['history', t('film.added'), date(x.added_ms)]);
  return rows;
}

/** What can be done, with a button in each row: the same list as the right click. */
const wrongRows = (ref) => facts(actionsOf(ref, { here: true }).flat().filter((a) => a.verb).map((a) => [a.icon, a.label, a.why || a.hint,
  button({ label: a.verb, small: true, kind: a.danger ? 'danger' : '', held: Boolean(a.why), onClick: a.run, testid: a.testid, ariaLabel: `${a.verb}: ${a.label}` })]));

/** Episodes by season; the chips choose the season. */
function episodeBox(seat) {
  const box = h('section.panel', { 'data-testid': 'film-episodes' });
  const word = (s) => (s === null ? t('film.no_season') : s === 0 ? t('film.specials') : t('film.season', { n: s }));
  box.draw = (d, plan) => {
    const size = new Map((plan?.entries || []).map((e) => [e.path, e.size]));
    const seasons = [...new Set(d.episodes.map((e) => e.season ?? null))].sort((a, b) => (a || 1e9) - (b || 1e9));
    if (!seasons.includes(seat.season)) { seat.season = seasons[0]; seat.open = EPISODES; }
    const list = d.episodes.filter((e) => (e.season ?? null) === seat.season);
    const again = () => box.draw(d, plan);
    const next = h('div', h('div.hd', h('h2', seasons.length > 1 ? t('film.list') : word(seat.season))),
      seasons.length > 1 ? h('div.chips', { role: 'group', 'aria-label': t('film.which_season') }, seasons.map((s) => h('button.chip', { type: 'button', 'aria-pressed': String(s === seat.season), onclick: () => { seat.season = s; seat.open = EPISODES; again(); } }, word(s), tally(num(d.episodes.filter((e) => (e.season ?? null) === s).length))))) : null,
      h('ul.facts.eps', list.slice(0, seat.open).map((e) => h('li', { 'data-key': e.id, 'data-obj': `film/${e.id}` }, h('span.no', e.episode ? num(e.episode) : ''),
        h('span', h('b', e.title || t('film.episode')), h('small', [e.duration_ms ? duration(e.duration_ms / 1000) : '', sharp(e.path), size.has(e.path) ? bytes(size.get(e.path), { zero: true }) : ''].filter(Boolean).join(', '))), moreButton(`film/${e.id}`)))),
      list.length > seat.open ? h('div.rest', h('span.mut', t('library.shown', { n: num(seat.open), all: num(list.length) })), button({ label: t('library.more'), small: true, testid: 'film-more', onClick: () => { const from = seat.open; seat.open += EPISODES; again(); box.querySelectorAll('.eps button')[from]?.focus(); } })) : null);
    if (box.firstChild?.isEqualNode(next) || box.querySelector('.eps [aria-expanded="true"]')) return;
    keepFocus(box, () => box.replaceChildren(next));
  };
  return box;
}

export function film(main, ctx) {
  const { id } = ctx.params;
  const ref = `film/${id}`;
  const top = h('div');
  const note = h('div.live');
  const files = h('section.panel');
  const wrong = h('section.panel');
  const seat = { season: undefined, open: EPISODES };
  const episodes = episodeBox(seat);
  let d = null;
  let plan = null;
  let sig = '';
  const put = (box, node) => { if (!box.firstChild?.isEqualNode(node)) keepFocus(box, () => box.replaceChildren(node)); };

  function draw(error) {
    if (!d) return;
    const x = d.item;
    ctx.setTitle(nameOfItem(x));
    if (!top.isConnected) main.append(h('div.filmpage', { 'data-obj': ref }, top, note, x.kind === 'show' ? episodes : null, h('div.cols', files, wrong)));
    // The pictures are not drawn twice: they would blink.
    const now = JSON.stringify([x, d.genres, d.ratings, d.episodes.length, currentLang()]);
    if (now !== sig) { sig = now; keepFocus(top, () => top.replaceChildren(hero(d))); }
    const gone = away().find((a) => a.library.id === x.library_id);
    note.replaceChildren(...[
      gone ? h('section.lost', { role: 'status' }, mark('bad', 'big'), h('div', h('b', t('library.away', { pool: poolTitle(gone.pool.name) })), h('p', t('film.away_text'))), linkButton({ label: t('library.see_pool'), href: `#/storage/pool/${encodeURIComponent(gone.pool.name)}`, small: true })) : null,
      error ? stale({ title: t('library.silent'), text: t('library.failed_text'), onRetry: load }) : null].filter(Boolean));
    put(files, h('div', h('div.hd', h('h2', x.kind === 'show' ? t('film.files') : t('film.file'))), facts(fileRows(d, plan))));
    put(wrong, h('div', h('div.hd', h('h2', t('film.wrong'))), wrongRows(ref)));
    if (x.kind === 'show') episodes.draw(d, plan);
  }

  async function load() {
    try {
      const r = await get(itemUrl(id));
      if (!ctx.alive()) return;
      // An episode has no page of its own: its show has.
      if (r.item.kind === 'episode' && r.item.show_id) { location.replace(`#/library/${encodeURIComponent(r.item.show_id)}`); return; }
      keep([r.item, ...r.episodes]);
      d = r;
      draw();
    } catch (e) {
      if (!ctx.alive() || e.status === 401) return;
      if (e instanceof ApiError && [400, 404].includes(e.status)) {
        d = null;
        main.replaceChildren(blank({ art: art.moon(), level: 1, title: t('film.none'), text: t('film.none_text'), action: linkButton({ label: t('film.to_library'), href: '#/library', kind: 'primary' }) }));
      } else if (d) draw(e);
      else main.replaceChildren(failed({ title: t('film.not_shown'), text: mediaError(e), onRetry: () => { main.replaceChildren(); return load(); } }));
      return;
    }
    // The sizes may take a while on a sleeping disk: the page does not wait for them.
    post(`${MEDIA}/deletions/plan`, { items: [id] }, { task: false }).then((p) => { plan = p; }, () => {}).then(() => { if (ctx.alive()) draw(); });
  }

  // What the wall knew is shown at once.
  ctx.setTitle(t('film.one'));
  const known = kept(id);
  if (known && known.kind !== 'episode') { d = { item: known, genres: [], ratings: [], episodes: [] }; draw(); }
  load();
  ctx.watch(['libraryStatus', 'storage', 'places'], () => draw(), { now: false });
  onChanged(ctx, () => load());
  // After a correction the cover and the words come by themselves in a minute.
  ctx.every(20000, load);
  ctx.onCleanup(() => leaveFor(/^#\/library\/?$/.test(location.hash) ? id : ''));
}
