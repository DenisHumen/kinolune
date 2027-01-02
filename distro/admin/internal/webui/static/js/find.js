// SPDX-License-Identifier: MPL-2.0
// "Find or do" (DIST-065): Ctrl K or "/" anywhere. One line finds objects, what can be done with
// them, and pages. It has no list of its own: objects come from objects.js, actions from actions.js,
// so a new page or action is found as soon as it exists. WORDS and PLACES only add what people call it.
// Films are the exception: there are thousands, so the media server looks for them.

import { actionsOf, createItems } from './actions.js';
import { get } from './api.js';
import { closeAllDialogs, openDialog } from './dialog.js';
import { h, nav, uid } from './dom.js';
import { t } from './i18n.js';
import { icon, obj } from './icons.js';
import { best, byEar, few, norm, otherLayouts, rank } from './match.js';
import { closeMenus } from './menu.js';
import { find, hrefOf, levelOf, nameOf, parse, refAt, refs, signOf } from './objects.js';
import { store } from './store.js';
import { tasks } from './tasks.js';
import { fail } from './toast.js';

/* People type the word they know, in any of the three languages: these are not texts of the interface. */
const WORDS = {
  'pool/replace': 'сломался поломка замена диск broken swap disk зламався заміна', 'pool/add-disk': 'расширить место raid рейд expand grow disk розширити', 'pool/out': 'вынуть убрать remove disk вийняти', 'pool/guard': 'raid рейд зеркало mirror дзеркало',
  'pool/folder': 'smb самба samba создать папку', 'pool/versions': 'снапшот снимок snapshot знімок', 'pool/rename': 'имя назвать name', 'pool/erase': 'стереть удалить delete wipe', 'pool/key': 'шифрование пароль encryption password', 'pool/detach': 'отключить извлечь eject',
  'archive/sync': 'snapraid parity четность', 'archive/replace': 'сломался поломка замена broken зламався', 'archive/add': 'расширить место expand',
  'disk/replace': 'сломался поломка замена broken зламався заміна', 'disk/create': 'raid рейд пул pool', 'disk/out': 'вынуть remove',
  'disk/blink': 'найти лампа светодиод lamp led locate find лампа знайти', 'disk/check': 'тест smart самопроверка test перевірка', 'disk/bays': 'номер слот slot bay отсек відсік', 'disk/spare': 'резервный hot spare резерв', 'disk/erase': 'очистить затереть форматировать wipe format очистити', 'server/bays': 'номер слот slot bay відсік',
  'share/access': 'права пользователь разрешение permissions rights', 'share/versions': 'снапшот снимок snapshot удалил undelete видалив', 'share/move': 'переезд move', 'share/remove': 'стереть delete', 'share/files': 'загрузить скачать upload download',
  'container/open-web': 'сайт web', 'container/port': 'порт port', 'container/limits': 'память ram процессор cpu memory памʼять', 'container/log': 'лог logs ошибка', 'container/settings': 'docker докер yaml compose переменные', 'container/update': 'версия version', 'container/stop': 'выключить off вимкнути',
  'container/start': 'включить on увімкнути', 'container/restart': 'reboot рестарт', 'container/remove': 'удалить delete uninstall', 'container/undo': 'откат rollback',
  'person/device': 'телефон телевизор вход phone tv', 'person/password': 'забыл сменить пароль password forgot reset забув', 'person/admin': 'права админ root rights', 'person/folders': 'права доступ permissions rights', 'person/out': 'выйти сеансы устройства logout sign out sessions devices вийти', 'person/delete': 'убрать remove прибрати',
  'backup/run': 'бэкап бекап backup now', 'backup/change': 'бэкап бекап backup расписание schedule', 'backup/renew': 'пароль шифрование password', 'versions/now': 'снапшот снимок snapshot', 'versions/policy': 'снапшот снимок snapshot',
  'network/address': 'айпи ip dhcp static', 'network/doors': 'порт port firewall брандмауэр', 'network/wifi': 'вайфай вай фай wi-fi wifi wlan сеть пароль wireless', 'network/check': 'нет интернета не работает пинг диагностика ping test diagnose інтернет перевірити', 'device/choose': 'вайфай wifi wlan',
  'system/ssh-key': 'ссш ssh ключ key терминал authorized_keys', 'system/sign-out': 'сеансы сессии выйти logout sessions devices вийти сеанси', 'device/address': 'айпи ip dhcp static', 'device/down': 'выключить off',
  'server/poweroff': 'выключить shutdown off вимкнути', 'server/reboot': 'перезагрузить reboot restart рестарт', 'server/updates': 'версия обновить version update', 'server/rename': 'имя назвать адрес hostname name rename імʼя', 'system/notify-setup': 'почта письмо телефон пуш push ntfy mail email gmail тихие часы ночь пошта тихі години ніч quiet hours notifications alerts', 'system/settings-save': 'экспорт export backup config конфиг переустановка', 'system/support': 'поддержка логи журнал помощь support logs help допомога', 'service/restart': 'reboot рестарт', 'service/log': 'лог logs журнал',
  'task/stop': 'отменить прервать cancel abort скасувати',
  'library/scan': 'сканировать новые фильмы scan refresh films', 'library/add': 'загрузить фильмы кино upload movies films', 'library/move': 'переезд фильмы move films',
  'library/unknown': 'исправить название обложка не тот фильм wrong title cover match назва обкладинка', 'library/folder': 'где искать фильмы путь library path films де шукати', 'library/device': 'телефон телевизор код qr phone tv pair код телефон', 'library/trash': 'вернуть удалённые фильмы восстановить restore undelete deleted повернути видалені',
  'film/fix': 'неправильный обложка название другой wrong cover title match неправильний обкладинка', 'film/delete': 'стереть убрать remove erase прибрати стерти', 'film/files': 'где лежит путь место path location де лежить',
};
const MAKE = {
  storage: 'создать новое хранилище raid рейд диск пул pool массив create new storage', share: 'создать новая папка smb самба samba create new folder', person: 'создать добавить новый человек пользователь юзер user аккаунт account create add new person користувач', backup: 'создать новая бэкап бекап backup копия копію create new', container: 'установить поставить docker докер программа install приложение app compose yaml застосунок',
};
/** What kinds of objects are called besides their names. */
const KINDS = {
  pool: 'raid btrfs пул pool', archive: 'raid snapraid архив', disk: 'hdd ssd nvme диск disk', share: 'smb самба samba папка folder', container: 'docker докер приложение app', person: 'пользователь юзер user користувач', backup: 'бэкап бекап backup',
  device: 'сетевая карта lan ethernet', library: 'фильмы кино сериалы movies films фільми', network: 'интернет internet lan', server: 'компьютер nas', service: 'служба service', versions: 'снапшот снимок snapshot',
};
/** Pages and tabs that are not objects: [address, sign, name, words, part of the server it needs]. */
const PLACES = [
  ['#/apps', 'container', 'tree.containers', 'docker докер podman программы приложения apps', 'apps'], ['#/catalog', 'container', 'cat.title', 'docker докер магазин установить приложения store install apps встановити', 'apps'],
  ['#/build', 'container', 'find.build', 'docker докер yaml compose образ image', 'apps'],
  ['#/storage', 'pool', 'tree.pools', 'raid btrfs zfs массив место space'], ['#/storage/drives', 'disk', 'tree.drives', 'smart смарт температура hdd ssd nvme disk'],
  ['#/shares', 'folder', 'tree.shares', 'smb самба samba nfs', 'sharing'], ['#/setup', 'server', 'setup.title', 'мастер настройка начало wizard setup start first steps майстер налаштування', 'firstSteps'], ['#/people', 'person', 'tree.people', 'пользователь юзер user аккаунт account права користувач', 'users'],
  ['#/backups', 'backup', 'tree.backups', 'бэкап бекап backup', 'backups'], ['#/backups/restore', 'backup', 'find.restore', 'снапшот снимок snapshot корзина версия восстановить restore undelete удалил видалив', 'backups'],
  ['#/services/access', 'system', 'tab.access', 'ssh терминал ключ cockpit terminal key термінал кто входил входы журнал logins sessions сеансы сеанси'], ['#/network/doors', 'network', 'net.doors', 'порт port firewall брандмауэр'],
  ['#/services/services', 'system', 'tree.services', 'процесс systemd лог logs журнал ошибка process'], ['#/services/updates', 'system', 'tab.updates', 'версия обновить update version откат rollback оновити'],
  ['#/services/notices', 'system', 'notice.title', 'почта telegram телеграм письмо mail email пошта ntfy push тихие часы ночь quiet hours notifications alerts тихі години ніч'], ['#/services/settings', 'system', 'set.tab', 'имя часы время часовой пояс язык ups ибп бесперебойник батарея свет сброс сбросить заводские настройки hostname clock time zone language reset factory restore import час годинник скинути світло дбж безперебійник батарея battery power'],
  ['#/node/load', 'server', 'find.load', 'память ram процессор cpu температура тормозит график memory slow памʼять'],
  ['#/library/unknown', 'library', 'find.lib_unknown', 'исправить название обложка не узнали не тот фильм wrong title cover match не впізнали не той фільм', 'media'], ['#/library/folders', 'library', 'find.lib_folders', 'где искать фильмы библиотека путь сканировать path scan films бібліотека', 'media'],
  ['#/library/devices', 'library', 'find.lib_devices', 'телефон телевизор подключить код qr phone tv pair connect підключити google apple гугл эпл аккаунт войти вход увійти вхід обліковий запис account sign in', 'media'], ['#/library/trash', 'library', 'find.lib_trash', 'удалённые фильмы вернуть восстановить restore undelete deleted видалені повернути', 'media'],
  ['#/files', 'folder', 'files.title', 'загрузить скачать upload download', 'files'], ['#/tasks', 'system', 'task.title', 'история журнал history'],
];
const THINGS = ['library', 'network', 'server', 'system', 'pool', 'archive', 'disk', 'share', 'container', 'person', 'backup', 'versions', 'service', 'device'];

