// SPDX-License-Identifier: MPL-2.0
// A folder of the server as it was: a day, an hour, its files then. Brings back a file,
// a folder inside it or the whole folder; keeps, makes and deletes versions.

import { ApiError, del, get, post, put } from '../api.js';
import { register } from '../actions.js';
import { store } from '../store.js';
import {
  art, blank, button, bytes, confirmDialog, dateTime, failed, field, ghosts, h, icon, keepFocus, kv, linkButton, live, num, page, panel, percent,
  relTime, say, t, table, time, tn, toast, uid,
} from '../ui.js';
import { enc, folders, folderWord, pick, secured, SLOW, versionsHref } from './backup-words.js';
import { day as dayName, glyphOf, join } from './files-api.js';

const DAYS = 14;
const find = (pool, subvolume) => folders().find((v) => v.pool === pool && v.subvolume === subvolume);
const keyOf = (v) => `${v.pool}/${v.subvolume}`;
const dayOf = (x) => new Date(x.time).toDateString();
const nowWord = (n) => ({ same: t('bk.now_same'), changed: t('bk.now_changed'), missing: t('bk.now_missing') }[n] || n);
const api = (v, rest) => `/api/v1/snapshots/${enc(v.pool)}${v.subvolume ? `/${enc(v.subvolume)}` : ''}/${rest}`;

// --- what can be done --------------------------------------------------------------------------

async function snapshotNow(v) {
  await post('/api/v1/snapshots', { pool: v.pool, subvolume: v.subvolume }, { label: t('bk.task_snapshot') });
  toast(t('bk.snapshot_made'), 'ok');
  await store.refresh(['snapshots']);
}

async function changePolicy(v) {
  const p = v.policy;
  const on = h('input', { type: 'checkbox', checked: p.enabled, 'data-testid': 'policy-enabled' });
  const limits = { hourly: [0, 168], daily: [1, 90], weekly: [0, 104], protect: [1, 30] };
  const number = (name, label, hint) => field({ label, hint, control: h('input', { type: 'number', inputmode: 'numeric', value: p[name], min: limits[name][0], max: limits[name][1], 'data-testid': `policy-${name}` }) });
  const f = {
    hourly: number('hourly', t('bk.policy_hourly'), t('bk.policy_hourly_hint')), daily: number('daily', t('bk.policy_daily')),
    weekly: number('weekly', t('bk.policy_weekly')), protect: number('protect', t('bk.policy_protect'), t('bk.policy_protect_hint')),
  };
  const done = await secured({
    title: t('bk.policy_of', { name: folderWord(v) }), testid: 'policy', wide: true, ok: t('common.save'),
    body: [h('ul.picks', h('li', h('label', on, h('span', h('b', t('bk.policy_on')))))), h('div.s-two', f.hourly, f.daily), h('div.s-two', f.weekly, f.protect), h('p.mut', t('bk.policy_confirm'))],
    check: () => {
      for (const [k, [min, max]] of Object.entries(limits)) {
        const x = f[k].control.value.trim();
        const bad = !(/^\d+$/.test(x) && Number(x) >= min && Number(x) <= max);
        f[k].setError(bad ? t('bk.number_range', { min, max }) : '');
        if (bad) return t('bk.number_bad');
      }
      return '';
    },
    run: (pw) => put(api(v, 'policy'), { enabled: on.checked, ...Object.fromEntries(Object.keys(limits).map((k) => [k, Number(f[k].control.value)])), admin_password: pw }, { label: t('bk.task_policy') }),
  });
  if (!done) return;
  toast(t('common.saved'), 'ok');
  await store.refresh(['snapshots']);
}

async function resume(v) {
  const done = await secured({
    title: t('bk.resume_q'), testid: 'resume-ask', ok: t('bk.resume_do'), body: h('p', t('bk.resume_confirm')),
    run: (pw) => post(`/api/v1/snapshots/${enc(v.pool)}/resume`, { admin_password: pw }, { label: t('bk.task_resume') }),
  });
  if (done) await store.refresh(['snapshots', 'notices']);
}

async function deleteVersion(v, x) {
  const done = await secured({
    title: t('bk.version_delete_q', { time: dateTime(x.time) }), testid: 'version-delete', ok: t('bk.version_delete'), danger: true,
    body: h('p', t('bk.version_delete_text', { time: dateTime(x.time) })),
    run: (pw) => del(api(v, enc(x.id)), { admin_password: pw }, { label: t('bk.task_version_delete') }),
  });
  if (done) await store.refresh(['snapshots', 'storage']);
}

