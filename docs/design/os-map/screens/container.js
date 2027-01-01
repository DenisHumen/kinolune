// SPDX-License-Identifier: MPL-2.0
// One container: #container/<id> and the tabs access, limits, compose, log, details.
import { icon, obj, art, withMark, btn, page, section, facts, sheet, table, say as word, old, esc } from '../kit.js';
import { find, NEXT, tb, crumb, listHref } from '../data.js';
import { say, taskState } from '../mockup.js';
import { app, gb, door } from './catalog.js';
import { fileOf } from './build.js';
import { editor, wire, reset } from './_compose.js';
import { togs, tog, field, choice, points, cancel, wave, noise } from './_forms.js';

const box = (c) => find(c.home, 'container', c.object) || c.home.servers[0].containers[0];
const host = (h, c) => h.servers.find((s) => s.containers.includes(c)) || h.servers[0];
const lid = (c) => (c.s === 'bad' ? .5 : app(c.id)?.mem || 4);
/** What it sees, the box, where it opens. What is shut has a lock. */
const plan = (h, c) => `<div class="plan"><ul><li>${obj('folder', 'ok', 'x24')}<span><b>${c.data === 'Своя папка' ? 'Свои данные' : `«${c.data}»`}</b><small>видит</small></span></li><li class="shut">${icon('lock')}<span><b>Остальное</b><small>закрыто</small></span></li></ul><i></i>${withMark(art.container(c.glyph, c.s), c.s)}<i></i><ul><li>${icon('home')}<span><b>Порт ${c.port}</b><small>${c.s === 'ok' ? 'из дома' : 'пока закрыт'}</small></span></li><li class="shut">${icon('lock')}<span><b>Интернет</b><small>закрыт</small></span></li></ul></div>`;
const LOG = {
  paperless: [['14:01:02', 'Запуск paperless-web', ''], ['14:01:09', 'Проверка базы: всё на месте', ''], ['14:01:21', 'Разбор 48 новых документов', ''], ['14:01:34', 'Занято 498 МБ из 512 МБ', 'warn'], ['14:01:36', 'Остановлен системой: память закончилась (код 137)', 'bad'], ['14:01:36', 'Третья остановка за 10 минут, больше не запускаем', 'bad']],
  '': [['13:25:40', 'Разобрано новых фото: 214', ''], ['13:14:11', 'Принято с телефона «Анна»: 214 файлов', ''], ['04:10:02', 'Копия данных: готово', ''], ['04:09:30', 'База закрыта на время копии', ''], ['00:00:00', 'Новый день, журнал продолжается', ''], ['Вчера', 'Ответ сервиса карт шёл 4,2 секунды', 'warn']],
};
const lines = (list) => `<ol class="lines">${list.map(([t, m, s]) => `<li class="${s}"><time>${t}</time><span>${s === 'bad' ? '<span class="vh">Ошибка: </span>' : ''}${esc(m)}</span></li>`).join('')}</ol>`;
const log = (c) => LOG[c.id] || LOG[''].filter((x) => c.id === 'immich' || !/фото|телефон/.test(x[1]));

