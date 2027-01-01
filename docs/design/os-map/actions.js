// SPDX-License-Identifier: MPL-2.0
// The one list of actions. The panel at the right, the "…" of a row, the right click, Ctrl K and the sheet of a
// phone all show this list, in this order, in these words.
//   actions(home, object) -> [[action]]: groups, drawn with a line between them
//   action: { id, icon, name, hint, do, danger?, off?, many? }
//     do      what a click does: '#pool/media' | 'dialog:<screen>/<name>/<id>' | 'say:<text>' | any handler of mockup.js
//     danger  red words, always last        off   why it is not possible now: shown instead of the hint
//     many    also works for several selected rows; the text is the name for several
import { find, tb, nameOf, diskRef, upper, serverBy, many, openDoors, NEXT } from './data.js';

const a = (id, icon, name, hint, go, more = {}) => ({ id, icon, name, hint, do: go, ...more });
const said = (text) => `say:${text}`;

const LIST = {
  datacenter: (h) => [
    [a('server', 'server', 'Добавить сервер', 'Второй сервер в этом же доме', 'dialog:home/server'), a('person', 'profiles', 'Добавить человека', 'Один вход в систему и медиатеку', 'dialog:people/add')],
    [a('rename', 'edit', 'Переименовать дом', `Сейчас: ${h.name}`, 'dialog:home/rename')],
  ],
  server: (h, s) => (s.s !== 'ok' ? [
    [s.s === 'off' ? a('wake', 'power', 'Включить по сети', 'Сигнал по кабелю, около минуты', `wake:${s.id}`) : a('wait', 'clock', 'Включается', '', '', { off: 'Около минуты' }), a('open', 'server', 'Открыть', `${s.ip}, ${s.word.toLowerCase()}`, `#server/${s.id}`)],
    [a('forget', 'delete', 'Убрать из дома', 'Файлы на нём останутся', `confirm:forget/server/${s.id}`, { danger: 1 })],
  ] : [
    [a('open', 'server', 'Открыть', `${s.ip}, версия ${s.version}`, `#server/${s.id}`), a('device', 'qr-code', 'Подключить устройство', 'Телефон, телевизор, компьютер', 'dialog:home/connect')],
    [a('pool', 'hard-drive', 'Создать хранилище', s.free.length ? `Свободно: ${tb(s.free[0].size)}` : '', `dialog:pools/create/${s.id}`, s.free.length ? {} : { off: 'Нет свободных дисков' }), a('app', 'download', 'Установить приложение', 'Из каталога или своё', 'dialog:containers/install')],
    [a('bays', 'hard-drive', s.pools[0]?.disks[0]?.bay ? 'Изменить номера отсеков' : 'Подписать отсеки', 'Чтобы найти нужный диск в корпусе', `dialog:server/bays/${s.id}`), a('update', 'download', 'Обновить систему', h.update ? `Вышла ${h.update.to}` : 'Стоит последняя версия', h.servers[0] === s ? '#system/updates' : `#server/${s.id}/updates`)],
    [a('restart', 'refresh', 'Перезагрузить', 'Около 2 минут', `confirm:restart/server/${s.id}`), a('power', 'power', 'Выключить', 'Фильмы и приложения остановятся', `confirm:poweroff/server/${s.id}`, { danger: 1 })],
  ]),
  pool: (h, p) => {
    const s = h.servers.find((x) => x.id === p.server), weak = p.disks.find((d) => d.s === 'warn' || d.s === 'bad');
    return [
      [...(weak ? [a('swap', 'swap', `Заменить ${diskRef(weak)}`, 'Файлы останутся доступны', `dialog:pool/swap/${p.id}`)] : []),
        a('add', 'add', 'Добавить диск', s.free.length ? `Свободен диск на ${tb(s.free[0].size)}` : '', `dialog:pool/add/${p.id}`, s.free.length ? {} : { off: 'Нет свободных дисков' }), a('guard', 'shield', 'Изменить защиту', p.disks.length > 1 ? 'Сейчас: поломка одного диска' : 'Сейчас: защиты нет', `dialog:pool/guard/${p.id}`)],
      [a('share', 'folder', 'Создать общую папку', 'Для телефона и компьютера', `dialog:shares/create/${p.id}`), a('films', 'movie', 'Добавить фильмы', 'С компьютера или телефона', 'dialog:home/films'), a('back', 'history', 'Вернуть прошлую версию', h.set === 'new' ? 'Появятся после первых файлов' : 'Есть за последние 30 дней', `#pool/${p.id}/versions`)],
      [a('check', 'shield-check', 'Проверить файлы', h.set === 'new' ? 'Первая проверка в субботу ночью' : 'Вчера ошибок не было', `start:Проверка файлов/pool/${p.id}`, { many: 'Проверить файлы' }), a('blink', 'blink', 'Найти диски на корпусе', 'Мигнём лампами отсеков', said('Лампы отсеков мигают одну минуту')), a('rename', 'edit', 'Переименовать', '', `dialog:pool/rename/${p.id}`)],
      [a('eject', 'eject', 'Отключить', 'Файлы останутся на дисках', `confirm:eject/pool/${p.id}`), a('delete', 'delete', 'Удалить хранилище', p.used < .01 ? 'Хранилище почти пустое' : `Сотрёт ${tb(p.used)} файлов`, `confirm:delete/pool/${p.id}`, { danger: 1 })],
    ];
  },
  disk: (h, d) => {
    const p = d.pool && find(h, 'pool', d.pool), ill = d.s === 'warn' || d.s === 'bad';
    return [
      [p ? a('swap', 'swap', 'Заменить диск', 'Файлы останутся доступны', `dialog:pool/swap/${p.id}/${d.id}`, ill || (serverBy(h, p.server) || h.servers[0]).free.length ? {} : { off: 'Нет свободных дисков' }) : a('use', 'hard-drive', 'Создать хранилище', `Из этого диска, ${tb(d.size)}`, 'dialog:pools/create'), ...(p ? [] : [a('into', 'add', 'Добавить в media', 'Станет больше места', 'dialog:pool/add/media')])],
      [a('blink', 'blink', d.bay ? 'Мигнуть лампой' : 'Найти в корпусе', 'Чтобы найти диск в корпусе', said('Лампа мигает одну минуту'), { many: 'Мигнуть лампами' }), a('test', 'pulse', 'Проверить диск', 'Около 7 часов, диск работает', `start:Проверка диска/disk/${d.id}`, { many: 'Проверить диски' }), ...(d.bay ? [] : [a('bays', 'edit', 'Подписать отсек', 'Введите номер с корпуса', 'dialog:server/bays')])],
      [p ? a('out', 'eject', 'Вынуть из хранилища', 'Файлы перейдут на другие диски', `confirm:out/disk/${d.id}`) : a('wipe', 'delete', 'Стереть диск', 'Удалит с него всё', `confirm:wipe/disk/${d.id}`, { danger: 1 })],
    ];
  },
  share: (h, f) => [
    [a('files', 'folder', 'Открыть файлы', f.files, `#share/${f.id}/files`), a('phone', 'qr-code', 'Открыть на телефоне', 'Покажем QR-код и адрес', `dialog:share/phone/${f.id}`), a('who', 'profiles', 'Изменить доступ', `Сейчас: ${f.who}`, `#share/${f.id}/access`)],
    [a('back', 'history', 'Вернуть файл', f.size ? 'Удалённый или прошлую версию' : '', `#share/${f.id}/versions`, f.size ? {} : { off: 'Папка ещё пустая' }), a('copy', 'copy', 'Настроить копию', `Сейчас: ${f.copy[0].toLowerCase()}${f.copy.slice(1)}`, 'dialog:backups/create')],
    [a('move', 'swap', 'Перенести в другое хранилище', 'Без перерыва в работе', `dialog:share/move/${f.id}`), a('rename', 'edit', 'Переименовать', '', `dialog:share/rename/${f.id}`), a('delete', 'delete', 'Удалить папку', f.size ? `Сотрёт ${tb(f.size)} файлов` : 'Папка пустая', `confirm:delete/share/${f.id}`, { danger: 1 })],
  ],
  container: (h, c) => [
    [...(c.s === 'bad' ? [a('fix', 'play', 'Дать 1 ГБ и запустить', 'Сейчас предел 512 МБ', `fix:${c.id}`)] : []),
      c.s === 'ok' ? a('open', 'external-link', `Открыть ${c.name}`, `${(serverBy(h, c.server) || h.servers[0]).ip}:${c.port}`, said(`${c.name} открывается в новой вкладке`)) : a('start', 'play', 'Запустить', c.word, `power:on/${c.id}`, { many: 'Запустить' }),
      ...(c.s === 'ok' ? [a('stop', 'stop', 'Остановить', 'Файлы останутся на месте', `power:off/${c.id}`, { many: 'Остановить' }), a('restart', 'refresh', 'Перезапустить', 'Около 10 секунд', said(`${c.name} перезапущен`), { many: 'Перезапустить' })] : [])],
    [a('folder', 'folder', 'Открыть ещё папку', `Сейчас видит: ${c.data}`, `dialog:container/folder/${c.id}`), a('address', 'globe', 'Сменить адрес', `Порт ${c.port}`, `dialog:container/address/${c.id}`), a('limits', 'cpu', 'Изменить пределы', c.s === 'bad' ? 'Память до 512 МБ' : 'Память до 4 ГБ', `#container/${c.id}/limits`)],
    [a('update', 'download', 'Обновить', 'Стоит последняя версия', said('Новых версий нет')), a('copy', 'copy', 'Сделать копию', 'Последняя сегодня в 04:10', `start:Копия данных/container/${c.id}`), a('log', 'list', 'Открыть журнал', '', `#container/${c.id}/log`)],
    [a('delete', 'delete', 'Удалить контейнер', 'Спросим, что делать с данными', `confirm:delete/container/${c.id}`, { danger: 1 })],
  ],
  person: (h, p) => [
    [a('folders', 'folder', 'Изменить доступ', p.folders, `#person/${p.id}/folders`), a('device', 'qr-code', 'Подключить устройство', 'Телефон, телевизор, компьютер', 'dialog:home/connect'), a('password', 'key', 'Сменить пароль', '', `dialog:person/password/${p.id}`)],
    [a('out', 'sign-out', 'Выйти на всех устройствах', '', said(`${p.name}: вход закрыт на всех устройствах`)), a('delete', 'delete', 'Удалить человека', 'Общие папки останутся', `confirm:delete/person/${p.id}`, p.id === 'anna' ? { danger: 1, off: 'Это вы' } : { danger: 1 })],
  ],
  library: () => [[a('films', 'movie', 'Добавить фильмы', 'Загрузите файлы или откройте папку', 'dialog:home/films'), a('scan', 'refresh', 'Поискать новое', 'Последний раз в 13:40', 'start:Поиск новых фильмов/library/')], [a('unknown', 'search', 'Разобрать неузнанное', '', '#library/unknown')]],
  network: (h) => [[a('ip', 'globe', 'Сменить адрес сервера', `Сейчас: ${h.servers[0].ip}`, 'dialog:network/address'), a('name', 'edit', 'Сменить имя в сети', 'kinolune.local', 'dialog:network/name'), a('test', 'pulse', 'Проверить связь', '', said('Связь есть, 1 Гбит/с'))]],
  backup: () => [[a('new', 'add', 'Создать резервную копию', 'На другой диск или сервер', 'dialog:backups/create'), a('now', 'play', 'Скопировать сейчас', '', 'start:Резервная копия/backup/'), a('back', 'history', 'Вернуть файлы из копии', 'Последняя сегодня в 04:10', '#backups/restore')]],
  system: (h) => [[a('update', 'download', 'Обновления', h.update ? `Вышла ${h.update.to}` : 'Стоит последняя версия', '#system/updates'), a('services', 'list', 'Службы', 'Все работают', '#system/services'), a('log', 'doc', 'Журнал системы', '', '#system/log')]],
};

