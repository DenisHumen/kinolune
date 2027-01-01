// SPDX-License-Identifier: MPL-2.0
// The made-up home of the mockups. One home for every screen: numbers must add up between them.
// Open mockup.html?set=… to see another home:
//   (none)  one disk wears out, Paperless fell    fine    everything works       new    the first day
//   many    12 disks, 20 containers               two     two servers            nobays the bay numbers are not known
//   nodisk  there is no spare disk                swap    the disk is being replaced
import { worst } from './icons.js';

const disk = (bay, model, sn, size, temp, age, s = 'ok', word = 'Исправен', kind = 'hdd') => ({ kind: 'disk', media: kind, id: sn.replace('…', '').toLowerCase(), bay, model, sn, tail: sn.slice(-4), size, temp, age, s, word });
const app = (id, name, what, glyph, s, word, port, mem, cpu, data) => ({ kind: 'container', id, name, what, glyph, s, word, port, mem, cpu, data });
const FOLDERS = () => [
  { kind: 'share', id: 'films', name: 'Фильмы', glyph: 'movie', size: 3.9, word: 'Открыта всей семье', who: 'Вся семья', files: '268 фильмов и серий', copy: 'Не копируется', posters: ['sintel', 'big-buck-bunny', 'spring'] },
  { kind: 'share', id: 'photos', name: 'Фото', glyph: 'photo', size: 0.9, word: 'Открыта всей семье', who: 'Вся семья', files: '41 280 фото', copy: 'Сегодня, 04:10', posters: [] },
  { kind: 'share', id: 'family', name: 'Семья', glyph: 'profiles', size: 0.4, word: 'Открыта двоим', who: 'Анна и Максим', files: '3 120 документов', copy: 'Сегодня, 04:02', posters: [] },
];
const APPS = () => [
  app('immich', 'Immich', 'Фото с телефонов', 'photo', 'ok', 'Работает', 2283, 1.4, 3, 'Фото'),
  app('home-assistant', 'Home Assistant', 'Умный дом', 'home', 'ok', 'Работает', 8123, 0.6, 1, 'Своя папка'),
  app('pi-hole', 'Pi-hole', 'Убирает рекламу', 'shield', 'ok', 'Работает', 8080, 0.1, 0, 'Своя папка'),
  app('paperless', 'Paperless', 'Документы', 'doc', 'bad', 'Не запускается', 8000, 0, 0, 'Семья'),
  app('kavita', 'Kavita', 'Книги', 'book', 'off', 'Выключен вами', 5000, 0, 0, 'Семья'),
];
/** One record per film for every screen: id, name, year, first name, file, size, quality, when it came. */
const FILM_LIST = [['sintel', 'Синтел', '2010', 'Sintel', 'Sintel (2010).mkv', '5,1 ГБ', '4K', '28 дек.'], ['cosmos-laundromat', 'Космическая прачечная', '2015', 'Cosmos Laundromat', 'Cosmos.Laundromat.mkv', '1,9 ГБ', '2K', '20 дек.'], ['big-buck-bunny', 'Большой Бак Банни', '2008', 'Big Buck Bunny', 'Big Buck Bunny.mp4', '890 МБ', '4K', '14 дек.'], ['spring', 'Весна', '2019', 'Spring', 'Spring (2019).mkv', '2,2 ГБ', '4K', '9 дек.'], ['tears-of-steel', 'Слёзы стали', '2012', 'Tears of Steel', 'Tears of Steel.mkv', '6,3 ГБ', '4K', '2 дек.'], ['caminandes', 'Каминандес', '3 серии', 'Caminandes', 'Caminandes/', '640 МБ', 'Full HD', '1 дек.']];
/** What the made-up "choose files" brings: one more film, or the first three. */
const COFFEE = ['coffee-run', 'Кофе на бегу', '2020', 'Coffee Run', 'Coffee Run.mp4', '310 МБ', '2K', 'Сегодня'];
export const incoming = (h) => (h.films.length ? [COFFEE] : [FILM_LIST[0], FILM_LIST[2], FILM_LIST[3]]).filter((f) => !h.films.some((x) => x[0] === f[0]));
/** Files the library did not recognise: name, folder, why, size, when. */
const LOST = [['Метрополис.mkv', '', 'В имени нет года', '7,8 ГБ', 'Вчера'], ['video_2024_old.mp4', '', 'В имени файла нет названия', '1,2 ГБ', '30 нояб.'], ['VTS_01_1.VOB', 'Диски', 'Это часть DVD, остальных файлов рядом нет', '1 ГБ', '12 нояб.'], ['S01E04.mkv', 'Новое', 'Есть номер серии, нет названия сериала', '1,4 ГБ', '3 нояб.']];
export const lostOf = (h) => h.lost;
/** When the system updates itself: said on five screens, kept here. */
export const UPDATE_AT = '04:00';

