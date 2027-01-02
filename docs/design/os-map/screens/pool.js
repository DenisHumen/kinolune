// SPDX-License-Identifier: MPL-2.0
// The page of a pool: #pool/<id> and its tabs disks, folders, versions, log, details.
import { icon, obj, art, withMark, btn, go, page, niche, usage, section, facts, sheet, table, nameCell, say, empty, ring, tb, ofSize, diskName, stale, old, esc } from '../kit.js';
import { find, diskRef, upper, serverBy, crumb, listHref } from '../data.js';
import { taskState } from '../mockup.js';

const pool = (ctx) => find(ctx.home, 'pool', ctx.object) || ctx.home.servers[0].pools[0];
const TEXT = {
  warn: (p, d) => `За месяц на ${d.bay ? 'нём' : `диске ${d.tail}`} появилось 24 сбойных места. ${p.disks.length > 1 ? 'Файлы целы: у каждого есть вторая копия на другом диске.' : 'Второй копии файлов здесь нет.'}`,
  busy: (p) => `Новый диск принимает файлы, осталось около 5 часов. Всё доступно. Когда старый можно будет вынуть, сервер скажет${p.swap.old.bay ? ' и мигнёт его лампой' : ''}.`,
  ok: (p) => (p.disks.length > 1 ? 'Каждый файл лежит на двух дисках. Сломается один, файлы останутся.' : 'Файлы лежат в одном месте. Сломается диск, они пропадут: держите копию или добавьте второй диск.'),
};
const month = (p) => (p.size - p.used) / .24;

