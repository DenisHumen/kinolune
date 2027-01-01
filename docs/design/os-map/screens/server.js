// SPDX-License-Identifier: MPL-2.0
// One server: #server/<id> and its tabs updates, services, access. What stands in the case, how hard it works and who
// takes the memory. A server that is off keeps its page: since when, what is on it, how to wake it.
// Window: bays/<id>, which disk stands in which bay.
import { art, withMark, obj, icon, btn, go, page, section, say, caseOf, tb, ofSize, esc, failed } from '../kit.js';
import { draw, say as tell } from '../mockup.js';
import { serverBy, listHref, settle, comma, upper, many } from '../data.js';
import { hands, notFound, plural } from './_storage.js';
import { SYS, waves } from './system.js';

const get = (ctx) => serverBy(ctx.home, ctx.object), none = notFound('server', '#datacenter', 'Все серверы');
const gb = (v) => (v < 1 ? `${Math.round(v * 1000)} МБ` : `${comma(Math.round(v * 10) / 10)} ГБ`);

/** Who takes the memory: the system and every running app, the hungriest first. */
function eaters(s) {
  const on = s.containers.filter((c) => c.mem).sort((a, b) => b.mem - a.mem), own = s.mem[0] - on.reduce((a, c) => a + c.mem, 0), head = on.slice(0, 6), rest = on.slice(6);
  const rows = [...head.map((c) => [`#container/${c.id}`, obj('container', c.s, 'x24'), c.name, c.mem, c.cpu]), ...(rest.length ? [[listHref({ servers: [s] }, 'containers', s), obj('container', 'ok', 'x24'), `Ещё ${plural(rest.length, 'приложение', 'приложения', 'приложений')}`, rest.reduce((a, c) => a + c.mem, 0), rest.reduce((a, c) => a + c.cpu, 0)]] : []), ['#system/services', obj('system', 'ok', 'x24'), 'Сама система', own, 1]].sort((a, b) => b[3] - a[3]), top = Math.max(...rows.map((r) => r[3]));
  return `<ul class="eat">${rows.map(([to, sign, name, mem, cpu]) => `<li><a href="${to}">${sign}<b>${esc(name)}</b><svg class="bar" viewBox="0 0 100 4" preserveAspectRatio="none" aria-hidden="true"><rect class="u0" width="100" height="4"/><rect class="u9" width="${mem / top * 100}" height="4"/></svg><span>${gb(mem)}</span><small>${cpu} % процессора</small></a></li>`).join('')}</ul>`;
}
const TABS = {
  '': (h, s) => `${section('Что внутри', caseOf(s, '', { bare: true, rest: listHref(h, 'containers', s) }))}
    ${section('Нагрузка за сутки', waves(h, s))}
    ${section('Кто занимает память', eaters(s))}`,
  updates: SYS.updates, services: SYS.services, access: SYS.access,
};
/** What was on it when it was last seen. */
const last = (s, note = 'Каким он был, когда выключился') => section('Что на нём есть', `<ul class="facts">${[...s.pools.map((p) => [obj('pool', 'off', 'x24'), `Хранилище ${p.name}`, `${ofSize(p)}. ${p.other.map(([n]) => n).join(', ')}`]), ...s.containers.map((c) => [obj('container', 'off', 'x24'), c.name, `${c.what}. ${s.s === 'ok' ? c.word : 'Запустится вместе с сервером'}`])].map(([i, n, t]) => `<li>${i}<span><b>${esc(n)}</b><small>${t}</small></span></li>`).join('')}</ul>`, { note });

