// SPDX-License-Identifier: MPL-2.0
// The one table. Rows may be objects (obj): then the "…", the right click and the chosen
// rows take their actions from actions.js and nothing is written twice.

import { moreButton, together } from './actions.js';
import { busy, busyRuns, button, spoken } from './controls.js';
import { h, says } from './dom.js';
import { currentLang, t } from './i18n.js';
import { icon, obj as sign } from './icons.js';
import { menuButton } from './menu.js';
import { nameOf } from './objects.js';

/**
 * The first cell of a row: nameCell({ name, note, sign: 'pool', level: 'warn', href }).
 * Without a sign it is the name alone.
 */
export const nameCell = ({ name, note, sign: s, level = 'ok', href, testid }) => h(`${href ? 'a' : 'span'}.nm${s ? '' : '.plain'}`, { href, 'data-testid': testid },
  s ? sign(s, level, 'x24') : null, h('span', h('b', name), spoken(level), note ? h('small', note) : null));

/**
 * table({ columns, rows, key, href, obj, actions, empty, testid, label, sort, filters, select }) →
 * <div class="tbl"> with el.update(rows).
 *
 * columns  [{ key, label, render(row) → node | text, value(row) to sort by, sortable, num, mono,
 *          opt (goes away below 1280 and on a phone), status (the state, under the name on a phone),
 *          primary (the first column by default), sr (a header for screen readers only),
 *          meta: false (not in the line of a phone) or meta(row) → its words there, stLabel }]
 * key(row) → a stable id: focus, a running action and a tick come back to the same row after update()
 * href(row) → '#/…'; the name becomes a link, the whole row opens it
 * obj(row) → a ref ('pool/media'): "…", right click and chosen rows
 * actions(row) → one button or a list of menu items beside (or instead of) the "…"
 * filters  [{ id, label, test(row) }], the first without a test shows all; a chip with no rows is not drawn
 * select   true: ticks, and a bar with what the chosen have in common (needs obj)
 * On a phone a row is two lines: the name with its state, and the other cells joined into one.
 */
