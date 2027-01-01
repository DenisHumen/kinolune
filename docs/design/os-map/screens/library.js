// SPDX-License-Identifier: MPL-2.0
// The media library: #library and the tabs unknown, folders, devices, bin; #library/<film> is one film.
// The same page as docs/design/server-web (SRV-034), with the words of the whole system. Who watches what is never shown.
import { icon, obj, art, btn, go, page, section, facts, lamp, seek, old, say as word, tb, esc, FILM } from '../kit.js';
import { find, lostOf, crumb } from '../data.js';
import { draw, say } from '../mockup.js';
import { hands, plural } from './_storage.js';
import { choice, field, points, cancel, togs, tog, PHONE } from './_forms.js';

const MORE = [['', 'Ночь живых мертвецов', '1968', 'f'], ['', 'Носферату', '1922', 'f'], ['', 'Поездка на Луну', '1902', 'f'], ['', 'Карпаты, лето 2026', 'Свои видео', 'o'], ['', 'День рождения Сони', 'Свои видео', 'o'], ['', 'Первый снег', 'Свои видео', 'o'], ['', 'Pioneer One', '6 серий', 's'], ['', 'Шерлок Холмс', '39 серий', 's']];
const INFO = {
  sintel: ['Девушка ищет украденного дракона и находит не то, что ждала.', '15 минут, 2010', 'Sintel (2010).mkv', '4K, 5,1 ГБ', 'Английский', 'Русские, украинские, ещё 8'],
  'cosmos-laundromat': ['Овца Франк встречает продавца, который предлагает ей любую жизнь.', '12 минут, 2015', 'Cosmos.Laundromat.mkv', '2K, 1,9 ГБ', 'Английский', 'Русские'],
  'big-buck-bunny': ['Добрый кролик терпит троих хулиганов, пока терпение не кончается.', '10 минут, 2008', 'Big Buck Bunny.mp4', '4K, 890 МБ', 'Без слов', 'Не нужны'],
  spring: ['Пастушка и её пёс будят весну в горах.', '8 минут, 2019', 'Spring (2019).mkv', '4K, 2,2 ГБ', 'Без слов', 'Не нужны'],
  'tears-of-steel': ['Учёные пытаются спасти Амстердам от роботов и исправить старую ссору.', '12 минут, 2012', 'Tears of Steel.mkv', '4K, 6,3 ГБ', 'Английский', 'Русские, ещё 5'],
  caminandes: ['Лама Коро очень хочет на другую сторону дороги.', '3 серии, 2013-2016', 'Caminandes/', 'Full HD, 640 МБ', 'Без слов', 'Не нужны'],
  'coffee-run': ['Одна поездка за кофе и вся жизнь за спиной.', '3 минуты, 2020', 'Coffee Run.mp4', '2K, 310 МБ', 'Без слов', 'Не нужны'],
};
const DEV = [['television', 'Телевизор в гостиной', 'Android TV, сейчас смотрит', 1], ['television', 'Ноутбук Максима', 'Windows, сейчас смотрит', 1], [PHONE, 'Телефон Анны', 'iPhone, был 10 минут назад', 0], [PHONE, 'Планшет Сони', 'Android, был вчера', 0], ['television', 'Телевизор на кухне', 'Android TV, был 3 дня назад', 0]];
const cell = ([f, t, y, k = f === 'caminandes' ? 's' : 'f']) => `<li data-kind="${k}">${go(f ? `#library/${f}` : 'dialog:library/file', `${f ? `<img src="${FILM}${f}-poster.jpg" alt="" width="240" height="360" loading="lazy">` : `<span class="nopic" aria-hidden="true">${icon(k === 's' ? 'library' : 'movie')}<i>${t}</i></span>`}<b>${t}</b><small>${y}</small>`)}</li>`;
const kinds = (h) => { const n = h.library.count, big = n > 200, s = big ? 31 : h.films.filter((f) => f[0] === 'caminandes').length, o = big ? 23 : 0; return [['', 'Всё', n], ['f', 'Фильмы', n - s - o], ['s', 'Сериалы', s], ['o', 'Свои видео', o]].filter((x) => x[2]); };
const saysAll = (n) => (n > 200 ? `${n} фильмов, серий и видео` : plural(n, 'фильм', 'фильма', 'фильмов'));
/** What the made-up catalogue knows. */
const KNOWN = [['Метрополис', '1927', 'Германия, 2 часа 33 минуты'], ['Метрополис', '2001', 'Япония, 1 час 48 минут'], ['Носферату', '1922', 'Германия, 1 час 34 минуты'], ['Поездка на Луну', '1902', 'Франция, 13 минут'], ['Ночь живых мертвецов', '1968', 'США, 1 час 36 минут'], ['Синтел', '2010', 'Нидерланды, 15 минут'], ['Весна', '2019', 'Нидерланды, 8 минут'], ['Кофе на бегу', '2020', 'Нидерланды, 3 минуты']];

