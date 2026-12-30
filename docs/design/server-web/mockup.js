// SPDX-License-Identifier: MPL-2.0
// Mockup of the server's web page (SRV-034): made-up data, no API.
const icon = (n, c = '') => `<span class="i ${c}" style="--i:url(/design/icons/svg/${n}.svg)"></span>`;
const art = (n, k = 'poster') => `<img alt="" src="/clients/flutter/app/assets/demo-films/${n}-${k}.jpg">`;
const row = (left, title, text, ...right) => `<li class="r wrap">${left}<div class="g">${title}<p class="sm mut">${text}</p></div>${right.join('')}</li>`;
const code = (c) => `<div class="code"><span>${c}</span><button>Скопировать</button></div>`;
const btn = (t, c = '', i = '') => `<button class="${c}">${i ? icon(i, 's') : ''}${t}</button>`;
const more = `<button class="icon" aria-label="Ещё">${icon('more')}</button>`;

const NAV = [['library', 'movie', 'Медиатека'], ['folders', 'folder', 'Папки'], ['people', 'profiles', 'Люди'], ['devices', 'television', 'Устройства'], ['state', 'server', 'Состояние']];
const shell = (id, body) => `<div class="app"><nav class="nav" aria-label="Разделы">
  <div class="host"><img alt="" src="/server/web/icon.svg"><div><b>Гостиная</b><span class="lampline sm mut"><i class="lamp ok"></i>Работает</span></div></div>
  ${NAV.map(([k, i, t]) => `<a href="#${k}" ${k === id || (k === 'library' && id === 'unknown') ? 'aria-current="page"' : ''}>${icon(i)}<span>${t}</span>${k === 'folders' ? '<i class="lamp warn"></i>' : ''}</a>`).join('')}
  <a class="end" href="#first">${icon('profile')}<span>Анна</span>${icon('sign-out', 's')}</a></nav>
  <main class="main">${body}</main></div>`;
const top = (h, p, ...a) => `<header class="top"><div><h1>${h}</h1><p class="mut">${p}</p></div>${a.join('')}</header>`;
const tabs = (on) => `<div class="tabs">${[['library', 'Всё', '268'], ['f', 'Фильмы', '214'], ['s', 'Сериалы', '31'], ['m', 'Музыка', '23'], ['unknown', 'Не узнали', '4'], ['t', 'Корзина', '2']].map(([k, t, n]) => `<a href="#${k}" ${k === on ? 'aria-current="page"' : ''}>${t}<span class="num">${n}</span></a>`).join('')}</div>`;

const films = [['spring', 'Весна', '2019'], ['sintel', 'Синтел', '2010'], ['tears-of-steel', 'Слёзы стали', '2012'], ['cosmos-laundromat', 'Космическая прачечная', '2015'], ['big-buck-bunny', 'Большой Бак Банни', '2008'], ['coffee-run', 'Кофе на бегу', '2020'], ['caminandes', 'Каминандес', '3 серии']];
const wall = [...films.map(([f, t, y]) => `<li><div class="art">${art(f)}</div><b>${t}</b><span class="sm mut">${y}</span></li>`),
  ...['Карпаты, лето 2024', 'День рождения Ани', 'Первый снег'].map((t) => `<li><div class="art">${icon('movie')}</div><b>${t}</b><span class="sm mut">Свои видео</span></li>`)];

