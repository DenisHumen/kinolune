// SPDX-License-Identifier: MPL-2.0
// New devices of the same person ask to join (SUB-044): a question with the four pictures the
// new device shows, too. Nothing on the page while nobody asks.

import * as api from './api.js';
import { t } from './i18n.js';
import { pictures } from './pictures.js';
import { act, el, errorLine, every, svg } from './ui.js';

const kinds = ['phone', 'tablet', 'tv', 'desktop', 'server'];

function picture(id) {
  const [name, d] = pictures[id % pictures.length];
  return el('li', { 'data-picture': name },
    svg('svg', { viewBox: '0 0 24 24', role: 'img', 'aria-label': t(`picture.${name}`) }, svg('path', { fill: 'currentColor', d })));
}

function question(r, twins) {
  const error = errorLine();
  const yes = el('button', { type: 'button', class: 'primary', 'data-test': 'join-yes' }, t('join.yes'));
  const no = el('button', { type: 'button', 'data-test': 'join-no' }, t('join.no'));
  const actions = el('div', { class: 'actions' }, yes, no);
  const answer = (button, call, after) => button.addEventListener('click', () => act(button, error, async () => {
    await call(r.id);
    actions.replaceChildren(...after());
  }, { 404: t('join.gone') }));
  answer(yes, api.allowPairing, () => [el('p', { class: 'muted', role: 'status' }, t('join.allowed', { name: r.name }))]);
  answer(no, api.declinePairing, () => []);
  const kind = t(`join.kind.${kinds.includes(r.kind) ? r.kind : 'other'}`);
  return el('section', { class: 'panel', 'data-test': 'join', 'data-device': r.name },
    el('h2', {}, t('join.title', { name: r.name, kind })),
    el('p', { class: 'muted small' }, t('join.how')),
    el('p', {}, t(r.pictures ? 'join.compare' : 'join.code')),
    r.pictures ? el('ol', { class: 'pictures' }, r.pictures.map(picture)) : el('code', { class: 'mono' }, r.code),
    twins ? el('p', { class: 'small error' }, t('join.same')) : null,
    error, actions);
}

/** The open questions, asked for every two seconds. */
export function joinSection() {
  const node = el('div', { class: 'joins', role: 'region', 'aria-live': 'polite', hidden: true });
  const shown = new Map();
  every(2000, node, async () => {
    const { requests } = await api.pairRequests();
    const names = requests.map((r) => r.name);
    for (const [id, question] of shown) {
      if (!requests.some((r) => r.id === id)) { question.remove(); shown.delete(id); }
    }
    for (const r of requests) {
      if (shown.has(r.id)) continue;
      const card = question(r, names.filter((n) => n === r.name).length > 1);
      shown.set(r.id, card);
      node.append(card);
    }
    node.hidden = !shown.size;
  });
  return node;
}