const TABS = {
  '': (p, h) => {
    const free = p.size - p.used, first = p.used < .01, run = Math.round(month(p));
    const parts = [...p.folders.filter((f) => f.size).map((f) => [f.name, f.size]), ...p.other];
    return `${section('Место', usage(parts, p.size, free), { note: first ? `Свободно почти всё: ${tb(p.size)}` : `Занято ${ofSize(p)}. ${run > 24 ? 'При нынешнем темпе хватит больше чем на два года' : `При нынешнем темпе хватит примерно на ${run} месяцев`}` })}
    ${p.folders.length ? section('Что здесь лежит', `<ul class="shelf">${p.folders.map((f) => `<li data-obj="share/${f.id}"><a href="#share/${f.id}">${art.folder(f.posters, f.glyph)}<b>${f.name}</b><small>${f.size ? `${tb(f.size)}, ` : ''}${f.files[0].toLowerCase()}${f.files.slice(1)}</small></a></li>`).join('')}<li>${go(`dialog:shares/create/${p.id}`, `<span class="art-slot">${icon('add')}</span><b>Создать папку</b><small>Для музыки, работы, чего угодно</small>`, 'quiet')}</li></ul>`) : p.id === 'archive' ? section('Что здесь лежит', `<ul class="shelf"><li><a href="#backups">${art.folder([], 'history')}<b>Резервные копии</b><small>${tb(p.used)}, «Семья» и «Фото»</small></a></li></ul>`) : ''}
    ${section('Забота о файлах', facts([
      ['shield-check', 'Проверка файлов', first ? 'Первая будет в ночь на субботу' : 'Вчера, ошибок нет. Следующая 1 февраля', btn('Проверить', `start:Проверка файлов/pool/${p.id}`, { c: 'small' })],
      ['history', 'Прошлые версии', first ? 'Появятся после первых файлов' : 'Каждый час, хранятся 30 дней', btn('Открыть', `#pool/${p.id}/versions`, { c: 'small' })],
      ...(p.id === 'media' ? [['copy', 'Резервная копия', first ? 'Не настроена. Защита дисков не спасёт от случайного удаления' : 'Фото и Семья копируются на archive. Фильмы не копируются', btn('Настроить', 'dialog:backups/create', { c: 'small' })]] : []),
    ]))}`;
  },
  disks: (p, h, s) => `${table({ id: `disks-${p.id}`, label: `Диски хранилища ${p.name}`, rows: [...p.disks, ...(p.swap ? [p.swap.fresh] : [])], select: true, one: (d) => (d.s === 'warn' ? btn('Заменить', `dialog:pool/swap/${p.id}`, { c: 'small' }) : ''),
    cols: [{ id: 'bay', name: p.disks[0].bay ? 'Отсек' : 'Диск', cell: (d) => nameCell(d, `${d.model}, ${d.sn}`), by: (d) => d.bay || d.tail }, { id: 's', name: 'Состояние', state: 1, cell: (d) => say(d.s, d.word), by: (d) => d.word }, { id: 'size', name: 'Размер', num: 1, opt: 1, cell: (d) => tb(d.size), by: (d) => d.size }, { id: 't', name: 'Нагрев', num: 1, opt: 1, cell: (d) => `${d.temp} °C`, by: (d) => d.temp }, { id: 'age', name: 'Служит', num: 1, opt: 1, cell: (d) => d.age, by: (d) => parseInt(d.age, 10) || 0 }] })}
    ${s.free.length ? section('Свободные диски', facts(s.free.map((d) => [obj('disk', 'ok', 'x24'), diskName(d), `${d.model}, ${tb(d.size)}, ни в одном хранилище`, btn('Добавить сюда', `dialog:pool/add/${p.id}`, { c: 'small' })]))) : ''}
    ${p.disks.some((d) => !d.bay) ? `<p class="mut">Номеров отсеков сервер не знает. ${btn('Подписать отсеки', `dialog:server/bays/${s.id}`, { c: 'small' })}</p>` : ''}`,
  folders: (p) => (p.folders.length ? table({ id: `folders-${p.id}`, label: `Папки хранилища ${p.name}`, rows: p.folders, one: (f) => btn('Файлы', `#share/${f.id}/files`, { c: 'small' }), sort: ['size', -1],
    cols: [{ id: 'name', name: 'Папка', cell: (f) => nameCell(f, f.files), by: (f) => f.name }, { id: 'who', name: 'Кто открывает', state: 1, cell: (f) => f.who, by: (f) => f.who }, { id: 'copy', name: 'Резервная копия', opt: 1, cell: (f) => f.copy, by: (f) => f.copy }, { id: 'size', name: 'Занимает', num: 1, opt: 1, cell: (f) => tb(f.size), by: (f) => f.size }] })
    : empty(art.folder([], 'add'), 'Общих папок здесь нет', 'Общую папку видно на телефоне, компьютере и телевизоре', btn('Создать общую папку', `dialog:shares/create/${p.id}`))),
  versions: (p) => (p.folders.some((f) => f.size) ? `<p class="mut">Сервер каждый час запоминает, как выглядели папки. Удалённый или испорченный файл можно вернуть за 30 дней. Прошлые версии лежат на этих же дисках и не заменяют резервную копию.</p>
    ${table({ id: `ver-${p.id}`, label: 'Прошлые версии', rows: [['Сегодня, 14:00', 'Семья: 3 файла изменены', .1], ['Сегодня, 13:00', 'Фото: 214 новых', .9], ['Сегодня, 09:00', 'Семья: 1 файл удалён', .1], ['Вчера, 21:00', 'Фильмы: добавлен «Кофе на бегу»', 2.1], ['Вчера, 12:00', 'Семья: 12 файлов изменены', .3], ['30 декабря, 18:00', 'Фото: удалено 36', .4]].map(([at, what, gb], i) => ({ key: at, at, what, gb, i })), one: (v) => btn('Вернуть файлы', `dialog:pool/restore/${p.id}/${v.i}`, { c: 'small' }),
      cols: [{ id: 'at', name: 'Когда', cell: (v) => `<span class="nm plain">${icon('history')}<span><b>${v.at}</b><small class="only-phone">${v.what}</small></span></span>` }, { id: 'what', name: 'Что изменилось', opt: 1, cell: (v) => v.what }, { id: 'gb', name: 'Занимает', num: 1, opt: 1, cell: (v) => `${String(v.gb).replace('.', ',')} ГБ`, by: (v) => v.gb }] })}` : empty(obj('backup', 'ok', 'x40'), 'Прошлых версий пока нет', 'Они появятся через час после первых файлов')),
  log: (p, h) => { const rows = [...h.tasks.filter((t) => t.name === p.name || (p.id === 'media' && t.what === 'Разбор 214 новых фото')), { at: '28 дек., 11:20', what: 'Диск 3: 9 новых сбойных мест', who: 'Сама система', s: 'ok', note: 'Записано' }, { at: '1 дек., 02:00', what: 'Проверка файлов', who: 'По расписанию', s: 'ok', note: 'Ошибок нет, 4 часа' }]; return table({ id: `log-${p.id}`, label: `Журнал хранилища ${p.name}`, rows: rows.map((r, i) => ({ ...r, kind: '', key: i })), cols: [{ id: 'what', name: 'Событие', cell: (t) => `<span class="nm plain"><span><b>${esc(t.what)}</b><small>${t.at}</small></span></span>` }, { id: 'who', name: 'Кто начал', opt: 1, cell: (t) => t.who }, { id: 's', name: 'Ход или итог', state: 1, cell: taskState }] }); },
  details: (p) => sheet([['Устройство', p.tech], ['Путь', `<code>/srv/pools/${p.id}</code>`, 1], ['Ключ (UUID)', '<code>7c1e0b52-4a0f-4d0e-9f57-2b6d1c9e8a31</code>', 1], ['Сжатие', 'zstd, сберегло 210 ГБ'], ['Копии данных и служебных записей', p.disks.length > 1 ? 'Две и две' : 'Одна и две'], ['Сырой объём дисков', tb(p.disks.reduce((n, d) => n + d.size, 0))], ['Проверка файлов', 'Раз в месяц, 1 числа в 02:00'], ['Прошлые версии', '30 штук по дням и 24 по часам'], ['Создано', '12 марта 2025 года']]),
};

