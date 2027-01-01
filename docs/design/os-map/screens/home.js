// SPDX-License-Identifier: MPL-2.0
// The first page, "Датацентр": what is wrong in one phrase, the open server, the posters, what people come to do.
import { icon, obj, art, btn, go, caseOf, strip, table, nameCell, say, poster, lamp, seeAll, ofSize, tb, KIND } from '../kit.js';
import { addresses } from './_storage.js';
import { drop } from './_upload.js';
import { homeTabs } from './datacenter.js';
import { all, problems, find, diskRef, upper, many as several } from '../data.js';
import { todo } from '../actions.js';

function phrase(h) {
  const [p, ...rest] = problems(h), s = h.servers[0], w = s.pools.find((x) => x.swap);
  if (h.set === 'new' && h.library.count) return { title: 'Осталось подключить телефон', text: 'Фильмы уже в медиатеке. Подключите телефон или телевизор, и можно смотреть.', main: btn('Подключить устройство', 'dialog:home/connect', { c: 'main', icon: 'qr-code' }), rest: [] };
  if (h.set === 'new') return { title: 'Осталось добавить фильмы', text: 'Хранилище и папка «Фильмы» готовы. Добавьте файлы отсюда или откройте папку на своём компьютере.', main: btn('Добавить фильмы', 'dialog:home/films', { c: 'main' }), rest: [] };
  if (w) return { title: `Диск заменяется, ${Math.round(w.swap.v * 100)} %`, text: `${upper(diskRef(w.swap.old))} отдаёт файлы новому. Осталось около 5 часов, всё это время файлы доступны.`, main: btn('Посмотреть хранилище', `#pool/${w.id}`, { c: 'main' }), rest: [p, ...rest].filter(Boolean) };
  if (!p) return { title: 'Дома всё в порядке', text: `Файлы проверены вчера, резервная копия сделана сегодня в 04:10.`, main: btn('Добавить фильмы', 'dialog:home/films', { c: 'main' }), rest: [] };
  if (p.o.kind === 'disk') return { title: 'Один диск пора заменить, файлы целы', text: `${p.title}. У каждого файла есть вторая копия. ${p.free ? `Новый диск уже ${p.free.bay ? `стоит в отсеке ${p.free.bay}` : 'стоит в сервере'}.` : 'Купите диск от 4 ТБ.'}`, main: btn(p.act, p.go, { c: 'main' }), quiet: btn('Посмотреть хранилище', `#pool/${p.pool.id}`, { c: 'quiet' }), rest };
  return { title: p.title, text: p.text, main: btn(p.act, p.go, { c: 'main' }), rest };
}
const steps = (h) => [['check', 'Диски собраны в хранилище'], ['check', 'Папка «Фильмы» создана'], [h.library.count ? 'check' : '', h.library.count ? 'Фильмы добавлены' : 'Добавить фильмы'], ['', 'Подключить телефон или телевизор']];

const what = { pool: (o) => ofSize(o), disk: (o) => `${tb(o.size)}, ${o.temp} °C`, share: (o) => tb(o.size), container: (o) => (o.s === 'ok' ? `${String(o.mem).replace('.', ',')} ГБ памяти` : ''), server: (o) => `Процессор ${o.cpu} %`, person: () => '' };
const num = (o) => ({ pool: o.used * 1000, disk: o.size * 1000, share: o.size * 1000, container: o.mem, server: o.cpu }[o.kind] ?? -1);
const note = { pool: (o) => o.guard, disk: (o) => `${o.model}, ${o.sn}`, share: (o) => o.files, container: (o) => o.what, server: (o) => o.ip, person: (o) => o.folders };
const one = (o) => { const b = (t, d) => btn(t, d, { c: 'small' }); if (o.kind === 'disk' && o.s === 'warn') return b('Заменить', `dialog:pool/swap/${o.pool}`); if (o.kind === 'container') return o.s === 'bad' ? b('Дать 1 ГБ и запустить', `fix:${o.id}`) : o.s === 'off' ? b('Запустить', `power:on/${o.id}`) : ''; if (o.kind === 'share') return b('Файлы', `#share/${o.id}/files`); return ''; };
const is = (k) => (o) => o.kind === k;

