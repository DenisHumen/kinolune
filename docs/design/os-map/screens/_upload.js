// SPDX-License-Identifier: MPL-2.0
// Uploading files, from any page: a sheet of glass in the corner that stays while you walk about, and a task with
// its percents in the panel of tasks. When it ends, the files are in the folder and new films are in the library.
//   data-do="upload:<folder>"        from the window "Добавить фильмы", the empty shelf, the first page
//   data-do="upload:<folder>/here"   from the page of the folder: here one file may already exist
import { icon, esc } from '../kit.js';
import { draw, drawJobs, say } from '../mockup.js';
import { find, incoming } from '../data.js';
import { plural } from './_storage.js';
import { treeOf, file, film } from './_files.js';

const up = { h: null, share: null, list: null, task: null, shut: false, timer: 0 };
const STEP = .035, EVERY = 250;   // about seven seconds
const what = (h, f) => (f.id === 'films' ? incoming(h).map((x) => ({ n: x[4], s: x[5], film: x })) : f.id === 'photos' ? [['IMG_4826.heic', '4,2 МБ'], ['IMG_4825.heic', '3,9 МБ'], ['IMG_4824.jpg', '4,4 МБ']].map(([n, s]) => ({ n, s })) : [['Договор с банком.pdf', '1,1 МБ'], ['Показания счётчиков.xlsx', '38 КБ']].map(([n, s]) => ({ n, s })));

