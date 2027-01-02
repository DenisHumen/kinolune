// SPDX-License-Identifier: MPL-2.0
// The settings of the server in a file: save, bring back, begin again; and the file for whoever helps (DIST-068).

import { ApiError, get, post } from '../api.js';
import { hostname } from '../objects.js';
import { store } from '../store.js';
import { button, closeAllDialogs, confirmDialog, copyText, dialog, errText, fold, h, icon, linkButton, mark, num, obj, panel, points, sourceWord, t, tn, toast } from '../ui.js';
import { moved } from './system-machine.js';

const LONG = 10 * 60 * 1000; // a server with many apps and people
const MAX = 1 << 20;

// --- files for the person --------------------------------------------------------------------------

function keep(text, name) {
  const url = URL.createObjectURL(new Blob([text], { type: 'application/json' }));
  h('a', { href: url, download: name }).click();
  setTimeout(() => URL.revokeObjectURL(url), 60000);
}
const fileName = (what) => `${hostname().toLowerCase().replace(/[^a-z0-9-]/g, '') || 'kinolune'}-${what}-${new Date().toISOString().slice(0, 10)}.json`;

export async function saveFile() {
  keep(`${JSON.stringify(await get('/api/v1/settings-file', { timeout: 60000 }), null, 2)}\n`, fileName('settings'));
  toast(t('sfile.saved'), 'ok');
}
export async function supportFile() {
  keep(`${JSON.stringify(await get('/api/v1/support-file', { timeout: 60000 }), null, 2)}\n`, fileName('support'));
  toast(t('sfile.support_saved'), 'ok');
}

// --- what became of it -------------------------------------------------------------------------------

const what = (s) => ({
  server: t('sfile.k.server'), person: t('sfile.k.person', { name: s.name }), sharing: t('sfile.k.sharing'), folder: t('sfile.k.folder', { name: s.name }), versions: t('sfile.k.versions', { name: sourceWord(s.name) }),
  notify: t('sfile.k.notify'), ups: t('sfile.k.ups'), updates: t('sfile.k.updates'), backup: t('sfile.k.backup', { name: s.name }), app: t('sfile.k.app', { name: s.name }), ssh: t('sfile.k.ssh'),
}[s.kind] || s.kind);
/** A kind that failed as a whole has no name of its own. */
const whole = (s) => (s.name || !['person', 'folder', 'versions', 'backup', 'app'].includes(s.kind) ? what(s)
  : { person: t('tree.people'), folder: t('tree.shares'), versions: t('sfile.versions'), backup: t('tree.backups'), app: t('tree.containers') }[s.kind]);
const why = (s) => (s.why === 'not_found' && ['folder', 'versions'].includes(s.kind) ? t('sfile.w.no_pool') : {
  denied: t('sfile.w.denied'), bad_request: t('sfile.w.bad'), not_found: t('sfile.w.gone'), conflict: t('sfile.w.taken'), unavailable: t('sfile.w.away'),
}[s.why] || t('sfile.w.failed'));
/** What is left for a person: [words, where]. */
const byHand = (s) => ({
  password: [t('sfile.h.mail', { to: s.name }), '#/services/notices'], phone: [t('sfile.h.phone'), '#/services/notices'], place: [t('sfile.h.backup', { name: s.name }), '#/backups'], app: [t('sfile.h.app', { name: s.name }), '#/catalog'],
}[s.why] || [whole(s), '']);

const part = (title, body) => h('section.y-part', h('h3', title), body);

/** The result of a long work: what failed, passwords told once, what is left to do, what is done. */
async function report(steps, { done, failed, count }) {
  const of = (state) => steps.filter((s) => s.state === state);
  const [bad, hand, made, same] = [of('failed'), of('hand'), of('done'), of('already')];
  const fresh = made.filter((s) => s.password);
  // A link closes the window, for its page would stand behind it; not while there are passwords in it.
  const way = (href) => { const a = linkButton({ label: t('act.open'), href, small: true, external: fresh.length > 0 }); if (!fresh.length) a.addEventListener('click', closeAllDialogs); return a; };
  const body = h('div.stack.y-report',
    bad.length ? part(t('sfile.not_done'), h('ul.y-steps', { 'data-testid': 'steps-failed' }, bad.map((s) => h('li', mark('bad'), h('span', h('b', whole(s)), h('small', why(s)), s.detail ? fold(t('node.details'), h('code', s.detail)) : null))))) : null,
    fresh.length ? part(t('sfile.passwords'), [h('p.mut', t('sfile.passwords_text')), h('ul.y-steps', { 'data-testid': 'new-passwords' }, fresh.map((s) => h('li', obj('person', 'ok', 'x24'), h('span', h('b', s.name), h('code', s.password))))),
      button({ label: t('sfile.copy_all'), icon: 'copy', small: true, onClick: () => copyText(fresh.map((s) => `${s.name}: ${s.password}`).join('\n')) })]) : null,
    hand.length ? part(t('sfile.by_hand'), h('ul.y-steps', hand.map((s) => { const [text, href] = byHand(s); return h('li', h('span', text), href ? way(href) : null); }))) : null,
    made.length ? fold(tn(count, made.length), h('ul.y-plain', made.map((s) => h('li', whole(s))))) : null,
    same.length ? fold(tn('sfile.same_n', same.length), h('ul.y-plain', same.map((s) => h('li', whole(s))))) : null);
  const closed = dialog({
    title: bad.length ? failed : done, wide: true, testid: 'steps', buttons: [{ label: t('common.ok'), kind: 'primary', value: true, testid: 'confirm' }],
    body,
  });
  if (fresh.length) body.closest('dialog').classList.add('grave'); // a click beside does not take them away
  await closed;
}

