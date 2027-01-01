// SPDX-License-Identifier: MPL-2.0
// An app of one's own (#/build) and the settings of one that runs: a form and a Compose file side
// by side. They are one text. The server reads it (POST /apps/compose) and writes what was changed
// in the form into it, line by line (POST /apps/compose/text); here is only where to show what.

import { post } from '../api.js';
import { onSignOut, store } from '../store.js';
import { blank, button, copyText, dialog, h, icon, listPage, select, t, toast } from '../ui.js';
import { ask, coresWord, doorOf, enc, freePort, limitWord, memorySteps, pickFolder, poolOptions, pools, problemText, save, title as titleOf } from './apps-parts.js';

/** What an empty page begins with; the port is one that nobody uses. */
const start = (port) => `services:
  app:
    image: ""
    ports:
      - "${port}:80"
    volumes:
      - ./data:/data
`;
/** Keys the form shows, or that change nothing here; the others it only keeps. */
const SHOWN = ['image', 'ports', 'volumes', 'environment', 'mem_limit', 'cpus', 'restart', 'container_name', 'devices'];

/* ---- which line speaks of what ---- */

/** The lines of a Compose file by their path: 'services.web.ports.0' → { line, text }. The server reads the file; this only finds places. */
export function linesOf(text) {
  const out = new Map();
  const stack = [];
  text.split('\n').forEach((raw, line) => {
    const body = raw.replace(/(^|\s)#.*$/, '');
    if (!body.trim()) return;
    const pad = /^ */.exec(body)[0].length;
    let rest = body.trim();
    const dash = /^-(\s|$)/.test(rest);
    while (stack.length && (stack.at(-1).pad > pad || (stack.at(-1).pad === pad && (!dash || stack.at(-1).dash)))) stack.pop();
    let up = stack.at(-1);
    if (dash) {
      if (!up) return;
      up.n = (up.n ?? -1) + 1;
      rest = rest.slice(1).trim();
      const path = `${up.path}.${up.n}`;
      out.set(path, { line, text: rest });
      up = { pad, dash, path };
      stack.push(up);
    }
    const m = /^(?:"([^"]+)"|'([^']+)'|([\w./$-]+))\s*:(?:\s+(.*))?$/.exec(rest);
    if (!m) return;
    const path = [up?.path, m[1] || m[2] || m[3]].filter(Boolean).join('.');
    out.set(path, { line, text: m[4] || '' });
    if (!dash) stack.push({ pad, path });
  });
  return out;
}

const KEY = { mounts: 'volumes', env: 'environment', memory: 'mem_limit', after: 'depends_on', health: 'healthcheck', shm: 'shm_size', stop_seconds: 'stop_grace_period', work_dir: 'working_dir' };
const placeOf = (where) => /^services\.([^.]+)(?:\.([a-z_]+)(?:\.(.+))?)?$/.exec(where) || [];

/** The line a problem (or a field) is about, or -1. */
function lineFor(lines, app, where, value = '') {
  const [, name, part, n] = placeOf(where);
  if (!name) return (lines.get(where) || (['services', 'web'].includes(where) ? lines.get('services') : null))?.line ?? -1;
  const base = `services.${name}.${KEY[part] || part}`;
  const s = app?.services?.find((x) => x.name === name);
  const items = [...lines].filter(([k]) => k.startsWith(`${base}.`)).map(([k, x]) => ({ ...x, key: k.slice(base.length + 1) }));
  const number = (v) => new RegExp(`(^|\\D)${v}(\\D|$)`);
  let hit = null;
  if (n !== undefined && ['mounts', 'volumes'].includes(part)) hit = items.find((x) => s?.mounts?.[n] && x.text.includes(s.mounts[n].target));
  if (n !== undefined && part === 'ports') hit = items.find((x) => s?.ports?.[n] && number(s.ports[n].host).test(x.text));
  if (n !== undefined && ['env', 'environment'].includes(part)) { const key = part === 'env' ? s?.env?.[n]?.name : n; hit = key && items.find((x) => x.key === key || new RegExp(`^["']?${key.replace(/[^\w]/g, '.')}=`).test(x.text)); }
  const word = String(value).split(' ')[0];
  if (!hit && word) hit = items.find((x) => x.text.includes(word) || x.key === word);
  return (hit || lines.get(base) || lines.get(`services.${name}`))?.line ?? -1;
}

/** The field of the form a problem is about. */
function fieldFor(app, where) {
  if (where === 'title' || where === 'id') return 'title';
  if (where === 'web') return 'web';
  const [, name, part, n] = placeOf(where);
  const s = app?.services?.find((x) => x.name === name);
  if (part === 'image') return 'image';
  if (part === 'memory') return 'memory';
  if (n !== undefined && part === 'ports') return `port-${n}`;
  if (n !== undefined && ['mounts', 'volumes'].includes(part)) return `dir-${n}`;
  if (part === 'env') return `env-${n}`;
  if (part === 'environment' && n) return `env-${s?.env?.findIndex((e) => e.name === n)}`;
  return '';
}

