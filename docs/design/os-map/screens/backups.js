// SPDX-License-Identifier: MPL-2.0
// Copies: what is copied where, what has no copy, and how to get a file back. #backups, #backups/restore, #backups/log.
// Windows: create (two steps and the result), pick (one file or a whole folder).
import { icon, art, btn, section, facts, table, say, empty, stale, old, bar, tb, esc } from '../kit.js';
import { find, settle, crumb } from '../data.js';
import { open, draw, say as tell, taskState } from '../mockup.js';
import { hands, poolsOf, hearth, steps, choice, seg, sign } from './_storage.js';
import { past, onPast, pastFile } from './_past.js';

const folders = (h) => h.servers.flatMap((s) => s.folders), full = (h) => folders(h).filter((f) => f.size), has = (h, f) => h.copies.some((c) => c.share === f.id), bare = (h) => full(h).filter((f) => !has(h, f));
const ui = { share: 'family', draft: null };
const poolName = (h, id) => find(h, 'pool', id)?.name || id;

function row(h, c) {
  const f = find(h, 'share', c.share), busy = c.s === 'busy', stop = h.state === 'offline';
  return `<li><a class="from" href="#share/${f.id}">${art.folder(f.posters, f.glyph)}<span><b>${esc(f.name)}</b><small>${tb(f.size)}</small></span></a><i class="way${busy && !stop ? ' run' : ''}" aria-hidden="true"></i><a class="to1" href="#pool/${c.where}">${art.plate({ label: find(h, 'pool', c.where)?.disks[0].bay || '' })}<span><b>${poolName(h, c.where)}</b><small>Другой диск</small></span></a>
    <div class="st">${busy ? `<p>${say('busy', `Копируется, ${Math.round(c.v * 100)} %`)}</p>${bar(c.v)}<small>Осталось 12 минут</small>` : `<p>${c.last}</p><small>${c.when}, хранится ${c.keep}</small>`}</div>${busy ? btn('Остановить', `halt:${c.id}`, { c: 'small' }) : btn('Скопировать сейчас', `now:${c.id}`, { c: 'small' })}</li>`;
}
const TABS = {
  '': (h) => { const no = bare(h); return `${h.copies.length ? section('Что копируется', `<ul class="b-copies">${h.copies.map((c) => row(h, c)).join('')}</ul>`) : ''}
    ${no.length ? section('Без копии', `<ul class="b-bare">${no.map((f) => `<li>${art.folder(f.posters, f.glyph)}<span><b>${esc(f.name)}</b><small>${tb(f.size)}. Если хранилище ${f.pool} откажет целиком, вернуть будет нечего</small></span>${btn('Копировать', `dialog:backups/create/${f.id}`, { c: 'small' })}</li>`).join('')}</ul>`) : ''}
    ${section('От чего это спасает', facts([['history', 'Случайно удалили или испортили файл', 'Прошлые версии: каждый час, 30 дней. Включены у всех папок', btn('Вернуть файл', '#backups/restore', { c: 'small' })], ['pool', 'Сломалось всё хранилище', h.copies.length ? `Копия на другом диске: ${h.copies.map((c) => `«${find(h, 'share', c.share).name}»`).join(', ')}` : 'Пока ничего. Нужна копия на другом диске'], ['home', 'Пожар, потоп, кража', h.servers.length > 1 ? 'Вторая копия может лежать на другом сервере дома' : 'Пока ничего: все копии в одном доме. Поможет второй сервер в другом месте', btn('Добавить сервер', 'dialog:datacenter/add', { c: 'small' })]].map(([i, ...x]) => [i === 'pool' ? sign('pool') : i, ...x])))}`; },
  restore: (h) => { const list = full(h), on = list.find((f) => f.id === ui.share) || list[0]; return `${h.gone.length ? section('Недавно удалённое', table({ id: 'gone', label: 'Недавно удалённые файлы', rows: h.gone.map((g) => ({ ...g, key: g.id })), one: (g) => btn('Вернуть', `back:${g.id}`, { c: 'small' }), cols: [{ id: 'n', name: 'Файл', cell: (g) => `<span class="nm plain">${icon(/фото|png/.test(g.name) ? 'photo' : 'doc')}<span><b>${esc(g.name)}</b><small>${find(h, 'share', g.share).name}, ${g.dir}</small></span></span>`, by: (g) => g.name }, { id: 'at', name: 'Удалён', state: 1, cell: (g) => g.at }, { id: 's', name: 'Размер', num: 1, opt: 1, cell: (g) => g.size }] }), { note: 'Из всех папок, за последние 30 дней' }) : ''}
    ${section('Как было раньше', `${past(h, on.id)}`, { side: seg('share', list.map((f) => [f.id, esc(f.name)]), on.id, 'Папка'), note: 'Выберите папку, день и час: покажем, что с тех пор удалили или изменили' })}`; },
  log: (h) => table({ id: 'blog', label: 'Журнал копий', rows: [...h.tasks.filter((t) => t.kind === 'backup'), { at: 'Сегодня, 04:02', what: 'Резервная копия на archive', name: 'Семья', who: 'По расписанию', s: 'ok', note: 'Готово, 120 МБ нового' }, { at: 'Вчера, 04:11', what: 'Резервная копия на archive', name: 'Фото', who: 'По расписанию', s: 'ok', note: 'Готово, 1,1 ГБ нового' }, { at: '27 дек., 05:00', what: 'Проверка копий', name: '', who: 'По расписанию', s: 'ok', note: 'Всё читается' }].map((t, i) => ({ ...t, kind: '', key: i })), cols: [{ id: 'what', name: 'Событие', cell: (t) => `<span class="nm plain"><span><b>${t.name ? `${esc(t.name)}: ${t.what.toLowerCase()}` : t.what}</b><small>${t.at}</small></span></span>` }, { id: 'who', name: 'Кто начал', opt: 1, cell: (t) => t.who }, { id: 's', name: 'Ход или итог', state: 1, cell: taskState }] }),
};

