// SPDX-License-Identifier: MPL-2.0
// All containers of the server, and the window "Установить" that opens from everywhere.
import { icon, obj, art, btn, go, table, nameCell, say as word, stale, old, listPage } from '../kit.js';
import { NEXT, many as several, serverBy, crumb, memory } from '../data.js';
import { say } from '../mockup.js';
import { few, gb } from './catalog.js';

const one = (c) => { const b = (t, d) => btn(t, d, { c: 'small' }); return c.s === 'bad' ? b('Дать 1 ГБ и запустить', `fix:${c.id}`) : c.s === 'off' ? b('Запустить', `power:on/${c.id}`) : NEXT[c.id] ? b('Обновить', `dialog:container/update/${c.id}`) : ''; };
const many = (n, a, b, c) => `${n} ${n % 10 === 1 && n % 100 !== 11 ? a : n % 10 > 1 && n % 10 < 5 && (n % 100 < 10 || n % 100 > 20) ? b : c}`;

export default {
  css: true,
  title: () => 'Контейнеры',
  crumbs: (c) => { const s = several(c.home) ? serverBy(c.home, c.object) : c.home.servers[0]; return s ? [crumb(s)] : []; },
  body({ home: h, state, object }) {
    const s = several(h) ? serverBy(h, object) : h.servers[0], on = s ? [s] : h.servers, list = on.flatMap((x) => x.containers), ill = list.filter((c) => c.s === 'bad'), used = list.reduce((a, c) => a + c.mem, 0);
    if (!list.length) return `<section class="begin"><div class="pic">${art.container('home')}</div><h1 class="t2">Приложений пока нет</h1><p class="mut">Фото с телефонов, умный дом, документы. Выберите, что поставить первым:</p>${few(h, 6, (x) => `dialog:catalog/install/${x.id}`)}<div class="go">${btn('Весь каталог', '#catalog', { c: 'main' })}${btn('Запустить своё', '#build')}</div></section>`;
    const up = list.filter((c) => NEXT[c.id]).length;
    const grid = table({ id: `boxes-${s?.id || 'all'}`, label: 'Контейнеры', rows: list, select: true, one,
        filters: [{ id: 'all', name: 'Все' }, { id: 'ok', name: 'Работают', test: (c) => c.s === 'ok' }, { id: 'bad', name: 'Не работают', test: (c) => c.s === 'bad' }, { id: 'off', name: 'Выключены', test: (c) => c.s === 'off' }, ...(up ? [{ id: 'up', name: 'Есть обновление', test: (c) => NEXT[c.id] }] : [])],
        cols: [{ id: 'name', name: 'Название', cell: (c) => nameCell(c, c.what), by: (c) => c.name }, ...(s ? [] : [{ id: 'srv', name: 'Сервер', opt: 1, cell: (c) => `<a class="b-link" href="#containers/${c.server}">${c.server}</a>`, by: (c) => c.server }]), { id: 's', name: 'Состояние', state: 1, cell: (c) => word(c.s, c.s === 'bad' ? 'Не хватило памяти' : c.word), by: (c) => ({ bad: 0, busy: 1, off: 3 }[c.s] ?? 2) },
          { id: 'port', name: 'Адрес', opt: 1, cell: (c) => (c.s === 'ok' ? `<button class="ln addr2" type="button" data-do="say:${c.name} открывается в новой вкладке"><span class="ipx">${serverBy(h, c.server).ip}:</span>${c.port}${icon('external-link')}</button>` : `<span class="mut">${c.port}</span>`), by: (c) => c.port },
          { id: 'cpu', name: '<span class="cpu-h">Процессор</span>', num: 1, opt: 1, cell: (c) => `<span class="cpu-c">${c.s === 'ok' ? c.cpu : 0} %</span>`, by: (c) => c.cpu }, { id: 'mem', name: 'Память', num: 1, opt: 1, cell: (c) => (c.mem ? gb(c.mem) : '0'), by: (c) => c.mem }] });
    if (state === 'error') return listPage({ title: 'Контейнеры', lead: `Показаны данные на ${h.lastSeen}`, body: `${stale('Служба приложений не отвечает', 'Сами приложения, скорее всего, работают: откройте любое по его адресу')}${old(grid)}` });
    return listPage({ title: 'Контейнеры', main: btn('Установить приложение', 'dialog:containers/install', { c: 'main', icon: 'add' }) + btn('Запустить своё', '#build', { c: 'quiet' }),
      lead: `${many(list.length, 'приложение', 'приложения', 'приложений')} ${s ? `на ${s.name}` : `на ${on.length} серверах`}. Вместе занимают ${gb(Math.round(used * 10) / 10)} памяти из ${memory(on).split(' из ')[1]}.${ill.length ? ` Не работает ${ill[0].name}: не хватило памяти.` : ''}`,
      body: grid });;
  },
  on: { cancel(id, b, { home: h, draw }) { const s = h.servers.find((x) => x.containers.some((c) => c.id === id)) || h.servers[0]; s.containers = s.containers.filter((c) => c.id !== id); const t = h.tasks.find((x) => x.s === 'busy' && x.what === 'Установка'); if (t) Object.assign(t, { s: 'ok', note: 'Отменено' }); location.hash = '#containers'; draw(); say('Установка отменена'); } },
  dialogs: {
    install: ({ home: h }) => ({ title: 'Что установить?', size: 'wide', body: `${few(h)}<ul class="doors"><li>${go('#catalog', `${icon('search')}<span><b>Весь каталог</b><small>15 приложений по разделам</small></span>${icon('chevron-right')}`, 'act')}</li><li>${go('#build', `${icon('edit')}<span><b>Своё приложение</b><small>Образ из сети или готовый файл Compose</small></span>${icon('chevron-right')}`, 'act')}</li></ul>`, bar: btn('Закрыть', 'close:') }),
  },
};
