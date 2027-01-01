// SPDX-License-Identifier: MPL-2.0
// Shared folders: the list (#/shares) and one of them (#/shares/<name>) with its tabs: overview,
// files, access, versions. Three are always there: Media, Users, TimeMachine; the rest people make.

import { put } from '../api.js';
import { moreButton } from '../actions.js';
import { levelOf } from '../objects.js';
import { poolTitle, store } from '../store.js';
import { alert, art, bar, blank, button, facts, h, linkButton, listPage, live, page, panel, say, spoken, switchEl, t, tabBar, table, toast, when } from '../ui.js';
import { browser, filesHead, needPlaces, newest } from './files.js';
import { createButton, faces, folderState, href, mayList, placeFor, saveFolder, ways, whoOpens } from './folders.js';
import { versionsTab } from './folder-versions.js';

const SMB = 'smb.service';
const shares = () => store.data('sharing')?.shares || [];
/** TimeMachine leaves the list of the server while it is off; it is kept to be turned on again. */
const all = () => [...shares(), ...(store.data('sharing') && !shares().some((s) => s.name === 'TimeMachine') ? [{ name: 'TimeMachine', off: true }] : [])];
const find = (name) => all().find((s) => s.name === name);
const title = (name) => ({ Media: t('share.name.Media'), Users: t('share.name.Users'), TimeMachine: t('share.name.TimeMachine') })[name] || name;
const glyph = (name) => ({ Media: 'movie', Users: 'profile', TimeMachine: 'history' })[name] || '';
const smbFailed = () => (store.data('services')?.services || []).some((u) => u.name === SMB && u.active_state === 'failed');
const smbAlert = () => (smbFailed() ? alert('bad', h('span', t('share.smb_failed')), ' ', h('a', { href: `#/services/${encodeURIComponent(SMB)}`, 'data-testid': 'share-smb-link' }, t('share.smb_open'))) : null);

/** Copies that hold this folder: { text, when } or null; undefined while it is not known. */
function copyOf(s) {
  const data = store.data('backups');
  if (!data) return undefined;
  const src = s.folder ? `${s.folder.pool}/shares` : s.name === 'Users' ? 'users' : s.name === 'Media' ? '/media' : '';
  if (!src) return undefined;
  const list = (data.targets || []).filter((b) => b.enabled && (b.sources || []).some((x) => x === src || (src[0] === '/' && x.endsWith(src))));
  const last = list.map((b) => b.status?.success).filter(Boolean).sort().pop();
  return list.length ? { name: list[0].name, last } : null;
}
const copyWord = (s) => { const c = copyOf(s); return c === undefined ? '—' : c ? (c.last ? t('folder.copied_at', { when: when(c.last) }) : t('folder.copy_soon')) : say('off', t('folder.no_copy')); };

/* ---- the list ---- */

const note = (s) => (s.off ? t('share.off_note') : s.folder ? t('folder.in_pool', { pool: poolTitle(s.folder.pool) }) : ({ Media: t('share.note_media'), Users: t('share.note_users'), TimeMachine: t('share.note_tm') })[s.name] || '');
const nameOfRow = (s) => h('a.nm.fold', { href: href(s.name) }, art.folder([], glyph(s.name)), h('span', h('b', title(s.name)), spoken(levelOf(`share/${s.name}`)), h('small', note(s))));
function accessCell(s) {
  const own = folderState(s);
  return s.off ? say('off', t('share.access.off')) : own ? say(own.level, own.word) : faces(whoOpens(s, store.data('sharing')));
}

export function group(main, ctx) {
  const body = listPage(main, { ctx, title: t('tree.shares'), lead: t('share.lead'), action: createButton(ctx), testid: 'shares' });
  const tbl = table({
    testid: 'shares-table', label: t('tree.shares'), key: (s) => s.name, href: (s) => href(s.name), empty: t('share.none'),
    columns: [
      { key: 'name', label: t('share.folder'), render: nameOfRow },
      { key: 'who', label: t('folder.who_opens'), status: true, render: accessCell },
      store.features.backups ? { key: 'copy', label: t('folder.copy_col'), opt: true, render: copyWord } : null,
    ].filter(Boolean),
    actions: (s) => h('span.pair', placeFor(s) ? linkButton({ label: t('folder.open_files'), href: href(s.name, 'files'), small: true }) : null, s.off ? null : moreButton(`share/${s.name}`)),
  });
  tbl.classList.add('shares');
  body.append(live(ctx, ['sharing', 'services', 'users', 'backups', 'places'], () => {
    tbl.update(all());
    return [smbAlert(), h('div', { 'data-testid': 'shares-panel' }, tbl), panel({ title: t('share.other_device') }, ways(ctx))];
  }, { title: t('share.failed'), text: t('share.failed_text'), cls: 'shares-list', rows: 5 }));
}

