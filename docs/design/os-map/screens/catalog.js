// SPDX-License-Identifier: MPL-2.0
// What can be installed: #catalog is the shelf of boxes, #catalog/<app> is one of them before it is installed.
// The names are words, the glyphs are ours: no logos of other projects (ADR of DIST-050, point 2).
import { icon, obj, art, withMark, btn, go, section, sheet, seek, esc, tb } from '../kit.js';
import { say } from '../mockup.js';
import { crumb } from '../data.js';
import { choice, more, field, points, cancel, togs, tog } from './_forms.js';

const A = (id, name, what, glyph, cat, about, port, mem, mb, license, folder = null) => ({ id, name, what, glyph, cat, about, port, mem, mb, license, folder });
/** folder: [what the app asks to see, which share fits, may it write] */
export const APPS = [
  A('immich', 'Immich', 'Фото с телефонов', 'photo', 'photo', 'Фото и видео с телефонов копируются сами. Поиск по людям и местам.', 2283, 4, 1900, 'AGPL-3.0', ['Фото, которые у вас уже есть', 'Фото', false]),
  A('nextcloud', 'Nextcloud', 'Файлы и календарь', 'folder', 'file', 'Файлы, календарь и контакты на всех ваших устройствах.', 8081, 2, 1400, 'AGPL-3.0'),
  A('paperless', 'Paperless', 'Документы', 'doc', 'photo', 'Сканы и письма находятся по любому слову из текста.', 8010, 1, 1300, 'GPL-3.0', ['Папка для новых сканов', 'Семья', true]),
  A('home-assistant', 'Home Assistant', 'Умный дом', 'home', 'home', 'Свет, датчики и розетки разных марок в одном месте.', 8123, 1, 620, 'Apache-2.0'),
  A('pi-hole', 'Pi-hole', 'Убирает рекламу', 'shield', 'home', 'Убирает рекламу на всех устройствах дома. Роутер нужно настроить один раз.', 8080, 0.25, 110, 'EUPL-1.2'),
  A('mealie', 'Mealie', 'Рецепты', 'utensils', 'home', 'Рецепты семьи и список покупок. Забирает рецепт по ссылке.', 9925, 0.5, 380, 'AGPL-3.0'),
  A('navidrome', 'Navidrome', 'Музыка', 'music', 'read', 'Ваша музыка на телефоне и в машине.', 4533, 0.5, 60, 'GPL-3.0', ['Папка с музыкой', '', false]),
  A('kavita', 'Kavita', 'Книги', 'book', 'read', 'Книги и комиксы с закладками на каждом устройстве.', 5000, 1, 290, 'GPL-3.0', ['Папка с книгами', 'Семья', false]),
  A('audiobookshelf', 'Audiobookshelf', 'Аудиокниги', 'headphones', 'read', 'Аудиокниги и подкасты, помнит место в каждой.', 13378, 0.5, 210, 'GPL-3.0', ['Папка с аудиокнигами', '', false]),
  A('freshrss', 'FreshRSS', 'Новости', 'rss', 'read', 'Новости сайтов, которые выбрали вы.', 8082, 0.25, 140, 'AGPL-3.0'),
  A('syncthing', 'Syncthing', 'Одинаковые папки', 'refresh', 'file', 'Держит папки на компьютерах и сервере одинаковыми.', 8384, 0.5, 70, 'MPL-2.0', ['Папка для синхронизации', 'Семья', true]),
  A('vaultwarden', 'Vaultwarden', 'Пароли', 'key', 'file', 'Хранит пароли семьи. Работает с приложениями Bitwarden.', 8222, 0.25, 90, 'AGPL-3.0'),
  A('qbittorrent', 'qBittorrent', 'Загрузки', 'download', 'file', 'Скачивает торренты прямо на сервер.', 8080, 1, 190, 'GPL-2.0', ['Папка для загрузок', 'Фильмы', true]),
  A('uptime-kuma', 'Uptime Kuma', 'Следит за сайтами', 'pulse', 'tool', 'Скажет, когда сайт или устройство перестало отвечать.', 3001, 0.25, 160, 'MIT'),
  A('forgejo', 'Forgejo', 'Код и проекты', 'terminal', 'tool', 'Свой дом для исходного кода.', 3002, 0.5, 180, 'GPL-3.0'),
];
const CATS = [['', 'Все'], ['photo', 'Фото и документы'], ['read', 'Музыка и книги'], ['home', 'Дом'], ['file', 'Файлы и пароли'], ['tool', 'Для мастера']];
export const app = (id) => APPS.find((x) => x.id === id);
export const gb = (v) => (v < 1 ? `${Math.round(v * 1024)} МБ` : `${String(v).replace('.', ',')} ГБ`);
export const size = (mb) => (mb < 1000 ? `${mb} МБ` : `${String(Math.round(mb / 100) / 10).replace('.', ',')} ГБ`);
const has = (h, id) => h.servers[0].containers.find((c) => c.id === id);
/** The port an app gets: the next free one, and who took the usual one. */
export function door(h, want, self = '') {
  const used = (p) => h.servers[0].containers.find((c) => c.port === p && c.id !== self); let port = want; while (used(port)) port += 1;
  return { port, by: used(want)?.name || '' };
}
const box = (h, x) => { const c = has(h, x.id); return `<li data-find="${esc(`${x.name} ${x.what} ${x.about}`.toLowerCase())}" data-cat="${x.cat}">${go(c ? `#container/${x.id}` : `#catalog/${x.id}`, `${withMark(art.container(x.glyph, c?.s || 'ok'), c?.s || 'ok')}<b>${x.name}</b><small>${c ? 'Уже стоит' : x.what}</small>`, 'crate')}</li>`; };
/** Six boxes for a window and for an empty page. */
export const few = (h, n = 6, to = (x) => `dialog:catalog/install/${x.id}`) => `<ul class="wall6">${APPS.filter((x) => !has(h, x.id)).slice(0, n).map((x) => `<li>${go(to(x), `${art.container(x.glyph)}<b>${x.name}</b><small>${x.what}</small>`, 'crate')}</li>`).join('')}</ul>`;

let cat = '', q = '';
const sift = (main) => {
  let n = 0; main.querySelectorAll('[data-find]').forEach((e) => { const on = (!cat || e.dataset.cat === cat) && e.dataset.find.includes(q); e.hidden = !on; n += on; });
  main.querySelector('.nothing').hidden = n > 0; main.querySelector('.own').hidden = !n && false;
};

export default {
  css: true,
  title: (c) => app(c.object)?.name || 'Каталог',
  crumbs: (c) => [crumb(c.home.servers[0]), ['Контейнеры', '#containers'], ...(app(c.object) ? [['Каталог', '#catalog']] : [])],
  node: () => 'containers',
  body({ home: h, object }) {
    const x = app(object);
    if (!x) {
      return `<section class="hero"><div class="words"><h1 class="t2">Каталог приложений</h1><p>Каждое работает у вас дома и бесплатно. Чужих папок приложение не видит, пока вы не разрешите.</p></div></section>
      <div class="bar2"><div class="chips" role="group" aria-label="Раздел">${CATS.map(([id, t]) => `<button class="chip" type="button" data-do="cat:${id}" aria-pressed="${id === cat}">${t}<span>${id ? APPS.filter((y) => y.cat === id).length : APPS.length}</span></button>`).join('')}</div>${seek('Найти приложение', 'data-app', q)}</div>
      <ul class="wall6 all">${APPS.map((y) => box(h, y)).join('')}<li class="own">${go('#build', `${art.box()}<b>Своё приложение</b><small>Образ или файл Compose</small>`, 'crate')}</li></ul>
      <p class="nothing mut" hidden role="status">В каталоге такого нет. Если у приложения есть образ или файл Compose, запустите его как своё.</p>`;
    }
    const c = has(h, x.id), d = door(h, x.port, x.id);
    return `<section class="one"><div class="pic">${withMark(art.container(x.glyph, c?.s || 'ok'), c?.s || 'ok')}</div><div class="words"><h1>${x.name}</h1><p class="lead">${x.about}</p><div class="go">${c ? btn('Открыть контейнер', `#container/${x.id}`, { c: 'main' }) : btn('Установить', `dialog:catalog/install/${x.id}`, { c: 'main' })}${btn('Настроить вручную', `#build/${x.id}`, { c: 'quiet' })}</div></div></section>
    <div class="cols">${section('Что ему будет видно', points([['check', 'Только своя папка с данными'], x.folder ? ['folder', `${x.folder[0]}: если разрешите${x.folder[1] ? `, подойдёт «${x.folder[1]}»` : ''}`] : ['close', 'Ваших папок не просит'], ['lock', 'Остальные папки и сама система закрыты']]))}
    ${section('Что понадобится', sheet([['Скачать', size(x.mb)], ['Память', `До ${gb(x.mem)}, свободно ${gb(Math.round((h.servers[0].mem[1] - h.servers[0].mem[0]) * 10) / 10)}`], ['Адрес', `${h.servers[0].ip}:${d.port}${d.by ? ` (${x.port} занял ${d.by})` : ''}`], ['Лицензия', `${x.license}, исходный код открыт`]]), { c: 'need' })}</div>`;
  },
  ready(main) { const i = main.querySelector('[data-app]'); if (!i) return; i.addEventListener('input', () => { q = i.value.trim().toLowerCase(); sift(main); }); sift(main); },
  on: {
    cat(id) { cat = id; const main = document.getElementById('main'); main.querySelectorAll('.chips .chip').forEach((b) => b.setAttribute('aria-pressed', String(b.dataset.do === `cat:${id}`))); sift(main); },
    /** The box appears at once and fills while the image comes. */
    put(id, b, { home: h, draw }) {
      const x = app(id), d = door(h, x.port), c = { kind: 'container', id, name: x.name, what: x.what, glyph: x.glyph, s: 'busy', word: 'Скачивается, 18 %', port: d.port, mem: 0, cpu: 0, data: 'Своя папка' };
      const task = { at: h.now, kind: 'container', name: x.name, what: 'Установка', who: 'Анна', s: 'busy', note: `Скачано ${size(Math.round(x.mb * .18))} из ${size(x.mb)}`, v: .18 };
      h.servers[0].containers.unshift(c); h.tasks.unshift(task); document.getElementById('win').close(); location.hash = `#container/${id}`; draw();
      setTimeout(() => { if (!h.servers[0].containers.includes(c)) return; Object.assign(c, { fresh: 1, s: 'ok', word: 'Работает', mem: .2, cpu: 1 }); Object.assign(task, { s: 'ok', note: 'Готово за 1 минуту' }); draw(); say(`${x.name} установлен`); }, 7000);
    },
  },
  dialogs: {
    install({ home: h, arg }) {
      const x = app(arg[0]), s = h.servers[0], d = door(h, x.port), p = s.pools[0];
      return { title: `Установить ${x.name}?`, c: 'w-app', body: `<div class="what">${art.container(x.glyph)}<div><p>${x.about}</p><p class="mut">Скачаем ${size(x.mb)}, около ${x.mb > 1000 ? 2 : 1} ${x.mb > 1000 ? 'минут' : 'минуты'}. Откроется по адресу ${s.ip}:${d.port}${d.by ? `: порт ${x.port} уже занял ${d.by}` : ''}.</p></div></div>
        ${x.folder ? togs(tog(x.folder[1] ? `Показать папку «${x.folder[1]}»` : 'Показать одну из ваших папок', x.folder[2] ? `${x.folder[0]}. Сможет добавлять файлы` : `${x.folder[0]}. Сможет только смотреть`, false, 'Папка будет видна приложению|Папка останется закрытой', { sign: obj('folder', 'ok', 'x24') })) : ''}
        ${more('Выбрать иначе', `${s.pools.length > 1 ? `<div class="fld"><p class="lab">Где хранить данные</p>${choice('pool', s.pools.map((y, i) => [y.name, i ? 'Один диск, без защиты от поломки' : 'Выдержит поломку одного диска', '', obj('pool', 'ok', 'x24')]))}</div>` : ''}<div class="pair">${field('Порт', d.port, { more: 'inputmode="numeric"' })}${field('Память, не больше', String(x.mem).replace('.', ','), { suffix: 'ГБ', more: 'inputmode="decimal"' })}</div>`)}`,
        bar: `${cancel()}${btn('Установить', `own:catalog/put/${x.id}`, { c: 'main' })}`, pool: p };
    },
  },
};
