// SPDX-License-Identifier: MPL-2.0
// The installer of Kinolune OS in a browser (DIST-021): PIN, four steps, the
// progress, the end. Texts, rules and disks come from the server; no text here.

const main = document.getElementById('main');
const say = document.getElementById('say');
const KEEP = 'kinolune-setup'; // the form without the password, until the tab is closed

let hello = null;
let machine = null;
let form = null;
let errors = {};
let step = 0;
let timer = 0;
let pages = 0; // number of the page shown: a late answer must not draw over another

const STEPS = [
  { draw: drawDisk, keys: ['disk', 'layout'] },
  { draw: drawServer, keys: ['host', 'user', 'password', 'desk'] },
  { draw: drawNet, keys: ['net'] },
  { draw: drawSummary, keys: ['confirm', 'other'] },
];

// --- helpers -----------------------------------------------------------------

/** A text with its %s and %d filled in, in order. */
function t(key, ...args) {
  return (hello.texts[key] ?? key).replace(/%[sd]/g, () => String(args.shift() ?? ''));
}

/** Makes an element: props are properties, `on*` listeners, or attributes with a dash or "role". */
function el(tag, props = {}, ...children) {
  const e = document.createElement(tag);
  for (const [k, v] of Object.entries(props)) {
    if (v === undefined || v === null) continue;
    if (k.startsWith('on')) e.addEventListener(k.slice(2), v);
    else if (k.includes('-') || k === 'role' || k === 'for') e.setAttribute(k, v);
    else e[k] = v;
  }
  e.append(...children.flat().filter((c) => c !== null && c !== undefined && c !== ''));
  return e;
}

class ApiError extends Error {
  constructor(status, body) { super(body.error || String(status)); this.status = status; this.body = body; }
}

async function api(path, body) {
  const r = await fetch(path, body === undefined ? {} : {
    method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body),
  });
  const data = await r.json().catch(() => ({}));
  if (!r.ok) throw new ApiError(r.status, data);
  return data;
}

function show(title, ...children) {
  clearTimeout(timer);
  pages += 1;
  main.replaceChildren(...children.flat().filter(Boolean));
  document.title = `${title} - Kinolune OS`;
  window.scrollTo(0, 0);
  main.focus({ preventScroll: true });
  return pages;
}

function problem(e) {
  if (e instanceof ApiError && e.status === 401) { drawPin(); return; }
  const text = e instanceof ApiError ? (e.body.text || e.message) : t('web.offline_ready');
  document.getElementById('problem')?.remove();
  main.append(el('p', { id: 'problem', className: 'box', role: 'alert' }, text));
}

/** Runs what a button does; the button waits. */
function busy(fn) {
  return async (ev) => {
    ev.preventDefault();
    const b = ev.submitter || ev.currentTarget;
    if (b.disabled) return;
    b.disabled = true;
    try { await fn(); } catch (e) { problem(e); } finally { b.disabled = false; }
  };
}

const errorOf = (key) => errors[key] ? el('p', { className: 'bad', id: `err-${key}`, role: 'alert' }, errors[key]) : null;

function field(label, key, props = {}, errKey = '') {
  const input = el('input', {
    type: 'text', value: form[key] ?? '', autocapitalize: 'none', spellcheck: false, autocomplete: 'off',
    'aria-invalid': errKey && errors[errKey] ? 'true' : null, 'aria-describedby': errKey && errors[errKey] ? `err-${errKey}` : null,
    ...props,
  });
  input.addEventListener('input', () => { form[key] = props.type === 'number' ? Number(input.value) : input.value; keep(); });
  return el('label', { className: 'field' }, el('span', {}, label), input);
}

function keep() {
  const { password, again, confirm, ...rest } = form;
  try { sessionStorage.setItem(KEEP, JSON.stringify(rest)); } catch { /* private window */ }
}

