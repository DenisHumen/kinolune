// SPDX-License-Identifier: MPL-2.0
// The name of the server, its clock and the language it writes letters in (DIST-068).

import { put } from '../api.js';
import { LANGS, currentLang } from '../i18n.js';
import { hostname } from '../objects.js';
import { store } from '../store.js';
import { button, dialog, duration, errText, facts, field, h, linkButton, live, panel, points, say, select, settingRow, t, toast } from '../ui.js';
import { windowForm } from './system-form.js';

const DRIFT = 2 * 60 * 1000;

// --- the clock --------------------------------------------------------------------------------

/** Names of zones that browsers still give by their old name. */
const RENAMED = { 'Europe/Kiev': 'Europe/Kyiv', 'Asia/Calcutta': 'Asia/Kolkata', 'Asia/Saigon': 'Asia/Ho_Chi_Minh', 'Asia/Rangoon': 'Asia/Yangon', 'Asia/Katmandu': 'Asia/Kathmandu', 'America/Godthab': 'America/Nuuk' };
const zone = (id) => RENAMED[id] || id;
const format = (ms, options) => { try { return new Intl.DateTimeFormat(currentLang(), options).format(ms); } catch { return ''; } };
const ownZone = () => zone(Intl.DateTimeFormat().resolvedOptions().timeZone || 'UTC');
/** A new server lives in UTC: during the first steps it takes the zone of this browser (BUG-865), or night comes in the morning. */
export async function takeZone() {
  await store.refresh(['machine']);
  const now = store.data('machine')?.timezone;
  if (!/^(Etc\/)?UTC$/.test(now || '') || /^(Etc\/)?(UTC|GMT)$/.test(ownZone())) return;
  await put('/api/v1/machine', { timezone: ownZone() }, { task: false });
  await store.refresh(['machine']);
}
/** "Europe/Kyiv, GMT+2" */
function zoneName(id) {
  let off = '';
  try { off = new Intl.DateTimeFormat('en', { timeZone: id, timeZoneName: 'shortOffset' }).formatToParts().find((p) => p.type === 'timeZoneName').value; } catch { /* a zone this browser does not know */ }
  return [id.replaceAll('_', ' '), off].filter(Boolean).join(', ');
}
/** How far the clock of the server is from the one of this device, ms; measured when it answered. */
function drift() {
  const s = store.get('machine');
  const now = Date.parse(s.data?.now || '');
  return Number.isFinite(now) && s.at ? now - s.at : 0;
}
/** The time there, now. */
const clock = (m) => format(Date.now() + drift(), { dateStyle: 'medium', timeStyle: 'short', hourCycle: 'h23', timeZone: m.timezone || undefined });

function timeText(m) {
  const d = drift();
  const net = m.network_time === false ? say('warn', t('mach.net_off')) : m.synced ? t('mach.net_on') : say('warn', t('mach.net_waits'));
  return [`${clock(m)}, ${zoneName(m.timezone || 'UTC')}. `, Math.abs(d) > DRIFT ? say('warn', t('mach.drift', { d: duration(Math.abs(d) / 1000) })) : net];
}

async function change(body) {
  await put('/api/v1/machine', body, { label: t('task.k.machine') });
  await store.refresh(['machine', 'system']);
}

async function timeForm(m) {
  const here = ownZone();
  const now = m.timezone || 'UTC';
  const first = [...new Set([now, here])];
  const all = [...new Set([...(Intl.supportedValuesOf?.('timeZone') || []).map(zone), 'UTC'])].filter((z) => !first.includes(z)).sort();
  const option = (z) => h('option', { value: z, selected: z === now }, z === here && z !== now ? t('mach.zone_here', { zone: zoneName(z) }) : zoneName(z));
  const list = h('select', { 'data-testid': 'zone' }, first.map(option), h('optgroup', { label: t('mach.zones') }, all.map(option)));
  const shows = h('p.mut', { role: 'status' });
  const draw = () => { shows.textContent = t('mach.will_show', { time: clock({ timezone: list.value }) }); };
  list.addEventListener('change', draw);
  draw();
  const net = settingRow({ title: t('mach.net'), description: t('mach.net_text'), checked: m.network_time !== false, testid: 'net-time' });
  const ok = await windowForm({
    title: t('mach.time_title'), testid: 'time-form', ok: t('common.save'), body: [field({ label: t('mach.zone'), control: list }), shows, net],
    // No internet, and the clock is off: the right time is at hand.
    also: !m.synced && Math.abs(drift()) > DRIFT ? [{ label: t('mach.take_time'), kind: 'ghost', value: 'take', testid: 'take-time' }] : [],
    onOk: () => change({ timezone: list.value, network_time: net.querySelector('input').checked }),
  });
  if (ok === 'take') {
    try { await change({ timezone: list.value, clock: new Date().toISOString() }); } catch (e) { toast(errText(e), 'bad'); return; }
  }
  if (ok) toast(t('common.saved'), 'ok');
}