export const actions = (h, o) => (LIST[o.kind]?.(h, o) || []).filter((g) => g.length);
/** What several objects can do together. */
export function together(h, list) {
  const [first, ...rest] = list.map((o) => actions(h, o).flat().filter((x) => x.many && !x.off));
  return (first || []).filter((x) => rest.every((r) => r.some((y) => y.id === x.id)));
}

/** "Создать": the same everywhere. What the system cannot do yet is not here. */
export const create = (h) => [
  { sign: 'pool', name: 'Хранилище', hint: h.servers[0].free[0] ? `Из свободного диска на ${tb(h.servers[0].free[0].size)}` : '', off: h.servers[0].free[0] ? '' : 'Нужен ещё один диск', do: 'dialog:pools/create' },
  { sign: 'folder', name: 'Общую папку', hint: 'Откроется на телефоне и компьютере', do: 'dialog:shares/create' },
  { sign: 'container', name: 'Контейнер', hint: 'Приложение из каталога или своё', do: 'dialog:containers/install' },
  { sign: 'person', name: 'Человека', hint: 'Один вход в систему и медиатеку', do: 'dialog:people/add' },
  { sign: 'backup', name: 'Резервную копию', hint: 'На другой диск или сервер', do: 'dialog:backups/create' },
];

/** "Что сделать" of the first page and the five rows of an empty search. */
export const todo = (h) => [
  { sign: 'library', name: 'Добавить фильмы', hint: 'Загрузите файлы или откройте папку', do: 'dialog:home/films' },
  { sign: 'folder', name: 'Открыть папку на телефоне', hint: 'Наведите камеру на QR-код', do: 'dialog:share/phone/films' },
  { sign: 'person', name: 'Позвать человека', hint: 'У каждого свой вход и свои папки', do: 'dialog:people/add' },
  { sign: 'backup', name: 'Вернуть удалённый файл', hint: 'Всё удалённое за 30 дней', do: '#backups/restore' },
  { sign: 'container', name: 'Установить приложение', hint: 'Фото, умный дом, документы', do: 'dialog:containers/install' },
];

