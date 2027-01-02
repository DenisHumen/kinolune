// SPDX-License-Identifier: MPL-2.0
// What can be installed: the shelf (#/catalog), one app before it is installed (#/catalog/<app>),
// the window "Install" and the small shelf that "Create" opens. The names are words and the glyphs
// are ours: no logos of other projects.

import { registerCreate } from '../actions.js';
import { post } from '../api.js';
import { leftOf } from '../left.js';
import { poolTitle, store } from '../store.js';
import { appGlyph, appLevel, art, blank, button, bytes, date, dialog, field, fold, h, icon, kv, linkButton, listPage, live, obj, panel, points, seek, select, t, tally, toast, withMark } from '../ui.js';
import { apps, ask, doorOf, enc, entries, entry, folderWords, freePort, limitWord, memorySteps, pickFolder, picks, poolOptions, pools, portError, shut, sizeOf, words } from './apps-parts.js';

/** The app made from this line of the catalogue, if there is one. */
const standing = (id) => apps().find((a) => a.catalog === id) || null;
const picture = (e, a = standing(e.id)) => { const level = a ? appLevel(a) : 'ok'; return withMark(art.container(appGlyph({ catalog: e.id }), level), level); };
const CATS = () => ({ photos: t('cat.photos'), files: t('cat.files'), downloads: t('cat.downloads'), reading: t('cat.reading'), home: t('cat.home'), tools: t('cat.tools') });

/** A box of the shelf: a link to the page of the app, or a button when `onPick` is given. */
function crate(e, onPick) {
  const a = onPick ? null : standing(e.id);
  const inside = [picture(e, a), h('b', e.title), h('small', a ? t('cat.here') : words(e.what))];
  return onPick ? h('button.crate', { type: 'button', 'data-testid': `crate-${e.id}`, onclick: () => onPick(e) }, inside)
    : h('a.crate', { href: a ? `#/apps/${enc(a.id)}` : `#/catalog/${enc(e.id)}`, 'data-testid': `crate-${e.id}` }, inside);
}
const few = (n, onPick) => h('ul.wall6', entries().filter((e) => !standing(e.id)).slice(0, n).map((e) => h('li', crate(e, onPick))));
export const fewCrates = (n) => few(n, (e) => install(e));

/* ---- the window "Install" ---- */

/** One folder the app asks for: what for, which one was chosen, a button. */
function folderRow(key, f, chosen, name) {
  const box = h('div.give');
  const err = h('p.er', { role: 'alert', hidden: true });
  const draw = () => {
    const path = chosen[key];
    const w = path ? folderWords(path) : null;
    box.replaceChildren(obj('folder', path ? 'ok' : 'off', 'x24'), h('span', h('b', w ? w.name : f.optional ? t('cat.folder_maybe') : t('cat.folder_need')), h('small', w ? `${w.note ? `${w.note}. ` : ''}${f.write ? t('cat.folder_write') : t('cat.folder_read')}` : words(f.about)), err),
      h('span.app-tools', path && f.optional ? button({ label: t('cat.folder_drop'), icon: 'close', iconOnly: true, onClick: () => { delete chosen[key]; draw(); box.querySelector('.btn').focus(); } }) : null,
        button({
          label: path ? t('cat.folder_other') : t('cat.folder_choose'), small: true, testid: `folder-${key}`,
          onClick: async () => { const p = await pickFolder({ title: t('app.folder_title', { name }), value: path }); if (p) { chosen[key] = p; err.hidden = true; draw(); box.querySelector('[data-testid]').focus(); } },
        })));
  };
  box.fail = (text) => { err.textContent = text; err.hidden = !text; if (text) box.querySelector('[data-testid]').focus(); };
  draw();
  return box;
}

/** Installs an app on the data it left here before. Resolves the app, 'empty' or null. */
function again(name, list) {
  const note = (l) => [t('app.left_on', { pool: poolTitle(l.pool) }), l.here ? t('app.left_from', { date: date(l.created) }) : t('app.left_other')].join(' ');
  const which = list.length > 1 ? picks(list.map((l) => ({ value: `${l.pool}/${l.id}`, sign: 'container', label: l.title || l.id, note: note(l) })), `${list[0].pool}/${list[0].id}`, t('app.left_title')) : null;
  const err = h('div.alert.bad', { hidden: true, role: 'alert' });
  return dialog({
    title: t('cat.left_q', { name }), testid: 'app-left-dialog',
    body: h('div.stack', h('p', t('cat.left_text')), which || h('p.mut', note(list[0])), err),
    buttons: [{ label: t('common.cancel') }, { label: t('cat.left_empty'), testid: 'left-empty', value: 'empty' }, {
      label: t('cat.left_use'), kind: 'primary', testid: 'left-use',
      onClick: async () => {
        err.hidden = true;
        const l = list.find((x) => `${x.pool}/${x.id}` === which?.value()) || list[0];
        try { return await ask(() => post('/api/v1/apps', { pool: l.pool, left: l.id }, { label: t('app.task_install', { name: l.title || name }) })); } catch (x) {
          if (x.status === 401) return false;
          err.textContent = x.message || t('cat.failed');
          err.hidden = false;
          return false;
        }
      },
    }],
  });
}

