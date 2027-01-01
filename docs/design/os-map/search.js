// SPDX-License-Identifier: MPL-2.0
// "Найти или сделать": what Ctrl K finds. People type the word they know, so an action, a place and an object
// are found by its name, by the beginning of a word, and by the words of WORDS below (docker, raid, бэкап).
//   search(home, query) -> [[group name, [{ sign, s, name, note, do, danger? }]]], the best group first
import { all, find, nameOf, signOf, hrefOf, KIND, many, serverBy, lostOf } from './data.js';
import { actions, create, todo } from './actions.js';

/** Other words for an action: '<kind>/<action id>'. */
const WORDS = {
  'pool/guard': 'raid рейд зеркало mirror', 'pool/check': 'scrub btrfs битые', 'pool/back': 'снапшот снимок snapshot откат', 'pool/add': 'расширить место', 'pool/swap': 'сломался поломка',
  'disk/test': 'smart смарт здоровье', 'disk/swap': 'сломался поломка', 'disk/blink': 'лампа',
  'share/back': 'снапшот снимок snapshot корзина', 'share/who': 'права пользователь', 'share/copy': 'бэкап backup',
  'container/address': 'порт port', 'container/limits': 'память ram процессор cpu', 'container/log': 'лог logs', 'container/copy': 'бэкап backup', 'container/compose': 'docker докер yaml', 'container/update': 'версия',
  'person/password': 'забыл', 'person/folders': 'права', 'backup/new': 'бэкап бекап backup', 'backup/now': 'бэкап бекап backup', 'backup/back': 'снапшот снимок snapshot восстановить',
  'system/update': 'версия', 'system/back': 'откат', 'system/access': 'ssh терминал ключ', 'system/log': 'лог logs', 'network/wifi': 'вайфай беспроводная', 'network/ip': 'айпи dhcp', 'network/doors': 'порт port firewall', 'network/away': 'vpn удалённо',
  'server/power': 'shutdown', 'server/restart': 'reboot', 'library/unknown': 'обложка название',
};
/** Pages and tabs that are not objects. */
const PLACES = (h) => [
  ['container', 'Контейнеры', 'Все приложения', '#containers', 'docker докер podman программы'], ['container', 'Каталог приложений', 'Что можно поставить', '#catalog', 'docker докер магазин установить'], ['container', 'Своё приложение', 'Образ или файл Compose', '#build', 'docker докер yaml образ'],
  ['pool', 'Хранилища', 'Место и защита', '#pools', 'raid btrfs zfs массив'], ['disk', 'Все диски', 'Здоровье и нагрев', '#pools/disks', 'smart смарт температура hdd ssd'], ['folder', 'Общие папки', 'Кто открывает и откуда', '#shares', 'smb самба samba nfs'],
  ['person', 'Люди', 'Кто входит и что видит', '#people', 'пользователь юзер user аккаунт пароль'], ['backup', 'Вернуть файл', 'Удалённые и прошлые версии', '#backups/restore', 'снапшот снимок snapshot корзина версия восстановить'],
  ['system', 'Вход и доступ', 'Пароль, устройства, SSH', '#system/access', 'ssh терминал ключ порт'], ['network', 'Что открыто в сети', 'Порты и кто их видит', '#network/doors', 'порт port firewall брандмауэр'], ['system', 'Службы', 'Что работает внутри', '#system/services', 'ssh samba процесс'],
  ['system', 'Журнал системы', 'Что случилось и когда', '#system/log', 'лог logs ошибка'], ['server', 'Нагрузка сервера', 'Процессор, память, кто их занимает', `#server/${h.servers[0].id}`, 'память ram процессор cpu температура тормозит'], ['system', 'Уведомления', 'Куда и о чём сообщать', '#system/notices', 'почта telegram письмо'], ['server', 'Серверы', 'Все серверы дома', '#datacenter', 'датацентр кластер'],
];