/** Questions before an action that interrupts others or loses data: confirm:<what>/<kind>/<id>. */
export function question(h, what, o) {
  const n = nameOf(o), s = o.kind === 'server' ? o : serverBy(h, o.server) || h.servers[0], copying = s === h.servers[0] && h.backups.s === 'busy', see = s.watching[1];
  return {
    'restart/server': { title: `Перезагрузить ${n}?`, lines: [['clock', 'Сервер вернётся через 2 минуты'], ['television', see ? `Просмотр прервётся на ${see} устройствах` : 'Сейчас никто не смотрит'], ...(copying ? [['copy', 'Копия «Семья» продолжится сама']] : [])], yes: 'Перезагрузить', done: `${n} перезагружается` },
    'poweroff/server': { title: `Выключить ${n}?`, lines: [['television', see ? `Сейчас смотрят на ${see} устройствах, просмотр прервётся` : 'Сейчас никто не смотрит'], ...(copying ? [['copy', 'Копия «Семья» остановится на 64 %']] : []), ['power', many(h) && s !== h.servers[0] ? 'Включить снова можно отсюда или кнопкой на корпусе' : 'Включить снова можно кнопкой на корпусе']], yes: 'Выключить сервер', danger: 1, done: `${n} выключается` },
    'forget/server': { title: `Убрать ${n} из дома?`, lines: [['check', 'Файлы и приложения на нём останутся'], ['profiles', 'Ваши люди больше не войдут на него с этим паролем'], ['add', 'Добавить его обратно можно в любой момент']], yes: 'Убрать из дома', danger: 1, done: `${n} больше не в этом доме` },
    'eject/pool': { title: `Отключить ${n}?`, lines: [['check', `Файлы, ${tb(o.used || 0)}, останутся на дисках`], ...((o.folders || []).length ? [['close', `Закроются папки: ${o.folders.map((f) => `«${f.name}»`).join(', ')}`]] : []), ...(o.id === 'media' && s.containers.length ? [['close', 'Immich и Paperless остановятся']] : [])], yes: 'Отключить', danger: 1, done: `${n} отключено. Диски можно вынуть` },
    'delete/pool': { title: `Удалить хранилище ${n}?`, lead: `Пропадут ${tb(o.used || 0)} файлов. Вернуть их будет нельзя.`, lines: [['close', `Общие папки: ${(o.folders || []).map((f) => f.name).join(', ') || 'нет'}`], ['close', 'Прошлые версии за 30 дней'], ['check', 'Копии «Фото» и «Семья» на archive останутся']], yes: 'Удалить хранилище', danger: 1, type: n, password: 1, done: `Хранилище ${n} удалено` },
    'delete/share': { title: `Удалить папку «${n}»?`, lead: o.size ? `Пропадут ${tb(o.size)}: ${o.files}.` : 'Папка пустая, файлы не пропадут.', lines: [['history', o.size ? 'Прошлые версии пропадут вместе с папкой' : 'На других устройствах она исчезнет сразу'], ['check', `Резервная копия: ${(o.copy || '').toLowerCase()}`]], yes: 'Удалить папку', danger: 1, type: n, password: 1, done: `Папка «${n}» удалена` },
    'delete/container': { title: `Удалить ${n}?`, lead: 'Приложение исчезнет с сервера.', lines: [['check', `Общая папка «${o.data}» останется`], ['close', 'Настройки и база приложения пропадут']], yes: 'Удалить контейнер', danger: 1, type: n, password: 1, done: `${n} удалён` },
    'delete/person': { title: `Удалить: ${n}?`, lines: [['close', `${n} больше не сможет войти`], ['check', 'Общие папки и файлы в них останутся']], yes: 'Удалить человека', danger: 1, type: n, password: 1, done: `Удалено: ${n}` },
    'out/disk': { title: `Вынуть ${diskRef(o)}?`, lines: [['swap', 'Файлы перейдут на остальные диски, около 5 часов'], ['hard-drive', 'Места станет меньше на 2 ТБ'], ['check', 'Всё это время файлы доступны']], yes: 'Начать перенос', done: `${upper(diskRef(o))} отдаёт файлы` },
    'wipe/disk': { title: `Стереть ${diskRef(o)}?`, lead: 'Всё, что на нём было, пропадёт.', lines: [['hard-drive', `${o.model}, ${tb(o.size || 0)}`]], yes: 'Стереть диск', danger: 1, type: n, password: 1, done: 'Диск стёрт' },
  }[`${what}/${o.kind}`];
}

