// SPDX-License-Identifier: MPL-2.0
// SSH keys of the administrators (DIST-067): who may enter the command line, adding and removing.
// A private key pasted by mistake is refused here and never leaves the browser.

import { ApiError, del, post } from '../api.js';
import { nameOf } from '../objects.js';
import { store } from '../store.js';
import { button, confirmDialog, copyButton, dialog, errText, field, h, icon, live, num, panel, select, t, tn } from '../ui.js';

const PATH = '/api/v1/ssh/keys';
const LARGE = 16 * 1024; // a public key is a line, even RSA 16384 is smaller

/** The reasons of the helper come in the message of bad_request and conflict. */
const REASON = {
  private_key: () => t('key.e_private'), one_key: () => t('key.e_one'), not_a_key: () => t('key.e_not'), weak_key: () => t('key.e_weak'), key_there: () => t('key.e_there'),
  not_admin: () => t('key.e_admin'), no_home: () => t('key.e_home'), too_many_keys: () => t('key.e_many'), strange_file: () => t('key.e_file'),
};
const ABOUT_KEY = ['private_key', 'one_key', 'not_a_key', 'weak_key', 'key_there'];
const reason = (e) => REASON[e.message]?.() || errText(e);

const typeWord = (k) => {
  const word = { 'ssh-ed25519': 'Ed25519', 'ssh-rsa': 'RSA', 'ssh-dss': 'DSA', 'sk-ssh-ed25519@openssh.com': t('key.hardware'), 'sk-ecdsa-sha2-nistp256@openssh.com': t('key.hardware') }[k.type] || (k.type.startsWith('ecdsa-') ? 'ECDSA' : k.type);
  return k.bits ? `${word} ${k.bits}` : word;
};
const short = (id) => (id.length > 26 ? `${id.slice(0, 15)}…${id.slice(-6)}` : id);
const person = (name) => nameOf(`person/${name}`);
export const keys = () => store.data('ssh')?.keys || [];

/** What is pasted: { private } | { error } | { type, comment } | null for nothing yet. */
function look(text) {
  const s = text.trim();
  if (!s) return null;
  if (/PRIVATE KEY/.test(s)) return { private: true };
  if (/[\r\n]/.test(s)) return { error: 'one_key' };
  const m = /^((?:sk-)?(?:ssh|ecdsa)-[\w@.-]+)\s+([A-Za-z0-9+/]+={0,2})(?:\s+(.*))?$/.exec(s);
  return m ? { type: m[1], comment: m[3] || '' } : { error: 'not_a_key' };
}

