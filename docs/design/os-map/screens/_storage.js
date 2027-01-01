// SPDX-License-Identifier: MPL-2.0
// Shared by the screens of storage, files, people and copies. Not a screen itself.
//   join()      called once from the end of mockup.js: more made-up data, windows that moved, menus of a media archive
//   films()     one film on the disks that hold it: how protection works, shown with posters
//   change()    "now" and "after" side by side    usable() how much room a choice gives
//   steps()     the line under the title of a wizard
// More homes: ?set=free three empty disks   archive  a media archive   held  it waits for an answer   swapped  the old disk can be taken out
import { icon, obj, mark, art, withMark, btn, go, say, tb, FILM, esc, actList } from '../kit.js';
import { settle, find, diskWhere, upper } from '../data.js';
import { uploads } from './_upload.js';

const css = document.createElement('link'); css.rel = 'stylesheet'; css.href = 'screens/_storage.css'; document.head.append(css);

export const plural = (n, a, b, c) => `${n} ${n % 10 === 1 && n % 100 !== 11 ? a : n % 10 > 1 && n % 10 < 5 && (n % 100 < 10 || n % 100 > 20) ? b : c}`;
export const poolsOf = (h) => h.servers.flatMap((s) => s.pools);
export const freeOf = (h) => h.servers.flatMap((s) => s.free);
export const serverOf = (h, p) => h.servers.find((s) => s.id === p.server) || h.servers[0];
export const hearth = (h) => h.servers[0];
export const shareOf = (ctx) => find(ctx.home, 'share', ctx.object);
export const sign = (o, c = 'x24') => obj(o, 'ok', c);
/** One line under the title of a wizard. */
export const steps = (n, all, what) => `<p class="b-step">Шаг ${n} из ${all}. ${what}</p>`;
/** Buttons inside a window call the function given to hands(): data-do="b:<what>". */
let hand = null; export const hands = (f) => { hand = f; };
export const notFound = (what, list, name) => ({ title: () => 'Не найдено', body: () => `<section class="blank"><div class="pic">${sign(what, 'x40')}</div><h1 class="t2">Здесь ничего нет</h1><p class="mut">Возможно, это удалили или переименовали</p>${btn(name, list)}</section>` });