export const tb = (v) => (v < 1 && v > 0 ? `${Math.round(v * 1000)} ГБ` : `${String(Math.round(v * 10) / 10).replace('.', ',')} ТБ`);
/** '5,4 из 8 ТБ' */
export const ofSize = (p) => (p.used < .01 ? `${tb(p.size)}, пусто` : p.used >= 1 ? `${tb(p.used).slice(0, -3)} из ${tb(p.size)}` : `${tb(p.used)} из ${tb(p.size)}`);
export const pct = (p) => Math.round(p.used / p.size * 100);
export const upper = (s) => s[0].toUpperCase() + s.slice(1);
/** "диск 3" when the system knows the bay, the tail of the serial number when it does not. The same number is on the case. */
export const diskRef = (d) => `диск ${d.bay || d.tail}`;
export const diskName = (d) => upper(diskRef(d));
/** Enough to find it with one's hands: the number, or the label on the disk. */
export const diskSay = (d) => (d.bay ? diskRef(d) : `диск ${d.model}, номер ${d.sn}`);
/** Only where a person looks for a place in the case. */
export const diskWhere = (d) => (d.bay ? `диск в отсеке ${d.bay}` : `диск ${d.model}, номер ${d.sn}`);

/* ---- one server or several ---- */
export const many = (h) => h.servers.length > 1;
export const serverBy = (h, id) => h.servers.find((s) => s.id === id);
/** The address of a list: with several servers each has its own, and the plain one shows all. */
export const listHref = (h, what, s) => `#${what}${many(h) ? `/${s.id}` : ''}`;
export const crumb = (s) => [s.name, `#server/${s.id}`];
export const comma = (n) => String(n).replace('.', ',');
/** '5,1 из 16 ГБ' of one server or of all that are on. */
/** The doors of the network that are open at home. */
export const DOORS = [['web', 'Это управление', 'system', 'kinolune.local', 'Анна', 1, 1], ['media', 'Медиатека', 'library', '8487', 'Все, у кого есть вход', 1], ['files', 'Общие папки', 'folder', '445', 'Все, у кого есть вход', 1], ['boxes', 'Приложения', 'container', '2283, 8080, 8123', 'Каждое по своим правилам', 1], ['ssh', 'Командная строка (SSH)', 'server', '22', 'Никто', 0]];
export const openDoors = DOORS.filter((d) => d[5]).length;
export const memory = (list) => { const on = list.filter((s) => s.s !== 'off'), sum = (i) => Math.round(on.reduce((a, s) => a + s.mem[i], 0) * 10) / 10; return `${comma(sum(0))} из ${sum(1)} ГБ`; };