/** The first line that stands at a depth nobody opened: the reader of YAML often names only where the block began. */
function oddLine(text) {
  const open = [-1];
  for (const [i, row] of text.split('\n').entries()) {
    if (/^\s*(#|$)/.test(row)) continue;
    if (/^ *\t/.test(row)) return i;
    const pad = /^ */.exec(row)[0].length;
    if (pad > open.at(-1)) { open.push(pad); continue; }
    while (open.at(-1) > pad) open.pop();
    if (open.at(-1) !== pad) return i;
  }
  return -1;
}

/** "yaml: line 3: …" → the line and plain words; the words of the reader stay under them. */
function broken(message, text) {
  const odd = oddLine(text);
  const line = odd >= 0 ? odd : Number(/line (\d+)/.exec(message)?.[1] || 1) - 1;
  return { line: Math.max(0, line), text: /line \d+/.test(message) ? t('build.broken_line') : t('build.broken'), raw: message.replace(/^not a compose file: /, '') };
}

/* ---- the two sides ---- */

/**
 * editor({ text, title, web, self, pool, tell }) → { el, state, ready(), first(), fail(problems) }
 *   self     an app that runs already: its hidden passwords stay, its own ports are not taken
 *   tell()   after every change; state has errors, touched, app, text, title, web, pool
 */
function editor({ text, title = '', web, self = null, pool = '', values = {}, touched = false, tell = () => {} }) {
  const st = { text, title, titled: Boolean(title), web, pool, values, touched, app: null, problems: [], broken: null, svc: '', local: new Map(), typed: new Map(), lines: linesOf(text), lit: -1, extra: null, lost: null, errors: 0, busy: 0, start: text };
  let side = 'form';
  let timer = 0;
  let master = false;
  let chain = Promise.resolve();
  const el = h('div.duo', { 'data-side': side, 'data-testid': 'compose' });
  const form = h('div.build-form');
  const gut = h('div.gut', { 'aria-hidden': 'true' });
  const verdict = h('div.verdict', { role: 'status', 'data-testid': 'compose-verdict' });
  const area = h('textarea', { spellcheck: 'false', autocomplete: 'off', autocapitalize: 'off', wrap: 'off', 'aria-label': t('build.file'), 'data-testid': 'compose-text' });
  const alarm = h('p.er', { role: 'alert', hidden: true });

  const service = () => st.app?.services?.find((s) => s.name === st.svc) || st.app?.services?.[0];
  /** A password that is there but is not shown is not a missing one. */
  const keptHere = (p) => { const [, name, part, n] = placeOf(p.where); const e = part === 'env' ? st.app.services.find((s) => s.name === name)?.env?.[n] : null; return e && self?.services.find((s) => s.name === name)?.env?.some((x) => x.name === e.name && x.secret); };

  function accept(r) {
    st.app = r.app;
    st.asks = r.asks || [];
    st.broken = null;
    const list = r.app.services || [];
    if (!list.some((s) => s.name === st.svc)) st.svc = list[0]?.name || '';
    // One thing is said once: "choose a folder" rather than "a folder is missing" as well.
    const picks = new Set(r.problems.filter((p) => p.code === 'folder_pick').map((p) => p.where.replace('.volumes.', '.mounts.')));
    st.problems = r.problems.filter((p) => !(p.code === 'folder_missing' && picks.has(p.where)) && !(p.code === 'password_missing' && keptHere(p)));
    for (const s of list) {
      s.ports?.forEach((p, i) => {
        const who = (store.data('apps')?.apps || []).find((a) => a.id !== self?.id && a.services?.some((x) => x.ports?.some((y) => y.host === p.host && (y.proto || 'tcp') === (p.proto || 'tcp'))));
        if (who) st.problems.push({ where: `services.${s.name}.ports.${i}`, code: 'port_taken', value: `${p.host} ${who.id}`, fatal: true });
      });
    }
    const doors = list.flatMap((s) => (s.ports || []).filter((p) => (p.proto || 'tcp') === 'tcp'));
    if (st.web !== null) { // null: a person said that it has no page
      const door = doors.find((p) => p.host === st.web?.port) || doors.find((p) => p.container === st.web?.inside) || doors[0];
      st.web = door ? { path: st.web?.path, https: st.web?.https, port: door.host, inside: door.container } : undefined;
    }
    if (!st.titled) st.title = st.svc === 'app' ? '' : st.svc.replace(/[-_]+/g, ' ').replace(/^./, (c) => c.toUpperCase());
  }

  async function read() {
    const sent = st.text;
    try {
      const r = await post('/api/v1/apps/compose', { text: sent, values: st.values }, { task: false });
      if (sent !== st.text) return; // more was typed: the next reading is on its way
      accept(r);
    } catch (e) {
      if (e.code !== 'not_compose') throw e;
      if (sent !== st.text) return;
      st.broken = broken(e.message, sent);
      st.problems = [];
    }
    draw();
  }
  const queue = (fn) => {
    st.busy += 1;
    chain = chain.then(fn).then(() => { alarm.hidden = true; }, (e) => { if (e.status !== 401) { alarm.textContent = t('build.unread'); alarm.hidden = false; console.warn(e); } }).finally(() => { st.busy -= 1; tell(); });
    return chain;
  };
  const setText = (next) => { st.text = next; st.lines = linesOf(next); if (area.value !== next) area.value = next; };
  /** What the form has changed goes into the text; the text is read again, so the two never differ. */
  const change = (mutate) => queue(async () => {
    if (timer) { clearTimeout(timer); timer = 0; await read(); }
    if (st.broken || !st.app) return;
    st.touched = true;
    const next = structuredClone(st.app);
    mutate(next.services.find((s) => s.name === st.svc), next);
    const was = st.text;
    const r = await post('/api/v1/apps/compose/text', { app: next, text: was }, { task: false });
    if (!r.whole && /(^|\s)#/m.test(was)) st.lost = was;
    setText(r.text);
    await read();
  });
  const typedText = () => {
    st.touched = true;
    st.lost = null;
    setText(area.value);
    drawGutter();
    clearTimeout(timer);
    timer = setTimeout(() => { timer = 0; queue(read); }, 400);
    tell();
  };

  /* ---- fields ---- */

  const bad = (f, text2, value) => { st.local.set(f, text2); st.typed.set(f, value); st.touched = true; draw(); };
  const good = (f) => { st.local.delete(f); st.typed.delete(f); };
  const port = (v) => (/^\d+$/.test(v) && v >= 1 && v <= 65535 ? Number(v) : 0);

  function commit(f, input) {
    const v = input.type === 'checkbox' ? input.checked : input.value.trim();
    const [kind, n, part] = f.split('-');
    const s = service();
    if (kind === 'title') { st.title = v; st.titled = Boolean(v); st.touched = true; drawState(); return; }
    if (kind === 'ask') { if (v && st.values[n] !== v) answer(n, v); return; }
    if (!s) return;
    if (kind === 'image') { if (v !== s.image) change((x) => { x.image = v; }); return; }
    if (kind === 'memory') { change((x) => { x.memory = Number(v); }); return; }
    if (kind === 'cpus') { change((x) => { x.cpus = Number(v); }); return; }
    if (kind === 'gpu') { change((x) => { x.gpu = v; }); return; }
    if (kind === 'https') { st.web.https = v; tell(); draw(); return; }
    if (kind === 'web') { const p = (st.app.services.flatMap((x) => x.ports || [])).find((x) => x.host === Number(v)); st.web = p ? { ...st.web, port: p.host, inside: p.container } : null; tell(); draw(); return; }
    if (kind === 'port') {
      const key = part === 'host' ? 'host' : 'container';
      if (!port(v)) { bad(f, t('app.port_bad'), v); return; }
      good(f);
      if (s.ports[n][key] === Number(v)) { draw(); return; }
      if (key === 'host' && st.web?.port === s.ports[n].host) st.web.port = Number(v);
      change((x) => { x.ports[n][key] = Number(v); });
    }
    if (kind === 'dir') {
      const m = s.mounts[n];
      if (part === 'ro') { change((x) => { const y = x.mounts[n]; if (y.folder) y.write = !v; else if (v) y.read_only = true; else delete y.read_only; }); return; }
      if (part === 'to') {
        if (!/^\/[^:,\\]+$/.test(v)) { bad(f, t('app.p.path', { v }), v); return; }
        good(f);
        if (v !== m.target) change((x) => { x.mounts[n].target = v; }); else draw();
        return;
      }
      if (!v || v === (m.folder || m.data)) { good(f); draw(); return; }
      if (v[0] === '/' ? !v.startsWith('/var/srv/') : !/^[a-z0-9][a-z0-9_-]{0,31}$/.test(v)) { bad(f, v[0] === '/' ? t('app.p.folder_closed', { v }) : t('build.data_name'), v); return; }
      good(f);
      change((x) => setFolder(x.mounts[n], v));
    }
    if (kind === 'env') {
      if (n === 'new') {
        st.extra[part] = v;
        if (!st.extra.k) return;
        if (!/^[A-Za-z_][\w.]*$/.test(st.extra.k) || s.env?.some((e) => e.name === st.extra.k)) { bad('env-new-k', s.env?.some((e) => e.name === st.extra.k) ? t('app.p.twice', { v: st.extra.k }) : t('app.p.env_name', { v: st.extra.k }), st.extra.k); return; }
        good('env-new-k');
        const { k, v: value = '' } = st.extra;
        const i = s.env?.length || 0;
        moved = { 'env-new-k': `env-${i}-k`, 'env-new-v': `env-${i}-v` };
        st.extra = null;
        change((x) => { x.env = [...(x.env || []), { name: k, value }]; });
        return;
      }
      if (part === 'k') {
        if (!/^[A-Za-z_][\w.]*$/.test(v)) { bad(f, t('app.p.env_name', { v }), v); return; }
        good(f);
        if (v !== s.env[n].name) change((x) => { x.env[n].name = v; }); else draw();
      } else if (v !== s.env[n].value) change((x) => { x.env[n].value = v; });
    }
  }
  const setFolder = (m, v) => { if (v[0] === '/') { if (!m.folder) m.write = m.write ?? true; delete m.data; delete m.read_only; m.folder = v; } else { delete m.folder; m.data = v; m.write = true; } };
  /** A value the file asks for goes into the text, and the file asks no more. */
  const answer = (name, v) => queue(async () => {
    st.touched = true;
    st.values[name] = v;
    await read();
    if (st.broken) return;
    const r = await post('/api/v1/apps/compose/text', { app: st.app, text: st.text }, { task: false });
    setText(r.text);
    await read();
  });

  const waits = new Map();
  form.addEventListener('input', (ev) => {
    const f = ev.target.dataset.f;
    if (!f || ev.target.matches('select, [type=checkbox]')) return;
    clearTimeout(waits.get(f));
    if (f === 'title') { commit(f, ev.target); return; }
    if (f.startsWith('ask-')) return; // a password is taken whole, not letter by letter
    waits.set(f, setTimeout(() => { waits.delete(f); if (ev.target.isConnected) commit(f, ev.target); }, 600));
  });
  form.addEventListener('change', (ev) => {
    const f = ev.target.dataset.f;
    if (!f || (f === 'title')) return;
    clearTimeout(waits.get(f));
    waits.delete(f);
    commit(f, ev.target);
  });
  form.addEventListener('focusin', (ev) => light(ev.target.dataset.f));
  function light(f) {
    const [kind, n] = (f || '').split('-');
    const at = { image: 'image', port: `ports.${n}`, dir: `mounts.${n}`, env: `env.${n}`, memory: 'memory', cpus: 'cpus', gpu: 'devices' }[kind];
    st.lit = at && n !== 'new' ? lineFor(st.lines, st.app, `services.${st.svc}.${at}`) : -1;
    drawGutter();
  }

  /* ---- drawing ---- */

  let moved = {};
  const fatal = () => st.problems.filter((p) => p.fatal);
  function drawState() {
    st.errors = st.broken ? 1 : fatal().length + st.local.size;
    drawVerdict();
    tell();
  }
  const errOf = (f) => {
    for (const [k, v] of st.local) if (k === f || k.startsWith(`${f}-`)) return v;
    if (!st.touched) return '';
    const p = st.problems.find((x) => (placeOf(x.where)[1] === undefined || placeOf(x.where)[1] === st.svc) && fieldFor(st.app, x.where) === f && x.fatal);
    return p ? problemText(p, self?.id) : '';
  };
  /** Which of the two fields of a row is the wrong one. */
  const isBad = (f) => {
    const [kind, n, part] = f.split('-');
    const row = [kind, n].filter((x) => x !== undefined).join('-');
    if (st.local.has(f) || !part) return st.local.has(f) || Boolean(errOf(row));
    if ([...st.local.keys()].some((k) => k.startsWith(`${row}-`)) || !errOf(row)) return false;
    const { code } = st.problems.find((p) => p.fatal && fieldFor(st.app, p.where) === row) || {};
    return part === (kind === 'port' ? 'host' : kind === 'dir' ? (code === 'path' || code === 'twice' ? 'to' : 'from') : ['env_name', 'twice', 'name'].includes(code) ? 'k' : 'v');
  };
  const input = (f, label, value, { ph = '', mode, secret, held } = {}) => {
    const wrong = isBad(f);
    return h('input', { type: secret ? 'password' : 'text', 'data-f': f, 'aria-label': label, value: st.typed.get(f) ?? value ?? '', placeholder: ph, inputmode: mode, autocomplete: secret ? 'new-password' : 'off', spellcheck: 'false', autocapitalize: 'none', 'aria-invalid': wrong ? 'true' : null, 'aria-describedby': wrong ? `err-${f.split('-').slice(0, 2).join('-')}` : null, disabled: held, 'data-testid': `build-${f}` });
  };
  const wrong = (f) => { const text2 = errOf(f); return text2 ? h('p.er', { id: `err-${f}` }, text2) : null; };
  const gone = (what, run) => button({ label: t('build.remove', { what }), icon: 'close', iconOnly: true, onClick: run });
  const plus = (label, run, testid) => h('button.ln.app-add', { type: 'button', 'data-testid': testid, onclick: run }, icon('add'), label);
  const part = (name, note, ...kids) => h('section', h('h3', name), note ? h('p.mut', note) : null, kids);
  const focusOn = (f) => chain.then(() => form.querySelector(`[data-f="${f}"]`)?.focus());

  function drawForm() {
    const s = service();
    if (st.broken || !s) {
      form.replaceChildren(blank({ title: t('build.no_form'), text: st.broken ? t('build.no_form_text', { n: st.broken.line + 1 }) : t('common.loading') }));
      return;
    }
    const sys = store.data('system');
    const list = st.app.services;
    const doors = list.flatMap((x) => (x.ports || []).filter((p) => (p.proto || 'tcp') === 'tcp'));
    const hidden = st.problems.filter((p) => ['left_out', 'refused', 'unsupported', 'always_runs', 'device', 'build', 'env_file', 'profile', 'one_network'].includes(p.code));
    const known = new Set([...SHOWN, ...hidden.map((p) => placeOf(p.where)[2])]);
    const base = `services.${s.name}.`;
    const kept = [...st.lines.keys()].filter((k) => k.startsWith(base) && !k.slice(base.length).includes('.')).map((k) => k.slice(base.length)).filter((k) => !known.has(k) && !hidden.some((p) => p.value === k));
    const cores = [...new Set([...Array.from({ length: Math.min(sys?.cpus || 1, 16) }, (_, i) => i + 1), ...(s.cpus ? [s.cpus] : [])])].sort((a, b) => a - b);
    const envOpen = s.env?.some((_, i) => errOf(`env-${i}`)) || errOf('memory') || st.extra;
    const more = h('details.else', { open: master || Boolean(envOpen), ontoggle: (ev) => { master = ev.target.open; } }, h('summary', t('build.master'), icon('chevron-down')), h('div',
      part(t('build.env'), t('build.env_text'), (s.env || []).map((e, i) => h('div.app-line', h('div.three.envy', input(`env-${i}-k`, t('build.env_name'), e.name), h('i', { 'aria-hidden': 'true' }, '='),
        input(`env-${i}-v`, t('build.env_value', { name: e.name }), e.value, { secret: e.secret, held: Boolean(e.port_of), ph: e.secret && !e.value ? t('build.kept_secret') : '' })), gone(e.name, () => change((x) => { x.env.splice(i, 1); })), wrong(`env-${i}`))),
        st.extra ? h('div.app-line', h('div.three.envy', input('env-new-k', t('build.env_name'), st.extra.k, { ph: 'TZ' }), h('i', { 'aria-hidden': 'true' }, '='), input('env-new-v', t('build.env_value', { name: st.extra.k || '' }), st.extra.v, { ph: 'Europe/Kyiv' })),
          gone(t('build.env'), () => { st.extra = null; good('env-new-k'); draw(); }), wrong('env-new')) : plus(t('build.env_add'), () => { st.extra = { k: '', v: '' }; draw(); form.querySelector('[data-f="env-new-k"]').focus(); }, 'build-env-add')),
      h('div.app-pair', h('div.field', h('label', { for: 'build-memory' }, t('app.memory_max')), h('select', { id: 'build-memory', 'data-f': 'memory', 'data-testid': 'build-memory' }, memorySteps(s.memory || 0).map((m) => h('option', { value: m, selected: m === (s.memory || 0) }, limitWord(m)))), wrong('memory')),
        h('div.field', h('label', { for: 'build-cpus' }, t('app.cpu_max')), h('select', { id: 'build-cpus', 'data-f': 'cpus' }, [...cores, 0].map((n) => h('option', { value: n, selected: n === (s.cpus || 0) }, coresWord(n)))))),
      h('label.tog', h('span', h('b', t('app.gpu')), h('small', t('app.gpu_hint'))), h('input', { type: 'checkbox', role: 'switch', 'data-f': 'gpu', checked: Boolean(s.gpu) })),
      st.web ? h('label.tog', h('span', h('b', t('build.https')), h('small', t('build.https_text'))), h('input', { type: 'checkbox', role: 'switch', 'data-f': 'https', checked: Boolean(st.web.https) })) : null));
    form.replaceChildren(...[
      st.asks?.length ? h('section.cause', h('h3', t('build.asks')), h('p.mut', t('build.asks_text')), st.asks.map((name) => h('div.field', h('label', { for: `ask-${name}` }, name), h('input', { id: `ask-${name}`, 'data-f': `ask-${name}`, type: 'text', autocomplete: 'off', spellcheck: 'false', value: st.values[name] || '', 'data-testid': `ask-${name}` })))) : null,
      part(t('home.col_name'), t('build.name_text'), h('input', { 'data-f': 'title', 'data-testid': 'build-title', 'aria-label': t('home.col_name'), value: st.title, autocomplete: 'off', maxlength: 60, 'aria-invalid': errOf('title') ? 'true' : null }), wrong('title')),
      list.length > 1 ? h('div.chips', { role: 'group', 'aria-label': t('app.part') }, list.map((x) => h('button.chip', { type: 'button', 'aria-pressed': String(x.name === s.name), onclick: () => { st.svc = x.name; st.local.clear(); st.typed.clear(); st.extra = null; draw(); form.querySelector('.chip[aria-pressed=true]').focus(); } }, x.name))) : null,
      part(t('build.image'), t('build.image_text'), input('image', t('app.image'), s.image, { ph: 'docker.io/author/app:1' }), wrong('image')),
      part(t('app.address'), t('build.door_text', { door: doorOf(st.web?.port || s.ports?.[0]?.host || 8090) }), (s.ports || []).map((p, i) => h('div.app-line', h('div.three', input(`port-${i}-host`, t('build.port_out'), p.host, { mode: 'numeric' }), h('i', { 'aria-hidden': 'true' }, icon('chevron-right')), input(`port-${i}-box`, t('build.port_in'), p.container, { mode: 'numeric' })),
        gone(t('app.port_n', { port: p.host }), () => { good(`port-${i}-host`); good(`port-${i}-box`); change((x) => { x.ports.splice(i, 1); }); }), wrong(`port-${i}`))),
      plus(s.ports?.length ? t('build.port_more') : t('build.port_add'), () => { const n = s.ports?.length || 0; change((x) => { x.ports = [...(x.ports || []), { host: freePort(8090, self?.id, list.flatMap((y) => (y.ports || []).map((p) => p.host))), container: 80 }]; }); focusOn(`port-${n}-host`); }, 'build-port-add'),
      doors.length > 1 ? h('div.field', h('label', { for: 'build-web' }, t('build.page')), h('select', { id: 'build-web', 'data-f': 'web' }, [...doors.map((p) => ({ v: p.host, l: t('app.port_n', { port: p.host }) })), { v: 0, l: t('app.no_page') }].map((o) => h('option', { value: o.v, selected: o.v === (st.web?.port || 0) }, o.l)))) : null),
      part(t('app.dirs'), t('build.dirs_text'), (s.mounts || []).map((m, i) => {
        const asked = st.problems.find((p) => p.code === 'folder_pick' && p.where === `services.${s.name}.volumes.${i}`);
        const from = m.folder || m.data || '';
        return h('div.app-line', h('div.three.far', h('div.pathy', input(`dir-${i}-from`, t('build.dir_out'), from, { ph: asked?.value || '' }), button({
          label: t('build.browse'), small: true, testid: `build-browse-${i}`,
          onClick: async () => { const p = await pickFolder({ title: t('build.browse_title'), own: true, value: m.folder || (m.data ? 'own' : '') }); if (!p) return; good(`dir-${i}-from`); await change((x) => setFolder(x.mounts[i], p === 'own' ? m.data || freeData(st.app) : p)); },
        })), h('i', { 'aria-hidden': 'true' }, icon('chevron-right')), input(`dir-${i}-to`, t('build.dir_in'), m.target)),
        gone(from || m.target, () => { good(`dir-${i}-from`); good(`dir-${i}-to`); change((x) => { x.mounts.splice(i, 1); }); }),
        h('label.ro', h('input', { type: 'checkbox', 'data-f': `dir-${i}-ro`, checked: m.folder ? !m.write : Boolean(m.read_only) }), t('build.only_look')), wrong(`dir-${i}`));
      }),
      plus(t('build.dir_add'), () => { const n = s.mounts?.length || 0; change((x) => { let to = '/data'; for (let k = 2; x.mounts?.some((m) => m.target === to); k += 1) to = `/data${k}`; x.mounts = [...(x.mounts || []), { data: freeData(st.app), target: to, write: true }]; }); focusOn(`dir-${n}-from`); }, 'build-dir-add')),
      !self && pools().length > 1 ? h('div.field', h('label', { for: 'build-pool' }, t('app.data_on')), select({ id: 'build-pool', options: poolOptions().map((o) => ({ value: o.value, label: o.note ? `${o.label}, ${o.note}` : o.label })), value: st.pool, onChange: (v) => { st.pool = v; tell(); } })) : null,
      more,
      kept.length ? h('p.mut.kept', icon('check'), h('span', t('build.keeps'), ' ', kept.map((k, i) => [i ? ', ' : '', h('code', k)]))) : null,
    ].filter(Boolean));
  }

  function drawGutter() {
    const marks = new Map();
    if (st.broken) marks.set(st.broken.line, 'bad');
    else if (st.touched) for (const p of st.problems) { const at = lineFor(st.lines, st.app, p.where, p.value); if (at >= 0 && marks.get(at) !== 'bad') marks.set(at, p.fatal ? 'bad' : 'warn'); }
    const n = st.text.split('\n').length;
    area.rows = n;
    gut.replaceChildren(...Array.from({ length: n }, (_, i) => h('i', { class: [marks.get(i), i === st.lit ? 'lit' : ''].filter(Boolean).join(' ') || null }, String(i + 1))));
  }

  const toLine = (i) => {
    const rows = st.text.split('\n');
    const from = rows.slice(0, i).join('\n').length + (i ? 1 : 0);
    show('text');
    area.focus({ preventScroll: true });
    area.setSelectionRange(from, from + (rows[i] || '').length);
    gut.children[i]?.scrollIntoView({ block: 'nearest' });
  };
  function drawVerdict() {
    const at = verdict.contains(document.activeElement) ? [...verdict.querySelectorAll('button')].indexOf(document.activeElement) : -1;
    const row = (line, text2, level, raw) => h('li', h('button', { type: 'button', class: level, onclick: () => { if (line >= 0) toLine(line); else form.querySelector('[data-f=title]')?.focus(); } }, h('b', line >= 0 ? t('build.line', { n: line + 1 }) : t('build.form')), h('span', text2, raw ? h('code', raw) : null)));
    const seen = new Set();
    const rows = st.broken ? [row(st.broken.line, st.broken.text, 'bad', st.broken.raw)] : !st.touched ? [] : [
      ...[...st.local].map(([f, v]) => row(lineFor(st.lines, st.app, `services.${st.svc}.${{ port: 'ports', dir: 'mounts', env: 'env' }[f.split('-')[0]] || f}.${f.split('-')[1]}`), v, 'bad')),
      ...st.problems.map((p) => ({ ...p, line: lineFor(st.lines, st.app, p.where, p.value) })).sort((a, b) => b.fatal - a.fatal || a.line - b.line).map((p) => {
        const { line } = p;
        const text2 = problemText(p, self?.id);
        if (seen.has(line + text2)) return null;
        seen.add(line + text2);
        return row(line, text2, p.fatal ? 'bad' : 'note');
      }).filter(Boolean)];
    const next = h('div', st.lost ? h('p.lost1', icon('info'), h('span', t('build.rewritten')), button({ label: t('build.old_text'), small: true, onClick: () => { const old = st.lost; st.lost = null; setText(old); return queue(read); } })) : null,
      rows.length ? h('ul', rows) : null,
      st.errors ? null : h('p', icon(st.touched || self ? 'check' : 'info'), h('span', st.touched || self ? (self ? t('build.fine_save') : t('build.fine')) : t('build.begin'))));
    if (!verdict.firstChild?.isEqualNode(next)) { verdict.replaceChildren(next); if (at >= 0) verdict.querySelectorAll('button')[at]?.focus(); }
  }

  /** The form is drawn again under the hand: the field, what is typed in it and the caret stay. */
  function draw() {
    const was = form.contains(document.activeElement) ? document.activeElement : null;
    const f = was?.dataset.f;
    const keep = was && { f: moved[f] || f, testid: was.dataset.testid, value: was.value, text: was.matches('input:not([type=checkbox])'), from: was.matches('input[type=text], input[type=password]') ? was.selectionStart : null };
    st.errors = st.broken ? 1 : fatal().length + st.local.size;
    drawForm();
    drawGutter();
    drawVerdict();
    if (keep) {
      const now = (keep.f && form.querySelector(`[data-f="${CSS.escape(keep.f)}"]`)) || (keep.testid && form.querySelector(`[data-testid="${CSS.escape(keep.testid)}"]`)) || form.querySelector('.app-add');
      if (now) {
        if (keep.text && keep.f && now.dataset.f === keep.f) { now.value = keep.value; }
        now.focus({ preventScroll: true });
        if (keep.from !== null && now.setSelectionRange) now.setSelectionRange(keep.from, keep.from);
      }
      moved = {};
    }
    tell();
  }

  const seg = h('div.app-seg', { role: 'group', 'aria-label': t('build.view') }, ['form', 'text'].map((x) => h('button', { type: 'button', 'data-to': x, 'aria-pressed': String(x === side), onclick: () => show(x) }, x === 'form' ? t('build.form') : 'Compose')));
  function show(x) {
    side = x;
    el.dataset.side = x;
    for (const b of seg.children) b.setAttribute('aria-pressed', String(b.dataset.to === x));
  }

  area.value = text;
  area.addEventListener('input', typedText);
  area.addEventListener('keydown', (ev) => {
    if (ev.key !== 'Enter' || ev.shiftKey || ev.ctrlKey || ev.metaKey || ev.isComposing) return;
    // The next line begins where this one did; under "ports:" one step deeper.
    ev.preventDefault();
    const row = area.value.slice(0, area.selectionStart).split('\n').at(-1);
    const more = `\n${' '.repeat(/^ */.exec(row)[0].length + (/:\s*$/.test(row) ? 2 : 0))}`;
    if (!document.execCommand('insertText', false, more)) { area.setRangeText(more, area.selectionStart, area.selectionEnd, 'end'); typedText(); }
  });
  const paper = h('div.paper', gut, area);
  const put = (next) => { st.touched = true; st.lost = null; st.titled = Boolean(self) || (st.titled && Boolean(st.title)); st.values = {}; setText(next); return queue(read); };
  paper.addEventListener('dragover', (ev) => { if (ev.dataTransfer?.types.includes('Files')) ev.preventDefault(); });
  paper.addEventListener('drop', async (ev) => { const file = ev.dataTransfer?.files[0]; if (!file) return; ev.preventDefault(); put((await file.text()).slice(0, 128 * 1024)); });

  el.append(seg, form, h('div.code2', h('header', h('h3', 'compose.yaml'), button({ label: t('common.copy_x', { what: 'compose.yaml' }), icon: 'copy', kind: 'ghost', small: true, iconOnly: true, onClick: () => copyText(st.text) })), paper, alarm, verdict));
  drawGutter();
  drawForm();
  queue(read);

  return {
    el, state: st, put, draw,
    /** Everything typed has been read. */
    async ready() {
      for (const [f, w] of waits) { clearTimeout(w); const i = form.querySelector(`[data-f="${f}"]`); if (i) commit(f, i); }
      waits.clear();
      if (timer) { clearTimeout(timer); timer = 0; queue(read); }
      await chain;
    },
    /** To the first thing to correct. */
    first() {
      st.touched = true;
      const p = fatal()[0];
      const svc = p && placeOf(p.where)[1];
      if (svc && st.app.services.some((s) => s.name === svc)) st.svc = svc;
      draw();
      if (st.broken) { toLine(st.broken.line); return; }
      const to = form.querySelector('[aria-invalid="true"]');
      if (to && form.offsetParent) { to.closest('details')?.setAttribute('open', ''); to.focus(); } else if (p) toLine(Math.max(0, lineFor(st.lines, st.app, p.where, p.value)));
    },
    /** What the server found at the installation, beside what was known. */
    fail(problems) {
      for (const p of problems) if (!st.problems.some((x) => x.where === p.where && x.code === p.code)) st.problems.push(p);
      this.first();
    },
  };
}
const freeData = (app) => { const used = new Set(app.services.flatMap((s) => (s.mounts || []).map((m) => m.data))); let n = 'data'; for (let i = 2; used.has(n); i += 1) n = `data${i}`; return n; };

/** The record that is sent: what was read, with what a Compose file cannot say. */
function record(st) {
  const app = structuredClone(st.app);
  app.title = st.title.trim();
  app.source = st.text;
  if (st.web) app.web = { port: st.web.port, ...(st.web.path ? { path: st.web.path } : {}), ...(st.web.https ? { https: true } : {}) }; else delete app.web;
  return app;
}

/* ---- #/build ---- */

let draft = null; // stays while the page "Create" is left and opened again; there may be passwords in it
onSignOut(() => { draft = null; });

export async function build(main, ctx) {
  await store.refresh(['apps', 'storage'].filter((k) => !store.data(k)));
  if (!ctx.alive()) return;
  const run = button({ label: t('build.run'), kind: 'primary', testid: 'build-run', onClick: () => go() });
  const paste = button({ label: t('build.paste'), testid: 'build-paste', onClick: () => pasteDialog(ed) });
  const body = listPage(main, { ctx, title: t('app.own'), lead: t('build.lead'), action: [run, paste], testid: 'build' });
  const err = h('div.alert.bad', { role: 'alert', hidden: true });
  const ed = editor({ text: start(freePort(8090)), pool: pools()[0]?.name || '', ...(draft || {}), tell });
  function tell() {
    const st = ed?.state;
    if (!st) return;
    const stuck = st.touched && st.errors > 0;
    run.querySelector('.label').textContent = stuck ? t('build.first_fix') : t('build.run');
    run.classList.toggle('soft', stuck);
    draft = { text: st.text, title: st.titled ? st.title : '', web: st.web, pool: st.pool, values: st.values, touched: st.touched };
  }
  async function go() {
    err.hidden = true;
    await ed.ready();
    const st = ed.state;
    if (!st.title.trim() && !st.broken) { st.title = ''; st.problems = [...st.problems.filter((p) => p.where !== 'title'), { where: 'title', code: 'title', fatal: true }]; } else st.problems = st.problems.filter((p) => p.where !== 'title');
    ed.draw();
    if (st.errors) { ed.first(); return; }
    const pool = st.pool || pools()[0]?.name;
    if (!pool) { err.textContent = `${t('app.no_pools')}. ${t('app.no_pools_text')}`; err.hidden = false; return; }
    try {
      const a = await ask(() => post('/api/v1/apps', { pool, title: st.title.trim(), app: record(st) }, { label: t('app.task_install', { name: st.title.trim() }) }));
      draft = null;
      toast(t('cat.going', { name: titleOf(a) }), 'ok');
      ctx.navigate(`#/apps/${enc(a.id)}`);
    } catch (e) {
      if (e.status === 401) return;
      if (e.problems) ed.fail(e.problems); else { err.textContent = e.message; err.hidden = false; }
    }
  }
  body.append(err, ed.el);
  // Pools and ports of other apps come a little later than the page.
  ctx.watch(['storage', 'apps', 'system'], () => { if (!ed.state.pool && pools().length) { ed.state.pool = pools()[0].name; } if (!document.activeElement?.closest('.build-form')) ed.draw(); });
  tell();
}

async function pasteDialog(ed) {
  const area = h('textarea', { rows: 12, spellcheck: 'false', wrap: 'off', 'aria-label': t('build.file'), placeholder: 'services:', 'data-testid': 'paste-text' });
  const file = h('input', { type: 'file', accept: '.yaml,.yml,text/*', hidden: true, onchange: async () => { if (file.files[0]) { area.value = await file.files[0].text(); area.focus(); } } });
  area.addEventListener('drop', async (ev) => { const f = ev.dataTransfer?.files[0]; if (!f) return; ev.preventDefault(); area.value = await f.text(); });
  const text = await dialog({
    title: t('build.paste_title'), wide: true, testid: 'paste', body: h('div.stack', h('p.mut', t('build.paste_text')), h('div.paper.plain', area), h('div', file, button({ label: t('build.paste_file'), icon: 'folder', small: true, onClick: () => file.click() }))),
    buttons: [{ label: t('common.cancel') }, { label: t('act.open'), kind: 'primary', testid: 'confirm', onClick: () => { if (!area.value.trim()) { area.focus(); return false; } return { text: area.value }; } }],
  });
  if (text) { ed.state.svc = ''; await ed.put(text.text); }
}

/* ---- the tab "Settings" of an app ---- */

export function appEditor(ctx, find, { app, text }) {
  const self = find();
  const wait = h('p.mut', { hidden: true }, t('app.busy'));
  const err = h('div.alert.bad', { role: 'alert', hidden: true });
  const inside = app.services.flatMap((s) => s.ports || []).find((p) => p.host === app.web?.port)?.container;
  const first = { text, title: titleOf(app), web: app.web ? { ...app.web, inside } : null };
  let ed;
  const keep = button({ label: t('common.save'), kind: 'primary', testid: 'compose-save', held: true, onClick: () => store1() });
  const back = button({ label: t('build.as_was'), testid: 'compose-undo', onClick: () => fresh() });
  const box = h('div');
  const changed = () => { const st = ed.state; return st.text !== first.text || st.title !== first.title || (st.web?.port || 0) !== (first.web?.port || 0) || Boolean(st.web?.https) !== Boolean(first.web?.https); };
  function tell() {
    if (!ed) return;
    const a = find();
    const yes = changed();
    back.hidden = !yes;
    wait.hidden = !a?.phase;
    if (yes && a && !a.phase) keep.removeAttribute('aria-disabled'); else if (keep.getAttribute('aria-busy') !== 'true') keep.setAttribute('aria-disabled', 'true');
    keep.querySelector('.label').textContent = ed.state.touched && ed.state.errors ? t('build.first_fix') : t('common.save');
  }
  function fresh() { ed = null; const next = editor({ ...first, web: first.web && { ...first.web }, self, tell }); ed = next; box.replaceChildren(next.el); tell(); }
  async function store1() {
    err.hidden = true;
    await ed.ready();
    const st = ed.state;
    if (st.errors) { ed.first(); return; }
    const a = find();
    const now = record(st);
    try {
      const done = await save(a, (x) => {
        for (const s of now.services) { // what the catalogue knows of its ports, and a Compose file does not
          const was = x.services.find((y) => y.name === s.name);
          for (const p of s.ports || []) { const o = was?.ports?.find((y) => y.container === p.container && (y.proto || 'tcp') === (p.proto || 'tcp')); if (o?.name) p.name = o.name; if (o?.inside) p.inside = true; }
          for (const e of s.env || []) { const o = was?.env?.find((y) => y.name === e.name); if (o?.port_of && o.value === e.value) e.port_of = o.port_of; }
        }
        Object.assign(x, { services: now.services, secrets: now.secrets, title: now.title, source: now.source });
        if (now.web) x.web = now.web; else delete x.web;
      });
      if (!done) return;
      toast(t('build.saved', { name: now.title }), 'ok');
      ctx.navigate(`#/apps/${enc(a.id)}`);
    } catch (e) {
      if (e.status === 401) return;
      if (e.problems) ed.fail(e.problems); else { err.textContent = e.message; err.hidden = false; }
    }
  }
  fresh();
  ctx.watch(['apps'], () => tell());
  return h('div.stack.app-settings', h('div.bar2', h('p.mut', t('build.both', { name: titleOf(app) })), h('span.app-tools', back, keep)), wait, err, box);
}
