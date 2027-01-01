// SPDX-License-Identifier: MPL-2.0
// A media archive: disks of different sizes, films lie on them whole, the biggest disk protects the others (mergerfs, SnapRAID).
// #archive/<id> and its tabs disks, log, details; the state "many files are gone, what happened?".
import { obj, btn, section, facts, sheet, table, nameCell, say, bar, tb, ofSize, diskName, actList, failed, FILM, esc } from '../kit.js';
import { taskState } from '../mockup.js';
import { archiveOf, archiveActions, notFound, hearth, plural, drawing } from './_storage.js';

const get = (ctx) => archiveOf(ctx.home, ctx.object);
const none = notFound('pool', '#pools', 'Все хранилища');
const gb = (n) => `${n} ГБ`;

const TABS = {
  '': (p) => `${p.fresh?.length ? section('Ждут защиты', `<ul class="b-wait">${p.fresh.map(([f, t, n]) => `<li><img src="${FILM}${f}-poster.jpg" alt="" width="40" height="60"><span><b>${t}</b><small>${gb(n)}, на диске ${n > 30 ? 6 : 7}</small></span></li>`).join('')}</ul>`, { side: btn('Защитить сейчас', `archsync:${p.id}`, { c: 'small' }), note: `Сегодня добавлено ${gb(p.fresh.reduce((a, x) => a + x[2], 0))}. Сломается диск до ночи, и эти фильмы придётся скопировать снова` }) : ''}
    ${section('Место на дисках', `<ul class="b-fill">${p.disks.map((d) => `<li>${obj('disk', d.s)}<b>${diskName(d)}</b>${d.role ? '<span class="mut">Защищает остальные, файлов нет</span>' : `<span>${bar(d.fill)}</span>`}<small>${d.role ? tb(d.size) : `${tb(d.size * d.fill)} из ${tb(d.size)}`}</small></li>`).join('')}</ul>`, { note: `Занято ${ofSize(p)}. Новый фильм ложится туда, где уже есть его папка` })}
    ${section('Забота о файлах', facts([['shield', 'Защита новых файлов', p.held ? 'Остановлена: ждёт вашего ответа' : 'Каждую ночь в 04:00. Последняя сегодня, заняла 12 минут'], ['shield-check', 'Проверка', 'Каждую неделю двадцатая часть архива. Ошибок нет'], ['copy', 'Резервная копия', 'Нет. Случайно удалённый фильм можно вернуть только до ночи', btn('Настроить', 'dialog:backups/create', { c: 'small' })]]))}`,
  disks: (p) => table({ id: `arch-${p.id}`, label: `Диски архива ${p.name}`, rows: p.disks, cols: [{ id: 'bay', name: 'Диск', cell: (d) => nameCell(d, `${d.model}, ${d.sn}`), by: (d) => d.bay }, { id: 'role', name: 'Что делает', state: 1, cell: (d) => (d.role ? 'Защищает остальные' : 'Хранит фильмы'), by: (d) => d.role || '' }, { id: 'size', name: 'Размер', num: 1, opt: 1, cell: (d) => tb(d.size), by: (d) => d.size }, { id: 'f', name: 'Свободно', num: 1, opt: 1, cell: (d) => (d.role ? '' : tb(d.size * (1 - d.fill))), by: (d) => (d.role ? 0 : d.size * (1 - d.fill)) }, { id: 't', name: 'Нагрев', num: 1, opt: 1, cell: (d) => `${d.temp} °C`, by: (d) => d.temp }] }),
  log: (p, h) => table({ id: `alog-${p.id}`, label: 'Журнал архива', rows: [...h.tasks.filter((t) => t.name === p.name), ...(p.held ? [{ at: 'Сегодня, 04:00', what: 'Ночная защита', who: 'По расписанию', s: 'bad', note: `Пропало файлов: ${p.held}. Ждёт ответа` }] : [{ at: 'Сегодня, 04:00', what: 'Ночная защита', who: 'По расписанию', s: 'ok', note: 'Готово за 12 минут' }]), { at: 'Вчера, 04:00', what: 'Ночная защита', who: 'По расписанию', s: 'ok', note: 'Новых файлов не было' }, { at: '27 дек., 05:00', what: 'Проверка части архива', who: 'По расписанию', s: 'ok', note: 'Ошибок нет' }].map((t, i) => ({ ...t, kind: '', key: i })), cols: [{ id: 'what', name: 'Событие', cell: (t) => `<span class="nm plain"><span><b>${t.what}</b><small>${t.at}</small></span></span>` }, { id: 'who', name: 'Кто начал', opt: 1, cell: (t) => t.who }, { id: 's', name: 'Ход или итог', state: 1, cell: taskState }] }),
  details: (p) => sheet([['Устройство', 'mergerfs и SnapRAID'], ['Путь', `<code>/var/srv/media/${p.name}</code>`, 1], ['Файловая система дисков', 'btrfs, у каждого своя'], ['Сырой объём дисков', tb(p.disks.reduce((n, d) => n + d.size, 0))], ['Защита', 'Каждую ночь в 04:00'], ['Проверка', '5 % архива раз в неделю']]),
};