export default {
  title: (ctx) => pool(ctx).name,
  crumbs: (ctx) => { const s = serverBy(ctx.home, pool(ctx).server); return [crumb(s), ['Хранилища', listHref(ctx.home, 'pools', s)]]; },
  node: (ctx) => `pool/${pool(ctx).id}`,
  body(ctx) {
    const h = ctx.home, p = pool(ctx), s = h.servers.find((x) => x.id === p.server), weak = p.disks.find((d) => d.s === 'warn'), tab = TABS[ctx.tab] ? ctx.tab : '';
    if (ctx.state === 'error') return page(h, { o: p, blind: 'Действия вернутся, когда сервер снова увидит диски.', art: niche(p, { cap: false }), state: say('bad', 'Служба хранилищ не отвечает'), text: 'Файлы на месте: сервер их не менял. Если так будет и дальше, перезапустите службу.', main: btn('Повторить', 'again:', { c: 'main', icon: 'refresh' }) + btn('Открыть службы', '#system/services', { c: 'quiet' }), body: section('Последнее, что мы знаем', old(usage([...p.folders.filter((f) => f.size).map((f) => [f.name, f.size]), ...p.other], p.size, p.size - p.used)), { note: `Данные на ${h.lastSeen}` }) });
    return page(h, { o: p, tab, wide: p.disks.length > 5 || !!p.swap, art: niche(p, { cap: false, small: p.disks.length > 8 }),
      state: say(p.s, p.word), text: TEXT[p.swap ? 'busy' : weak ? 'warn' : 'ok'](p, weak),
      main: p.swap ? btn('Открыть задачи', phoneTasks(), { c: 'main' }) : weak ? btn(`Заменить ${diskRef(weak)}`, `dialog:pool/swap/${p.id}`, { c: 'main' }) : btn('Создать общую папку', `dialog:shares/create/${p.id}`, { c: 'main' }),
      tech: `${p.guard}. ${p.tech}`,
      tabs: [['', 'Обзор'], ['disks', 'Диски', p.disks.length], ['folders', 'Папки', p.folders.length], ['versions', 'Версии'], ['log', 'Журнал'], ['details', 'Подробности']], body: TABS[tab](p, h, s) });
  },
  dialogs: {
    swap(ctx) {
      const p = pool(ctx), s = ctx.home.servers.find((x) => x.id === p.server), old = p.disks.find((d) => d.id === ctx.arg[1]) || p.disks.find((d) => d.s === 'warn') || p.disks[0], fresh = s.free[0], word = upper(diskRef(old));
      const pic = (a, t, n) => `<figure>${a}<figcaption><b>${t}</b><small>${n}</small></figcaption></figure>`;
      const left = pic(withMark(art.disk({ used: p.used / p.size, s: old.s, label: old.bay || old.tail }), old.s), diskName(old), old.word);
      if (!fresh) return { title: `Заменить ${diskRef(old)}?`, body: `<div class="swap">${left}<i class="way" aria-hidden="true"></i>${pic(art.slot(), 'Новый диск', 'От 4 ТБ')}</div><p>${old.bay ? 'Вставьте новый диск в любой свободный отсек. Если свободных нет, выключите сервер и поставьте новый диск вместо старого.' : 'Подключите новый диск к серверу.'} Окно увидит его само.</p><p class="wait" role="status">${ring(.25, 's')}Ждём новый диск</p>`, bar: btn('Закрыть', 'close:') };
      return { title: `Заменить ${diskRef(old)}?`, body: `<div class="swap">${left}<i class="way run" aria-hidden="true"></i>${pic(art.disk({ label: fresh.bay || fresh.tail }), diskName(fresh), `Новый, ${tb(fresh.size)}`)}</div><ul class="points"><li>${icon('check')}<span>Файлы доступны всё это время</span></li><li>${icon('clock')}<span>Перенос займёт около 5 часов</span></li><li>${icon('blink')}<span>Когда старый диск можно вынуть, сервер скажет${old.bay ? ' и мигнёт его лампой' : ''}</span></li></ul>`, bar: btn('Отмена', 'close:') + btn('Заменить', `swap:${old.id}`, { c: 'main' }) };
    },
    add(ctx) {
      const p = pool(ctx), s = ctx.home.servers.find((x) => x.id === p.server), d = s.free[0];
      if (!d) return { title: 'Добавить диск', body: '<p>Свободных дисков нет. Вставьте новый диск, и он появится здесь.</p>', bar: btn('Закрыть', 'close:') };
      const plus = p.disks.length > 1 ? d.size / 2 : d.size;
      return { title: `Добавить диск в ${p.name}`, body: `<ul class="picks"><li><label><input type="radio" name="d" checked>${obj('disk', 'ok', 'x24')}<span><b>${diskName(d)}</b><small>${d.model}, ${tb(d.size)}, пуст</small></span></label></li><li><label class="no"><input type="radio" name="d" disabled>${obj('disk', 'ok', 'x24')}<span><b>USB-диск, 1 ТБ</b><small>Не подходит: USB-диск могут вынуть</small></span></label></li></ul><p class="sum"><span>Места станет</span><b>${tb(p.size)} → ${tb(p.size + plus)}</b></p><p class="mut">${p.disks.length > 1 ? 'Хранилище по-прежнему выдержит поломку одного диска.' : 'Защиты от поломки это не добавит. Для неё выберите «Изменить защиту».'} С диска будет стёрто всё.</p>`, bar: btn('Отмена', 'close:') + btn('Добавить диск', 'say:Диск добавлен, файлы распределяются', { c: 'main' }) };
    },
    guard(ctx) {
      const p = pool(ctx), n = p.disks.length, raw = p.disks.reduce((a, d) => a + d.size, 0);
      const opt = (id, t, note, on, off) => `<li><label${off ? ' class="no"' : ''}><input type="radio" name="g" ${on ? 'checked' : ''} ${off ? 'disabled' : ''}><span><b>${t}</b><small>${off || note}</small></span></label></li>`;
      return { title: 'От чего защищать файлы?', body: `<ul class="picks">${opt('1', 'Поломка одного диска', `${tb(raw / 2)} места. Каждый файл на двух дисках`, n > 1, n > 1 ? '' : 'Нужен ещё один диск')}${opt('2', 'Поломка двух дисков', `${tb(raw / 3)} места. Каждый файл на трёх дисках`, false, n < 3 ? 'Нужно не меньше трёх дисков' : raw / 3 < p.used ? `Не поместится: занято ${tb(p.used)}` : '')}${opt('0', 'Без защиты', `${tb(raw)} места. Сломается диск, файлы пропадут`, n < 2)}</ul><p class="mut">Защита от поломки не заменяет резервную копию: удалённый файл пропадёт со всех дисков сразу.</p>`, bar: btn('Отмена', 'close:') + btn('Изменить защиту', 'say:Файлы раскладываются заново, около 9 часов', { c: 'main' }) };
    },
    rename: (ctx) => ({ title: 'Новое имя хранилища', body: `<label class="field"><span>Латинские буквы, цифры и дефис. Папки и файлы останутся на месте</span><input type="text" value="${esc(pool(ctx).name)}" autocomplete="off" spellcheck="false" autofocus></label>`, bar: btn('Отмена', 'close:') + btn('Переименовать', 'say:Хранилище переименовано', { c: 'main' }) }),
    restore: (ctx) => ({ title: 'Что вернуть?', body: `<ul class="picks"><li><label><input type="checkbox" checked>${icon('doc')}<span><b>Договор аренды.pdf</b><small>Семья, удалён сегодня в 08:47</small></span></label></li><li><label><input type="checkbox">${icon('doc')}<span><b>Список покупок.txt</b><small>Семья, изменён сегодня в 08:12</small></span></label></li></ul><p class="mut">Нынешние файлы останутся: рядом появятся копии с датой в имени.</p>`, bar: btn('Отмена', 'close:') + btn('Вернуть файлы', 'say:Возвращён 1 файл в папку «Семья»', { c: 'main' }) }),
  },
};
const phoneTasks = () => 'dock:';
