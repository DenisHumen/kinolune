// SPDX-License-Identifier: MPL-2.0
// Windows that change a pool. Each shows what there is now and what it will be: room, protection, time.
//   swap/<pool>/<disk>   add/<pool>   out/<pool>/<disk>   guard/<pool>   delete/<pool>   done/<disk>   wipe/<disk>
import { icon, art, btn, tb, esc, say as word, ofSize, diskName } from '../kit.js';
import { diskRef, upper } from '../data.js';
import { hands, poolsOf, freeOf, serverOf, usable, guardOf, films, saysFilms, ways, change, choice, picture, plural, sign, GUARD } from './_storage.js';
import { ring } from '../kit.js';

const poolOf = (ctx) => poolsOf(ctx.home).find((p) => p.id === ctx.arg[0]) || poolsOf(ctx.home)[0];
const survives = (p, g = guardOf(p)) => (g === 0 ? 'Ни одного' : GUARD[g]);
const hours = (tbs) => `около ${Math.max(2, Math.round(tbs * 2))} часов`;
const fig = (a, t, n) => `<figure>${a}<figcaption><b>${t}</b><small>${n}</small></figcaption></figure>`;
const points = (list) => `<ul class="points">${list.map(([i, t]) => `<li>${icon(i)}<span>${t}</span></li>`).join('')}</ul>`;
const free = (size, used) => tb(Math.max(0, size - used));
const cancel = btn('Отмена', 'close:');
/** Redraw a part of the window when a choice changes. */
const live = (w, f) => { const box = w.querySelector('.b-live'), yes = w.querySelector('[data-go]'), put = () => { const r = f(w); box.innerHTML = r.html; if (yes) { yes.setAttribute('aria-disabled', String(!r.ok)); if (r.to) yes.dataset.do = r.to; yes.classList.toggle('main', !r.grave); yes.classList.toggle('danger', !!r.grave); yes.querySelector('span').textContent = r.say || yes.dataset.say; } }; w.querySelector('.in').onchange = put; put(); };
const goBtn = (t) => btn(t, 'none:', { c: 'main', more: `data-go data-say="${t}"` });
const waiting = (text) => `<p class="wait" role="status">${ring(.25, 's')}${text}</p>`;

