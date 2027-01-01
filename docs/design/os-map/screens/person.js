// SPDX-License-Identifier: MPL-2.0
// One person: #person/<id> and its tabs folders, devices, log. Windows: role, password.
import { icon, art, btn, page, section, facts, table, say, empty, failed, esc } from '../kit.js';
import { find } from '../data.js';
import { open, draw, say as tell, taskState } from '../mockup.js';
import { hands, notFound, choice, seg, plural } from './_storage.js';
import { MAY, foldersOf, allow, code } from './people.js';

const get = (ctx) => find(ctx.home, 'person', ctx.object), none = notFound('person', '#people', 'Все люди');
const devicesOf = (h, p) => h.devices.filter((d) => d.who === p.id);
const AGE = ['Мультфильмы и семейное', 'До 12 лет', 'До 16 лет', 'Без ограничений'];
const rights = (h, p) => (p.id === 'anna' ? `<p class="mut">Вы управляете системой, поэтому открыты все папки.</p>` : `<p class="mut">«Менять» значит класть, переименовывать и удалять файлы. Закрытую папку ${esc(p.name)} не увидит вовсе.</p>`) + `<ul class="b-may">${foldersOf(h).map((f) => `<li>${art.folder(f.posters, f.glyph)}<span><b><a href="#share/${f.id}">${esc(f.name)}</a></b><small>${f.files}</small></span>${p.id === 'anna' ? '<span class="mut b-own">Менять</span>' : seg(`may-${f.id}`, MAY, h.access[f.id]?.[p.id] || '', `Папка «${f.name}»`)}</li>`).join('')}</ul>`;