export async function install(e) {
  await store.refresh(['apps', ...(store.data('storage') ? [] : ['storage'])]);
  const name = e.title;
  const list = pools();
  if (!list.length) {
    await dialog({ title: t('app.no_pools'), body: h('p.mut', t('app.no_pools_text')), buttons: [{ label: t('common.close') }, { label: t('tree.pools'), kind: 'primary', onClick: () => { location.hash = '#/storage'; return true; } }] });
    return;
  }
  const left = leftOf(e.id, store.data('apps'));
  if (left.length) {
    const a = await again(name, left);
    if (!a) return;
    if (a !== 'empty') {
      toast(t('cat.going', { name }), 'ok');
      if (a.id) location.hash = `#/apps/${enc(a.id)}`;
      return;
    }
  }
  const usual = e.web.port;
  const free = freePort(usual);
  const by = free === usual ? '' : portError(usual);
  const chosen = {};
  const rows = Object.fromEntries(Object.entries(e.folders || {}).map(([k, f]) => [k, folderRow(k, f, chosen, name)]));
  const where = list.length > 1 ? picks(poolOptions(), list[0].name, t('app.data_on')) : null;
  const port = h('input', { value: String(free), inputmode: 'numeric', autocomplete: 'off', 'data-testid': 'app-port' });
  const portField = field({ label: t('app.port'), control: port });
  const memory = select({ options: memorySteps().map((m) => ({ value: m, label: limitWord(m) })), value: 0, testid: 'app-memory' });
  const more = fold(t('cat.otherwise'), where ? h('div.field', h('b.lab', t('app.data_on')), where) : null, h('div.app-pair', portField, field({ label: t('app.memory_max'), control: memory })));
  const err = h('div.alert.bad', { hidden: true, role: 'alert' });
  const door = h('b', doorOf(free));
  port.addEventListener('input', () => { door.textContent = doorOf(port.value.trim() || '…'); portField.setError(''); });
  const made = await dialog({
    title: t('cat.install_q', { name }), testid: 'app-install-dialog',
    body: h('div.stack', h('div.what', picture(e, null), h('div', h('p', words(e.about)), h('p.mut', t('cat.opens_at'), ' ', door, '. ', by ? t('cat.port_moved', { port: usual }) : ''))), Object.values(rows), more, err),
    buttons: [{ label: t('common.cancel') }, {
      label: t('cat.do_install'), kind: 'primary', testid: 'confirm',
      onClick: async () => {
        err.hidden = true;
        const missing = Object.entries(e.folders || {}).find(([k, f]) => !f.optional && !chosen[k]);
        if (missing) { rows[missing[0]].fail(t('app.dir_choose')); return false; }
        const wrong = portError(port.value);
        if (wrong) { more.open = true; portField.setError(wrong); return false; }
        const at = Number(port.value);
        try {
          return await ask(() => post('/api/v1/apps', { catalog: e.id, pool: where?.value() || list[0].name, folders: chosen, ...(at === usual ? {} : { port: at }), ...(Number(memory.value) ? { memory: Number(memory.value) } : {}) }, { label: t('app.task_install', { name }) }));
        } catch (x) {
          const p = x.problems?.find((y) => /\.ports\.|^web/.test(y.where));
          if (p) { more.open = true; portField.setError(x.message); return false; }
          if (x.status === 401) return false;
          err.textContent = x.message || t('cat.failed');
          err.hidden = false;
          return false;
        }
      },
    }],
  });
  if (!made) return;
  toast(t('cat.going', { name }), 'ok');
  if (made.id) location.hash = `#/apps/${enc(made.id)}`;
}

/** "What to install?": a few boxes, the whole catalogue, an own app. */
export async function openInstaller() {
  await store.refresh(['catalog', 'apps'].filter((k) => !store.data(k)));
  let next = null;
  let node;
  const then = (fn) => { next = fn; shut(node); };
  const door = (ic, name, note, hash) => h('li', h('a.act', { href: hash, onclick: (ev) => { ev.preventDefault(); then(() => { location.hash = hash; }); } }, icon(ic), h('span', h('b', name), h('small', note)), icon('chevron-right')));
  node = h('div.stack', few(6, (e) => then(() => install(e))),
    h('ul.doors', door('search', t('cat.all'), t('cat.all_text', { n: entries().length }), '#/catalog'), door('edit', t('app.own'), t('cat.own_text'), '#/build')));
  await dialog({ title: t('cat.what_q'), wide: true, body: node, testid: 'installer', buttons: [{ label: t('common.close') }] });
  next?.();
}

