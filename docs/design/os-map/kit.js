// SPDX-License-Identifier: MPL-2.0
// The parts screens are built from. Every function returns an HTML string; no style attributes (CSP), no events:
// a click is data-do="<handler>:<argument>", see the top of mockup.js.
import { icon, obj, mark, worst, SAID } from './icons.js';
import { art, withMark, FILM } from './art.js';
import { actions, together } from './actions.js';
import { nameOf, signOf, hrefOf, diskName, diskWhere, upper, pct, tb, ofSize, KIND, comma } from './data.js';

export const esc = (t) => String(t).replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' })[c]);
const attr = (go) => (go?.[0] === '#' ? `href="${go}"` : `type="button" data-do="${esc(go || 'none:')}"`);
/** A link or a button, by what it does. */
export const go = (to, inner, c = '', more = '') => { const t = to?.[0] === '#' ? 'a' : 'button'; return `<${t} class="${c}" ${attr(to)} ${more}>${inner}</${t}>`; };
/** btn('Заменить', 'dialog:pool/swap/media', { c: 'main' | 'danger' | 'small', icon }) */
export const btn = (text, to, { c = '', icon: i = '', more = '' } = {}) => go(to, `${i ? icon(i) : ''}<span>${text}</span>`, `btn ${c}`, more);
export const say = (s, word) => `<span class="say ${s}">${mark(s)}${word}</span>`;
/** The "…" of an object. */
export const more = (o) => `<button class="ico" type="button" data-do="menu:${o.kind}/${o.id}" aria-haspopup="menu" aria-label="Действия: ${esc(nameOf(o))}">${icon('more')}</button>`;
export const section = (title, body, { side = '', c = '', note = '' } = {}) => `<section class="${c}"><div class="hd"><h2>${title}</h2>${side}</div>${note ? `<p class="mut note">${note}</p>` : ''}${body}</section>`;
export const seeAll = (text, to) => go(to, `${text}${icon('chevron-right')}`, 'ln');
/** The one look of a search field. attr: what the screen finds it by. */
export const seek = (label, attr = '', value = '') => `<label class="filter seek">${icon('search')}<input type="text" ${attr} value="${esc(value)}" placeholder="Найти" aria-label="${label}" autocomplete="off" spellcheck="false"></label>`;
/** rows of facts: [[icon, name, value, button?]] */
export const facts = (list) => `<ul class="facts">${list.map(([i, name, val, b]) => `<li>${i[0] === '<' ? i : icon(i)}<span><b>${name}</b><small>${val}</small></span>${b || ''}</li>`).join('')}</ul>`;
/** technical details: [[name, value, copy?]] */
export const sheet = (list) => `<dl class="sheet">${list.map(([n, v, copy]) => `<div><dt>${n}</dt><dd>${v}${copy ? `<button class="ico" type="button" data-do="say:Скопировано" aria-label="Скопировать: ${esc(n)}">${icon('copy')}</button>` : ''}</dd></div>`).join('')}</dl>`;
/** Shares of one whole, grey steps only: [[name, value]], total. */
export function usage(parts, total, free) {
  let x = 0; const W = 1000;
  const bars = parts.map(([, v], i) => { const w = v / total * W, r = `<rect class="u${i + 1}" x="${x.toFixed(1)}" width="${Math.max(w - 2, 1).toFixed(1)}" height="12"/>`; x += w; return r; }).join('');
  return `<svg class="usage" viewBox="0 0 ${W} 12" preserveAspectRatio="none" aria-hidden="true"><rect class="u0" width="${W}" height="12"/>${bars}</svg>
  <ul class="key">${parts.map(([n, v], i) => `<li><i class="u${i + 1}"></i>${n}<b>${tb(v)}</b></li>`).join('')}${free ? `<li><i class="u0"></i>Свободно<b>${tb(free)}</b></li>` : ''}</ul>`;
}
export const ring = (v, c = '') => `<svg class="ring ${c}" viewBox="0 0 36 36" aria-hidden="true"><circle cx="18" cy="18" r="15"/><circle class="v" cx="18" cy="18" r="15" pathLength="100" stroke-dasharray="${Math.round(v * 100)} 100" transform="rotate(-90 18 18)"/></svg>`;
export const bar = (v) => `<svg class="bar" viewBox="0 0 100 4" preserveAspectRatio="none" aria-hidden="true"><rect width="100" height="4" class="u0"/><rect width="${v * 100}" height="4" class="u9"/></svg>`;

