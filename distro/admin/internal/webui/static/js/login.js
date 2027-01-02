// SPDX-License-Identifier: MPL-2.0
// The sign-in page (mock-up: screens/login.js). What the API cannot do yet (a second step,
// a spare code) is not here; a forgotten password is reset by the owner or at the console.

import { ApiError, login } from './api.js';
import { art } from './art.js';
import { button, field } from './controls.js';
import { dialog, points } from './dialog.js';
import { h } from './dom.js';
import { t } from './i18n.js';
import { icon } from './icons.js';
import { langSelect } from './shell.js';
import { errText } from './words.js';

const wordsFor = (e) => {
  if (!(e instanceof ApiError)) return errText(e);
  if (e.status === 401) return t('err.invalid_credentials');
  if (e.status === 403 || e.code === 'not_admin') return t('err.not_admin');
  return e.code === 'network' || e.code === 'timeout' ? t('err.network') : errText(e);
};

const forgot = () => dialog({
  title: t('login.forgot'), buttons: [{ label: t('common.ok'), kind: 'primary' }],
  body: [h('p', t('login.forgot_text')), points([[icon('profiles'), t('login.forgot_ask')], [icon('television'), t('login.forgot_console')]])],
});

/** loginPage(app, { host, expired, onLang(l), onLogin(session) }) draws the page into app. */
export function loginPage(app, { host, expired, onLang, onLogin }) {
  const user = h('input', { id: 'login-user', name: 'username', autocomplete: 'username', autocapitalize: 'none', spellcheck: 'false', required: true, 'data-testid': 'login-user' });
  const pass = h('input', { id: 'login-pass', name: 'password', type: 'password', autocomplete: 'current-password', required: true, 'data-testid': 'login-password' });
  const err = h('p.er', { id: 'login-err', role: 'alert', hidden: true, 'data-testid': 'login-error' });
  const ok = button({ label: t('login.submit'), kind: 'primary', type: 'submit', testid: 'login-submit' });
  const eye = button({ label: t('login.show'), icon: 'visible', iconOnly: true, onClick: () => { const on = pass.type === 'password'; pass.type = on ? 'text' : 'password'; eye.setAttribute('aria-pressed', String(on)); } });
  eye.setAttribute('aria-pressed', 'false');
  eye.classList.add('eye');
  let clock = 0;
  const say = (text, at) => {
    clearInterval(clock);
    ok.disabled = false;
    err.textContent = text;
    err.hidden = !text;
    for (const el of [user, pass]) { el.removeAttribute('aria-invalid'); el.removeAttribute('aria-describedby'); }
    if (text && at) { at.setAttribute('aria-invalid', 'true'); at.setAttribute('aria-describedby', err.id); at.focus(); }
  };
  /** Too many wrong passwords: the seconds run here, a screen reader hears the sentence once. */
  const wait = (sec) => {
    const until = Date.now() + sec * 1000;
    const left = h('b', { 'aria-hidden': 'true' });
    const tick = () => {
      const s = Math.ceil((until - Date.now()) / 1000);
      if (s <= 0 || !err.isConnected) { say(''); return; }
      left.textContent = `${Math.floor(s / 60)}:${String(s % 60).padStart(2, '0')}`;
    };
    say(t('login.locked'), null);
    err.append(' ', left);
    ok.disabled = true;
    clock = setInterval(tick, 500);
    tick();
  };
  const passField = field({ label: t('login.password'), control: pass });
  const both = h('span.withbtn');
  pass.replaceWith(both);
  both.append(pass, eye);
  const form = h('form.in', { novalidate: true, 'aria-labelledby': 'login-title' },
    expired ? h('p.note', { role: 'status' }, icon('lock'), t('login.expired')) : null,
    field({ label: t('login.username'), control: user }), passField, err, ok,
    button({ label: t('login.forgot'), onClick: forgot, kind: 'quiet' }));
  form.addEventListener('submit', async (ev) => {
    ev.preventDefault();
    if (ok.getAttribute('aria-busy') === 'true') return;
    if (!user.value.trim()) { say(t('login.need_name'), user); return; }
    if (!pass.value) { say(t('login.need_password'), pass); return; }
    say('');
    ok.setAttribute('aria-busy', 'true');
    try { await onLogin(await login(user.value.trim(), pass.value)); } catch (e) {
      if (e.code === 'locked' && e.retryAfter) wait(e.retryAfter); else { say(wordsFor(e), pass); pass.select(); }
    } finally { ok.removeAttribute('aria-busy'); }
  });
  app.className = 'app bare';
  app.replaceChildren(h('main.gate#main', h('div.srv', art.server('ok'), h('h1#login-title', host || 'Kinolune OS'), host ? h('p', 'Kinolune OS') : null), form,
    h('div.lang', langSelect(onLang))));
  user.focus();
}