function base() {
  const media = { kind: 'pool', id: 'media', name: 'media', used: 5.4, size: 8, guard: 'Выдержит поломку одного диска', tech: 'Зеркало, btrfs raid1', s: 'ok', word: 'Работает', folders: FOLDERS(), other: [['Данные контейнеров', 0.2]],
    disks: [disk(1, 'WD Red Plus', 'WX41…7K2A', 4, 34, '2 года'), disk(2, 'WD Red Plus', 'WX41…9F5C', 4, 35, '2 года'), disk(3, 'Seagate IronWolf', 'ZDH8…4QLM', 4, 41, '5 лет', 'warn', 'Изнашивается'), disk(4, 'Seagate IronWolf', 'ZGY2…1MBT', 4, 36, '3 года')] };
  const archive = { kind: 'pool', id: 'archive', name: 'archive', used: 1.5, size: 6, guard: 'Один диск, без защиты от поломки', tech: 'btrfs single', s: 'ok', word: 'Работает', folders: [], other: [['Резервные копии', 1.5]], disks: [disk(5, 'Toshiba N300', '81G0…FA3K', 6, 33, '1 год')] };
  return {
    name: 'Дом', now: '14:05', lastSeen: '14:05',
    servers: [{ kind: 'server', id: 'kinolune', name: 'kinolune', ip: '192.168.1.20', cpu: 4, mem: [5.1, 16], temp: 41, version: '0.1.0', up: '23 дня', s: 'ok', word: 'Работает', pools: [media, archive], free: [disk(6, 'WD Red Plus', 'WXB2…3HD8', 4, 30, 'Новый', 'ok', 'Свободен')], folders: media.folders, containers: APPS(), watching: [5, 2] }],
    library: { count: 268, s: 'ok' },
    backups: { s: 'busy', end: '64 %', word: 'Копируется «Семья», 64 %' },
    update: { to: '0.1.1' },
    people: [{ kind: 'person', id: 'anna', name: 'Анна', word: 'Управляет системой', folders: 'Все папки' }, { kind: 'person', id: 'max', name: 'Максим', word: 'Обычный доступ', folders: 'Фильмы, Фото, Семья' }, { kind: 'person', id: 'sonya', name: 'Соня', word: 'Детский доступ', folders: 'Фильмы, Фото' }, { kind: 'person', id: 'guest', name: 'Гость', word: 'Только смотреть', folders: 'Фильмы' }],
    films: [...FILM_LIST], lost: [...LOST],
    // when, kind, object, what, who, state, result, share of work done
    tasks: [
      { at: '14:03', kind: 'backup', name: 'Семья', what: 'Резервная копия на archive', who: 'По расписанию', s: 'busy', note: 'Осталось 12 минут', v: .64 },
      { at: '14:01', kind: 'container', name: 'Paperless', what: 'Запуск', who: 'Сама система', s: 'bad', note: 'Не хватило памяти: нужно больше 512 МБ' },
      { at: '13:25', kind: 'container', name: 'Immich', what: 'Разбор 214 новых фото', who: 'Immich', s: 'ok', note: 'Готово за 11 минут' },
      { at: '04:10', kind: 'backup', name: 'Фото', what: 'Резервная копия на archive', who: 'По расписанию', s: 'ok', note: 'Готово, 3,2 ГБ нового' },
      { at: 'Вчера, 02:00', kind: 'pool', name: 'media', what: 'Проверка файлов', who: 'По расписанию', s: 'ok', note: 'Ошибок нет, 4 часа 10 минут' },
      { at: '30 дек., 21:40', kind: 'person', name: 'Соня', what: 'Человек добавлен', who: 'Анна', s: 'ok', note: 'Готово' },
      { at: '30 дек., 03:10', kind: 'system', name: 'Система', what: 'Обновление до 0.1.0', who: 'Анна', s: 'ok', note: 'Готово за 3 минуты' },
    ],
  };
}

const SETS = {
  fine(h) {
    const s = h.servers[0];
    Object.assign(s.pools[0].disks[2], { s: 'ok', word: 'Исправен', age: '1 год', temp: 35 });
    Object.assign(s.containers[3], { s: 'ok', word: 'Работает', mem: 0.7, cpu: 1 });
    h.backups = { s: 'ok', end: 'сегодня', word: 'Последняя сегодня в 04:10' }; h.update = null;
    h.tasks = h.tasks.slice(2);
  },
  new(h) {
    const s = h.servers[0], [m] = s.pools;
    s.pools = [m]; m.used = 0.004; m.disks = m.disks.slice(0, 2).map((d) => Object.assign(d, { age: 'Новый' })); m.size = 4; m.other = [];
    m.folders = s.folders = [{ ...m.folders[0], size: 0, files: 'Пусто', posters: [], copy: 'Не копируется' }];
    Object.assign(s, { free: [], containers: [], watching: [0, 0], up: '12 минут', mem: [1.3, 16] });
    h.library.count = 0; h.people = [h.people[0]]; h.films = []; h.lost = []; h.backups = { s: 'ok', end: '', word: 'Ещё не настроены' }; h.update = null;
    h.tasks = [{ at: '13:58', kind: 'share', name: 'Фильмы', what: 'Общая папка создана', who: 'Анна', s: 'ok', note: 'Готово' }, { at: '13:57', kind: 'pool', name: 'media', what: 'Хранилище создано', who: 'Анна', s: 'ok', note: 'Готово за 40 секунд' }];
  },
  many(h) {
    const [s] = h.servers, [m, a] = s.pools, more = (from, n, size) => Array.from({ length: n }, (_, i) => disk(from + i, 'WD Red Plus', `WX5${i}…${(7919 * (from + i)).toString(16).toUpperCase().slice(-4)}`, size, 33 + i % 4, '1 год'));
    a.disks = [...more(9, 4, 4)]; a.size = 8; a.guard = 'Выдержит поломку одного диска'; a.tech = 'Зеркало, btrfs raid1';
    m.disks.push(...more(5, 3, 4), disk(8, 'Samsung 870 EVO', 'S6PN…2Y7W', 4, 31, '1 год', 'ok', 'Исправен', 'ssd')); m.size = 16; m.used = 9.1; m.folders[0].size = 7.6; s.free = [];
    const names = ['Nextcloud', 'Navidrome', 'Vaultwarden', 'Jellyfin', 'Syncthing', 'Grafana', 'Mealie', 'Audiobookshelf', 'Forgejo', 'Linkwarden', 'FreshRSS', 'Homebridge', 'Stirling PDF', 'Actual', 'Tandoor'];
    names.forEach((n, i) => s.containers.push(app(n.toLowerCase().replace(' ', '-'), n, 'Приложение', ['folder', 'music', 'key', 'movie', 'refresh', 'pulse', 'utensils', 'headphones', 'terminal', 'link', 'rss', 'home', 'doc', 'key', 'utensils'][i], i === 11 ? 'off' : 'ok', i === 11 ? 'Выключен вами' : 'Работает', 9000 + i, 0.3, 1, 'Своя папка')));
    s.mem = [11.8, 32]; s.cpu = 18;
  },
  two(h) {
    SETS.fine(h);
    h.servers.push({ kind: 'server', id: 'dacha', name: 'dacha', ip: '192.168.1.31', cpu: 2, mem: [2.2, 8], temp: 38, version: '0.1.0', up: '9 дней', s: 'ok', word: 'Работает', folders: [], containers: [app('pi-hole-dacha', 'Pi-hole', 'Убирает рекламу', 'shield', 'ok', 'Работает', 8080, 0.1, 0, 'Своя папка'), app('syncthing', 'Syncthing', 'Одинаковые папки', 'refresh', 'ok', 'Работает', 8384, 0.2, 1, 'Своя папка')], watching: [1, 0], free: [],
      pools: [{ kind: 'pool', id: 'copy', name: 'copy', used: 1.1, size: 4, guard: 'Выдержит поломку одного диска', tech: 'Зеркало, btrfs raid1', s: 'ok', word: 'Работает', folders: [], other: [['Копии с kinolune', 1.1]], disks: [disk(1, 'WD Red Plus', 'WX77…0A1D', 4, 32, '1 год'), disk(2, 'WD Red Plus', 'WX77…0B9F', 4, 32, '1 год')] }] });
  },
  nobays(h) { h.servers.forEach((s) => [...s.pools.flatMap((p) => p.disks), ...s.free].forEach((d) => { d.bay = 0; })); },
  nodisk(h) { h.servers[0].free = []; },
  swap(h) { startSwap(h, .08); },
};