const TABS = {
  '': (h) => `<section class="wallbox">${lamp(h.films)}<div class="bar2"><div class="chips" role="group" aria-label="Показать">${kinds(h).map(([id, t, n], i) => `<button class="chip" type="button" data-do="kind:${id}" aria-pressed="${!i}">${t}<span>${n}</span></button>`).join('')}</div>${seek('Найти в медиатеке', 'data-lib')}</div><ul class="posters wall">${[...h.films, ...(h.library.count > 200 ? MORE : [])].map(cell).join('')}</ul><p class="none mut" hidden>Такого в медиатеке нет</p>${h.library.count > 200 ? `<div class="rest"><span class="mut">Показаны ${h.films.length + MORE.length} последних из ${h.library.count}</span>${btn('Показать ещё', 'say:Загружаем ещё 30', { c: 'small' })}</div>` : ''}</section>`,
  unknown: (h) => (!lostOf(h).length ? `<p class="mut">Сервер узнал все фильмы. Если какой-то не поймёт, он появится здесь.</p>` : `<p class="mut">Эти файлы играют, но сервер не понял, что это за фильм: ни обложки, ни описания. Укажите название один раз.</p><ul class="facts unkn">${lostOf(h).map(([n, p, w], i) => `<li>${icon('movie')}<span><b>${n}</b><small>${w}</small><small>Фильмы${p ? `/${p}` : ''}</small></span>${btn('Указать', `dialog:library/match/${i}`, { c: 'small' })}</li>`).join('')}</ul><p class="mut">Можно и переименовать файл так: «Название (год)». Сервер заметит и попробует ещё раз.</p>`),
  folders: (h) => `${section('Где сервер ищет', facts([[obj('folder', 'ok', 'x24'), 'Фильмы', `На media, ${h.library.count} видео, проверено в 13:40`, btn('Проверить', 'start:Поиск новых фильмов/library/', { c: 'small' })]]), { side: btn('Добавить папку', 'dialog:library/folder', { c: 'small', icon: 'add' }) })}${section('Как искать', togs(tog('Замечать новое сразу', 'Положили файл, через минуту он в медиатеке', true), tog('Скачивать обложки и описания', 'Из открытых каталогов, в сеть уходит только название', true), tog('Готовить кадры для перемотки', 'Ночью, когда никто не смотрит', true)))}<p class="mut">Сервер только читает папки: сам ничего не переименует и не удалит.</p>`,
  devices: () => `${section('Кто подключён', `<ul class="facts">${DEV.map(([i, n, t, on]) => `<li>${i[0] === '<' ? i : icon(i)}<span><b>${n}</b><small>${t}</small></span>${btn('Отключить', `say:${n}: вход закрыт`, { c: 'small', more: `aria-label="Отключить: ${n}"` })}</li>`).join('')}</ul>`, { side: btn('Подключить ещё', 'dialog:home/connect', { c: 'small', icon: 'qr-code' }), note: 'Что смотрят, сервер не показывает никому' })}`,
  bin: () => `<p class="mut">Удалённое из приложения лежит здесь 30 дней, потом исчезает само.</p><ul class="facts">${[['Поездка на Луну, копия.mkv', 'Удалено вчера, 1,2 ГБ'], ['Черновик монтажа.mp4', 'Удалено 24 декабря, 3,8 ГБ']].map(([n, t]) => `<li>${icon('movie')}<span><b>${n}</b><small>${t}</small></span>${btn('Вернуть', `say:${n} снова в медиатеке`, { c: 'small' })}</li>`).join('')}</ul><div class="go">${btn('Очистить корзину', 'dialog:library/clean', { c: 'danger small' })}</div>`,
};

