// SPDX-License-Identifier: MPL-2.0
// What floats at a button: menus and small panels. On a phone they come from below.

import { afterAnimation, h, isPhone, uid } from './dom.js';
import { t } from './i18n.js';
import { icon, obj } from './icons.js';
import { button } from './controls.js';
import { fail } from './toast.js';

const open = new Set();

/**
 * Remembers where focus should go back to. Polls may rebuild the opener while
 * a menu or dialog is open, so besides the element keep what finds its
 * successor: its data-testid or aria-label, inside the same row (data-key).
 */
export function focusRef(el) {
  if (!el || !(el instanceof HTMLElement) || el === document.body) return null;
  const row = el.closest('[data-key]');
  return { el, testid: el.dataset.testid || null, label: el.getAttribute('aria-label'), key: row ? row.dataset.key : null };
}

/** Focuses the opener, else its rebuilt twin, else the page's H1 (never <body>). */
export function refocus(ref) {
  if (!ref) return;
  if (ref.el.isConnected) { ref.el.focus({ preventScroll: true }); return; }
  const scopes = ref.key ? [...document.querySelectorAll(`[data-key="${CSS.escape(ref.key)}"]`)] : [document];
  let next = null;
  for (const sc of scopes) {
    next = (ref.testid && sc.querySelector(`[data-testid="${CSS.escape(ref.testid)}"]`))
      || (ref.label && sc.querySelector(`[aria-label="${CSS.escape(ref.label)}"]`)) || null;
    // A twin still busy cannot take focus: its row's first control can.
    if (next && next.disabled) next = sc === document ? null : sc.querySelector('a[href], button:not(:disabled)');
    if (next) break;
  }
  if (!next) next = document.querySelector('#main h1');
  if (next) next.focus({ preventScroll: true });
}

/** Closes every open menu (the shell calls it on a new page). */
export function closeMenus() { for (const m of [...open]) m.close(false); }

/**
 * A panel at `at`: a button, or a point {x, y} (right click). float(at, nodes,
 * {label, role: 'menu'|'dialog', cls: 'wide'|'narrow'|'acts-menu', low}) → {el, close}.
 * Esc, a click outside, another page close it; focus goes back to the button.
 */
export function float(at, nodes, { label, role = 'dialog', cls = '', low = isPhone() } = {}) {
  closeMenus();
  const anchor = at instanceof Element ? at : null;
  const back = focusRef(anchor || document.activeElement);
  const el = h(`div.menu.glass${low ? '.low' : ''}`, { class: cls, role, 'aria-label': label, tabIndex: -1 }, nodes);
  const shade = low ? h('div.shade') : null;
  document.body.append(...[shade, el].filter(Boolean));
  if (!low) place(el, anchor, at);
  if (anchor) anchor.setAttribute('aria-expanded', 'true');
  const entry = {
    el,
    close(giveBack = true) {
      if (!open.delete(entry)) return;
      if (anchor) anchor.setAttribute('aria-expanded', 'false');
      document.removeEventListener('pointerdown', onDown, true);
      document.removeEventListener('keydown', onEsc, true);
      window.removeEventListener('scroll', onAway, true);
      window.removeEventListener('resize', onAway);
      if (shade) shade.remove();
      el.classList.add('leaving');
      afterAnimation(el, () => el.remove(), 160);
      if (giveBack) refocus(back);
    },
  };
  const onDown = (ev) => { if (!el.contains(ev.target) && !(anchor && anchor.contains(ev.target))) entry.close(false); };
  // The page slid from under the menu: close it. A scroll that ends just as the menu opens is not that.
  const spot = () => (anchor ? anchor.getBoundingClientRect().top : window.scrollY);
  const from = spot();
  const onAway = (ev) => { if (!low && (ev.type === 'resize' || Math.abs(spot() - from) > 4) && !(ev.target instanceof Node && el.contains(ev.target))) entry.close(false); };
  // On the document: a screen reader walks the menu without moving the focus into it.
  const onEsc = (ev) => { if (ev.key === 'Escape') { ev.preventDefault(); ev.stopPropagation(); entry.close(); } };
  open.add(entry);
  document.addEventListener('pointerdown', onDown, true);
  document.addEventListener('keydown', onEsc, true);
  window.addEventListener('scroll', onAway, true);
  window.addEventListener('resize', onAway);
  return entry;
}

function place(el, anchor, at) {
  const r = anchor ? anchor.getBoundingClientRect() : { left: at.x, right: at.x, top: at.y, bottom: at.y };
  const w = el.offsetWidth, tall = el.offsetHeight, gap = anchor ? 8 : 2;
  const below = r.bottom + gap + tall < innerHeight - 8;
  const top = below ? r.bottom + gap : anchor ? r.top - gap - tall : innerHeight - tall - 8;
  el.style.left = `${Math.min(Math.max(8, anchor ? r.right - w : r.left), innerWidth - w - 8)}px`;
  el.style.top = `${Math.max(8, top)}px`;
  el.style.transformOrigin = `${anchor ? 'right' : 'left'} ${below ? 'top' : 'bottom'}`;
}

