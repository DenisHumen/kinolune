// SPDX-License-Identifier: MPL-2.0
// Everybody who may come in: people by folders in one table, and the window "add a person".
// Who watches what is never shown: only the number of devices.
import { art, btn, go, icon, more, failed, esc } from '../kit.js';
import { settle } from '../data.js';
import { open, say, draw } from '../mockup.js';
import { hands, hearth, choice, copyLine, face, plural } from './_storage.js';

export const MAY = [['', 'Нет'], ['view', 'Смотреть'], ['edit', 'Менять']];
export const foldersOf = (h) => h.servers.flatMap((s) => s.folders);
/** Change one right and keep the words of the folder and of the person true. */
export function allow(h, person, folder, v) {
  (h.access[folder] ||= {})[person] = v;
  const p = h.people.find((x) => x.id === person), all = foldersOf(h), mine = all.filter((f) => h.access[f.id]?.[person]), f = all.find((x) => x.id === folder), on = h.people.filter((x) => h.access[folder][x.id]);
  p.folders = !mine.length ? 'Папок нет' : mine.length === all.length ? 'Все папки' : mine.map((x) => x.name).join(', ');
  f.who = on.length === h.people.length ? 'Вся семья' : on.map((x) => x.name).join(', '); f.word = on.length === h.people.length ? 'Открыта всей семье' : on.length === 1 ? 'Открыта одному человеку' : `Открыта ${({ 2: 'двоим', 3: 'троим', 4: 'четверым' })[on.length] || 'нескольким'}`;
}
const devices = (h, p) => h.devices.filter((d) => d.who === p.id).length;