// The amounts are written as on the box of a disk: 1 GB is 10^9.
function size(n) {
  const en = hello.lang === 'en';
  const units = en ? ['B', 'kB', 'MB', 'GB', 'TB'] : ['Б', 'КБ', 'МБ', 'ГБ', 'ТБ'];
  let i = 0;
  while (n >= 1000 && i < units.length - 1) { n /= 1000; i += 1; }
  const text = i > 2 && n < 100 ? n.toFixed(1) : String(Math.round(n));
  return `${en ? text : text.replace('.', ',')} ${units[i]}`;
}

const chosen = () => machine.disks.find((d) => d.id === form.disk);

// --- PIN ---------------------------------------------------------------------

function drawPin(message = '') {
  if (hello.bios) return drawBios();
  const input = el('input', {
    type: 'text', className: 'pin', inputMode: 'numeric', autocomplete: 'one-time-code', maxLength: 14, required: true,
    'aria-describedby': 'pin-help', 'aria-invalid': message ? 'true' : null,
  });
  show(t('web.heading'),
    el('h1', {}, t('web.heading')),
    el('p', { className: 'soft' }, t('web.intro')),
    el('form', {
      onsubmit: busy(async () => {
        try {
          await api('/api/login', { pin: input.value });
        } catch (e) {
          if (e.status === 401) { drawPin(t('web.pin_wrong')); return; }
          if (e.status === 429) { drawPin(t('web.pin_wait', e.body.seconds)); return; }
          throw e;
        }
        await enter();
      }),
    },
    el('label', { className: 'field' }, el('span', {}, t('web.pin_label')), input),
    message ? el('p', { className: 'bad', role: 'alert' }, message) : null,
    el('p', { className: 'soft small', id: 'pin-help' }, t('web.pin_help')),
    el('button', { className: 'main' }, t('web.enter'))));
  input.focus();
}

function drawBios() {
  show(t('bios.title'),
    el('h1', {}, t('bios.title')),
    el('p', {}, t('bios.why')),
    el('p', {}, t('bios.do')),
    el('ul', { className: 'plain' }, ['bios.pc', 'bios.proxmox', 'bios.virtualbox'].map((k) => el('li', {}, t(k)))));
}

// --- the steps ---------------------------------------------------------------

async function load() {
  const suggested = machine?.defaults.keyboard;
  machine = await api(`/api/machine?lang=${hello.lang}`);
  // Another language: its keyboard, unless the person has chosen one.
  if (hello.desktop && form && form.keyboard === suggested) form.keyboard = machine.defaults.keyboard;
  if (!form) {
    let kept = {};
    try { kept = JSON.parse(sessionStorage.getItem(KEEP)) || {}; } catch { /* nothing kept */ }
    form = { ...machine.defaults, ...kept };
    // The phone is in the same place as the computer.
    if (hello.desktop && !form.timezone) form.timezone = Intl.DateTimeFormat().resolvedOptions().timeZone || 'UTC';
    if (hello.desktop) form.timezone = machine.old_zones[form.timezone] ?? form.timezone;
    form = { ...form, password: '', again: '', confirm: '' };
  }
  form.lang = hello.lang;
  if (!chosen()) form.disk = '';
}

/** After the PIN, and after a reload: where the installer is now. */
async function enter() {
  const s = await api('/api/status');
  if (s.phase === 'installing') { drawProgress(s); return; }
  if (s.phase === 'done') { drawDone(s); return; }
  if (s.phase === 'failed') { drawFailed(s); return; }
  await load();
  draw(0);
}

function draw(n) {
  step = n;
  STEPS[n].draw();
}

/** Asks the server what is wrong; goes on when this step is right. */
async function next() {
  const all = (await api('/api/check', { ...form, confirm: '' })).errors;
  errors = Object.fromEntries(Object.entries(all).filter(([k]) => STEPS[step].keys.includes(k)));
  if (Object.keys(errors).length) { draw(step); say.textContent = Object.values(errors).join(' '); return; }
  draw(step + 1);
}