const TABS = {
  '': (h, p) => { const d = devicesOf(h, p), me = p.id === 'anna', child = p.word === 'Детский доступ', age = p.age ?? (child ? 1 : 3); return `${section('Папки', `<ul class="b-tiles">${foldersOf(h).map((f) => { const v = me ? 'edit' : h.access[f.id]?.[p.id] || ''; return `<li class="${v ? '' : 'shut'}"><a href="#person/${p.id}/folders">${art.folder(v ? f.posters : [], f.glyph, v ? 'ok' : 'off')}<b>${esc(f.name)}</b><small>${v ? MAY.find((x) => x[0] === v)[1] : 'Закрыта'}</small></a></li>`; }).join('')}</ul>`, { side: me ? '' : btn('Изменить доступ', `#person/${p.id}/folders`, { c: 'small' }) })}
    ${section('Вход', facts([
      ['key', 'Пароль', p.fresh ? 'Ещё не придуман: ждём, когда человек откроет ссылку' : me ? 'Сменён 12 марта 2025' : 'Человек придумал его сам, вам он не виден', p.fresh ? btn('Показать код', `dialog:people/code/${p.id}`, { c: 'small' }) : btn('Сменить', `dialog:person/password/${p.id}`, { c: 'small' })],
      ['movie', 'Фильмы по возрасту', AGE[age], me ? '' : btn('Изменить', `dialog:person/role/${p.id}`, { c: 'small' })],
      ['television', 'Устройства', d.length ? `${plural(d.length, 'устройство', 'устройства', 'устройств')}${d.some((x) => x.on) ? `, сейчас на связи ${d.filter((x) => x.on).length}` : ', сейчас не на связи'}` : 'Ни одного', btn(d.length ? 'Открыть' : 'Подключить', d.length ? `#person/${p.id}/devices` : 'dialog:home/connect', { c: 'small' })],
      ['settings', 'Управление системой', me ? 'Да: диски, папки, люди, обновления' : 'Нет. Этот сайт человеку не откроется']]))}`; },
  folders: rights,
  devices: (h, p) => { const d = devicesOf(h, p); return d.length ? `${table({ id: `dev-${p.id}`, label: 'Устройства', rows: d.map((x) => ({ ...x, key: x.id })), one: (x) => btn('Выйти', `leave:${x.id}`, { c: 'small' }), cols: [{ id: 'n', name: 'Устройство', cell: (x) => `<span class="nm plain">${icon(x.glyph)}<span><b>${x.name}</b><small>${x.what}</small></span></span>`, by: (x) => x.name }, { id: 'at', name: 'На связи', state: 1, cell: (x) => x.at }] })}${btn('Подключить ещё одно', 'dialog:home/connect', { icon: 'qr-code' })}` : empty(art.folder([], 'qr-code'), 'Устройств пока нет', 'Телефон, телевизор и компьютер входят по QR-коду', btn('Подключить устройство', 'dialog:home/connect')); },
  log: (h, p) => table({ id: `plog-${p.id}`, label: 'Журнал', rows: [...h.tasks.filter((t) => t.name === p.name), ...devicesOf(h, p).slice(0, 2).map((d) => ({ at: '30 дек., 22:05', what: `Вход: ${d.name}`, who: p.name, s: 'ok', note: 'Готово' })), { at: p.fresh ? `Сегодня, ${h.now}` : '12 марта 2025', what: 'Человек добавлен', who: 'Анна', s: 'ok', note: 'Готово' }].map((t, i) => ({ ...t, kind: '', key: i })), cols: [{ id: 'what', name: 'Событие', cell: (t) => `<span class="nm plain"><span><b>${esc(t.what)}</b><small>${t.at}</small></span></span>` }, { id: 'who', name: 'Кто', opt: 1, cell: (t) => t.who }, { id: 's', name: 'Итог', state: 1, cell: taskState }] }),
};

export default {
  title: (ctx) => get(ctx)?.name || none.title(),
  crumbs: () => [['Люди', '#people']],
  node: () => 'people',
  body(ctx) {
    const h = ctx.home, p = get(ctx); if (!p) return none.body(); const tab = TABS[ctx.tab] ? ctx.tab : '', n = devicesOf(h, p).length;
    if (ctx.state === 'error') return page(h, { o: p, blind: 'Действия вернутся, когда список людей снова прочитается.', art: art.person(p.name[0]), state: say('bad', 'Не удалось прочитать'), text: 'Войти по-прежнему можно, доступ не изменился.', main: btn('Повторить', 'again:', { c: 'main', icon: 'refresh' }), tabs: [['', 'Обзор']], tab: '', body: failed('Не удалось прочитать данные человека', 'Служба входа не ответила за 10 секунд') });
    return page(h, { o: p, tab, art: art.person(p.name[0]), state: say(p.fresh ? 'off' : 'ok', p.fresh ? 'Ждём первого входа' : p.word), text: p.id === 'anna' ? 'Это вы. Открыты все папки и все настройки.' : p.folders === 'Папок нет' ? 'Ни одна папка не открыта.' : `Открыто: ${p.folders}.`, main: p.fresh ? btn('Показать код для входа', `dialog:people/code/${p.id}`, { c: 'main' }) : btn('Подключить устройство', 'dialog:home/connect', { c: 'main' }), tabs: [['', 'Обзор'], ['folders', 'Папки'], ['devices', 'Устройства', n], ['log', 'Журнал']], body: TABS[tab](h, p) });
  },
  ready(main, ctx) { main.onchange = (e) => { const n = e.target.name || ''; if (!n.startsWith('may-')) return; const f = n.slice(4), h = ctx.home, was = h.access[f][ctx.object] || '', v = e.target.value, p = get(ctx), dir = foldersOf(h).find((x) => x.id === f).name, put = (x) => { allow(h, p.id, f, x); return draw(); }; put(v).then(() => document.querySelector(`[name="${n}"][value="${v}"]`)?.focus()); tell({ '': `«${dir}» закрыта`, view: `«${dir}»: можно смотреть`, edit: `«${dir}»: можно менять файлы` }[v], () => put(was)); }; },
  on: { leave(id, _, ctx) { const h = ctx.home, d = h.devices.find((x) => x.id === id), was = h.devices; h.devices = h.devices.filter((x) => x !== d); draw(); tell(`${d.name}: вход закрыт`, () => { h.devices = was; draw(); }); } },
  dialogs: {
    role(ctx) { const p = find(ctx.home, 'person', ctx.arg[0]), on = p.age ?? (p.word === 'Детский доступ' ? 1 : 3); return { title: `Что можно смотреть: ${esc(p.name)}`, body: `<ul class="picks">${AGE.map((t, i) => choice({ name: 'a', value: i, title: t, note: ['Только отмеченное для всей семьи', 'Остальное в медиатеке не видно', 'Остальное в медиатеке не видно', 'Вся медиатека'][i], on: i === on })).join('')}</ul><p class="mut">Фильм без возрастной отметки ребёнок не увидит, пока вы его не разрешите.</p>`, bar: btn('Отмена', 'close:') + btn('Сохранить', 'b:', { c: 'main' }), ready(w) { hands(() => { p.age = +w.querySelector(':checked').value; w.close(); draw(); tell(`${p.name}: ${AGE[p.age].toLowerCase()}`); }); } }; },
    remove(ctx) {
      const h = ctx.home, p = find(h, 'person', ctx.arg[0]), n = devicesOf(h, p).length;
      return { title: `Удалить: ${esc(p.name)}?`, c: 'grave', body: `<ul class="points"><li>${icon('sign-out')}<span>${n ? `Вход закроется на ${n === 1 ? 'его устройстве' : `всех устройствах, их ${n}`}` : 'Войти больше не получится'}</span></li><li>${icon('history')}<span>Отметки о просмотре и настройки пропадут, вернуть их нельзя</span></li><li>${icon('check')}<span>Файлы в общих папках останутся</span></li></ul><label class="field"><span>Чтобы подтвердить, введите имя: <b>${esc(p.name)}</b></span><input type="text" name="n" autocomplete="off"></label><label class="field"><span>Ваш пароль</span><input type="password" name="w" autocomplete="current-password"></label>`,
        bar: btn('Отмена', 'close:', { more: 'autofocus' }) + btn('Удалить человека', 'b:', { c: 'danger', more: 'aria-disabled="true"' }),
        ready(w) { const q = (x) => w.querySelector(`[name=${x}]`).value, ok = () => q('n').trim() === p.name && !!q('w'); w.querySelector('.in').oninput = () => w.querySelector('.danger').setAttribute('aria-disabled', String(!ok())); hands(() => { if (!ok()) return; w.close(); foldersOf(h).forEach((f) => allow(h, p.id, f.id, '')); h.people = h.people.filter((x) => x !== p); h.devices = h.devices.filter((d) => d.who !== p.id); if (location.hash.startsWith(`#person/${p.id}`)) location.hash = '#people'; else draw(); tell(`Удалено: ${p.name}`); }); } };
    },
    password(ctx) {
      const p = find(ctx.home, 'person', ctx.arg[0]), me = p.id === 'anna', own = '<label class="field"><span>Новый пароль</span><input type="password" name="new" autocomplete="new-password" aria-describedby="pw-h"></label><p class="mut" id="pw-h">Не короче 10 знаков. Три случайных слова запомнить легче всего</p>';
      return { title: me ? 'Сменить свой пароль' : `Новый пароль: ${esc(p.name)}`, body: me ? `<label class="field"><span>Нынешний пароль</span><input type="password" name="was" autocomplete="current-password" autofocus></label>${own}<p class="mut">Другие ваши устройства попросят войти заново.</p>` : `<ul class="picks">${choice({ name: 'how', value: 'self', title: 'Пусть придумает сам', note: 'Покажем код: человек откроет его на телефоне', on: true, end: '<small class="b-end">Советуем</small>' })}${choice({ name: 'how', value: 'now', title: 'Задать сейчас', note: 'Потом скажите пароль человеку' })}</ul><div class="b-live" hidden>${own}</div><p class="mut">На всех устройствах человека понадобится войти заново.</p>`,
        bar: btn('Отмена', 'close:') + btn(me ? 'Сменить пароль' : 'Дальше', 'b:', { c: 'main' }),
        ready(w) {
          const box = w.querySelector('.b-live'), i = w.querySelector('[name=new]'), old = w.querySelector('[name=was]'), yes = w.querySelector('.main'), now = () => me || w.querySelector(':checked').value === 'now', good = () => !now() || (i.value.length >= 10 && (!old || old.value));
          const check = () => { if (box) box.hidden = !now(); yes.firstElementChild.textContent = now() ? 'Сменить пароль' : 'Показать код'; yes.setAttribute('aria-disabled', String(!good())); };
          w.querySelector('.in').oninput = check; w.querySelector('.in').onchange = check; check();
          hands(() => { if (!good()) return; if (now()) { w.close(); tell('Пароль сменён'); } else open({ ...code(ctx.home, p.name), bar: btn('Готово', 'close:', { c: 'main' }) }); });
        } };
    },
  },
};