/* ---- one of them ---- */

const tabsOf = (s) => {
  const files = placeFor(s);
  return [
    { id: 'overview', label: t('tab.summary') }, files ? { id: 'files', label: t('files.title') } : null,
    s.folder ? { id: 'access', label: t('tab.access') } : null,
    store.features.backups && (s.folder || s.name === 'Media') ? { id: 'versions', label: t('folder.tab_versions') } : null,
  ];
};
async function ready(main, ctx) {
  const need = ['sharing', 'places'].filter((k) => store.get(k).status === 'loading' && (k !== 'places' || store.features.files));
  if (need.length) await ctx.refresh(need);
  if (!ctx.alive()) return null;
  const s = find(ctx.params.name);
  if (s) return s;
  const st = store.get('sharing');
  if (!st.data) main.append(live(ctx, 'sharing', () => { ctx.navigate(location.hash); return null; }, { title: t('share.failed'), text: t('share.failed_text') }));
  else main.append(blank({ art: art.folder([], ''), title: t('share.unknown', { name: ctx.params.name }), action: linkButton({ label: t('share.back'), href: '#/shares' }), level: 1 }));
  return null;
}

export async function share(main, ctx) {
  const first = await ready(main, ctx);
  if (!first) return;
  const { name } = ctx.params;
  const tab = ctx.params.tab || 'overview';
  const tabs = tabsOf(first);
  if (tab === 'files' || !tabs.some((x) => x?.id === tab)) { location.replace(href(name)); return; }
  const now = () => find(name);
  const shape = () => JSON.stringify(now() && [now().off, tabsOf(now()).map((x) => x?.id)]);
  const was = shape();
  const body = page(main, {
    ctx, ref: `share/${name}`, keys: ['sharing', 'services', 'users', 'places', 'storage'], tabs, active: tab, testid: 'share',
    head: () => {
      const s = now();
      if (!s) return { art: art.folder([]), name: title(name), level: 'off', state: t('share.gone'), blind: t('share.gone_text') };
      if (shape() !== was) { setTimeout(() => { if (ctx.alive() && !document.querySelector('dialog[open]')) ctx.navigate(location.hash); }); }
      const own = folderState(s);
      const who = s.off ? null : whoOpens(s, store.data('sharing'));
      return {
        art: art.folder([], glyph(name)), name: title(name), level: smbFailed() ? 'bad' : own?.level || (s.off ? 'off' : undefined),
        state: smbFailed() ? t('share.stopped') : own ? own.word : s.off ? t('share.access.off') : t('folder.opens', { who: who.text }),
        text: { Media: t('share.text_media'), Users: t('share.text_users'), TimeMachine: t('share.text_tm') }[name],
        main: placeFor(s) ? linkButton({ label: t('folder.open_files'), href: href(name, 'files'), kind: 'primary', testid: 'share-files' }) : null,
        tech: s.path ? [t('folder.lies_at'), h('code', s.path)] : null,
      };
    },
  });
  ({ overview, access, versions: (b, c, n) => versionsTab(b, c, n) })[tab](body, ctx, now);
}

const setting = ({ ic, name, text, on, set, testid, label }) => {
  const sw = switchEl({ checked: on, label: name, testid, onChange: async (v) => { await set(v); toast(t('common.saved'), 'ok'); } });
  return [ic, name, text, label ? h('span.go', label, sw) : sw];
};
const setShared = async (key, on, label) => { await put('/api/v1/sharing', { [key]: on }, { label }); await store.refresh(['sharing']); };

