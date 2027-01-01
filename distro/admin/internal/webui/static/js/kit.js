// SPDX-License-Identifier: MPL-2.0
// A page of the new look (DIST-064): page() for one object, listPage() for a list, and the
// states of what they show. Pieces inside them: pieces.js, table.js, controls.js, case.js.

import { actionList, openActions } from './actions.js';
import { button, say } from './controls.js';
import { draw, h, keepFocus, nav, uid } from './dom.js';
import { bytes, t, time } from './i18n.js';
import { icon, mark } from './icons.js';
import { hrefOf, levelOf, nameOf } from './objects.js';
import { store } from './store.js';
import { errText } from './words.js';

/* ---- states ---- */

/** Nothing here yet: blank({ art, title, text, action }). The object itself, one phrase, one button. */
export const blank = ({ art, title, text, action, level = 2 }) => h('section.blank', art ? h('div.pic', art) : null,
  h(`h${level}`, level === 1 ? { tabIndex: -1 } : {}, title), text ? h('p.mut', text) : null, action || null);

/** Could not read: what failed, whether files are safe, what to do. Never looks like "empty". `text` may be a function of the error that says all of it. */
export const failed = ({ title, text, error, onRetry }) => h('section.blank.fail', { role: 'alert' }, mark('bad', 'big'), h('h2', title || t('state.failed')),
  h('p.mut', typeof text === 'function' ? text(error) : [text || t('files.safe'), error ? errText(error) : ''].filter(Boolean).join(' ')), onRetry ? button({ label: t('common.retry'), icon: 'refresh', onClick: onRetry, testid: 'retry' }) : null);

/** A strip above data that is still shown but could not be renewed. */
export const stale = ({ title, text, onRetry }) => h('section.lost', { role: 'alert' }, mark('bad', 'big'), h('div', h('b', title), text ? h('p', text) : null),
  onRetry ? button({ label: t('common.retry'), icon: 'refresh', onClick: onRetry }) : null);

/** Quiet grey places of a page while it loads; they show after 0.3 s. */
export const ghosts = (rows = 4) => h('section.ghosts', { 'aria-busy': 'true' }, h('p.vh', { role: 'status' }, t('common.loading')), h('i.g1'), h('i.g2'), Array.from({ length: rows }, () => h('i.g3')));

/**
 * A place that lives on the store: live(ctx, 'apps', (data, store) => nodes, { title, text, off, rows }).
 * keys  one source or several; the first is the one the place cannot do without
 * It shows ghosts, then the nodes; an error without data is failed(title, text), an error with old data is a
 * strip above them; off() draws the place of a feature this server does not have (nothing by default).
 * Redraws when a source changes and keeps focus.
 */
export function live(ctx, keys, view, { title, text, off, rows = 3, cls } = {}) {
  keys = [].concat(keys);
  const box = h(`div.live${cls ? `.${cls}` : ''}`, ghosts(rows));
  // The view may move a node it keeps (a table) into the new drawing: that takes focus away too, so it runs inside keepFocus.
  ctx.watch(keys, () => keepFocus(box, () => {
    const s = store.get(keys[0]);
    const retry = () => store.refresh(keys);
    const nodes = s.status === 'off' ? [off ? off() : null]
      : s.data ? [s.status === 'error' && !store.health.offline ? stale({ title: title || t('state.stale'), text: t('state.stale_text', { time: time(s.at) }), onRetry: retry }) : null, view(s.data, store)]
        : s.error ? [failed({ title, text, error: s.error, onRetry: retry })] : null;
    if (nodes) box.replaceChildren(...[nodes].flat(3).filter(Boolean));
  }));
  return box;
}

/* ---- pages ---- */

/** The row of tabs: [{ id, label, count?, testid? }] under the address of the object. The first tab is the address itself. */
export function tabBar({ ctx, base, tabs, active, label }) {
  const list = tabs.filter(Boolean);
  const on = list.findIndex((x) => x.id === active);
  if (on > 0) ctx.setTitle(undefined, list[on].label);
  const bar = h('nav.tabs', { 'aria-label': t('common.views_of', { name: label }) }, list.map((x, i) => h('a', {
    href: i ? `${base}/${x.id}` : base, 'aria-current': i === on ? 'page' : null, 'data-tab': x.id, 'data-testid': x.testid || `tab-${x.id}`,
    onclick: () => { if (i !== on) nav.focus = `.tabs [data-tab="${CSS.escape(x.id)}"]`; },
  }, x.label, x.count === undefined || x.count === null ? null : h('span', String(x.count)))));
  // On a phone the row is longer than the screen: the tab that is open must be seen.
  requestAnimationFrame(() => { const a = bar.children[on]; if (a && a.offsetLeft + a.offsetWidth > bar.offsetLeft + bar.clientWidth) bar.scrollLeft = a.offsetLeft - bar.offsetLeft - 64; });
  return bar;
}

/**
 * The page of one object. Returns the place for the body of the tab.
 *   page(main, { ctx, ref, keys, head, tabs, active, wide })
 *   ref     'pool/media': the name, the mark and the panel "What you can do" come from it
 *   keys    sources of the store that change the head; it is redrawn in place, focus stays
 *   head()  → { art, name?, level?, state, text?, main?, tech?, blind? }
 *             art    a drawing of art.js or niche() of case.js      state  one or two words: "Works"
 *             text   one sentence                                   main   the one white button or null
 *             tech   a line for those who know: model, serial       blind  why nothing can be done now
 *   tabs    [{ id, label, count? }], active is the id of this one   wide   the drawing stands above the words
 */