/* ---- room and protection ---- */
export const GUARD = { 0: 'Без защиты', 1: 'Один диск', 2: 'Два диска', archive: 'Один диск' };
/** ТБ for files: 0 no copies, 1 two copies, 2 three copies, archive: the biggest disk protects the others. */
export function usable(disks, g) {
  const list = disks.map((d) => d.size).sort((a, b) => b - a), all = list.reduce((a, b) => a + b, 0), [x = 0, y = 0] = list;
  return g === 'archive' ? all - x : +g === 2 ? Math.min(all / 3, (all - x) / 2, all - x - y) : +g === 1 ? Math.min(all / 2, all - x) : all;
}
export const guardOf = (p) => (p.layout === 'archive' ? 'archive' : p.disks.length > 1 && !/single/.test(p.tech) ? 1 : 0);
const SAMPLE = ['sintel', 'spring', 'big-buck-bunny', 'tears-of-steel', 'coffee-run', 'cosmos-laundromat'];
/** Which disks hold which film. */
function spread(n, g, shield) {
  const on = Array.from({ length: n }, () => []), copies = g === 'archive' ? 1 : +g + 1, room = [...Array(n).keys()].filter((i) => i !== shield);
  const count = Math.max(1, Math.min(SAMPLE.length, copies > 1 ? Math.floor(room.length * 2 / copies) : room.length * (n < 4 ? 2 : 1)));
  let at = 0; for (let f = 0; f < count; f++) for (let c = 0; c < copies; c++) { on[room[at % room.length]].push(SAMPLE[f]); at += 1; }
  return on;
}
const biggest = (disks) => disks.reduce((m, d, i) => (d.size > disks[m].size ? i : m), 0);
/** The ways to protect files, in the same words at the first start, in the wizard and in "Изменить защиту": [value, name, what it gives, why not]. */
export const ways = (disks, used = 0) => { const n = disks.length, no = (v, min, t) => (n < min ? t : used && usable(disks, v) < used ? `Не поместится: занято ${tb(used)}, а места будет ${tb(usable(disks, v))}` : ''); return [[1, 'Каждый файл на двух дисках', `${tb(usable(disks, 1))} места. Выдержит поломку одного диска`, no(1, 2, 'Нужен ещё один диск')], [2, 'Каждый файл на трёх дисках', `${tb(usable(disks, 2))} места. Выдержит поломку двух дисков`, no(2, 3, 'Нужно не меньше трёх дисков')], [0, 'Без защиты', `${tb(usable(disks, 0))} места. Сломается один диск, и файлы пропадут`, '']]; };
/** Small disks with the films they hold: the same poster on two disks is the whole idea of a mirror. */
export function films(disks, g, { fresh = [], gone = '' } = {}) {
  const shield = g === 'archive' ? biggest(disks) : -1, left = disks.filter((d) => d.id !== gone), on = spread(left.length, g, g === 'archive' ? biggest(left) : -1); let n = -1;
  return `<ul class="b-films">${disks.map((d, i) => { const out = d.id === gone; if (!out) n += 1; return `<li class="${out ? 'out' : ''}${fresh.includes(d.id) ? ' new' : ''}"><span class="thing">${art.plate({ label: d.bay || d.tail.slice(-3), kind: d.media, s: out ? 'off' : 'ok' })}</span><span class="has">${i === shield ? `<i class="guard">${icon('shield')}</i>` : out ? '' : on[n].map((f) => `<img src="${FILM}${f}-poster.jpg" alt="" width="18" height="27">`).join('')}</span><small>${tb(d.size)}</small></li>`; }).join('')}</ul>`;
}
export const saysFilms = (g, n) => (g === 'archive' ? 'Каждый фильм лежит целиком на одном диске. Самый большой диск файлов не хранит: по нему сервер восстановит сломавшийся' : +g === 2 ? 'Каждый фильм лежит на трёх дисках' : +g === 1 ? 'Каждый фильм лежит на двух дисках' : n > 1 ? 'Каждый фильм лежит в одном месте' : 'Второй копии нет');
/** [[what, now, after]]: what changes is white, what does not is grey. */
export const change = (rows) => `<table class="b-change" aria-label="Было и станет"><thead><tr><td></td><th scope="col">Сейчас</th><th scope="col">Станет</th></tr></thead><tbody>${rows.map(([n, a, b]) => `<tr class="${a === b ? 'same' : ''}"><th scope="row">${n}</th><td>${a}</td><td>${b}</td></tr>`).join('')}</tbody></table>`;
export const picture = (d, used = 0) => withMark(art.disk({ used, s: d.s, label: d.bay || d.tail, kind: d.media }), d.s);
/** A choice with words: radio or checkbox. */
export const choice = ({ name, value, title, note = '', on = false, off = '', type = 'radio', pic = '', end = '' }) => `<li><label class="${off ? 'no' : ''}"><input type="${type}" name="${name}" value="${esc(value)}" ${on ? 'checked' : ''} ${off ? 'disabled' : ''}>${pic}<span><b>${title}</b>${off || note ? `<small>${off || note}</small>` : ''}</span>${end}</label></li>`;
/** Several short choices in one line. */
export const seg = (name, list, on, label) => `<fieldset class="b-seg"><legend class="vh">${label}</legend>${list.map(([v, t]) => `<label><input type="radio" name="${name}" value="${v}" ${v === on ? 'checked' : ''}><span>${t}</span></label>`).join('')}</fieldset>`;
export const copyLine = (text, what = 'Адрес') => `<p class="addr b-addr"><code>${esc(text)}</code><button class="ico" type="button" data-do="say:${what} скопирован" aria-label="Скопировать: ${esc(text)}">${icon('copy')}</button></p>`;
/** The two addresses of a folder, the same everywhere: for Windows and for a Mac. */
export const addresses = (s, name = '') => `<div class="b-adr"><div><span>Windows</span>${copyLine(`\\\\${s.name}${name ? `\\${name}` : ''}`)}</div><div><span>Mac и Linux</span>${copyLine(`smb://${s.name}.local${name ? `/${name}` : ''}`)}</div></div>`;
export const face = (p, c = '') => `<span class="b-face ${c}">${art.person(p.name[0])}</span>`;