/** Of the tasks only what runs: nobody looks for a copy of last month here. */
/** Films are many: only the one whose page is open has its actions here. */
const openFilm = () => [refAt(location.hash.slice(2))].filter((r) => r?.startsWith('film/') && find(r));
const objects = () => [...openFilm(), ...THINGS.flatMap((k) => { try { return refs(k); } catch { return []; } }), ...tasks.running().map((x) => `task/${x.id}`)].filter((r) => nameOf(r));
const thing = (ref) => ({ key: hrefOf(ref), sign: signOf(ref), level: levelOf(ref), name: nameOf(ref), note: kindName(ref), href: hrefOf(ref) });
const kindName = (ref) => { const [kind, id] = parse(ref); return id === 'all' ? '' : t(`find.kind.${kind}`); };
const makers = () => createItems().filter((x) => !x.why).map((x) => ({ ...x, key: `make/${x.id}`, name: x.long || t('find.make', { what: x.label }), note: x.hint }));

/** Nobody looks for a service first: who types "ssh" wants the page where it is switched on. */
const late = (ref, r) => (r !== null && ref.startsWith('service/') ? r + 2.5 : r);
/** What is not installed yet, from the catalog: only by its own name, so it never stands before what is there. */
const shelf = (q) => (store.data('catalog')?.apps || []).filter((a) => !(store.data('apps')?.apps || []).some((x) => x.catalog === a.id)).map((a) => ({
  key: `catalog/${a.id}`, sign: 'container', level: 'off', name: a.title || a.id, note: t('find.install'), href: `#/catalog/${encodeURIComponent(a.id)}`, r: rank(q, a.title || a.id) ?? byEar(q, a.title || a.id),
}));

