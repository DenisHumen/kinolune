// SPDX-License-Identifier: MPL-2.0
// The first start (DIST-052): #setup, #setup/disks, films, device, done. At the right the server is put together step by step.
import { icon, obj, art, btn, tb, FILM } from '../kit.js';
import { field, points, togs, tog, checkAll } from './_forms.js';
import { usable, ways, choice as way } from './_storage.js';
import { UPDATE_AT } from '../data.js';
import { choice } from './_forms.js';

/** The four disks it found and what was chosen for them. */
const FOUND = [4, 4, 4, 4].map((size) => ({ size })), ui = { guard: 1 };

const STEPS = [['', 'Вход'], ['disks', 'Диски'], ['films', 'Фильмы'], ['device', 'Устройство']], N = ['', 'disks', 'films', 'device', 'done'];
const disk = (l, s, used) => `<span class="bay">${art.disk({ used, s, label: l })}</span>`;
/** What the server already has after each step. */
const rig = (n, none) => `<div class="rig edge" aria-hidden="true"><header>${obj('server', 'ok', 'x24')}<b>kinolune</b><span>192.168.1.20</span></header><div class="row">${none ? [1, 2, 3, 4].map(() => `<span class="bay">${art.slot()}</span>`).join('') : `<div class="${n > 1 ? 'niche' : 'loose'}"><div class="row">${[1, 2, 3, 4].map((i) => disk(i, n ? 'ok' : 'off', n > 2 ? .22 : 0)).join('')}</div>${n > 1 ? `<p class="cap"><b>media</b><span data-room>${tb(usable(FOUND, ui.guard))}</span></p>` : ''}</div>`}</div>
  <div class="row two2">${n > 2 ? `<span class="fo">${art.folder(['sintel', 'big-buck-bunny', 'spring'], 'movie')}<b>Фильмы</b></span>` : `<span class="fo wait">${art.folder([], 'movie', 'off')}</span>`}${n > 3 ? `<ul class="mini">${['sintel', 'cosmos-laundromat', 'big-buck-bunny', 'spring'].map((f) => `<li><img src="${FILM}${f}-poster.jpg" alt="" width="240" height="360"></li>`).join('')}</ul>` : ''}</div></div>`;