function overview(body, ctx, now) {
  const fresh = h('div');
  const s0 = now();
  const care = h('div');
  const notes = h('div.stack');
  body.append(notes, fresh, s0.off ? '' : panel({ title: t('share.other_device'), testid: 'share-info' }, h('div', { 'data-testid': 'share-kv' }, ways(ctx, s0.name, title(s0.name)))), care);
  let drawn = '';
  let newestFor = null;
  ctx.watch(['sharing', 'services', 'backups', 'users', 'places'], () => {
    const s = now();
    if (!s) return;
    const own = folderState(s);
    const sick = smbAlert();
    notes.replaceChildren(...[sick, own?.level === 'busy' ? h('div.stack', h('p', own.text), bar(own.part)) : own ? alert(own.level, own.text) : null].filter(Boolean));
    notes.hidden = !notes.firstChild;
    const p = placeFor(s);
    if (p && newestFor !== p.id) { newestFor = p.id; fresh.replaceChildren(newest(ctx, p, (path) => `${href(s.name, 'files')}${path ? `/${encodeURIComponent(path)}` : ''}`)); }
    const data = store.data('sharing');
    const f = s.folder;
    const copy = copyOf(s);
    const sig = JSON.stringify([f, data.media_guest_read, data.time_machine, copy, whoOpens(s, data).text]);
    if (sig === drawn || care.contains(document.activeElement) && care.querySelector('[aria-busy]')) return;
    drawn = sig;
    const rows = [
      s.name === 'Media' ? setting({ ic: 'unlock', name: t('share.guest'), text: t('share.guest_hint'), on: data.media_guest_read, testid: 'share-guest', set: (v) => setShared('media_guest_read', v, v ? t('share.task.guest_on') : t('share.task.guest_off')) }) : null,
      s.name === 'TimeMachine' ? setting({ ic: 'history', name: t('share.tm'), text: t('share.tm_hint'), on: data.time_machine, testid: 'share-tm', set: (v) => setShared('time_machine', v, v ? t('share.task.tm_on') : t('share.task.tm_off')) }) : null,
      f ? ['profiles', t('folder.who_opens'), whoOpens(s, data).text, linkButton({ label: t('folder.set'), href: href(s.name, 'access'), small: true })] : null,
      copy === undefined ? null : ['cast', t('folder.copy_col'), copy ? (copy.last ? t('folder.copy_to', { name: copy.name, when: when(copy.last) }) : t('folder.copy_soon')) : t('folder.no_copy_text'), linkButton({ label: copy ? t('act.open') : t('folder.set'), href: '#/backups', small: true })],
      f ? setting({ ic: 'history', name: t('folder.versions'), text: t('folder.versions_text'), on: f.versions, testid: 'folder-versions', set: (v) => saveFolder(now().folder, { versions: v }) }) : null,
      f ? setting({ ic: 'delete', name: t('folder.trash'), text: t('folder.trash_text'), on: f.trash, testid: 'folder-trash', set: (v) => saveFolder(now().folder, { trash: v }) }) : null,
    ].filter(Boolean);
    const at = care.contains(document.activeElement) ? document.activeElement.dataset.testid : null;
    care.replaceChildren(rows.length ? panel({ title: f || s.name === 'Users' ? t('folder.care') : t('share.settings'), testid: 'folder-settings' }, facts(rows)) : '');
    if (at) care.querySelector(`[data-testid="${CSS.escape(at)}"]`)?.focus({ preventScroll: true });
  });
}

function access(body, ctx, now) {
  const box = h('div.stack');
  const bar1 = h('div.save-row', { hidden: true });
  body.append(panel({ title: t('folder.who_opens'), testid: 'folder-access' }, h('p.mut', t('folder.access_text')), box, bar1));
  let base = '';
  let want = null;
  const draw = () => {
    const f = now()?.folder;
    if (!f) return;
    base = JSON.stringify([f.everyone, f.people, store.data('users')?.users]);
    want = null;
    bar1.hidden = true;
    box.replaceChildren(f.move_to ? h('p', t('folder.err_moving')) : mayList({ value: f, onChange: (v) => { want = v; bar1.hidden = false; } }));
  };
  bar1.append(h('p.mut', t('folder.change_intro')), h('span.go', button({ label: t('common.cancel'), testid: 'access-cancel', onClick: draw }), button({
    label: t('common.save'), kind: 'primary', testid: 'access-save',
    onClick: async () => { await saveFolder(now().folder, want); toast(t('common.saved'), 'ok'); draw(); box.querySelector('input:checked')?.focus(); },
  })));
  // What the person has changed here and not saved is not drawn over.
  ctx.watch(['sharing', 'users'], () => { const f = now()?.folder; if (f && !want && JSON.stringify([f.everyone, f.people, store.data('users')?.users]) !== base) draw(); });
}

/* ---- its files ---- */

async function filesTab(main, ctx, isBin) {
  const s = await ready(main, ctx);
  if (!s) return;
  const place = placeFor(s);
  if (!place) {
    if (!await needPlaces(main, ctx)) return;
    location.replace(href(s.name));
    return;
  }
  const own = folderState(s);
  const head = filesHead({ picture: art.folder([], glyph(s.name)), title: title(s.name), note: own ? own.word : t('folder.opens', { who: whoOpens(s, store.data('sharing')).text }) });
  const body = h('div.body');
  const base = href(s.name);
  main.append(h('div.page.one', { 'data-testid': 'share' }, h('div.col', head.el, tabBar({ ctx, base, tabs: tabsOf(s), active: 'files', label: title(s.name) }), body)));
  ctx.setTitle(title(s.name));
  const path = ctx.params.path || '';
  if (window.scrollY > head.el.offsetHeight) scrollTo(0, 0);
  browser(body, ctx, { id: place.id, path, bin: isBin, top: title(s.name), go: head.go, href: (p, b) => `${base}/${b ? 'bin' : 'files'}${p ? `/${encodeURIComponent(p)}` : ''}` });
}
export const files = (main, ctx) => filesTab(main, ctx, false);
export const bin = (main, ctx) => filesTab(main, ctx, true);