function page(title, intro, ...children) {
  show(title,
    el('p', { className: 'steps' }, t('step', step + 1, STEPS.length)),
    el('h1', {}, title),
    intro ? el('p', { className: 'soft' }, intro) : null,
    el('form', { onsubmit: busy(next), noValidate: true }, ...children,
      el('div', { className: 'actions' },
        el('button', { className: 'main' }, t('web.next')),
        step > 0 ? el('button', { type: 'button', onclick: () => { errors = {}; draw(step - 1); } }, t('web.back')) : null)));
}

function drawDisk() {
  const layout = el('div', {});
  const drawLayout = () => {
    const d = chosen();
    layout.replaceChildren();
    if (!d) return;
    const box = el('input', { type: 'checkbox', checked: form.data, onchange: () => { form.data = box.checked; keep(); drawLayout(); } });
    const rest = el('p', { className: 'soft small' });
    const tell = () => {
      const left = Math.max(0, d.bytes - machine.system_bytes - (form.root_gib || 0) * 2 ** 30);
      rest.textContent = form.data ? t('layout.split', form.root_gib || 0, size(left), form.pool) : t('layout.whole', d.size);
    };
    tell();
    layout.append(el('h2', {}, t('layout.title')));
    // Desktop: one system on the whole disk.
    if (!hello.desktop) layout.append(el('label', { className: 'check' }, box, el('span', {}, t('layout.data'))));
    if (form.data) {
      layout.append(field(t('layout.root'), 'root_gib', { type: 'number', inputMode: 'numeric', min: 16 }, 'layout'), field(t('layout.pool'), 'pool', {}, 'layout'));
      layout.addEventListener('input', tell);
    }
    if (machine.tpm || form.encrypt) {
      const lock = el('input', { type: 'checkbox', checked: form.encrypt, onchange: () => { form.encrypt = lock.checked; keep(); } });
      layout.append(rest, el('label', { className: 'check' }, lock, el('span', {}, t('layout.crypt'))));
    } else {
      layout.append(rest);
    }
    layout.append(el('p', { className: 'soft small' }, t(machine.tpm ? 'layout.crypt_help' : 'layout.notpm')), errorOf('layout') || '');
  };
  drawLayout();
  page(t('disk.title'), t('disk.intro'),
    machine.disks.length ? el('div', { role: 'radiogroup', 'aria-label': t('disk.title') }, machine.disks.map((d) => el('label', { className: 'disk' },
      el('input', { type: 'radio', name: 'disk', checked: d.id === form.disk, onchange: () => { form.disk = d.id; if (machine.suggest && !hello.desktop) Object.assign(form, { data: d.data, root_gib: d.root_gib }); delete errors.disk; keep(); drawLayout(); } }),
      el('span', {},
        el('b', {}, d.model),
        el('span', { className: 'soft small' }, [d.size, d.kind, d.name, d.serial ? `S/N ${d.serial}` : ''].filter(Boolean).join(', ')),
        d.findings.length
          ? el('span', { className: 'small' }, el('br'), t('web.erased'), el('ul', {}, d.findings.map((f) => el('li', {}, f))))
          : el('span', { className: 'soft small' }, el('br'), t('disk.empty'))))))
      : el('p', { className: 'box' }, t('disk.none', machine.min_size)),
    errorOf('disk'),
    machine.blocked.length ? el('details', {}, el('summary', {}, t('disk.excluded')),
      el('ul', { className: 'plain soft small' }, machine.blocked.map((b) => el('li', {}, `${b.title}: ${b.reason}`)))) : null,
    el('button', { type: 'button', className: 'link', onclick: busy(async () => { await load(); draw(0); }) }, t('web.refresh')),
    layout);
}

