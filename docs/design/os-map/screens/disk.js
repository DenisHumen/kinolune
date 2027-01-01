// SPDX-License-Identifier: MPL-2.0
// One disk: #disk/<id> and its tabs health, log, details. In a pool, free, worn out, being replaced, or done and waiting to be taken out.
import { icon, art, withMark, btn, page, section, facts, sheet, table, say, tb, ofSize, diskName, niche, old, esc } from '../kit.js';
import { find, diskRef, serverBy, crumb, listHref } from '../data.js';
import { taskState } from '../mockup.js';
import { notFound, poolsOf, hearth, guardOf, saysFilms } from './_storage.js';

const get = (ctx) => find(ctx.home, 'disk', ctx.object);
const none = notFound('disk', '#pools/disks', 'Все диски');
const home = (h, d) => poolsOf(h).find((p) => p.disks.includes(d) || p.swap?.fresh === d);
const worn = (d) => d.s === 'warn' || d.worn;
const two = (p) => guardOf(p) !== 0;
const TEXT = (d, p) => (d.gone ? 'Все файлы уже на новом диске. Этот можно вынуть, сервер выключать не нужно.'
  : d.s === 'warn' ? `За месяц на нём появилось 24 сбойных места, раньше было ${d.bay === 3 ? 'ноль' : 'меньше'}. ${p && two(p) ? 'Файлы целы: у каждого есть вторая копия на другом диске.' : 'Второй копии файлов нет: сначала сделайте резервную копию.'}`
  : d.s === 'busy' ? `Идёт замена, осталось около 5 часов. Файлы доступны. Пока не вынимайте ${p?.swap?.old === d ? 'его' : 'диск'}.`
  : !p ? 'Диск исправен и ждёт дела. Его можно добавить в хранилище или собрать из него новое.'
  : p.layout === 'archive' ? (d.role === 'guard' ? 'Этот диск защищает остальные. Файлов на нём нет: по нему сервер восстановит сломавшийся.' : 'Фильмы лежат на нём целиком и прочитаются на любом компьютере с Linux.')
  : two(p) ? 'Если он сломается, файлы останутся на других дисках.' : 'Второй копии файлов нет. Сломается диск, и они пропадут.');