/** The disk that wears out starts giving its files to the spare one. */
export function startSwap(h, v = .01, id = '') {
  const s = h.servers[0], p = s.pools[0], old = p.disks.find((d) => d.id === id) || p.disks.find((d) => d.s === 'warn'), fresh = s.free[0];
  if (!old || !fresh) return;
  Object.assign(old, { s: 'busy', word: `Отдаёт файлы, ${Math.round(v * 100)} %` });
  Object.assign(fresh, { s: 'busy', word: 'Принимает файлы' });
  p.swap = { old, fresh, v }; s.free = s.free.filter((d) => d !== fresh);
  h.tasks.unshift({ at: h.now, kind: 'pool', name: p.name, what: `Замена: ${diskRef(old)} на ${diskRef(fresh)}`, who: 'Анна', s: 'busy', note: 'Осталось около 5 часов', v });
}

export function load(set) { const h = base(); SETS[set]?.(h); h.set = set; settle(h); return h; }

/** States that follow from other states: a pool is as bad as its worst disk. */
export function settle(h) {
  h.servers.forEach((s) => s.pools.forEach((p) => {
    const bad = p.disks.find((d) => d.s === worst(p.disks.map((x) => x.s)) && d.s !== 'ok');
    const unseen = p.disks.some((d) => d.word === 'Не виден');
    p.s = p.swap ? 'busy' : unseen ? 'off' : bad ? bad.s : 'ok';
    p.word = p.swap ? `${upper(diskRef(p.swap.old))} заменяется, ${Math.round(p.swap.v * 100)} %` : bad ? `${upper(diskRef(bad))} изнашивается` : unseen ? 'Сервер выключен' : 'Работает';
    p.disks.forEach((d) => { d.pool = p.id; }); p.folders.forEach((f) => { f.pool = p.id; }); p.server = s.id;
  }));
  h.servers.forEach((s) => [...s.pools.flatMap((p) => [...p.disks, ...(p.swap ? [p.swap.fresh] : [])]), ...s.free, ...s.folders, ...s.containers].forEach((o) => { o.server = s.id; }));
}

