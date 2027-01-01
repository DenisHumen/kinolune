// SPDX-License-Identifier: MPL-2.0
// The nightly update of the server itself (SRV-035): what the last night brought, and the switch.
// Without the timer (install-server.sh --nightly on) there is nothing here.

import * as api from './api.js';
import { lang, t } from './i18n.js';
import { act, el, errorLine } from './ui.js';

const WORDS = {
  on: 'night.on', current: 'night.current', updated: 'night.updated', failed: 'night.failed',
  busy: 'night.busy', unverified: 'night.unverified', unreachable: 'night.unreachable',
};

function words(night) {
  if (!night.enabled) return t('night.off');
  const date = new Intl.DateTimeFormat(lang, { day: 'numeric', month: 'long' }).format(new Date(night.at_ms));
  return t(WORDS[night.result] ?? 'night.on', { version: night.to, date });
}

/** The section of the home page; the switch is kept at once. */
export async function nightSection(place) {
  let night;
  try {
    night = await api.nightUpdate();
  } catch (e) {
    console.warn(e); // The page works without it.
    return;
  }
  if (!night.installed) return;
  const error = errorLine();
  const box = el('input', { type: 'checkbox', name: 'night-update', checked: night.enabled });
  const said = el('p', { class: 'small muted', 'data-test': 'night-said' }, words(night));
  box.addEventListener('change', () => act(box, error, async () => {
    try {
      night = await api.setNightUpdate(box.checked);
      said.textContent = words(night);
    } catch (e) {
      box.checked = !box.checked;
      throw e;
    }
  }));
  place.replaceChildren(el('section', { class: 'panel', 'data-test': 'night-update' },
    el('h2', {}, t('night.title')), said,
    el('label', { class: 'check' }, box, t('night.switch')), error));
}