/* ---- states of a page ---- */
/** Nothing here yet: the object itself, one phrase, one button. */
export const empty = (picture, title, text, button = '', lv = 2) => `<section class="blank"><div class="pic">${picture}</div><h${lv}>${title}</h${lv}><p class="mut">${text}</p>${button}</section>`;
/** Could not read: what failed, what about the files, what to do. Never looks like "empty". */
export const failed = (title, text, button = btn('Повторить', 'again:', { icon: 'refresh' })) => `<section class="blank fail" role="alert">${mark('bad', 'big')}<h2>${title}</h2><p class="mut">${text}</p>${button}</section>`;
/** The same for a page that still has its last data: a strip above them, said once. */
export const stale = (title, text, button = btn('Повторить', 'again:', { c: 'main', icon: 'refresh' })) => `<section class="lost" role="alert">${mark('bad', 'big')}<div><b>${title}</b><p>${text}</p></div>${button}</section>`;
export const old = (html) => `<div class="old" inert>${html}</div>`;
/** Grey places of the same size, without a running shine. */
export const loading = (title, rows = 4) => `<h1 class="vh">${esc(title)}, загружается</h1><section class="ghosts" aria-busy="true"><p class="vh" role="status">Загружаем</p><i class="g1"></i><i class="g2"></i>${'<i class="g3"></i>'.repeat(rows)}</section>`;

/* ---- tables ---- */
const tables = new Map();
/** The first cell of a row: sign, name, note. */
export const nameCell = (o, note = '', name = '') => `<a class="nm" href="${hrefOf(o)}">${obj(signOf(o), o.s || 'ok', 'x24')}<span><b>${esc(name || nameOf(o))}</b>${o.s && o.s !== 'ok' ? `<span class="vh">, ${SAID[o.s]}</span>` : ''}<small>${note}</small></span></a>`;
/**
 * table({ id, label, rows, cols, filters?, select?, one?, sort? })
 *   cols    [{ id, name, cell(row), by?(row), num?, opt?, state? }]   by sorts; num to the right; opt goes away on a phone
 *   rows    objects of data.js (a menu and the right click then work by themselves) or any { key }
 *   filters [{ id, name, test(row) }]   select  the capsule with common actions   one(row)  the one fitting action of a row
 *   sort    [column id, 1 | -1]
 */
