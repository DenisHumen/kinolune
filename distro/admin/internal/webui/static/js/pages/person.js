// SPDX-License-Identifier: MPL-2.0
// One person (DIST-075): what is open to them, from where they are connected, and the way out everywhere.

import { store } from '../store.js';
import { art, blank, button, facts, failed, h, icon, live, page, panel, relTime, t, table, tn } from '../ui.js';
import { deviceOf } from './access-sessions.js';
import { accessList, folders, mayOf, mayWord, nameOf, setMay } from './people-access.js';
import { computersOf, link, roleWord, setPassword } from './people.js';

/* ---- the page ---- */
export function view(main, ctx) {
  const ref = `person/${ctx.params.name}`;
  const find = () => (store.data('users')?.users || []).find((u) => u.name === ctx.params.name);
  return (find() ? Promise.resolve() : ctx.refresh(['users'])).then(() => {
    if (ctx.alive()) draw(main, ctx, ref, find);
  });
}

function draw(main, ctx, ref, find) {
  if (!find()) {
    const bad = store.get('users').error;
    main.append(bad ? failed({ title: t('people.failed'), error: bad, onRetry: () => ctx.navigate(location.hash) })
      : blank({ level: 1, art: art.person('?'), title: t('people.gone', { name: ctx.params.name }), action: h('a.btn', { href: '#/people' }, h('span', t('tree.people'))) }));
    return;
  }
  const open = ctx.features.sharing;
  const tab = (ctx.params.tab === 'folders' && open) || ctx.params.tab === 'devices' ? ctx.params.tab : 'summary';
  const body = page(main, {
    ctx, ref, keys: ['users'], testid: 'person', active: tab,
    tabs: [{ id: 'summary', label: t('tab.summary') }, open ? { id: 'folders', label: t('people.folders') } : null, { id: 'devices', label: t('people.devices') }],
    head: () => { const u = find(); return u && { art: art.person(nameOf(u)), state: roleWord(u), text: u.name === ctx.session.user ? t('people.you_text') : u.nas ? '' : t('people.no_nas_text') }; },
  });
  if (tab === 'folders') body.append(foldersTab(ctx, find));
  else if (tab === 'devices') body.append(devicesTab(ctx, find));
  else summary(body, ctx, find);
}

const noFolders = () => blank({ art: art.folder([]), title: t('people.none_yet'), text: t('people.none_yet_text'), action: h('a.btn', { href: '#/shares' }, h('span', t('tree.shares'))) });

function foldersTab(ctx, find) {
  return live(ctx, ['sharing', 'users'], () => {
    const u = find();
    if (!u) return null;
    if (!folders().length) return noFolders();
    return [accessList({ name: nameOf(u), closed: !u.nas, links: true, of: (f) => mayOf(f, u), note: (f) => (f.people?.[u.name] ? t('people.may_own') : t('people.may_all')), onChange: (want) => setMay(u, want) }),
      h('p.tech', u.nas ? t('people.may_note') : t('people.no_nas_text'))];
  }, { title: t('people.folders_failed') });
}

/** Computers with a folder open and browsers on this site, the newest first. */
function connected(name) {
  const pcs = (store.data(`computers:${name}`)?.computers || []).map((c, i) => ({ key: `pc-${c.addr}-${i}`, name: c.name || c.addr, note: c.name ? c.addr : '', sign: 'laptop', what: (c.folders || []).join(', ') || t('people.dev_nothing'), since: c.since }));
  const web = (store.data('sessions')?.sessions || []).filter((s) => s.user === name).map((s) => {
    const [device, sign] = deviceOf(s.agent, s.addr);
    return { key: `web-${s.id}`, name: device, note: [s.addr.startsWith('local:') ? '' : s.addr, s.current ? t('people.dev_this') : ''].filter(Boolean).join(', '), sign, what: t('people.dev_site'), since: s.created };
  });
  return [...pcs, ...web].sort((a, b) => ((a.since || '') < (b.since || '') ? 1 : -1));
}

function devicesTab(ctx, find) {
  const name = ctx.params.name;
  const tbl = table({
    testid: 'computers', label: t('people.devices'), key: (x) => x.key, empty: '',
    columns: [
      { key: 'name', label: t('people.dev_name'), primary: true, render: (x) => h('span.nm', icon(x.sign), h('span', h('b', x.name), x.note ? h('small', x.note) : null)) },
      { key: 'what', label: t('people.dev_open'), render: (x) => x.what },
      { key: 'since', label: t('people.dev_since'), status: true, render: (x) => (x.since ? relTime(x.since) : '') },
    ],
  });
  return h('div.stack', live(ctx, [computersOf(name), 'sessions', 'users'], () => {
    const u = find();
    if (!u) return null;
    const list = connected(name);
    tbl.update(list);
    return list.length ? tbl : blank({ art: art.person(nameOf(u)), title: t('people.dev_none'), text: t('people.dev_none_text') });
  }, { title: t('people.dev_failed') }), h('p.tech', t('people.dev_films')));
}

function summary(body, ctx, find) {
  const name = ctx.params.name;
  if (ctx.features.sharing) {
    const change = h('a.btn.small', { href: `#/people/${encodeURIComponent(name)}/folders` }, h('span', t('people.change_access')));
    body.append(panel({ title: t('people.folders'), tools: change }, live(ctx, ['sharing', 'users'], () => {
      const u = find();
      if (!u) return null;
      change.hidden = !u.nas || !folders().length;
      const tile = (title, glyph, v, href, word) => h('li', h(`a${v === 'none' ? '.shut' : ''}`, { href }, art.folder([], glyph, v === 'none' ? 'off' : 'ok'), h('b', title), h('small', word)));
      return h('ul.tiles', u.nas ? tile(t('share.name.Media'), 'movie', 'write', '#/shares/Media', t('people.media_all')) : null, folders().map((f) => tile(f.name, '', mayOf(f, u), `${link(u)}/folders`, mayWord(mayOf(f, u)))));
    }, { title: t('people.folders_failed') })));
  }
  const now = computersOf(name);
  body.append(panel({ title: t('people.sign_in') }, live(ctx, ['users', now, 'sessions'], () => {
    const u = find();
    if (!u) return null;
    const n = connected(name).length;
    const heard = store.get(now).status !== 'loading' || store.data('sessions');
    return facts([
      ['profile', t('users.login'), u.name],
      ['key', t('users.password'), t('people.password_hidden'), button({ label: t('people.password_change'), small: true, ariaLabel: t('node.user_password'), onClick: () => setPassword(u) })],
      ['laptop', t('people.devices'), !heard ? t('common.loading') : n ? tn('people.dev_n', n) : t('people.dev_none'), h('a.btn.small', { href: `${link(u)}/devices`, 'aria-label': t('people.devices') }, h('span', t('people.dev_see')))],
      ['shield', t('node.role'), u.admin ? t('people.role_admin') : t('people.role_user')],
      ['folder', t('users.samba'), u.samba ? t('people.samba_on_text') : t('people.samba_off_text')],
    ]);
  })));
}