/* ---- a new person ---- */
const ROLE = {
  adult: { title: 'Взрослый', note: 'Видит все папки, кладёт и удаляет файлы', word: 'Обычный доступ', may: () => 'edit', sign: 'profile' },
  child: { title: 'Ребёнок', note: 'Фильмы до 12 лет и семейные фото, только смотреть', word: 'Детский доступ', may: (f) => (/films|photos/.test(f.id) ? 'view' : ''), sign: 'shield' },
  guest: { title: 'Гость', note: 'Только фильмы, только смотреть', word: 'Только смотреть', may: (f) => (f.id === 'films' ? 'view' : ''), sign: 'visible' },
};
export const code = (h, name) => ({ title: `Позовите: ${esc(name)}`, body: `<div class="qrs">${art.qr()}<ol class="how"><li>Покажите код человеку или отправьте ссылку</li><li>Он откроет её на своём телефоне</li><li>И сам придумает себе пароль</li></ol></div>${copyLine(`http://${hearth(h).ip}/i/7KQ2-M4XD`, 'Ссылка')}<p class="mut">Код сработает один раз, в течение суток и только в домашней сети.</p>` });
function add(h) {
  return { title: 'Добавить человека', body: `<label class="field"><span>Имя</span><input type="text" name="n" autocomplete="off" autofocus aria-describedby="p-er"></label><p class="b-er" id="p-er" role="alert" hidden></p><fieldset class="b-set"><legend>Кто это</legend><ul class="picks">${Object.entries(ROLE).map(([v, r]) => choice({ name: 'r', value: v, title: r.title, note: r.note, on: v === 'adult', pic: icon(r.sign) })).join('')}</ul></fieldset><p class="mut">Доступ к каждой папке можно поменять потом. Управлять системой сможете только вы.</p>`,
    bar: btn('Отмена', 'close:') + btn('Добавить', 'b:add', { c: 'main', more: 'aria-disabled="true"' }),
    ready(w) {
      const i = w.querySelector('[name=n]'), er = w.querySelector('.b-er'), yes = w.querySelector('.main'), check = () => { const v = i.value.trim(), t = h.people.some((p) => p.name.toLowerCase() === v.toLowerCase()) ? `${v} уже есть. Добавьте фамилию или прозвище` : ''; er.textContent = t; er.hidden = !t; i.setAttribute('aria-invalid', String(!!t)); yes.setAttribute('aria-disabled', String(!v || !!t)); return v && !t; };
      i.oninput = check;
      hands(() => { if (!check()) return; const r = ROLE[w.querySelector('[name=r]:checked').value], id = `p${h.people.length}`, name = i.value.trim(); h.people.push({ kind: 'person', id, name, word: r.word, folders: '', fresh: 1 }); foldersOf(h).forEach((f) => allow(h, id, f.id, r.may(f))); settle(h); draw(); open({ ...code(h, name), bar: btn('Отправить ссылку', 'say:Ссылка скопирована: вставьте её в сообщение') + btn('Готово', 'close:', { c: 'main' }) }); });
    } };
}

export default {
  title: () => 'Люди',
  node: () => 'people',
  body(ctx) {
    const h = ctx.home, all = foldersOf(h), n = h.people.length, main = btn('Добавить человека', 'dialog:people/add', { c: 'main' }), top = (t, b = main) => `<section class="hero"><div class="words"><h1 class="t2">Люди</h1><p>${t}</p></div><div class="go">${b}</div></section>`;
    if (ctx.state === 'error') return `${top(`Показаны данные на ${h.lastSeen}`, '')}${failed('Не удалось прочитать список людей', 'Войти по-прежнему можно. Доступ к папкам не изменился')}`;
    const cell = (p, f) => { const v = h.access[f.id]?.[p.id] || ''; return p.id === 'anna' ? '<span class="b-fix">Менять</span>' : `<span class="b-sel v${v}"><select data-may="${p.id}/${f.id}" aria-label="${esc(`${p.name}, папка «${f.name}»`)}">${MAY.map(([x, t]) => `<option value="${x}" ${x === v ? 'selected' : ''}>${t}</option>`).join('')}</select>${icon('chevron-down')}</span>`; };
    return `${top(n === 1 ? 'Пока только вы. Добавьте семью: у каждого будут свой вход и свои папки' : `${plural(n, 'человек', 'человека', 'человек')}. Один вход в систему, медиатеку и общие папки`)}
    <div class="tbl b-matrix"><table aria-label="Люди и папки"><thead><tr><th scope="col">Человек</th>${all.map((f) => `<th scope="col" class="opt"><a href="#share/${f.id}/access">${esc(f.name)}</a></th>`).join('')}<th scope="col" class="n opt">Устройства</th><td class="acts"><span class="vh">Действия</span></td></tr></thead><tbody>
    ${h.people.map((p) => `<tr data-obj="person/${p.id}"><td class="first"><a class="nm" href="#person/${p.id}">${face(p)}<span><b>${esc(p.name)}</b><small>${p.word}</small><small class="only-phone">${p.id === 'anna' ? 'Все папки' : p.folders}</small></span></a></td>${all.map((f) => `<td class="opt">${cell(p, f)}</td>`).join('')}<td class="n opt">${devices(h, p) ? go(`#person/${p.id}/devices`, String(devices(h, p)), 'b-num') : p.fresh ? '<span class="mut">Ждём входа</span>' : '<span class="mut">Нет</span>'}</td><td class="acts"><span>${more(p)}</span></td></tr>`).join('')}</tbody></table></div>
    ${all.length ? '<p class="mut b-foot">«Смотреть» значит открывать и скачивать. «Менять» значит ещё и класть, переименовывать и удалять.</p>' : `<p class="mut b-foot">Общих папок ещё нет. ${btn('Создать папку', 'dialog:shares/create', { c: 'small' })}</p>`}`;
  },
  ready(main, ctx) {
    main.onchange = (e) => { const at = e.target.dataset.may; if (!at) return; const [p, f] = at.split('/'), h = ctx.home, was = h.access[f][p], v = e.target.value, who = h.people.find((x) => x.id === p), dir = foldersOf(h).find((x) => x.id === f); const put = (x) => { allow(h, p, f, x); return draw(); }; put(v).then(() => document.querySelector(`[data-may="${at}"]`)?.focus()); say({ '': `${who.name} больше не видит «${dir.name}»`, view: `${who.name} может смотреть «${dir.name}»`, edit: `${who.name} может менять «${dir.name}»` }[v], () => put(was)); };
  },
  dialogs: { add: (ctx) => add(ctx.home), code: (ctx) => { const p = ctx.home.people.find((x) => x.id === ctx.arg[0]); return { ...code(ctx.home, p.name), bar: btn('Готово', 'close:', { c: 'main' }) }; } },
};