async function rollback(v, x) {
  const at = dateTime(x.time);
  const line = (glyph, text) => h('li', icon(glyph), h('span', text));
  const done = await secured({
    title: t('bk.rollback_q', { name: folderWord(v) }), testid: 'rollback', ok: t('bk.rollback'), danger: true,
    body: [h('p', t('bk.rollback_to', { time: at })), h('ul.points', line('history', t('bk.rollback_kept')), line('clock', t('bk.rollback_stop')))],
    run: (pw) => post('/api/v1/restore/subvolume', { pool: v.pool, subvolume: v.subvolume, snapshot: x.id, admin_password: pw }, { label: t('bk.task_rollback'), timeout: SLOW }),
  });
  if (!done) return;
  toast(t('bk.rolled_back', { time: at }), 'ok');
  await store.refresh(['snapshots', 'storage']);
}

/** One file or a folder inside: beside the present one, or instead of it (with the password). */
async function bringBack(v, x, path, e) {
  const send = async (replace, pw) => {
    const r = await post('/api/v1/restore/file', { pool: v.pool, subvolume: v.subvolume, snapshot: x.id, path, replace, ...(pw ? { admin_password: pw } : {}) }, { label: t('bk.task_file', { name: e.name }), timeout: SLOW });
    toast(t('bk.file_restored', { path: r.path }), 'ok', { ms: 10000 });
    if (r.kept) toast(t('bk.file_kept', { path: r.kept }), 'info', { ms: 20000 });
    return true;
  };
  if (e.now === 'missing') {
    return confirmDialog({ title: t('files.revert_title', { name: e.name }), points: [['folder', t('folder.back_missing')]], ok: t('files.bring_back'), testid: 'restore-file', run: () => send(false) });
  }
  let replace = false;
  const name = uid('how');
  return secured({
    title: t('files.revert_title', { name: e.name }), testid: 'restore-file', wide: true, ok: t('files.bring_back'),
    body: (pw) => {
      pw.hidden = true; // only a replacement asks for it
      const way = (v0) => { replace = v0; pw.hidden = !v0; };
      return h('ul.picks', { role: 'radiogroup', 'aria-label': t('bk.how') },
        pick({ name, value: 'beside', checked: true, title: t('bk.beside'), note: t('bk.beside_hint'), testid: 'restore-beside', onChange: () => way(false) }),
        pick({ name, value: 'replace', checked: false, title: t('bk.replace'), note: t('bk.replace_hint'), testid: 'restore-replace', onChange: () => way(true) }));
    },
    run: (pw) => send(replace, pw),
  });
}

// --- the past of one folder ------------------------------------------------------------------------

/**
 * past({ ctx, source, id, tools }) → a node with .draw(): call it when the versions may have changed.
 * source() → the folder now; id: the version to open first; tools: whole-folder actions under the hours.
 */