export function begin(h, arg = 'films') {
  const [id, here] = arg.split('/'), f = find(h, 'share', id) || h.servers[0].folders[0]; if (!f) { say('Сначала создайте общую папку'); return; }
  if (up.task?.s === 'busy') { up.shut = false; panel(); return; }
  const list = what(h, f), same = here && treeOf(h)[f.id]?.find((x) => x.t !== 'dir');
  if (!list.length) list.push({ n: 'Карпаты, лето 2026.mp4', s: '2,4 ГБ' });
  Object.assign(up, { h, share: f, shut: false, list: [...list.map((x) => ({ ...x, v: 0 })), ...(same ? [{ n: same.name, s: same.size, same: 1 }] : [])] });
  up.task = { at: h.now, kind: 'share', name: f.name, what: `Загрузка: ${plural(list.length, 'файл', 'файла', 'файлов')}`, who: 'Анна', s: 'busy', note: 'Осталось меньше минуты', v: 0 };
  document.getElementById('win')?.close?.(); h.tasks.unshift(up.task); clearInterval(up.timer); up.timer = setInterval(tick, EVERY); draw().then(panel);
}
function tick() {
  const t = up.task; if (new URLSearchParams(location.search).get('state') === 'offline') return;
  if (t.s !== 'busy') { if (/^Остановлено/.test(t.note)) { up.shut = true; panel(); } return; }   // "Вернуть" of the message starts it again
  const todo = up.list.filter((x) => !x.same), now = todo.find((x) => x.v < 1); if (!now) { end(); return; }
  now.v = Math.min(1, now.v + STEP * todo.length); t.v = todo.reduce((a, x) => a + x.v, 0) / todo.length; drawJobs(); panel();
}
function end() {
  clearInterval(up.timer); const { h, share: f, list, task } = up, got = list.filter((x) => x.v === 1), films = got.filter((x) => x.film).map((x) => x.film), tree = treeOf(h);
  Object.assign(task, { s: 'ok', v: 1, note: 'Готово' }); (tree[f.id] ||= []).unshift(...got.map((x) => (x.film ? film(x.film) : file(x.n, x.s, 'Сегодня'))));
  const first = !f.size; if (first) f.size = films.length ? .008 : .001;
  if (films.length) { h.films.unshift(...films); h.library.count += films.length; f.files = h.library.count > 9 ? `${h.library.count} фильмов и серий` : plural(h.library.count, 'фильм', 'фильма', 'фильмов'); if (first) f.posters = films.slice(0, 3).map((x) => x[0]); } else if (first) f.files = plural(got.length, 'файл', 'файла', 'файлов');
  draw().then(panel); say(films.length ? `${films.length > 1 ? 'Фильмы' : `«${films[0][1]}»`} уже в медиатеке` : `Файлы лежат в папке «${f.name}»`);
  if (!list.some((x) => x.same)) setTimeout(() => { if (up.task === task) { up.shut = true; panel(); } }, 5000);
}
function panel() {
  let e = document.querySelector('.b-up'); if (!up.list?.length || up.shut) { e?.remove(); return; }
  const stop = document.body.classList.contains('no-link'), left = up.list.filter((x) => !x.same && x.v < 1).length, title = stop ? 'Загрузка ждёт связи' : left ? `Загружается ${plural(left, 'файл', 'файла', 'файлов')}` : 'Файлы загружены';
  if (!e) { e = document.createElement('section'); e.className = 'b-up glass'; e.setAttribute('aria-label', 'Загрузка'); e.innerHTML = `<header><b role="status"></b><button class="ico" type="button" data-do="hideup:" aria-label="Убрать">${icon('close')}</button></header><ul></ul>`; document.querySelector('.app').append(e); }
  const head = e.querySelector('header b'); if (head.textContent !== title) head.textContent = title;
  const kind = (n) => (/\.(mkv|mp4)$/.test(n) ? 'movie' : /\.(heic|jpg|png)$/.test(n) ? 'photo' : 'doc'), held = document.activeElement?.dataset?.do;
  e.querySelector('ul').innerHTML = up.list.map((x, i) => `<li>${icon(kind(x.n))}<span><b>${esc(x.n)}</b>${x.same ? '<small>Такой файл уже есть</small>' : x.v >= 1 ? `<small>${x.s}, готово</small>` : `<small>${stop ? 'Нет связи. Продолжим сами с этого места' : x.v ? `${Math.round(x.v * 100)} % из ${x.s}` : `${x.s}, в очереди`}</small><svg class="bar" viewBox="0 0 100 4" preserveAspectRatio="none" aria-hidden="true"><rect class="u0" width="100" height="4"/><rect class="u9" width="${x.v * 100}" height="4"/></svg>`}${x.same ? `<span class="b-two-btn"><button class="btn small" type="button" data-do="same:${i}/new">Заменить</button><button class="btn small" type="button" data-do="same:${i}/both">Оставить оба</button></span>` : ''}</span>${x.v >= 1 ? icon('check') : x.same ? '' : `<button class="ico" type="button" data-do="same:${i}/stop" aria-label="Отменить: ${esc(x.n)}">${icon('close')}</button>`}</li>`).join('');
  if (held?.startsWith('same:')) e.querySelector(`[data-do="${CSS.escape(held)}"]`)?.focus();
}
/** Handlers of every page; drop(element, folder) lets files be dropped on it. */
export const UP = {
  hideup() { up.shut = true; panel(); },
  same(arg) {
    const [i, to] = arg.split('/'), x = up.list[i];
    if (to === 'stop') { up.list.splice(i, 1); if (!up.list.some((y) => !y.same)) { clearInterval(up.timer); Object.assign(up.task, { s: 'ok', note: 'Отменено' }); up.shut = true; draw(); say('Загрузка отменена'); } } else Object.assign(x, { same: 0, v: 1, n: to === 'both' ? x.n.replace(/(\.\w+)$/, ' (2)$1') : x.n });
    panel();
  },
};
export function drop(box, folder) {
  let deep = 0; box.ondragenter = (e) => { e.preventDefault(); deep += 1; box.classList.add('over'); }; box.ondragover = (e) => e.preventDefault(); box.ondragleave = () => { deep -= 1; if (!deep) box.classList.remove('over'); };
  box.ondrop = (e) => { e.preventDefault(); deep = 0; box.classList.remove('over'); begin(up.h || home, folder); };
}
let home = null; export const uploads = (h) => { home = h; return { ...UP, upload: (arg) => begin(h, arg || 'films') }; };