export default {
  css: true,
  title: (c) => c.home.films.find((f) => f[0] === c.object)?.[1] || 'Медиатека',
  crumbs: (c) => [crumb(c.home.servers[0]), ...(c.home.films.some((f) => f[0] === c.object) ? [['Медиатека', '#library']] : [])],
  node: () => 'library',
  body({ home: h, object, state }) {
    const o = find(h, 'library'), film = h.films.find((f) => f[0] === object);
    if (film) {
      const [about, len, file, size, lang, subs] = INFO[film[0]];
      return `<section class="film"><img class="back2" src="${FILM}${film[0]}-backdrop.jpg" alt=""><div class="veil"></div><div class="on"><img src="${FILM}${film[0]}-poster.jpg" alt="Обложка: ${film[1]}" width="240" height="360"><div class="words"><h1>${film[1]}</h1><p class="len">${len}</p><p>${about}</p><div class="go">${btn('Смотреть в Kinolune', 'say:Открываем приложение', { c: 'main', icon: 'play' })}</div></div></div></section>
      <div class="cols">${section('Файл', facts([['movie', file, `Папка «Фильмы» на media, ${size}`, btn('Показать', '#share/films/files', { c: 'small' })], ['music', 'Звук', lang], ['subtitles', 'Субтитры', subs, subs === 'Не нужны' ? '' : btn('Найти ещё', 'say:Ищем субтитры', { c: 'small' })]]))}
      ${section('Что-то не так', facts([['edit', 'Это другой фильм', 'Выбрать правильный по названию и году', btn('Исправить', `dialog:library/match/film/${film[0]}`, { c: 'small' })], ['photo', 'Не та обложка', 'Из каталога или своя картинка', btn('Сменить', 'dialog:library/cover', { c: 'small' })], ['delete', 'Убрать из медиатеки', '30 дней будет в корзине', btn('Удалить', `say:${film[1]}: в корзине на 30 дней`, { c: 'small danger' })]]))}</div>`;
    }
    if (state === 'error') return page(h, { o, wide: true, blind: 'Действия вернутся вместе с хранилищем.', state: word('bad', 'Хранилище media не подключено'), text: 'Фильмы сейчас не открыть: файлы лежат на media, а сервер его не видит. Он помнит все фильмы и места в них, заново искать не придётся.', main: btn('Посмотреть хранилище', '#pool/media', { c: 'main' }), body: old(`<ul class="posters wall">${h.films.map(cell).join('')}</ul>`) });
    if (!h.library.count) return `<section class="blank moon"><div class="pic">${art.moon()}</div><h1 class="t2">Здесь появятся ваши фильмы</h1><p class="mut">Добавьте файлы в папку «Фильмы». Названия, обложки и описания сервер найдёт сам.</p>${btn('Добавить фильмы', 'dialog:home/films', { c: 'main' })}${btn('Взять фильмы из другой папки', 'dialog:library/folder', { c: 'quiet' })}</section>`;
    const tab = TABS[object] ? object : '', busy = h.tasks.find((t) => t.s === 'busy' && t.kind === 'library');
    return page(h, { o, wide: true, tab, state: busy ? word('busy', 'Ищем новое') : saysAll(h.library.count), text: 'Смотреть удобнее в приложении Kinolune. Здесь видно, что нашёл сервер.', main: btn('Добавить фильмы', 'dialog:home/films', { c: 'main', icon: 'add' }),
      tabs: [['', 'Всё'], ['unknown', 'Не узнали', lostOf(h).length], ['folders', 'Папки', 1], ['devices', 'Устройства', 5], ['bin', 'Корзина', 2]], body: TABS[tab](h) });
  },
  ready(main) {
    const s = main.querySelector('[data-lib]'); if (s) s.oninput = () => { let n = 0; main.querySelectorAll('.wall li').forEach((l) => { l.hidden = !l.textContent.toLowerCase().includes(s.value.trim().toLowerCase()); n += !l.hidden; }); main.querySelector('.wallbox .none').hidden = n > 0; const rest = main.querySelector('.rest'); if (rest) rest.hidden = !!s.value; };
  },
  on: { kind(id, b) { b.parentElement.querySelectorAll('.chip').forEach((x) => x.setAttribute('aria-pressed', String(x === b))); document.querySelectorAll('.wall li').forEach((l) => { l.hidden = !!id && l.dataset.kind !== id; }); } },
  dialogs: {
    /** match/<n> a file without a name; match/film/<id> a film that was taken for another. */
    match({ arg, home: h }) {
      const film = arg[0] === 'film' && (h.films.find((f) => f[0] === arg[1]) || ['night', 'Ночь живых мертвецов']), file = film ? null : lostOf(h)[+arg[0]] || lostOf(h)[0], first = film ? film[1] : /^[А-ЯЁ]/.test(file[0]) ? file[0].replace(/\.\w+$/, '') : '';
      return { title: 'Что это за фильм?', body: `<p class="mut">${esc(film ? `Сейчас это «${film[1]}»` : file[0])}</p>${field('Название', first, { more: 'autofocus data-name' })}<div class="found" role="group" aria-label="Подходящие фильмы"></div>`, bar: btn('Другое видео', 'b:own', { c: 'quiet' }) + btn('Это он', 'b:yes', { c: 'main', more: 'data-yes2' }),
        ready(w) {
          const i = w.querySelector('[data-name]'), box = w.querySelector('.found'), yes = w.querySelector('[data-yes2]'), put = () => { const q = i.value.trim().toLowerCase(), list = q.length > 1 ? KNOWN.filter(([t]) => t.toLowerCase().includes(q)) : []; box.innerHTML = list.length ? choice('m', list.map(([t, y, n]) => [`${t}, ${y}`, n])) : `<p class="mut">${q.length > 1 ? 'В каталоге такого нет. Проверьте название или выберите «Другое видео»' : 'Введите название, и здесь появятся подходящие фильмы'}</p>`; yes.setAttribute('aria-disabled', String(!list.length)); };
          i.oninput = put; put();
          hands((what) => { const t = w.querySelector('[name=m]:checked')?.closest('label').querySelector('b').textContent; if (what === 'yes' && !t) return; const was = h.lost; if (file) h.lost = was.filter((x) => x !== file); w.close(); draw(); say(what === 'own' ? 'Теперь это в «Своих видео»' : `Готово: ${t}`, () => { h.lost = was; draw(); }); });
        } };
    },
    cover: () => ({ title: 'Какую обложку поставить?', body: `<ul class="covers">${['sintel', 'spring', 'tears-of-steel'].map((f, i) => `<li><label><input type="radio" name="c" aria-label="Обложка ${i + 1} из 3" ${i ? '' : 'checked'}><img src="${FILM}${f}-poster.jpg" alt="" width="120" height="180"></label></li>`).join('')}</ul>${btn('Выбрать свою картинку', 'say:Выберите файл на компьютере', { c: 'small', icon: 'photo' })}`, bar: cancel() + btn('Поставить', 'say:Обложка изменена', { c: 'main' }) }),
    file: () => ({ title: 'О видео', body: facts([['movie', 'Ночь живых мертвецов', '1968, 1 час 36 минут'], ['folder', 'Папка «Фильмы» на media', '2,4 ГБ, Full HD'], ['photo', 'Обложки нет', 'Сервер её не нашёл', btn('Выбрать', 'dialog:library/cover', { c: 'small' })]]), bar: btn('Это другой фильм', 'dialog:library/match/film/night', { c: 'quiet' }) + btn('Готово', 'close:', { c: 'main' }) }),
    folder: ({ home: h }) => ({ title: 'Где ещё лежат фильмы?', body: `${choice('f', [...h.servers[0].folders.map((f) => [f.name, f.id === 'films' ? '' : f.id === 'photos' ? '37 видео с телефонов' : 'Видео нет', f.id === 'films' ? 'Сервер уже ищет здесь' : f.id === 'family' ? 'Видео внутри нет' : '', obj('folder', 'ok', 'x24')]), ['Папка другого компьютера', 'По сети: NAS, Windows, Mac', '', icon('server')]], h.servers[0].folders.length > 1 ? 1 : h.servers[0].folders.length)}<p class="mut">Сервер только читает папку и ничего в ней не меняет.</p>`, bar: cancel() + btn('Искать здесь', 'start:Поиск новых фильмов/library/', { c: 'main', more: 'data-go' }), ready(w) { w.querySelector('[data-go]').addEventListener('click', () => setTimeout(() => w.close(), 0)); } }),
    move: ({ home: h }) => { const a = h.servers[0].pools; return { title: 'Куда перенести медиатеку?', body: `${choice('p', a.map((p, i) => [p.name, i ? `Свободно ${tb(p.size - p.used)}, нужно 3,9 ТБ. Один диск, без защиты от поломки` : '', i ? '' : 'Фильмы уже здесь', obj('pool', 'ok', 'x24')]), 1)}${points([['clock', 'Около 7 часов. Смотреть можно всё это время'], ['check', 'Места в фильмах, оценки и обложки сохранятся'], ['delete', 'На старом месте удалим, когда проверим каждый файл']])}`, bar: cancel() + btn('Перенести', 'start:Перенос медиатеки/library/', { c: 'main', more: 'data-go' }), ready(w) { w.querySelector('[data-go]').addEventListener('click', () => setTimeout(() => w.close(), 0)); } }; },
    clean: () => ({ title: 'Очистить корзину?', c: 'grave', body: '<p>Пропадут 2 файла, 5 ГБ. Вернуть их можно будет только из прошлых версий папки, пока им нет 30 дней.</p>', bar: btn('Отмена', 'close:', { more: 'autofocus' }) + btn('Удалить 2 файла', 'say:Корзина пуста', { c: 'danger' }) }),
  },
};
