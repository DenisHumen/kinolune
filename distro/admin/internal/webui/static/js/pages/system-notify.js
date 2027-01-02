// SPDX-License-Identifier: MPL-2.0
// How notices reach a person (DIST-073): this page, mail, a phone with ntfy; what about; quiet hours.

import { post } from '../api.js';
import { store } from '../store.js';
import { copyButton, field, h, icon, linkButton, live, obj, panel, points, say, select, settingRow, button, t, toast, when } from '../ui.js';
import { saveNotify, windowForm } from './system-form.js';

// --- words ----------------------------------------------------------------------------------

/** Why a letter or a message did not go. */
const why = (code) => ({
  auth: t('out.err.auth'), address: t('out.err.address'), connect: t('out.err.connect'), tls: t('out.err.tls'),
}[code] || t('out.err.failed'));

const hostOf = (url) => { try { return new URL(url).host; } catch { return url; } };

/** What is set up and how it goes: the last one that went, or the trouble since. */
function wayText(name, way) {
  if (!name) return t('out.not_set');
  if (way?.error) return [`${name}. `, say('bad', why(way.error))];
  return way?.last ? t('out.last', { name, when: when(way.last) }) : name;
}

// --- mail -----------------------------------------------------------------------------------

/** Mail services that give a password for one program. Names of services are not translated. */
const SERVICES = [
  { id: 'gmail', name: 'Gmail', host: 'smtp.gmail.com', port: 465, re: /@(gmail|googlemail)\.com$/i },
  { id: 'ukrnet', name: 'Ukr.net', host: 'smtp.ukr.net', port: 465, re: /@ukr\.net$/i },
  { id: 'icloud', name: 'iCloud', host: 'smtp.mail.me.com', port: 587, re: /@(icloud|me|mac)\.com$/i },
];

async function test(by, settings) {
  const r = await post('/api/v1/notify/test', { by, settings }, { label: by === 'mail' ? t('out.task_mail') : t('out.task_phone') });
  return r?.error || '';
}

async function mailForm(settings) {
  const was = settings.mail;
  const known = was ? SERVICES.find((s) => s.host === was.host && s.port === was.port) : SERVICES[0];
  const service = select({ options: [...SERVICES.map((s) => ({ value: s.id, label: s.name })), { value: '', label: t('out.other') }], value: known?.id ?? '', testid: 'mail-service' });
  const input = (props) => h('input', { autocomplete: 'off', spellcheck: 'false', autocapitalize: 'none', ...props });
  const user = input({ type: 'text', inputmode: 'email', value: was?.user || '', 'data-testid': 'mail-user' });
  const pass = input({ type: 'password', autocomplete: 'new-password', 'data-testid': 'mail-password' });
  const to = input({ type: 'email', value: was && was.to !== was.user ? was.to : '', 'data-testid': 'mail-to' });
  const host = input({ value: known ? '' : was?.host || '', placeholder: 'smtp.example.com', 'data-testid': 'mail-host' });
  const port = h('input', { type: 'number', min: 1, max: 65535, value: known ? 465 : was?.port || 465, 'data-testid': 'mail-port' });
  const f = {
    service: field({ label: t('out.service'), control: service }),
    host: field({ label: t('out.host'), control: host }), port: field({ label: t('out.port'), control: port }),
    user: field({ label: t('out.user'), control: user }),
    pass: field({ label: t('out.password'), control: pass, hint: was ? t('out.password_kept') : t('out.password_hint') }),
    to: field({ label: t('out.to'), control: to, hint: t('out.to_hint') }),
  };
  const own = h('div.s-pair', f.host, f.port);
  const sync = () => { own.hidden = Boolean(service.value); };
  service.addEventListener('change', sync);
  // The service is known by the address, until somebody chose it.
  user.addEventListener('change', () => { const s = SERVICES.find((x) => x.re.test(user.value.trim())); if (s && !was) { service.value = s.id; sync(); } });
  sync();

  const wrong = (code) => ({ mail_to: [to.value ? 'to' : 'user', t('out.bad_address')], mail_host: [service.value ? 'service' : 'host', t('out.bad_host')], mail_user: ['user', t('common.required')], mail_password: ['pass', t('out.need_password')] }[code]);
  const r = await windowForm({
    title: t('out.mail_title'), testid: 'mail-form', ok: t('out.send_test'), body: [f.service, own, f.user, f.pass, f.to],
    also: was ? [{ label: t('out.forget'), kind: 'ghost', value: 'forget', testid: 'mail-forget' }] : [],
    onOk: async (tell) => {
      for (const x of Object.values(f)) x.setError('');
      const s = SERVICES.find((x) => x.id === service.value);
      const name = user.value.trim();
      const empty = [['host', !s && !host.value.trim()], ['user', !name], ['pass', !was && !pass.value]].find((x) => x[1]);
      if (empty) { f[empty[0]].setError(t('common.required')); return false; }
      const mail = { to: to.value.trim() || name, host: s ? s.host : host.value.trim(), port: s ? s.port : Number(port.value) || 0, user: name };
      if (pass.value) mail.password = s ? pass.value.replace(/\s/g, '') : pass.value; // these services show it in groups of four
      let code;
      try { code = await test('mail', { ...settings, mail }); } catch (e) {
        const at = wrong(e.message);
        if (!at) throw e;
        f[at[0]].setError(at[1]);
        return false;
      }
      if (code === 'auth') f.pass.setError(why(code)); else if (code === 'address') f.to.setError(why(code)); else if (code) tell(why(code));
      if (code) return false;
      await saveNotify((x) => { x.mail = mail; });
      toast(t('out.mail_sent', { to: mail.to }), 'ok');
      return true;
    },
  });
  if (r === 'forget') {
    await saveNotify((x) => { delete x.mail; });
    toast(t('out.mail_off'), 'ok');
  }
}