/** [[name of the group, [{ key, sign, level?, name, note, href | run, danger? }]], …], the best group first. */
export function search(text) {
  const q = norm(text);
  if (!q) {
    return [[t('find.do'), makers()], [t('find.things'), ['pool', 'library', 'container'].flatMap((k) => refs(k)).slice(0, 5).map(thing)]].filter((g) => g[1].length);
  }
  const all = objects();
  const found = best(all.map((ref) => { const x = thing(ref); return { ...x, r: late(ref, rank(q, x.name, x.note, KINDS[parse(ref)[0]]) ?? byEar(q, x.name)) }; }), 6);
  const acts = all.flatMap((ref) => {
    const own = nameOf(ref);
    return actionsOf(ref).flat().filter((x) => !x.why && !x.disabled && x.id !== 'open' && (x.run || x.href)).map((x) => ({
      // The server and its system can both be switched off; for a person it is one action.
      key: ['reboot', 'poweroff'].includes(x.id) ? x.id : `${ref}/${x.id}`, id: x.id, sign: signOf(ref), name: x.label, note: own, run: x.run, href: x.href, danger: x.danger,
      r: late(ref, rank(q, x.label, own, `${WORDS[`${parse(ref)[0]}/${x.id}`] || ''} ${kindName(ref)}`)),
    }));
  });
  const made = makers().map((x) => ({ ...x, r: rank(q, x.name, x.label, MAKE[x.id]) }));
  const pages = PLACES.filter((p) => !p[4] || store.features[p[4]]).map(([href, sign, key, words]) => ({ key: href, sign, name: t(key), note: '', href, r: rank(q, t(key), '', words) }));
  return [[t('find.things'), found], [t('find.actions'), few(best([...made, ...acts], 60)).slice(0, 6)], [t('find.pages'), best(pages, 4).filter((p) => !found.some((x) => x.key === p.key))], [t('find.shelf'), best(shelf(q), 3)]]
    .filter((g) => g[1].length).sort((a, b) => a[1][0].r - b[1][0].r);
}

