// SPDX-License-Identifier: MPL-2.0
// The one list of what can be done with an object. The panel "What you can do", the button "…",
// the right click and "All actions" on a phone all draw it, so they never differ.
//
//   register(kind, (ctx, object, ref) => groups)
//     groups   [[action, …], …] in the order: main, files, care, disconnect, delete last
//     action   { id, label, icon, hint?, run()? | href?, danger?, why?, testid?, many? }
//              hint  what follows, a few words       why   why it cannot run now (then it stays, dimmed)
//              run   async; errors become a message  many  the label of the same action for several objects
//              a null or false action is left out: what this server cannot do is not drawn at all
//     object   find(ref), fresh at every drawing     ctx   { store, features, session, navigate(hash), refresh(keys) }
//   registerCreate(order, (ctx) => item | null)      one line of "Create": the same fields, sign instead of icon; long is what to do in full

import { find, hostname, hrefOf, nameOf, signOf, levelOf, parse } from './objects.js';
import { h, isPhone } from './dom.js';
import { t } from './i18n.js';
import { button } from './controls.js';
import { actRow, closeMenus, openMenu } from './menu.js';
import { store } from './store.js';
import { fail } from './toast.js';

const providers = new Map();
const makers = [];
export function register(kind, fn) { if (!providers.has(kind)) providers.set(kind, []); providers.get(kind).push(fn); }
export function registerCreate(order, fn) { makers.push({ order, fn }); makers.sort((a, b) => a.order - b.order); }

const go = (hash) => { location.hash = hash; };
/** What a provider may use; the fields are those of the ctx of a page, so the same function serves both. */
export const ctx = {
  store, get features() { return store.features; }, session: null, params: {}, isPhone,
  host: hostname, alive: () => Boolean(ctx.session), go, navigate: go, refresh: (keys) => store.refresh(keys),
};

const tidy = (groups) => groups.filter(Boolean).map((g) => g.filter(Boolean)).filter((g) => g.length);

/** The groups of actions of an object; `here` leaves out the line that leads to the page we are on. */
export function actionsOf(ref, { here = false } = {}) {
  const object = find(ref);
  if (!object) return [];
  const groups = (providers.get(parse(ref)[0]) || []).flatMap((fn) => fn(ctx, object, ref));
  return tidy(groups.map((g) => g && g.filter((x) => x && !(here && x.href === hrefOf(ref)))));
}
export const createItems = () => tidy([makers.map(({ fn }) => fn(ctx))])[0] || [];

const start = (it) => Promise.resolve().then(() => it.run?.()).catch(fail);
const items = (groups) => groups.map((g) => g.map((it) => ({ ...it, onSelect: () => start(it) })));

/** The menu of an object at a button or a point {x, y}. */
export function openActions(at, ref) {
  const groups = actionsOf(ref);
  const open = { id: 'open', label: t('act.open'), icon: 'info', href: hrefOf(ref) };
  // Nothing to do with it from here is still a way to its page.
  openMenu(at, items(groups.length ? groups : [[open]]), { title: nameOf(ref), sign: signOf(ref), level: levelOf(ref), label: t('common.actions_for', { name: nameOf(ref) }), cls: 'acts-menu' });
}

/** The "…" of an object. */
export function moreButton(ref) {
  const el = button({
    label: t('common.actions_for', { name: nameOf(ref) }), icon: 'more', iconOnly: true, expanded: false,
    onClick: (_, b) => { if (b.getAttribute('aria-expanded') === 'true') closeMenus(); else openActions(b, ref); },
  });
  el.setAttribute('aria-haspopup', 'menu');
  return el;
}

/** The same list as a panel beside the object. */
export const actionList = (ref) => actionsOf(ref, { here: true }).map((g) => h('ul', g.map((it) => h('li', actRow(it, { onPick: (x, el) => { if (!x.href) busyRow(el, x); } })))));
function busyRow(el, it) { el.setAttribute('aria-busy', 'true'); start(it).finally(() => el.removeAttribute('aria-busy')); }

/** Actions that several chosen objects have in common: [{ id, label, icon, run() }]. */
export function together(list) {
  const all = list.map((r) => actionsOf(r).flat().filter((x) => x.many && !x.why && x.run));
  return (all[0] || []).filter((x) => all.every((l) => l.some((y) => y.id === x.id)))
    .map((x) => ({ ...x, label: x.many, run: async () => { for (const l of all) await l.find((y) => y.id === x.id).run(); } }));
}