export function past({ ctx, source, id = '', tools = false }) {
  let of = '';
  let day = '';
  let path = '';
  let seq = 0;
  const strip = h('div.days', { role: 'group', 'aria-label': t('folder.day'), 'data-testid': 'past-days' });
  const hours = h('div.chips', { role: 'group', 'aria-label': t('folder.hour') });
  const line = h('div.s-past');
  const place = h('div');
  const body = h('div.stack', strip, hours, line, place);
  const box = h('div');
  const version = () => source()?.snapshots.find((x) => x.id === id);

  async function files(quiet = false) {
    const v = source();
    const x = version();
    if (!v || !x) return;
    const mine = ++seq;
    if (!quiet) place.replaceChildren(ghosts(4));
    let r;
    try { r = await get(`${api(v, `${enc(x.id)}/files`)}?path=${enc(path)}`, { timeout: 60000 }); } catch (e) {
      if (mine !== seq || !ctx.alive() || (e instanceof ApiError && e.status === 401)) return;
      place.replaceChildren(failed({ title: t('folder.past_failed'), text: t('files.safe'), error: e, onRetry: () => files() }));
      return;
    }
    if (mine !== seq || !ctx.alive()) return;
    const parts = path.split('/').filter(Boolean);
    const go = (to) => { path = to; files().then(() => (place.querySelector('.path [aria-current]') || place.querySelector('button'))?.focus()); };
    const step = (label, to, last) => h('li', last ? h('span', { 'aria-current': 'true', tabIndex: -1 }, label) : h('button', { type: 'button', onclick: () => go(to) }, label), last ? null : icon('chevron-right'));
    const back = async (e) => { if (await bringBack(v, x, join(path, e.name), e)) await files(true); };
    const list = table({
      testid: 'files', label: t('files.title'), rows: r.entries.filter((e) => !e.name.startsWith('.')), key: (e) => e.name, empty: t('files.nothing'), sort: { key: 'name', dir: 'asc' },
      filters: [{ id: 'all', label: t('folder.all_files') }, { id: 'other', label: t('folder.only_changed'), test: (e) => e.now !== 'same' }],
      columns: [
        { key: 'name', label: t('files.name'), sortable: true, value: (e) => `${e.dir ? 0 : 1}${e.name}`, render: (e) => h(e.dir ? 'button.nm' : 'span.nm', e.dir ? { type: 'button', 'data-testid': `open-${e.name}`, onclick: () => go(join(path, e.name)) } : {}, icon(e.dir ? 'folder' : glyphOf(e), 'o'), h('span', h('b', e.name))) },
        { key: 'now', label: t('folder.now'), status: true, render: (e) => (e.dir && e.now === 'same' ? h('span.s-none', '—') : say(e.now === 'same' ? 'ok' : 'off', nowWord(e.now))) },
        { key: 'time', label: t('bk.changed'), opt: true, render: (e) => dayName(e.time) },
        { key: 'size', label: t('files.size'), num: true, render: (e) => (e.dir ? '—' : bytes(e.size, { zero: true })) },
      ],
      actions: (e) => (e.now === 'same' && !e.dir ? null : button({ label: t('files.bring_back'), small: true, testid: `restore-${e.name}`, ariaLabel: `${t('files.bring_back')}: ${e.name}`, onClick: () => back(e) })),
    });
    place.replaceChildren(h('div.stack',
      parts.length ? h('nav', { 'aria-label': t('files.path'), 'data-testid': 'file-path' }, h('ol.path', step(folderWord(v), '', false), parts.map((p, i) => step(p, parts.slice(0, i + 1).join('/'), i === parts.length - 1)))) : null,
      list, r.truncated ? h('p.mut', t('bk.truncated')) : null));
  }

  function draw() {
    const v = source();
    if (!v) return;
    if (of !== keyOf(v)) { if (of) id = ''; of = keyOf(v); day = ''; path = ''; line.replaceChildren(); }
    const all = v.snapshots;
    if (!all.length) {
      seq++;
      box.replaceChildren(blank({ art: art.folder([], 'history'), title: t('folder.no_past'), text: v.policy.enabled ? t('folder.no_past_text') : t('bk.past_off_text') }));
      return;
    }
    if (box.firstChild !== body) box.replaceChildren(body);
    const days = [...new Set(all.map(dayOf))].slice(0, DAYS);
    const first = all.find((x) => x.id === id);
    if (first && !days.includes(day)) { day = dayOf(first); if (!days.includes(day)) days[DAYS - 1] = day; }
    if (!days.includes(day)) day = days[0];
    const today = all.filter((x) => dayOf(x) === day);
    const was = line.dataset.id;
    if (!today.some((x) => x.id === id)) id = today[0].id;
    const x = version();
    keepFocus(body, () => {
      strip.replaceChildren(...days.map((d, i) => h('button', { type: 'button', 'aria-pressed': String(d === day), 'data-testid': `day-${i}`, onclick: () => { day = d; id = ''; draw(); } },
        h('b', d === new Date().toDateString() ? t('folder.today') : dayName(new Date(d))), h('small', tn('bk.versions_n', all.filter((y) => dayOf(y) === d).length)))));
      hours.replaceChildren(...today.map((y) => h('button.chip', { type: 'button', 'aria-pressed': String(y.id === id), 'data-testid': `hour-${y.id}`, onclick: () => { id = y.id; draw(); } }, time(y.time))));
      if (tools && (was !== id || line.dataset.kept !== String(x.protected))) {
        line.dataset.kept = String(x.protected);
        line.replaceChildren(h('p', h('b', dateTime(x.time)), h('small.mut', x.protected ? t('bk.version_kept', { ago: relTime(x.time) }) : relTime(x.time))),
          h('div.go', button({ label: t('bk.rollback'), small: true, testid: 'version-rollback', onClick: () => rollback(v, version() || x) }),
            button({ label: t('bk.version_delete'), small: true, kind: 'danger', testid: 'version-drop', onClick: () => deleteVersion(v, version() || x) })));
      }
      line.hidden = !tools;
    });
    line.dataset.id = id;
    if (was !== id) files();
  }
  box.draw = draw;
  draw();
  return box;
}

// --- #/backups/versions/<pool>/<subvolume>[/<version>] ------------------------------------------------

