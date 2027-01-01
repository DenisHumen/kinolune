// SPDX-License-Identifier: MPL-2.0
// Parts of forms shared by the screens of the part "system". Not a screen: the name does not pass the router.
import { icon, esc, btn } from '../kit.js';
import { say } from '../mockup.js';

let n = 0;
/** field('Имя', 'kinolune', { hint, err, type, suffix, id, more }): the error stands at its own field. */
export const field = (label, value = '', { hint = '', err = '', type = 'text', suffix = '', more = '', c = '' } = {}) => {
  n += 1; const id = `f${n}`;
  return `<div class="fld ${err ? 'wrong' : ''} ${c}"><label for="${id}">${label}</label><div class="inp"><input id="${id}" type="${type}" value="${esc(value)}" autocomplete="off" spellcheck="false" ${hint || err ? `aria-describedby="${id}h"` : ''} ${err ? 'aria-invalid="true"' : ''} ${more}>${suffix ? `<span>${suffix}</span>` : ''}${type === 'password' ? `<button class="ico" type="button" data-do="peek:" aria-pressed="false" aria-label="Показать пароль">${icon('visible')}</button>` : ''}</div>${err ? `<p class="er" id="${id}h" role="alert">${err}</p>` : hint ? `<small id="${id}h">${hint}</small>` : ''}</div>`;
};
/** Say what is wrong at the field and go there. need(input, 'Введите имя') or need(input, '') when it is right again. */
export function need(input, text) {
  const f = input.closest('.fld'), id = `${input.id}h`; let p = f.querySelector(`#${id}`); f.dataset.hint ??= p && p.tagName === 'SMALL' ? p.textContent : '';
  p?.remove(); f.classList.toggle('wrong', !!text); input.toggleAttribute('aria-invalid', false); if (text) input.setAttribute('aria-invalid', 'true');
  if (text || f.dataset.hint) { p = document.createElement(text ? 'p' : 'small'); p.id = id; p.textContent = text || f.dataset.hint; if (text) { p.className = 'er'; p.setAttribute('role', 'alert'); } f.append(p); input.setAttribute('aria-describedby', id); } else input.removeAttribute('aria-describedby');
  return !text;
}
/** The first field that is not right gets the focus; each is checked again as one types. */
export function checkAll(list) { const bad = list.filter(([i, test]) => { i.oninput = () => need(i, ''); return !need(i, test(i.value.trim())); }); bad[0]?.[0].focus(); return !bad.length; }
export const pick = (label, list, on = 0, hint = '', more = '') => { n += 1; return `<div class="fld"><label for="f${n}">${label}</label><div class="inp sel"><select id="f${n}" ${more}>${list.map((x, i) => `<option ${i === on ? 'selected' : ''}>${x}</option>`).join('')}</select>${icon('chevron-down')}</div>${hint ? `<small>${hint}</small>` : ''}</div>`; };
/** A switch. said: 'message when on|message when off'. */
export const tog = (name, note, on, said = '', { off = '', sign = '' } = {}) => `<li><label class="tog">${sign}<span><b>${name}</b><small>${off || note}</small></span><input type="checkbox" role="switch" ${on ? 'checked' : ''} ${off ? 'disabled' : ''} data-tog="${esc(said || `${name}: включено|${name}: выключено`)}"></label></li>`;
export const togs = (...list) => `<ul class="togs">${list.join('')}</ul>`;
/** One choice of several: [[name, note, off?, sign?]] */
export const choice = (name, list, on = 0) => `<ul class="picks">${list.map(([t, note, off, sign], i) => `<li><label${off ? ' class="no"' : ''}><input type="radio" name="${name}" value="${i}" ${i === on ? 'checked' : ''} ${off ? 'disabled' : ''}>${sign || ''}<span><b>${t}</b><small>${off || note}</small></span></label></li>`).join('')}</ul>`;
export const more = (title, body) => `<details class="else"><summary>${title}${icon('chevron-down')}</summary><div>${body}</div></details>`;
export const points = (list) => `<ul class="points">${list.map(([i, t]) => `<li>${icon(i)}<span>${t}</span></li>`).join('')}</ul>`;
/** A phone: the lucide set of the app has none. */
export const PHONE = 'smartphone';
export const cancel = (t = 'Отмена') => btn(t, 'close:');
/** A day as a line: what it was at each hour; the words say the same. */
export const wave = (list, max, label) => { const W = 600, H = 72, x = (i) => (i / (list.length - 1) * W).toFixed(1), y = (v) => (H - 2 - v / max * (H - 6)).toFixed(1), d = list.map((v, i) => `${i ? 'L' : 'M'}${x(i)} ${y(v)}`).join(''); return `<svg class="wave" viewBox="0 0 ${W} ${H}" preserveAspectRatio="none" role="img" aria-label="${esc(label)}"><path class="fill" d="${d}V${H}H0z"/><path class="ln1" d="${d}" vector-effect="non-scaling-stroke"/></svg><p class="hours" aria-hidden="true"><span>Вчера, 14:00</span><span>02:00</span><span>Сейчас</span></p>`; };
/** The same quiet noise every time. */
export const noise = (seed, base, peaks = {}) => Array.from({ length: 49 }, (_, i) => { seed = (seed * 73 + 41) % 251; return Math.max(0, base * (.7 + seed / 251 * .6) + (peaks[i] || 0)); });

addEventListener('change', (e) => { const t = e.target.dataset?.tog; if (!t) return; const [on, off] = t.split('|'); say(e.target.checked ? on : off || on, () => { e.target.checked = !e.target.checked; }); });
