// SPDX-License-Identifier: MPL-2.0
// The network: how the home is joined, which doors are open and to whom. Tabs: doors, details.
import { icon, obj, art, btn, withMark, page, section, facts, sheet, say as word } from '../kit.js';
import { find, crumb, DOORS, openDoors } from '../data.js';
import { choice, field, points, cancel, tog } from './_forms.js';

const way = (h, cut = '') => `<ol class="way4">${[[art.globe(), 'Интернет', cut === 'net' ? 'Не отвечает' : '300 Мбит/с'], [art.router(), 'Роутер', '192.168.1.1'], [art.server(), h.servers[0].name, h.servers[0].ip]].map(([p, n, t], i) => `<li class="${i ? '' : 'net'}${cut && !i ? ' cut' : ''}"><span class="pic">${p}</span><b>${n}</b><small>${t}</small></li>`).join(`<li class="wire" aria-hidden="true"></li>`)}</ol>`;

const TABS = {
  '': (h) => `${section('Как идёт связь', way(h))}${section('Подключение', facts([
    ['server', 'Кабель', 'Подключён, 1 Гбит/с', btn('Проверить', 'dialog:network/test', { c: 'small', more: 'aria-label="Проверить связь"' })],
    ['wifi', 'Wi-Fi', 'Выключен. Для фильмов кабель надёжнее', btn('Подключить', 'dialog:network/wifi', { c: 'small' })],
    ['globe', 'Адрес', `${h.servers[0].ip}. Даёт роутер, может поменяться`, btn('Закрепить', 'dialog:network/address', { c: 'small' })],
    ['edit', 'Имя в сети', 'kinolune.local, открывается в любом браузере дома', btn('Изменить', 'dialog:network/name', { c: 'small' })]]))}
    ${section('Вне дома', facts([['lock', 'Снаружи никто не войдёт', 'Смотреть фильмы и открывать папки в дороге можно с Kinolune+', btn('Включить', 'dialog:network/away', { c: 'small' })]]))}`,
  doors: (h) => `<p class="mut">Всё это видно только из вашей домашней сети. Из интернета закрыто всё.</p><ul class="togs">${DOORS.map(([, n, sign, port, who, on, must]) => tog(n, `${who}. ${port === 'kinolune.local' ? 'Адрес' : port.includes(',') ? 'Порты' : 'Порт'} ${port}`, on, `${n}: открыто дома|${n}: закрыто`, { sign: obj(sign, 'ok', 'x24'), off: must ? `Закрыть нельзя: вы потеряете управление. Адрес ${port}` : '' })).join('')}</ul>`,
  details: (h) => sheet([['Адрес и маска', `<code>${h.servers[0].ip}/24</code>`, 1], ['Шлюз', '<code>192.168.1.1</code>', 1], ['DNS', '<code>192.168.1.1</code>'], ['IPv6', 'Есть, только внутри дома'], ['Сетевая карта', 'Intel I226-V, 2,5 Гбит/с, работает на 1'], ['Физический адрес', '<code>02:00:00:1a:2b:3c</code>', 1], ['Передано за сутки', '48 ГБ отдано, 3,2 ГБ получено'], ['Брандмауэр', 'Включён, зона «Дом»'], ['Сеть приложений', '<code>10.89.0.0/16</code>, отдельно от домашней']]),
};