export function table(spec) {
  const was = tables.get(spec.id), t = { ...spec, sort: was?.sort || spec.sort, filter: was?.filter || spec.filters?.[0]?.id, picked: was?.picked || new Set() };
  tables.set(spec.id, t);
  return `<div class="tbl" id="t-${spec.id}">${inner(t)}</div>`;
}
const key = (r) => r.key || `${r.kind}/${r.id}`;
function inner(t) {
  let rows = t.rows; const f = t.filters?.find((x) => x.id === t.filter); if (f?.test) rows = rows.filter(f.test);
  const col = t.sort && t.cols.find((c) => c.id === t.sort[0]);
  if (col) rows = [...rows].sort((a, b) => { const x = col.by(a), y = col.by(b); return (typeof x === 'number' ? x - y : String(x).localeCompare(String(y), 'ru')) * t.sort[1]; });
  const head = (c) => (c.by ? `<th scope="col" class="${c.num ? 'n ' : ''}${c.opt ? 'opt' : ''}" aria-sort="${t.sort?.[0] === c.id ? (t.sort[1] > 0 ? 'ascending' : 'descending') : 'none'}"><button type="button" data-do="sort:${t.id}/${c.id}">${c.name}${icon(t.sort?.[0] === c.id && t.sort[1] > 0 ? 'chevron-up' : 'chevron-down', 'dir')}</button></th>` : `<th scope="col" class="${c.num ? 'n ' : ''}${c.opt ? 'opt' : ''}">${c.name}</th>`);
  const acts = t.one || t.rows.some((r) => r.kind);
  return `${t.filters ? `<div class="chips" role="group" aria-label="Показать">${t.filters.map((x) => { const n = x.test ? t.rows.filter(x.test).length : t.rows.length; return n ? `<button type="button" class="chip" aria-pressed="${x.id === t.filter}" data-do="filter:${t.id}/${x.id}">${x.name}<span>${n}</span></button>` : ''; }).join('')}</div>` : ''}
  <table aria-label="${esc(t.label)}" class="${t.picked.size ? 'picking' : ''}"><thead><tr>${t.select ? '<td class="pick"></td>' : ''}${t.cols.map(head).join('')}${acts ? '<td class="acts"><span class="vh">Действия</span></td>' : ''}</tr></thead><tbody>
  ${rows.map((r) => `<tr ${r.kind ? `data-obj="${r.kind}/${r.id}"` : ''} ${t.picked.has(key(r)) ? 'class="on"' : ''}>${t.select ? `<td class="pick"><label><input type="checkbox" data-pick="${t.id}|${key(r)}" ${t.picked.has(key(r)) ? 'checked' : ''} aria-label="Выбрать: ${esc(r.kind ? nameOf(r) : key(r))}"></label></td>` : ''}${t.cols.map((c, i) => `<td class="${i === 0 ? 'first ' : ''}${c.num ? 'n ' : ''}${c.opt ? 'opt ' : ''}${c.state ? 'state' : ''}">${c.cell(r)}</td>`).join('')}${acts ? `<td class="acts"><span>${t.one?.(r) || ''}${r.kind ? more(r) : ''}</span></td>` : ''}</tr>`).join('')}</tbody></table>
  ${rows.length ? '' : `<p class="none mut">${t.none || 'Здесь пусто'}</p>`}`;
}
const redraw = (t) => { const e = document.getElementById(`t-${t.id}`); if (e) e.innerHTML = inner(t); };
export const tableDo = {
  sort(id, c) { const t = tables.get(id); t.sort = [c, t.sort?.[0] === c ? -t.sort[1] : 1]; redraw(t); document.querySelector(`[data-do="sort:${id}/${c}"]`)?.focus(); },
  filter(id, f) { const t = tables.get(id); t.filter = f; redraw(t); document.querySelector(`[data-do="filter:${id}/${f}"]`)?.focus(); },
  pick(id, k, on) { const t = tables.get(id); t.picked[on ? 'add' : 'delete'](k); redraw(t); document.querySelector(`[data-pick="${id}|${k}"]`)?.focus(); return t; },
  clear() { tables.forEach((t) => { if (t.picked.size) { t.picked.clear(); redraw(t); } }); },
  picked: () => { for (const t of tables.values()) if (t.picked.size && document.getElementById(`t-${t.id}`)) return t.rows.filter((r) => t.picked.has(key(r))); return []; },
};
export const pickBar = (h, rows) => `<div class="pickbar glass" role="toolbar" aria-label="Выбранное"><b aria-live="polite">Выбрано: ${rows.length}</b>${together(h, rows).map((x) => `<button type="button" data-do="many:${x.id}">${icon(x.icon)}${x.many}</button>`).join('') || '<span class="mut">Общих действий нет</span>'}<button class="ico" type="button" data-do="unpick:" aria-label="Снять выбор">${icon('close')}</button></div>`;

/* ---- pages ---- */
const actRow = (x) => `<li>${go(x.off ? '' : x.do, `${icon(x.icon)}<span><b>${x.name}</b>${x.off || x.hint ? `<small>${x.off || x.hint}</small>` : ''}</span>`, `act${x.danger ? ' danger' : ''}`, x.off ? 'aria-disabled="true"' : '')}</li>`;
export const actList = (groups) => groups.map((g) => `<ul>${g.map(actRow).join('')}</ul>`).join('');
/**
 * page(h, { o, art, state?, text, main, tech, tabs, tab, body }): the page of one object.
 *   blind  why there are no actions now (the object cannot be read)
 *   main  the white button ('' when nothing fits)   tabs  [[id, name, count?]], the first is the plain address   body  the tab
 */