const TABS = {
  '': (c, h, s) => {
    if (c.s === 'busy') return `${section('Что происходит', `<ol class="stages"><li class="now"><b>Скачиваем приложение</b><small>${c.word.split(', ')[1]}, осталось меньше минуты</small></li><li><b>Готовим папку для данных</b><small>На хранилище media</small></li><li><b>Запускаем и ждём ответа</b><small>Адрес появится здесь сам</small></li></ol>`)}<p class="mut">Страницу можно закрыть: установка идёт на сервере.</p>`;
    const up = NEXT[c.id], on = c.s === 'ok';
    return `${c.s === 'bad' ? `<section class="cause"><h2>Почему остановился</h2><p>Paperless разбирал новые документы и дошёл до предела памяти в 512 МБ. Документы целы: он остановился, не успев их изменить.</p>${lines(log(c).slice(3, 5))}</section>` : ''}
    ${on ? `<div class="cols">${section('Процессор', `<p class="big"><b>${c.cpu} %</b> сейчас</p>${wave(noise(c.port % 97, Math.max(c.cpu, 1), c.id === 'immich' ? { 47: 30, 48: 4, 46: 24, 45: 9 } : { 30: 5 }), 40, `Процессор за сутки, сейчас ${c.cpu} %`)}`, { note: c.id === 'immich' ? 'Больше всего 34 % в 13:20, когда разбирал фото' : 'За сутки почти не менялся' })}${section('Память', `<p class="big"><b>${gb(c.mem)}</b> из ${gb(lid(c))}</p>${wave(noise(c.port % 61, c.mem * .9), Math.max(c.mem * 1.7, .2), `Память за сутки, сейчас ${gb(c.mem)}`)}`, { note: 'До предела далеко' })}</div>` : ''}
    ${section('Коротко', facts([
      ['globe', 'Адрес', on ? `${s.ip}:${c.port}, открыт только из дома` : `${s.ip}:${c.port}, заработает после запуска`, btn('Изменить', `dialog:container/address/${c.id}`, { c: 'small' })],
      ['folder', 'Папки', c.data === 'Своя папка' ? 'Только своя, остальных не видит' : `Своя и «${c.data}», остальных не видит`, btn('Открыть', `#container/${c.id}/access`, { c: 'small' })],
      ['copy', 'Копия данных', 'Сегодня в 04:10, хранится 14 дней', btn('Сделать', `start:Копия данных/container/${c.id}`, { c: 'small' })],
      ['download', 'Версия', up ? `${up[0]}, вышла ${up[1]}: ${up[2][0].toLowerCase()}${up[2].slice(1)}` : 'Стоит последняя, проверено сегодня', up ? btn('Обновить', `dialog:container/update/${c.id}`, { c: 'small' }) : ''],
    ]))}`;
  },
  access: (c, h, s) => `${section('Папки, которые видит', table({ id: `dirs-${c.id}`, label: 'Папки', rows: [{ key: 'own', sign: 'container', name: 'Свои данные', path: `/srv/pools/media/apps/${c.id}`, can: 'Читает и меняет', own: 1 }, ...(c.data === 'Своя папка' ? [] : [{ key: 'share', sign: 'folder', name: c.data, path: `/srv/pools/media/${c.data}`, can: c.id === 'paperless' ? 'Читает и меняет' : 'Только смотрит' }])],
    cols: [{ id: 'n', name: 'Папка', cell: (r) => `<span class="nm">${obj(r.sign, 'ok', 'x24')}<span><b>${r.name}</b><small>${r.path}</small></span></span>` }, { id: 'can', name: 'Что может', state: 1, cell: (r) => r.can }], one: (r) => (r.own ? '' : btn('Закрыть папку', `say:Папка «${r.name}» закрыта для ${c.name}`, { c: 'small' })) }), { side: btn('Открыть ещё папку', `dialog:container/folder/${c.id}`, { c: 'small' }) })}
    ${section('Кто может открыть', togs(tog('Все дома', `По адресу ${s.ip}:${c.port}`, true, `${c.name} снова открыт дома|${c.name} закрыт для всех`, { sign: icon('home') }), tog('Вне дома', '', false, '', { off: 'Нужен доступ вне дома. Включается в разделе «Сеть»', sign: icon('globe') })))}
    ${section('Что ещё разрешено', togs(tog('Выходить в интернет', 'За обновлениями и картами', true, '', { sign: icon('download') }), tog('Видеокарта', 'Быстрее разбирает фото и видео', c.id === 'immich', '', { sign: icon('cpu') })))}
    <p class="mut">Остальные папки, другие приложения и сама система закрыты всегда.</p>`,
  limits(c, h, s) {
    const cap = lid(c);
    return `${section('Память', `<div class="slide"><input type="range" min="0" max="5" step="1" value="${[.25, .5, 1, 2, 4, 8].indexOf(cap)}" aria-label="Память, не больше" aria-valuetext="${gb(cap)}" data-words="256 МБ|512 МБ|1 ГБ|2 ГБ|4 ГБ|8 ГБ"><output>${gb(cap)}</output></div><p class="marks" aria-hidden="true"><span>256 МБ</span><span>8 ГБ</span></p>`, { note: c.s === 'bad' ? 'Упёрся в предел 512 МБ и остановился. Этому приложению обычно хватает 1 ГБ' : `Сейчас занимает ${gb(c.mem)}. На сервере свободно ${gb(Math.round((s.mem[1] - s.mem[0]) * 10) / 10)}` })}
    ${section('Процессор', `<div class="slide"><input type="range" min="0" max="3" step="1" value="3" aria-label="Процессор, не больше" aria-valuetext="Без предела" data-words="1 ядро|2 ядра|3 ядра|Без предела"><output>Без предела</output></div><p class="marks" aria-hidden="true"><span>1 ядро</span><span>Без предела</span></p>`, { note: 'Предел нужен, если при просмотре фильмов приложение мешает' })}
    ${section('Запуск', togs(tog('Запускать вместе с сервером', 'И снова, если приложение упадёт', c.s !== 'off'), tog('Ждать хранилище', 'Не запускать, пока media не подключено', true)))}
    <div class="go">${btn('Сохранить', `say:Пределы сохранены, ${c.name} перезапущен`, { c: 'main', more: 'aria-disabled="true" data-keep' })}</div>`;
  },
  compose: (c, h, s, ctx) => `<div class="bar2"><p class="mut">Форма и файл Compose показывают одно и то же. После сохранения ${esc(c.name)} перезапустится.</p><span>${btn('Вернуть как было', 'undo:', { c: 'small', more: 'data-undo hidden' })}${btn('Сохранить', 'keep:', { c: 'small main', more: 'data-keep aria-disabled="true"' })}</span></div>${editor(ctx, fileOf(h, c.id, c.port), c.id)}`,
  log: (c) => `<div class="bar2"><div class="chips" role="group" aria-label="Показать"><button class="chip" type="button" data-do="logs:" aria-pressed="true">Всё</button><button class="chip" type="button" data-do="logs:bad" aria-pressed="false">Сбои и предупреждения</button></div><span>${btn('Скачать', 'say:Журнал сохранён в файл', { c: 'small', icon: 'download' })}</span></div><div data-log>${lines(log(c))}</div><p class="mut">Хранится 14 дней. Паролей в скачанном файле нет.</p>`,
  details: (c, h, s) => sheet([['Образ', `<code>${/image: (\S+)/.exec(fileOf(h, c.id))[1]}</code>`, 1], ['Отпечаток образа', '<code>sha256:4f1c9ab0…77e2</code>', 1], ['Данные', `<code>/srv/pools/media/apps/${c.id}</code>`, 1], ['Сеть', `Своя, ${c.id}-net`], ['Пользователь внутри', 'Свой, на сервере прав не имеет'], ['Номер последнего выхода', c.s === 'bad' ? '137, не хватило памяти' : '0'], ['Служба', `<code>app-${c.id}.service</code>`, 1], ['Лицензия', app(c.id)?.license || 'Неизвестна'], ['Установлен', c.s === 'busy' ? 'Сейчас' : '14 октября 2026 года']]),
};
const TEXT = { ok: (c) => `${c.what}. Всё, что он хранит, лежит у вас на media.`, bad: () => 'Не хватило памяти: предел 512 МБ, нужно около 1 ГБ. Документы целы.', off: (c) => `${c.what}. Данные на месте, запустить можно в любой момент.`, busy: () => 'Можно уйти с этой страницы: как только приложение ответит, оно появится в доме.' };

export default {
  css: true,
  title: (c) => box(c).name,
  crumbs: (c) => { const s = host(c.home, box(c)); return [crumb(s), ['Контейнеры', listHref(c.home, 'containers', s)]]; },
  node: (c) => `container/${box(c).id}`,
  body(ctx) {
    const h = ctx.home, c = box(ctx), s = host(h, c), tab = TABS[ctx.tab] ? ctx.tab : '';
    if (ctx.state === 'error') return page(h, { o: c, blind: 'Действия вернутся, когда служба ответит.', art: plan(h, { ...c, s: 'off' }), state: word('bad', 'Служба приложений не отвечает'), text: 'Само приложение, скорее всего, работает: попробуйте открыть его по адресу. Данные не тронуты.', main: btn('Повторить', 'again:', { c: 'main', icon: 'refresh' }) + btn('Открыть службы', '#system/services', { c: 'quiet' }), body: section('Последнее, что мы знаем', old(facts([['globe', 'Адрес', `${s.ip}:${c.port}`], ['folder', 'Папки', c.data === 'Своя папка' ? 'Только своя' : `Своя и «${c.data}»`], ['pulse', 'Состояние', c.word]])), { note: `Данные на ${h.lastSeen}` }) });
    const lead = ['limits', 'compose'].includes(tab) ? '' : 'main', main = { ok: btn(`Открыть ${c.name}`, `say:${c.name} открывается в новой вкладке`, { c: lead, icon: 'external-link' }), bad: btn('Дать 1 ГБ и запустить', `fix:${c.id}`, { c: lead }), off: btn('Запустить', `power:on/${c.id}`, { c: lead, icon: 'play' }), busy: '' }[c.s];
    return page(h, { o: c, tab, art: plan(h, c), state: word(c.s, c.s === 'ok' ? (c.fresh ? 'Работает, открыт из дома' : 'Работает 23 дня') : c.word), text: TEXT[c.s](c), main, tabs: c.s === 'busy' ? [] : [['', 'Обзор'], ['access', 'Доступ'], ['limits', 'Пределы'], ['compose', 'Настройки'], ['log', 'Журнал'], ['details', 'Подробности']], body: TABS[tab](c, h, s, ctx) });
  },
  ready(main) {
    wire(main, (n, ch) => { const k = main.querySelector('.bar2 [data-keep]'); k.setAttribute('aria-disabled', String(!ch || !!n)); main.querySelector('[data-undo]').hidden = !ch; });
    main.querySelectorAll('[type=range]').forEach((r) => { const w = r.dataset.words.split('|'); r.oninput = () => { r.nextElementSibling.textContent = w[r.value]; r.setAttribute('aria-valuetext', w[r.value]); main.querySelector('[data-keep]').removeAttribute('aria-disabled'); }; });
  },
  on: {
    logs(x, b, ctx) { b.parentElement.querySelectorAll('.chip').forEach((y) => y.setAttribute('aria-pressed', String(y === b))); document.querySelector('[data-log]').innerHTML = lines(log(box(ctx)).filter((l) => !x || l[2])); },
    undo(_, b, ctx) { reset(); ctx.draw(); }, keep(_, b, ctx) { const n = box(ctx).name; reset(); ctx.draw(); say(`Сохранено, ${n} перезапущен`); },
  },
  dialogs: {
    folder: (ctx) => { const c = box(ctx); return { title: `Какую папку открыть для ${c.name}?`, body: `${choice('dir', ctx.home.servers[0].folders.map((f) => [f.name, `${tb(f.size)}, ${f.files}`, f.name === c.data ? 'Уже открыта' : '', obj('folder', 'ok', 'x24')]), ctx.home.servers[0].folders.findIndex((f) => f.name !== c.data))}${togs(tog('Разрешить менять и удалять', 'Если выключено, приложение только смотрит', false, 'Приложение сможет менять файлы|Приложение будет только смотреть'))}`, bar: cancel() + btn('Открыть папку', `say:Папка открыта, ${c.name} перезапущен`, { c: 'main' }) }; },
    address(ctx) {
      const c = box(ctx), s = host(ctx.home, c);
      return { title: `Адрес ${c.name}`, body: `${field('Порт', c.port, { hint: `Откроется по адресу ${s.ip}:${c.port}`, more: 'inputmode="numeric" autofocus data-port' })}<p class="mut">Старый адрес перестанет работать. Поменяйте его в закладках и в приложении на телефоне.</p>`, bar: cancel() + btn('Сменить адрес', `say:${c.name} перезапущен с новым адресом`, { c: 'main', more: 'data-ok' }),
        ready(w) { const i = w.querySelector('[data-port]'), f = i.closest('.fld'), n = f.querySelector('small'); i.oninput = () => { const v = +i.value, d = door(ctx.home, v, c.id), bad = !/^\d+$/.test(i.value) || v > 65535 || v < 1 ? 'Порт: число от 1024 до 65535' : v < 1024 ? 'Порты до 1024 держит сама система' : d.by ? `Порт ${v} занял ${d.by}. Свободен ${d.port}` : ''; f.classList.toggle('wrong', !!bad); n.className = bad ? 'er' : ''; n.textContent = bad || `Откроется по адресу ${s.ip}:${v}`; i.setAttribute('aria-invalid', String(!!bad)); w.querySelector('[data-ok]').setAttribute('aria-disabled', String(!!bad)); }; } };
    },
    update: (ctx) => { const c = box(ctx), up = NEXT[c.id] || ['1', '2', '']; return { title: `Обновить ${c.name}?`, body: `<p class="sum"><span>Версия</span><b>${up[0]} → ${up[1]}</b></p><p>${up[2]}.</p>${points([['copy', 'Сначала сохраним копию данных'], ['clock', `${c.name} не будет отвечать около минуты`], ['history', 'Не запустится или перестанет отвечать, вернём прежнюю версию вместе с данными']])}`, bar: cancel() + btn('Обновить', `start:Обновление до ${up[1]}/container/${c.id}`, { c: 'main', more: 'data-go' }), ready(w) { w.querySelector('[data-go]').addEventListener('click', () => setTimeout(() => w.close(), 0)); } }; },
    move: (ctx) => { const c = box(ctx), ps = ctx.home.servers[0].pools; return { title: `Куда перенести данные ${c.name}?`, body: `${choice('p', ps.map((p, i) => [p.name, i ? `Свободно ${tb(p.size - p.used)}. Один диск, без защиты от поломки` : '', i ? '' : 'Данные уже здесь', obj('pool', 'ok', 'x24')]), 1)}${points([['clock', 'Около 2 минут, всё это время приложение не отвечает'], ['check', 'Старые данные удалим, только когда новые проверены']])}`, bar: cancel() + btn('Перенести', `start:Перенос данных/container/${c.id}`, { c: 'main', more: 'data-go' }), ready(w) { w.querySelector('[data-go]').addEventListener('click', () => setTimeout(() => w.close(), 0)); } }; },
  },
};