/**
 * The question, the work and its result. The window may be closed while the server works: the work goes on,
 * and new passwords are told only once, so the result comes all the same.
 */
async function doAndTell(question, path, body, label, words) {
  let going = null;
  await confirmDialog({
    ...question, password: true,
    run: async (admin_password) => {
      going = post(path, { ...body, admin_password }, { label, timeout: LONG });
      try { await going; } catch (e) {
        going = null;
        if (e instanceof ApiError && ['network', 'timeout'].includes(e.code)) throw new Error(words.cut, { cause: e });
        throw e;
      }
    },
  });
  if (!going) return null;
  const r = await going;
  store.refresh().catch(() => {});
  await report(r?.steps || [], words);
  return r;
}

// --- back from a file ------------------------------------------------------------------------------------

const names = (list, n = 6) => (list.length > n ? t('sfile.names_more', { names: list.slice(0, n).join(', '), n: num(list.length - n) }) : list.join(', '));

/** What a file would change here, in words: [[icon, text], …] for now, and what is left to a person. */
function compare(f) {
  const here = (key, part) => store.data(key)?.[part] || [];
  const m = store.data('machine') || {};
  const users = new Set(here('users', 'users').map((u) => u.name));
  const shares = new Set(here('sharing', 'shares').map((s) => s.name.toLowerCase()));
  const pools = new Set([...here('storage', 'pools'), ...here('storage', 'archives')].map((p) => p.name));
  const people = (f.people || []).map((p) => p.name);
  const folders = f.folders || [];
  const [newPeople, oldPeople] = [people.filter((n) => !users.has(n)), people.filter((n) => users.has(n))];
  const fresh = folders.filter((x) => !shares.has(String(x.name).toLowerCase()));
  const nowhere = fresh.filter((x) => !pools.has(x.pool));
  const ready = fresh.filter((x) => pools.has(x.pool));
  const s = f.server || {};
  const over = [f.notify ? t('sfile.k.notify') : '', f.ups ? t('sfile.k.ups') : '', f.updates ? t('sfile.k.updates') : '', f.sharing ? t('sfile.k.sharing') : '', f.versions?.length ? t('sfile.versions') : ''].filter(Boolean);
  const lower = (w) => w[0].toLocaleLowerCase() + w.slice(1);
  return {
    now: [
      s.hostname && s.hostname !== m.hostname ? ['server', t('sfile.p.name', { old: m.hostname || hostname(), name: s.hostname })] : null,
      newPeople.length ? ['profiles', t('sfile.p.people', { n: num(newPeople.length), names: names(newPeople) })] : null,
      ready.length ? ['folder', t('sfile.p.folders', { n: num(ready.length), names: names(ready.map((x) => x.name)) })] : null,
      s.timezone && s.timezone !== m.timezone || s.language && s.language !== m.language ? ['clock', t('sfile.p.time')] : null,
      over.length ? ['settings', t('sfile.p.over', { what: over.map(lower).join(', ') })] : null,
      oldPeople.length || folders.length > fresh.length ? ['check', t('sfile.p.same', { people: num(oldPeople.length), folders: num(folders.length - fresh.length) })] : null,
    ].filter(Boolean),
    hand: [
      nowhere.length ? ['hard-drive', t('sfile.p.no_pool', { names: names(nowhere.map((x) => x.name)), pool: names([...new Set(nowhere.map((x) => x.pool))]) })] : null,
      f.notify?.mail && !store.data('notify')?.settings?.mail ? ['doc', t('sfile.h.mail', { to: f.notify.mail.to })] : null,
      f.phone && !store.data('notify')?.settings?.ntfy_url ? ['bell', t('sfile.h.phone')] : null,
      f.backups?.length ? ['history', t('sfile.p.backups', { names: names(f.backups.map((b) => b.name)) })] : null,
      f.apps?.length ? ['download', t('sfile.p.apps', { names: names(f.apps.map((a) => a.title)) })] : null,
    ].filter(Boolean),
  };
}

