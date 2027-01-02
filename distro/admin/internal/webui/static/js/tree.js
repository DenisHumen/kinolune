// SPDX-License-Identifier: MPL-2.0
// The tree of everything: datacenter, server, storages with their disks, folders, containers, people.
// There is one tree in the page: in the rail on a computer, on the page "Everything" on a phone.
// A closed branch shows the worst mark of what is inside; an open one leaves it on the culprit.

import { spoken } from './controls.js';
import { h } from './dom.js';
import { currentLang, osVersion, percent, t } from './i18n.js';
import { icon, obj, worst } from './icons.js';
import { seek } from './kit.js';
import { freeDisks, looseWord, membersOf, systemDisks } from './case.js';
import { find, hrefOf, levelOf, nameOf, refAt, refs, signOf } from './objects.js';
import { store } from './store.js';

const KEY = 'tree.open';
const kept = (() => { try { return JSON.parse(localStorage.getItem(KEY) || '{}') || {}; } catch { return {}; } })();
const ofFree = (d) => (d?.erase?.state === 'running' ? t('disk.erasing_short') : d?.spare ? t('disk.is_spare') : looseWord(d, true));
const LONG = 30; // rows after which the tree gets its own filter

/** More nodes from page modules: branch('server/all', () => [node, …]). A node is { ref, end?, kids?, soft? }. */
const extra = new Map();
export const branch = (ref, fn) => { extra.set(ref, [...(extra.get(ref) || []), fn]); };

const on = (feature, key) => store.features[feature] !== false && Boolean(store.features[feature]) && store.get(key).status !== 'off';
const count = (key, n) => (store.data(key) ? String(n) : '…');
const temp = (d) => (d?.health?.temperature_c > 0 ? `${Math.round(d.health.temperature_c)} °C` : '');

/** The whole tree: [{ ref, end, kids, below }]; below: refs whose marks climb here because they have no row. */
export function model() {
  const disk = (ref, end) => ({ ref, end: end ?? temp(find(ref)) });
  const pool = (ref) => {
    const x = find(ref);
    return { ref, end: x.size ? percent(1 - (x.free || 0) / x.size) : '', shut: true, kids: membersOf(ref).filter((m) => m.ref).map((m) => disk(m.ref)) };
  };
  const pools = [...refs('pool'), ...refs('archive')];
  const shares = refs('share');
  // The server drops TimeMachine from its list while it is off: it stays here so it can be turned on again.
  const tm = store.data('sharing') && !shares.includes('share/TimeMachine') ? [{ ref: 'share/TimeMachine', end: t('share.access.off') }] : [];
  const sys = store.data('system');
  const server = {
    ref: 'server/all',
    kids: [
      on('media', 'libraryStatus') ? { ref: 'library/all' } : null,
      { ref: 'group/pools', end: count('storage', pools.length), kids: [...pools.map(pool), ...freeDisks().map((r) => disk(r, ofFree(find(r)))), ...systemDisks().map((r) => disk(r, t('case.system_short')))] },
      store.features.sharing ? { ref: 'group/shares', end: count('sharing', shares.length), kids: [...shares.map((ref) => ({ ref })), ...tm] } : null,
      on('apps', 'apps') ? { ref: 'group/containers', end: count('apps', refs('container').length), kids: refs('container').map((ref) => ({ ref })) } : null,
      { ref: 'network/all', below: refs('device').filter((r) => levelOf(r) !== 'off') },
      store.features.backups ? { ref: 'group/backups', end: count('backups', refs('backup').length), below: [...refs('backup'), ...refs('versions')] } : null,
      { ref: 'system/all', end: sys ? osVersion(sys.os_version).release : '', below: refs('service') },
      ...(extra.get('server/all') || []).flatMap((fn) => fn()),
    ].filter(Boolean),
  };
  return [{ ref: 'datacenter/all', fixed: true, kids: [server, store.features.users ? { ref: 'group/people', end: count('users', refs('person').length) } : null, ...(extra.get('datacenter/all') || []).flatMap((fn) => fn())].filter(Boolean) }];
}

const open = (n) => Boolean(n.kids?.length) && (n.fixed || (kept[n.ref] ?? !(n.shut || n.kids.length > 8)));
const levelBelow = (n) => worst([levelOf(n.ref), ...(n.below || []).map(levelOf), ...(n.kids || []).map(levelBelow)]);
const keyOf = (n) => hrefOf(n.ref).slice(2);

/** Which row stands for the page at `path`: the object itself, else the list it is in. */
export function chosenFor(path) {
  const ref = refAt(path);
  const kind = ref?.split('/')[0];
  const list = { storage: 'group/pools', shares: 'group/shares', apps: 'group/containers', backups: 'group/backups', services: 'system/all', network: 'network/all', people: 'group/people', catalog: 'group/containers', build: 'group/containers', library: 'library/all' }[path.split('/')[0]];
  if (['service', 'device', 'backup', 'versions', 'person', 'film'].includes(kind)) return list;
  if (!ref) return list || '';
  return ref.startsWith('share/') || find(ref) ? ref : list || '';
}

