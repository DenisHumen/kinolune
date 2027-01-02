// SPDX-License-Identifier: MPL-2.0
// The ground of the page: elements, ids, the width of the screen. Text of the
// server always goes in as text; draw() is for our own constant drawings only.

/** An address inside the admin or a page of the web; never one that runs code (javascript:, data:). Browsers skip spaces and control characters in a scheme. */
export function safeHref(v) {
  const scheme = /^([a-z][a-z0-9+.-]*):/i.exec(String(v).replace(/[\u0000-\u0020]/g, ''));
  return !scheme || ['http', 'https', 'blob'].includes(scheme[1].toLowerCase());
}

/**
 * h('div.panel#id', {onclick, attrs…}, children…) — creates an element.
 * Children: strings (text), nodes, arrays, null/false/undefined (skipped).
 * Props: on* functions become listeners; class, value, checked, disabled,
 * selected, hidden and tabIndex are set as properties; the rest as attributes
 * (true → "", false/null/undefined → not set).
 */
export function h(tag, props, ...children) {
  const m = /^([a-z0-9-]+)((?:[.#][\w-]+)*)$/i.exec(tag);
  const el = document.createElement(m ? m[1] : tag);
  if (m && m[2]) {
    for (const part of m[2].match(/[.#][\w-]+/g)) {
      if (part[0] === '.') el.classList.add(part.slice(1));
      else el.id = part.slice(1);
    }
  }
  if (props !== undefined && props !== null && (typeof props !== 'object' || props instanceof Node || Array.isArray(props))) {
    children.unshift(props);
    props = null;
  }
  for (const [k, v] of Object.entries(props || {})) {
    if (v === undefined || v === null || v === false) continue;
    if (k.startsWith('on') && typeof v === 'function') el.addEventListener(k.slice(2), v);
    else if (k === 'class') el.className = [el.className, v].filter(Boolean).join(' ');
    else if (k === 'value') el.value = v;
    else if (k === 'checked' || k === 'disabled' || k === 'selected' || k === 'hidden') el[k] = Boolean(v);
    else if (k === 'tabIndex') el.tabIndex = v;
    else if (k === 'href' && !safeHref(v)) console.error('not a link to a page', v);
    else el.setAttribute(k, v === true ? '' : String(v));
  }
  append(el, children);
  return el;
}

export function append(el, kids) {
  for (const c of kids) {
    if (c === null || c === undefined || c === false) continue;
    if (Array.isArray(c)) append(el, c);
    else el.append(c instanceof Node ? c : document.createTextNode(String(c)));
  }
}

let uidSeq = 0;
/** A unique element id with a prefix: uid('field') → "field-7". */
export const uid = (prefix = 'u') => `${prefix}-${++uidSeq}`;

/** Visually hidden text for screen readers. */
export const sr = (text) => h('span.vh', text);

/** The shell of a phone: below 900 px (the same number is in the css). */
export const phoneQuery = matchMedia('(max-width: 899px)');
export const isPhone = () => phoneQuery.matches;
/** The screen in the hand of a person, of any size: a phone or a tablet, but not a narrow window on a computer. */
export const isTouch = () => matchMedia('(hover: none) and (pointer: coarse)').matches;
export const reducedMotion = () => matchMedia('(prefers-reduced-motion: reduce)').matches;

/**
 * Selector of the element to focus after the next route render (set before
 * changing location.hash; the shell consumes it). Tabs use it to keep focus.
 */
export const nav = { focus: null };

/** Waits for the end of an exit animation (or at most `ms`), once. */
export function afterAnimation(el, fn, ms = 320) {
  if (reducedMotion()) { fn(); return; }
  let done = false;
  const go = () => { if (!done) { done = true; fn(); } };
  el.addEventListener('animationend', go, { once: true });
  setTimeout(go, ms);
}

/** What a control says: its name for a reader, else its address, else its words. */
export const says = (el) => el.getAttribute('aria-label') || el.getAttribute('href') || el.textContent;
/** The elements of a box that say the same as this one. */
const alike = (box, a) => [...box.querySelectorAll(a.tagName)].filter((x) => says(x) === says(a));

/**
 * Runs fn (which rebuilds part of `box`) and gives focus back, so polling never
 * steals the keyboard focus: to the element with the same data-testid in the
 * same row, else to the one that says the same, else the new H1 (a rebuilt
 * object header), else — when the focused row went away
 * or its control changed (a notice marked as read) — the same place in the
 * list (the next row, or the previous one at the end), else the panel.
 */
export function keepFocus(box, fn) {
  const a = document.activeElement;
  const inside = Boolean(a) && a !== document.body && box.contains(a);
  const tid = inside ? a.getAttribute('data-testid') : null;
  const wasH1 = inside && a.matches('h1');
  const row = inside ? a.closest('[data-key]') : null;
  const rowTag = row ? row.tagName.toLowerCase() : '';
  const idx = row ? [...row.parentNode.children].indexOf(row) : -1;
  const nth = inside ? alike(box, a).indexOf(a) : -1;
  const said = inside ? says(a) : '';
  fn();
  if (!inside || (a.isConnected && document.activeElement === a)) return;
  // Rows may repeat a data-testid: the one that says the same goes first.
  const all = tid ? [...box.querySelectorAll(`[data-testid="${CSS.escape(tid)}"]`)] : [];
  let n = all.find((x) => says(x) === said) || (row && all.length > 1 ? null : all[0]) || null;
  if (!n && wasH1) n = box.querySelector('h1');
  if (!n && nth >= 0) n = alike(box, a)[nth];
  if (!n && row) {
    const rows = box.querySelectorAll(`${rowTag}[data-key]`);
    const r = rows.length ? rows[Math.min(idx, rows.length - 1)] : null;
    n = r ? (r.querySelector('.acts button') || [...r.querySelectorAll('button')].pop() || r.querySelector('a[href]')) : null;
    if (!n) n = box.closest('.panel[tabindex]') || document.querySelector('#main h1');
  }
  if (n && n !== document.activeElement) n.focus({ preventScroll: true });
}

const mill = document.createElement('template');
/** Our own constant markup (signs, drawings) → its element. Never give it text of the server: set that as text afterwards. */
export function draw(markup) {
  mill.innerHTML = markup;
  return mill.content.firstElementChild;
}