/** The window of a new key. */
export async function addKey(ctx) {
  const me = ctx.session?.user;
  if (ctx.features.users && !store.data('users')) await ctx.refresh(['users']);
  const admins = (store.data('users')?.users || []).filter((u) => u.admin).map((u) => u.name);
  const whose = admins.length > 1 ? select({ options: admins.map((u) => ({ value: u, label: person(u) })), value: admins.includes(me) ? me : admins[0], testid: 'key-user' }) : null;
  const area = h('textarea', { rows: 4, spellcheck: 'false', autocapitalize: 'none', autocomplete: 'off', 'data-testid': 'key-text', class: 'mono' });
  const text = field({ label: t('key.field'), control: area, hint: t('key.field_hint') });
  const file = h('input', { type: 'file', accept: '.pub,text/plain', hidden: true, 'data-testid': 'key-file' });
  const seen = h('p.caption', { role: 'status', 'data-testid': 'key-seen' });
  const pw = h('input', { type: 'password', autocomplete: 'current-password', 'data-testid': 'admin-password' });
  const pass = field({ label: t('users.your_password'), control: pw });
  const err = h('p.er', { role: 'alert' });
  const check = () => {
    const k = look(area.value);
    seen.textContent = k?.type ? t('key.seen', { type: typeWord(k), name: k.comment || t('key.no_name') }) : '';
    if (k?.private) { area.value = ''; text.setError(t('key.e_private')); return null; }
    text.setError('');
    return k;
  };
  area.addEventListener('input', check);
  file.addEventListener('change', async () => {
    const f = file.files[0];
    file.value = '';
    if (!f) return;
    if (f.size > LARGE) { text.setError(t('key.e_not')); return; }
    area.value = (await f.text()).trim();
    if (check()) pw.focus();
  });
  await dialog({
    title: t('key.add'), testid: 'key-form',
    body: h('div.stack.st-win', h('p', t('key.intro')), text, h('div.row', button({ label: t('key.from_file'), icon: 'upload', small: true, testid: 'key-pick', onClick: () => file.click() }), file), seen,
      whose ? field({ label: t('key.whose'), control: whose }) : null, pass, err),
    buttons: [{ label: t('common.cancel'), value: null }, {
      label: t('key.add_ok'), kind: 'primary', testid: 'confirm',
      onClick: async () => {
        err.textContent = '';
        pass.setError('');
        const k = check();
        if (!k) { if (!text.control.hasAttribute('aria-invalid')) text.setError(t('common.required')); return false; }
        if (k.error) { text.setError(REASON[k.error]()); return false; }
        if (!pw.value) { pass.setError(t('common.required')); return false; }
        try {
          await post(PATH, { user: whose ? whose.value : me, key: area.value.trim(), admin_password: pw.value }, { label: t('key.add') });
        } catch (e) {
          if (e instanceof ApiError && e.status === 401) return true;
          if (e.code === 'wrong_admin_password') pass.setError(errText(e)); else if (ABOUT_KEY.includes(e.message)) text.setError(reason(e)); else err.textContent = reason(e);
          return false;
        }
        await ctx.refresh(['ssh']);
        return true;
      },
    }],
  });
}

async function removeKey(ctx, k) {
  const last = keys().length === 1 && store.data('ssh')?.enabled;
  await confirmDialog({
    title: t('key.remove_q', { name: k.comment || t('key.no_name') }), ok: t('key.remove'), danger: true, password: true, testid: 'confirm-key',
    points: [['key', t('key.remove_enter', { name: person(k.user) })], ['clock', t('key.remove_now')], last ? ['lock', t('key.remove_last')] : null],
    run: async (password) => {
      try { await del(PATH, { user: k.user, id: k.id, admin_password: password }, { label: t('key.remove_task', { name: k.comment || short(k.id) }) }); } catch (e) {
        if (e.status === 404) return; // somebody removed it meanwhile
        if (REASON[e.message]) throw new Error(reason(e));
        throw e;
      }
    },
  });
  if (ctx.alive()) await ctx.refresh(['ssh']);
}

export function keysPanel(ctx) {
  return panel({
    title: t('key.title'), testid: 'ssh-keys', anchor: 'ssh-keys',
    tools: button({ label: t('key.add'), icon: 'add', small: true, testid: 'key-add', onClick: () => addKey(ctx) }),
  }, live(ctx, ['ssh', 'users'], (d) => {
    const list = d.keys || [];
    if (!list.length) return h('p.mut', { 'data-testid': 'keys-none' }, t('key.none'));
    return h('ul.facts', list.map((k) => {
      const name = k.comment || t('key.no_name');
      return h('li', { 'data-key': `${k.user} ${k.id}`, 'data-testid': 'ssh-key' }, icon('key'),
        h('span', h('b', name), h('small', `${person(k.user)}, ${typeWord(k)}, `, h('code', { title: k.id }, short(k.id))), k.limited ? h('small', t('key.limited')) : null),
        h('span.w-do', copyButton(k.id, t('key.print'), 'key-copy'), button({ label: t('key.remove_named', { name }), icon: 'delete', iconOnly: true, testid: 'key-remove', onClick: () => removeKey(ctx, k) })));
    }));
  }, { title: t('key.unread'), rows: 2 }), h('p.caption', t('key.about')));
}
export const keysWord = (d) => { const n = d.keys?.length ?? d.authorized_keys ?? 0; return n ? tn('key.count', n, { n: num(n) }) : t('key.count_none'); };
