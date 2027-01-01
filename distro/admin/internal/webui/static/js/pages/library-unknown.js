// SPDX-License-Identifier: MPL-2.0
// The tab "Not recognised" of the library (#/library/unknown): films the server could not name, and
// the window where a person says what they are.
//   unknownCount()  how many wait, null while it is not known; comes with the source 'review'
//   unknownAction() the line of "What you can do", null when nothing waits

import { ApiError, post, put } from '../api.js';
import { store } from '../store.js';
import { button, dialog, field, h, icon, live, t, tn, toast } from '../ui.js';
import { baseOf, dirOf } from './files-api.js';
import { picks } from './folders.js';
import { ask, MEDIA } from './library-ask.js';
import { changed, mediaError } from './library-parts.js';

/** The server gives a hundred at first, five hundred at most; the rest comes as these are sorted out. */
store.define('reviewAll', { path: `${MEDIA}/review?limit=500`, every: 30000, lazy: true, feature: 'media' });

export const unknownCount = () => { const d = store.data('review'); return d ? d.check + d.manual : null; };
export const unknownAction = () => (unknownCount() ? { id: 'unknown', label: t('library.sort_out'), hint: tn('library.titles_n', unknownCount()), icon: 'search', href: '#/library/unknown' } : null);

const named = (x) => [x.title, x.year].filter(Boolean).join(', ');
const reason = (x) => (x.state === 'check' ? t('library.unk_check', { title: named(x) }) : x.kind === 'movie' ? t('library.unk_film') : t('library.unk_show'));

/** A cover as the film database has it, through our own server; without one the place stays grey. */
function cover(c) {
  const box = h('span.cover', { 'aria-hidden': 'true' });
  if (c?.poster_url) box.append(h('img', { src: `${MEDIA}/review/poster?width=185&url=${encodeURIComponent(c.poster_url)}`, alt: '', width: 40, height: 60, loading: 'lazy', onerror: (ev) => ev.target.remove() }));
  return box;
}

const keyOf = (c) => `${c.provider}/${c.kind}/${c.id}`;
const searchWords = () => ({
  400: t('library.find_nothing'), 404: t('library.unk_gone'),
  409: store.data('libraryStatus')?.metadata_enabled === false ? t('library.find_off') : t('library.find_silent'),
});

/**
 * "What is this film?": → the choice, { own: true }, or null when closed. The page of a film asks the same
 * about a film taken for another; `x.look` searches for its title at once, without choices of the server.
 */
export function askWhat(x) {
  const first = x.local_title || x.title;
  let found = x.choices || [];
  let chosen = found.find((c) => c.current) || found[0] || null;
  let asked = x.look ? '' : first; // the text these choices are for
  let turn = 0;
  let timer = 0;
  const box = h('div.found');
  const told = h('p.vh', { role: 'status' });
  const err = h('p.er', { role: 'alert', hidden: true });
  const ok = () => box.closest('dialog')?.querySelector('[data-testid="confirm"]');
  const fault = (e) => { err.textContent = e ? e.message : ''; err.hidden = !e; };
  const draw = (empty) => {
    if (ok()) ok().disabled = !chosen;
    box.replaceChildren(found.length
      ? picks({ label: t('library.found'), value: chosen && keyOf(chosen), testid: 'match-found', onChange: (v) => { chosen = found.find((c) => keyOf(c) === v); },
        options: found.map((c) => ({ value: keyOf(c), label: named(c), sign: cover(c), note: [c.original_title && c.original_title !== c.title ? c.original_title : '', c.overview].filter(Boolean).join('. ') })) })
      : h('p.mut', empty));
  };
  async function look() {
    clearTimeout(timer);
    const text = input.value.trim();
    if (!text || text === asked) return;
    asked = text;
    const mine = ++turn;
    fault(null);
    if (ok()) ok().disabled = true;
    box.setAttribute('aria-busy', 'true');
    try {
      const r = await ask(() => post(`${MEDIA}/review/${x.work}/search`, { text }, { task: false }), searchWords());
      if (mine !== turn) return;
      found = r.choices || [];
      chosen = found[0] || null;
      draw(t('library.find_none'));
      told.textContent = found.length ? tn('library.found_n', found.length) : '';
    } catch (e) {
      if (mine !== turn) return;
      found = []; chosen = null; asked = '';
      box.replaceChildren();
      if (!(e instanceof ApiError && e.status === 401)) fault(e);
    } finally { if (mine === turn) box.removeAttribute('aria-busy'); }
  }
  const input = h('input', {
    value: first, autocomplete: 'off', spellcheck: 'false', enterkeyhint: 'search', 'data-testid': 'match-text',
    oninput: () => { clearTimeout(timer); timer = setTimeout(look, 500); },
    // Enter looks for a new text first; with the answer on the screen it takes it.
    onkeydown: (ev) => { if (ev.key === 'Enter' && input.value.trim() && input.value.trim() !== asked) { ev.preventDefault(); ev.stopPropagation(); look(); } },
  });
  if (!x.look) draw(t('library.find_first', { title: first }));
  let sent = null; // one answer at a time; what was sent counts though the window is closed meanwhile
  const decide = (body, result) => (sent ||= send(body, result).then((r) => { if (!r) sent = null; return r; }));
  const send = async (body, result) => {
    clearTimeout(timer);
    fault(null);
    try { await ask(() => put(`${MEDIA}/review/${x.work}`, body, { label: t('library.task_match', { name: baseOf(x.sample_path) }) }), { 404: t('library.unk_gone') }); } catch (e) { fault(e); return false; }
    return result;
  };
  const done = dialog({
    title: x.kind === 'movie' ? t('library.what_film') : t('library.what_show'), testid: 'match',
    body: h('div.stack', h('p.mut.long', [x.sample_path, x.files > 1 ? tn('library.files_n', x.files) : ''].filter(Boolean).join(', ')),
      field({ label: t('library.match_text'), hint: t('library.match_hint'), control: input }), box, told, err),
    buttons: [
      { label: t('common.cancel'), value: null },
      { label: t('library.own_video'), testid: 'match-own', onClick: () => decide({ decision: 'own_video' }, { own: true }) },
      { label: t('library.match_ok'), kind: 'primary', testid: 'confirm', disabled: !chosen,
        onClick: () => decide(chosen.current ? { decision: 'confirm' } : { decision: 'choose', provider: chosen.provider, kind: chosen.kind, id: chosen.id }, chosen) },
    ],
  });
  if (x.look) look();
  return done.then((r) => r || sent || null).then((r) => r || null);
}

