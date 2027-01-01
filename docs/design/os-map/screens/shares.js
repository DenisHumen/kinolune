// SPDX-License-Identifier: MPL-2.0
// Shared folders (#shares): what each holds, who opens it, whether it has a copy, and how to open it from a computer.
// The window "create a folder": name, place, people; the last look is the address.
import { art, btn, table, section, facts, empty, stale, old, mark, tb, esc } from '../kit.js';
import { open, draw } from '../mockup.js';
import { settle, many, serverBy, crumb } from '../data.js';
import { hands, poolsOf, hearth, choice, sign, addresses, face, plural } from './_storage.js';

const list = (h) => h.servers.flatMap((s) => s.folders);
/** Who may open a folder, as faces; the words say the same. */
export const faces = (h, f) => { const on = h.people.filter((p) => h.access[f.id]?.[p.id]); return `<span class="b-faces">${on.map((p) => face(p)).join('')}<span>${on.length === h.people.length ? 'Все' : on.length > 3 ? `${on.length} человека` : on.map((p) => p.name).join(', ')}</span></span>`; };
export const copyWord = (f) => (/^Не /.test(f.copy) ? `<span class="say off">${mark('off')}Копии нет</span>` : `<span class="say">${f.copy}</span>`);
const at = (h, f) => serverBy(h, f?.server) || hearth(h);
/** The three ways in. */
export const ways = (h, f) => facts([
  ['television', 'Windows', `В проводнике введите <code>\\\\${at(h, f).name}${f ? `\\${f.name}` : ''}</code>`, btn('Скопировать', 'say:Адрес скопирован', { c: 'small' })],
  ['laptop', 'Mac и Linux', `В файлах: «Подключиться к серверу», <code>smb://${at(h, f).name}.local${f ? `/${f.name}` : ''}</code>`, btn('Скопировать', 'say:Адрес скопирован', { c: 'small' })],
  ['qr-code', 'Телефон и планшет', 'Наведите камеру на QR-код', btn('Показать код', `dialog:share/phone/${f?.id || 'films'}`, { c: 'small' })]]);