/* ---- the bays ---- */
const disksOf = (s) => [...s.pools.flatMap((p) => [...p.disks, ...(p.swap ? [p.swap.fresh] : [])]), ...s.free];
function bays(ctx) {
  const s = serverBy(ctx.home, ctx.arg[0]) || ctx.home.servers[0], list = disksOf(s), n = Math.max(8, list.length);
  return { title: 'Какой диск в каком отсеке?', size: 'wide', body: `<p>Мигните лампой и посмотрите на корпус. Номера нужны, чтобы при поломке вынуть именно тот диск.</p><ol class="bayset">${list.map((d, i) => `<li><span class="pic">${art.disk({ label: d.bay || d.tail, kind: d.media })}</span><span class="who"><b>${d.model}</b><small>${tb(d.size)}, номер ${d.sn}</small></span><label class="inp sel"><span class="vh">Отсек для ${d.model}, ${d.sn}</span><select data-bay="${i}"><option value="0">Не знаю</option>${Array.from({ length: n }, (_, k) => `<option value="${k + 1}" ${d.bay === k + 1 ? 'selected' : ''}>Отсек ${k + 1}</option>`).join('')}</select>${icon('chevron-down')}</label><button class="btn small" type="button" data-do="b:blink ${i}" aria-label="Мигнуть лампой: ${d.model}, ${d.sn}">${icon('blink')}<span>Мигнуть</span></button></li>`).join('')}</ol><p class="b-er" role="alert" hidden></p>`,
    bar: btn('Отмена', 'close:') + btn('Сохранить номера', 'b:save', { c: 'main' }),
    ready(w) {
      const er = w.querySelector('.b-er'), sel = [...w.querySelectorAll('[data-bay]')], twice = () => { const v = sel.map((x) => +x.value).filter(Boolean), t = v.find((x, i) => v.indexOf(x) !== i); er.hidden = !t; er.textContent = t ? `Отсек ${t} указан дважды` : ''; return t; };
      sel.forEach((x) => { x.onchange = twice; });
      hands((x) => {
        if (x.startsWith('blink')) { const li = sel[+x.slice(6)].closest('li'); w.querySelectorAll('.lit').forEach((y) => y.classList.remove('lit')); li.classList.add('lit'); li.querySelector('.btn span').textContent = 'Мигает'; setTimeout(() => { li.classList.remove('lit'); const t = li.querySelector('.btn span'); if (t) t.textContent = 'Мигнуть'; }, 8000); return; }
        if (twice()) return; list.forEach((d, i) => { d.bay = +sel[i].value; }); settle(ctx.home); w.close(); draw(); tell('Номера отсеков сохранены');
      });
    } };
}

export default {
  css: true,
  title: (ctx) => get(ctx)?.name || none.title(),
  crumbs: () => [],
  node: (ctx) => `server/${ctx.object}`,
  body(ctx) {
    const h = ctx.home, s = get(ctx); if (!s) return none.body();
    const main = s === h.servers[0], tab = TABS[ctx.tab] ? ctx.tab : '', weak = s.pools.flatMap((p) => p.disks).find((d) => d.s === 'warn' || d.s === 'bad'), ill = s.containers.find((c) => c.s === 'bad'), o = { ...s, s: 'ok' };
    if (s.s !== 'ok') return page(h, { o: s, art: withMark(art.server('off'), s.s), state: say(s.s, s.word), text: s.s === 'off' ? 'Остальной дом работает. Папки и приложения на этом сервере сейчас не открыть, файлы на дисках целы.' : 'Подождите, страница обновится сама.', main: s.s === 'off' ? btn('Включить по сети', `wake:${s.id}`, { c: 'main', icon: 'power' }) : '', tech: `${s.ip}, Kinolune OS ${s.version}`, body: `${last(s)}${s.s === 'off' ? section('Не включается?', `<ul class="points"><li>${icon('power')}<span>Проверьте, горит ли лампа на корпусе и на месте ли шнур</span></li><li>${icon('server')}<span>По сети сервер включается только по кабелю, по Wi-Fi не выйдет</span></li><li>${icon('check')}<span>Кнопка на корпусе включает его всегда</span></li></ul>`) : ''}` });
    if (ctx.state === 'error') return page(h, { o: s, blind: 'Действия вернутся, когда сервер ответит.', art: withMark(art.server('off'), 'bad'), state: say('bad', 'Не отвечает с 14:02'), text: 'Файлы на месте. Возможно, он перезагружается или отошёл кабель.', main: btn('Повторить', 'again:', { c: 'main', icon: 'refresh' }), body: last(s, `Данные на ${h.lastSeen}`) });
    return page(h, { o, tab, art: withMark(art.server(), weak ? 'warn' : ill ? 'bad' : 'ok'), state: weak ? say('warn', `${upper(weak.bay ? `диск ${weak.bay}` : weak.model)} изнашивается`) : ill ? say('bad', `${ill.name} не работает`) : say('ok', `Работает ${s.up}`),
      text: `${weak && ill ? `Ещё остановился ${ill.name}. ` : ''}${s.watching[0] ? `Подключено ${plural(s.watching[0], 'устройство', 'устройства', 'устройств')}, ${s.watching[1] ? `${s.watching[1]} смотрят фильм` : 'никто не смотрит'}` : 'Устройств пока нет'}. Внутри ${s.temp} °C, это нормально.${many(h) && main ? ' Главный: хранит вход и имя дома.' : ''}`,
      main: weak ? btn('Заменить диск', `dialog:plan/swap/${weak.pool}/${weak.id}`, { c: 'main' }) : btn('Подключить устройство', 'dialog:home/connect', { c: 'main', icon: 'qr-code' }), tech: `${s.ip}, Kinolune OS ${s.version}`,
      tabs: [['', 'Обзор'], ['updates', 'Обновления', ...(h.update ? [1] : [])], ['services', 'Службы'], ['access', 'Доступ']], body: TABS[tab](h, s, ctx.state) });
  },
  dialogs: { bays },
};