/** Bad places by week: bars with their numbers, the words above say the same. */
const WEEKS = [0, 0, 0, 0, 0, 1, 2, 4, 8, 9];
function wear(d) {
  const list = worn(d) ? WEEKS : WEEKS.map(() => 0), W = 60, H = 112, top = Math.max(...list, 1);
  if (!worn(d)) return `<p class="b-calm">${icon('check')}<span>За всё время работы сбойных мест не было</span></p>`;
  return `<svg class="b-wear" viewBox="0 0 ${W * list.length} ${H + 24}" role="img" aria-label="Новые сбойные места по неделям: ${list.join(', ')}"><path class="ax" d="M0 ${H + .5}H${W * list.length}"/>${list.map((v, i) => { const t = Math.max(2, v / top * (H - 24)); return `<rect class="${v ? 'on' : ''}" x="${i * W + 14}" y="${H - t}" width="32" height="${t}" rx="${v ? 3 : 1}"/>${v ? `<text class="v" x="${i * W + 30}" y="${H - t - 6}">${v}</text>` : ''}${i % 3 === 0 ? `<text x="${i * W + 30}" y="${H + 18}">${['26 окт.', '16 нояб.', '7 дек.', '28 дек.'][i / 3]}</text>` : ''}`; }).join('')}</svg>`;
}
const TABS = {
  '': (d, h, p) => `${p ? section('Где он стоит', `<div class="b-where">${niche(p, { cap: false, small: p.disks.length > 5 }).replace(`#disk/${d.id}"`, `#disk/${d.id}" aria-current="true"`)}<div><p><a class="b-link" href="#pool/${p.id}"><b>${p.name}</b></a>, ${ofSize(p)}</p><p class="mut">${p.guard}. ${p.layout === 'archive' ? '' : `${saysFilms(guardOf(p), p.disks.length)}.`}</p></div></div>`) : ''}
    ${section('Здоровье', facts([
      [worn(d) ? 'pulse' : 'check', worn(d) ? '24 сбойных места' : 'Сбойных мест нет', worn(d) ? 'Появились за месяц. Диск прячет их сам, но это начало износа' : 'Проверено сегодня в 03:00', btn('Посмотреть', `#disk/${d.id}/health`, { c: 'small' })],
      ['thermometer', `${d.temp} °C`, d.temp > 45 ? 'Жарко: проверьте вентилятор' : 'Хорошо. Для дисков нормально до 45 °C'],
      ['clock', d.age === 'Новый' ? 'Новый диск' : `Работает ${d.age}`, d.age === '5 лет' ? 'Обычно диски служат от трёх до пяти лет' : d.age === 'Новый' ? 'Гарантия производителя 3 года' : 'Для диска это не срок'],
    ]))}`,
  health: (d) => `${section('Новые сбойные места', wear(d), { note: worn(d) ? `По неделям. ${d.worn ? 'Поэтому диск и заменили' : 'Их всё больше, поэтому диск пора заменить'}` : '' })}
    ${section('Показатели', table({ id: 'smart', label: 'Показатели диска', rows: [['Сбойные места', worn(d) ? 24 : 0, 'Сколько мест диск спрятал', worn(d) ? 'warn' : 'ok', worn(d) ? 'Растёт' : 'В норме'], ['Ждут проверки', worn(d) ? 3 : 0, 'Места, которые прочитались не сразу', worn(d) ? 'warn' : 'ok', worn(d) ? 'Появились' : 'В норме'], ['Ошибки кабеля', 0, 'Если растёт, переставьте кабель', 'ok', 'В норме'], ['Часы работы', d.age === '5 лет' ? '43 800' : d.age === 'Новый' ? 6 : '17 520', `Это ${d.age === 'Новый' ? 'первый день' : d.age}`, 'ok', 'В норме'], ['Включений', d.age === 'Новый' ? 2 : 61, 'Сколько раз диск раскручивался с нуля', 'ok', 'В норме']].map(([n, v, t, s, w]) => ({ key: n, n, v, t, st: s, w })),
      cols: [{ id: 'n', name: 'Показатель', cell: (r) => `<span class="nm plain"><span><b>${r.n}</b><small>${r.t}</small></span></span>` }, { id: 'v', name: 'Сейчас', num: 1, cell: (r) => r.v }, { id: 's', name: 'Оценка', state: 1, cell: (r) => say(r.st, r.w) }] }), { side: btn('Проверить диск', `start:Проверка диска/disk/${d.id}`, { c: 'small' }), note: 'Последняя полная проверка 28 декабря, 6 часов 40 минут' })}`,
  log: (d, h) => table({ id: `dlog-${d.id}`, label: 'Журнал диска', rows: [...h.tasks.filter((t) => t.what.includes(diskRef(d))), ...(d.s === 'warn' ? [{ at: 'Сегодня, 09:12', what: 'Ещё 9 сбойных мест, отправлено уведомление', who: 'Сама система', s: 'ok', note: 'Файлы целы' }, { at: '28 дек., 02:00', what: 'Полная проверка диска', who: 'По расписанию', s: 'ok', note: 'Готово за 6 часов 40 минут' }, { at: '21 дек., 03:00', what: '8 новых сбойных мест', who: 'Сама система', s: 'ok', note: 'Записано' }] : [{ at: '28 дек., 02:00', what: 'Полная проверка диска', who: 'По расписанию', s: 'ok', note: 'Готово за 6 часов 40 минут' }]), ...(d.pool ? [{ at: '12 марта 2025', what: `Диск добавлен в ${d.pool}`, who: 'Анна', s: 'ok', note: 'Готово' }] : [])].map((t, i) => ({ ...t, kind: '', key: i })), cols: [{ id: 'what', name: 'Событие', cell: (t) => `<span class="nm plain"><span><b>${esc(t.what)}</b><small>${t.at}</small></span></span>` }, { id: 'who', name: 'Кто начал', opt: 1, cell: (t) => t.who }, { id: 's', name: 'Итог', state: 1, cell: taskState }] }),
  details: (d) => sheet([['Модель', d.model], ['Серийный номер', `<code>${d.sn}</code>`, 1], ['Размер', tb(d.size)], ['Вид', d.media === 'ssd' ? 'SSD, без движущихся частей' : 'Жёсткий диск, 5400 об/мин'], ['Подключение', 'SATA, 6 Гбит/с'], ['Имя в системе', `<code>/dev/sd${'abcdefgh'[(d.bay || 1) - 1]}</code>`, 1], ['Постоянный путь', `<code>/dev/disk/by-id/ata-${d.model.replaceAll(' ', '_')}_${d.sn.replace('…', '')}</code>`, 1], ['Прошивка', '82.00A82']]),
};

export default {
  title: (ctx) => (get(ctx) ? diskName(get(ctx)) : none.title()),
  crumbs: (ctx) => { const d = get(ctx), p = d && home(ctx.home, d), s = serverBy(ctx.home, d?.server) || hearth(ctx.home); return [crumb(s), p ? [p.name, `#pool/${p.id}`] : ['Хранилища', listHref(ctx.home, 'pools', s)]]; },
  body(ctx) {
    const h = ctx.home, d = get(ctx); if (!d) return none.body();
    const p = home(h, d), tab = TABS[ctx.tab] ? ctx.tab : '', used = d.fill ?? (p?.swap?.fresh === d ? p.swap.v : p ? p.used / p.size : 0);
    if (ctx.state === 'error') return page(h, { o: d, blind: 'Действия вернутся, когда диск снова ответит.', art: withMark(art.disk({ s: 'off', label: d.bay || d.tail, kind: d.media }), 'bad'), state: say('bad', 'Не отвечает с 13:40'), text: `${p && two(p) ? 'Файлы открываются с других дисков. ' : ''}Проверьте, плотно ли он стоит${d.bay ? ` в отсеке ${d.bay}` : ''}. Если не помогло, замените его.`, main: btn('Поискать снова', 'again:', { c: 'main', icon: 'refresh' }) + (p ? btn('Заменить диск', `dialog:plan/swap/${p.id}/${d.id}`, { c: 'quiet' }) : ''), body: section('Последнее, что мы знаем', old(facts([['clock', `Работал ${d.age === 'Новый' ? 'первый день' : d.age}`, `${d.model}, ${tb(d.size)}`], ['thermometer', `${d.temp} °C`, 'Перед тем как пропал'], [worn(d) ? 'pulse' : 'check', worn(d) ? '24 сбойных места' : 'Сбойных мест не было', 'По последней проверке']]))) });
    const main = d.gone ? btn('Вынуть диск', `dialog:plan/done/${d.id}`, { c: 'main' }) : d.s === 'warn' ? btn('Заменить диск', `dialog:plan/swap/${p.id}/${d.id}`, { c: 'main' }) : d.s === 'busy' ? btn('Посмотреть ход', 'dock:', { c: 'main' }) : p ? btn('Проверить диск', `start:Проверка диска/disk/${d.id}`, { c: 'main' }) : (() => { const to = (serverBy(h, d.server) || hearth(h)).pools.find((x) => x.layout !== 'archive'); return to ? btn(`Добавить в ${to.name}`, `dialog:plan/add/${to.id}`, { c: 'main' }) : btn('Создать хранилище', 'dialog:pools/create', { c: 'main' }); })();
    return page(h, { o: d, tab, art: withMark(art.disk({ used, s: d.s, label: d.bay || d.tail, kind: d.media }), d.s), state: say(d.s, d.word), text: TEXT(d, p), main, tech: `${d.model}, ${tb(d.size)}, номер ${d.sn}`, tabs: [['', 'Обзор'], ['health', 'Здоровье'], ['log', 'Журнал'], ['details', 'Подробности']], body: TABS[tab](d, h, p) });
  },
};