/** What opens at the start, the keyboard and the time zone (Desktop). */
function desktopFields() {
  const start = (value, label) => el('label', { className: 'check' },
    el('input', { type: 'radio', name: 'start', checked: form.start === value, onchange: () => { form.start = value; keep(); } }),
    el('span', {}, label));
  const pick = (label, key, options) => {
    const s = el('select', { onchange: () => { form[key] = s.value; keep(); } },
      options.map(([value, name]) => el('option', { value, selected: value === form[key] }, name)));
    return el('label', { className: 'field' }, el('span', {}, label), s);
  };
  const hint = el('p', { className: 'soft small' }, t('desk.switch'));
  const oneLayout = () => { hint.hidden = !form.keyboard.includes(','); };
  oneLayout();
  const zones = [...new Set([...machine.zones, form.timezone])].sort();
  return [
    el('h2', {}, t('desk.title')),
    el('p', { className: 'soft' }, t('desk.intro')),
    el('div', { role: 'radiogroup', 'aria-label': t('desk.start') }, start('tv', t('desk.tv')), start('desktop', t('desk.desktop'))),
    el('div', { onchange: oneLayout }, pick(t('desk.keyboard'), 'keyboard', machine.keyboards.map((k) => [k.value, k.name]))),
    hint,
    pick(t('desk.zone'), 'timezone', zones.map((z) => [z, z])),
    errorOf('desk')];
}

function drawServer() {
  const a = field(t('user.pw'), 'password', { type: 'password', autocomplete: 'new-password' }, 'password');
  const b = field(t('user.pw2'), 'again', { type: 'password', autocomplete: 'new-password' }, 'password');
  const see = el('input', {
    type: 'checkbox',
    onchange: () => { for (const x of [a, b]) x.querySelector('input').type = see.checked ? 'text' : 'password'; },
  });
  page(t('host.title'), t('host.intro'),
    field(t('host.name'), 'hostname', {}, 'host'), errorOf('host'),
    el('h2', {}, t('user.title')),
    el('p', { className: 'soft' }, t('user.intro')),
    field(t('user.name'), 'user', { autocomplete: 'username' }, 'user'),
    field(t('user.full'), 'full_name', { autocapitalize: 'words' }),
    errorOf('user'),
    a, b,
    el('label', { className: 'check' }, see, el('span', {}, t('web.show_pw'))),
    errorOf('password'),
    hello.desktop ? desktopFields() : null);
}

function drawNet() {
  const radio = (on, label) => el('label', { className: 'check' },
    el('input', { type: 'radio', name: 'mode', checked: form.static === on, onchange: () => { form.static = on; errors = {}; keep(); draw(step); } }),
    el('span', {}, label));
  const port = el('select', { onchange: () => { form.port = port.value; keep(); } },
    el('option', { value: '' }, t('net.any')),
    machine.ports.map((p) => el('option', { value: p.name, selected: p.name === form.port }, `${p.name}, ${t(p.carrier ? 'net.cable' : 'net.nocable')}`)));
  page(t('net.title'), t('net.intro'),
    el('div', { role: 'radiogroup', 'aria-label': t('net.mode') }, radio(false, t('net.dhcp')), radio(true, t('net.static'))),
    form.static ? [
      field(t('net.address'), 'address', { placeholder: '192.168.1.20/24' }, 'net'),
      field(t('net.gateway'), 'gateway', { placeholder: '192.168.1.1' }, 'net'),
      field(t('net.dns'), 'dns', { placeholder: '192.168.1.1' }, 'net')] : null,
    hello.desktop ? el('p', { className: 'soft small' }, t('net.cable_help')) : null,
    machine.ports.length > 1 ? el('label', { className: 'field' }, el('span', {}, t('net.iface')), port) : null,
    errorOf('net'));
}