export function page(h, { o, art: picture = '', state = '', text = '', main = '', tech = '', tabs = [], tab = tabs[0]?.[0], body = '', wide = false, blind = '' }) {
  const groups = actions(h, o).map((g) => g.filter((x) => x.do !== `#${o.kind}/${o.id}`)).filter((g) => g.length), base = hrefOf(o);
  return `<div class="page"><div class="col"><section class="head${wide ? ' over' : ''}">${picture ? `<div class="pic">${picture}</div>` : ''}<div class="words"><h1>${esc(nameOf(o))}</h1><p class="state">${state || say(o.s || 'ok', o.word || '')}</p>${text ? `<p class="mut">${text}</p>` : ''}
    <div class="go">${main}${blind ? '' : btn('Все действия', `sheet:${o.kind}/${o.id}`, { c: 'quiet less', more: 'aria-haspopup="menu"' })}</div>${tech ? `<p class="tech">${tech}</p>` : ''}</div></section>
    ${tabs.length ? `<nav class="tabs" aria-label="Разделы: ${esc(nameOf(o))}">${tabs.map(([id, name, n], i) => `<a href="${base}${i ? `/${id}` : ''}" ${id === tab ? 'aria-current="page"' : ''}>${name}${n === undefined ? '' : `<span>${n}</span>`}</a>`).join('')}</nav>` : ''}<div class="body">${body}</div></div>
    <aside class="side" aria-label="Что можно сделать"><h2>Что можно сделать</h2>${blind ? `<p class="mut">${blind}</p>` : actList(groups)}</aside></div>`;
}
/** listPage({ title, lead, main, body }): a list of objects, full width, no panel. */
export const listPage = ({ title, lead = '', main = '', body = '' }) => `<section class="hero"><div class="words"><h1 class="t2">${title}</h1>${lead ? `<p class="mut">${lead}</p>` : ''}</div><div class="go">${main}</div></section>${body}`;