register('versions', (ctx, v) => [[
  { id: 'now', label: t('bk.snapshot_now'), hint: t('bk.snapshot_now_hint'), icon: 'add', testid: 'snapshot-now', run: () => snapshotNow(v) },
  { id: 'policy', label: t('bk.kept'), hint: t('bk.policy_hint'), icon: 'settings', testid: 'policy-change', run: () => changePolicy(v) },
]]);

export async function versions(main, ctx) {
  const { pool, subvolume, snapshot = '' } = ctx.params;
  const ref = `versions/${pool}/${subvolume}`;
  const now = () => find(pool, subvolume);
  const body = page(main, {
    ctx, ref, keys: ['snapshots'], testid: 'versions-page',
    head: () => {
      const v = now();
      if (!v) return null;
      const last = v.snapshots[0];
      return {
        art: art.folder([], 'history'), name: folderWord(v), state: v.paused ? t('bk.paused') : v.policy.enabled ? t('bk.versions_on') : t('bk.versions_off'),
        text: last ? `${tn('bk.versions_n', v.snapshots.length)}. ${t('bk.version_last', { time: relTime(last.time) })}` : t('bk.version_none'),
        main: button({ label: t('bk.snapshot_now'), kind: 'primary', testid: 'snapshot-now-main', onClick: () => snapshotNow(v) }),
      };
    },
  });
  let view = null;
  const warn = h('div');
  const kept = h('div');
  body.append(live(ctx, ['snapshots'], () => {
    const v = now();
    if (!v) return blank({ art: art.folder([], 'history'), title: t('bk.no_folder'), action: linkButton({ label: t('tree.backups'), href: '#/backups' }) });
    warn.replaceChildren(...(v.paused ? [h('section.cause', { 'data-testid': 'paused' }, h('h2', t('bk.paused_title', { percent: percent(v.paused.percent / 100) })), h('p', t('bk.paused_why', { files: num(v.paused.files) })),
      h('div.go', button({ label: t('bk.resume'), testid: 'resume', onClick: () => resume(v) })))] : []));
    warn.hidden = !v.paused;
    const p = v.policy;
    const next = kv([
      [t('bk.policy_on'), p.enabled ? t('bk.on') : t('bk.off')], p.hourly ? [t('bk.policy_hourly'), num(p.hourly)] : null, [t('bk.policy_daily'), num(p.daily)], [t('bk.policy_weekly'), num(p.weekly)], [t('bk.policy_protect'), num(p.protect)],
    ].filter(Boolean));
    if (!kept.firstChild?.isEqualNode(next)) kept.replaceChildren(next);
    if (view) { view.draw(); return view.wrap; }
    const box = past({ ctx, source: now, id: snapshot, tools: true });
    view = {
      draw: box.draw,
      wrap: h('div.body', warn, panel({ title: t('folder.past_title'), testid: 'version-list-panel' }, box, subvolume === 'media' ? h('p.mut', t('bk.windows_hint')) : null),
        panel({ title: t('bk.kept'), tools: button({ label: t('net.addr.change_short'), small: true, testid: 'policy-open', onClick: () => changePolicy(now()) }), testid: 'policy-panel' }, kept, h('p.mut', t('bk.kept_text')))),
    };
    return view.wrap;
  }, { title: t('folder.past_failed'), text: t('files.safe'), rows: 5 }));
}

/** The tab "Get a file back": a folder, then its past. */
export function restoreTab(body, ctx) {
  let of = '';
  const list = () => folders().filter((v) => v.snapshots.length);
  const source = () => list().find((v) => keyOf(v) === of) || list()[0];
  const chips = h('div.chips', { role: 'group', 'aria-label': t('bk.folder') });
  let wrap = null;
  let box = null;
  const more = h('p');
  const draw = () => {
    const on = source();
    keepFocus(chips, () => chips.replaceChildren(...list().map((v) => h('button.chip', { type: 'button', 'aria-pressed': String(v === on), 'data-testid': `from-${v.pool}-${v.subvolume}`, onclick: () => { of = keyOf(v); draw(); } }, folderWord(v)))));
    more.replaceChildren(h('a.ln', { href: versionsHref(on) }, t('bk.whole_back')));
    if (box) box.draw(); else box = past({ ctx, source });
  };
  body.append(live(ctx, ['snapshots'], () => {
    if (!list().length) { wrap = null; box = null; return blank({ art: art.folder([], 'history'), title: t('folder.no_past'), text: folders().length ? t('folder.no_past_text') : t('bk.no_pools') }); }
    draw();
    wrap ||= panel({ title: t('folder.past_title'), testid: 'restore-panel' }, h('p.mut', t('bk.past_text')), chips, box, more);
    return wrap;
  }, { title: t('folder.past_failed'), text: t('files.safe'), rows: 5 }));
}