// --- a phone with ntfy ------------------------------------------------------------------------

/** Whoever knows the address of a topic reads it, so a new one cannot be guessed. */
function newTopic() {
  const letters = 'abcdefghjkmnpqrstuvwxyz234567892'; // 32: no letters that look alike
  return `https://ntfy.sh/kinolune-${Array.from(crypto.getRandomValues(new Uint8Array(16)), (b) => letters[b % 32]).join('')}`;
}

async function phoneForm(settings) {
  const was = settings.ntfy_url || '';
  const url = h('input', { type: 'text', inputmode: 'url', value: was || newTopic(), autocomplete: 'off', spellcheck: 'false', autocapitalize: 'none', 'data-testid': 'ntfy-url' });
  const f = field({ label: t('out.topic'), control: url, hint: t('out.topic_hint') });
  // The button copies what is in the field now.
  const copy = copyButton('', t('out.topic'), 'ntfy-copy');
  const fresh = () => { const b = copyButton(url.value.trim(), t('out.topic'), 'ntfy-copy'); row.lastChild.replaceWith(b); };
  const row = h('div.y-copy', f, copy);
  url.addEventListener('input', fresh);
  fresh();
  const r = await windowForm({
    title: t('out.phone_title'), testid: 'ntfy-form', ok: t('out.send_test'),
    body: [points([['smartphone', t('out.phone_1')], ['add', t('out.phone_2')]]), row],
    also: was ? [{ label: t('out.forget'), kind: 'ghost', value: 'forget', testid: 'ntfy-forget' }] : [],
    onOk: async (tell) => {
      f.setError('');
      const ntfy_url = url.value.trim();
      if (!ntfy_url) { f.setError(t('common.required')); return false; }
      let code;
      try { code = await test('ntfy', { ...settings, ntfy_url }); } catch (e) {
        if (e.message !== 'ntfy') throw e;
        f.setError(t('out.bad_topic'));
        return false;
      }
      if (code) { tell(why(code)); return false; }
      await saveNotify((x) => { x.ntfy_url = ntfy_url; });
      toast(t('out.phone_sent'), 'ok');
      return true;
    },
  });
  if (r === 'forget') {
    await saveNotify((x) => { delete x.ntfy_url; });
    toast(t('out.phone_off'), 'ok');
  }
}

/** The test message of a way that is set up. */
async function tryOut(by, settings) {
  const code = await test(by, settings);
  if (code) toast(why(code), 'bad');
  else toast(by === 'mail' ? t('out.mail_sent', { to: settings.mail.to }) : t('out.phone_sent'), 'ok');
}

function where(d) {
  const s = d.settings || {};
  const row = (sign, title, text, by, form, on) => h('div.setting', icon(sign), h('div.setting-text', h('div.setting-title', title), h('div.setting-desc', { 'data-testid': by ? `out-${by}-state` : null }, text)),
    by ? h('div.setting-ctl.y-two', on ? button({ label: t('out.test'), small: true, testid: `out-${by}-test`, ariaLabel: `${t('out.test')}: ${title}`, onClick: () => tryOut(by, s) }) : null,
      button({ label: on ? t('act.change') : t('out.set_up'), small: true, testid: `out-${by}`, ariaLabel: `${on ? t('act.change') : t('out.set_up')}: ${title}`, onClick: () => form(s) })) : null);
  return panel({ title: t('out.where'), testid: 'notify-where' }, h('div.s-rows',
    row('globe', t('out.here'), t('out.here_text')),
    row('play', t('out.app'), t('out.app_text')),
    row('doc', t('out.mail'), wayText(s.mail?.to, d.ways?.mail), 'mail', mailForm, Boolean(s.mail)),
    row('smartphone', t('out.phone'), wayText(s.ntfy_url && hostOf(s.ntfy_url), d.ways?.ntfy), 'ntfy', phoneForm, Boolean(s.ntfy_url))));
}