/** Films and shows by name, as the media server finds them; with the other layout when there are none. */
async function filmsFor(text, signal) {
  for (const q of [text, ...otherLayouts(text)]) {
    const r = await get(`/api/v1/media/search?q=${encodeURIComponent(q)}&limit=20`, { signal });
    const got = r.items.filter((x) => ['movie', 'show'].includes(x.kind)).slice(0, 5);
    if (got.length) return got.map((x) => ({ key: `film/${x.id}`, sign: 'library', name: x.title, note: x.year ? String(x.year) : '', href: `#/library/${encodeURIComponent(x.id)}` }));
  }
  return [];
}

/** What was typed, else the same keys in the other layout. */
function look(text) {
  const got = search(text);
  if (got.length) return got;
  for (const other of otherLayouts(text)) { const g = search(other); if (g.length) return g; }
  return [];
}

let entry = null;
/** Opens the window; typing, arrows and Enter are all it takes. */
export function openFind(opener) {
  if (entry) return;
  closeMenus();
  const list = uid('hits');
  let hits = [];
  let at = 0;
  const box = h('ul.hits', { id: list, role: 'listbox', 'aria-label': t('find.found') });
  const told = h('p.vh', { role: 'status' });
  let films = []; // of the text that is typed now
  let asking = null; // the question about them: { stop, timer }
  const forget = () => { clearTimeout(asking?.timer); asking?.stop.abort(); asking = null; };
  function askFilms() {
    forget();
    films = [];
    const text = input.value.trim();
    if (text.length < 2 || !store.features.media) return;
    const mine = { stop: new AbortController() };
    mine.timer = setTimeout(async () => {
      let got = [];
      // Without the media server the rest is still found, and its own pages say what is wrong with it.
      try { got = await filmsFor(text, mine.stop.signal); } catch { /* none */ }
      if (asking !== mine) return;
      asking = null;
      films = got;
      const was = at;
      draw();
      if (was < hits.length) choose(was);
    }, 200);
    asking = mine;
  }
  const input = h('input', {
    type: 'text', role: 'combobox', 'aria-expanded': 'true', 'aria-controls': list, 'aria-autocomplete': 'list', 'aria-label': t('find.title'), placeholder: t('find.hint'),
    autocomplete: 'off', autocapitalize: 'off', spellcheck: 'false', enterkeyhint: 'go', 'data-testid': 'find-input',
    oninput: () => { at = 0; askFilms(); draw(); },
  });
  const choose = (n) => {
    at = n;
    for (const el of box.querySelectorAll('[role="option"]')) el.setAttribute('aria-selected', String(el.id === `${list}-${n}`));
    if (hits.length) input.setAttribute('aria-activedescendant', `${list}-${n}`); else input.removeAttribute('aria-activedescendant');
    document.getElementById(`${list}-${n}`)?.scrollIntoView({ block: 'nearest' });
  };
  const pick = (x) => {
    if (!x) return;
    // The window goes first: what follows may open one of its own, or a page that takes the focus.
    entry.close(null, true);
    if (x.href) { nav.focus = '#main h1'; location.hash = x.href; }
    else Promise.resolve().then(() => x.run()).catch(fail);
  };
  function draw() {
    const groups = look(input.value);
    // They come later than the rest, so they stand below it: nothing moves under the finger.
    if (films.length) groups.push([t('library.kind_video'), films]);
    hits = groups.flatMap((g) => g[1]);
    let n = 0;
    box.replaceChildren(...groups.map(([name, items]) => {
      const id = uid('gr');
      return h('li', { role: 'presentation' }, h('p.gr', { id }, name), h('ul', { role: 'group', 'aria-labelledby': id }, items.map((x) => {
        const i = n++;
        return h('li', { id: `${list}-${i}`, role: 'option', class: x.danger ? 'danger' : null, onclick: () => pick(x), onpointermove: () => { if (at !== i) choose(i); } },
          obj(x.sign, x.level || 'ok', 'x24'), h('b', x.name), x.note ? h('small', x.note) : null);
      })));
    }));
    const none = hits.length ? '' : asking ? t('find.looking') : t('find.none', { text: input.value.trim() });
    if (none) box.append(h('li.none.mut', { role: 'presentation' }, none));
    told.textContent = none;
    choose(0);
  }
  const keys = (ev) => {
    const step = { ArrowDown: 1, ArrowUp: -1 }[ev.key];
    if (step && hits.length) { ev.preventDefault(); choose((at + step + hits.length) % hits.length); } else if (ev.key === 'Enter' && !ev.isComposing) { ev.preventDefault(); pick(hits[at]); }
  };
  // The catalog is read only while somebody looks for something.
  const stop = store.features.apps ? store.subscribe(['catalog'], () => { if (entry && input.value) { const was = at; draw(); if (was < hits.length) choose(was); } }, { now: false }) : () => {};
  entry = openDialog({
    cls: 'finder', label: t('find.title'), testid: 'finder', opener, onClosed: () => { entry = null; stop(); forget(); },
    build: () => h('div', { onkeydown: keys }, h('label.q', icon('search'), input, h('kbd', { 'aria-hidden': 'true' }, 'Esc')), box, told),
  });
  draw();
}