const PAGES = {
  library: () => shell('library', top('Медиатека', 'Смотреть — в приложении Kinolune. Здесь видно, что нашёл сервер.', `<label class="search">${icon('search', 's')}Поиск</label>`)
    + tabs('library') + `<div class="scan sm mut"><span>Смотрим в папке «Фильмы», новых: 37</span><div class="bar"><i class="w38"></i></div></div><ul class="wall">${wall.join('')}</ul>`),
  unknown: () => shell('unknown', top('Медиатека', 'Эти файлы играют, но сервер не понял, что это за фильм.') + tabs('unknown')
    + `<ul class="panel">${[['dvd_rip_final2.avi', '/home/anna/Films/старое', 'В имени нет названия'], ['Солярис.mkv', '/home/anna/Films', 'Подходят два фильма: 1972 и 2002 года'], ['VTS_01_1.VOB', '/mnt/disk2/dvd', 'Часть диска без остальных файлов'], ['S01E04.mkv', '/mnt/disk2/new', 'Есть номер серии, нет названия сериала']].map(([n, p, w]) => row(icon('movie'), n, `${w} · ${p}`, btn('Указать', '', 'edit'))).join('')}</ul>
    <p class="sm mut">Можно и переименовать файл: «Название (год)». Сервер заметит и попробует ещё раз.</p>`),
  folders: () => shell('folders', top('Папки', 'Сервер только читает эти папки. Новые файлы находит сам.', btn('Проверить сейчас', '', 'refresh'), btn('Добавить папку', 'primary', 'add'))
    + `<ul class="panel">${row(icon('movie'), 'Фильмы', '/home/anna/Films · 214 файлов · проверено 5 минут назад', '<span class="side sm mut kind">Фильмы и сериалы</span>', more)}
      ${row(icon('music'), 'Музыка', '/mnt/disk2/Music · 1 204 файла · проверено час назад', '<span class="side sm mut kind">Музыка</span>', more)}
      <li class="r wrap">${icon('lock')}<div class="g">Архив<p class="sm mut">/home/oleg/Video · нет доступа</p></div>${more}</li></ul>
      <section class="panel pad"><div class="lampline"><i class="lamp warn"></i><h2>Папка «Архив» закрыта для сервера</h2></div><p class="mut">Откройте её: выполните это в терминале на компьютере с сервером. Остальное закрытое останется закрытым.</p>${code('sudo setfacl -m u:10001:rx /home/oleg /home/oleg/Video')}<div>${btn('Проверить ещё раз')}</div></section>`),
  people: () => shell('people', top('Люди', 'У каждого своё имя и своё место в фильме.', btn('Добавить человека', 'primary', 'add'))
    + `<ul class="panel">${row('<span class="face">А</span>', 'Анна', 'Владелец, это вы', btn('Выйти', 'quiet only-phone'), more)}${row('<span class="face">О</span>', 'Олег', 'Смотрит сейчас: «Синтел»', more)}${row('<span class="face">М</span>', 'Мария', 'Была вчера', more)}</ul>`),
  devices: () => shell('devices', top('Устройства', 'Телефоны, телевизоры и компьютеры, которые входили на этот сервер.')
    + `<ul class="panel">${row(icon('television'), 'Телевизор в гостиной', 'Олег · Android TV · сейчас на связи', btn('Отключить', 'quiet'))}${row(icon('phone'), 'Телефон Анны', 'Анна · iPhone · 10 минут назад, вне дома', btn('Отключить', 'quiet'))}${row(icon('desktop'), 'Рабочий компьютер', 'Анна · Windows · 3 дня назад', btn('Отключить', 'quiet'))}</ul>
      <section class="panel pad"><h2>Подключить ещё одно</h2><div class="link"><div class="qr">${QR}</div><ol><li>Телефон: наведите камеру на код.</li><li>Телевизор или компьютер: откройте Kinolune, он найдёт сервер сам.</li><li>Войдите со своим именем и паролем.</li></ol></div></section>`),
  state: () => shell('state', top('Состояние', 'Работает 12 дней без перерыва.')
    + `<section class="now">${art('sintel', 'backdrop')}<div><p class="sm mut">Олег смотрит на телевизоре в гостиной</p><h2>Синтел</h2><div class="bar"><i class="w64"></i></div><p class="sm mut num">9:28 из 14:48 · видео перекодируется в 1080p видеокартой Intel</p></div></section>
    <div class="two"><section class="block"><div class="blockhead"><h2>Новая версия 0.2.0</h2><button class="quiet">Что нового</button></div><div class="panel pad"><p class="mut">Выполните это на компьютере с сервером. Медиатека и места в фильмах сохранятся.</p>${code('curl -fsSL https://kinolune.com/install.sh | sh -s -- --docker')}</div></section>
    <section class="block"><div class="blockhead"><h2>Сервер</h2></div><dl class="panel pad facts"><dt>Версия</dt><dd>0.1.4, Docker</dd><dt>Адрес</dt><dd class="num">192.168.1.23:8487</dd><dt>Вне дома</dt><dd>Через Kinolune+</dd><dt>Видеокарта</dt><dd>Intel, VA-API</dd></dl></section></div>
    <section class="block"><div class="blockhead"><h2>Журнал</h2><div>${btn('Скачать', 'quiet', 'download')}</div></div><div class="log"><time>19:42:09</time><span>stream: transcode started, file 412, 1080p, h264_vaapi</span><time>19:31:55</time><span class="w">scan: no permission to read /home/oleg/Video</span><time>19:31:54</time><span>scan: «Фильмы» finished, 37 new files</span><time>19:30:12</time><span>scan: «Фильмы» started</span><time>18:05:02</time><span>remote: device signed in through the relay</span></div><p class="sm mut">В скачанном файле нет паролей, ключей и кодов.</p></section>`),
  first: () => `<main class="first"><div class="host"><img alt="" src="/server/web/icon.svg"><div><b>Гостиная</b><span class="sm mut">Настройка сервера</span></div></div>
    <ul class="steps" aria-label="Шаг 2 из 3"><li class="on"></li><li class="on"></li><li></li></ul>
    <header class="top"><div><h1>Где лежат ваши фильмы?</h1><p class="mut">Kinolune сам разберётся, где что, и ничего в папке не изменит.</p></div></header>
    <section class="panel">${[['folder', 'Films', '214 видео внутри', 'Добавить'], ['folder', 'Music', '1 204 песни внутри', 'Добавить'], ['folder', 'Документы', 'Видео нет', ''], ['lock', 'oleg', 'Закрыта для сервера', '']].map(([i, n, t, a]) => `<div class="r">${icon(i)}<div class="g">${n}<p class="sm mut">${t}</p></div>${a ? btn(a) : icon('chevron-right', 's')}</div>`).join('')}</section>
    <p class="sm mut">Домашняя папка Анны, /home/anna. ${'<a href="#first" class="mut">Показать другие места</a>'}</p>
    <div class="foot">${btn('Продолжить', 'primary')}${btn('Позже', 'quiet')}</div></main>`,
  done: () => `<main class="first"><div class="host"><img alt="" src="/server/web/icon.svg"><div><b>Гостиная</b><span class="sm mut">Настройка сервера</span></div></div>
    <ul class="steps" aria-label="Шаг 3 из 3"><li class="on"></li><li class="on"></li><li class="on"></li></ul>
    <header class="top"><div><h1>Подключите телефон и телевизор</h1><p class="mut">Фильмы тем временем находятся сами: уже 37.</p></div></header>
    <div class="film">${films.slice(0, 6).map(([f]) => `<div class="art">${art(f)}</div>`).join('')}</div>
    <section class="panel pad"><div class="link"><div class="qr">${QR}</div><ol><li>Телефон: наведите камеру на код.</li><li>Телевизор или компьютер: откройте Kinolune, он найдёт сервер сам.</li><li>Войдите как Анна со своим паролем.</li></ol></div></section>
    <div class="lampline mut"><i class="lamp warn"></i>Ждём первое устройство</div>
    <div class="foot">${btn('Готово', 'primary')}</div></main>`,
};
// Not a real code: a pattern that looks like one.
const QR = (() => { let s = 7, d = ''; const eye = (x, y) => [[0, 0], [14, 0], [0, 14]].some(([a, b]) => x >= a && x < a + 7 && y >= b && y < b + 7);
  for (let y = 0; y < 21; y++) for (let x = 0; x < 21; x++) { s = (s * 1103515245 + 12345) % 2147483648; if (!eye(x, y) && s % 100 < 48) d += `M${x} ${y}h1v1h-1z`; }
  for (const [a, b] of [[0, 0], [14, 0], [0, 14]]) d += `M${a} ${b}h7v7h-7zM${a + 1} ${b + 1}v5h5v-5zM${a + 2} ${b + 2}h3v3h-3z`;
  return `<svg viewBox="0 0 21 21" fill="#08080a" fill-rule="evenodd" shape-rendering="crispEdges"><path d="${d}"/></svg>`; })();
const draw = () => { document.body.innerHTML = (PAGES[location.hash.slice(1)] ?? PAGES.library)(); };
addEventListener('hashchange', draw);
draw();