export function page(main, { ctx, ref, keys = [], head, tabs, active, wide = false, testid }) {
  const top = h('div.headbox');
  const body = h('div.body');
  const side = h('aside.side', { 'aria-label': t('act.title') });
  const col = h('div.col', top, tabs && tabs.filter(Boolean).length > 1 ? tabBar({ ctx, base: hrefOf(ref), tabs, active: active || tabs[0].id, label: nameOf(ref) }) : null, body);
  main.append(h('div.page', { 'data-testid': testid }, col, side));
  const all = button({ label: t('act.all'), onClick: (_, b) => openActions(b, ref), testid: 'all-actions', expanded: false });
  all.classList.add('less');
  all.setAttribute('aria-haspopup', 'menu');
  const redraw = () => {
    const d = head();
    if (!d) return;
    const name = d.name || nameOf(ref);
    const level = d.level || levelOf(ref);
    const acts = d.blind ? [] : actionList(ref);
    const next = h(`section.head${wide ? '.over' : ''}`, { 'data-obj': ref }, d.art ? h('div.pic', d.art) : null,
      h('div.words', h('h1', { tabIndex: -1 }, name), d.state ? h('p.state', say(level, d.state)) : null, d.text ? h('p.mut', d.text) : null,
        d.main || acts.length ? h('div.go', d.main || null, acts.length ? all : null) : null, d.tech ? h('p.tech', d.tech) : null));
    if (!top.firstChild || !top.firstChild.isEqualNode(next)) keepFocus(top, () => top.replaceChildren(next));
    const now = h('div', h('h2', t('act.title')), d.blind ? h('p.mut', d.blind) : acts);
    if (d.blind || acts.length) { if (!side.firstChild || !same(side.firstChild, now)) keepActs(side, now); } else side.replaceChildren();
    side.hidden = !side.firstChild;
    ctx.setTitle(name);
  };
  if (keys.length) ctx.watch(keys, redraw); else redraw();
  return body;
}
/** The ids of notes differ at every drawing: compare the lists without them. */
const same = (a, b) => [a, b].map((x) => x.innerHTML.replace(/ (id|aria-describedby)="note[^"]*"/g, '')).every((x, _, l) => x === l[0]);
function keepActs(side, now) {
  const at = side.contains(document.activeElement) ? document.activeElement.dataset.act : null;
  side.replaceChildren(now);
  if (at) side.querySelector(`[data-act="${CSS.escape(at)}"]`)?.focus({ preventScroll: true });
}

/** A list of objects, full width, no panel: listPage(main, { ctx, title, lead, action }) → the place for its body, with .setLead(text). */
export function listPage(main, { ctx, title, lead, action, testid }) {
  const note = h('p.mut', lead || '');
  note.hidden = !lead;
  const body = h('div.body');
  main.append(h('section.hero', { 'data-testid': testid }, h('div.words', h('h1.t2', { tabIndex: -1 }, title), note), h('div.go', action || null)), body);
  ctx.setTitle(title);
  body.setLead = (text) => { note.textContent = text || ''; note.hidden = !text; };
  return body;
}

/* ---- facts and numbers ---- */

/** Rows of a fact: facts([[icon or node, name, value, button?], …]). */
export const facts = (list) => h('ul.facts', list.filter(Boolean).map(([i, name, value, b]) => h('li', i instanceof Node ? i : icon(i), h('span', h('b', name), value ? h('small', value) : null), b || null)));

const clampShare = (v) => Math.max(0, Math.min(1, Number(v) || 0));
/**
 * Shares of one whole in grey steps, with their names under it: usage([[name, bytes], …], total, free).
 * Only real parts: a server that cannot say what the space holds gets one part, "Used".
 */
export function usage(parts, total, free) {
  const list = parts.filter(Boolean);
  let x = 0;
  const bars = list.map(([, v], i) => {
    const w = clampShare(v / total) * 1000;
    const r = `<rect class="u${i + 1}" x="${x.toFixed(1)}" width="${Math.max(w - 2, w ? 1 : 0).toFixed(1)}" height="12"/>`;
    x += w;
    return r;
  }).join('');
  return h('div.usagebox', draw(`<svg class="usage" viewBox="0 0 1000 12" preserveAspectRatio="none" aria-hidden="true"><rect class="u0" width="1000" height="12"/>${bars}</svg>`),
    h('ul.key', list.map(([name, v], i) => h('li', h(`i.u${i + 1}`), name, h('b', bytes(v, { zero: true })))), free === undefined ? null : h('li', h('i.u0'), t('state.free'), h('b', bytes(free, { zero: true })))));
}
/** A ring of a running task, 0..1. */
export const ring = (v, cls = '') => draw(`<svg class="ring ${cls}" viewBox="0 0 36 36" aria-hidden="true"><circle cx="18" cy="18" r="15"/><circle class="v" cx="18" cy="18" r="15" pathLength="100" stroke-dasharray="${Math.round(clampShare(v) * 100)} 100" transform="rotate(-90 18 18)"/></svg>`);
/** The same as a thin line. */
export const bar = (v) => draw(`<svg class="bar" viewBox="0 0 100 4" preserveAspectRatio="none" aria-hidden="true"><rect width="100" height="4" class="u0"/><rect width="${(clampShare(v) * 100).toFixed(1)}" height="4" class="u9"/></svg>`);

/** More than one row of text, closed: fold(t('…'), nodes). */
export const fold = (title, ...body) => h('details.else', h('summary', title, icon('chevron-down')), h('div', body));
/** The one look of a search field: seek({ label, value, onInput(text) }). */
export const seek = ({ label, value = '', onInput, testid }) => h('label.filter.seek', icon('search'), h('input', {
  type: 'text', value, id: uid('seek'), placeholder: t('common.find'), 'aria-label': label, autocomplete: 'off', spellcheck: 'false', 'data-testid': testid, oninput: (ev) => onInput(ev.target.value),
}));
