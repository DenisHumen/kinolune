// SPDX-License-Identifier: MPL-2.0
// The server records Twitch broadcasts by itself (SRV-016): its sign-in with a code and the
// channels. A server without Twitch shows nothing.

import * as api from './api.js';
import { t } from './i18n.js';
import { act, el, errorLine, every, field } from './ui.js';

/** The login in `name`, `@name` or a twitch.tv link; null when it cannot be one. */
export function loginOf(text) {
  let s = text.trim();
  const link = /^(?:https?:\/\/)?(?:[a-z]+\.)?twitch\.tv\/([^/?#]+)/i.exec(s);
  if (link) s = link[1];
  s = s.replace(/^@/, '').toLowerCase();
  return /^[a-z0-9_]{1,25}$/.test(s) ? s : null;
}

function channels(error) {
  const list = el('ul', { class: 'list' });
  const none = el('p', { class: 'muted small', hidden: true }, t('twitch.none'));
  const load = async () => {
    // Rules of several profiles for one channel are one row.
    const rules = [...new Map((await api.twitchRules()).map((r) => [r.user_id, r])).values()];
    none.hidden = rules.length > 0;
    list.replaceChildren(...rules.map((r) => {
      const name = r.display_name || r.login || r.user_id;
      const remove = el('button', { type: 'button', class: 'text' }, t('remove'));
      remove.addEventListener('click', () => {
        if (window.confirm(t('twitch.remove', { name }))) act(remove, error, async () => { await api.removeTwitchRule(r.user_id); await load(); });
      });
      return el('li', { class: 'row', 'data-channel': r.login ?? r.user_id }, el('div', { class: 'grow' }, name), remove);
    }));
  };
  const channel = field(t('twitch.channel'), { name: 'channel', autocomplete: 'off', autocapitalize: 'none', spellcheck: 'false', required: true, maxlength: 200 });
  const add = el('button', { type: 'submit' }, t('twitch.add'));
  const form = el('form', { class: 'head', onsubmit: (e) => {
    e.preventDefault();
    const login = loginOf(channel.input.value);
    if (!login) { error.set(t('twitch.badname')); return; }
    act(add, error, async () => {
      await api.setTwitchRule(login);
      form.reset();
      await load();
    }, { 404: t('twitch.notfound', { name: login }), 409: t('twitch.signedout') });
  } }, channel.node, el('p', { class: 'muted small' }, t('twitch.rights')), el('div', { class: 'actions' }, add));
  return { nodes: [none, list, form], load };
}

export function twitchSection() {
  const root = el('div', { class: 'section', hidden: true, 'data-test': 'twitch' });
  const error = errorLine();
  const body = el('div', { class: 'section' });
  let shown = '';

  const signedOut = (state) => {
    const signIn = el('button', { type: 'button', class: 'primary', 'data-test': 'twitch-sign-in' }, t(state.login_error ? 'twitch.again' : 'twitch.signin'));
    signIn.addEventListener('click', () => act(signIn, error, async () => { await api.twitchLogin(); await refresh(); }));
    return [state.login_error ? el('p', {}, t('twitch.failed')) : null, el('div', { class: 'actions' }, signIn)];
  };
  const waiting = ({ user_code: code, verification_uri: uri }) => {
    // Only Twitch's own page is ever linked.
    const safe = /^https:\/\/(www\.)?twitch\.tv\//.test(uri) ? uri : 'https://www.twitch.tv/activate';
    return [
      el('p', {}, t('twitch.code')),
      el('code', { class: 'mono', 'data-test': 'twitch-code' }, code),
      el('div', { class: 'actions' }, el('a', { class: 'btn primary', href: safe, target: '_blank', rel: 'noopener noreferrer' }, t('twitch.open'))),
    ];
  };
  const signedIn = (state) => {
    const out = el('button', { type: 'button', class: 'text', 'data-test': 'twitch-sign-out' }, t('twitch.signout'));
    out.addEventListener('click', () => {
      if (window.confirm(t('twitch.signoutask'))) act(out, error, async () => { await api.twitchSignOut(); await refresh(); });
    });
    const list = channels(error);
    list.load().catch((e) => console.error(e));
    return [
      el('div', { class: `status ${state.recording_allowed ? 'ok' : 'wait'}` }, el('div', {},
        el('span', {}, t('twitch.signedin', { name: state.login ?? '' })),
        state.recording_allowed ? null : el('span', { class: 'small muted' }, t('twitch.blocked')))),
      ...list.nodes,
      el('div', { class: 'actions' }, out),
    ];
  };

  const refresh = async () => {
    let state;
    try {
      state = await api.twitch();
    } catch (e) {
      if (e.status === 404) return;
      throw e;
    }
    root.hidden = state.unavailable_reason === 'not_in_this_build';
    // Drawn again only when something changed: what is being typed stays.
    const key = JSON.stringify([state.available, state.unavailable_reason, state.signed_in, state.login, state.pending_login, state.login_error, state.recording_allowed]);
    if (key === shown) return;
    shown = key;
    const nodes = !state.available ? [el('p', {}, t(state.unavailable_reason === 'disabled' ? 'twitch.disabled' : 'twitch.noid'))]
      : state.signed_in ? signedIn(state)
        : state.pending_login ? waiting(state.pending_login)
          : signedOut(state);
    body.replaceChildren(...nodes.filter(Boolean));
  };
  root.append(el('h2', {}, t('twitch.title')), el('section', { class: 'panel' }, el('p', { class: 'muted small' }, t('twitch.text')), body, error));
  every(3000, root, refresh);
  return root;
}