function drawSummary() {
  const d = chosen();
  const net = form.static ? t('sum.static', form.address, form.gateway, form.dns) : t('net.dhcp');
  const left = Math.max(0, d.bytes - machine.system_bytes - form.root_gib * 2 ** 30);
  const row = (k, v) => el('div', {}, el('dt', {}, t(k)), el('dd', {}, v));
  form.confirm = '';
  show(t('sum.title'),
    el('p', { className: 'steps' }, t('step', step + 1, STEPS.length)),
    el('h1', {}, t('sum.title')),
    el('dl', {},
      row('sum.disk', [d.model, d.size, d.name, d.serial ? `S/N ${d.serial}` : ''].filter(Boolean).join(', ')),
      row('sum.layout', form.data ? t('layout.split', form.root_gib, size(left), form.pool) : t('layout.whole', d.size)),
      form.encrypt ? row('sum.crypt', t('sum.crypt_on')) : null,
      !form.encrypt && hello.desktop && !machine.tpm ? row('sum.crypt', t('sum.crypt_notpm')) : null,
      row('sum.host', form.hostname),
      row('sum.user', form.full_name ? `${form.user} (${form.full_name})` : form.user),
      hello.desktop ? row('sum.start', t(form.start === 'desktop' ? 'desk.desktop' : 'desk.tv')) : null,
      hello.desktop ? row('desk.keyboard', machine.keyboards.find((k) => k.value === form.keyboard)?.name ?? form.keyboard) : null,
      hello.desktop ? row('desk.zone', form.timezone) : null,
      row('sum.net', `${net}, ${form.port ? t('sum.on', form.port) : t('net.any')}`)),
    el('div', { className: 'box' },
      hello.dry_run ? el('p', {}, t('sum.dryrun')) : el('p', { className: 'bad' }, t('sum.wipe', d.path)),
      d.findings.length ? el('ul', { className: 'plain small' }, d.findings.map((f) => el('li', {}, f))) : null),
    el('form', { onsubmit: busy(install), noValidate: true },
      field(t('sum.confirm', d.name), 'confirm', { placeholder: d.name }, 'confirm'),
      errorOf('confirm'), errorOf('other'),
      el('div', { className: 'actions' },
        el('button', { className: 'erase' }, t('web.install')),
        el('button', { type: 'button', onclick: () => { errors = {}; draw(step - 1); } }, t('web.back')))));
}

async function install() {
  try {
    await api('/api/install', { ...form, confirm: form.confirm.trim() });
  } catch (e) {
    if (e.status === 422) {
      errors = e.body.errors;
      const at = STEPS.findIndex((s) => s.keys.some((k) => errors[k]));
      if (errors.disk) await load();
      draw(at < 0 ? step : at);
      return;
    }
    if (e.status !== 409) throw e; // 409: another page has started it
  }
  errors = {};
  drawProgress(await api('/api/status'));
}

// --- the progress --------------------------------------------------------------

function left(seconds) {
  return seconds < 60 ? t('web.sec_left') : t('web.min_left', Math.ceil(seconds / 60));
}

function taskText(k) {
  if (k.state === 'pending' || k.state === 'done') return k.state === 'done' ? '100%' : '';
  if (k.state === 'failed') return '';
  if (k.bytes && k.total) return `${size(k.done || 0)} / ${size(k.total)}${k.speed ? `, ${size(k.speed)}/${hello.lang === 'en' ? 's' : 'с'}` : ''}`;
  return k.fraction >= 0 ? `${Math.floor(k.fraction * 100)}%` : '';
}