registerCreate(30, (ctx) => (ctx.features.apps && store.get('apps').status !== 'off'
  ? { id: 'container', label: t('cat.create'), long: t('cat.install'), hint: t('cat.create_hint'), sign: 'container', run: openInstaller, testid: 'create-container' } : null));

/* ---- #/catalog ---- */

let category = '';
let search = '';

export function shelf(main, ctx) {
  const body = listPage(main, { ctx, title: t('cat.title'), lead: t('cat.lead'), testid: 'catalog' });
  const chips = h('div.chips', { role: 'group', 'aria-label': t('cat.part') });
  const wall = h('ul.wall6.all');
  const none = h('p.mut', { role: 'status', hidden: true }, t('cat.nothing'));
  const draw = () => {
    const list = entries();
    const names = CATS();
    const have = Object.keys(names).filter((c) => list.some((e) => e.category === c));
    const at = chips.contains(document.activeElement) ? document.activeElement.dataset.id : null;
    chips.replaceChildren(...['', ...have].map((c) => h('button.chip', { type: 'button', 'data-id': c, 'aria-pressed': String(c === category), onclick: () => { category = c; draw(); } }, c ? names[c] : t('app.f_all'), tally(c ? list.filter((e) => e.category === c).length : list.length))));
    if (at !== null) chips.querySelector(`[data-id="${at}"]`)?.focus();
    const q = search.trim().toLowerCase();
    const shown = list.filter((e) => (!category || e.category === category) && (!q || [e.title, words(e.what), words(e.about)].join(' ').toLowerCase().includes(q)));
    const was = wall.contains(document.activeElement) ? document.activeElement.getAttribute('href') : null;
    wall.replaceChildren(...shown.map((e) => h('li', crate(e))), h('li', h('a.crate', { href: '#/build', 'data-testid': 'crate-own' }, art.box(), h('b', t('app.own')), h('small', t('cat.own_short')))));
    if (was) wall.querySelector(`[href="${CSS.escape(was)}"]`)?.focus({ preventScroll: true });
    none.hidden = shown.length > 0;
  };
  const tools = h('div.bar2', chips, seek({ label: t('cat.find'), value: search, onInput: (v) => { search = v; draw(); }, testid: 'catalog-find' }));
  body.append(live(ctx, ['catalog', 'apps'], () => { draw(); return [tools, none, wall]; }, { title: t('cat.unread'), text: t('app.failed_list_text') }));
}

/* ---- #/catalog/<app> ---- */

export async function one(main, ctx) {
  const box = live(ctx, ['catalog', 'apps', 'system'], () => {
    const e = entry(ctx.params.id);
    if (!e) return blank({ level: 1, art: art.box(), title: t('cat.gone'), action: linkButton({ label: t('cat.title'), href: '#/catalog' }) });
    ctx.setTitle(e.title);
    const a = standing(e.id);
    const sys = ctx.store.data('system');
    const free = freePort(e.web.port);
    const dirs = Object.values(e.folders || {});
    return [
      h('section.app-one', h('div.pic', picture(e, a)), h('div.words', h('h1', { tabIndex: -1 }, e.title), h('p.lead', words(e.about)),
        h('div.go', a ? linkButton({ label: t('cat.open_here'), href: `#/apps/${enc(a.id)}`, kind: 'primary' }) : button({ label: t('cat.do_install'), kind: 'primary', onClick: () => install(e), testid: 'app-install' }),
          a ? button({ label: t('cat.one_more'), onClick: () => install(e), testid: 'app-install' }) : null))),
      h('div.cols',
        panel({ title: t('cat.sees') }, points([['check', t('cat.sees_own')], ...(dirs.length ? dirs.map((f) => ['folder', `${words(f.about).replace(/\.$/, '')}${f.optional ? `, ${t('cat.if_you_let')}` : ''}`]) : [['close', t('cat.asks_nothing')]]), ['lock', t('cat.rest_shut')]])),
        panel({ title: t('cat.needs'), cls: 'need' }, kv([
          e.memory ? [t('node.memory'), [t('cat.memory_about', { v: bytes(sizeOf(e.memory)) }), sys ? t('common.free_meta', { v: bytes(sys.memory_available) }) : ''].filter(Boolean).join(', ')] : null,
          [t('app.address'), free === e.web.port ? doorOf(free) : `${doorOf(free)}. ${t('cat.port_moved', { port: e.web.port })}`],
          [t('app.license'), t('cat.license', { v: e.license })],
          [t('app.site'), h('a', { href: e.site, target: '_blank', rel: 'noopener noreferrer' }, e.site.replace(/^https?:\/\//, '').replace(/\/$/, ''), icon('external-link'))],
        ]))),
    ];
  }, { title: t('cat.unread'), text: t('app.failed_list_text') });
  main.append(h('div.body', { 'data-testid': 'catalog-app' }, box));
}
