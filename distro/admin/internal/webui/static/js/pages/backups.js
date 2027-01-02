// SPDX-License-Identifier: MPL-2.0
// Copies: what is copied where and what has no copy (#/backups), how to get a file back
// (#/backups/restore) and one copy with its key and its past (#/backups/to/<id>).

import { register, registerCreate } from '../actions.js';
import { del } from '../api.js';
import { levels } from '../health.js';
import { store } from '../store.js';
import {
  art, bar, blank, button, bytes, dateTime, facts, h, kv, linkButton, listPage, live, nameCell, num, obj, page, panel, relTime, say, t, tabBar, table, tn, when, withMark,
} from '../ui.js';
import { sourceWord } from '../words.js';
import { addBackup, changeBackup, connectBackup, renewKey, runNow, stopNow } from './backup-new.js';
import { restoreTab } from './backup-past.js';
import { restoreCopy, restores } from './backup-restore.js';
import { apps, title } from './apps-parts.js';
import { enc, folders, folderWord, hostWord, kindWord, placeWord, reasonWord, secured, sourcesWord, stateOf, targetHref, targets, versionsHref, whenWord } from './backup-words.js';

export { versions } from './backup-past.js';

const posters = { photos: 'photo', media: 'movie', users: 'person' };
const folderArt = (list) => art.folder([], posters[list[0]?.split('/').pop()] || '');
const placeArt = (b) => (b.kind === 's3' ? art.globe() : b.kind === 'sftp' ? art.server() : art.disk({ kind: 'usb' }));
const uncovered = () => { const have = new Set(targets().flatMap((b) => b.sources)); return (store.data('backups')?.sources || []).filter((s) => !have.has(s)); };

async function forget(ctx, b) {
  const done = await secured({
    title: t('bk.delete_q', { name: b.name }), testid: 'backup-forget', ok: t('bk.delete'), danger: true, body: h('p', t('bk.delete_text', { name: b.name })),
    run: (pw) => del(`/api/v1/backups/${enc(b.id)}`, { admin_password: pw }, { label: t('bk.task_delete', { name: b.name }) }),
  });
  if (!done) return;
  await store.refresh(['backups']);
  if (ctx.alive()) ctx.navigate('#/backups');
}

register('backup', (ctx, b) => {
  const busy = b.status.running;
  const wait = busy ? t('bk.wait_end') : '';
  return [[
    busy ? { id: 'stop', label: t('bk.stop'), hint: t('bk.stop_hint'), icon: 'stop', testid: 'backup-stop', run: () => stopNow(b) }
      : { id: 'run', label: t('bk.run'), icon: 'play', testid: 'backup-run', why: b.confirmed ? '' : t('bk.unconfirmed'), run: () => runNow(b) },
    { id: 'change', label: t('bk.settings'), hint: t('bk.settings_hint'), icon: 'settings', testid: 'backup-change', run: () => changeBackup(b) },
    { id: 'renew', label: t('bk.renew'), hint: t('bk.renew_hint'), icon: 'key', testid: 'backup-renew', why: wait, run: () => renewKey(b) },
  ], [{ id: 'delete', label: t('bk.delete'), hint: t('bk.delete_hint'), icon: 'delete', danger: true, testid: 'backup-delete', why: wait, run: () => forget(ctx, b) }]];
});
registerCreate(50, (ctx) => (ctx.features.backups ? { id: 'backup', label: t('create.backup'), long: t('bk.add'), hint: t('create.backup_hint'), sign: 'backup', run: () => addBackup(ctx) } : null));

// --- #/backups -----------------------------------------------------------------------------------

