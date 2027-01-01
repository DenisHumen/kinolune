// SPDX-License-Identifier: MPL-2.0
// Storage: every pool drawn with its disks and what the empty disks are good for (#pools), all disks (#pools/disks),
// and the wizard "create a pool".
import { icon, obj, art, btn, go, table, nameCell, say, usage, empty, niche, more, tb, ofSize, diskName, stale, old, esc } from '../kit.js';
import { settle, diskRef, diskWhere, upper, many, serverBy, crumb, listHref } from '../data.js';
import { open, draw } from '../mockup.js';
import { hands, poolsOf, freeOf, hearth, usable, guardOf, films, saysFilms, steps, choice, plural, ways, sign, picture, drawing } from './_storage.js';

const all = (h) => [...poolsOf(h).flatMap((p) => [...p.disks, ...(p.swap ? [p.swap.fresh] : [])]), ...freeOf(h)];
const small = (t, to) => btn(t, to, { c: 'small' });
const weakOf = (p) => p.disks.find((d) => d.s === 'warn' || d.s === 'bad');

function lead(h) {
  const list = poolsOf(h), size = list.reduce((n, p) => n + p.size, 0), used = list.reduce((n, p) => n + p.used, 0), ill = list.find(weakOf), moving = list.find((p) => p.swap);
  return `Всего ${tb(size)}, свободно ${tb(size - used)}. ${moving ? `В ${moving.name} идёт замена диска, файлы доступны` : ill ? `В ${ill.name} пора заменить ${diskRef(weakOf(ill))}, файлы целы` : (h.servers.some((s) => s.s !== 'ok') ? 'Включённые диски исправны' : 'Все диски исправны')}`;
}
/** One pool: its disks, how it feels, where the room went. */
function row(h, p) {
  const weak = weakOf(p), arch = p.layout === 'archive', parts = [...p.folders.filter((f) => f.size).map((f) => [f.name, f.size]), ...p.other], to = arch ? `#archive/${p.id}` : `#pool/${p.id}`;
  return `<li class="b-pool" data-obj="pool/${p.id}"><div class="pic">${arch ? drawing(p) : niche(p, { cap: false, small: p.disks.length > 4 || !!p.swap })}</div><div class="b-what"><div class="b-top"><a href="${to}"><h2>${esc(p.name)}</h2></a>${say(p.s, p.word)}<span class="b-acts">${weak && !p.swap ? small('Заменить диск', `dialog:plan/swap/${p.id}`) : ''}${more(p)}</span></div>
    <p class="mut">${arch ? 'Медиа-архив. ' : ''}${p.guard}</p><div class="b-room"><p><b>${ofSize(p)}</b><span>Свободно ${tb(p.size - p.used)}</span></p>${usage(parts, p.size, 0)}</div></div></li>`;
}
/** An empty disk and the three things it can do, each with its result. */
function spare(h) {
  const list = freeOf(h).filter((d) => !d.gone), gone = freeOf(h).filter((d) => d.gone); if (!list.length && !gone.length) return '';
  const pools = poolsOf(h), main = pools.find((p) => p.layout !== 'archive'), weak = pools.find(weakOf), d = list[0];
  const use = (i, t, n, to) => `<li>${go(to, `${icon(i)}<span><b>${t}</b><small>${n}</small></span>${icon('chevron-right')}`, 'row')}</li>`;
  return `<section><div class="hd"><h2>${gone.length ? 'Можно вынуть' : list.length > 1 ? `Свободны ${plural(list.length, 'диск', 'диска', 'дисков')}` : 'Свободен диск'}</h2></div><div class="b-spare"><div class="b-loose">${(gone.length ? gone : list).slice(0, 4).map((x) => `<a href="#disk/${x.id}" data-obj="disk/${x.id}" aria-label="${esc(upper(diskWhere(x)))}">${picture(x)}<small>${tb(x.size)}${x.has ? ', есть файлы' : ''}</small></a>`).join('')}</div>
    ${gone.length ? `<ul>${use('eject', `Вынуть ${diskRef(gone[0])}`, 'Все файлы уже на новом диске', `dialog:plan/done/${gone[0].id}`)}${use('delete', 'Стереть его', 'Если отдаёте или продаёте', `confirm:wipe/disk/${gone[0].id}`)}</ul>` : `<ul>${weak ? use('swap', `Поставить вместо ${diskRef(weakOf(weak)).replace('диск', 'диска')}`, `${weak.name}: ${diskRef(weakOf(weak))} изнашивается`, `dialog:plan/swap/${weak.id}`) : ''}${main ? use('add', `Добавить в ${main.name}`, `Места станет ${tb(usable([...main.disks, d], guardOf(main)))} вместо ${tb(main.size)}`, `dialog:plan/add/${main.id}`) : ''}${use('hard-drive', 'Создать хранилище', list.length > 1 ? `До ${tb(usable(list, 1))} с защитой от поломки` : `${tb(d.size)}, без защиты от поломки`, 'dialog:pools/create')}</ul>`}</div></section>`;
}
const disks = (h) => table({ id: 'disks', label: 'Все диски', rows: all(h), select: true, sort: ['bay', 1],
  filters: [{ id: 'all', name: 'Все' }, { id: 'bad', name: 'Требуют внимания', test: (d) => d.s === 'warn' || d.s === 'bad' }, ...poolsOf(h).map((p) => ({ id: p.id, name: p.name, test: (d) => d.pool === p.id })), { id: 'free', name: 'Свободные', test: (d) => !d.pool }],
  one: (d) => (d.s === 'warn' ? small('Заменить', `dialog:plan/swap/${d.pool}/${d.id}`) : d.gone ? small('Вынуть', `dialog:plan/done/${d.id}`) : ''),
  cols: [{ id: 'bay', name: 'Диск', cell: (d) => nameCell(d, `${d.model}, ${d.sn}`), by: (d) => d.bay || d.tail }, { id: 's', name: 'Состояние', state: 1, cell: (d) => say(d.s, d.word), by: (d) => ({ bad: 0, warn: 1, busy: 2, off: 3 }[d.s] ?? 4) }, { id: 'pool', name: 'Хранилище', opt: 1, cell: (d) => (d.pool ? `<a class="b-link" href="#pool/${d.pool}">${d.pool}</a>` : 'Свободен'), by: (d) => d.pool || 'я' }, { id: 'size', name: 'Размер', num: 1, opt: 1, cell: (d) => tb(d.size), by: (d) => d.size }, { id: 't', name: 'Нагрев', num: 1, opt: 1, cell: (d) => `${d.temp} °C`, by: (d) => d.temp }, { id: 'age', name: 'Служит', num: 1, opt: 1, cell: (d) => d.age, by: (d) => parseInt(d.age, 10) || 0 }] });