const norm = (t) => String(t).toLowerCase().replaceAll('ё', 'е').replace(/[-‑_«»().,/:]/g, ' ').replace(/\s+/g, ' ').trim();
const TAIL = /(ами|ями|ого|его|ому|ему|ыми|ими|ать|ять|ить|еть|ов|ев|ей|ой|ый|ий|ая|яя|ое|ее|ые|ие|ую|юю|ам|ям|ах|ях|ом|ем|ия|ию|ии|ть|[аяоеыиуюь])$/;
const stem = (w) => { const s = w.replace(TAIL, ''); return s.length > 2 ? s : w; };
/** 0 the name begins so, 1 a word of the name, 2 the note, 3 another word for it; null: no. Every word of the query must be found. */
function rank(q, name, note = '', words = '') {
  const n = norm(name), bare = (t) => t.replaceAll(' ', ''), glued = bare(q);
  if (n.startsWith(q) || (glued.length > 2 && bare(n).startsWith(glued))) return 0;
  const fields = [n, norm(note), norm(words)]; let worst = 0;
  for (const w of q.split(' ')) { const s = stem(w), at = fields.findIndex((f) => f.split(' ').some((x) => x.startsWith(s)) || (s.length > 3 && bare(f).includes(s))); if (at < 0) return null; worst = Math.max(worst, at + 1); }
  return worst;
}
/** Typed by ear: пихол is Pi-hole, иммич is Immich. */
const LAT = { а: 'a', б: 'b', в: 'v', г: 'g', д: 'd', е: 'e', ж: 'zh', з: 'z', и: 'i', й: 'y', к: 'k', л: 'l', м: 'm', н: 'n', о: 'o', п: 'p', р: 'r', с: 's', т: 't', у: 'u', ф: 'f', х: 'h', ц: 'c', ч: 'ch', ш: 'sh', щ: 'sh', ы: 'y', ь: '', ъ: '', э: 'e', ю: 'yu', я: 'ya' };
const ear = (q, name) => { const l = [...q.replaceAll(' ', '')].map((c) => LAT[c] ?? c).join(''), n = norm(name).replaceAll(' ', ''); return l.length > 3 && l !== q && n.startsWith(l) ? 1 : null; };
/** Of actions that differ only by their object, three are enough: the next word narrows them. */
const few = (list) => list.filter((x, i) => list.slice(0, i).filter((y) => y.name === x.name).length < 3);
const best = (list, max) => list.filter((x) => x.r !== null).sort((a, b) => a.r - b.r).filter((x, i, l) => l.findIndex((y) => y.do === x.do) === i).slice(0, max);

export function search(h, text) {
  const q = norm(text);
  if (!q) return [['Что сделать', todo(h).map((x) => ({ ...x, note: x.hint }))], ['Предметы', h.servers[0].pools.map((o) => ({ sign: 'pool', s: o.s, name: o.name, note: o.word, do: hrefOf(o) }))]];
  const where = (o) => (many(h) && o.server ? `, ${serverBy(h, o.server).name}` : ''), things = [...['library', 'network', 'backup', 'system'].map((k) => find(h, k)), ...all(h)];
  const acts = things.flatMap((o) => actions(h, o).flat().filter((x) => !x.off && x.do && x.id !== 'open').map((x) => ({ sign: signOf(o), name: x.name, note: `${nameOf(o)}${where(o)}`, do: x.do, danger: x.danger, r: rank(q, x.name, nameOf(o), WORDS[`${o.kind}/${x.id}`]) })));
  const made = create(h).filter((x) => !x.off).map((x) => ({ ...x, name: `Создать: ${x.name.toLowerCase()}`, note: x.hint, r: rank(q, `Создать: ${x.name}`, '', x.sign === 'backup' ? 'бэкап бекап backup копия' : x.sign === 'container' ? 'docker докер программа' : x.sign === 'person' ? 'пользователь юзер user' : x.sign === 'pool' ? 'raid рейд диск' : 'smb') }));
  const groups = [
    ['Предметы', best(things.map((o) => ({ sign: signOf(o), s: o.s || 'ok', name: nameOf(o), note: `${KIND[o.kind]}${o.pool && o.kind === 'disk' ? `, ${o.pool}` : ''}${where(o)}`, do: hrefOf(o), r: rank(q, nameOf(o), KIND[o.kind], `${o.model || ''} ${o.sn || ''} ${o.what || ''} ${o.kind === 'backup' ? 'бэкап бекап backup' : ''}`) ?? ear(q, nameOf(o)) })), 6)],
    ['Действия', few(best([...made, ...acts], 40)).slice(0, 6)],
    ['Страницы', best(PLACES(h).map(([sign, name, note, to, words]) => ({ sign, name, note, do: to, r: rank(q, name, note, words) })), 4)],
    ['Фильмы', best([...h.films.map(([id, t, y, first, file]) => ({ sign: 'library', name: t, note: y, do: `#library/${id}`, r: rank(q, t, first, file) })), ...lostOf(h).map(([n, , why]) => ({ sign: 'library', name: n, note: why, do: '#library/unknown', r: rank(q, n) }))], 4)],
  ];
  return groups.filter((g) => g[1].length).sort((a, b) => a[1][0].r - b[1][0].r);
}