/* ---- the wizard ---- */
function create(h, step) {
  const d = ui.draft, all = full(h), picked = all.filter((f) => d.what.has(f.id)), need = picked.reduce((n, f) => n + f.size, 0), from = new Set(picked.map((f) => f.pool));
  if (!all.length) return { title: 'Создать резервную копию', body: '<p>Копировать пока нечего: общих папок ещё нет.</p>', bar: btn('Отмена', 'close:') + btn('Создать папку', 'dialog:shares/create', { c: 'main' }) };
  if (step === 1) return { title: 'Что копировать?', size: 'wide', body: `${steps(1, 2, 'Старые версии файлов копия тоже хранит')}<ul class="picks">${all.map((f) => choice({ type: 'checkbox', name: 'f', value: f.id, title: esc(f.name), note: has(h, f) ? '' : `${tb(f.size)}, копии нет`, off: has(h, f) ? `Уже копируется на ${poolName(h, h.copies.find((c) => c.share === f.id).where)}` : '', on: d.what.has(f.id), pic: sign('folder') })).join('')}</ul><p class="sum"><span>Понадобится места</span><b></b></p>`,
    bar: btn('Отмена', 'close:') + btn('Дальше', 'b:', { c: 'main' }),
    ready(w) { const sum = w.querySelector('.sum b'), yes = w.querySelector('.main'), on = () => [...w.querySelectorAll('[name=f]:checked')].map((x) => x.value), up = () => { const n = on(); d.what = new Set(n); sum.textContent = tb(Math.round(all.filter((f) => d.what.has(f.id)).reduce((a, f) => a + f.size, 0) * 10) / 10) || '0'; yes.setAttribute('aria-disabled', String(!n.length)); }; w.querySelector('.in').onchange = up; up(); hands(() => d.what.size && open(create(h, 2))); } };
  if (step === 2) {
    const opts = [...poolsOf(h).map((p) => ({ id: p.id, title: p.name, note: `Свободно ${tb(p.size - p.used)}. ${p.guard}`, pic: sign('pool'), off: from.has(p.id) ? 'Эти папки лежат здесь же: сломается хранилище, пропадёт и копия' : p.layout === 'archive' ? 'Медиа-архив хранит только фильмы' : p.size - p.used < need ? `Не поместится: нужно ${tb(need)}, свободно ${tb(p.size - p.used)}` : '' })), { id: 'usb', title: 'USB-диск, 1 ТБ', note: 'Подключайте его раз в неделю, остальное сделаем сами', pic: sign('disk'), off: need > 1 ? `Не поместится: нужно ${tb(need)}` : '' }, ...h.servers.slice(1).map((s) => ({ id: s.id, title: `Сервер ${s.name}`, note: 'Копия в другом месте спасёт и от пожара', pic: sign('server') }))], first = opts.find((o) => !o.off);
    return { title: 'Куда копировать?', size: 'wide', body: `${steps(2, 2, `${picked.map((f) => `«${esc(f.name)}»`).join(', ')}, ${tb(Math.round(need * 10) / 10)}`)}<ul class="picks">${opts.map((o) => choice({ name: 't', value: o.id, title: o.title, note: o.note, off: o.off, pic: o.pic, on: o === first })).join('')}</ul>${first ? `<div class="b-line"><p>Как часто</p>${seg('w', [['night', 'Каждую ночь'], ['week', 'Раз в неделю']], 'night', 'Как часто')}</div><p class="mut">Копии хранятся 30 дней и 12 месяцев, старые удаляются сами. Если копия не сделается, мы напишем.</p>` : `<p>Подходящего места нет. Добавьте диск и создайте на нём второе хранилище.</p>`}`,
      bar: btn('Назад', 'b:back') + (first ? btn('Начать копирование', 'b:go', { c: 'main' }) : btn('Создать хранилище', 'dialog:pools/create', { c: 'main' })),
      ready(w) { hands((x) => { if (x === 'back') return open(create(h, 1)); const to = w.querySelector('[name=t]:checked').value, name = poolName(h, to === 'usb' ? 'USB-диск' : to), when = w.querySelector('[name=w]:checked').value === 'night' ? 'Каждую ночь' : 'Раз в неделю'; picked.forEach((f) => { h.copies.push({ id: f.id, share: f.id, where: to, when, last: '', s: 'busy', v: .01, keep: '30 дней и 12 месяцев', size: f.size }); f.copy = 'Первая копия идёт'; h.tasks.unshift({ at: h.now, kind: 'backup', name: f.name, what: `Резервная копия на ${name}`, who: 'Анна', s: 'busy', note: 'Осталось около 6 часов', v: .01 }); }); settle(h); draw(); open({ title: 'Первая копия идёт', body: `<div class="swap"><figure>${art.folder(picked[0].posters, picked[0].glyph)}<figcaption><b>${esc(picked[0].name)}</b>${picked.length > 1 ? `<small>и ещё ${picked.length - 1}</small>` : ''}</figcaption></figure><i class="way run" aria-hidden="true"></i><figure>${art.plate({ label: find(h, 'pool', to)?.disks[0].bay || '' })}<figcaption><b>${name}</b></figcaption></figure></div><ul class="points"><li>${icon('clock')}<span>Займёт около 6 часов: первая копия самая долгая</span></li><li>${icon('check')}<span>Потом копируется только новое, это минуты</span></li><li>${icon('visible')}<span>Окно можно закрыть, ход виден внизу слева</span></li></ul>`, bar: btn('Готово', 'close:', { c: 'main' }) }); return 0; }); } };
  }
  return {};
}