const sorry = (text) => dialog({ title: t('sfile.not_file'), body: h('p', text), buttons: [{ label: t('common.ok'), kind: 'primary', value: true }], testid: 'not-settings' });

async function restore(file) {
  let f = null;
  if (file.size <= MAX) { try { f = JSON.parse(await file.text()); } catch { /* not ours */ } }
  const good = f && typeof f === 'object' && Number.isInteger(f.kinolune_settings) && f.kinolune_settings > 0 && ['people', 'folders', 'backups', 'apps', 'versions'].every((k) => !f[k] || Array.isArray(f[k]));
  if (!good) { await sorry(t('sfile.not_file_text')); return; }
  await store.refresh(['machine', 'users', 'sharing', 'storage', 'notify'].filter((k) => store.get(k).enabled));
  const was = store.data('machine')?.hostname || hostname();
  const p = compare(f);
  const r = await doAndTell({
    title: t('sfile.restore_q'), ok: t('sfile.restore_ok'), testid: 'restore-settings', text: t('sfile.from', { server: f.server?.hostname || '—', date: f.made ? new Intl.DateTimeFormat(document.documentElement.lang || undefined, { dateStyle: 'long' }).format(new Date(f.made)) : '—' }),
    extra: h('div.stack.y-plan', p.now.length ? points(p.now) : null, p.hand.length ? [h('h3', t('sfile.by_hand')), points(p.hand)] : null),
  }, '/api/v1/settings-file/restore', { file: f }, t('task.k.settings_restore'), { done: t('sfile.restored'), failed: t('sfile.restored_part'), count: 'sfile.back_n', cut: t('sfile.cut') });
  const now = f.server?.hostname;
  if (r?.steps?.some((s) => s.kind === 'server' && s.state === 'done') && now) await moved(now, was);
}

/** Asks for a file; the browser opens its own window. */
function choose() {
  const input = h('input', { type: 'file', accept: '.json,application/json', 'data-testid': 'settings-file', onchange: () => { const file = input.files[0]; if (file) restore(file).catch((e) => toast(errText(e), 'bad')); input.remove(); }, oncancel: () => input.remove(), hidden: true });
  document.body.append(input);
  input.click();
}

// --- begin again ---------------------------------------------------------------------------------------------

export async function reset(me) {
  await doAndTell({
    title: t('sreset.q'), ok: t('sreset.ok'), danger: true, testid: 'reset', typeToConfirm: hostname(),
    points: [['remove', t('sreset.goes')], ['settings', t('sreset.usual')], ['check', t('sreset.files')], ['profile', t('sreset.stays', { me, name: hostname() })]],
    extra: h('div.row', button({ label: t('sreset.save_first'), icon: 'download', small: true, testid: 'reset-save', onClick: () => saveFile().catch((e) => toast(errText(e), 'bad')) })),
  }, '/api/v1/reset', { name: hostname() }, t('task.k.reset'), { done: t('sreset.done'), failed: t('sreset.done_part'), count: 'sreset.gone_n', cut: t('sreset.cut') });
}

// --- the rows -----------------------------------------------------------------------------------------------------

const row = (sign, title, text, ctl) => h('div.setting', icon(sign), h('div.setting-text', h('div.setting-title', title), h('div.setting-desc', text)), h('div.setting-ctl', ctl));

/** Three sections of the tab Settings: the file, help, begin again. */
export function filePanels(ctx) {
  return [
    panel({ title: t('sfile.title'), testid: 'file-panel' }, h('div.s-rows',
      row('download', t('sfile.save'), t('sfile.save_text'), button({ label: t('sfile.save_ok'), small: true, testid: 'settings-save', onClick: saveFile })),
      row('upload', t('sfile.back'), t('sfile.back_text'), button({ label: t('sfile.choose'), small: true, testid: 'settings-restore', onClick: choose })))),
    panel({ title: t('sfile.help'), testid: 'support-panel' }, h('div.s-rows',
      row('info', t('sfile.support'), t('sfile.support_text'), button({ label: t('sfile.support_ok'), small: true, testid: 'support-save', onClick: supportFile }))),
    fold(t('sfile.inside'), h('ul.y-plain', [t('sfile.in_1'), t('sfile.in_2'), t('sfile.in_3'), t('sfile.in_4')].map((x) => h('li', x))), h('p', t('sfile.in_not')))),
    // At this computer people work: its server is turned off, not reset (DIST-062).
    ctx.features.desktop ? panel({ title: t('desk.title'), testid: 'desktop-panel' }, h('div.s-rows', row('server', t('desk.off'), t('desk.off_text')))) : panel({ title: t('sreset.title'), testid: 'reset-panel' }, h('div.s-rows',
      row('history', t('sreset.name'), t('sreset.text'), button({ label: t('sreset.ok'), kind: 'danger', small: true, testid: 'reset-open', onClick: () => reset(ctx.session?.user || '') })))),
  ];
}
