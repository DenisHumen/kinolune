// SPDX-License-Identifier: MPL-2.0
// Building blocks. Everything from the server becomes a text node, never markup.

import { choose, lang, languages, t } from './i18n.js';

/** An element: `el('p', { class: 'muted', onclick: f }, 'text', child, …)`. */
export function el(tag, props = {}, ...children) {
  const node = document.createElement(tag);
  for (const [k, v] of Object.entries(props)) {
    if (v === undefined || v === null || v === false) continue;
    if (k.startsWith('on')) node.addEventListener(k.slice(2), v);
    else if (k === 'value') node.value = v;
    else node.setAttribute(k, v === true ? '' : v);
  }
  node.append(...children.flat().filter((c) => c !== null && c !== undefined && c !== false));
  return node;
}

export function svg(tag, props, ...children) {
  const node = document.createElementNS('http://www.w3.org/2000/svg', tag);
  for (const [k, v] of Object.entries(props)) node.setAttribute(k, v);
  node.append(...children);
  return node;
}

export const folderIcon = () => svg('svg', { viewBox: '0 0 24 24', 'aria-hidden': 'true' },
  svg('path', { fill: 'currentColor', d: 'M4 5h5.2l2 2H20a1.5 1.5 0 0 1 1.5 1.5v9A1.5 1.5 0 0 1 20 19H4a1.5 1.5 0 0 1-1.5-1.5v-11A1.5 1.5 0 0 1 4 5Z' }));

export const lockIcon = () => svg('svg', { viewBox: '0 0 24 24', 'aria-hidden': 'true', class: 'lock' },
  svg('path', { fill: 'currentColor', 'fill-rule': 'evenodd', d: 'M7 10V7.5a5 5 0 0 1 10 0V10h.5A1.5 1.5 0 0 1 19 11.5v7a1.5 1.5 0 0 1-1.5 1.5h-11A1.5 1.5 0 0 1 5 18.5v-7A1.5 1.5 0 0 1 6.5 10H7Zm2 0h6V7.5a3 3 0 0 0-6 0V10Z' }));

/** Calls `f` now and then every `ms` for as long as `node` is on the page. */
export async function every(ms, node, f) {
  do {
    try { await f(); } catch (e) { console.warn(e); /* the next round tries again */ }
    await new Promise((r) => setTimeout(r, ms));
  } while (node.isConnected);
}

/** Shows a page: brand, optional progress, title, text, content, languages. */
export function show({ server, step, title, text, wide }, ...content) {
  const heading = el('h1', { tabindex: '-1' }, title);
  const app = document.getElementById('app');
  app.classList.toggle('wide', Boolean(wide));
  app.replaceChildren(
    el('div', { class: 'brand' }, el('img', { src: '/web/icon.svg', alt: '' }),
      el('span', {}, 'Kinolune', server ? el('span', { class: 'muted' }, server) : null)),
    step ? el('ol', { class: 'steps', 'aria-label': t('step', { n: step, of: 3 }) },
      [1, 2, 3].map((n) => el('li', { class: n <= step ? 'on' : null }))) : '',
    el('div', { class: 'head' }, heading, text ? el('p', { class: 'muted' }, text) : null),
    ...content.flat().filter(Boolean),
    el('div', { class: 'spacer' }),
    el('footer', {}, Object.entries(languages).map(([code, name]) =>
      el('button', { type: 'button', class: 'text', 'aria-pressed': String(code === lang), onclick: () => choose(code) }, name))),
  );
  document.title = `${title} · Kinolune`;
  window.scrollTo(0, 0);
  const first = app.querySelector('input[autofocus]');
  (first ?? heading).focus();
}

/** A line for an error, empty until `.set(text)`. */
export function errorLine() {
  const node = el('p', { class: 'error', role: 'alert', hidden: true });
  node.set = (text) => { node.textContent = text ?? ''; node.hidden = !text; };
  return node;
}

/** The words for a failed call. */
export function errorText(e, known = {}) {
  if (known[e.status]) return known[e.status];
  if (e.status === 0) return t('error.network');
  if (e.status === 429) return t('error.locked', { n: e.retryAfter || 30 });
  if (e.status === 401) return t('error.session');
  return t('error.other', { message: e.message });
}

/** Runs `f` with `button` disabled; a failure goes to `line`. */
export async function act(button, line, f, known) {
  button.disabled = true;
  line.set(null);
  try {
    await f();
  } catch (e) {
    console.error(e);
    line.set(e.text ?? errorText(e, known));
  } finally {
    button.disabled = false;
  }
}

export function field(label, props) {
  const input = el('input', props);
  return { input, node: el('label', {}, label, input) };
}

/** A password with «show»: typed once, seen when in doubt. */
export function passwordField(label, autocomplete) {
  const input = el('input', { type: 'password', autocomplete, required: true, minlength: autocomplete === 'new-password' ? 8 : null, maxlength: 256, name: 'password' });
  const eye = el('button', { type: 'button', class: 'text', onclick: () => {
    const hidden = input.type === 'password';
    input.type = hidden ? 'text' : 'password';
    eye.textContent = hidden ? t('password.hide') : t('password.show');
  } }, t('password.show'));
  return { input, node: el('label', {}, label, el('span', { class: 'with-button' }, input, eye)) };
}
