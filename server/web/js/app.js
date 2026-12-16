// SPDX-License-Identifier: MPL-2.0
// Entry: decides which page this visitor needs.

import * as api from './api.js';
import { home, signIn } from './home.js';
import { load, t } from './i18n.js';
import { phonePage } from './link.js';
import { el, errorText, show } from './ui.js';
import { account, devices, folders, unfinished } from './wizard.js';

/** The words of this browser's warning about a home server's certificate. */
function warningSteps() {
  const ua = navigator.userAgent;
  if (/Firefox/.test(ua)) return t('secure.firefox');
  if (/Chrome|Chromium|CriOS|Edg/.test(ua)) return t('secure.chrome');
  return t('secure.safari');
}

/** Plain HTTP from the network: what the browser is about to say, and why. */
function securePage(info) {
  show({ server: info.name, title: t(info.setup_required ? 'secure.title.new' : 'secure.title'), text: t('secure.text') },
    el('section', { class: 'panel' },
      el('ol', { class: 'how' },
        el('li', {}, t('secure.press')),
        el('li', {}, t('secure.warning')),
        el('li', {}, warningSteps())),
      el('p', { class: 'small muted' }, t('secure.why')),
      el('div', { class: 'actions' }, el('a', { class: 'btn primary', href: `https://${location.host}/`, 'data-test': 'secure' }, t('secure.go')))));
}

async function start() {
  const info = await api.info();
  if (location.pathname === '/app') return phonePage(info);
  if (!info.sign_in_here) return securePage(info);
  if (info.setup_required) {
    api.forget();
    return account(info, start);
  }
  if (api.signedIn()) {
    try {
      if (unfinished() === 'folders') return folders(info, start);
      if (unfinished() === 'app') return await devices(info, start);
      return await home(info, start);
    } catch (e) {
      if (e.status !== 401) throw e;
      api.forget();
    }
  }
  return signIn(info, start);
}

async function main() {
  try {
    await load();
    await start();
  } catch (e) {
    console.error(e);
    show({ title: t('error.title') },
      el('section', { class: 'panel' }, el('p', { class: 'error' }, errorText(e)),
        el('button', { type: 'button', class: 'primary', onclick: () => location.reload() }, t('retry'))));
  }
}

main();