/* ---- a media archive: disks of different sizes, one of them protects the others ---- */
/** The protecting disk carries a shield, the others their own filling. */
export const drawing = (p) => `<div class="niche b-arch"><div class="row">${p.disks.map((d) => `<a class="bay${d.role ? ' b-guard' : ''}" href="#disk/${d.id}" data-obj="disk/${d.id}" aria-label="${esc(`${upper(diskWhere(d))}: ${d.role ? 'защищает остальные' : 'хранит фильмы'}`)}">${withMark(art.disk({ used: d.role ? 0 : d.fill, s: d.s, label: d.bay || d.tail, kind: d.media }), d.s)}${d.role ? `<i>${icon('shield')}</i>` : ''}<small>${d.role ? 'Защита' : tb(d.size)}</small></a>`).join('')}</div></div>`;
export const archiveOf = (h, id) => poolsOf(h).find((p) => p.id === id && p.layout === 'archive');
const act = (id, i, name, hint, to, more = {}) => ({ id, icon: i, name, hint, do: to, ...more });
export const archiveActions = (h, p) => [
  [act('sync', 'shield-check', 'Защитить новые файлы сейчас', p.held ? '' : p.fresh?.length ? `${plural(p.fresh.length, 'фильм ждёт', 'фильма ждут', 'фильмов ждут')} ночи` : 'Все файлы под защитой', `archsync:${p.id}`, p.held ? { off: 'Сначала ответьте про пропавшие файлы' } : {}),
    act('add', 'add', 'Добавить диск', freeOf(h).length ? 'Станет больше места' : '', `dialog:plan/add/${p.id}`, freeOf(h).length ? {} : { off: 'Нет свободных дисков' }), act('swap', 'swap', 'Заменить диск', 'Файлы вернутся на новый', `dialog:plan/swap/${p.id}`)],
  [act('films', 'movie', 'Добавить фильмы', 'С компьютера или телефона', 'dialog:home/films'), act('rename', 'edit', 'Переименовать', '', `dialog:pool/rename/${p.id}`)],
  [act('eject', 'eject', 'Отключить', 'Каждый диск прочитается отдельно', `confirm:eject/pool/${p.id}`), act('delete', 'delete', 'Удалить архив', `Сотрёт ${tb(p.used)} файлов`, `dialog:plan/delete/${p.id}`, { danger: 1 })],
];

/* ---- more of the made-up home ---- */
const disk = (bay, model, sn, size, temp, age, more = {}) => ({ kind: 'disk', media: 'hdd', id: sn.replace('…', '').toLowerCase(), bay, model, sn, tail: sn.slice(-4), size, temp, age, s: 'ok', word: 'Исправен', ...more });
const SETS = {
  free(h) { const s = hearth(h); s.pools = s.pools.slice(0, 1); s.free = [disk(5, 'Seagate Exos', 'ZL2M…8RTK', 12, 31, 'Новый', { word: 'Свободен' }), disk(6, 'WD Red Pro', 'V8GX…5N1L', 8, 30, '2 года', { word: 'Свободен', has: 'Есть файлы, 320\u00a0ГБ' }), disk(7, 'WD Red Pro', 'V8GX…6P2C', 8, 30, 'Новый', { word: 'Свободен' })]; },
  archive(h) {
    const s = hearth(h); s.free = [];
    s.pools = [s.pools[0], { kind: 'pool', layout: 'archive', id: 'kino', name: 'kino', used: 8, size: 12, guard: 'Выдержит поломку одного диска', tech: 'Медиа-архив, mergerfs и SnapRAID', s: 'ok', word: 'Работает', folders: [], other: [['Фильмы и сериалы', 8]], fresh: [['tears-of-steel', 'Слёзы стали', 38], ['coffee-run', 'Кофе на бегу', 6], ['spring', 'Весна', 40]],
      disks: [disk(5, 'Seagate Exos', 'ZL2M…8RTK', 12, 31, '1 год', { role: 'guard', fill: .67 }), disk(6, 'WD Red Pro', 'V8GX…5N1L', 8, 33, '2 года', { fill: .74 }), disk(7, 'WD Red Plus', 'WX52…4E8H', 4, 34, '4 года', { fill: .52 })] }];
  },
  held(h) { SETS.archive(h); const p = hearth(h).pools[1]; p.held = 312; p.fresh = []; },
  swapped(h) {
    const s = hearth(h), p = s.pools[0], fresh = s.free[0], old = p.disks[2];
    p.disks[2] = Object.assign(fresh, { s: 'ok', word: 'Исправен', age: 'Новый' }); s.free = [Object.assign(old, { s: 'off', word: 'Можно вынуть', worn: true, gone: true, pool: '' })];
    h.tasks.unshift({ at: h.now, kind: 'pool', name: 'media', what: 'Замена: диск 3 на диск 6', who: 'Анна', s: 'ok', note: 'Готово за 5 часов 12 минут' });
  },
};
function more(h) {
  SETS[h.set]?.(h); settle(h);
  const [s] = h.servers;
  // Who may do what in a folder: edit, view, '' for a closed one.
  h.access = { films: { anna: 'edit', max: 'edit', sonya: 'view', guest: 'view' }, photos: { anna: 'edit', max: 'edit', sonya: 'view', guest: '' }, family: { anna: 'edit', max: 'edit', sonya: '', guest: '' } };
  h.devices = [
    { id: 'd1', who: 'anna', name: 'iPhone', what: 'Kinolune и «Файлы»', glyph: 'smartphone', at: 'Сейчас на связи', on: 1 }, { id: 'd2', who: 'anna', name: 'Ноутбук', what: 'Браузер и папки Windows', glyph: 'laptop', at: 'Сейчас на связи', on: 1 },
    { id: 'd3', who: 'max', name: 'Телевизор в гостиной', what: 'Kinolune', glyph: 'television', at: 'Сейчас на связи', on: 1 }, { id: 'd4', who: 'max', name: 'Pixel', what: 'Kinolune', glyph: 'smartphone', at: 'Сегодня, 11:40' }, { id: 'd5', who: 'sonya', name: 'Планшет', what: 'Kinolune', glyph: 'smartphone', at: 'Вчера, 19:20' }];
  if (h.set === 'new') h.devices = h.devices.slice(1, 2);
  // What is copied and where to. No row means no second place at all.
  h.copies = h.set === 'new' || !s.pools.some((p) => p.id === 'archive') ? [] : [
    { id: 'family', share: 'family', to: 'pool', where: 'archive', when: 'Каждую ночь', last: 'Сегодня, 04:02', s: h.backups.s === 'busy' ? 'busy' : 'ok', v: .64, keep: '30 дней и 12 месяцев', size: .4 },
    { id: 'photos', share: 'photos', to: 'pool', where: 'archive', when: 'Каждую ночь', last: 'Сегодня, 04:10', s: 'ok', keep: '30 дней и 12 месяцев', size: .9 }];
  if (!h.copies.length) { h.backups = { s: 'ok', end: '', word: 'Ещё не настроены' }; h.tasks = h.tasks.filter((t) => t.kind !== 'backup'); h.servers.flatMap((x) => x.folders).forEach((f) => { f.copy = 'Не копируется'; }); }
  h.gone = h.set === 'new' ? [] : [
    { id: 'g1', name: 'Договор аренды.pdf', share: 'family', dir: 'Документы', size: '1,8 МБ', at: 'Сегодня, 08:47', from: 'Версия за 08:00' }, { id: 'g2', name: 'Дача, план участка.png', share: 'family', dir: 'Дача', size: '6,2 МБ', at: 'Вчера, 19:05', from: 'Версия за 19:00' },
    { id: 'g3', name: '36 фото', share: 'photos', dir: 'Телефон Анны', size: '148 МБ', at: '30 декабря, 17:52', from: 'Версия за 17:00' }];
}