export default {
  title: (ctx) => get(ctx)?.name || none.title(),
  crumbs: (ctx) => [[hearth(ctx.home).name, `#server/${hearth(ctx.home).id}`], ['Хранилища', '#pools']],
  node: (ctx) => `pool/${ctx.object}`,
  body(ctx) {
    const h = ctx.home, p = get(ctx); if (!p) return none.body();
    const tab = TABS[ctx.tab] ? ctx.tab : '', lost = ctx.state === 'error', tabs = lost ? [['', 'Обзор']] : [['', 'Обзор'], ['disks', 'Диски', p.disks.length], ['log', 'Журнал'], ['details', 'Подробности']];
    const words = p.held ? [say('warn', `Пропало ${plural(p.held, 'файл', 'файла', 'файлов')}`), 'Вчера вечером они были, ночью сервер их не нашёл и остановил защиту. Пока она стоит, файлы можно вернуть.', btn('Вернуть файлы', `start:Возврат пропавших файлов/pool/${p.id}`, { c: 'main' }) + btn('Я удалил их сам', `dialog:archive/forget/${p.id}`)]
      : lost ? [say('bad', 'Не удалось прочитать'), 'Файлы на месте: сервер их не менял.', btn('Повторить', 'again:', { c: 'main', icon: 'refresh' })]
      : [say('ok', p.fresh.length ? `Работает, ${plural(p.fresh.length, 'фильм ждёт', 'фильма ждут', 'фильмов ждут')} защиты` : 'Работает, все файлы под защитой'), 'Фильмы лежат на дисках целиком. Сломается один диск, сервер вернёт его файлы на новый.', btn('Положить фильмы', 'dialog:home/films', { c: 'main' })];
    return `<div class="page"><div class="col"><section class="head"><div class="pic">${drawing(p)}</div><div class="words"><h1>${esc(p.name)}</h1><p class="state">${words[0]}</p><p class="mut">${words[1]}</p><div class="go">${words[2]}${p.held ? '' : btn('Все действия', `sheet:pool/${p.id}`, { c: 'quiet less', more: 'aria-haspopup="menu"' })}</div><p class="tech">Медиа-архив, ${ofSize(p)}</p></div></section>
      <nav class="tabs" aria-label="Разделы: ${esc(p.name)}">${tabs.map(([id, n, c], i) => `<a href="#archive/${p.id}${i ? `/${id}` : ''}" ${id === tab ? 'aria-current="page"' : ''}>${n}${c ? `<span>${c}</span>` : ''}</a>`).join('')}</nav><div class="body">${lost ? failed('Не удалось прочитать архив', 'Служба архивов не ответила за 10 секунд') : TABS[tab](p, h)}</div></div>
      <aside class="side" aria-label="Что можно сделать"><h2>Что можно сделать</h2>${lost ? '<p class="mut">Действия вернутся, когда сервер снова увидит диски.</p>' : actList(archiveActions(h, p))}</aside></div>`;
  },
  dialogs: {
    forget(ctx) { const p = archiveOf(ctx.home, ctx.arg[0]); return { title: 'Удалены намеренно?', c: 'grave', body: `<p>Сервер забудет ${plural(p.held || 0, 'файл', 'файла', 'файлов')}. Вернуть их после этого будет нельзя.</p><ul class="b-wait b-gone">${[['cosmos-laundromat', 'Космическая прачечная', 'Папка целиком'], ['caminandes', 'Каминандес', '3 серии'], ['tears-of-steel', 'Слёзы стали', 'Папка целиком']].map(([f, t, n]) => `<li><img src="${FILM}${f}-poster.jpg" alt="" width="40" height="60"><span><b>${t}</b><small>${n}</small></span></li>`).join('')}</ul><p class="mut">И ещё ${p.held - 5} файлов. Список целиком есть в журнале.</p><label class="field"><span>Ваш пароль</span><input type="password" data-must="*" autocomplete="current-password"></label>`, bar: btn('Отмена', 'close:', { more: 'autofocus' }) + btn('Забыть эти файлы', 'say:Ночная защита продолжится в 04:00', { c: 'danger', more: 'aria-disabled="true" data-yes' }) }; },
  },
};
