// SPDX-License-Identifier: MPL-2.0
// How a folder looked before: days, hours, files of that hour. Used by the tab "Версии" of a folder and by "Вернуть файл".
import { icon, btn, table, say, esc } from '../kit.js';
import { draw } from '../mockup.js';

const at = { day: 0, hour: '08:00', all: false };
const DAYS = ['Сегодня', 'Вчера', '30 дек.', '29 дек.', '28 дек.', '27 дек.', '26 дек.', '25 дек.', '24 дек.', '23 дек.'];
const HOURS = [['14:00', '13:00', '09:00', '08:00'], ['21:00', '19:00', '12:00'], ['18:00', '17:00'], ['12:00'], [], ['20:00'], [], ['15:00', '11:00'], ['18:00'], ['10:00']];
const gone = (x) => ['bad', `Удалён ${x}`], was = (x) => ['warn', `Изменён ${x}`], same = ['ok', 'Такой же, как сейчас'];
const FILES = {
  family: [['Договор аренды.pdf', 'Документы', '1,8 МБ', gone('сегодня в 08:47')], ['Список покупок.txt', '', '2 КБ', was('сегодня в 08:12')], ['Счета за квартиру.xlsx', 'Документы', '86 КБ', was('вчера в 12:30')], ['Страховка машины.pdf', 'Документы', '640 КБ', same], ['Рецепт шарлотки.docx', 'Рецепты', '24 КБ', same]],
  films: [['Sintel (2010).mkv', '', '5,1 ГБ', same], ['Cosmos.Laundromat.mkv', '', '1,9 ГБ', same], ['Spring (2019).mkv', '', '2,2 ГБ', same]],
  photos: [['36 фото', 'Телефон Анны', '148 МБ', gone('30 декабря в 17:52')], ['IMG_4821.jpg', 'Телефон Анны', '3,9 МБ', was('вчера в 20:15')], ['IMG_4820.jpg', 'Телефон Анны', '4,1 МБ', same]],
};
export function past(h, share) {
  const hours = HOURS[at.day], all = (FILES[share] || []).map(([name, dir, size, d], i) => ({ key: `${share}-${i}`, i, name, dir, size, d })), changed = all.filter((f) => f.d !== same), rows = at.all || !changed.length ? all : changed;
  const day = `<div class="b-days" role="group" aria-label="День">${DAYS.map((t, i) => `<button type="button" data-do="day:${i}" aria-pressed="${i === at.day}" ${HOURS[i].length ? '' : 'disabled'}><b>${t}</b><small>${HOURS[i].length ? `${HOURS[i].length} ${HOURS[i].length === 1 ? 'версия' : 'версии'}` : 'Без изменений'}</small></button>`).join('')}</div>`;
  return `${day}<div class="b-hours"><p class="mut" id="b-h">${DAYS[at.day]}, как было в</p><div class="chips" role="group" aria-labelledby="b-h">${hours.map((t) => `<button type="button" class="chip" data-do="hour:${t}" aria-pressed="${t === at.hour}">${t}</button>`).join('')}</div>${changed.length ? `<button class="ln" type="button" data-do="whole:">${at.all ? 'Только изменённые' : `Показать все файлы, ${all.length}`}</button>` : ''}</div>
  ${table({ id: `past-${share}`, label: 'Файлы в тот час', rows, none: 'В этот час папка была пустой', one: (f) => (f.d === same ? '' : btn('Вернуть', `dialog:backups/pick/${share}/${f.i}`, { c: 'small' })),
    cols: [{ id: 'n', name: 'Файл', cell: (f) => `<span class="nm plain">${icon(/фото|jpg/.test(f.name) ? 'photo' : /\./.test(f.name) ? 'doc' : 'folder')}<span><b>${esc(f.name)}</b><small>${f.dir || 'В самой папке'}</small></span></span>`, by: (f) => f.name }, { id: 'd', name: 'Сейчас', state: 1, cell: (f) => (f.d[0] === 'ok' ? '<span class="mut">Такой же</span>' : say(f.d[0] === 'bad' ? 'bad' : 'ok', f.d[1])), by: (f) => f.d[1] }, { id: 's', name: 'Размер', num: 1, opt: 1, cell: (f) => f.size }] })}`;
}
export const pastFile = (share, i) => { const f = FILES[share]?.[i]; return f && { name: f[0], dir: f[1], size: f[2], share, at: f[3][1].replace(/^\S+ /, ''), did: f[3][0] === 'bad' ? 'Удалён' : 'Изменён', from: `${DAYS[at.day]}, ${at.hour}`, stamp: `${['1 янв.', '31 дек.'][at.day] || DAYS[at.day]}, ${at.hour.replace(':', '-')}` }; };
const again = (what) => { draw().then(() => document.querySelector(`[data-do="${what}"]`)?.focus()); };
export const onPast = { day(i) { at.day = +i; at.hour = HOURS[i][0]; again(`day:${i}`); }, hour(t) { at.hour = t; again(`hour:${t}`); }, whole() { at.all = !at.all; again('whole:'); } };
