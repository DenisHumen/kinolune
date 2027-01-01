// SPDX-License-Identifier: MPL-2.0
// Messages at the bottom of the page.

import { ApiError } from './api.js';
import { afterAnimation, h } from './dom.js';
import { t } from './i18n.js';
import { icon, mark } from './icons.js';
import { errText } from './words.js';

/** Shows an error (it stays until closed); a 401 is left to the shell. */
export function fail(e) {
  if (e instanceof ApiError && (e.status === 401 || e.code === 'aborted')) return;
  toast(errText(e), 'bad');
}

/**
 * toast(text, kind = 'info'|'ok'|'bad', {ms, undo}). One message at a time; it
 * leaves after 6 s, not while pointed at or focused. 'bad' stays until closed
 * and is read out at once. undo: an async function behind "Undo", for what is
 * easy to take back.
 */
export function toast(text, kind = 'info', { ms = 6000, undo } = {}) {
  const box = document.getElementById('toasts');
  if (!box) return null;
  const el = h(`div.toast.glass.${kind}`, kind === 'bad' ? mark('bad') : null, h('span', text));
  const remove = () => {
    clearTimeout(timer);
    if (el.classList.contains('leaving')) return;
    el.classList.add('leaving');
    afterAnimation(el, () => el.remove(), 200);
  };
  if (undo) el.append(h('button', { type: 'button', onclick: () => { remove(); Promise.resolve().then(undo).catch(fail); } }, t('common.undo')));
  if (kind === 'bad') el.append(h('button.ico', { type: 'button', 'aria-label': t('common.close'), onclick: remove }, icon('close')));
  let timer = 0;
  const wait = () => { clearTimeout(timer); if (kind !== 'bad') timer = setTimeout(remove, ms); };
  for (const ev of ['pointerenter', 'focusin']) el.addEventListener(ev, () => clearTimeout(timer));
  for (const ev of ['pointerleave', 'focusout']) el.addEventListener(ev, wait);
  box.replaceChildren(el);
  if (kind === 'bad') {
    const a = document.getElementById('alerts');
    if (a) { a.textContent = ''; setTimeout(() => { a.textContent = text; }, 50); }
  }
  wait();
  return el;
}