/** From the end of mockup.js: the windows of storage live in screens/plan.js now. */
export function join({ home, DO, menu, draw, say: tell }) {
  more(home);
  const moved = { 'pool/swap': 'plan/swap', 'pool/add': 'plan/add', 'pool/guard': 'plan/guard', 'pool/restore': 'backups/pick' }, { dialog, confirm } = DO;
  Object.assign(DO, uploads(home)); DO.b = (arg, el) => hand?.(arg, el);
  DO.dialog = (arg, el) => { const [a, b, ...rest] = arg.split('/'); return dialog([moved[`${a}/${b}`] || `${a}/${b}`, ...rest].join('/'), el); };
  DO.confirm = (arg) => { const [what, kind, id] = arg.split('/'); if (what === 'delete' && kind === 'person') return DO.dialog(`person/remove/${id}`); if (what === 'delete' && kind === 'pool') return DO.dialog(`plan/delete/${id}`); if (what === 'out' && kind === 'disk') return DO.dialog(`plan/out/${find(home, 'disk', id).pool}/${id}`); return confirm(arg); };
  DO.archsync = (id) => { const p = archiveOf(home, id); if (!p) return; p.fresh = []; home.tasks.unshift({ at: home.now, kind: 'pool', name: p.name, what: 'Защита новых файлов', who: 'Анна', s: 'busy', note: 'Осталось 9 минут', v: .03 }); draw(); tell('Новые файлы встают под защиту'); };
  const list = (p, at) => menu(`<h2>${obj('pool')}<span>${p.name}</span></h2>${actList(archiveActions(home, p))}`, at, { label: `Действия: ${p.name}`, c: 'acts-menu' });
  ['menu', 'sheet'].forEach((n) => { const was = DO[n]; DO[n] = (arg, el) => { const [kind, id] = arg.split('/'), p = kind === 'pool' && archiveOf(home, id); return p ? list(p, el) : was(arg, el); }; });
  addEventListener('contextmenu', (e) => { const [kind, id] = e.target.closest('[data-obj]')?.dataset.obj.split('/') || [], p = kind === 'pool' && archiveOf(home, id); if (!p || e.shiftKey) return; e.preventDefault(); e.stopImmediatePropagation(); list(p, { x: e.clientX, y: e.clientY }); }, true);
  // A media archive has a page of its own.
  const right = () => { const m = location.hash.match(/^#pool\/([^/]+)(.*)$/); if (!m || !archiveOf(home, m[1])) return false; location.replace(`#archive/${m[1]}${m[2]}`); return true; };
  addEventListener('hashchange', (e) => { if (right()) e.stopImmediatePropagation(); }, true); right();
}
export { icon, obj, mark, art, btn, go, say, tb, FILM, esc };
