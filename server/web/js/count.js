// SPDX-License-Identifier: MPL-2.0
// The anonymous count of installs (SUB-030): what is sent, said before the first mark, and
// the switch. A server that cannot be counted shows nothing.

import * as api from './api.js';
import { t } from './i18n.js';
import { act, el, errorLine } from './ui.js';

/** `{ answered, node, save }` of this server, or null. `save` keeps the choice of the box. */
export async function installCount() {
  let status;
  try {
    status = await api.installCount();
  } catch (e) {
    console.warn(e); // An error here must not stop the setup; nothing is sent without an answer.
    return null;
  }
  if (!status.available) return null;
  const box = el('input', { type: 'checkbox', name: 'install-count', checked: status.on });
  const node = el('section', { class: 'panel', 'data-test': 'install-count' },
    el('h2', {}, t('count.title')),
    el('p', { class: 'small muted' }, t('count.text')),
    el('label', { class: 'check' }, box, t('count.switch')));
  return { answered: status.answered, node, box, save: () => api.setInstallCount(box.checked) };
}

/** The section of the home page: the box is kept at once, or with «Got it» the first time. */
export async function countSection(place) {
  const count = await installCount();
  if (!count) return;
  const error = errorLine();
  if (!count.answered) {
    const ok = el('button', { type: 'button', class: 'primary', 'data-test': 'install-count-ok' }, t('count.ok'));
    const actions = el('div', { class: 'actions' }, ok);
    ok.addEventListener('click', () => act(ok, error, async () => { await count.save(); actions.remove(); }));
    count.node.append(actions);
  }
  count.box.addEventListener('change', () => act(count.box, error, async () => {
    try {
      await count.save();
      count.node.querySelector('.actions')?.remove();
    } catch (e) {
      count.box.checked = !count.box.checked;
      throw e;
    }
  }));
  count.node.append(error);
  place.replaceChildren(count.node);
}