// --- the name --------------------------------------------------------------------------------------

const NAME = /^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$/;
const good = (v) => NAME.test(v) && v !== 'localhost';

/** Renames the server; who came by the old name is led to the new one. */
export async function rename() {
  const old = store.data('machine')?.hostname || hostname();
  const name = h('input', { value: old, maxlength: 63, autocomplete: 'off', spellcheck: 'false', autocapitalize: 'none', 'data-testid': 'server-name' });
  const f = field({ label: t('mach.name'), control: name, hint: t('mach.name_hint') });
  const address = h('span');
  const draw = () => { const v = name.value.trim(); address.textContent = t('mach.address', { address: good(v) ? `${v}.local` : '—' }); };
  name.addEventListener('input', draw);
  draw();
  const list = points([['home', address], ['folder', t('mach.shares_blink')], ['link', t('mach.old_links')]]);
  const ok = await windowForm({
    title: t('mach.rename_title'), testid: 'rename-form', ok: t('mach.rename_ok'), body: [f, list],
    onOk: async () => {
      const v = name.value.trim();
      f.setError(good(v) ? '' : t('mach.name_bad'));
      if (!good(v)) return false;
      if (v !== old) await change({ hostname: v });
      return true;
    },
  });
  const now = name.value.trim();
  if (!ok || now === old) return;
  store.touch(['machine']);
  if (!(await moved(now, old))) toast(t('mach.renamed', { name: now }), 'ok');
}

/** The page is still open at a name that is gone: the way to the new one. */
export async function moved(now, old) {
  const at = location.hostname.toLowerCase();
  if (now === old || ![old, `${old}.local`].includes(at)) return false;
  const href = `${location.protocol}//${at.endsWith('.local') ? `${now}.local` : now}${location.port ? `:${location.port}` : ''}/`;
  await dialog({
    title: t('mach.moved'), testid: 'moved', body: h('div.stack', h('p', t('mach.moved_text')), h('p.mono', href)),
    buttons: [{ label: t('common.close'), value: null }, { label: t('mach.go'), kind: 'primary', onClick: () => { location.href = href; return true; } }],
  });
  return true;
}

// --- the language ------------------------------------------------------------------------------------

/** A language by its own name: "Українська". */
function langName(l) {
  if (!l) return '—';
  const w = new Intl.DisplayNames(l, { type: 'language' }).of(l);
  return w[0].toLocaleUpperCase(l) + w.slice(1);
}

async function langForm(m) {
  const list = select({ options: LANGS.map((l) => ({ value: l, label: langName(l) })), value: m.language, testid: 'server-lang' });
  const ok = await windowForm({
    title: t('mach.lang_title'), testid: 'lang-form', ok: t('common.save'), body: [field({ label: t('common.language'), control: list, hint: t('mach.lang_hint') })],
    onOk: () => change({ language: list.value }),
  });
  if (ok) toast(t('common.saved'), 'ok');
}

const edit = (testid, what, onClick) => button({ label: t('act.change'), small: true, testid, ariaLabel: `${t('act.change')}: ${what}`, onClick });

/** The section of the tab Settings. */
export function machinePanel(ctx) {
  const box = live(ctx, 'machine', (m) => facts([
    ['server', t('mach.name'), t('mach.at', { name: m.hostname, address: `${m.hostname}.local` }), edit('name-change', t('mach.name'), rename)],
    ['clock', t('mach.time'), h('span', { 'data-testid': 'server-time' }, timeText(m)), edit('time-change', t('mach.time'), () => timeForm(store.data('machine')))],
    ['globe', t('mach.lang'), t('mach.lang_is', { name: langName(m.language) }), edit('lang-change', t('mach.lang'), () => langForm(store.data('machine')))],
  ]), { title: t('mach.unread') });
  ctx.every(20000, () => store.touch(['machine']));
  return panel({ title: t('mach.title'), testid: 'machine-panel' }, box);
}

/** For the short list on the first tab. */
export const timeRow = () => { const m = store.data('machine'); return m ? ['clock', t('mach.time'), h('span', timeText(m)), linkButton({ label: t('act.open'), href: '#/services/settings', small: true })] : null; };