export default {
  title: () => 'Датацентр',
  node: () => 'home',
  body({ home: h, state }) {
    const lost = state === 'error', f = lost ? { title: 'Не удалось прочитать диски', text: `Файлы на месте: сервер их не менял. Ниже данные на ${h.lastSeen}, остальные страницы работают.`, main: btn('Повторить', 'again:', { c: 'main', icon: 'refresh' }), quiet: btn('Открыть службы', '#system/services', { c: 'quiet' }), rest: [] } : phrase(h), many = several(h), first = h.set === 'new', bare = !h.films.length;
    return `${first ? '' : homeTabs(h, '#home')}<section class="hero"><div class="words"><h1>${f.title}</h1><p>${f.text}</p>${f.rest.filter((p) => p.night).map((p) => `<p class="only-phone night">${p.title}, ${btn(p.act.toLowerCase(), p.go, { c: 'ln' })}</p>`).join('')}</div><div class="go">${f.main}${f.quiet || ''}</div></section>
    ${f.rest.length ? `<ul class="also" aria-label="Ещё">${f.rest.slice(0, 2).map((p) => `<li class="${p.night ? 'soft' : ''}">${obj(p.sign, p.s, 'x24')}<p><b>${p.title}:</b> ${p.text[0].toLowerCase()}${p.text.slice(1)}</p>${btn(p.act, p.go, { c: 'small' })}</li>`).join('')}${f.rest.length > 2 ? `<li><button class="ln" type="button" data-do="bell:">Ещё ${f.rest.length - 2}</button></li>` : ''}</ul>` : ''}
    ${first ? `<ol class="steps" aria-label="Первый запуск">${steps(h).map(([i, t]) => `<li class="${i ? 'done' : ''}">${i ? icon('check') : '<i></i>'}${t}<span class="vh">${i ? ', готово' : ', осталось'}</span></li>`).join('')}</ol>` : ''}
    ${many ? h.servers.map(strip).join('') : caseOf(h.servers[0], lost ? h.lastSeen : '')}
    <div class="two"><section class="films">${lamp(h.films)}<div class="hd"><h2>${bare ? 'Здесь появятся ваши фильмы' : 'Новое в медиатеке'}</h2>${bare ? '' : seeAll(`Вся, ${h.library.count}`, '#library')}</div>${bare ? `<button class="drop" type="button" data-do="upload:films" aria-label="Добавить фильмы">${'<i></i>'.repeat(6)}<span>${icon('upload')}<span class="drag">Перетащите файлы сюда</span><span class="only-phone">Выберите файлы</span></span></button>` : `<ul class="posters">${h.films.map(poster).join('')}</ul>`}</section>
    <section class="todo"><div class="hd"><h2>Что сделать</h2></div><ul>${todo(h).map((x) => `<li>${go(x.do, `${obj(x.sign, 'ok', 'x24')}<span><b>${x.name}</b><small>${x.hint}</small></span>${icon('chevron-right')}`, 'row')}</li>`).join('')}</ul></section></div>
    <section class="whole"><div class="hd"><h2>Всё в доме</h2></div>${table({ id: 'all', label: 'Всё в доме', rows: all(h), one, select: true,
      filters: [{ id: 'all', name: 'Всё' }, { id: 'bad', name: 'Требуют внимания', test: (o) => o.kind !== 'pool' && (o.s === 'bad' || o.s === 'warn') }, { id: 'pool', name: 'Хранилища', test: is('pool') }, { id: 'disk', name: 'Диски', test: is('disk') }, { id: 'share', name: 'Папки', test: is('share') }, { id: 'container', name: 'Контейнеры', test: is('container') }, { id: 'person', name: 'Люди', test: is('person') }],
      cols: [{ id: 'name', name: 'Название', cell: (o) => nameCell(o, note[o.kind](o)), by: (o) => (o.kind === 'disk' ? `я${o.bay}` : o.name) }, { id: 'kind', name: 'Вид', opt: 1, cell: (o) => KIND[o.kind], by: (o) => KIND[o.kind] }, { id: 'state', name: 'Состояние', state: 1, cell: (o) => say(o.kind === 'person' ? 'ok' : o.s || 'ok', o.word), by: (o) => ({ bad: 0, warn: 1, busy: 2, off: 3 }[o.s] ?? 4) }, { id: 'size', name: 'Занимает', num: 1, opt: 1, cell: (o) => what[o.kind](o), by: num }] })}</section>`;
  },
  ready(main) {
    const d = main.querySelector('.drop'); if (d) drop(d, 'films');
  },
  dialogs: {
    connect: ({ home: h }) => ({ title: 'Подключить устройство', body: `<div class="qrs">${art.qr()}<ol class="how"><li>Откройте Kinolune на телефоне или телевизоре</li><li>Выберите «Добавить сервер»</li><li>Наведите камеру на код</li></ol></div><p class="mut">Без камеры: в приложении выберите сервер <b>kinolune</b> или введите адрес <b>${h.servers[0].ip}</b></p>`, bar: btn('Готово', 'close:', { c: 'main' }) }),
    films: ({ home: h }) => ({ title: 'Добавить фильмы', body: `<div class="into"><div class="pic">${art.folder(h.library.count ? ['sintel', 'big-buck-bunny', 'spring'] : [], 'movie')}</div><p><span class="drag">Перетащите файлы сюда.</span><span class="only-phone">Выберите видео на телефоне.</span> Названия и обложки сервер найдёт сам.</p>${btn('Выбрать файлы', 'upload:films', { c: 'main', icon: 'upload' })}</div><p class="mut">Много файлов удобнее копировать через папку сервера. Откройте её на своём компьютере:</p>${addresses(h.servers[0], 'Фильмы')}`, bar: btn('Закрыть', 'close:'), ready: (w) => drop(w.querySelector('.into'), 'films') }),
    rename: ({ home: h }) => ({ title: 'Как назвать дом?', body: `<label class="field"><span>Имя видно в приложении и на этой странице</span><input type="text" value="${h.name}" autocomplete="off" autofocus></label>`, bar: btn('Отмена', 'close:') + btn('Сохранить', 'say:Имя сохранено', { c: 'main' }) }),
  },
};
