// SPDX-License-Identifier: MPL-2.0
// The uninterruptible power supply (DIST-076): what is connected, how long it lasts, when the server turns itself off.

import { put } from '../api.js';
import { store } from '../store.js';
import { bar, duration, facts, h, icon, keepFocus, live, num, panel, percent, relTime, say, select, settingRow, t, toast } from '../ui.js';

const has = (v) => v !== undefined && v !== null;
const stateOf = (u) => ({
  online: ['ok', t('ups.online')], battery: ['warn', t('ups.battery')], low: ['bad', t('ups.low')], lost: ['warn', t('ups.lost')],
}[u.state] || ['unknown', t('level.unknown')]);

/** One line: "Power is on, 100%, lasts 41 min". */
export function upsWord(u) {
  const [level, word] = stateOf(u);
  return say(level, [word, has(u.charge) && u.state !== 'lost' ? percent(u.charge / 100) : ''].filter(Boolean).join(', '));
}

function rows(u) {
  const [level, word] = stateOf(u);
  const known = u.state !== 'lost'; // what it said before it went silent is no longer true
  const lasts = known && has(u.runtime) ? t('ups.lasts', { d: duration(u.runtime) }) : '';
  const since = { battery: t('ups.since', { when: relTime(u.since) }), low: t('ups.since', { when: relTime(u.since) }) }[u.state];
  return facts([
    ['power', u.model || t('ups.name'), [say(level, word), since ? ` ${since}` : null, u.state === 'lost' ? ` ${t('ups.lost_text')}` : null]],
    known && has(u.charge) ? ['pulse', t('ups.charge'), [percent(u.charge / 100), lasts].filter(Boolean).join(', '), h('span.y-bar', bar(u.charge / 100))] : lasts ? ['pulse', t('ups.charge'), lasts] : null,
    known && has(u.load) ? ['cpu', t('ups.load'), t('ups.load_text', { v: percent(u.load / 100) })] : null,
    u.battery_old ? ['info', t('ups.old'), t('ups.old_text')] : null,
  ]);
}

const STEPS = [10, 20, 30, 40, 50, 60, 70, 80, 90];
/** When to turn off: a row that stays while the charge changes around it. */
function threshold() {
  let was = 0;
  const el = select({
    options: STEPS, value: 30, testid: 'ups-charge', label: t('ups.when'),
    onChange: async (v) => {
      el.setAttribute('aria-busy', 'true');
      try {
        await put('/api/v1/ups', { shutdown_charge: Number(v) }, { label: t('task.k.ups') });
        was = Number(v);
        toast(t('common.saved'), 'ok');
      } catch (e) { el.value = String(was); err.textContent = t('ups.not_saved'); return; } finally { el.removeAttribute('aria-busy'); }
      err.textContent = '';
      await store.refresh(['ups']);
    },
  });
  const err = h('p.er', { role: 'alert' });
  const row = settingRow({ title: t('ups.when'), description: t('ups.when_text'), control: el });
  row.prepend(icon('stop'));
  return {
    el: h('div.s-rows.s-flat', row, err),
    sync(v) {
      if (el.getAttribute('aria-busy') === 'true' || document.activeElement === el && was === v) return;
      was = v;
      const list = [...new Set([...STEPS, v])].sort((a, b) => a - b);
      el.replaceChildren(...list.map((x) => h('option', { value: x, selected: x === v }, t('ups.at', { n: num(x) }))));
      el.value = String(v);
    },
  };
}

/** The section of the tab Settings. */
export function upsPanel(ctx) {
  const when = threshold();
  when.el.hidden = true;
  const box = live(ctx, 'ups', (d) => (d.ups ? rows(d.ups) : facts([['power', t('ups.none'), t('ups.none_text')]])), { title: t('ups.unread'), rows: 2 });
  ctx.watch(['ups'], (s) => {
    const d = s.data('ups');
    when.el.hidden = !d?.ups;
    if (d?.ups) keepFocus(when.el, () => when.sync(d.settings?.shutdown_charge || 30));
  });
  return panel({ title: t('ups.title'), testid: 'ups-panel', cls: 'y-join' }, box, when.el);
}