export default {
  title: () => 'Хранилища', body: () => '',
  dialogs: {
    swap(ctx) {
      const h = ctx.home, p = poolOf(ctx), spare = serverOf(h, p).free.filter((d) => !d.gone), given = p.disks.find((d) => d.id === ctx.arg[1]) || p.disks.find((d) => d.s === 'warn' || d.s === 'bad');
      const fill = (d) => d.fill ?? p.used / p.size, old = given || p.disks[0], fits = (d) => d.size >= old.size || p.size - usable([...p.disks.filter((x) => x !== old), d], guardOf(p)) < p.size - p.used;
      if (!spare.length) return { title: `Заменить ${diskRef(old)}?`, body: `<div class="swap">${fig(picture(old, fill(old)), diskName(old), old.word)}<i class="way" aria-hidden="true"></i>${fig(art.slot(), 'Новый диск', `От ${tb(old.size)}`)}</div>${points([['hard-drive', old.bay ? 'Вставьте новый диск в свободный отсек' : 'Подключите новый диск к серверу'], ['power', 'Свободных отсеков нет? Выключите сервер и поставьте новый диск на место старого']])}${waiting('Ждём новый диск. Окно увидит его само')}`, bar: btn('Закрыть', 'close:') };
      const good = spare.filter(fits).sort((a, b) => !!a.has - !!b.has || a.size - b.size), first = good[0] || spare[0], chosen = (w) => spare.find((d) => d.id === w?.querySelector('[name=new]:checked')?.value) || first;
      const draw = (d) => `<div class="swap">${fig(picture(old, fill(old)), diskName(old), old.word)}<i class="way run" aria-hidden="true"></i>${fig(picture(d), diskName(d), `${d.has ? 'С файлами' : d.age}, ${tb(d.size)}`)}</div>`;
      return { title: given ? `Заменить ${diskRef(old)}?` : 'Какой диск заменить?', body: `${given ? '' : `<ul class="picks b-two">${p.disks.map((d, i) => choice({ name: 'old', value: d.id, title: diskName(d), note: `${tb(d.size)}, служит ${d.age}`, on: !i, pic: sign('disk') })).join('')}</ul>`}
        ${given ? '<div class="b-live"></div>' : ''}
        ${spare.length > 1 || !given ? `<fieldset class="b-set"><legend>На какой</legend><ul class="picks">${spare.map((d) => choice({ name: 'new', value: d.id, title: `${diskName(d)}, ${tb(d.size)}`, note: d.has ? `${d.has}. Они сотрутся` : `${d.model}, пуст`, on: d === first, off: fits(d) ? '' : `Не подходит: нужен диск от ${tb(old.size)}`, pic: sign('disk') })).join('')}</ul></fieldset>` : ''}
        ${points([['check', 'Файлы доступны всё это время'], ['clock', `Перенос займёт ${hours(old.size * .62)}`], ['blink', `Когда старый диск можно вынуть, сервер скажет${old.bay ? ' и мигнёт его лампой' : ''}`]])}${given ? '' : '<div class="b-live" hidden></div>'}`, bar: cancel + goBtn('Заменить'),
        ready: (w) => live(w, () => ({ html: given ? draw(chosen(w)) : '', ok: good.length, to: `swap:${w.querySelector('[name=old]:checked')?.value || old.id}` })) };
    },

    add(ctx) {
      const h = ctx.home, p = poolOf(ctx), list = serverOf(h, p).free.filter((d) => !d.gone), g = guardOf(p), top = Math.max(...p.disks.map((d) => d.size));
      if (!list.length) return { title: `Добавить диск в ${p.name}`, body: `<div class="b-slot">${art.slot()}<div><p>Свободных дисков нет. Вставьте новый диск, и он появится в этом окне.</p>${waiting('Ждём новый диск')}</div></div>`, bar: btn('Закрыть', 'close:') };
      const big = (d) => g === 'archive' && d.size > top;
      return { title: `Добавить диск в ${p.name}`, body: `<ul class="picks">${list.map((d, i) => choice({ type: 'checkbox', name: 'd', value: d.id, title: `${diskName(d)}, ${tb(d.size)}`, note: d.has ? `${d.model}. ${d.has}. Они сотрутся` : `${d.model}, пуст`, on: !i, off: big(d) ? `Не подходит: больше диска защиты, он на ${tb(top)}` : '', pic: sign('disk') })).join('')}${choice({ type: 'checkbox', name: 'd', value: 'usb', title: 'USB-диск, 1 ТБ', off: 'Не подходит: USB-диск могут случайно вынуть', pic: sign('disk') })}</ul><div class="b-live"></div>`, bar: cancel + goBtn('Добавить'),
        ready: (w) => live(w, () => {
          const on = [...w.querySelectorAll('[name=d]:checked')].map((i) => list.find((d) => d.id === i.value)).filter(Boolean), all = [...p.disks, ...on], size = usable(all, g);
          return { ok: on.length, to: `say:${on.length > 1 ? 'Диски добавлены' : 'Диск добавлен'}, файлы распределяются`, html: `${films(all, g, { fresh: on.map((d) => d.id) })}${change([['Место', tb(p.size), tb(size)], ['Свободно', free(p.size, p.used), free(size, p.used)], ['Выдержит поломку', survives(p), survives(p)]])}<p class="mut">${g === 0 ? 'Защиты это не добавит. Чтобы файлы пережили поломку, откройте «Изменить защиту».' : 'Файлы доступны, пока сервер распределяет их по дискам.'}</p>` };
        }) };
    },

    out(ctx) {
      const p = poolOf(ctx), d = p.disks.find((x) => x.id === ctx.arg[1]) || p.disks.at(-1), g = guardOf(p), rest = p.disks.filter((x) => x !== d), size = usable(rest, g);
      const no = !rest.length ? 'Это единственный диск хранилища. Чтобы освободить его, перенесите папки в другое хранилище или удалите это.' : g === 1 && rest.length < 2 ? 'Для защиты от поломки нужны два диска. Сначала добавьте другой или уберите защиту.' : size < p.used ? `Файлы не поместятся: занято ${tb(p.used)}, а останется ${tb(size)}.` : '';
      return { title: no ? `${upper(diskRef(d))} вынуть нельзя` : `Вынуть ${diskRef(d)}?`, body: `${no ? `<p>${no}</p>` : `${films(p.disks, g, { gone: d.id })}${change([['Место', tb(p.size), tb(size)], ['Свободно', free(p.size, p.used), free(size, p.used)], ['Выдержит поломку', survives(p), survives(p)]])}${points([['swap', `Файлы перейдут на остальные диски, ${hours(d.size * .62)}`], ['check', 'Всё это время файлы доступны'], ['blink', 'Вынимайте диск, когда сервер скажет']])}`}`,
        bar: no ? btn('Закрыть', 'close:') : cancel + btn('Начать перенос', `say:${upper(diskRef(d))} отдаёт файлы. Пока не вынимайте его`, { c: 'main' }) };
    },

    guard(ctx) {
      const p = poolOf(ctx), g = guardOf(p), n = p.disks.length;
      if (g === 'archive') return { title: 'Защита медиа-архива', body: `${films(p.disks, g)}<p>${saysFilms(g)}. Другой защиты у архива нет.</p>`, bar: btn('Закрыть', 'close:') };
      return { title: 'Как беречь файлы?', body: `<ul class="picks">${ways(p.disks, p.used).map(([v, t, note, off]) => choice({ name: 'g', value: v, title: t, note, on: v === g, off: v === g ? '' : off, end: v === g ? '<small class="b-end">Сейчас</small>' : '' })).join('')}</ul><div class="b-live"></div>${n === 1 && serverOf(ctx.home, p).free.length ? `<p class="mut">Свободный диск уже есть. ${btn('Добавить его', `dialog:plan/add/${p.id}`, { c: 'small' })}</p>` : ''}`, bar: cancel + goBtn('Изменить защиту'),
        ready: (w) => live(w, () => { const to = +w.querySelector('[name=g]:checked').value, size = usable(p.disks, to); return { ok: to !== g, grave: !to && g, say: !to && g ? 'Убрать защиту' : '', to: to ? 'say:Файлы раскладываются заново, около 9 часов' : 'say:Защита снята. Вторые копии файлов удаляются', html: `${films(p.disks, to)}${change([['Место', tb(p.size), tb(size)], ['Свободно', free(p.size, p.used), free(size, p.used)], ['Выдержит поломку', survives(p), survives(p, to)]])}${!to && g ? `<p class="b-lose" role="status">${icon('info')}<span>Сломается один диск, и файлы пропадут</span></p>` : '<p class="mut">Защита от поломки не заменяет копию: удалённый файл пропадёт со всех дисков сразу.</p>'}` }; }) };
    },

    /** What disappears, what stays, and the way out first. */
    delete(ctx) {
      const h = ctx.home, p = poolOf(ctx), copied = (f) => h.copies.find((c) => c.share === f.id && c.where !== p.id), lost = p.folders.filter((f) => f.size && !copied(f)), kept = p.folders.filter(copied), arch = p.layout === 'archive', holds = h.copies.filter((c) => c.where === p.id);
      const rows = [...lost.map((f) => ['bad', f.name, `${tb(f.size)}, копии нет`, 'folder']), ...kept.map((f) => ['ok', f.name, `${tb(f.size)}, копия останется на ${copied(f).where}`, 'folder']), ...(arch ? [['bad', 'Фильмы и сериалы', `${tb(p.used)}, копии нет`, 'library']] : []), ...(holds.length ? [['bad', 'Резервные копии', `${holds.map((c) => `«${find(h, c.share)}»`).join(' и ')}: ${tb(p.used)}`, 'backup']] : [])];
      return { title: `Удалить ${arch ? 'архив' : 'хранилище'} ${p.name}?`, c: 'grave', body: `<p>${p.used < .01 ? 'Файлов здесь почти нет.' : `С дисков сотрётся ${tb(p.used)}. Вернуть будет нельзя.`}</p>
        ${rows.length ? `<ul class="b-fate">${rows.map(([s, n, t, k]) => `<li>${sign(k)}<span><b>${n}</b><small>${t}</small></span>${word(s === 'ok' ? 'ok' : 'bad', s === 'ok' ? 'Останется копия' : 'Пропадёт')}</li>`).join('')}</ul>` : ''}
        ${lost.length || holds.length ? `<div class="b-line"><p class="mut">${lost.length ? 'Файлы без копии можно сначала сохранить на другой диск' : 'После этого копий файлов не останется'}</p>${lost.length ? btn('Сделать копию', 'dialog:backups/create', { c: 'small' }) : ''}</div>` : ''}
        ${p.folders.length ? points([['stop', 'Immich и Paperless остановятся: их файлы лежат здесь'], ['hard-drive', `${plural(p.disks.length, 'диск', 'диска', 'дисков')} ${p.disks.length === 1 ? 'станет свободным' : 'станут свободными'}`]]) : ''}
        <label class="field"><span>Чтобы подтвердить, введите имя: <b>${esc(p.name)}</b></span><input type="text" data-must="${esc(p.name)}" autocomplete="off" spellcheck="false" autocapitalize="off"></label><label class="field"><span>Ваш пароль</span><input type="password" data-must="*" autocomplete="current-password"></label>`,
        bar: btn('Отмена', 'close:', { more: 'autofocus' }) + btn(arch ? 'Удалить архив' : 'Удалить хранилище', `say:${arch ? 'Архив' : 'Хранилище'} ${p.name} ${arch ? 'удалён' : 'удалено'}`, { c: 'danger', more: 'aria-disabled="true" data-yes' }) };
    },

    /** The end of a replacement: the old disk may leave. */
    done(ctx) {
      const d = freeOf(ctx.home).find((x) => x.id === ctx.arg[0]) || freeOf(ctx.home)[0];
      return { title: `Выньте ${diskRef(d)}`, body: `<div class="b-slot">${picture(d)}<div><p>${d.bay ? `Лампа отсека ${d.bay} мигает. Сервер выключать не нужно.` : `Ищите диск ${d.model} с номером ${d.sn}.`}</p>${waiting('Ждём, когда диск вынут')}</div></div>${points([['shield-check', 'Все файлы уже на новом диске, он проверен'], ['delete', 'На старом диске файлы ещё есть. Если отдаёте его, сначала сотрите']])}`, bar: btn('Стереть диск', `confirm:wipe/disk/${d.id}`) + btn('Диск вынут', `say:${upper(diskRef(d))} вынут${d.bay ? ', отсек свободен' : ''}`, { c: 'main' }) };
    },
  },
};
const find = (h, id) => h.servers.flatMap((s) => s.folders).find((f) => f.id === id)?.name || id;