function drawProgress(first) {
  const percent = el('p', { className: 'percent' });
  const fill = el('i');
  const bar = el('div', { className: 'bar', role: 'progressbar', 'aria-valuemin': 0, 'aria-valuemax': 100, 'aria-label': t('prog.title') }, fill);
  const time = el('p', { className: 'soft' });
  const lost = el('p', { className: 'box', hidden: true, role: 'status' }, t('web.offline'));
  const tasks = el('ul', { className: 'tasks' });
  const log = el('pre');
  const mine = show(t('prog.title'),
    el('h1', {}, t(hello.dry_run ? 'prog.dry' : 'prog.title')),
    percent, bar, time, lost,
    el('p', {}, t('keys.wait')),
    el('p', { className: 'soft small' }, t('web.sleep')),
    tasks,
    el('details', {}, el('summary', {}, t('web.log')), log));
  const fillIn = (s) => {
    const p = Math.floor(s.overall * 100);
    percent.textContent = `${p}%`;
    fill.style.width = `${s.overall * 100}%`;
    bar.setAttribute('aria-valuenow', p);
    time.textContent = left(s.left);
    tasks.replaceChildren(...s.tasks.map((k) => el('li', { className: k.state }, el('span', {}, t(`task.${k.id}`)), el('span', {}, taskText(k)))));
    const end = log.scrollTop + log.clientHeight >= log.scrollHeight - 4;
    log.textContent = (s.log || []).join('\n');
    if (end) log.scrollTop = log.scrollHeight;
  };
  const poll = async () => {
    let s = null;
    try {
      s = await api('/api/status');
    } catch (e) {
      if (mine !== pages) return;
      if (e.status === 401) { drawPin(); return; }
    }
    if (mine !== pages) return;
    lost.hidden = s !== null;
    if (s && s.phase === 'done') { drawDone(s); return; }
    if (s && s.phase !== 'installing') { drawFailed(s); return; }
    if (s) fillIn(s);
    timer = setTimeout(poll, s ? 1000 : 3000);
  };
  if (first.phase !== 'installing') { poll(); return; }
  fillIn(first);
  timer = setTimeout(poll, 1000);
}

// --- the end -------------------------------------------------------------------

function powerButton(action, className = '') {
  return el('button', {
    type: 'button', className,
    onclick: busy(async () => {
      await api('/api/power', { action });
      const kids = [...main.querySelectorAll('.actions')];
      kids.forEach((k) => k.remove());
      main.append(el('p', { className: 'box', role: 'status' }, t(action === 'reboot' ? 'web.rebooting' : 'web.off')));
    }),
  }, t(`act.${action}`));
}

function drawDone(s) {
  try { sessionStorage.removeItem(KEEP); } catch { /* private window */ }
  if (hello.dry_run) {
    show(t('done.dry'), el('h1', {}, t('done.dry')), el('p', {}, t('web.dry')), el('pre', {}, (s.log || []).join('\n')));
    return;
  }
  if (s.recovery_key && !keyKept) { drawKey(s); return; }
  // With DHCP the router usually gives the same address again.
  const urls = [s.url, `https://${s.address || location.hostname}`];
  show(t('done.title'),
    el('h1', {}, t('done.title')),
    el('ol', {},
      el('li', {}, t('web.done1')),
      hello.desktop ? null : el('li', {}, t('web.done2'), ...urls.flatMap((u) => [el('br'), el('a', { href: u }, u)])),
      hello.desktop
        ? [s.start === 'desktop' ? 'web.done_desktop' : 'web.done_tv', 'web.done_password', 'web.done_wifi'].map((k) => el('li', {}, t(k, s.user)))
        : el('li', {}, t('web.done3', s.user))),
    el('div', { className: 'actions' },
      powerButton('reboot', 'main'),
      powerButton('poweroff'),
      el('a', { className: 'button', href: '/api/answers', download: '' }, t('web.save')),
      el('p', { className: 'soft small' }, t('web.save_help'))));
}

let keyKept = false; // the person has written the recovery key down