const V = {
  '': () => ['Кто здесь хозяин?', 'Так вы будете входить в управление. Остальных в семье добавите потом.', `${field('Имя', 'Анна', { more: 'autocomplete="username" autofocus' })}${field('Пароль', '', { type: 'password', hint: 'От 10 знаков. Подойдёт фраза из нескольких слов', more: 'autocomplete="new-password"' })}<p class="mut">Пароль хранится только на сервере. Запишите его: восстановить по почте нельзя.</p>`, 'Дальше', '#setup/disks'],
  disks: (none) => (none ? ['Дисков пока нет', 'Выключите сервер, вставьте диски и включите снова. Мы продолжим с этого места.', points([['hard-drive', 'Подойдут любые, лучше одинаковые и от 2 штук'], ['shield', 'С двумя дисками файлы переживут поломку одного']]), 'Проверить ещё раз', '#setup/disks']
    : ['Нашли 4 диска. Как их использовать?', 'Потом это можно изменить.', `<ul class="picks">${ways(FOUND).map(([v, t, note]) => way({ name: 'g', value: v, title: t, note, on: v === ui.guard, end: v === 1 ? '<small class="b-end">Советуем</small>' : '' })).join('')}</ul><p class="warnline">${obj('disk', 'warn', 'x24')}<span>На диске 4 есть файлы с прошлого компьютера. Они пропадут. <button class="ln" type="button" data-do="dialog:setup/found">Посмотреть их</button></span></p>`, 'Собрать хранилище', 'dialog:setup/erase']),
  films: () => ['Где ваши фильмы?', 'Названия, обложки и описания сервер найдёт сам.', choice('f', [['На этом компьютере', 'Перетащите файлы после настройки, папка уже готова', '', icon('upload')], ['На другом компьютере или NAS', 'Найдём его в сети и скопируем', '', icon('server')], ['На диске USB', 'Вставьте его в сервер', '', icon('usb')], ['Фильмов пока нет', 'Добавите, когда появятся', '', icon('clock')]]), 'Дальше', '#setup/device'],
  device: () => ['Смотрите с телефона и телевизора', 'Установите Kinolune, выберите «Добавить сервер» и наведите камеру.', `<div class="bigqr">${art.qr()}<div><b>Без камеры</b><p class="mut">В приложении выберите kinolune или введите адрес и код</p><p class="pin"><span>192.168.1.20</span><b>418 205</b></p></div></div><p class="wait" role="status">${icon('clock')}Ждём устройство, код живёт 9 минут. Подключить можно и потом</p>`, 'Дальше', '#setup/done'],
  done: () => ['Сервер готов', 'Хранилище собрано, папка «Фильмы» ждёт файлы, телефон Анны подключён.', togs(tog('Обновляться самому ночью', `В ${UPDATE_AT}, если никто не смотрит`, true), tog('Сообщать о поломках на телефон', 'Диски, копии, место', true)), 'Открыть дом', '#home'],
};
export default {
  css: true,
  title: () => 'Первый запуск', crumbs: () => [], node: () => '',
  body({ object, tab }) {
    const n = Math.max(0, N.indexOf(object)), none = object === 'disks' && tab === 'none', [t, lead, form, yes, to] = V[N[n]](none);
    return `<div class="setup"><div class="lft"><header><img src="../../../distro/admin/internal/webui/static/icon.svg" alt="" width="32" height="32"><b>Kinolune OS</b></header>
      <form novalidate>${n < 4 ? `<ol class="dots" aria-label="Шаги">${STEPS.map(([, s], i) => `<li class="${i < n ? 'done' : i === n ? 'now' : ''}" ${i === n ? 'aria-current="step"' : ''}>${i < n ? icon('check') : ''}<span>${s}</span></li>`).join('')}</ol>` : ''}<h1 class="t2">${t}</h1><p class="lead">${lead}</p><div class="fields">${form}</div>
      <div class="go">${btn(yes, n ? to : 'enter:', { c: 'main' })}${n && n < 4 ? btn('Назад', n > 1 ? `#setup/${N[n - 1]}` : '#setup') : ''}</div></form>
      <footer>${n === 0 ? btn('Вернуть настройки из файла', 'dialog:setup/restore', { c: 'quiet small' }) : n < 4 ? btn('Продолжить позже', '#home', { c: 'quiet small' }) : ''}</footer></div><div class="rgt">${rig(n, none)}</div></div>`;
  },
  ready(main) { main.classList.add('alone'); main.querySelector('form').addEventListener('submit', (e) => { e.preventDefault(); main.querySelector('.go .main').click(); }); main.querySelectorAll('[name=g]').forEach((i) => { i.onchange = () => { ui.guard = +i.value; }; }); },
  on: { enter() { const [a, b] = document.querySelectorAll('.fields input'); if (checkAll([[a, (v) => (v ? '' : 'Введите имя')], [b, (v) => (!v ? 'Придумайте пароль' : v.length < 10 ? `Слишком короткий: ещё ${10 - v.length}` : '')]])) location.hash = '#setup/disks'; } },
  dialogs: {
    found: () => ({ title: 'Что лежит на диске 4', body: `<ul class="facts"><li>${icon('folder')}<span><b>Фото 2014-2019</b><small>31 ГБ, 8 204 файла</small></span></li><li>${icon('folder')}<span><b>Documents</b><small>1,2 ГБ, 640 файлов</small></span></li></ul><p class="mut">Нужны эти файлы? Уберите диск из хранилища: соберём его из трёх, а с этого скопируете позже.</p>`, bar: btn('Не трогать этот диск', 'say:Диск 4 останется как есть, хранилище будет из трёх') + btn('Файлы не нужны', 'close:', { c: 'main' }) }),
    erase: () => ({ title: 'Стереть 4 диска и собрать хранилище?', c: 'grave', body: `${points([['hard-drive', 'Всё, что сейчас на дисках, пропадёт навсегда'], ['folder', 'На диске 4 есть 32 ГБ фото и документов'], ['clock', 'Займёт около минуты']])}`, bar: btn('Отмена', 'close:', { more: 'autofocus' }) + btn('Стереть и собрать', '#setup/films', { c: 'danger' }) }),
    restore: () => ({ title: 'Вернуть настройки из файла', body: `<div class="into"><div class="pic">${icon('doc')}</div><p>Перетащите сюда файл настроек с прошлого сервера.</p>${btn('Выбрать файл', 'say:Читаем файл настроек', { c: 'main' })}</div><p class="mut">Вернутся люди, папки и приложения. Хранилища с файлами подключатся сами, если диски на месте.</p>`, bar: btn('Закрыть', 'close:') }),
  },
};