/** One copy: what goes where, its state, and a button. */
function copyRow(b) {
  const st = b.status;
  const note = [st.success ? t('bk.last', { time: relTime(st.success) }) : '', whenWord(b)].filter(Boolean).join('. ');
  return h('li', { 'data-testid': `copy-${b.id}`, 'data-key': b.id },
    h('div.from', folderArt(b.sources), h('span', h('b', sourcesWord(b.sources)), h('small.mut', st.copies[0] ? bytes(st.copies[0].bytes, { zero: true }) : t('bk.no_copies_yet')))),
    h(`i.way${st.running ? '.run' : ''}`, { 'aria-hidden': 'true' }),
    h('a.to1', { href: targetHref(b.id) }, placeArt(b), h('span', h('b', b.name), h('small.mut', kindWord(b)))),
    h('div.st', h('p', say(levels.backup(b), stateOf(b))), st.running ? bar(st.percent || 0) : st.error && !st.check_error ? h('small', reasonWord(st.error)) : null, h('small.mut', note)),
    st.running ? button({ label: t('bk.stop'), small: true, testid: `stop-${b.id}`, ariaLabel: `${t('bk.stop')}: ${b.name}`, onClick: () => stopNow(b) })
      : b.confirmed ? button({ label: t('bk.run'), small: true, testid: `run-${b.id}`, ariaLabel: `${t('bk.run')}: ${b.name}`, onClick: () => runNow(b) })
        : button({ label: t('bk.renew_do'), small: true, testid: `key-${b.id}`, ariaLabel: `${t('bk.renew')}: ${b.name}`, onClick: () => renewKey(b) }));
}

function saves() {
  const good = targets().filter((b) => b.status.success && !b.status.check_error);
  const names = (list) => list.map((b) => t('bk.quoted', { name: b.name })).join(', ');
  const far = good.filter((b) => b.kind === 's3');
  const n = folders().filter((v) => v.policy.enabled).length;
  return facts([
    ['history', t('bk.risk_file'), n ? tn('bk.risk_file_ok', n) : t('bk.risk_none'), n ? linkButton({ label: t('files.bring_back'), href: '#/backups/restore', small: true, testid: 'risk-file' }) : null],
    [obj('pool', 'ok', 'x24'), t('bk.risk_pool'), good.length ? t('bk.risk_copy', { names: names(good) }) : t('bk.risk_pool_no')],
    ['home', t('bk.risk_home'), far.length ? t('bk.risk_copy', { names: names(far) }) : t('bk.risk_home_no')],
  ]);
}

function copiesTab(body, ctx) {
  const past = table({
    testid: 'versions', label: t('bk.versions'), rows: [], key: (v) => `${v.pool}/${v.subvolume}`, obj: (v) => `versions/${v.pool}/${v.subvolume}`, href: versionsHref, empty: t('bk.no_pools'),
    columns: [
      { key: 'name', label: t('bk.folder'), primary: true, render: (v) => nameCell({ name: folderWord(v), sign: 'folder', href: versionsHref(v) }) },
      { key: 'state', label: t('disk.state'), status: true, render: (v) => say(levels.versions(v), v.paused ? t('bk.paused') : v.policy.enabled ? t('bk.versions_on') : t('bk.versions_off')) },
      { key: 'n', label: t('bk.versions_short'), num: true, render: (v) => num(v.snapshots.length), meta: (v) => tn('bk.versions_n', v.snapshots.length) },
      { key: 'last', label: t('bk.newest'), opt: true, render: (v) => (v.snapshots[0] ? when(v.snapshots[0].time) : '—') },
    ],
  });
  body.append(live(ctx, ['backups', 'snapshots'], (d) => {
    const list = d.targets || [];
    const bare = uncovered();
    const back = restores();
    return h('div.body',
      back ? panel({ title: t('bk.restores'), testid: 'restores-panel' }, back) : null,
      list.length ? panel({ title: t('bk.what_copied'), testid: 'backups-panel' }, h('ul.b-copies', list.map(copyRow))) : null,
      bare.length || apps().length ? panel({ title: t('bk.bare'), testid: 'bare-panel' }, h('ul.b-bare', bare.map((s) => h('li', folderArt([s]), h('span', h('b', sourceWord(s)), h('small.mut', s.endsWith('/media') ? t('bk.src_media_hint0') : t('bk.bare_text'))),
        button({ label: t('bk.copy_it'), small: true, testid: `copy-${s.replace('/', '-')}`, ariaLabel: `${t('bk.copy_it')}: ${sourceWord(s)}`, onClick: () => addBackup(ctx, s) }))),
        apps().length ? h('li', { 'data-testid': 'bare-apps' }, art.folder([], ''), h('span', h('b', t('bk.apps', { names: apps().map(title).join(', ') })), h('small.mut', t('bk.apps_text')))) : null)) : null,
      !list.length && !bare.length ? blank({ art: art.folder([], 'copy'), title: t('bk.nothing'), text: t('bk.no_sources'), action: linkButton({ label: t('tree.pools'), href: '#/storage' }) }) : panel({ title: t('bk.saves') }, saves()));
  }, { title: t('bk.load_failed'), text: t('files.safe'), rows: 5 }),
  panel({ title: t('bk.versions'), testid: 'versions-panel' }, h('p.mut', t('bk.versions_text')),
    live(ctx, ['snapshots'], (d) => { past.update(d.subvolumes || []); return past; }, { title: t('folder.past_failed'), text: t('files.safe') })));
}

