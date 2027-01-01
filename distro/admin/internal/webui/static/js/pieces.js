// SPDX-License-Identifier: MPL-2.0
// Pieces of a page: a section with its heading, rows of names and values, notes, empty and failed places.

import { button, lamp } from './controls.js';
import { append, draw, h, uid } from './dom.js';
import { t } from './i18n.js';
import { errText } from './words.js';

/**
 * A section of a page: panel({ title, tools, testid, anchor, id, cls }, ...children).
 * The title is an <h2>, `tools` stand at its right end. `anchor` sets data-anchor
 * (a target for nav.focus). Flat: no box round it, space and a heading divide a page.
 */
export function panel(opts, ...children) {
  if (typeof opts === 'string' || opts === null) opts = { title: opts };
  const { title, tools, testid, anchor, id, cls } = opts || {};
  const hid = title ? uid('ph') : null;
  const sec = h('section.panel', { 'data-testid': testid, 'data-anchor': anchor, id, 'aria-labelledby': hid, class: cls, tabIndex: anchor ? -1 : null },
    title ? h('header.hd', h('h2', { id: hid }, title), tools || null) : null);
  let body = null;
  const flat = [];
  append({ append: (n) => flat.push(n) }, children);
  for (const c of flat) {
    if (c instanceof Element && (c.matches('.tbl') || c.matches('.panel-flush'))) { body = null; sec.append(c); } else {
      if (!body) { body = h('div.body'); sec.append(body); }
      body.append(c);
    }
  }
  return sec;
}

/** A key/value sheet: kv([[label, value, {mono}], …], {two: true}). Null pairs are skipped; empty values show "—". */
export function kv(pairs, { two = false, testid } = {}) {
  return h(`dl.sheet${two ? '.two' : ''}`, { 'data-testid': testid }, pairs.filter(Boolean).map(([k, v, o = {}]) => h('div',
    h('dt', k), h(`dd${o.mono ? '.mono' : ''}`, {
      'data-testid': o.testid,
      // A mono identifier is cut with an ellipsis, never broken: its title carries it whole.
      title: o.title || (o.mono && typeof v === 'string' && v ? v : null),
    }, v === null || v === undefined || v === '' ? '—' : v))));
}

/** Muted explanatory text under a panel (not a panel itself). */
export const caption = (text, props = {}) => h('p.caption', props, text);

/** An inline alert: alert('warn'|'bad'|'info', text|nodes). */
export const alert = (level, ...kids) => h(`div.alert.${level}`, lamp(level === 'info' ? 'off' : level), h('div', ...kids));

/** Empty state: empty(text, action?) — one sentence and an optional button. */
export const empty = (text, action) => h('div.empty', h('p', text), action || null);

/**
 * Error box with Retry: errorBox(err, onRetry). Used per panel, so one failed
 * source never hides the rest of the page.
 */
export function errorBox(err, onRetry) {
  return h('div.alert.bad.errbox', { role: 'alert' }, lamp('bad'), h('div', h('span', errText(err))),
    onRetry ? button({ label: t('common.retry'), small: true, onClick: onRetry }) : null);
}

/** Quiet places of the same size, after 0.3 s: skeleton({ rows: 3, title: true }). */
export function skeleton({ rows = 3, title = true, panels = 1 } = {}) {
  const one = () => [title ? h('i.g1') : null, Array.from({ length: rows }, () => h('i.g3'))];
  return h('div.ghosts', { 'aria-hidden': 'true' }, Array.from({ length: panels }, one));
}

/**
 * How full something is: meter({ value: 0..1, label, valuetext, warnAt, badAt, testid }).
 * Grey steps only; near the end it takes the colour of its state.
 */
export function meter({ value, label, valuetext, warnAt = 0.85, badAt = 0.95, testid }) {
  const f = Math.max(0, Math.min(1, Number(value) || 0));
  return h(`span.meter${f >= badAt ? '.bad' : f >= warnAt ? '.warn' : ''}`, {
    role: 'meter', 'aria-valuemin': 0, 'aria-valuemax': 100, 'aria-valuenow': Math.round(f * 100),
    'aria-label': label, 'aria-valuetext': valuetext, 'data-testid': testid,
  }, draw(`<svg class="bar" viewBox="0 0 100 4" preserveAspectRatio="none" aria-hidden="true"><rect width="100" height="4" class="u0"/><rect width="${(f * 100).toFixed(1)}" height="4" class="u9"/></svg>`));
}