/* ---- the wizard ---- */
const pick = { ids: null, g: 1, name: '', folder: true };
const BEST = (list) => (list.length < 2 ? 0 : 1);
const kinds = (list) => {
  const n = list.length, mixed = new Set(list.map((d) => d.size)).size > 1, [two, three, none] = ways(list);
  return [two,
    ['archive', 'Медиа-архив: один диск защищает остальные', `${tb(usable(list, 'archive'))} места. Только для фильмов: новые защищаются ночью, прошлых версий нет`, n < 2 ? 'Нужно два диска' : ''],
    three, none].filter(([v]) => v !== 'archive' || mixed || n > 2);
};
function wizard(h, n) {
  const list = freeOf(h).filter((d) => !d.gone); if (!pick.ids) { pick.ids = new Set(list.map((d) => d.id)); pick.g = BEST(list); }
  const chosen = list.filter((d) => pick.ids.has(d.id)), again = (to) => open(wizard(h, to)), taken = poolsOf(h).map((p) => p.name);
  const sum = () => (chosen.length ? `<p class="sum"><span>${pick.g === 0 ? 'Поломку диска не выдержит' : `Выдержит поломку ${pick.g === 2 ? 'двух дисков' : 'одного диска'}`}</span><b>${tb(usable(chosen, pick.g))} места</b></p>` : '<p class="sum"><span>Выберите хотя бы один диск</span><b>0 ТБ</b></p>');
  const base = { size: 'wide' };
  if (n < 4 && !list.length) return { title: 'Создать хранилище', body: `<div class="b-slot">${art.slot()}<div><p>Свободных дисков нет. Вставьте новый диск, и он появится в этом окне.</p><p class="mut">Чтобы освободить занятый, откройте его хранилище и выберите «Вынуть из хранилища».</p></div></div>`, bar: btn('Закрыть', 'close:') };
  if (n === 1) return { ...base, title: 'Какие диски взять?', body: `${steps(1, 3, 'Хранилище соберёт их в одно место для файлов')}<div class="b-take">${list.map((d) => `<label><input type="checkbox" value="${d.id}" ${pick.ids.has(d.id) ? 'checked' : ''} aria-label="${esc(`${upper(diskWhere(d))}, ${tb(d.size)}`)}">${art.disk({ label: d.bay || d.tail, kind: d.media })}<b>${tb(d.size)}</b><small>${d.has || (d.age === 'Новый' ? 'Новый, пуст' : 'Пуст')}</small></label>`).join('')}</div><div class="b-live">${sum()}</div>${chosen.some((d) => d.has) ? `<p class="b-warn">${icon('info')}<span>На диске ${chosen.find((d) => d.has).bay} есть файлы. Хранилище их сотрёт, сначала скопируйте нужное.</span></p>` : ''}`,
    bar: btn('Отмена', 'close:') + btn('Дальше', 'b:next', { c: 'main', more: chosen.length ? '' : 'aria-disabled="true"' }),
    ready(w) { w.querySelector('.in').onchange = (e) => { pick.ids[e.target.checked ? 'add' : 'delete'](e.target.value); const left = list.filter((d) => pick.ids.has(d.id)); pick.g = BEST(left); const id = e.target.value; again(1); document.querySelector(`#win [value="${id}"]`)?.focus({ focusVisible: false }); }; hands(() => again(2)); } };
  if (n === 2) return { ...base, title: 'Как беречь файлы?', body: `${steps(2, 3, 'Потом это можно изменить')}<ul class="picks">${kinds(chosen).map(([v, t, note, off]) => choice({ name: 'g', value: v, title: t, note, off, on: String(v) === String(pick.g), end: v === BEST(chosen) && v ? '<small class="b-end">Советуем</small>' : '' })).join('')}</ul><div class="b-live">${films(chosen, pick.g)}<p class="mut">${saysFilms(pick.g, chosen.length)}.</p>${sum()}</div>`,
    bar: btn('Назад', 'b:back') + btn('Дальше', 'b:next', { c: 'main' }),
    ready(w) { w.querySelector('.in').onchange = (e) => { pick.g = e.target.value === 'archive' ? 'archive' : +e.target.value; again(2); document.querySelector('#win [name=g]:checked')?.focus({ focusVisible: false }); }; hands((x) => again(x === 'back' ? 1 : 3)); } };
  if (n === 3) {
    const name = pick.name || ['kino', 'photo', 'dom'].find((x) => !taken.includes(x)), has = chosen.filter((d) => d.has);
    return { ...base, title: 'Как назвать хранилище?', body: `${steps(3, 3, 'Имя видно здесь и в адресе папки')}<label class="field"><span>Латинские буквы, цифры и дефис</span><input type="text" name="n" value="${esc(name)}" autocomplete="off" spellcheck="false" autocapitalize="off" maxlength="16" autofocus aria-describedby="n-er"></label><p class="b-er" id="n-er" role="alert" hidden></p>
      ${pick.g === 'archive' ? '' : `<ul class="picks">${choice({ type: 'checkbox', name: 'f', value: '1', title: 'Сразу создать общую папку', note: 'Её увидят телефон, компьютер и телевизор', on: pick.folder, pic: sign('folder') })}</ul>`}${sum()}
      ${has.length ? `<div class="b-erase"><p>${obj('disk', 'bad', 'x24')}<span><b>Сотрётся ${has.map((d) => `${diskRef(d)}: 320 ГБ`).join(', ')}</b><small>${has[0].model}, ${has[0].sn}. Вернуть будет нельзя</small></span></p><label><input type="checkbox" name="sure"><span>Нужное скопировано, диск можно стереть</span></label></div>` : '<p class="mut">Диски пустые, ничего не пропадёт.</p>'}`,
      bar: btn('Назад', 'b:back') + btn('Создать хранилище', 'b:make', { c: 'main', more: has.length ? 'aria-disabled="true"' : '' }),
      ready(w) {
        const i = w.querySelector('[name=n]'), er = w.querySelector('.b-er'), sure = w.querySelector('[name=sure]'), yes = w.querySelector('.main'), check = () => { const v = i.value.trim(), t = !v ? 'Введите имя' : !/^[a-z][a-z0-9-]*$/.test(v) ? 'Только маленькие латинские буквы, цифры и дефис, первой идёт буква' : taken.includes(v) ? `Имя ${v} уже занято` : ''; er.textContent = t; er.hidden = !t; i.setAttribute('aria-invalid', String(!!t)); yes.setAttribute('aria-disabled', String(!!t || (sure && !sure.checked))); return !t; };
        w.querySelector('.in').oninput = () => check();
        hands((x) => { pick.name = i.value.trim(); pick.folder = w.querySelector('[name=f]')?.checked ?? false; if (x === 'back') { again(2); return; } if (check()) { make(h, chosen); open(wizard(h, 4)); } });
      } };
  }
  const p = poolsOf(h).find((x) => x.id === pick.made), arch = p.layout === 'archive';
  return { ...base, title: `Хранилище ${p.name} готово`, body: `<div class="b-made">${arch ? drawing(p) : niche(p, { cap: false })}<div><p><b>${tb(p.size)} места</b></p><p class="mut">${p.guard}. ${pick.folder && !arch ? 'Общая папка «Файлы» создана.' : ''}</p></div></div><ul class="b-next">${[['library', 'Добавить фильмы', 'Перетащить файлы или открыть папку', 'dialog:home/films'], arch ? ['pool', 'Посмотреть архив', 'Какой диск защищает остальные', `#archive/${p.id}`] : ['folder', 'Открыть папку на телефоне', 'Покажем QR-код и адрес', 'dialog:share/phone/files'], ['backup', 'Настроить резервную копию', 'Защита дисков не спасёт от случайного удаления', 'dialog:backups/create']].map(([k, t, s, to]) => `<li>${go(to, `${sign(k)}<span><b>${t}</b><small>${s}</small></span>${icon('chevron-right')}`, 'row')}</li>`).join('')}</ul>`, bar: btn('Готово', 'close:', { c: 'main' }) };
}
function make(h, list) {
  const s = hearth(h), g = pick.g, arch = g === 'archive', size = usable(list, g), top = Math.max(...list.map((d) => d.size)); let seen = false;
  list.forEach((d) => { Object.assign(d, { word: 'Исправен', has: '', fill: 0 }); if (arch && d.size === top && !seen) { d.role = 'guard'; seen = true; } });
  const p = { kind: 'pool', id: pick.name, name: pick.name, used: 0.002, size, s: 'ok', word: 'Работает', folders: pick.folder && !arch ? [{ kind: 'share', id: 'files', name: 'Файлы', glyph: '', size: 0, word: 'Открыта всей семье', who: 'Вся семья', files: 'Пусто', copy: 'Не копируется', posters: [] }] : [], other: [], disks: list, guard: g === 0 ? 'Без защиты от поломки' : `Выдержит поломку ${g === 2 ? 'двух дисков' : 'одного диска'}`, tech: arch ? 'Медиа-архив, mergerfs и SnapRAID' : `btrfs ${['single', 'raid1', 'raid1c3'][g]}`, ...(arch ? { layout: 'archive', fresh: [] } : {}) };
  s.pools.push(p); s.free = s.free.filter((d) => !list.includes(d)); s.folders.push(...p.folders); if (p.folders.length) h.access.files = { anna: 'edit', max: 'edit', sonya: 'view', guest: '' }; pick.made = p.id; settle(h);
  h.tasks.unshift({ at: h.now, kind: 'pool', name: p.name, what: 'Хранилище создано', who: 'Анна', s: 'ok', note: 'Готово за 40 секунд' }); draw();
}

export default {
  title: () => 'Хранилища',
  crumbs: (ctx) => { const s = many(ctx.home) ? serverBy(ctx.home, ctx.object) : hearth(ctx.home); return s ? [crumb(s)] : []; },
  node: () => 'pools',
  body(ctx) {
    const one = many(ctx.home) && serverBy(ctx.home, ctx.arg[0]), h = one ? { ...ctx.home, servers: [one] } : ctx.home, base = one ? listHref(ctx.home, 'pools', one) : '#pools', list = poolsOf(h), onDisks = ctx.arg.includes('disks'), free = freeOf(h).filter((d) => !d.gone).length, ill = list.find((p) => weakOf(p) && !p.swap), main = ill ? btn(`Заменить ${diskRef(weakOf(ill))}`, `dialog:plan/swap/${ill.id}/${weakOf(ill).id}`, { c: 'main' }) + btn('Создать хранилище', 'dialog:pools/create', { c: 'quiet' }) : free ? btn('Создать хранилище', 'dialog:pools/create', { c: 'main' }) : btn('Создать хранилище', 'dialog:pools/create');
    const top = (text, b) => `<section class="hero"><div class="words"><h1 class="t2">Хранилища</h1><p>${text}</p></div><div class="go">${b}</div></section>`;
    const pools = `<ul class="b-pools">${list.map((p) => row(h, p)).join('')}</ul>`;
    if (ctx.state === 'error') return `${top(list.length ? `Показаны данные на ${h.lastSeen}` : '', '')}${stale('Не удалось прочитать диски', 'Файлы на месте: сервер их не менял. Служба хранилищ не ответила за 10 секунд')}${list.length ? old(onDisks ? disks(h) : pools) : ''}`;
    if (!list.length) return empty(art.disk({}), 'Хранилища ещё нет', 'Оно собирает диски в одно место для фильмов, фото и документов', btn('Создать хранилище', 'dialog:pools/create', { c: 'main' }));
    return `${top(lead(h), main)}<nav class="tabs" aria-label="Разделы: Хранилища"><a href="${base}" ${onDisks ? '' : 'aria-current="page"'}>Хранилища<span>${list.length}</span></a><a href="${base}/disks" ${onDisks ? 'aria-current="page"' : ''}>Диски<span>${all(h).length}</span></a></nav>
    ${onDisks ? disks(h) : `${pools}${spare(h)}`}`;
  },
  dialogs: { create: (ctx) => { Object.assign(pick, { ids: null, name: '', folder: true }); return wizard(ctx.home, 1); } },
};