/** Copies on other disks and in the cloud, and those of a server that is gone. */
function elsewhere(ctx) {
  return panel({ title: t('bk.elsewhere'), testid: 'elsewhere' }, live(ctx, ['backups'], () => facts([
    ...targets().filter((b) => b.status.copies.length).map((b) => [obj({ s3: 'network', sftp: 'server' }[b.kind] || 'disk', 'ok', 'x24'), b.name, `${kindWord(b)}. ${t('bk.last_copy', { time: dateTime(b.status.copies[0].time) })}`,
      linkButton({ label: t('act.open'), href: targetHref(b.id), small: true, testid: `from-${b.id}` })]),
    ['server', t('bk.connect'), t('bk.connect_hint'), button({ label: t('bk.connect_do'), small: true, testid: 'from-connect', onClick: () => connectBackup(ctx) })],
  ]), { title: t('bk.load_failed'), text: t('files.safe') }));
}

/** The line under the title. "A copy" is one that was made, not one that is only set up (BUG-971). */
function leadOf(list, bare) {
  if (!list.length) return t('bk.lead_none');
  const names = (x) => ({ names: x.filter((s) => !s.endsWith('/media')).map(sourceWord).join(', ') });
  if (names(bare).names) return t('bk.lead_bare', names(bare));
  if (list.some((b) => levels.backup(b) === 'bad')) return t('bk.lead_bad');
  const made = new Set(list.filter((b) => b.status.success).flatMap((b) => b.sources));
  const waits = names([...new Set(list.flatMap((b) => b.sources))].filter((s) => !made.has(s)));
  if (waits.names) return t('bk.lead_waits', waits);
  return apps().length ? t('bk.lead_apps') : t('bk.lead_ok');
}

export function group(main, ctx, tab = '') {
  const add = button({ label: t('bk.create'), icon: 'add', kind: tab ? '' : 'primary', testid: 'backup-add', onClick: () => addBackup(ctx) });
  const body = listPage(main, { ctx, title: t('bk.title'), testid: 'backups-page', action: add });
  body.before(tabBar({ ctx, base: '#/backups', label: t('bk.title'), active: tab || 'copies', tabs: [{ id: 'copies', label: t('tree.backups') }, { id: 'restore', label: t('bk.get_back') }] }));
  if (tab) ctx.setTitle(t('bk.get_back'));
  ctx.watch(['backups', 'apps'], () => {
    if (!store.data('backups')) return;
    const none = !targets().length && !store.data('backups').sources?.length;
    add.hidden = none;
    body.setLead(none ? '' : leadOf(targets(), uncovered()));
  });
  if (tab === 'restore') { restoreTab(body, ctx); body.append(elsewhere(ctx)); } else copiesTab(body, ctx);
}

// --- #/backups/to/<id> -----------------------------------------------------------------------------

const warningWord = (w) => ({ http: t('bk.warn_http'), unversioned: t('bk.warn_unversioned'), can_delete_versions: t('bk.warn_can_delete'), can_delete_copies: t('bk.warn_can_delete_copies') }[w] || w);

/** What is wrong and what to do about it. */
function causes(b) {
  const st = b.status;
  const card = (title, text, more, id) => h('section.cause', { 'data-testid': id }, h('h2', title), text ? h('p', text) : null, more ? h('p.mono', more) : null);
  return [
    st.check_error ? card(t('bk.damaged'), t('bk.damaged_text'), st.check_error, 'backup-damaged') : null,
    st.error && !st.check_error && !st.running ? card(st.error === 'canceled' ? t('bk.canceled') : t('bk.why_failed'), [reasonWord(st.error), st.error === 'full' && st.success ? t('notice.backup_failed.text') : ''].filter(Boolean).join(' '), st.details, 'backup-error') : null,
    !b.confirmed ? card(t('bk.unconfirmed'), t('bk.unconfirmed_text'), '', 'backup-key') : b.pending_key ? card(t('bk.new_key_waits'), t('bk.renew_waits'), '', 'backup-key') : null,
    b.confirmed && !b.pending_key && b.retired_keys?.length ? card(t('bk.old_key'), t('bk.old_key_works'), '', 'backup-old-key') : null,
    b.warnings?.length ? card(t('bk.care'), '', '', 'backup-warnings') : null,
  ].filter(Boolean).map((el) => { if (el.dataset.testid === 'backup-warnings') el.append(...b.warnings.map((w) => h('p.mut', warningWord(w)))); return el; });
}