const IDEAS = ['Музыка', 'Книги', 'Работа', 'Загрузки'];
const made = { name: '', who: 'all', id: '' };
function create(h, pool, done) {
  const pools = poolsOf(h).filter((p) => p.layout !== 'archive'), here = pools.find((p) => p.id === pool) || pools[0];
  if (!here) return { title: 'Создать общую папку', body: '<p>Папке нужно хранилище, а его ещё нет.</p>', bar: btn('Отмена', 'close:') + btn('Создать хранилище', 'dialog:pools/create', { c: 'main' }) };
  if (done) { const f = list(h).find((x) => x.id === made.id); return { title: `Папка «${esc(f.name)}» готова`, body: `<div class="qrs">${art.qr()}<div><p>Наведите камеру телефона на код, и папка откроется.</p><p class="mut">Вход тот же, что в Kinolune: имя и пароль.</p></div></div><div><p class="mut">На компьютере:</p>${addresses(serverBy(h, f.server) || hearth(h), f.name)}</div>`, bar: btn('Добавить файлы', `#share/${f.id}/files`) + btn('Готово', 'close:', { c: 'main' }) }; }
  const kids = h.people.filter((p) => p.id !== 'guest');
  return { title: 'Создать общую папку', body: `<label class="field"><span>Имя папки</span><input type="text" name="n" value="" autocomplete="off" autofocus aria-describedby="f-er"></label><div class="b-ideas" role="group" aria-label="Готовые имена">${IDEAS.map((t) => `<button type="button" class="chip" data-do="b:name ${t}">${t}</button>`).join('')}</div><p class="b-er" id="f-er" role="alert" hidden></p>
    ${pools.length > 1 ? `<fieldset class="b-set"><legend>Где хранить</legend><ul class="picks">${pools.map((p) => choice({ name: 'p', value: p.id, title: p.name, note: `Свободно ${tb(p.size - p.used)}. ${p.guard}`, on: p === here, pic: sign('pool') })).join('')}</ul></fieldset>` : ''}
    <fieldset class="b-set"><legend>Кто открывает</legend><ul class="picks">${choice({ name: 'w', value: 'all', title: 'Вся семья', note: `${kids.map((p) => p.name).join(', ')}: кладут и удаляют файлы`, on: true })}${choice({ name: 'w', value: 'me', title: 'Только я', note: 'Другие её не увидят' })}${choice({ name: 'w', value: 'some', title: 'Выбрать людей', note: 'Кому смотреть, а кому менять, решите на следующей странице' })}</ul></fieldset>`,
    bar: btn('Отмена', 'close:') + btn('Создать папку', 'b:make', { c: 'main', more: 'aria-disabled="true"' }),
    ready(w) {
      const i = w.querySelector('[name=n]'), er = w.querySelector('.b-er'), yes = w.querySelector('.main');
      const check = () => { const v = i.value.trim(), t = /[\\/:*?"<>|]/.test(v) ? 'В имени нельзя \\ / : * ? " < > |' : list(h).some((f) => f.name.toLowerCase() === v.toLowerCase()) ? `Папка «${v}» уже есть` : ''; er.textContent = t; er.hidden = !t; i.setAttribute('aria-invalid', String(!!t)); yes.setAttribute('aria-disabled', String(!v || !!t)); return v && !t; };
      i.oninput = check;
      hands((x) => {
        if (x.startsWith('name ')) { i.value = x.slice(5); check(); i.focus(); return; }
        if (!check()) return; const who = w.querySelector('[name=w]:checked').value, p = pools.find((y) => y.id === w.querySelector('[name=p]:checked')?.value) || here, id = `new-${list(h).length}`;
        h.access[id] = who === 'all' ? { anna: 'edit', max: 'edit', sonya: 'edit', guest: '' } : { anna: 'edit', max: '', sonya: '', guest: '' };
        const f = { kind: 'share', id, name: i.value.trim(), glyph: '', size: 0, word: who === 'all' ? 'Открыта всей семье' : 'Открыта только вам', who: who === 'all' ? 'Вся семья' : 'Анна', files: 'Пусто', copy: 'Не копируется', posters: [] };
        p.folders.push(f); if (p.folders !== hearth(h).folders) hearth(h).folders.push(f); made.id = id; settle(h); draw(); if (who === 'some') location.hash = `#share/${id}/access`; else open(create(h, p.id, true));
      });
    } };
}

const cols = (h, one) => [{ id: 'name', name: 'Папка', cell: (f) => `<a class="nm b-fold" href="#share/${f.id}">${art.folder(f.posters, f.glyph)}<span><b>${esc(f.name)}</b><small>${f.files}</small></span></a>`, by: (f) => f.name }, ...(one ? [] : [{ id: 'srv', name: 'Сервер', opt: 1, cell: (f) => f.server, by: (f) => f.server }]), { id: 'who', name: 'Кто открывает', state: 1, cell: (f) => faces(h, f), by: (f) => f.who }, { id: 'copy', name: 'Резервная копия', opt: 1, cell: copyWord, by: (f) => f.copy }, { id: 'size', name: 'Занимает', num: 1, opt: 1, cell: (f) => (f.size ? tb(f.size) : 'Пусто'), by: (f) => f.size }];

export default {
  title: () => 'Общие папки',
  crumbs: (ctx) => { const s = many(ctx.home) ? serverBy(ctx.home, ctx.object) : hearth(ctx.home); return s ? [crumb(s)] : []; },
  body(ctx) {
    const h = ctx.home, one = many(h) ? serverBy(h, ctx.object) : hearth(h), all = one ? one.folders : list(h), bare = all.filter((f) => f.size && /^Не /.test(f.copy)), top = (t, b) => `<section class="hero"><div class="words"><h1 class="t2">Общие папки</h1><p>${t}</p></div><div class="go">${b}</div></section>`, new1 = btn('Создать папку', 'dialog:shares/create', { c: 'main' });
    const grid = table({ id: 'shares', label: 'Общие папки', rows: all, sort: ['size', -1], one: (f) => btn('Открыть файлы', `#share/${f.id}/files`, { c: 'small' }), cols: cols(h, one) });
    if (ctx.state === 'error') return `${top(`Показаны данные на ${h.lastSeen}`, '')}${stale('Папки сейчас не открываются по сети', 'Служба общих папок остановилась. Файлы на месте, в браузере они доступны', btn('Перезапустить службу', 'say:Служба общих папок запущена', { c: 'main', icon: 'refresh' }))}${old(grid)}`;
    if (!all.length) return `${top('', '')}${empty(art.folder([], 'add'), 'Общих папок ещё нет', 'Общую папку видно на телефоне, компьютере и телевизоре', new1)}`;
    return `${top(`${plural(all.length, 'папка открывается', 'папки открываются', 'папок открываются')} с телефона, компьютера и телевизора${bare.length ? `. ${bare.length === 1 ? `У папки «${bare[0].name}» нет резервной копии` : `Без резервной копии: ${bare.map((f) => `«${f.name}»`).join(', ')}`}` : ''}`, new1)}
    ${grid}
    ${section('Открыть на другом устройстве', ways(h), { note: 'Вход тот же, что в Kinolune: имя и пароль' })}`;
  },
  dialogs: { create: (ctx) => create(ctx.home, ctx.arg[0]) },
};