export function unknown(body, ctx) {
  const done = new Map(); // work → what it is now: the answer is seen where the question was
  let order = []; // the places of the list stay while it is worked on
  let all = false;
  const where = (x) => [dirOf(x.sample_path), x.files > 1 ? tn('library.files_n', x.files) : ''].filter(Boolean).join(', ');
  const sort = async (x) => {
    const r = await askWhat(x);
    if (!r) return;
    done.set(x.work, { file: baseOf(x.sample_path), cover: r.own ? null : r, title: r.own ? '' : named(r) });
    toast(r.own ? t('library.now_own') : t('library.now_is', { title: named(r) }), 'ok');
    changed();
    await ctx.refresh([all ? 'reviewAll' : 'review']);
    // The button that was pressed is gone with its question: on to the next one.
    if (ctx.alive() && !document.querySelector('dialog[open]')) (body.querySelector('[data-testid^="sort-"]') || document.querySelector('#main h1'))?.focus({ preventScroll: true });
  };
  const waits = (x) => h('li', { 'data-key': x.work, 'data-testid': `unknown-${x.work}` }, icon(x.kind === 'movie' ? 'movie' : 'television'),
    h('span', h('b', baseOf(x.sample_path)), h('small', reason(x)), where(x) ? h('small', where(x)) : null),
    button({ label: t('library.sort'), ariaLabel: t('library.sort_x', { name: baseOf(x.sample_path) }), small: true, testid: `sort-${x.work}`, onClick: () => sort(x) }));
  const known = (d) => h('li.known', d.cover ? cover(d.cover) : icon('check'), h('span', h('b', d.title || d.file), h('small', d.title ? d.file : t('library.own_note'))), h('small.end', t('common.done')));
  const view = (d) => {
    const total = d.check + d.manual;
    const now = new Map(d.items.map((x) => [x.work, x]));
    for (const work of now.keys()) done.delete(work); // asked again: the server changed its mind
    order = [...order.filter((w) => now.has(w) || done.has(w)), ...[...now.keys()].filter((w) => !order.includes(w))];
    if (!order.length) return h('p.mut', t('library.unk_none'));
    const rest = total - d.items.length;
    return [
      total ? h('p.mut', t('library.unk_lead')) : h('p.mut', t('library.unk_none')),
      h('ul.facts.unkn', { 'data-testid': 'unknown-list' }, order.map((w) => (now.has(w) ? waits(now.get(w)) : known(done.get(w))))),
      rest > 0 && !all ? button({ label: tn('files.show_more', rest), small: true, testid: 'unknown-more', onClick: more }) : null,
      rest > 0 && all ? h('p.mut', tn('library.unk_rest', rest)) : null,
      total ? h('p.mut', t('library.unk_rename')) : null,
    ];
  };
  const box = h('div.part');
  const show = () => box.replaceChildren(live(ctx, [all ? 'reviewAll' : 'review', 'libraryStatus'], view, { title: t('library.unk_failed'), text: mediaError }));
  const more = async () => { all = true; await ctx.refresh(['reviewAll']); show(); };
  show();
  body.append(box);
}