export function createTree() {
  const filterBox = h('div');
  const list = h('ul.tree', { role: 'tree', 'aria-label': t('tree.label') });
  const el = h('div.treebox', filterBox, list);
  let chosen = '';
  let openedFor = null;
  let text = '';
  let drawn = '';
  let at = '';

  function rows() {
    const out = [];
    const walk = (n, level) => {
      const isOpen = text ? Boolean(n.kids?.length) : open(n);
      out.push({ ...n, level, isOpen: n.kids?.length && !n.fixed ? isOpen : undefined, mark: isOpen ? levelOf(n.ref) : ((m) => (m === 'ok' ? levelOf(n.ref) : m))(levelBelow(n)) });
      if (isOpen) for (const k of n.kids) walk(k, level + 1);
    };
    for (const n of model()) walk(n, 1);
    return text ? out.filter((n) => nameOf(n.ref).toLowerCase().includes(text)) : out;
  }

  function openPath(nodes, ref) {
    for (const n of nodes) if (n.ref === ref || openPath(n.kids || [], ref)) { if (n.ref !== ref && !n.fixed) kept[n.ref] = true; return true; }
    return false;
  }

  function draw(path) {
    if (path !== undefined) chosen = chosenFor(path);
    // What is above the chosen object opens once, when it is chosen; then the person may close it.
    if (chosen !== openedFor) { openedFor = chosen; if (chosen) openPath(model(), chosen); }
    const all = rows();
    // Tab comes to the row of this page, unless the person is in the tree already.
    const here = all.some((n) => n.ref === chosen);
    if (here && !list.contains(document.activeElement)) at = chosen;
    if (!all.some((n) => n.ref === at)) at = here ? chosen : all[0]?.ref;
    const long = all.length > LONG || Boolean(text);
    if (long && !filterBox.firstChild) filterBox.append(seek({ label: t('tree.filter'), onInput: (v) => { text = v.trim().toLowerCase(); draw(); } }));
    if (!long) filterBox.replaceChildren();
    const sig = JSON.stringify([all.map((n) => [n.ref, n.level, n.isOpen, n.mark, n.end, nameOf(n.ref)]), chosen, currentLang()]);
    if (sig === drawn) return;
    drawn = sig;
    const had = list.contains(document.activeElement);
    list.replaceChildren(...all.map((n) => h('li', { role: 'none' }, h(`a.lv${n.level}`, {
      role: 'treeitem', href: hrefOf(n.ref), 'aria-level': n.level, 'aria-expanded': n.isOpen === undefined ? null : String(n.isOpen),
      'aria-current': n.ref === chosen ? 'page' : null, 'aria-selected': String(n.ref === chosen), tabIndex: n.ref === at ? 0 : -1,
      'data-ref': n.ref, 'data-obj': n.ref, 'data-testid': `tree-${keyOf(n).replace(/\//g, '-')}`,
    }, h('i.tw', n.isOpen === undefined ? null : icon('chevron-right')), obj(signOf(n.ref), n.mark), h('span.name', nameOf(n.ref)), spoken(n.mark), n.end ? h(`span.end${/\d/.test(n.end) ? '' : '.word'}`, n.end) : null))));
    if (had) rowOf(at)?.focus({ preventScroll: true });
  }

  const rowOf = (ref) => list.querySelector(`[data-ref="${CSS.escape(ref)}"]`);
  const go = (a) => { if (!a) return; rowOf(at)?.setAttribute('tabindex', -1); at = a.dataset.ref; a.tabIndex = 0; a.focus(); };
  function toggle(a, want) {
    const now = a.getAttribute('aria-expanded');
    if (now === null || now === String(want)) return false;
    kept[a.dataset.ref] = now !== 'true';
    localStorage.setItem(KEY, JSON.stringify(kept));
    at = a.dataset.ref;
    draw();
    rowOf(at)?.scrollIntoView({ block: 'nearest' });
    return true;
  }

  list.addEventListener('click', (ev) => {
    const a = ev.target.closest('a');
    if (a && ev.target.closest('.tw')?.firstChild) { ev.preventDefault(); toggle(a); rowOf(a.dataset.ref)?.focus({ preventScroll: true }); }
  });
  list.addEventListener('focusin', (ev) => { const a = ev.target.closest('a'); if (a && a.dataset.ref !== at) { rowOf(at)?.setAttribute('tabindex', -1); at = a.dataset.ref; a.tabIndex = 0; } });
  let typed = '', typedAt = 0;
  list.addEventListener('keydown', (ev) => {
    const a = ev.target.closest('a');
    if (!a || ev.altKey || ev.ctrlKey || ev.metaKey) return;
    const all = [...list.querySelectorAll('a')];
    const i = all.indexOf(a);
    const level = +a.ariaLevel;
    const step = { ArrowDown: () => go(all[i + 1]), ArrowUp: () => go(all[i - 1]), Home: () => go(all[0]), End: () => go(all.at(-1)),
      ArrowRight: () => { if (!toggle(a, true) && a.getAttribute('aria-expanded') === 'true') go(all[i + 1]); },
      ArrowLeft: () => { if (!toggle(a, false)) go(all.slice(0, i).reverse().find((x) => +x.ariaLevel < level)); },
      ' ': () => a.click() }[ev.key];
    if (step) { ev.preventDefault(); step(); return; }
    if (ev.key.length !== 1 || !/\S/.test(ev.key)) return;
    typed = Date.now() - typedAt < 700 ? typed + ev.key.toLowerCase() : ev.key.toLowerCase();
    typedAt = Date.now();
    go([...all.slice(i + (typed.length === 1 ? 1 : 0)), ...all].find((x) => x.querySelector('.name').textContent.toLowerCase().startsWith(typed)));
  });

  return { el, draw };
}