/**
 * One row of a menu or of the panel of actions. What cannot run now keeps its
 * place and focus, a click does nothing and `why` stands under its name.
 * {id, label, hint, icon, sign, href, external, onSelect, danger, disabled, why, checked, testid}
 */
export function actRow(it, { role, onPick } = {}) {
  const off = Boolean(it.why || it.disabled);
  const note = it.why || (off ? it.title : '') || it.hint;
  const nid = note ? uid('note') : null;
  const inner = [it.sign ? obj(it.sign, 'ok', 'x24') : it.checked !== undefined ? (it.checked ? icon('check') : h('i.i')) : it.icon ? icon(it.icon) : null,
    h('span', h('b', it.label), note ? h('small', { id: nid }, note) : null)];
  const props = {
    class: it.danger ? 'danger' : null, role: it.checked !== undefined && role ? 'menuitemradio' : role, tabIndex: role ? -1 : null,
    'aria-checked': it.checked === undefined ? null : String(it.checked), 'aria-disabled': off ? 'true' : null,
    'aria-describedby': nid, 'data-testid': it.testid, 'data-act': it.id,
  };
  const el = it.href && !off
    ? h('a.act', { ...props, href: it.href, target: it.external ? '_blank' : null, rel: it.external ? 'noopener noreferrer' : null }, inner)
    : h('button.act', { ...props, type: 'button' }, inner);
  // The name is read without the note; the note is its description.
  if (note) el.setAttribute('aria-label', it.label);
  el.addEventListener('click', (ev) => {
    if (off || el.getAttribute('aria-busy') === 'true') { ev.preventDefault(); return; }
    if (onPick) onPick(it, el, ev);
  });
  return el;
}

/** Items or groups of items; {separator: true} also starts a group. */
function groupsOf(items) {
  const out = [[]];
  for (const it of items.filter(Boolean)) {
    if (Array.isArray(it)) { out.push(it.filter(Boolean), []); } else if (it.separator) out.push([]);
    else out[out.length - 1].push(it);
  }
  return out.filter((g) => g.length);
}

/**
 * A menu at a button or a point: openMenu(at, items, {title, sign, level, label}).
 * items: rows of actRow() or groups of them. Arrows, Home, End and the first
 * letters move, Enter picks, Tab and Esc close.
 */
export function openMenu(at, items, { title, sign, level = 'ok', label, cls = '' } = {}) {
  const rows = [];
  const lists = groupsOf(items).map((g) => h('ul', { role: 'group' }, g.map((it) => {
    const row = actRow(it, { role: 'menuitem', onPick: () => { entry.close(!it.href); if (it.onSelect) Promise.resolve().then(() => it.onSelect()).catch(fail); } });
    rows.push(row);
    return h('li', { role: 'none' }, row);
  })));
  const head = title ? h('h2', { role: 'presentation' }, sign ? obj(sign, level) : null, h('span', title)) : null;
  const entry = float(at, [head, lists], { label: label || title || t('common.actions'), role: 'menu', cls });
  let typed = '', typedAt = 0;
  entry.el.addEventListener('keydown', (ev) => {
    const i = rows.indexOf(document.activeElement);
    const to = { ArrowDown: i + 1, ArrowUp: i - 1, Home: 0, End: rows.length - 1 }[ev.key];
    if (to !== undefined) { ev.preventDefault(); rows[(to + rows.length) % rows.length]?.focus(); } else if (ev.key === 'Tab') { ev.preventDefault(); entry.close(); } else if (ev.key.length === 1 && /\S/.test(ev.key)) {
      typed = Date.now() - typedAt < 700 ? typed + ev.key.toLowerCase() : ev.key.toLowerCase();
      typedAt = Date.now();
      [...rows.slice(i + 1), ...rows].find((x) => x.querySelector('b').textContent.toLowerCase().startsWith(typed))?.focus();
    }
  });
  (rows[0] || entry.el).focus({ focusVisible: false });
  return entry;
}

/** A button that opens a menu: menuButton({label, icon, iconOnly, items, testid, kind, small, title, sign}). items may be a function. */
export function menuButton({ label, icon: ic = 'more', iconOnly = false, items, testid, kind = '', small = false, title, sign }) {
  const btn = button({
    label, icon: ic, iconOnly, kind, small, testid, expanded: false,
    onClick: (_, el) => {
      if (el.getAttribute('aria-expanded') === 'true') { closeMenus(); return; }
      openMenu(el, typeof items === 'function' ? items() : items, { title, sign, label, cls: 'acts-menu' });
    },
  });
  btn.setAttribute('aria-haspopup', 'menu');
  return btn;
}