export default {
  title: () => 'Резервные копии',
  crumbs: (ctx) => [crumb(hearth(ctx.home))],
  node: () => 'backups',
  body(ctx) {
    const h = ctx.home; h.state = ctx.state; const tab = TABS[ctx.object] ? ctx.object : '', no = bare(h), main = tab === 'restore' ? btn('Создать копию', 'dialog:backups/create') : btn('Создать копию', 'dialog:backups/create', { c: 'main' }), top = (t, b) => `<section class="hero"><div class="words"><h1 class="t2">Резервные копии</h1><p>${t}</p></div><div class="go">${b}</div></section>`;
    if (ctx.state === 'error') return `${top(`Показаны данные на ${h.lastSeen}`, '')}${stale('Диск с копиями не отвечает', 'Сами файлы на месте. Новые копии не делаются с 04:10', btn('Повторить', 'again:', { c: 'main', icon: 'refresh' }) + btn('Открыть archive', '#pool/archive', { c: 'quiet' }))}${h.copies.length ? old(section('Что копируется', `<ul class="b-copies">${h.copies.map((c) => row(h, c)).join('')}</ul>`)) : ''}`;
    if (!full(h).length) return `${top('', '')}${empty(art.folder([], 'copy'), 'Копировать пока нечего', 'Добавьте файлы в общую папку, и мы предложим сделать копию', btn('Создать папку', 'dialog:shares/create', { c: 'main' }))}`;
    const lead = !h.copies.length ? 'Копий ещё нет. Если хранилище откажет целиком, вернуть файлы будет неоткуда' : no.length ? `${no.length === 1 ? `У папки «${esc(no[0].name)}» нет копии` : `Без копии: ${no.map((f) => `«${esc(f.name)}»`).join(', ')}`}. Остальное копируется по расписанию` : 'У каждой папки есть копия на другом диске';
    return `${top(lead, main)}<nav class="tabs" aria-label="Разделы: Резервные копии">${[['', 'Копии'], ['restore', 'Вернуть файл'], ['log', 'Журнал']].map(([id, n]) => `<a href="#backups${id ? `/${id}` : ''}" ${id === tab ? 'aria-current="page"' : ''}>${n}</a>`).join('')}</nav><div class="body">${TABS[tab](h)}</div>`;
  },
  ready(main) { main.onchange = (e) => { if (e.target.name !== 'share') return; ui.share = e.target.value; draw().then(() => document.querySelector(`[name=share][value="${ui.share}"]`)?.focus()); }; },
  on: {
    ...onPast,
    now(id, _, ctx) { const c = ctx.home.copies.find((x) => x.id === id), f = find(ctx.home, 'share', c.share); Object.assign(c, { s: 'busy', v: .03 }); ctx.home.tasks.unshift({ at: ctx.home.now, kind: 'backup', name: f.name, what: `Резервная копия на ${c.where}`, who: 'Анна', s: 'busy', note: 'Осталось 12 минут', v: .03 }); draw(); },
    halt(id, _, ctx) { const c = ctx.home.copies.find((x) => x.id === id); c.s = 'ok'; draw(); tell('Копирование остановлено. Прошлая копия цела', () => { c.s = 'busy'; draw(); }); },
    back(id, _, ctx) { const h = ctx.home, g = h.gone.find((x) => x.id === id), was = h.gone; h.gone = was.filter((x) => x !== g); draw(); tell(`«${g.name}» снова в папке «${g.dir}»`, () => { h.gone = was; draw(); }); },
  },
  dialogs: {
    create(ctx) { const h = ctx.home, one = ctx.arg[0]; ui.draft = { what: new Set(one ? [one] : bare(h).map((f) => f.id)) }; return create(h, 1); },
    pick(ctx) {
      const h = ctx.home, x = pastFile(ctx.arg[0], +ctx.arg[1]);
      if (!x || ctx.arg[1] === undefined) { const list = full(h).filter((f) => !ctx.arg[0] || f.pool === ctx.arg[0] || f.id === ctx.arg[0]); return { title: 'Из какой папки вернуть файлы?', body: list.length ? `<ul class="b-next">${list.map((f) => `<li><a class="row" href="#share/${f.id}/versions">${sign('folder')}<span><b>${esc(f.name)}</b><small>Версии за 30 дней, каждый час</small></span>${icon('chevron-right')}</a></li>`).join('')}</ul>` : '<p>Прошлых версий ещё нет.</p>', bar: btn('Отмена', 'close:') }; }
      const lost = x.did === 'Удалён', dir = x.dir || find(h, 'share', x.share).name;
      return { title: `Вернуть «${esc(x.name)}»?`, body: `<p>Таким он был: ${x.from[0].toLowerCase()}${x.from.slice(1)}. ${x.size}.</p>${lost ? `<ul class="points"><li>${icon('folder')}<span>Вернётся на прежнее место, в папку «${esc(dir)}»</span></li><li>${icon('check')}<span>Остальные файлы не изменятся</span></li></ul>` : `<ul class="picks">${choice({ name: 'h', value: 'both', title: 'Положить рядом с нынешним', note: `«${esc(x.name.replace(/(\.\w+)$/, ` (${x.stamp})$1`))}»`, on: true, end: '<small class="b-end">Советуем</small>' })}${choice({ name: 'h', value: 'over', title: 'Заменить нынешний', note: 'Нынешний тоже останется в прошлых версиях' })}</ul>`}`, bar: btn('Отмена', 'close:') + btn('Вернуть', `say:«${esc(x.name)}» снова в папке «${esc(dir)}»`, { c: 'main' }) };
    },
  },
};