/** Every object of the home, flat: for the table, the search and the menus. */
export function all(h) {
  const list = [];
  h.servers.forEach((s) => {
    list.push(s); s.pools.forEach((p) => list.push(p, ...p.disks, ...(p.swap ? [p.swap.fresh] : []))); list.push(...s.free, ...s.folders, ...s.containers);
  });
  return [...list, ...h.people];
}
export const find = (h, kind, id) => all(h).find((o) => o.kind === kind && o.id === id)
  || { datacenter: { kind, id: 'home', name: 'Датацентр', s: 'ok' }, library: { kind, id: '', name: 'Медиатека', ...h.library }, network: { kind, id: '', name: 'Сеть', s: 'ok' }, backup: { kind, id: '', name: 'Резервные копии', ...h.backups }, system: { kind, id: '', name: 'Система', s: 'ok' } }[kind];
export const nameOf = (o) => (o.kind === 'disk' ? diskName(o) : o.name);
export const signOf = (o) => (o.kind === 'share' ? 'folder' : o.kind === 'disk' && o.media === 'ssd' ? 'ssd' : o.kind);
export const hrefOf = (o) => (o.kind === 'datacenter' ? '#home' : o.kind === 'backup' ? '#backups' : o.id ? `#${o.kind}/${o.id}` : `#${o.kind}`);
export const KIND = { datacenter: 'Датацентр', server: 'Сервер', pool: 'Хранилище', disk: 'Диск', share: 'Общая папка', container: 'Контейнер', network: 'Сеть', person: 'Человек', library: 'Медиатека', backup: 'Резервные копии', system: 'Система' };

/** What is wrong at home, the worst first: danger to files, does not work, will break, can be updated. One cause, one line. */
export function problems(h) {
  const out = [];
  h.servers.forEach((s) => {
    if (s.s === 'off') { out.push({ o: s, sign: 'server', s: 'off', title: `${s.name} выключен, остальное работает`, text: `${s.word}. Его папки и приложения сейчас не открыть`, at: 'Сегодня, 12:40', act: 'Включить по сети', go: `wake:${s.id}` }); return; }
    s.pools.forEach((p) => p.disks.filter((d) => d.s === 'warn' || d.s === 'bad').forEach((d) => out.push({
      o: d, sign: signOf(d), s: d.s, title: d.bay ? `${diskName(d)} изнашивается` : `${d.model} изнашивается`, text: 'За месяц на нём появилось 24 сбойных места. Файлы целы', at: 'Сегодня, 09:12', act: 'Заменить диск', go: `dialog:pool/swap/${p.id}`, free: s.free[0], pool: p })));
    s.containers.filter((c) => c.s === 'bad').forEach((c) => out.push({ o: c, sign: 'container', s: 'bad', title: `${c.name} остановился`, text: 'Не хватило памяти', at: 'Сегодня, 14:01', act: 'Дать 1 ГБ и запустить', go: `fix:${c.id}` }));
  });
  if (h.update) out.push({ o: find(h, 'system'), sign: 'system', s: 'ok', title: `Вышла Kinolune OS ${h.update.to}`, text: 'Обновление займёт 3 минуты', at: 'Вчера, 20:00', act: 'Обновить ночью', night: 1, go: 'update:night' });
  return out;
}

/* ---- part "system" (library, containers, network, system, datacenter) ---- */
/** Apps with a newer version: id -> [now, next, what is new]. */
export const NEXT = { 'home-assistant': ['2026.11', '2026.12', 'Новые графики энергии, исправлен вход с телефона'] };
// Three servers, one of them is off: the datacenter of DIST-041.
SETS.three = (h) => {
  SETS.two(h);
  const gone = (d) => ({ ...d, s: 'off', word: 'Не виден' }), pool = { kind: 'pool', id: 'store', name: 'store', used: 2.6, size: 4, guard: 'Выдержит поломку одного диска', tech: 'Зеркало, btrfs raid1', s: 'off', word: 'Сервер выключен', folders: [], other: [['Музыка и архив', 2.6]], disks: [disk(1, 'Toshiba N300', '82K1…C04E', 4, 0, '3 года'), disk(2, 'Toshiba N300', '82K1…C0A7', 4, 0, '3 года')].map(gone) };
  h.servers.push({ kind: 'server', id: 'kabinet', name: 'kabinet', ip: '192.168.1.44', cpu: 0, mem: [0, 8], temp: 0, version: '0.1.0', up: '', s: 'off', word: 'Выключен с 12:40', folders: [], containers: [app('navidrome', 'Navidrome', 'Музыка', 'music', 'off', 'Сервер выключен', 4533, 0, 0, 'Своя папка')], watching: [0, 0], free: [], pools: [pool] });
};