export function table({ columns, rows = [], key, href, obj, actions, actionsLabel, empty: emptyText, testid, label, sort, filters, select = false }) {
  const cols = columns.map((c, i) => ({ ...c, primary: c.primary ?? i === 0 }));
  const idOf = key || obj || ((r) => r.id);
  const acted = Boolean(actions || obj);
  let order = sort ? { ...sort } : null;
  let filter = filters?.[0]?.id;
  const picked = new Set();
  const pending = new Set(); // rows whose own button is at work
  const pendingSw = new Map(); // row + switch → what the person set
  const el = h('div.tbl');
  const chips = filters ? h('div.chips', { role: 'group', 'aria-label': t('table.show') }) : null;
  const tbody = h('tbody', { role: 'rowgroup' });
  const thead = h('thead', { role: 'rowgroup' });
  // Roles are written out: a table restyled as lines on a phone loses them in WebKit.
  const tbl = h('table', { role: 'table', 'data-testid': testid, 'aria-label': label }, thead, tbody);
  const none = h('p.none.mut');
  el.append(...[chips, tbl, none].filter(Boolean));
  const cls = (c) => [c.primary ? 'first' : '', c.num ? 'n' : '', c.mono ? 'mono' : '', c.opt ? 'opt' : '', c.status ? 'state' : '', c.cls || ''].filter(Boolean).join(' ') || null;
  const text = (c, row) => { const v = c.render ? c.render(row) : row[c.key]; return v === null || v === undefined || v === '' ? '—' : v; };

  const drawChips = () => {
    if (!chips) return;
    const at = chips.contains(document.activeElement) ? document.activeElement.dataset.id : null;
    chips.replaceChildren(...filters.map((f) => {
      const n = f.test ? rows.filter(f.test).length : rows.length;
      return n || f.id === filter ? h('button.chip', { type: 'button', 'data-id': f.id, 'aria-pressed': String(f.id === filter), onclick: () => { filter = f.id; drawChips(); drawBody(); } }, f.label, h('span', String(n))) : null;
    }).filter(Boolean));
    chips.hidden = chips.childElementCount < 3;
    if (at) chips.querySelector(`[data-id="${CSS.escape(at)}"]`)?.focus();
  };

  const drawHead = () => {
    const at = thead.contains(document.activeElement) ? document.activeElement.dataset.col : null;
    thead.replaceChildren(h('tr', { role: 'row' },
      select ? h('td.pick', { role: 'columnheader' }, h('span.vh', t('table.pick'))) : null,
      cols.map((c) => {
        const dir = order && order.key === c.key ? order.dir : null;
        return h('th', { role: 'columnheader', class: [c.num ? 'n' : '', c.opt ? 'opt' : ''].filter(Boolean).join(' ') || null, scope: 'col', 'aria-sort': dir ? (dir === 'asc' ? 'ascending' : 'descending') : null },
          c.sortable ? h('button', { type: 'button', 'data-col': c.key, onclick: () => { order = { key: c.key, dir: dir === 'asc' ? 'desc' : 'asc' }; drawHead(); drawBody(); } }, c.label, icon(dir === 'desc' ? 'chevron-down' : 'chevron-up', 'dir'))
            : c.sr ? h('span.vh', c.label) : c.label);
      }),
      acted ? h('td.acts', { role: 'columnheader' }, h('span.vh', t('common.actions'))) : null));
    if (at) thead.querySelector(`[data-col="${CSS.escape(at)}"]`)?.focus();
  };

  const shown = () => {
    const f = filters?.find((x) => x.id === filter);
    const list = f?.test ? rows.filter(f.test) : [...rows];
    const c = order && cols.find((x) => x.key === order.key);
    if (!c) return list;
    const val = (r) => (c.value ? c.value(r) : r[c.key]);
    return list.sort((a, b) => {
      const x = val(a), y = val(b);
      const d = typeof x === 'number' && typeof y === 'number' ? x - y : String(x ?? '').localeCompare(String(y ?? ''), currentLang());
      return order.dir === 'desc' ? -d : d;
    });
  };

  const drawRow = (row) => {
    const id = String(idOf(row));
    const ref = obj ? obj(row) : null;
    const link = href ? href(row) : null;
    const meta = [];
    const cells = cols.map((c) => {
      let v = text(c, row);
      if (c.primary && !(v instanceof Element && v.classList.contains('nm'))) v = h(`${link ? 'a' : 'span'}.nm.plain`, { href: link }, h('span', h('b', v)));
      if (c.status && c.stLabel && v instanceof Element && v.classList.contains('say')) v.insertBefore(h('span.only-phone', `${c.label}:`), v.lastElementChild);
      if (!c.primary && !c.status && c.meta !== false) {
        const words = typeof c.meta === 'function' ? c.meta(row) : v instanceof Node ? v.textContent.trim() : String(v);
        if (words && words !== '—') meta.push(words);
      }
      const td = h('td', { role: 'cell', class: cls(c) }, v);
      if (c.primary) td.title = td.textContent.trim();
      return td;
    });
    const own = actions ? [actions(row)].flat().filter(Boolean) : [];
    const node = own.find((x) => x instanceof Node);
    const head = cells[cols.findIndex((c) => c.primary)];
    const called = head.querySelector('b')?.textContent.trim() || head.title; // the name without the note under it
    const acts = [node, own.length && !node ? menuButton({ label: actionsLabel ? actionsLabel(row) : t('common.actions_for', { name: called }), iconOnly: true, items: own, title: called }) : null,
      ref && !(own.length && !node) ? moreButton(ref) : null].filter(Boolean);
    if (pending.has(id) && acts[0] instanceof HTMLButtonElement) for (const a of ['aria-disabled', 'aria-busy']) acts[0].setAttribute(a, 'true');
    return h('tr', { role: 'row', 'data-key': id, 'data-obj': ref, 'data-href': link, class: picked.has(id) ? 'on' : null },
      select ? h('td.pick', { role: 'cell' }, h('label', h('input', { type: 'checkbox', 'data-pick': id, checked: picked.has(id), 'aria-label': t('table.pick_one', { name: ref ? nameOf(ref) : id }) }))) : null,
      cells, acted ? h('td.acts', { role: 'cell' }, h('span', acts)) : null,
      meta.length ? h('td.meta', { role: 'cell' }, meta.join(' · ')) : null);
  };

  function drawBody() {
    const was = tbody.contains(document.activeElement) ? document.activeElement : null;
    const at = was && { key: was.closest('tr')?.dataset.key, testid: was.dataset.testid, said: says(was), pick: was.dataset.pick, more: was.matches('.acts .ico'), i: [...tbody.children].indexOf(was.closest('tr')) };
    const list = shown();
    tbody.replaceChildren(...list.map(drawRow));
    tbl.hidden = !list.length;
    tbl.classList.toggle('picking', picked.size > 0);
    none.hidden = list.length > 0;
    none.textContent = emptyText || t('common.none');
    // A switch whose change is still running comes back as the person set it, busy.
    for (const [id, want] of pendingSw) {
      const [k, tid] = id.split('\u0000');
      const inp = tbody.querySelector(`tr[data-key="${CSS.escape(k)}"] input[data-testid="${CSS.escape(tid)}"]`);
      if (inp) { inp.checked = want; inp.setAttribute('aria-disabled', 'true'); inp.setAttribute('aria-busy', 'true'); }
    }
    if (at) giveBack(at);
  }

  /** Focus comes back to the same control, else to the row, else to the row now in its place. */
  function giveBack({ key: k, testid: tid, said, pick, more, i }) {
    const all = [...tbody.querySelectorAll('tr[data-key]')];
    const same = all.find((r) => r.dataset.key === k);
    const row = same || all[Math.min(Math.max(i, 0), all.length - 1)];
    const to = row && ((same && tid && row.querySelector(`[data-testid="${CSS.escape(tid)}"]`)) || (pick && row.querySelector('[data-pick]')) || (same && [...row.querySelectorAll('a, button')].find((x) => says(x) === said)) || (more && row.querySelector('.acts .ico')) || row.querySelector('.acts button, .acts a') || row.querySelector('a[href], button, input'));
    if (to) { to.focus({ preventScroll: true }); return; }
    const head = el.closest('section')?.querySelector('h2') || document.querySelector('#main h1');
    if (head) { if (!head.hasAttribute('tabindex')) head.tabIndex = -1; head.focus({ preventScroll: true }); }
  }

  // A row's own button at work: it stays busy across redraws, never a second click on the same row.
  tbody.addEventListener('click', (ev) => {
    const b = ev.target.closest('.acts button');
    const run = b && busyRuns.get(b);
    const k = run && b.closest('tr').dataset.key;
    if (!k || pending.has(k)) return;
    pending.add(k);
    run.finally(() => { pending.delete(k); if (el.isConnected) drawBody(); });
  });
  tbody.addEventListener('change', (ev) => {
    const box = ev.target.closest('[data-pick]');
    if (box) { picked[box.checked ? 'add' : 'delete'](box.dataset.pick); drawBody(); drawBar(); return; }
    const inp = ev.target.closest('input[role=switch]');
    const run = inp && busyRuns.get(inp);
    const k = run && inp.dataset.testid && inp.closest('tr')?.dataset.key;
    if (!k) return;
    const id = `${k}\u0000${inp.dataset.testid}`;
    pendingSw.set(id, inp.checked);
    run.finally(() => { pendingSw.delete(id); if (el.isConnected) drawBody(); });
  });
  tbody.addEventListener('click', (ev) => {
    const tr = ev.target.closest('tr[data-href]');
    if (!tr || ev.target.closest('a, button, input, select, label, summary') || String(getSelection() || '').length) return;
    location.hash = tr.dataset.href;
  });

  let bar = null;
  const unpick = () => { picked.clear(); drawBody(); drawBar(); };
  function drawBar() {
    bar?.remove();
    bar = null;
    const chosen = rows.filter((r) => picked.has(String(idOf(r)))).map(obj);
    if (!chosen.length) return;
    const list = together(chosen);
    bar = h('div.pickbar.glass', { role: 'toolbar', 'aria-label': t('table.picked_label') }, h('b', { 'aria-live': 'polite' }, t('table.picked', { n: chosen.length })),
      list.length ? list.map((x) => h('button', { type: 'button', onclick: (ev) => busy(ev.currentTarget, () => x.run()).then(unpick) }, icon(x.icon), x.label)) : h('span.mut', t('table.no_common')),
      button({ label: t('table.unpick'), icon: 'close', iconOnly: true, onClick: unpick }));
    el.append(bar);
  }

  el.update = (next) => {
    rows = next || [];
    for (const k of picked) if (!rows.some((r) => String(idOf(r)) === k)) { picked.delete(k); }
    drawChips();
    drawBody();
    if (picked.size || bar) drawBar();
  };
  drawHead();
  el.update(rows);
  return el;
}