/* ---- part "system": more actions of the datacenter, the library, the network and containers ---- */
const plain = { container: LIST.container, library: LIST.library };
Object.assign(LIST, {
  datacenter: (h) => [
    [a('server', 'add', 'Добавить сервер', 'Второй сервер в этом же доме', 'dialog:datacenter/add'), a('person', 'profiles', 'Добавить человека', 'Один вход на всех серверах', 'dialog:people/add')],
    [a('move', 'swap', 'Перенести файлы', 'С одного сервера на другой', 'dialog:datacenter/move', h.servers.length > 1 ? {} : { off: 'Нужен второй сервер' }), a('rename', 'edit', 'Переименовать дом', `Сейчас: ${h.name}`, 'dialog:home/rename')],
  ],
  library: (h) => {
    const [[films, scan]] = plain.library(h), none = !h.library.count;
    return [
      [films, { ...scan, hint: none ? 'Папка пока пустая' : scan.hint }, a('device', 'qr-code', 'Подключить устройство', 'Телефон, телевизор, компьютер', 'dialog:home/connect')],
      [a('unknown', 'search', 'Разобрать неузнанное', none ? '' : '4 файла', '#library/unknown', none ? { off: 'Всё разобрано' } : {}), a('folder', 'folder', 'Добавить папку', 'Сейчас одна: «Фильмы»', 'dialog:library/folder'), a('bin', 'history', 'Открыть корзину', none ? 'Пусто' : '2 файла, хранятся 30 дней', '#library/bin')],
      [a('move', 'swap', 'Перенести медиатеку', 'На другое хранилище, без нового поиска', 'dialog:library/move', h.servers[0].pools.length > 1 ? {} : { off: 'Нужно второе хранилище' })],
    ];
  },
  container: (h, c) => {
    const g = plain.container(h, c), up = NEXT[c.id];
    if (c.s === 'busy') return [[a('log', 'list', 'Открыть журнал', 'Что происходит сейчас', `#container/${c.id}/log`)], [a('cancel', 'close', 'Отменить установку', 'Скачанное удалится', `own:containers/cancel/${c.id}`, { danger: 1 })]];
    if (up) g[2][0] = a('update', 'download', `Обновить до ${up[1]}`, 'Если не заработает, вернём как было', `dialog:container/update/${c.id}`);
    g[2].push(a('compose', 'edit', 'Изменить настройки', 'Форма или Compose', `#container/${c.id}/compose`));
    g[2].push(a('move', 'swap', 'Перенести данные', 'На другое хранилище', `dialog:container/move/${c.id}`, h.servers[0].pools.length > 1 ? {} : { off: 'Нужно второе хранилище' }));
    return g;
  },
  network: (h) => [
    [a('ip', 'globe', 'Сменить адрес сервера', `Сейчас: ${h.servers[0].ip}`, 'dialog:network/address'), a('name', 'edit', 'Сменить имя в сети', 'kinolune.local', 'dialog:network/name'), a('wifi', 'wifi', 'Подключить Wi-Fi', 'Сейчас работает кабель', 'dialog:network/wifi')],
    [a('doors', 'shield', 'Что открыто в сети', `${openDoors} из 5 дверей, только из дома`, '#network/doors'), a('away', 'globe', 'Доступ вне дома', 'Сейчас выключен', 'dialog:network/away'), a('test', 'pulse', 'Проверить связь', 'Около 10 секунд', 'dialog:network/test')],
  ],
  system: (h) => [
    [a('update', 'download', h.update ? `Обновить до ${h.update.to}` : 'Поискать обновление', h.update ? 'Около 3 минут' : 'Стоит последняя версия', h.update ? 'dialog:system/update' : 'say:Новых версий нет'), a('back', 'history', 'Вернуть прошлую версию', h.set === 'new' ? '' : '0.0.9, стояла до 30 декабря', 'dialog:system/rollback', h.set === 'new' ? { off: 'Прошлой версии ещё нет' } : {})],
    [a('access', 'key', 'Вход и доступ', 'Пароль, устройства, SSH', '#system/access'), a('notices', 'notification', 'Настроить уведомления', 'Телефон и почта', '#system/notices'), a('save', 'download', 'Сохранить настройки в файл', 'Пригодится при переустановке', 'say:Файл настроек сохранён')],
    [a('restart', 'refresh', 'Перезагрузить', 'Около 2 минут', `confirm:restart/server/${h.servers[0].id}`), a('power', 'power', 'Выключить', 'Фильмы и приложения остановятся', `confirm:poweroff/server/${h.servers[0].id}`, { danger: 1 })],
  ],
});