export default {
  css: true,
  title: () => 'Сеть', crumbs: (c) => [crumb(c.home.servers[0])], node: () => 'network',
  body({ home: h, object, state }) {
    const o = find(h, 'network');
    if (state === 'error') return page(h, { o, art: withMark(art.router(), 'bad'), state: word('bad', 'Интернета нет'), text: 'Дома всё работает: фильмы, папки и приложения открываются как обычно. Не придут только обновления и новые обложки.', main: btn('Проверить связь', 'dialog:network/test', { c: 'main' }), body: section('Где обрыв', way(h, 'net')) + section('Что проверить', points([['server', 'Сервер и роутер видят друг друга, кабель исправен'], ['globe', 'Перезагрузите роутер: он не получает интернет от провайдера'], ['clock', 'Не помогло за 10 минут, позвоните провайдеру']])) });
    const tab = TABS[object] ? object : '';
    return page(h, { o, tab, art: art.router(), state: word('ok', 'Дома и интернет есть'), text: h.servers[0].watching[0] ? `Сейчас подключено ${h.servers[0].watching[0]} устройств.` : 'Устройств пока нет.', main: btn('Подключить устройство', 'dialog:home/connect', { c: 'main', icon: 'qr-code' }), tabs: [['', 'Обзор'], ['doors', 'Что открыто', openDoors], ['details', 'Подробности']], body: TABS[tab](h) });
  },
  dialogs: {
    address: ({ home: h }) => ({ title: 'Адрес сервера', body: `${choice('a', [['Закрепить нынешний', `${h.servers[0].ip} останется навсегда. Подходит почти всем`], ['Пусть решает роутер', 'Адрес может поменяться после перезагрузки'], ['Указать свой', 'Если знаете устройство своей сети']])}<div class="own pair" hidden>${field('Адрес', h.servers[0].ip, { more: 'inputmode="decimal"' })}${field('Шлюз', '192.168.1.1', { more: 'inputmode="decimal"' })}</div><p class="mut back1" hidden>Не откроется страница по новому адресу за минуту, сервер сам вернёт прежний.</p>`, bar: cancel() + btn('Закрепить', 'say:Адрес закреплён', { c: 'main', more: 'data-go' }), ready(w) { const put = () => { const own = w.querySelector('.own'), v = w.querySelector('[name=a]:checked').value, same = v === '0' || (v === '2' && own.querySelector('input').value.trim() === h.servers[0].ip), yes = w.querySelector('[data-go]'); own.hidden = v !== '2'; w.querySelector('.back1').hidden = same; yes.dataset.do = same ? 'say:Адрес закреплён' : 'dialog:network/keep'; yes.querySelector('span').textContent = same ? 'Закрепить' : 'Сменить'; }; w.querySelector('.in').oninput = put; put(); } }),
    keep: ({ home: h }) => ({ title: 'Страница открылась?', c: 'grave', body: `<p>Сервер сменил адрес. Если вы это видите, всё получилось.</p><p class="wait" role="status"><svg class="ring" viewBox="0 0 36 36" aria-hidden="true"><circle cx="18" cy="18" r="15"/><circle class="v" cx="18" cy="18" r="15" pathLength="100" stroke-dasharray="78 100" transform="rotate(-90 18 18)"/></svg>Через 47 секунд вернём прежний адрес</p>`, bar: btn('Вернуть прежний', 'say:Прежний адрес вернулся') + btn('Оставить', 'say:Новый адрес сохранён', { c: 'main' }) }),
    name: () => ({ title: 'Имя в сети', body: `${field('Имя', 'kinolune', { suffix: '.local', hint: 'Латинские буквы, цифры и дефис', more: 'autofocus' })}<p class="mut">Папки и закладки со старым именем придётся открыть заново. Приложение Kinolune найдёт сервер само.</p>`, bar: cancel() + btn('Сохранить', 'say:Имя изменено', { c: 'main' }) }),
    wifi: () => ({ title: 'Подключить Wi-Fi', body: `${choice('w', [['Дом', 'Сильный сигнал, 5 ГГц', '', icon('wifi')], ['Дом-2G', 'Слабый сигнал, фильмы 4K могут прерываться', '', icon('wifi')]])}${field('Пароль от Wi-Fi', '', { type: 'password' })}<p class="mut">Кабель останется главным: Wi-Fi включится, если его вынуть.</p>`, bar: cancel() + btn('Подключить', 'say:Wi-Fi «Дом» подключён', { c: 'main' }) }),
    away: () => ({ title: 'Доступ вне дома', body: `${points([['movie', 'Фильмы и музыка в дороге, с телефона или ноутбука'], ['folder', 'Общие папки с любого места'], ['notification', 'Мгновенные уведомления на телефон'], ['lock', 'Роутер настраивать не нужно, порты наружу не открываются']])}<p class="mut">Это часть подписки Kinolune+: связь держит наш сервер, и он стоит денег. Всё домашнее остаётся бесплатным и работает без неё.</p>`, bar: btn('Не сейчас', 'close:') + btn('Посмотреть Kinolune+', 'say:Открываем страницу Kinolune+', { c: 'main' }) }),
    test: () => ({ title: 'Связь в порядке', body: facts([['server', 'До роутера', 'Меньше 1 мс, 940 Мбит/с', icon('check')], ['globe', 'До интернета', '14 мс, 300 Мбит/с', icon('check')], ['search', 'Имена сайтов', 'Находятся', icon('check')], ['television', 'Запас для фильмов', 'Хватит на 9 потоков 4K одновременно', icon('check')]]), bar: btn('Проверить ещё раз', 'dialog:network/test', { c: 'quiet' }) + btn('Готово', 'close:', { c: 'main' }) }),
  },
};