export function target(main, ctx) {
  const ref = `backup/${ctx.params.id}`;
  const now = () => targets().find((b) => b.id === ctx.params.id);
  const body = page(main, {
    ctx, ref, keys: ['backups'], testid: 'backup-page',
    head: () => {
      const b = now();
      if (!b) return null;
      const st = b.status;
      const fix = !b.confirmed || b.pending_key;
      return {
        art: withMark(placeArt(b), levels.backup(b)), name: b.name, level: levels.backup(b), state: stateOf(b),
        text: [t('bk.holds', { what: sourcesWord(b.sources, 3) }), st.success ? t('bk.last', { time: relTime(st.success) }) : ''].filter(Boolean).join('. '),
        main: st.running ? button({ label: t('bk.stop'), testid: 'backup-stop-main', onClick: () => stopNow(b) })
          : st.check_error ? button({ label: t('bk.make_new'), kind: 'primary', testid: 'backup-new-main', onClick: () => addBackup(ctx) })
          : fix ? button({ label: t('bk.renew_do'), kind: 'primary', testid: 'backup-key-main', onClick: () => renewKey(b) })
            : button({ label: t('bk.run'), kind: 'primary', testid: 'backup-run-main', onClick: () => runNow(b) }),
        tech: placeWord(b),
      };
    },
  });
  const copies = table({
    testid: 'copies', label: t('bk.copies'), rows: [], key: (c) => c.id, empty: t('bk.no_copies_yet'),
    columns: [
      { key: 'time', label: t('bk.time'), primary: true, render: (c) => nameCell({ name: dateTime(c.time), note: relTime(c.time) }) },
      { key: 'what', label: t('bk.contents'), opt: true, render: (c) => sourcesWord(c.sources) },
      { key: 'files', label: t('bk.files'), num: true, opt: true, render: (c) => num(c.files) },
      { key: 'bytes', label: t('disk.size'), num: true, render: (c) => bytes(c.bytes, { zero: true }) },
    ],
    actions: (c) => button({ label: t('bk.restore'), small: true, testid: `restore-copy-${c.id.slice(0, 8)}`, ariaLabel: t('bk.restore_of', { time: dateTime(c.time) }), onClick: () => restoreCopy(now(), c) }),
  });
  const list = panel({ title: t('bk.copies'), testid: 'copies-panel' }, copies);
  body.append(live(ctx, ['backups'], () => {
    const b = now();
    if (!b) return blank({ art: art.disk({ s: 'off' }), title: t('bk.not_found'), action: linkButton({ label: t('tree.backups'), href: '#/backups' }) });
    const st = b.status;
    const at = (x) => (x ? dateTime(x) : '—');
    copies.update(st.copies);
    const back = restores();
    return h('div.body', causes(b),
      st.running ? panel({ title: stateOf(b), testid: 'backup-progress' }, st.phase === 'backup' ? bar(st.percent || 0) : null, h('p.mut', t('bk.goes_on'))) : null,
      back ? panel({ title: t('bk.restores'), testid: 'restores-panel' }, back) : null, list,
      panel({ title: t('bk.about'), testid: 'backup-summary' }, kv([
        [t('bk.contents'), b.sources.map(sourceWord).join(', ')], [t('bk.when'), whenWord(b)], [t('bk.last_good'), at(st.success)], [t('bk.checked'), at(st.checked)], [t('bk.trial'), at(st.trial)],
        [t('bk.place'), placeWord(b), { mono: true }], b.kind === 's3' ? [t('bk.s3_endpoint'), b.endpoint, { mono: true }] : b.kind === 'sftp' ? [t('bk.sftp_host'), hostWord(b), { mono: true }] : null,
      ].filter(Boolean), { testid: 'backup-kv' })));
  }, { title: t('bk.load_failed'), text: t('files.safe'), rows: 5 }));
}