/** Ctrl K and "/", unless another window asks something or a text is being typed. Returns what takes them away. */
export function findKeys() {
  const onKey = (ev) => {
    const typing = ev.target.closest?.('input, textarea, select, [contenteditable]');
    const k = (ev.ctrlKey || ev.metaKey) && !ev.altKey && !ev.shiftKey && ev.code === 'KeyK';
    const slash = ev.key === '/' && !ev.ctrlKey && !ev.metaKey && !ev.altKey && !typing;
    if (!k && !slash) return;
    if (!entry && document.querySelector('dialog[open]')) return;
    ev.preventDefault();
    if (entry) { if (k) closeAllDialogs(); } else openFind();
  };
  document.addEventListener('keydown', onKey);
  return () => document.removeEventListener('keydown', onKey);
}
/** The button in the line on top. */
export const findButton = () => h('button.find.glass', { type: 'button', 'aria-haspopup': 'dialog', 'aria-label': t('find.title'), 'aria-keyshortcuts': 'Control+K /', 'data-testid': 'find', onclick: (ev) => openFind(ev.currentTarget) },
  icon('search'), h('span', t('find.title')), h('kbd', { 'aria-hidden': 'true' }, /Mac|iPhone|iPad/.test(navigator.platform) ? '⌘ K' : 'Ctrl K'));