/* ---- objects in a case ---- */
/** A disk in its bay; big: 88 x 126, small: a plate. */
export const bay = (d, used = 0, small = false) => `<a class="bay" href="${hrefOf(d)}" data-obj="disk/${d.id}" aria-label="${esc(`${upper(diskWhere(d))}: ${d.word.toLowerCase()}`)}" ${small ? `title="${esc(`${d.model}, ${tb(d.size)}, ${d.temp} °C`)}"` : ''}>${withMark(small ? art.plate({ s: d.s, label: d.bay || d.tail.slice(-3), kind: d.media }) : art.disk({ used, s: d.s, label: d.bay || d.tail, kind: d.media }), d.s)}</a>`;
/** A pool is one niche round its disks. */
export const niche = (p, { small = false, cap = true } = {}) => `<div class="niche n${small ? 'x' : p.disks.length}" data-obj="pool/${p.id}"><div class="row">${p.disks.map((d) => bay(d, p.used / p.size, small)).join('')}${p.swap ? `<i class="to" aria-hidden="true"></i>${bay(p.swap.fresh, p.swap.v)}` : ''}</div>${cap ? `<a class="cap" href="${hrefOf(p)}"><b>${esc(p.name)}</b><span>${ofSize(p)}</span></a>` : ''}</div>`;
/** The open case of a server: disks at the left, containers at the right; stale: the time of old data; bare: without its header; rest: where the list of containers is. */
export function caseOf(s, stale = '', { bare = false, rest = '#containers' } = {}) {
  const disks = s.pools.reduce((n, p) => n + p.disks.length + (p.swap ? 1 : 0), 0) + s.free.length, small = disks > 8;
  const boxes = [...s.containers].sort((a, b) => (b.s === 'bad') - (a.s === 'bad')), cut = boxes.length > 6 ? 5 : boxes.length;
  const shown = s.containers.length > 6 ? boxes : s.containers;
  return `<section class="case edge${stale ? ' stale' : ''}" aria-label="Сервер ${esc(s.name)}" data-obj="server/${s.id}">${bare ? '' : `<header><a href="${hrefOf(s)}">${obj('server', 'ok', 'x24')}<b>${esc(s.name)}</b></a>
    <ul class="load"><li class="ip">${s.ip}</li><li><a href="${hrefOf(s)}">Процессор <b>${s.cpu} %</b></a></li><li><a href="${hrefOf(s)}">Память <b>${comma(s.mem[0])}</b> из ${s.mem[1]} ГБ</a></li><li><b>${s.temp} °C</b></li></ul>
    <span class="seen">${stale ? `Данные на ${stale}` : s.watching[0] ? `${s.watching[0]} устройств, ${s.watching[1]} смотрят` : 'Устройств пока нет'}</span>${btn('Подключить', 'dialog:home/connect', { c: 'small', icon: 'qr-code' })}</header>`}
  <div class="inside"><div class="bays">${disks > 24 ? s.pools.map((p) => `<a class="cap line" href="${hrefOf(p)}">${obj('pool', p.s, 'x24')}<b>${p.name}</b><span>${p.disks.length} дисков, ${ofSize(p)}</span></a>`).join('')
    : `${s.pools.map((p) => niche(p, { small })).join('')}${s.free.map((d) => `<div class="niche n1" data-obj="disk/${d.id}"><div class="row">${bay(d, 0, small)}</div><a class="cap" href="${hrefOf(d)}"><b>${d.gone ? 'Можно вынуть' : 'Свободен'}</b><span>${tb(d.size)}</span></a></div>`).join('')}`}</div>
  ${s.containers.length ? `<ul class="boxes" aria-label="Контейнеры">${shown.slice(0, cut).map((c) => `<li data-obj="container/${c.id}"><a href="${hrefOf(c)}">${withMark(art.container(c.glyph, c.s), c.s)}<span>${esc(c.name)}</span>${c.s === 'ok' ? '' : `<span class="vh">, ${c.word}</span>`}</a></li>`).join('')}${boxes.length > cut ? `<li><a href="${rest}"><span class="thing rest">${boxes.length - cut}</span><span>Ещё ${boxes.length - cut}</span></a></li>` : boxes.length < 6 ? `<li>${go('dialog:containers/install', `<span class="thing">${art.box()}</span><span>Установить</span>`, 'quiet')}</li>` : ''}</ul>` : `<div class="noapps">${art.container('home', 'off')}<div><b>Приложений пока нет</b><small>Фото с телефонов, умный дом и документы ставятся из каталога</small>${btn('Установить приложение', 'dialog:containers/install', { c: 'small' })}</div></div>`}</div></section>`;
}
/** Two or three servers: a strip for each, the full drawing is on its page. A server that is off says since when and how to wake it. */
export const strip = (s) => (s.s !== 'ok' ? `<section class="strip edge" aria-label="Сервер ${esc(s.name)}" data-obj="server/${s.id}"><a class="nm" href="${hrefOf(s)}">${withMark(art.server('off'), s.s)}<span><b>${esc(s.name)}</b><small>${s.ip}</small></span></a><p class="gone">${s.word}. Папки и приложения на нём сейчас не открыть.</p>${s.s === 'off' ? btn('Включить по сети', `wake:${s.id}`, { c: 'small' }) : ''}${more(s)}</section>` : `<section class="strip edge" aria-label="Сервер ${esc(s.name)}" data-obj="server/${s.id}"><a class="nm" href="${hrefOf(s)}">${withMark(art.server(s.s), worst([...s.pools, ...s.containers].map((x) => x.s)))}<span><b>${esc(s.name)}</b><small>${s.ip}</small></span></a>
  <div class="bays">${s.pools.map((p) => `<div class="niche nx" data-obj="pool/${p.id}"><div class="row">${p.disks.map((d) => bay(d, 0, true)).join('')}</div><a class="cap" href="${hrefOf(p)}"><b>${p.name}</b><span>${pct(p)} %</span></a></div>`).join('')}</div>
  <ul class="load"><li>Процессор <b>${s.cpu} %</b></li><li>Память <b>${comma(s.mem[0])}</b> из ${s.mem[1]} ГБ</li><li>Контейнеры <b>${s.containers.length}</b></li></ul>${more(s)}</section>`);

export const poster = ([f, t, y]) => `<li><a href="#library/${f}"><img src="${FILM}${f}-poster.jpg" alt="" width="240" height="360" loading="lazy"><b>${t}</b><small>${y}</small></a></li>`;
/** The only light of a page: the posters that are on it, blurred. No posters, no light. */
export const lamp = (films) => (films.length ? `<div class="lamp" aria-hidden="true">${films.slice(0, 6).map(([f]) => `<img src="${FILM}${f}-poster.jpg" alt="">`).join('')}</div>` : '');
export { icon, obj, mark, art, withMark, worst, SAID, FILM, KIND, nameOf, signOf, hrefOf, diskName, tb, pct, ofSize };
