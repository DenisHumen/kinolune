// SPDX-License-Identifier: MPL-2.0
// Two sides of one text (DIST-054). The text is the truth: a field of the form changes only its own line, so comments
// and keys the form does not know stay where they were. A small reader of the Compose subset, not a YAML library:
// the real one is on the server (POST /api/v1/apps/compose) and has the last word.
import { icon, btn, esc } from '../kit.js';
import { more } from './_forms.js';

const KNOWN = ['image', 'ports', 'volumes', 'environment', 'restart', 'mem_limit', 'container_name'];
const bare = (v) => v.replace(/\s+#.*$/, '').trim().replace(/^(['"])(.*)\1$/, '$2');
const pad = (l) => l.match(/^ */)[0].length;
const dull = (l) => !l.trim() || l.trim()[0] === '#';

/** What the text says: services, and for the chosen one its parts with their line numbers. */
export function read(text, want = '') {
  const L = text.split('\n'), out = { lines: L, services: [], name: '', image: null, ports: [], volumes: [], env: [], restart: null, mem: null, other: [], bad: [] };
  L.forEach((l, i) => { if (/^\s*\t/.test(l)) out.bad.push([i, 'Отступ сделан табуляцией. Нужны пробелы']); });
  const top = L.findIndex((l) => /^services:\s*(#.*)?$/.test(l));
  if (top < 0) { out.bad.push([0, 'Нет строки «services:». С неё начинается файл Compose']); return out; }
  let step = 0, end = L.length;
  for (let i = top + 1; i < L.length; i += 1) { if (dull(L[i])) continue; const p = pad(L[i]); if (!p) { end = i; break; } step ||= p; if (p === step && /^ *[\w.-]+:\s*(#.*)?$/.test(L[i])) out.services.push([bare(L[i]).slice(0, -1), i]); else if (p < step) out.bad.push([i, 'Отступ меньше, чем у строк рядом']); }
  const at = Math.max(0, out.services.findIndex((s) => s[0] === want)), me = out.services[at];
  if (!me) { out.bad.push([top, 'Внутри «services:» нет ни одного приложения']); return out; }
  const stop = out.services[at + 1]?.[1] ?? end; let key = null, in2 = 0;
  out.name = me[0]; out.from = me[1]; out.to = stop; out.step = step;
  for (let i = me[1] + 1; i < stop; i += 1) {
    const l = L[i]; if (dull(l)) continue; const p = pad(l); in2 ||= p; const k = p === in2 && l[p] !== '-' && l.match(/^ *([\w.-]+):(.*)$/);
    if (k) { key = k[1]; const v = bare(k[2]); if (key === 'image') out.image = { i, v }; else if (key === 'restart') out.restart = { i, v }; else if (key === 'mem_limit') out.mem = { i, v }; else if (!KNOWN.includes(key)) out.other.push([key, i, v]);
      else if (['ports', 'volumes', 'environment'].includes(key)) { out[`at_${key}`] = i; if (v[0] === '[') v.slice(1, -1).split(',').map((x) => bare(x.trim())).filter(Boolean).forEach((x) => item(key, x, i, true)); } continue; }
    if (p < in2) { out.bad.push([i, 'Отступ меньше, чем у строк рядом']); continue; }
    const t = l.trim(); if (['ports', 'volumes'].includes(key)) { if (t[0] === '-') item(key, bare(t.slice(1).trim()), i); else if (!/^[\w-]+:/.test(t)) out.bad.push([i, 'Перед значением нужна черта: «- »']); } else if (key === 'environment') item(key, t[0] === '-' ? bare(t.slice(1).trim()) : t.replace(/:\s*/, '='), i); else if (!/^(-|[\w."'/$-]+:)/.test(t)) out.bad.push([i, 'Не похоже ни на поле, ни на строку списка']);
  }
  out.in = in2 || step * 2;
  function item(k, v, i, flat = false) {
    if (k === 'ports') { const [, h, c, pr = ''] = v.match(/^(?:\d+\.[\d.]+:)?(?:([^:]*):)?([^:/]*)(\/\w+)?$/) || [0, v, '', '']; out.ports.push({ i, host: h ?? '', box: c, pr, flat }); } else if (k === 'volumes') { const [f, t = '', m = ''] = v.split(':'); out.volumes.push({ i, from: f, to: t, ro: /\bro\b/.test(m), flat }); } else { const c = v.indexOf('='); out.env.push({ i, k: c < 0 ? v : v.slice(0, c), v: c < 0 ? '' : bare(v.slice(c + 1)), flat }); }
  }
  return out;
}

const NOT = { privileged: 'Полный доступ к серверу не даём: взломанное приложение получило бы всё. Удалите строку «privileged»', network_mode: 'Сеть самого сервера приложению не даём. Удалите строку и откройте нужный порт', pid: 'Приложение не может видеть чужие процессы. Удалите строку «pid»', devices: 'Устройства сервера не даём. Видеокарта включается в пределах' };
/** What will not work, before it is started: [line, words, field?]. */
export function check(r, h, self = '') {
  const out = [...r.bad]; if (!r.name) return out;
  if (!r.image?.v) out.push([r.image?.i ?? r.from, 'Укажите образ: из чего запускать', 'image']);
  r.ports.forEach((p, n) => { const num = +p.host, c = h.servers[0].containers.find((x) => x.port === num && x.id !== self); if (!/^\d+$/.test(p.host) || num < 1 || num > 65535) out.push([p.i, p.host ? 'Порт: число от 1 до 65535' : 'Укажите порт, на котором открывать', `port-${n}`]); else if (c) out.push([p.i, `Порт ${num} занял ${c.name}. Свободен ${num + 1}`, `port-${n}`]); else if (num < 1024) out.push([p.i, 'Порты до 1024 держит сама система. Возьмите, например, 8096', `port-${n}`]); });
  r.volumes.forEach((v, n) => { if (v.from.endsWith('docker.sock')) out.push([v.i, 'Управление всеми контейнерами приложению не даём. Удалите строку', `vol-${n}`]); else if (!v.to.startsWith('/')) out.push([v.i, 'Путь внутри приложения начинается с «/»', `vol-${n}`]); else if (v.from[0] === '/' && !v.from.startsWith('/srv/pools/')) out.push([v.i, 'Такой папки в хранилищах нет. Выберите через «Обзор»', `vol-${n}`]); });
  r.other.forEach(([k, i, v]) => { if (NOT[k] && v !== 'false') out.push([i, NOT[k]]); });
  return out.sort((a, b) => a[0] - b[0]);
}

/* ---- changes: each touches as few lines as it can ---- */
const tail = (l) => l.match(/\s+#.*$/)?.[0] || '';
const quote = (v) => (/^[\w./@:-]+$/.test(v) && !/^\d+:\d+$/.test(v) ? v : `"${v}"`);
function setKey(r, key, val) { const L = [...r.lines], sp = ' '.repeat(r.in), had = { image: r.image, restart: r.restart, mem_limit: r.mem }[key]; if (had) { if (val === null) L.splice(had.i, 1); else L[had.i] = `${sp}${key}: ${val}${tail(L[had.i])}`; } else if (val !== null) L.splice((r.image?.i ?? r.from) + 1, 0, `${sp}${key}: ${val}`); return L.join('\n'); }
function setItem(r, it, val) { const L = [...r.lines], l = L[it.i], m = l.match(/^(\s*-\s*)/); if (val === null) { const key = ['ports', 'volumes', 'env'].find((k) => r[k].includes(it)), only = r[key].length === 1; L.splice(it.i, 1); if (only) { const at = r[`at_${key === 'env' ? 'environment' : key}`]; if (at !== undefined) L.splice(at, 1); } } else if (m) L[it.i] = `${m[1]}${quote(val)}${tail(l)}`; else { const c = val.indexOf('='); L[it.i] = `${' '.repeat(pad(l))}${val.slice(0, c)}: ${quote(val.slice(c + 1))}${tail(l)}`; } return L.join('\n'); }
function addItem(r, key, val) { const L = [...r.lines], sp = ' '.repeat(r.in), list = r[key === 'environment' ? 'env' : key], at = r[`at_${key}`]; if (list.length) { const last = list.at(-1), lead = L[last.i].match(/^(\s*-\s*)/); L.splice(last.i + 1, 0, lead ? `${lead[1]}${quote(val)}` : `${' '.repeat(pad(L[last.i]))}${val.replace('=', ': ')}`); } else if (at !== undefined) L.splice(at + 1, 0, `${sp}  - ${quote(val)}`); else { let end = r.to; while (end > r.from + 1 && !L[end - 1].trim()) end -= 1; L.splice(end, 0, `${sp}${key}:`, `${sp}  - ${quote(val)}`); } return L.join('\n'); }

/* ---- the two sides ---- */
let ed = null;
const inp = (id, label, v, { ph = '', mode = '', hide = false } = {}) => `<div class="inp"><input data-f="${id}" aria-label="${label}" value="${esc(v)}" placeholder="${ph}" ${mode ? `inputmode="${mode}"` : ''} autocomplete="off" spellcheck="false" ${hide ? 'type="password"' : ''}></div>`;
const gone = (id, what) => `<button class="ico" type="button" data-e="del:${id}" aria-label="Убрать: ${esc(what)}">${icon('close')}</button>`;
const err = (e, id) => { const x = e.find((y) => y[2] === id); return x ? `<p class="er" role="alert">${x[1]}</p>` : ''; };
const wrong = (e, id) => (e.some((y) => y[2] === id) ? ' wrong' : '');

function form() {
  const { r, e, self } = ed; if (!r.name) return `<div class="blank"><h2>Форма появится, когда текст станет понятен</h2><p class="mut">${r.bad[0]?.[1] || ''}</p></div>`;
  const plainFlat = r.ports.some((p) => p.flat) || r.volumes.some((v) => v.flat);
  const mem = ['Без предела', '256m', '512m', '1g', '2g', '4g', '8g'], said = ['Без предела', '256 МБ', '512 МБ', '1 ГБ', '2 ГБ', '4 ГБ', '8 ГБ'], now = r.mem?.v || mem[0]; if (!mem.includes(now)) { mem.push(now); said.push(now); }
  return `${r.services.length > 1 ? `<div class="chips svc" role="group" aria-label="Часть приложения">${r.services.map(([n]) => `<button class="chip" type="button" data-e="svc:${n}" aria-pressed="${n === r.name}">${n}</button>`).join('')}</div>` : ''}
  ${self ? '' : `<section><h3>Название</h3><p class="mut">Под этим именем приложение будет в списке</p>${inp('name', 'Название', r.name)}</section>`}
  <section class="${wrong(e, 'image')}"><h3>Что запустить</h3><p class="mut">Образ приложения. Его адрес есть на странице автора</p>${inp('image', 'Образ', r.image?.v || '', { ph: 'docker.io/автор/приложение:версия' })}${err(e, 'image')}</section>
  <section><h3>Адрес</h3><p class="mut">Слева номер, по которому приложение откроется дома: ${ed.h.servers[0].ip}:${esc(r.ports[0]?.host || '8090')}. Справа номер внутри приложения, он есть в его описании</p>${r.ports.map((p, n) => `<div class="line${wrong(e, `port-${n}`)}"><div class="three">${inp(`port-${n}-host`, 'Порт сервера', p.host, { mode: 'numeric' })}<i>${icon('chevron-right')}</i>${inp(`port-${n}-box`, 'Порт внутри', p.box, { mode: 'numeric' })}</div>${gone(`port-${n}`, `порт ${p.host}`)}${err(e, `port-${n}`)}</div>`).join('')}<button class="ln add" type="button" data-e="add:port">${icon('add')}Открыть ещё порт</button></section>
  <section><h3>Папки</h3><p class="mut">Слева папка сервера, справа её место внутри приложения. Остального оно не увидит</p>${r.volumes.map((v, n) => `<div class="line${wrong(e, `vol-${n}`)}"><div class="three wide">${`<div class="inp pathy"><input data-f="vol-${n}-from" aria-label="Папка сервера" value="${esc(v.from)}" autocomplete="off" spellcheck="false"><button class="btn small" type="button" data-do="dialog:build/browse/${n}">Обзор</button></div>`}<i>${icon('chevron-right')}</i>${inp(`vol-${n}-to`, 'Место внутри', v.to)}</div>${gone(`vol-${n}`, v.from)}<label class="ro"><input type="checkbox" data-f="vol-${n}-ro" ${v.ro ? 'checked' : ''}>Только смотреть, не менять</label>${err(e, `vol-${n}`)}</div>`).join('')}<button class="ln add" type="button" data-e="add:vol">${icon('add')}Дать ещё папку</button></section>
  <details class="else" ${ed.more || e.some((x) => /^env/.test(x[2] || '')) ? 'open' : ''}><summary>Для мастера${icon('chevron-down')}</summary><div>
  <section><h3>Настройки приложения</h3><p class="mut">Имена и значения берут из описания приложения</p>${r.env.map((v, n) => `<div class="line"><div class="three envy">${inp(`env-${n}-k`, 'Имя', v.k)}<i>=</i>${inp(`env-${n}-v`, `Значение ${v.k}`, v.v, { hide: /pass|secret|token|key/i.test(v.k) })}</div>${gone(`env-${n}`, v.k)}</div>`).join('')}<button class="ln add" type="button" data-e="add:env">${icon('add')}Добавить настройку</button></section>
  <section><ul class="togs"><li><label class="tog"><span><b>Запускать вместе с сервером</b><small>И снова, если приложение упадёт</small></span><input type="checkbox" role="switch" data-f="restart" ${/always|unless/.test(r.restart?.v || '') ? 'checked' : ''}></label></li><li><label class="tog"><span><b>Память, не больше</b><small>Дойдёт до предела, и его перезапустим, остальное не пострадает</small></span><div class="inp sel"><select data-f="mem" aria-label="Память, не больше">${mem.map((m, i) => `<option value="${m}" ${m === now ? 'selected' : ''}>${said[i]}</option>`).join('')}</select>${icon('chevron-down')}</div></label></li></ul></section>
  </div></details>
  ${r.other.length ? `<p class="mut kept">${icon('check')}<span>Форма не показывает, но сохранит: ${r.other.map((o) => `<code>${esc(o[0])}</code>`).join(', ')}</span></p>` : ''}${plainFlat ? '<p class="mut">Списки в одну строку правьте в тексте</p>' : ''}`;
}
const gutter = () => { const bad = new Map(ed.e.map((x) => [x[0], x[1]])); return ed.r.lines.map((_, i) => `<i class="${bad.has(i) ? 'bad' : ''}${ed.lit.includes(i) ? ' lit' : ''}">${i + 1}</i>`).join(''); };
const report = () => `<div class="verdict" role="status">${ed.e.length ? `<ul>${ed.e.map(([i, t]) => `<li><button type="button" data-e="line:${i}"><b>Строка ${i + 1}</b><span>${t}</span></button></li>`).join('')}</ul>` : `<p>${icon('check')}<span>Ошибок нет, можно ${ed.self ? 'сохранять' : 'запускать'}</span></p>`}</div>`;

/** editor(ctx, text, self): both sides; self is the id of a container that already runs. */
export function editor(ctx, text, self = '') {
  if (!ed || ed.self !== self || ed.start !== text) ed = { text, start: text, self, svc: '', lit: [], side: 'form' };
  ed.h = ctx.home; ed.r = read(ed.text, ed.svc); ed.e = check(ed.r, ctx.home, self);
  return `<div class="duo" data-side="${ed.side}"><div class="seg" role="group" aria-label="Вид"><button type="button" data-e="side:form" aria-pressed="${ed.side === 'form'}">Форма</button><button type="button" data-e="side:text" aria-pressed="${ed.side === 'text'}">Compose</button></div>
  <div class="form" data-form>${form()}</div><div class="code2"><header><h3>compose.yaml</h3><span><button class="ico" type="button" data-e="copy:" aria-label="Скопировать текст">${icon('copy')}</button></span></header><div class="paper"><div class="gut" aria-hidden="true">${gutter()}</div><textarea spellcheck="false" autocomplete="off" autocapitalize="off" wrap="off" aria-label="Файл Compose" rows="${ed.r.lines.length}">${esc(ed.text)}</textarea></div><div data-report>${report()}</div></div></div>`;
}
export const errors = () => ed?.e.length || 0;
export const volume = (n) => ed?.r.volumes[n];
export const changed = () => ed && ed.text !== ed.start;
export function reset() { ed = null; }
export function put(n, patch) { const v = { ...ed.r.volumes[n], ...patch }; change(setItem(ed.r, ed.r.volumes[n], `${v.from}:${v.to}${v.ro ? ':ro' : ''}`)); }

let root = null, told = () => {};
function change(text, from = '') {
  ed.text = text; ed.r = read(text, ed.svc); ed.e = check(ed.r, ed.h, ed.self); if (!root?.isConnected) return;
  const t = root.querySelector('textarea'); if (from !== 'text') t.value = text; t.rows = ed.r.lines.length; root.querySelector('.gut').innerHTML = gutter(); root.querySelector('[data-report]').innerHTML = report();
  const f = root.querySelector('[data-form]');
  if (from === 'text' || from === 'shape') f.innerHTML = form();
  else if (from) { /* typing in a field: keep the field, renew the words below the fields */ const s = f.querySelector(`[data-f="${from}"]`), a = s?.selectionStart; f.innerHTML = form(); const n = f.querySelector(`[data-f="${from}"]`); n?.focus({ preventScroll: true }); if (a !== null && a !== undefined && n?.type === 'text') n.setSelectionRange(a, a); } else f.innerHTML = form();
  told(ed.e.length, changed());
}
const lineOf = (id) => { const [k, n] = id.split('-'); return k === 'name' ? ed.r.from : k === 'image' ? ed.r.image?.i : k === 'mem' ? ed.r.mem?.i : k === 'restart' ? ed.r.restart?.i : ({ port: ed.r.ports, vol: ed.r.volumes, env: ed.r.env }[k] || [])[n]?.i; };
const light = (list) => { ed.lit = list.filter((x) => x !== undefined); if (root) root.querySelector('.gut').innerHTML = gutter(); };

/** Wake the two sides up; tell(errors, changed) is called after each change. */
export function wire(main, tell = () => {}) {
  root = main.querySelector('.duo'); told = tell; if (!root) return; tell(ed.e.length, changed());
  const set = (e) => {
    const id = e.target.dataset.f; if (!id) return; const [k, n, part] = id.split('-'), v = e.target.value.trim(), { r } = ed;
    if (k === 'name') { const to = v.toLowerCase().replace(/[^a-z0-9_.-]+/g, '-').replace(/^-+|-+$/g, ''); if (!to) return; const L = [...r.lines]; L[r.from] = L[r.from].replace(/[\w.-]+:/, `${to}:`); ed.svc = to; change(L.join('\n')); }
    if (k === 'image') change(setKey(r, 'image', v), id);
    if (k === 'mem') change(setKey(r, 'mem_limit', v === 'Без предела' ? null : v), id);
    if (k === 'restart') change(setKey(r, 'restart', e.target.checked ? 'unless-stopped' : '"no"'), id);
    if (k === 'port') { const p = { ...r.ports[n], [part]: v }; change(setItem(r, r.ports[n], `${p.host}:${p.box}${p.pr}`), id); }
    if (k === 'vol') { const p = { ...r.volumes[n], [part]: part === 'ro' ? e.target.checked : v }; change(setItem(r, r.volumes[n], `${p.from}:${p.to}${p.ro ? ':ro' : ''}`), id); }
    if (k === 'env') { const p = { ...r.env[n], [part]: v }; change(setItem(r, r.env[n], `${p.k}=${p.v}`), id); }
    light([lineOf(id)]);
  };
  root.addEventListener('input', (e) => { if (e.target.matches('textarea')) change(e.target.value, 'text'); else if (!e.target.matches('select,[type=checkbox],[data-f="name"]')) set(e); });
  root.addEventListener('change', (e) => { if (e.target.matches('select,[type=checkbox],[data-f="name"]')) set(e); });
  root.addEventListener('toggle', (e) => { if (e.target.matches('details')) ed.more = e.target.open; }, true);
  root.addEventListener('focusin', (e) => { if (e.target.dataset.f) light([lineOf(e.target.dataset.f)]); });
  root.addEventListener('keydown', (e) => { if (e.target.matches('textarea') && e.key === 'Enter') { const t = e.target, a = t.selectionStart, l = t.value.slice(0, a).split('\n').at(-1), sp = `\n${' '.repeat(pad(l) + (/:\s*$/.test(l) ? 2 : 0))}`; e.preventDefault(); t.setRangeText(sp, a, t.selectionEnd, 'end'); change(t.value, 'text'); } });
  root.addEventListener('click', (e) => {
    const b = e.target.closest('[data-e]'); if (!b) return; const [what, id] = b.dataset.e.split(':'), { r } = ed;
    if (what === 'side') { ed.side = id; root.dataset.side = id; root.querySelectorAll('.seg button').forEach((x) => x.setAttribute('aria-pressed', String(x.dataset.e === `side:${id}`))); }
    if (what === 'svc') { ed.svc = id; change(ed.text); }
    if (what === 'copy') navigator.clipboard?.writeText(ed.text).catch(() => {});
    if (what === 'line') { if (getComputedStyle(root.querySelector('.code2')).display === 'none') return; const t = root.querySelector('textarea'), a = r.lines.slice(0, +id).join('\n').length + (+id ? 1 : 0); t.focus(); t.setSelectionRange(a, a + r.lines[id].length); light([+id]); }
    if (what === 'del') { const [k, n] = id.split('-'); change(setItem(r, { port: r.ports, vol: r.volumes, env: r.env }[k][n], null)); }
    if (what === 'add') { const key = { port: 'ports', vol: 'volumes', env: 'environment' }[id], used = ed.h.servers[0].containers.map((c) => c.port); let p = 8090; while (used.includes(p) || r.ports.some((x) => +x.host === p)) p += 1; change(addItem(r, key, { port: `${p}:80`, vol: 'data:/data', env: 'TZ=Europe/Kyiv' }[id])); const n = ed.r[key === 'environment' ? 'env' : key].length - 1, f = root.querySelector(`[data-f="${id}-${n}-${{ port: 'host', vol: 'from', env: 'k' }[id]}"]`); f?.focus(); light([lineOf(`${id}-${n}`)]); }
  });
}
export { more };