/** The recovery key of the encrypted disk: shown once, its end is typed back. */
function drawKey(s, message = '') {
  const groups = s.recovery_key.split('-');
  const input = el('input', {
    type: 'text', autocomplete: 'off', autocapitalize: 'none', spellcheck: false, maxLength: 12,
    'aria-invalid': message ? 'true' : null, 'aria-describedby': message ? 'err-key' : null,
  });
  show(t('key.title'),
    el('h1', {}, t('key.title')),
    el('p', {}, t('web.key_why')),
    el('p', { className: 'key' }, groups.map((g, i) => el('span', {}, i < groups.length - 1 ? `${g}-` : g))),
    el('img', { className: 'qr', src: '/api/key.png', alt: t('web.key_qr') }),
    el('p', {}, el('a', { className: 'button', href: '/api/key.txt', download: '' }, t('web.key_file'))),
    el('form', {
      noValidate: true,
      onsubmit: (ev) => {
        ev.preventDefault();
        if (input.value.trim().toLowerCase() !== groups.at(-1)) { drawKey(s, t('key.wrong')); document.querySelector('form input').focus(); return; }
        keyKept = true;
        drawDone(s);
      },
    },
    el('label', { className: 'field' }, el('span', {}, t('key.ask')), input),
    message ? el('p', { className: 'bad', role: 'alert', id: 'err-key' }, message) : null,
    el('div', { className: 'actions' }, el('button', { className: 'main' }, t('web.next')))));
}

function drawFailed(s) {
  const failed = (s.tasks || []).find((k) => k.state === 'failed');
  show(t('fail.title'),
    el('h1', {}, t('fail.title')),
    s.busy ? null : el('p', {}, t('fail.advice')),
    failed ? el('p', {}, t('fail.task', t(`task.${failed.id}`))) : null,
    el('p', { className: 'box' }, s.busy ? t('web.busy') : s.text),
    s.busy ? null : el('p', {}, t('fail.partial')),
    el('details', {}, el('summary', {}, t('web.log')), el('pre', {}, (s.log || []).join('\n'))),
    el('div', { className: 'actions' },
      el('button', {
        type: 'button', className: 'main',
        onclick: busy(async () => {
          await load();
          // The password is not kept over a reload: then it is asked again.
          const all = (await api('/api/check', { ...form, confirm: '' })).errors;
          const at = STEPS.findIndex((x) => x.keys.some((k) => all[k]));
          errors = {};
          draw(at < 0 ? STEPS.length - 1 : at);
        }),
      }, t('web.retry')),
      s.busy ? null : powerButton('reboot'),
      s.busy ? null : powerButton('poweroff')));
}

// --- start -----------------------------------------------------------------------

async function greet(lang) {
  hello = await api(`/api/hello?lang=${encodeURIComponent(lang)}`);
  document.documentElement.lang = hello.lang;
  document.getElementById('version').textContent = (hello.desktop ? 'Desktop ' : '') + hello.version;
  const pick = document.getElementById('lang');
  pick.setAttribute('aria-label', t('web.language'));
  pick.replaceChildren(...hello.languages.map((l) => el('option', { value: l.code, selected: l.code === hello.lang }, l.name)));
}

function firstLanguage() {
  try { const l = localStorage.getItem('lang'); if (l) return l; } catch { /* private window */ }
  const known = navigator.languages.map((l) => l.slice(0, 2)).find((l) => ['uk', 'en', 'ru'].includes(l));
  return known || 'en';
}

document.getElementById('lang').addEventListener('change', async (ev) => {
  const lang = ev.target.value;
  try { localStorage.setItem('lang', lang); } catch { /* private window */ }
  try {
    await greet(lang);
    errors = {};
    if (!hello.signed_in) { drawPin(); return; }
    if (form && machine) {
      const s = await api('/api/status');
      if (s.phase === 'ready') { await load(); draw(form.disk ? step : 0); return; }
    }
    await enter();
  } catch (e) { problem(e); }
});

(async () => {
  try {
    await greet(firstLanguage());
    if (hello.bios || !hello.signed_in) drawPin(); else await enter();
  } catch {
    main.textContent = 'Kinolune OS: no connection to the installer.';
    setTimeout(() => location.reload(), 5000);
  }
})();