// --- what about, and when not -------------------------------------------------------------------

const ABOUT = [
  ['disks', 'disk', () => [t('out.about.disks'), t('out.about.disks_text')]],
  ['copies', 'backup', () => [t('out.about.copies'), t('out.about.copies_text')]],
  ['space', 'pool', () => [t('out.about.space'), t('out.about.space_text')]],
  ['power', 'system', () => [t('out.about.power'), t('out.about.power_text')]],
];

/** Rows that stay while the answers of the server change: a switch keeps its focus. */
function rules() {
  const inputs = {};
  const rows = ABOUT.map(([id, sign, words]) => {
    const [title, description] = words();
    const row = settingRow({
      title, description, testid: `about-${id}`, checked: id === 'disks', disabled: id === 'disks',
      onChange: (on) => saveNotify((s) => { s.off = (s.off || []).filter((x) => x !== id).concat(on ? [] : [id]); }),
    });
    row.prepend(obj(sign, 'ok', 'x24'));
    inputs[id] = row.querySelector('input');
    return row;
  });
  const from = h('input', { type: 'time', 'data-testid': 'quiet-from' });
  const to = h('input', { type: 'time', 'data-testid': 'quiet-to' });
  const err = h('p.er', { role: 'alert' });
  const times = h('div.s-times', { role: 'group', 'aria-label': t('out.quiet') }, field({ label: t('upd.from'), control: from }), field({ label: t('upd.to'), control: to }));
  const quietRow = settingRow({
    title: t('out.night'), description: t('out.night_text'), testid: 'quiet',
    onChange: async (on) => {
      err.textContent = '';
      if (on) { from.value ||= '23:00'; to.value ||= '08:00'; }
      await saveNotify((s) => { if (on) s.quiet = { from: from.value, to: to.value }; else delete s.quiet; });
    },
  });
  quietRow.prepend(icon('notification'));
  const quiet = quietRow.querySelector('input');
  const timeRow = settingRow({ title: t('out.hours'), description: t('out.hours_text'), control: times });
  timeRow.prepend(icon('clock'));
  let was = '';
  // A time is complete only when the person leaves it, as in the hours of updates.
  const commit = async () => {
    const now = `${from.value}-${to.value}`;
    if (!quiet.checked || now === was) return;
    if (!from.value || !to.value || from.value === to.value) { err.textContent = t('out.hours_bad'); return; }
    err.textContent = '';
    was = now;
    try { await saveNotify((s) => { s.quiet = { from: from.value, to: to.value }; }); toast(t('common.saved'), 'ok'); } catch (e) { was = ''; err.textContent = t('out.hours_lost'); }
  };
  times.addEventListener('focusout', (ev) => { if (!times.contains(ev.relatedTarget)) commit(); });
  times.addEventListener('keydown', (ev) => { if (ev.key === 'Enter') commit(); });
  const nobody = h('p.caption', t('out.nobody'));
  const el = h('div.body', panel({ title: t('out.about'), testid: 'notify-about' }, nobody, h('div.s-rows', rows)),
    panel({ title: t('out.quiet'), testid: 'notify-quiet', cls: 's-flat' }, h('div.s-rows', quietRow, timeRow), err));
  return {
    el,
    sync(s) {
      const set = (i, v) => { if (i.getAttribute('aria-busy') !== 'true') i.checked = v; };
      for (const id of ['copies', 'space', 'power']) set(inputs[id], !(s.off || []).includes(id));
      set(quiet, Boolean(s.quiet));
      nobody.hidden = Boolean(s.mail || s.ntfy_url);
      timeRow.hidden = !s.quiet;
      if (s.quiet && !times.contains(document.activeElement)) { from.value = s.quiet.from; to.value = s.quiet.to; was = `${s.quiet.from}-${s.quiet.to}`; }
    },
  };
}

/** The lower part of the tab Notices: notifySettings(body, ctx). */
export function notifySettings(body, ctx) {
  const r = rules();
  r.el.hidden = true;
  body.append(live(ctx, 'notify', (d) => where(d), { title: t('out.unread'), text: t('out.unread_text') }), r.el);
  ctx.watch(['notify'], (s) => { const d = s.data('notify'); r.el.hidden = !d; if (d) r.sync(d.settings || {}); });
}

/** A short word for the page of the system: who hears of it. */
export function notifyWord() {
  const s = store.data('notify')?.settings;
  const list = [s?.mail ? t('out.mail') : '', s?.ntfy_url ? t('out.phone') : ''].filter(Boolean);
  return list.length ? list.join(', ') : t('out.only_here');
}
export const toNotices = () => linkButton({ label: t('act.open'), href: '#/services/notices', small: true });
