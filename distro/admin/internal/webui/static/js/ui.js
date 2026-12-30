// SPDX-License-Identifier: MPL-2.0
// Shared building blocks of the admin UI (DIST-040). Page modules import from
// here only (plus api.js and store.js); the contract is .shots/CONTRACT.md.
// Text from the API always goes through textContent: innerHTML is used only
// for our own constant icon set below.

import { ApiError, activity } from './api.js';
import { buildLens } from './glass.js';
import { currentLang, osFullName, percent, t } from './i18n.js';

export { bytes, buildDate, currentLang, date, dateTime, duration, has, num, osFullName, osName, osVersion, percent, rate, relTime, t, time, tn, when } from './i18n.js';

// --- basics ---------------------------------------------------------------------------------

/** Error text for the user: by API code, else the server's message. */
export function errText(e) {
  if (e instanceof ApiError) {
    const k = `err.${e.code}`;
    const s = t(k);
    if (s !== k) return e.code === 'locked' && e.retryAfter ? `${s} ${t('err.retry_in', { s: e.retryAfter })}` : s;
    return e.message || e.code;
  }
  return String((e && e.message) || e);
}

/** last_error of the update agent: what it says by a code is said in the person's language. */
export function updErrText(e) {
  const key = `upd.err.${e.code}`;
  return e.code && has(key) ? t(key, { v: osFullName(e.version) }) : e.message || '';
}

/** Shows an error toast (it stays until dismissed); a 401 is left to the shell. */
export function fail(e) {
  if (e instanceof ApiError && (e.status === 401 || e.code === 'aborted')) return;
  toast(errText(e), 'bad');
}

/**
 * h('div.panel#id', {onclick, attrs…}, children…) — creates an element.
 * Children: strings (text), nodes, arrays, null/false/undefined (skipped).
 * Props: on* functions become listeners; class, value, checked, disabled,
 * selected, hidden and tabIndex are set as properties; the rest as attributes
 * (true → "", false/null/undefined → not set).
 */
export function h(tag, props, ...children) {
  const m = /^([a-z0-9-]+)((?:[.#][\w-]+)*)$/i.exec(tag);
  const el = document.createElement(m ? m[1] : tag);
  if (m && m[2]) {
    for (const part of m[2].match(/[.#][\w-]+/g)) {
      if (part[0] === '.') el.classList.add(part.slice(1));
      else el.id = part.slice(1);
    }
  }
  if (props !== undefined && props !== null && (typeof props !== 'object' || props instanceof Node || Array.isArray(props))) {
    children.unshift(props);
    props = null;
  }
  for (const [k, v] of Object.entries(props || {})) {
    if (v === undefined || v === null || v === false) continue;
    if (k.startsWith('on') && typeof v === 'function') el.addEventListener(k.slice(2), v);
    else if (k === 'class') el.className = [el.className, v].filter(Boolean).join(' ');
    else if (k === 'value') el.value = v;
    else if (k === 'checked' || k === 'disabled' || k === 'selected' || k === 'hidden') el[k] = Boolean(v);
    else if (k === 'tabIndex') el.tabIndex = v;
    else el.setAttribute(k, v === true ? '' : String(v));
  }
  append(el, children);
  return el;
}

function append(el, kids) {
  for (const c of kids) {
    if (c === null || c === undefined || c === false) continue;
    if (Array.isArray(c)) append(el, c);
    else el.append(c instanceof Node ? c : document.createTextNode(String(c)));
  }
}

let uidSeq = 0;
/** A unique element id with a prefix: uid('field') → "field-7". */
export const uid = (prefix = 'u') => `${prefix}-${++uidSeq}`;

/** Visually hidden text for screen readers. */
export const sr = (text) => h('span.sr-only', text);

/** Phone layout (<768 px): push navigation, sheets, stacked tables. */
export const phoneQuery = matchMedia('(max-width: 767px)');
export const isPhone = () => phoneQuery.matches;
const reducedMotion = () => matchMedia('(prefers-reduced-motion: reduce)').matches;

/**
 * Selector of the element to focus after the next route render (set before
 * changing location.hash; the shell consumes it). Tabs use it to keep focus.
 */
export const nav = { focus: null };

/** Waits for the end of an exit animation (or at most `ms`), once. */
function afterAnimation(el, fn, ms = 320) {
  if (reducedMotion()) { fn(); return; }
  let done = false;
  const go = () => { if (!done) { done = true; fn(); } };
  el.addEventListener('animationend', go, { once: true });
  setTimeout(go, ms);
}

// --- icons (lucide, 24 grid, drawn at 16 px with a 1.5 stroke) ------------------------------

/** An inline SVG icon from our own constant set (never from data). Unknown names give an empty span. */
export function icon(name, cls = '') {
  const span = document.createElement('span');
  span.innerHTML = ICONS[name] || '';
  const el = span.firstElementChild;
  if (!el) { span.className = 'icon'; span.setAttribute('aria-hidden', 'true'); return span; }
  el.setAttribute('class', `icon${cls ? ` ${cls}` : ''}`);
  el.setAttribute('aria-hidden', 'true');
  el.setAttribute('focusable', 'false');
  return el;
}

const svg = (d) => `<svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round">${d}</svg>`;
const ICONS = {
  // The Kinolune mark (design/brand/v3/mark-small.svg).
  mark: '<svg viewBox="0 0 1024 1024" width="20" height="20"><path fill="currentColor" d="M504.91 55.15A457.14 457.14 0 1 0 928.7 719.07A18.29 18.29 0 0 0 903.89 694.6A361.14 361.14 0 0 1 516.67 87.95A18.29 18.29 0 0 0 504.91 55.15Z"/><path fill="currentColor" d="M903.67 419.39A59.43 59.43 0 0 1 903.67 522.32L689.88 645.75A59.43 59.43 0 0 1 600.74 594.29L600.74 347.43A59.43 59.43 0 0 1 689.88 295.96Z"/></svg>',
  'chevron-down': svg('<path d="m6 9 6 6 6-6"/>'),
  'chevron-up': svg('<path d="m18 15-6-6-6 6"/>'),
  'chevron-right': svg('<path d="m9 18 6-6-6-6"/>'),
  'chevron-left': svg('<path d="m15 18-6-6 6-6"/>'),
  more: svg('<circle cx="12" cy="12" r="1"/><circle cx="19" cy="12" r="1"/><circle cx="5" cy="12" r="1"/>'),
  x: svg('<path d="M18 6 6 18"/><path d="m6 6 12 12"/>'),
  check: svg('<path d="M20 6 9 17l-5-5"/>'),
  copy: svg('<rect width="14" height="14" x="8" y="8" rx="2" ry="2"/><path d="M4 16c-1.1 0-2-.9-2-2V4c0-1.1.9-2 2-2h10c1.1 0 2 .9 2 2"/>'),
  external: svg('<path d="M15 3h6v6"/><path d="M10 14 21 3"/><path d="M18 13v6a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h6"/>'),
  refresh: svg('<path d="M21 12a9 9 0 1 1-9-9c2.52 0 4.93 1 6.74 2.74L21 8"/><path d="M21 3v5h-5"/>'),
  undo: svg('<path d="M3 12a9 9 0 1 0 9-9 9.75 9.75 0 0 0-6.74 2.74L3 8"/><path d="M3 3v5h5"/>'),
  download: svg('<path d="M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4"/><path d="m7 10 5 5 5-5"/><path d="M12 15V3"/>'),
  upload: svg('<path d="M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4"/><path d="m17 8-5-5-5 5"/><path d="M12 3v12"/>'),
  power: svg('<path d="M12 2v10"/><path d="M18.4 6.6a9 9 0 1 1-12.77.04"/>'),
  logout: svg('<path d="M9 21H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h4"/><path d="m16 17 5-5-5-5"/><path d="M21 12H9"/>'),
  user: svg('<path d="M19 21v-2a4 4 0 0 0-4-4H9a4 4 0 0 0-4 4v2"/><circle cx="12" cy="7" r="4"/>'),
  users: svg('<path d="M16 21v-2a4 4 0 0 0-4-4H6a4 4 0 0 0-4 4v2"/><circle cx="9" cy="7" r="4"/><path d="M22 21v-2a4 4 0 0 0-3-3.87"/><path d="M16 3.13a4 4 0 0 1 0 7.75"/>'),
  plus: svg('<path d="M5 12h14"/><path d="M12 5v14"/>'),
  trash: svg('<path d="M3 6h18"/><path d="M19 6v14c0 1-1 2-2 2H7c-1 0-2-1-2-2V6"/><path d="M8 6V4c0-1 1-2 2-2h4c1 0 2 1 2 2v2"/>'),
  server: svg('<rect width="20" height="8" x="2" y="2" rx="2" ry="2"/><rect width="20" height="8" x="2" y="14" rx="2" ry="2"/><path d="M6 6h.01"/><path d="M6 18h.01"/>'),
  drive: svg('<path d="M22 12H2"/><path d="M5.45 5.11 2 12v6a2 2 0 0 0 2 2h16a2 2 0 0 0 2-2v-6l-3.45-6.89A2 2 0 0 0 16.76 4H7.24a2 2 0 0 0-1.79 1.11z"/><path d="M6 16h.01"/><path d="M10 16h.01"/>'),
  database: svg('<ellipse cx="12" cy="5" rx="9" ry="3"/><path d="M3 5v14a9 3 0 0 0 18 0V5"/><path d="M3 12a9 3 0 0 0 18 0"/>'),
  folder: svg('<path d="M20 20a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.69-.9L9.6 3.9A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2Z"/>'),
  network: svg('<rect x="16" y="16" width="6" height="6" rx="1"/><rect x="2" y="16" width="6" height="6" rx="1"/><rect x="9" y="2" width="6" height="6" rx="1"/><path d="M5 16v-3a1 1 0 0 1 1-1h12a1 1 0 0 1 1 1v3"/><path d="M12 12V8"/>'),
  wifi: svg('<path d="M12 20h.01"/><path d="M2 8.82a15 15 0 0 1 20 0"/><path d="M5 12.859a10 10 0 0 1 14 0"/><path d="M8.5 16.429a5 5 0 0 1 7 0"/>'),
  terminal: svg('<path d="m4 17 6-6-6-6"/><path d="M12 19h8"/>'),
  shield: svg('<path d="M20 13c0 5-3.5 7.5-7.66 8.95a1 1 0 0 1-.67-.01C7.5 20.5 4 18 4 13V6a1 1 0 0 1 1-1c2 0 4.5-1.2 6.24-2.72a1.17 1.17 0 0 1 1.52 0C14.51 3.81 17 5 19 5a1 1 0 0 1 1 1z"/>'),
  clock: svg('<circle cx="12" cy="12" r="10"/><path d="M12 6v6l4 2"/>'),
  alert: svg('<path d="m21.73 18-8-14a2 2 0 0 0-3.48 0l-8 14A2 2 0 0 0 4 21h16a2 2 0 0 0 1.73-3"/><path d="M12 9v4"/><path d="M12 17h.01"/>'),
  info: svg('<circle cx="12" cy="12" r="10"/><path d="M12 16v-4"/><path d="M12 8h.01"/>'),
  stop: svg('<rect width="14" height="14" x="5" y="5" rx="2"/>'),
  play: svg('<path d="m7 4 12 8-12 8z"/>'),
  back: svg('<path d="m12 19-7-7 7-7"/><path d="M19 12H5"/>'),
  activity: svg('<path d="M22 12h-2.48a2 2 0 0 0-1.93 1.46l-2.35 8.36a.25.25 0 0 1-.48 0L9.24 2.18a.25.25 0 0 0-.48 0l-2.35 8.36A2 2 0 0 1 4.49 12H2"/>'),
  list: svg('<path d="M3 12h.01"/><path d="M3 18h.01"/><path d="M3 6h.01"/><path d="M8 12h13"/><path d="M8 18h13"/><path d="M8 6h13"/>'),
  book: svg('<path d="M12 7v14"/><path d="M3 18a1 1 0 0 1-1-1V4a1 1 0 0 1 1-1h5a4 4 0 0 1 4 4 4 4 0 0 1 4-4h5a1 1 0 0 1 1 1v13a1 1 0 0 1-1 1h-6a3 3 0 0 0-3 3 3 3 0 0 0-3-3z"/>'),
  key: svg('<path d="m15.5 7.5 2.3 2.3a1 1 0 0 0 1.4 0l2.1-2.1a1 1 0 0 0 0-1.4L19 4"/><path d="m21 2-9.6 9.6"/><circle cx="7.5" cy="15.5" r="5.5"/>'),
  settings: svg('<path d="M20 7h-9"/><path d="M14 17H5"/><circle cx="17" cy="17" r="3"/><circle cx="7" cy="7" r="3"/>'),
};

// --- status ---------------------------------------------------------------------------------

/** A drive's name everywhere (tree, tables, notices): vendor + model unless the model already names the vendor. */
export function driveName(d) {
  if (!d) return '';
  const v = (d.vendor || '').trim();
  const m = (d.model || '').trim();
  if (!m) return v || d.id || '';
  return v && !m.toLowerCase().startsWith(v.toLowerCase()) ? `${v} ${m}` : m;
}

/**
 * The one word for a drive's health (spec §4.7), used by every table, tree
 * label, header and summary, so the same drive never reads two ways.
 */
export function driveWord(d) {
  const s = d && d.health && d.health.status;
  return ({ ok: t('disk.health.ok'), warning: t('disk.health.warning'), failing: t('disk.health.failing') })[s] || t('disk.health.unknown');
}

/** The one word for a pool's state (same rule as driveWord): "A disk is missing", "Rebuilding · 42 %". */
export function poolWord(p) {
  if (!p) return t('pool.health_unknown');
  if (p.mounted === false) return t('pool.not_mounted');
  const hl = p.health;
  if (!hl) return t('pool.health_ok');
  const w = ({ ok: t('pool.health_ok'), degraded: t('pool.health_degraded'), rebuilding: t('pool.health_rebuilding'), checking: t('pool.health_checking'), changing: hl.change && hl.change.error ? t('pool.health_change_stopped') : t('pool.health_changing'), down: t('pool.not_mounted') })[hl.state] || t('pool.health_unknown');
  const done = hl.change ? (hl.change.error ? -1 : hl.change.progress) : hl.rebuild;
  return done >= 0 ? `${w} · ${percent(done)}` : w;
}

/** The one word for the state of a media archive (DIST-023). */
export function archiveWord(a) {
  const w = ({
    ok: t('archive.state_ok'), protecting: t('archive.state_protecting'), checking: t('pool.health_checking'), held: t('archive.state_held'), failed: a && a.last && a.last.restore ? t('archive.state_restore_waits') : t('archive.state_failed'),
    degraded: t('pool.health_degraded'), rebuilding: t('pool.health_rebuilding'), down: t('pool.not_mounted'),
  })[a && a.state] || t('pool.health_unknown');
  return a && a.job && a.progress >= 0 ? `${w} · ${percent(a.progress)}` : w;
}

/** Levels of a lamp: ok | warn | bad | off | unknown. */
export const LEVELS = ['ok', 'warn', 'bad', 'off', 'unknown'];

/**
 * The status lamp: one solid 8 px dot. With `label` it is announced
 * (role=img); without, it is decorative and the text next to it carries the state.
 */
export function lamp(level = 'unknown', label) {
  const lv = LEVELS.includes(level) ? level : 'unknown';
  return h(`span.dot.${lv}`, label ? { role: 'img', 'aria-label': label } : { 'aria-hidden': 'true' });
}

/** Dot + text, e.g. status('ok', t('svc.running')). Never colour alone. */
export const status = (level, text, props = {}) => h('span.status', props, lamp(level), h('span', text));

/** The 12 px running spinner (static ring + "…" under reduced motion). */
export const spinner = (label) => h('span.spin', label ? { role: 'img', 'aria-label': label } : { 'aria-hidden': 'true' });

/** A small bordered tag: tag(t('disk.system')). */
export const tag = (text) => h('span.tag', text);

// --- buttons and controls ---------------------------------------------------------------------

/**
 * Runs `fn` with the button busy (aria-disabled, aria-busy, spinner in place of
 * its icon); restores it afterwards. Returns fn's result. A second call while
 * busy is ignored (no double POST). The `disabled` property is left alone on
 * purpose: disabling the focused control drops focus to <body>, so keyboard
 * and screen-reader users would lose their place on every action.
 */
export function busy(btn, fn) {
  if (!btn || btn.getAttribute('aria-busy') === 'true') return Promise.resolve(undefined);
  const wasAria = btn.getAttribute('aria-disabled');
  btn.setAttribute('aria-disabled', 'true');
  btn.setAttribute('aria-busy', 'true');
  const run = (async () => {
    try {
      return await fn();
    } finally {
      btn.removeAttribute('aria-busy');
      if (wasAria === null) btn.removeAttribute('aria-disabled'); else btn.setAttribute('aria-disabled', wasAria);
      busyRuns.delete(btn);
    }
  })();
  busyRuns.set(btn, run);
  return run;
}
/** The work a busy button is running (tables keep a row's action busy across redraws by it). */
const busyRuns = new WeakMap();

/**
 * button({label, icon, kind: 'primary'|'danger'|'ghost', small, onClick, testid,
 *   disabled, title, ariaLabel, type, iconOnly}) → <button>. An async onClick
 * runs under busy(); errors from it go to fail() (a toast).
 */
export function button({ label, icon: ic, kind = '', small = false, onClick, testid, disabled, held, busyNow, title, ariaLabel, type = 'button', iconOnly = false, id, controls, expanded }) {
  const cls = ['btn', kind, small ? 'small' : '', iconOnly ? 'icon-only' : ''].filter(Boolean).join(' ');
  // `held`: cannot run now but stays focusable (aria-disabled, a click does
  // nothing), so a rebuild while it has focus never drops focus to <body>.
  // `busyNow`: this action's request is running (spinner, held too).
  const el = h('button', {
    type, class: cls, disabled, title, id, 'data-testid': testid,
    'aria-disabled': held || busyNow ? 'true' : null, 'aria-busy': busyNow ? 'true' : null,
    'aria-label': ariaLabel || (iconOnly ? label : null),
    'aria-controls': controls, 'aria-expanded': expanded === undefined ? null : String(expanded),
  },
  ic ? icon(ic) : null, h('span.spin', { 'aria-hidden': 'true' }), iconOnly ? null : h('span.label', label));
  if (onClick) {
    el.addEventListener('click', (ev) => {
      if (el.getAttribute('aria-disabled') === 'true') { ev.preventDefault(); return; }
      busy(el, async () => { try { await onClick(ev, el); } catch (e) { fail(e); } });
    });
  }
  return el;
}

/** A link that looks like a button (opens a hash or an external page). */
export function linkButton({ label, href, icon: ic, kind = '', small = false, external = false, testid }) {
  return h('a', {
    class: ['btn', kind, small ? 'small' : ''].filter(Boolean).join(' '), href, 'data-testid': testid,
    target: external ? '_blank' : null, rel: external ? 'noopener noreferrer' : null,
  }, ic ? icon(ic) : null, h('span.label', label), external ? icon('external', 'trail') : null);
}

/**
 * A switch (checkbox role=switch). Name it with `labelledby` (id of visible
 * text) or `label` (sr-only text). onChange(checked) may be async; if it
 * throws, the switch flips back and the error is shown.
 */
export function switchEl({ checked, onChange, testid, disabled, labelledby, describedby, label, id }) {
  const input = h('input', {
    type: 'checkbox', role: 'switch', checked, disabled, id, 'data-testid': testid,
    'aria-labelledby': labelledby, 'aria-describedby': describedby, 'aria-label': labelledby ? null : label,
  });
  // While the change runs the switch is aria-disabled (it keeps focus) and a
  // click on it does nothing.
  input.addEventListener('click', (ev) => { if (input.getAttribute('aria-busy') === 'true') ev.preventDefault(); });
  input.addEventListener('change', () => {
    const want = input.checked;
    input.setAttribute('aria-disabled', 'true');
    input.setAttribute('aria-busy', 'true');
    const run = (async () => {
      try { if (onChange) await onChange(want); } catch (e) { input.checked = !want; fail(e); } finally {
        input.removeAttribute('aria-disabled');
        input.removeAttribute('aria-busy');
        busyRuns.delete(input);
      }
    })();
    busyRuns.set(input, run);
  });
  return h('span.switch', input, h('span.track', { 'aria-hidden': 'true' }));
}

/**
 * The settings row used everywhere a switch (or another control) appears:
 * title, description under it, control on the right, vertically centred.
 * The control is named by the title and described by the description.
 * settingRow({title, description, checked, onChange, testid}) builds a switch;
 * pass `control` (a node) to put something else on the right.
 */
export function settingRow({ title, description, control, checked, onChange, testid, disabled, titleId, descId, descClass = '' }) {
  const tid = titleId || uid('set'), did = descId || uid('setd');
  const ctl = control || switchEl({ checked, onChange, testid, disabled, labelledby: tid, describedby: description ? did : null });
  return h('div.setting', h('div.setting-text', h('div.setting-title', { id: tid }, title), description ? h(`div.setting-desc${descClass ? `.${descClass}` : ''}`, { id: did }, description) : null), h('div.setting-ctl', ctl));
}

/**
 * select({options: [{value, label}] | ['a', …], value, onChange, testid, label, id, ghost}) → <select>.
 * `label` becomes aria-label (use field() for a visible label).
 */
export function select({ options, value, onChange, testid, label, id, ghost = false, disabled }) {
  const el = h('select', { id, 'data-testid': testid, 'aria-label': label, class: ghost ? 'ghost' : null, disabled },
    options.map((o) => (typeof o === 'object' ? h('option', { value: o.value, selected: String(o.value) === String(value) }, o.label) : h('option', { value: o, selected: o === value }, o))));
  if (onChange) el.addEventListener('change', () => onChange(el.value));
  return el;
}

/**
 * A labelled form field: field({label, control, hint, id}). Returns the
 * wrapper; wrapper.setError(text) shows an error under the control
 * (aria-invalid, role=alert) and focuses it; setError('') clears it.
 */
export function field({ label, control, hint, id }) {
  const cid = control.id || id || uid('f');
  control.id = cid;
  const hid = `${cid}-hint`, eid = `${cid}-err`;
  const hintEl = hint ? h('div.field-hint', { id: hid }, hint) : null;
  const errEl = h('div.field-err', { id: eid, role: 'alert', hidden: true });
  control.setAttribute('aria-describedby', [hint ? hid : null, eid].filter(Boolean).join(' '));
  const wrap = h('div.field', h('label', { for: cid }, label), control, hintEl, errEl);
  wrap.setError = (text) => {
    errEl.textContent = text || '';
    errEl.hidden = !text;
    if (text) { control.setAttribute('aria-invalid', 'true'); control.focus(); } else control.removeAttribute('aria-invalid');
  };
  wrap.control = control;
  return wrap;
}

/** Copies text to the clipboard (with the textarea fallback) and confirms with a toast. */
export async function copyText(text) {
  try {
    await navigator.clipboard.writeText(text);
  } catch {
    const ta = h('textarea.sr-only', { readonly: true }, text);
    document.body.append(ta);
    ta.select();
    document.execCommand('copy');
    ta.remove();
  }
  toast(t('common.copied'), 'ok');
}

/** A 24 px ghost button that copies `text`; `what` names it for screen readers ("Copy Windows address"). */
export function copyButton(text, what, testid) {
  return button({
    label: t('common.copy_x', { what }), icon: 'copy', kind: 'ghost', small: true, iconOnly: true, testid,
    onClick: () => copyText(text),
  });
}

// --- layout pieces --------------------------------------------------------------------------

/**
 * A matte panel: panel({title, tools, testid, anchor, id}, ...children).
 * Title is an <h2>. `tools` (nodes) sit on the right of the title strip.
 * Tables (table.table) are put in full-bleed; other children go in `.body`.
 * `anchor` sets data-anchor (a target for nav.focus, e.g. "notices").
 */
export function panel(opts, ...children) {
  if (typeof opts === 'string' || opts === null) opts = { title: opts };
  const { title, tools, testid, anchor, id, cls } = opts || {};
  const hid = title ? uid('ph') : null;
  const sec = h('section.panel', { 'data-testid': testid, 'data-anchor': anchor, id, 'aria-labelledby': hid, class: cls, tabIndex: anchor ? -1 : null },
    title ? h('header', h('h2', { id: hid }, title), h('span.spacer'), tools || null) : null);
  let body = null;
  const flat = [];
  append({ append: (n) => flat.push(n) }, children);
  for (const c of flat) {
    if (c instanceof Element && (c.matches('table.table') || c.matches('.panel-flush'))) { body = null; sec.append(c); } else {
      if (!body) { body = h('div.body'); sec.append(body); }
      body.append(c);
    }
  }
  return sec;
}

/** A key/value sheet: kv([[label, value, {mono}], …], {two: true}). Null pairs are skipped; empty values show "—". */
export function kv(pairs, { two = false, testid } = {}) {
  return h(`dl.kv${two ? '.two' : ''}`, { 'data-testid': testid }, pairs.filter(Boolean).map(([k, v, o = {}]) => h('div.kv-row',
    h('dt', k), h(`dd${o.mono ? '.mono' : ''}`, {
      'data-testid': o.testid,
      // A mono identifier is cut with an ellipsis, never broken: its title carries it whole.
      title: o.title || (o.mono && typeof v === 'string' && v ? v : null),
    }, v === null || v === undefined || v === '' ? '—' : v))));
}

/** Muted explanatory text under a panel (not a panel itself). */
export const caption = (text, props = {}) => h('p.caption', props, text);

/** An inline alert: alert('warn'|'bad'|'info', text|nodes). */
export const alert = (level, ...kids) => h(`div.alert.${level}`, lamp(level === 'info' ? 'off' : level), h('div.alert-body', ...kids));

/** Empty state: empty(text, action?) — one sentence and an optional button. */
export const empty = (text, action) => h('div.empty', h('p', text), action || null);

/**
 * Error box with Retry: errorBox(err, onRetry). Used per panel, so one failed
 * source never hides the rest of the page.
 */
export function errorBox(err, onRetry) {
  return h('div.alert.bad.errbox', { role: 'alert' }, lamp('bad'), h('div.alert-body', h('span', errText(err))),
    onRetry ? button({ label: t('common.retry'), small: true, onClick: onRetry }) : null);
}

/** Skeleton blocks shown after 150 ms: skeleton({rows: 3, title: true}). */
export function skeleton({ rows = 3, title = true, panels = 1 } = {}) {
  const one = () => h('div.skeleton-panel', title ? h('div.skeleton.title') : null, Array.from({ length: rows }, () => h('div.skeleton.line')));
  return h('div.skeletons', { 'aria-hidden': 'true' }, Array.from({ length: panels }, one));
}

// --- meter and charts -----------------------------------------------------------------------

/**
 * meter({value: 0..1, label, valuetext, warnAt = .85, badAt = .95, testid}).
 * role=meter; ≥ warnAt the fill is warn, ≥ badAt bad.
 */
export function meter({ value, label, valuetext, warnAt = 0.85, badAt = 0.95, testid }) {
  const f = Math.max(0, Math.min(1, Number(value) || 0));
  const fill = h('i');
  fill.style.width = `${(f * 100).toFixed(1)}%`;
  return h(`div.meter${f >= badAt ? '.bad' : f >= warnAt ? '.warn' : ''}`, {
    role: 'meter', 'aria-valuemin': 0, 'aria-valuemax': 100, 'aria-valuenow': Math.round(f * 100),
    'aria-label': label, 'aria-valuetext': valuetext, 'data-testid': testid,
  }, fill);
}

const NS = 'http://www.w3.org/2000/svg';
const svgEl = (tag, attrs = {}) => { const e = document.createElementNS(NS, tag); for (const [k, v] of Object.entries(attrs)) e.setAttribute(k, v); return e; };

/**
 * A resource chart (Proxmox-like, monochrome): chart({points: [{t, ...}],
 * series: [{key, label}], fmt(v), max, title, height = 72, testid, axis}).
 * First series: area + 1.25 px ink line; second: ink-3 line. Max label
 * top-left, tooltip and a keyboard cursor (Left/Right when focused).
 * Returns the element; el.update({points, max}) redraws in place (the
 * tooltip state survives). axis: true draws "60 min · 30 min · now" under it.
 */
export function chart({ points = [], series, fmt = String, max, title = '', height = 72, testid, axis = false }) {
  const W = 600, H = height;
  const box = h('div.chart', { 'data-testid': testid });
  const plot = h('div.chart-plot', { tabIndex: 0, role: 'img' });
  plot.style.height = `${H}px`;
  const s = svgEl('svg', { viewBox: `0 0 ${W} ${H}`, preserveAspectRatio: 'none', 'aria-hidden': 'true' });
  const area = svgEl('path', { class: 'area' });
  const lines = series.map((_, i) => svgEl('path', { class: i ? 'line second' : 'line', 'vector-effect': 'non-scaling-stroke' }));
  const cursor = svgEl('line', { class: 'cursor', y1: 0, y2: H, 'vector-effect': 'non-scaling-stroke' });
  s.append(area, ...lines, cursor);
  const maxLabel = h('span.chart-max');
  const tip = h('div.chart-tip', { hidden: true });
  const empty = h('p.chart-empty', t('graph.collecting'));
  plot.append(s, maxLabel, tip, empty);
  const axisEl = axis ? h('div.chart-axis') : null;
  box.append(plot);
  if (axisEl) box.append(axisEl);
  let pts = [], top = 1, idx = -1;
  const x = (tm) => ((tm - pts[0].t) / Math.max(1, pts[pts.length - 1].t - pts[0].t)) * W;
  const y = (v) => 2 + (1 - Math.min(1, (v || 0) / top)) * (H - 3);
  const show = (i) => {
    if (!pts.length) return;
    idx = Math.max(0, Math.min(pts.length - 1, i));
    const p = pts[idx];
    const cx = x(p.t);
    cursor.setAttribute('x1', cx); cursor.setAttribute('x2', cx);
    cursor.classList.add('on');
    tip.hidden = false;
    tip.textContent = `${new Date(p.t).toLocaleTimeString(currentLang(), { hour: '2-digit', minute: '2-digit', hourCycle: 'h23' })}  ${series.map((se) => `${se.label} ${fmt(p[se.key])}`).join('  ')}`;
    const w = plot.clientWidth;
    tip.style.left = `${Math.max(0, Math.min(w - tip.offsetWidth, (cx / W) * w - tip.offsetWidth / 2))}px`;
  };
  const hide = () => { tip.hidden = true; cursor.classList.remove('on'); idx = -1; };
  plot.addEventListener('pointermove', (ev) => {
    if (pts.length < 2) return;
    const r = plot.getBoundingClientRect();
    show(Math.round(Math.min(1, Math.max(0, (ev.clientX - r.left) / r.width)) * (pts.length - 1)));
  });
  plot.addEventListener('pointerleave', hide);
  plot.addEventListener('blur', hide);
  plot.addEventListener('keydown', (ev) => {
    if (pts.length < 2) return;
    if (ev.key === 'ArrowLeft' || ev.key === 'ArrowRight') {
      ev.preventDefault();
      show((idx < 0 ? pts.length - 1 : idx) + (ev.key === 'ArrowLeft' ? -1 : 1));
    } else if (ev.key === 'Home' || ev.key === 'End') { ev.preventDefault(); show(ev.key === 'Home' ? 0 : pts.length - 1); } else if (ev.key === 'Escape') hide();
  });
  box.update = ({ points: np = [], max: nm } = {}) => {
    pts = np.filter((p) => Number.isFinite(p.t));
    const has = pts.length >= 2;
    empty.hidden = has;
    s.style.visibility = has ? '' : 'hidden';
    maxLabel.hidden = !has;
    if (!has) { plot.setAttribute('aria-label', `${title}: ${t('graph.collecting')}`); if (axisEl) axisEl.replaceChildren(); return; }
    const peak = Math.max(...series.flatMap((se) => pts.map((p) => p[se.key] || 0)));
    top = nm || Math.max(1e-9, peak) * 1.15;
    series.forEach((se, i) => {
      const d = pts.map((p, j) => `${j ? 'L' : 'M'}${x(p.t).toFixed(1)} ${y(p[se.key]).toFixed(1)}`).join(' ');
      lines[i].setAttribute('d', d);
      if (i === 0) area.setAttribute('d', `${d} L${W} ${H} L0 ${H} Z`);
    });
    maxLabel.textContent = fmt(top);
    const mins = Math.max(1, Math.round((pts[pts.length - 1].t - pts[0].t) / 60000));
    const last = pts[pts.length - 1];
    const first = series[0];
    plot.setAttribute('aria-label', t('graph.summary', { name: title || first.label, now: fmt(last[first.key]), peak: fmt(Math.max(...pts.map((p) => p[first.key] || 0))), n: mins }));
    if (axisEl) axisEl.replaceChildren(h('span', t('graph.ago', { n: mins })), h('span', t('graph.ago', { n: Math.round(mins / 2) })), h('span', t('graph.now')));
    if (idx >= 0) show(Math.min(idx, pts.length - 1));
  };
  box.update({ points, max });
  return box;
}


// --- object header and tabs -----------------------------------------------------------------

/**
 * The object header (56 px): objectHeader({ctx, level, name, fact, actions,
 * testid}). `actions` = [{label, icon, kind, onClick, href, external,
 * disabled, title, testid, danger}]: two visible, the rest in "More"; on a
 * phone all of them go into one ⋯ action sheet. The <h1> is the object name
 * (tabindex -1, focused after navigation from the tree).
 * Calls ctx.setTitle(name) when ctx is given.
 */
export function objectHeader({ ctx, level, name, fact, actions = [], testid, levelLabel }) {
  const acts = actions.filter(Boolean);
  const mk = (a) => {
    if (a.href) return linkButton({ label: a.label, href: a.href, icon: a.icon, kind: a.kind, external: a.external, testid: a.testid });
    const b = button({ label: a.label, icon: a.icon, kind: a.kind, onClick: a.onClick, disabled: a.disabled, title: a.title, testid: a.testid });
    // `busy`: the page's request for this action is still running (a rebuilt
    // header must not offer it again); it keeps focus, a click does nothing.
    if (a.busy) { b.setAttribute('aria-busy', 'true'); b.setAttribute('aria-disabled', 'true'); }
    return b;
  };
  const visible = acts.slice(0, 2).map(mk);
  const rest = acts.slice(2);
  const more = rest.length ? menuButton({ label: t('common.more'), icon: 'chevron-down', iconAfter: true, items: rest.map(toItem) }) : null;
  const phoneMore = acts.length ? button({
    label: t('common.actions_for', { name }), icon: 'more', kind: 'ghost', iconOnly: true,
    onClick: () => actionSheet({ title: name, items: acts.map(toItem) }),
  }) : null;
  if (phoneMore) phoneMore.classList.add('oh-phone');
  const el = h('header.objhead', { 'data-testid': testid },
    level ? lamp(level, levelLabel) : null,
    h('h1', { tabIndex: -1 }, name),
    fact ? h('span.fact', fact) : null,
    h('span.spacer'),
    acts.length ? h('div.oh-actions', visible, more) : null,
    phoneMore);
  if (ctx && ctx.setTitle) ctx.setTitle(name);
  /** The header is built once: pages swap the lamp and the fact in place. */
  el.setLevel = (lv, lbl) => {
    const old = el.querySelector(':scope > .dot');
    if (!lv || (old && old.classList.contains(lv) && old.getAttribute('aria-label') === (lbl || null))) return;
    const dot = lamp(lv, lbl);
    if (old) old.replaceWith(dot); else el.prepend(dot);
  };
  el.setFact = (text) => {
    let f = el.querySelector(':scope > .fact');
    if (!text) { if (f) f.remove(); return; }
    if (!f) { f = h('span.fact'); el.querySelector(':scope > h1').after(f); }
    if (f.textContent !== text) f.textContent = text;
  };
  /** A non-button control in the header (e.g. the Wi-Fi switch), right after the spacer. */
  el.addControl = (node) => { el.querySelector(':scope > .spacer').after(node); return node; };
  return el;
}

function toItem(a) {
  return {
    label: a.label, danger: a.kind === 'danger' || a.danger, disabled: a.disabled || a.busy, title: a.title, testid: a.testid,
    onSelect: a.href ? () => { if (a.external) window.open(a.href, '_blank', 'noopener'); else location.hash = a.href; } : a.onClick,
  };
}

/**
 * The tab strip: tabs({ctx, items: [{id, label, href, dot, testid}], active}).
 * Returns null for fewer than two items. Tabs are links to their own hash;
 * Left/Right/Home/End move and activate (focus stays on the tab). Calls
 * ctx.setTitle(undefined, label) for a non-first active tab (breadcrumbs).
 */
export function tabs({ ctx, items, active, label }) {
  if (!items || items.length < 2) return null;
  const list = h('nav.tabs', { role: 'tablist', 'aria-label': label || t('common.views') });
  const links = items.map((it) => {
    const on = it.id === active;
    return h('a.tab', {
      role: 'tab', href: it.href, 'aria-selected': String(on), tabIndex: on ? 0 : -1, 'data-tab': it.id,
      'data-testid': it.testid || `tab-${it.id}`, 'aria-current': on ? 'page' : null,
    }, h('span', it.label), it.dot ? lamp(it.dot, it.dotLabel) : null);
  });
  list.append(...links);
  // Click or Enter follows the tab's href: the page is rebuilt, focus lands on the new tab.
  list.addEventListener('click', (ev) => {
    const a = ev.target.closest('a.tab');
    if (a && a.getAttribute('aria-selected') !== 'true' && !ev.defaultPrevented && !ev.metaKey && !ev.ctrlKey && !ev.shiftKey) nav.focus = `.tabs [data-tab="${CSS.escape(a.dataset.tab)}"]`;
  });
  list.addEventListener('keydown', (ev) => {
    const i = links.indexOf(document.activeElement);
    if (i < 0) return;
    let j = -1;
    if (ev.key === 'ArrowRight') j = (i + 1) % links.length;
    else if (ev.key === 'ArrowLeft') j = (i - 1 + links.length) % links.length;
    else if (ev.key === 'Home') j = 0;
    else if (ev.key === 'End') j = links.length - 1;
    if (j < 0) return;
    ev.preventDefault();
    nav.focus = `.tabs [data-tab="${CSS.escape(items[j].id)}"]`;
    location.hash = items[j].href;
  });
  const idx = items.findIndex((it) => it.id === active);
  if (ctx && ctx.setTitle && idx > 0) ctx.setTitle(undefined, items[idx].label);
  return list;
}

/**
 * The usual object page: header + tabs + a content container (returned).
 * objectPage(main, {ctx, level, name, fact, actions, tabs, active, testid}).
 */
export function objectPage(main, { ctx, level, levelLabel, name, fact, actions, tabs: items, active, testid }) {
  const content = h('div.content');
  main.append(...[objectHeader({ ctx, level, levelLabel, name, fact, actions, testid }), tabs({ ctx, items, active }), content].filter(Boolean));
  return content;
}

// --- tables ---------------------------------------------------------------------------------

/**
 * table({columns, rows, key, href, actions, empty, testid, label, sort}) →
 * <table class="table"> with el.update(rows).
 *
 * columns: [{key, label, render(row) → node|string, value(row) (sort), num,
 *   mono, opt (hidden on tablet), status (top-right when stacked), primary
 *   (default: the first column), sortable, sr (header only for screen readers),
 *   meta: false (keep out of the stacked meta line) or meta(row) → text|null
 *   (its words in the meta line, for bare numbers that need their label),
 *   stLabel (a status shown with its column label when rows stack)}].
 * key(row) → stable row id (focus is restored by it after update).
 * href(row) → '#/…' makes the row clickable; the primary cell gets a real <a>.
 * actions(row) → a node (e.g. one button.small) or an array of menu items
 *   [{label, onSelect, danger, disabled, title}] shown in a ⋯ menu named
 *   actionsLabel(row) (default "Actions for {name}").
 * Under 640 px (and on phones) rows stack: name + status on line 1, the other
 * cells joined by " · " on line 2, the action at the end.
 * An inline row action (one button) that is still running stays busy across
 * redraws: polls rebuild the rows, never a second click on the same row.
 */
export function table({ columns, rows = [], key, href, actions, actionsLabel, empty: emptyText, testid, label, sort }) {
  const cols = columns.map((c, i) => ({ ...c, primary: c.primary ?? i === 0 }));
  let sortState = sort ? { ...sort } : null;
  const pending = new Set();
  const pendingSw = new Map();
  // Explicit roles: WebKit drops table semantics once rows are restyled as grids (phones).
  const el = h('table.table', { role: 'table', 'data-testid': testid, 'aria-label': label });
  const thead = h('thead', { role: 'rowgroup' });
  const tbody = h('tbody', { role: 'rowgroup' });
  el.append(thead, tbody);
  const cellCls = (c) => [c.num ? 'num' : '', c.mono ? 'mono' : '', c.opt ? 'opt' : '', c.status ? 'st' : '', c.primary ? 'pri' : '', c.cls || ''].filter(Boolean).join(' ');
  const drawHead = () => {
    thead.replaceChildren(h('tr', { role: 'row' }, cols.map((c) => {
      const s = sortState && sortState.key === c.key ? sortState.dir : null;
      const th = h('th', { role: 'columnheader', class: cellCls({ ...c, mono: false }), scope: 'col', 'aria-sort': s ? (s === 'asc' ? 'ascending' : 'descending') : null },
        c.sortable ? h('button.sort', { type: 'button', onclick: () => { sortState = { key: c.key, dir: s === 'asc' ? 'desc' : 'asc' }; drawHead(); drawBody(); } },
          c.label, icon(s === 'desc' ? 'chevron-down' : 'chevron-up', s ? 'on' : '')) : (c.sr ? sr(c.label) : c.label));
      return th;
    }), actions ? h('th.actions', { role: 'columnheader', scope: 'col' }, sr(t('common.actions'))) : null));
  };
  const cellContent = (c, row) => {
    const v = c.render ? c.render(row) : row[c.key];
    return v === null || v === undefined || v === '' ? '—' : v;
  };
  const drawBody = () => {
    const focusKey = document.activeElement && tbody.contains(document.activeElement)
      ? [document.activeElement.closest('tr')?.dataset.key, document.activeElement.dataset.testid] : null;
    const focusIdx = focusKey ? [...tbody.children].indexOf(document.activeElement.closest('tr')) : -1;
    let list = [...rows];
    if (sortState) {
      const c = cols.find((x) => x.key === sortState.key);
      const val = (r) => (c && c.value ? c.value(r) : r[sortState.key]);
      list.sort((a, b) => {
        const va = val(a), vb = val(b);
        const r = typeof va === 'number' && typeof vb === 'number' ? va - vb : String(va ?? '').localeCompare(String(vb ?? ''), currentLang());
        return sortState.dir === 'desc' ? -r : r;
      });
    }
    if (!list.length) {
      tbody.replaceChildren(h('tr.empty-row', { role: 'row' }, h('td', { role: 'cell', colspan: cols.length + (actions ? 1 : 0) }, emptyText || t('common.none'))));
      if (focusKey) focusAfterTable();
      return;
    }
    tbody.replaceChildren(...list.map((row) => {
      const link = href ? href(row) : null;
      const tr = h('tr', { role: 'row', 'data-key': key ? key(row) : null, 'data-href': link });
      const metaParts = [];
      for (const c of cols) {
        const v = cellContent(c, row);
        const td = h('td', { role: 'cell', class: cellCls(c), 'data-label': c.label });
        // "● Shared folders: Yes" when rows stack (the column header is gone there).
        if (c.status && c.stLabel && v instanceof Element && v.classList.contains('status')) v.insertBefore(h('span.st-label', `${c.label}:`), v.children[1] || null);
        if (c.primary && link) td.append(h('a.row-link', { href: link }, v));
        else td.append(v);
        // A name cut with an ellipsis (tablet) can still be read in full.
        if (c.primary) td.title = td.textContent.trim();
        tr.append(td);
        if (!c.primary && !c.status && c.meta !== false) {
          const txt = typeof c.meta === 'function' ? c.meta(row) : td.textContent.trim();
          if (txt && txt !== '—') metaParts.push(txt);
        }
      }
      if (actions) {
        const a = actions(row);
        let ctl = null;
        if (Array.isArray(a) && a.length) {
          ctl = menuButton({ label: actionsLabel ? actionsLabel(row) : t('common.actions_for', { name: rowName(cols, row) }), icon: 'more', iconOnly: true, items: a });
        } else if (a instanceof Node) ctl = a;
        if (ctl instanceof HTMLButtonElement && key && pending.has(key(row))) {
          ctl.setAttribute('aria-disabled', 'true');
          ctl.setAttribute('aria-busy', 'true');
        }
        tr.append(h('td.actions', { role: 'cell' }, ctl));
      }
      // The stacked meta line (phones) is what screen readers get there too: the cells
      // it repeats are display:none at that width, so it must not be aria-hidden.
      tr.append(h('td.meta', { role: 'cell' }, metaParts.join(' · ')));
      return tr;
    }));
    // A switch whose change is still running comes back as the user set it, busy.
    for (const [id, want] of pendingSw) {
      const [k, tid] = id.split('\u0000');
      const inp = tbody.querySelector(`tr[data-key="${CSS.escape(k)}"] input[data-testid="${CSS.escape(tid)}"]`);
      if (!inp) continue;
      inp.checked = want;
      inp.setAttribute('aria-disabled', 'true');
      inp.setAttribute('aria-busy', 'true');
    }
    if (focusKey && focusKey[0]) {
      // The same control again; else the row's action (Connect became
      // Disconnect, Mount became Unmount) or its first control; a row that
      // went away hands focus to the row now in its place (or the last row).
      const rowCtl = (tr) => tr && (tr.querySelector('td.actions button, td.actions a[href]') || tr.querySelector('a[href], button, input'));
      let tr = tbody.querySelector(`tr[data-key="${CSS.escape(focusKey[0])}"]`);
      let target = tr && focusKey[1] ? tr.querySelector(`[data-testid="${CSS.escape(focusKey[1])}"]`) : null;
      if (!target) target = rowCtl(tr);
      if (!tr) {
        const rowsNow = tbody.querySelectorAll('tr[data-key]');
        tr = rowsNow.length ? rowsNow[Math.min(Math.max(focusIdx, 0), rowsNow.length - 1)] : null;
        target = rowCtl(tr);
      }
      if (target) target.focus({ preventScroll: true });
      else focusAfterTable();
    }
  };
  /** The table's rows are gone: focus its panel heading (made focusable for this), else the page H1. */
  const focusAfterTable = () => {
    const hd = el.closest('.panel') && el.closest('.panel').querySelector('h2');
    if (hd) { if (!hd.hasAttribute('tabindex')) hd.tabIndex = -1; hd.focus({ preventScroll: true }); return; }
    const h1 = document.querySelector('#main h1');
    if (h1) h1.focus({ preventScroll: true });
  };
  // A row's inline action started: keep that row's action busy until it ends.
  tbody.addEventListener('click', (ev) => {
    const b = ev.target.closest('td.actions > button');
    const run = b && busyRuns.get(b);
    const k = run && b.closest('tr').dataset.key;
    if (!k || pending.has(k)) return;
    pending.add(k);
    run.finally(() => { pending.delete(k); if (el.isConnected) drawBody(); });
  });
  // The same for switches in a row (firewall openings): keyed by row and data-testid.
  tbody.addEventListener('change', (ev) => {
    const inp = ev.target.closest('input[role=switch]');
    const run = inp && busyRuns.get(inp);
    const k = run && inp.dataset.testid && inp.closest('tr') && inp.closest('tr').dataset.key;
    if (!k) return;
    const id = `${k}\u0000${inp.dataset.testid}`;
    pendingSw.set(id, inp.checked);
    run.finally(() => { pendingSw.delete(id); if (el.isConnected) drawBody(); });
  });
  tbody.addEventListener('click', (ev) => {
    const tr = ev.target.closest('tr[data-href]');
    if (!tr || ev.target.closest('a, button, input, select, label, summary')) return;
    if (window.getSelection && String(window.getSelection()).length) return;
    location.hash = tr.dataset.href;
  });
  el.update = (next) => { rows = next || []; drawBody(); };
  drawHead();
  drawBody();
  return el;
}

function rowName(cols, row) {
  const c = cols.find((x) => x.primary);
  if (!c) return '';
  const v = c.render ? c.render(row) : row[c.key];
  return v instanceof Node ? v.textContent : String(v ?? '');
}

// --- menus and action sheets ----------------------------------------------------------------

const openMenus = new Set();

/**
 * Remembers where focus should go back to. Polls may rebuild the opener while
 * a menu or dialog is open, so besides the element keep what finds its
 * successor: its data-testid or aria-label, inside the same row (data-key).
 */
function focusRef(el) {
  if (!el || !(el instanceof HTMLElement) || el === document.body) return null;
  const row = el.closest('[data-key]');
  return { el, testid: el.dataset.testid || null, label: el.getAttribute('aria-label'), key: row ? row.dataset.key : null };
}

/** Focuses the opener, else its rebuilt twin, else the page's H1 (never <body>). */
function refocus(ref) {
  if (!ref) return;
  if (ref.el.isConnected) { ref.el.focus({ preventScroll: true }); return; }
  const scopes = ref.key ? [...document.querySelectorAll(`[data-key="${CSS.escape(ref.key)}"]`)] : [document];
  let next = null;
  for (const sc of scopes) {
    next = (ref.testid && sc.querySelector(`[data-testid="${CSS.escape(ref.testid)}"]`))
      || (ref.label && sc.querySelector(`[aria-label="${CSS.escape(ref.label)}"]`)) || null;
    // A twin still busy cannot take focus: its row's first control can.
    if (next && next.disabled) next = sc === document ? null : sc.querySelector('a[href], button:not(:disabled)');
    if (next) break;
  }
  if (!next) next = document.querySelector('#main h1');
  if (next) next.focus({ preventScroll: true });
}

/** Closes every open popover menu (the shell calls it on route change). */
export function closeMenus() { for (const m of [...openMenus]) m.close(false); }

/**
 * A button that opens a menu: menuButton({label, icon, iconOnly, iconAfter,
 * items, testid, kind}). On a phone the menu is an action sheet. Items:
 * [{label, onSelect, danger, disabled, title, testid} | {separator: true}].
 */
export function menuButton({ label, icon: ic = 'more', iconOnly = false, iconAfter = false, items, testid, kind = 'ghost', small = !iconOnly }) {
  const btn = h('button', {
    type: 'button', class: ['btn', kind, small ? 'small' : '', iconOnly ? 'icon-only row-menu' : ''].filter(Boolean).join(' '),
    'aria-haspopup': 'menu', 'aria-expanded': 'false', 'aria-label': iconOnly ? label : null, 'data-testid': testid,
  }, iconAfter ? null : icon(ic), iconOnly ? null : h('span.label', label), iconAfter ? icon(ic, 'trail') : null);
  btn.addEventListener('click', () => {
    const list = typeof items === 'function' ? items() : items;
    if (isPhone()) actionSheet({ title: iconOnly ? label : '', items: list, opener: btn });
    else openMenu(btn, list);
  });
  return btn;
}

/**
 * A menu or sheet item that cannot run now: still focusable (aria-disabled, so
 * the keyboard can reach it and hear why), a click does nothing, and the
 * reason (`title`) is visible text under the label, tied by aria-describedby.
 */
function itemButton(it, base, onPick) {
  const off = Boolean(it.disabled);
  const whyId = off && it.title ? uid('why') : null;
  const b = h('button', {
    ...base, type: 'button', class: it.danger ? 'danger' : null, 'aria-disabled': off ? 'true' : null,
    title: off ? null : it.title, 'data-testid': it.testid, 'aria-describedby': whyId,
  }, it.icon ? icon(it.icon) : null,
  whyId ? h('span.item-text', h('span', it.label), h('span.item-why', { id: whyId }, it.title)) : h('span', it.label));
  b.addEventListener('click', (ev) => { if (off) { ev.preventDefault(); return; } onPick(); });
  return b;
}

/** Opens a popover menu under `anchor`. Escape, Tab, a click outside or a route change close it. */
export function openMenu(anchor, items) {
  closeMenus();
  // tabIndex -1: the menu itself takes focus when it has no item to focus, so
  // Escape (handled on the menu) still closes it and focus goes back.
  const menu = h('div.menu.glass.dense', { role: 'menu', tabIndex: -1 });
  const back = focusRef(anchor);
  const btns = [];
  for (const it of items.filter(Boolean)) {
    if (it.separator) { menu.append(h('div.sep', { role: 'separator' })); continue; }
    const b = itemButton(it, { role: 'menuitem', tabIndex: -1 }, () => {
      entry.close(true);
      if (it.onSelect) Promise.resolve().then(() => it.onSelect()).catch(fail);
    });
    btns.push(b);
    menu.append(b);
  }
  document.body.append(menu);
  const r = anchor.getBoundingClientRect();
  const mw = menu.offsetWidth, mh = menu.offsetHeight;
  let left = Math.min(window.innerWidth - mw - 8, Math.max(8, r.right - mw));
  let top = r.bottom + 4;
  if (top + mh > window.innerHeight - 8) top = Math.max(8, r.top - mh - 4);
  menu.style.left = `${left}px`;
  menu.style.top = `${top}px`;
  anchor.setAttribute('aria-expanded', 'true');
  // Unavailable items stay in the arrow-key cycle (their reason is read there); the first available one gets focus.
  const onKey = (ev) => {
    const list = btns;
    const i = list.indexOf(document.activeElement);
    if (ev.key === 'Escape' || ev.key === 'Tab') { ev.preventDefault(); entry.close(true); }
    else if (ev.key === 'ArrowDown') { ev.preventDefault(); list[(i + 1) % list.length]?.focus(); } else if (ev.key === 'ArrowUp') { ev.preventDefault(); list[(i - 1 + list.length) % list.length]?.focus(); } else if (ev.key === 'Home') { ev.preventDefault(); list[0]?.focus(); } else if (ev.key === 'End') { ev.preventDefault(); list[list.length - 1]?.focus(); }
  };
  const onDown = (ev) => { if (!menu.contains(ev.target) && !anchor.contains(ev.target)) entry.close(false); };
  const onScroll = (ev) => { if (!menu.contains(ev.target)) entry.close(false); };
  const entry = {
    close(refocusAnchor) {
      if (!openMenus.has(entry)) return;
      openMenus.delete(entry);
      anchor.setAttribute('aria-expanded', 'false');
      document.removeEventListener('pointerdown', onDown, true);
      window.removeEventListener('scroll', onScroll, true);
      window.removeEventListener('resize', onResize);
      menu.classList.add('leaving');
      afterAnimation(menu, () => menu.remove(), 200);
      if (refocusAnchor) refocus(back);
    },
  };
  const onResize = () => entry.close(false);
  openMenus.add(entry);
  menu.addEventListener('keydown', onKey);
  document.addEventListener('pointerdown', onDown, true);
  window.addEventListener('scroll', onScroll, true);
  window.addEventListener('resize', onResize);
  (btns.find((b) => b.getAttribute('aria-disabled') !== 'true') || btns[0] || menu).focus();
  return entry;
}

/**
 * An action sheet (phone): actionSheet({title, items}) — bottom sheet, 52 px
 * items, destructive ones in red text, Cancel last. Resolves with the picked
 * item (its onSelect already called) or null.
 */
export function actionSheet({ title, items, opener }) {
  return new Promise((resolve) => {
    const list = items.filter((it) => it && !it.separator);
    let picked = null;
    const d = openDialog({
      cls: 'sheet', title, opener,
      build: (close) => h('div.sheet-items', list.map((it) => itemButton(it, {}, () => { picked = it; close(it); })),
        h('button.cancel', { type: 'button', onclick: () => close(null) }, t('common.cancel'))),
      onClosed: () => {
        if (picked && picked.onSelect) Promise.resolve().then(() => picked.onSelect()).catch(fail);
        resolve(picked);
      },
    });
    return d;
  });
}

// --- dialogs --------------------------------------------------------------------------------

const openDialogs = new Set();

/** Closes every open dialog and sheet at once (session expiry). */
export function closeAllDialogs() { for (const d of [...openDialogs]) d.close(null, true); }

/** Low-level: a native <dialog> with the glass recipe, enter/exit animation and focus return. */
function openDialog({ cls = '', title, testid, build, onClosed, opener, labelId, initialFocus }) {
  const back = focusRef(opener || document.activeElement);
  const tid = labelId || uid('dlg');
  const dlg = h('dialog', { class: `dialog glass dense ${cls}`.trim(), 'aria-labelledby': title ? tid : null, 'data-testid': testid });
  let done = false;
  const entry = {
    el: dlg,
    close(value, now = false) {
      if (done) return;
      done = true;
      openDialogs.delete(entry);
      const finish = () => {
        if (dlg.open) dlg.close();
        dlg.remove();
        refocus(back);
        if (onClosed) onClosed(value);
      };
      if (now) finish();
      else { dlg.classList.add('closing'); afterAnimation(dlg, finish, 260); }
    },
  };
  const close = (v) => entry.close(v);
  if (title) dlg.append(h('h2', { id: tid }, title));
  dlg.append(build(close));
  dlg.addEventListener('cancel', (ev) => { ev.preventDefault(); close(null); });
  dlg.addEventListener('click', (ev) => {
    if (ev.target !== dlg) return;
    const r = dlg.getBoundingClientRect();
    if (ev.clientX < r.left || ev.clientX > r.right || ev.clientY < r.top || ev.clientY > r.bottom) close(null);
  });
  document.body.append(dlg);
  openDialogs.add(entry);
  dlg.showModal();
  buildLens(dlg, 'lg-dialog', 18);
  const first = initialFocus ? initialFocus(dlg) : dlg.querySelector('input:not([type=hidden]):not([disabled]), select, textarea, .sheet-items button:not([aria-disabled="true"])');
  if (first) first.focus();
  return entry;
}

/**
 * A modal dialog: dialog({title, body, buttons, testid, wide}). buttons =
 * [{label, kind: 'primary'|'danger'|'ghost', value, onClick, testid}] in
 * order Cancel first, action last. onClick may be async (the button is
 * busy meanwhile); a falsy result keeps the dialog open (validation), true
 * closes with the button's value, anything else closes with that result.
 * Enter in a text field presses the action only when it is `primary`; a
 * `danger` dialog ignores Enter. Escape / backdrop resolve null.
 */
export function dialog({ title, body, buttons = [], testid, wide = false }) {
  return new Promise((resolve) => {
    openDialog({
      cls: wide ? 'wide' : '', title, testid,
      onClosed: resolve,
      initialFocus: (dlg) => dlg.querySelector('input:not([type=hidden]):not([disabled]), select, textarea')
        || (buttons.some((b) => b.kind === 'danger') ? dlg.querySelector('.dialog-buttons button') : dlg.querySelector('.dialog-buttons button:last-child')),
      build: (close) => {
        const btns = buttons.map((b) => button({
          label: b.label, kind: b.kind || '', testid: b.testid, icon: b.icon, disabled: b.disabled,
          onClick: async () => {
            if (!b.onClick) { close(b.value ?? null); return; }
            const r = await b.onClick();
            if (r) close(r === true ? (b.value ?? true) : r);
          },
        }));
        const wrap = h('div.dialog-content', h('div.dialog-body', body), h('div.dialog-buttons', btns));
        wrap.addEventListener('keydown', (ev) => {
          if (ev.key !== 'Enter' || !(ev.target instanceof HTMLInputElement) || ['checkbox', 'radio', 'button'].includes(ev.target.type)) return;
          ev.preventDefault();
          const last = buttons[buttons.length - 1];
          if (last && last.kind === 'primary' && !btns[btns.length - 1].disabled) btns[btns.length - 1].click();
        });
        return wrap;
      },
    });
  });
}

/**
 * Confirmation: confirmDialog({title, text, ok, danger, extra, testid,
 * typeToConfirm}) → true/false. `ok` names the action ("Shut down server").
 * With typeToConfirm the action stays disabled until that text is typed.
 */
export async function confirmDialog({ title, text, ok, danger = false, extra, testid, typeToConfirm }) {
  let input = null;
  let okBtn = null;
  if (typeToConfirm) {
    input = h('input', { autocomplete: 'off', spellcheck: 'false', autocapitalize: 'none', 'data-testid': 'type-to-confirm' });
    input.addEventListener('input', () => { if (okBtn) okBtn.disabled = input.value.trim() !== typeToConfirm; });
  }
  const body = h('div.stack', text ? h('p', text) : null, extra || null,
    input ? field({ label: t('common.type_to_confirm', { text: typeToConfirm }), control: input }) : null);
  const p = dialog({
    title, testid, body,
    buttons: [
      { label: t('common.cancel'), kind: '', value: false },
      { label: ok, kind: danger ? 'danger' : 'primary', value: true, testid: 'confirm', disabled: Boolean(typeToConfirm) },
    ],
  });
  if (typeToConfirm) {
    const dlg = [...openDialogs].pop();
    okBtn = dlg && dlg.el.querySelector('[data-testid="confirm"]');
  }
  return (await p) === true;
}

/**
 * A form in a dialog (a bottom sheet on phones):
 * formDialog({title, intro, fields, submit: {label, kind, testid}, testid, wide, onSubmit}).
 * fields: [{name, label, type ('text'|'password'|'number'|'select'|'checkbox'|'textarea'),
 *   value, hint, placeholder, autocomplete, required, options, validate(value, values) → error text|'',
 *   testid, attrs, show(values) → false hides the field and leaves it unchecked}].
 * onSubmit(values, {setError(name, text), formError(text)}) may be async; return false (or throw) to keep it open.
 * Resolves with onSubmit's result (or the values when it returns undefined/true), or null when cancelled.
 */
export function formDialog({ title, intro, fields, submit, testid, wide, onSubmit }) {
  const wraps = {};
  const controls = {};
  const formErr = h('div.alert.bad', { hidden: true, role: 'alert' });
  const nodes = fields.map((f) => {
    let c;
    if (f.type === 'select') c = select({ options: f.options || [], value: f.value, testid: f.testid });
    else if (f.type === 'textarea') c = h('textarea', { placeholder: f.placeholder, 'data-testid': f.testid, ...(f.attrs || {}) }, f.value || '');
    else if (f.type === 'checkbox') {
      c = h('input', { type: 'checkbox', checked: f.value, 'data-testid': f.testid, ...(f.attrs || {}) });
      const id = uid('cb');
      c.id = id;
      controls[f.name] = c;
      return h('div.field.check', c, h('label', { for: id }, f.label), f.hint ? h('div.field-hint', f.hint) : null);
    } else {
      c = h('input', {
        type: f.type || 'text', value: f.value ?? '', placeholder: f.placeholder, autocomplete: f.autocomplete || 'off',
        required: f.required, spellcheck: 'false', autocapitalize: 'none', 'data-testid': f.testid, ...(f.attrs || {}),
      });
    }
    controls[f.name] = c;
    const w = field({ label: f.label, control: c, hint: f.hint });
    wraps[f.name] = w;
    return w;
  });
  const shown = (f, v) => !f.show || f.show(v);
  const values = () => Object.fromEntries(fields.map((f) => [f.name, f.type === 'checkbox' ? controls[f.name].checked : controls[f.name].value]));
  const sync = () => { const v = values(); for (const f of fields) if (f.show) wraps[f.name].hidden = !shown(f, v); };
  if (fields.some((f) => f.show)) {
    sync();
    for (const c of Object.values(controls)) c.addEventListener('change', sync);
  }
  return dialog({
    title, testid, wide,
    body: h('div.stack.form', intro ? h('p', intro) : null, nodes, formErr),
    buttons: [
      { label: t('common.cancel'), value: null },
      {
        label: submit.label, kind: submit.kind || 'primary', testid: submit.testid || 'confirm',
        onClick: async () => {
          for (const w of Object.values(wraps)) w.setError('');
          formErr.hidden = true;
          const v = values();
          for (const f of fields) {
            if (!shown(f, v)) continue;
            const val = v[f.name];
            const msg = (f.required && (val === '' || val === undefined) ? t('common.required') : '') || (f.validate ? f.validate(val, v) : '');
            if (msg) { wraps[f.name].setError(msg); return false; }
          }
          if (!onSubmit) return v;
          let bad = false;
          const api = {
            setError: (name, text) => { bad = true; if (wraps[name]) wraps[name].setError(text); },
            formError: (text) => { bad = true; formErr.textContent = text; formErr.hidden = false; },
          };
          try {
            const r = await onSubmit(v, api);
            if (bad || r === false) return false;
            return r === undefined || r === true ? v : r;
          } catch (e) {
            if (e instanceof ApiError && e.status === 401) return false;
            api.formError(errText(e));
            return false;
          }
        },
      },
    ],
  });
}

/** Asks for the administrator's own password (DIST-018 re-authentication). Resolves the password or null. */
export async function askAdminPassword(intro) {
  const r = await formDialog({
    title: t('users.confirm_title'), intro,
    fields: [{ name: 'pw', label: t('users.your_password'), type: 'password', autocomplete: 'current-password', testid: 'admin-password', validate: (v) => (v ? '' : t('users.password_required')) }],
    submit: { label: t('common.continue'), kind: 'primary', testid: 'confirm' },
  });
  return r ? r.pw : null;
}

// --- toasts ---------------------------------------------------------------------------------

/**
 * toast(text, kind = 'info'|'ok'|'bad', {ms}). ok/info leave after 5 s
 * (paused while hovered or focused); bad stays until closed and is also read
 * out through the assertive #alerts region. At most three are shown.
 */
export function toast(text, kind = 'info', { ms = 5000 } = {}) {
  const box = document.getElementById('toasts');
  if (!box) return;
  const lv = kind === 'bad' ? 'bad' : kind === 'ok' ? 'ok' : 'off';
  let timer = 0;
  let left = ms;
  let started = 0;
  const el = h(`div.toast.glass.dense.${kind}`, lamp(lv), h('span.toast-text', text));
  const remove = () => {
    if (el.classList.contains('leaving')) return;
    clearTimeout(timer);
    el.classList.add('leaving');
    afterAnimation(el, () => el.remove(), 200);
  };
  el.append(button({ label: t('common.close'), icon: 'x', kind: 'ghost', iconOnly: true, small: true, onClick: remove }));
  const run = () => { if (kind === 'bad') return; started = Date.now(); timer = setTimeout(remove, left); };
  const pause = () => { if (kind === 'bad') return; clearTimeout(timer); left = Math.max(1000, left - (Date.now() - started)); };
  el.addEventListener('pointerenter', pause);
  el.addEventListener('pointerleave', run);
  el.addEventListener('focusin', pause);
  el.addEventListener('focusout', run);
  box.append(el);
  const all = [...box.querySelectorAll('.toast:not(.leaving)')];
  for (const old of all.slice(0, Math.max(0, all.length - 3))) old.remove();
  if (kind === 'bad') {
    const a = document.getElementById('alerts');
    if (a) { a.textContent = ''; setTimeout(() => { a.textContent = text; }, 50); }
  }
  run();
  return el;
}

// --- task log -------------------------------------------------------------------------------

const TASK_KEY = 'tasks';
const TASK_LABELS = [
  [/\/system\/update\/check/, 'task.update_check'],
  [/\/system\/update\/download/, 'task.update_download'],
  [/\/system\/update\/apply/, 'task.update_apply'],
  [/\/system\/update\/rollback/, 'task.update_rollback'],
  [/\/system\/update/, 'task.update_settings'],
  [/\/storage\/pools\/[^/]+\/replace/, 'task.pool_replace'],
  [/\/storage\/pools/, 'task.pool_create'],
  [/\/disks\/[^/]+\/mount/, 'task.disk_mount'],
  [/\/disks\/[^/]+\/unmount/, 'task.disk_unmount'],
  [/\/network\/connections\/[^/]+\/up/, 'task.net_up'],
  [/\/network\/connections\/[^/]+\/down/, 'task.net_down'],
  [/\/network/, 'task.network'],
  [/\/firewall/, 'task.firewall'],
  [/\/services\/[^/]+\/restart/, 'task.service_restart'],
  [/\/users/, 'task.users'],
  [/\/sharing/, 'task.sharing'],
  [/\/ssh/, 'task.ssh'],
  [/\/power/, 'task.power'],
  [/\/notices/, 'task.notice_read'],
];
let taskList = [];
try { taskList = JSON.parse(sessionStorage.getItem(TASK_KEY) || '[]').filter((x) => x && x.id); } catch { taskList = []; }
// A reload ends whatever was running in this browser: those rows cannot finish any more.
for (const x of taskList) if (x.state === 'running' && !x.synthetic) Object.assign(x, { state: 'failed', error: t('task.interrupted'), end: x.end || Date.now() });
const taskSubs = new Set();
const taskCtx = { node: '', user: '' };
let taskSeq = 0;

function saveTasks() {
  taskList.sort((a, b) => b.start - a.start);
  taskList.length = Math.min(taskList.length, 50);
  try { sessionStorage.setItem(TASK_KEY, JSON.stringify(taskList.filter((x) => !x.synthetic))); } catch { /* full or blocked */ }
  for (const fn of [...taskSubs]) { try { fn(taskList); } catch (e) { console.error(e); } }
}

/** The localized description of a task (its own label, else worded from the API path). */
export function taskLabel(x) {
  if (x.label) return x.label;
  const hit = TASK_LABELS.find(([re]) => re.test(x.path || ''));
  return hit ? t(hit[1]) : `${x.method || ''} ${x.path || ''}`.trim();
}

/**
 * The task log of the dock (this browser's tasks; sessionStorage, last 50).
 * Every mutating API call is logged by itself (pass {label} to post/put/del
 * to word it). For work that is not one API call:
 *   const id = tasks.start({label}); tasks.update(id, {progress: .42});
 *   tasks.finish(id) / tasks.finish(id, {error: 'text'}).
 */
export const tasks = {
  /** Sets the Node and User columns for new tasks (the shell does it). */
  setContext(c) { Object.assign(taskCtx, c); },
  start({ label, method = '', path = '', id } = {}) {
    const tid = id || `ui-${Date.now()}-${++taskSeq}`;
    taskList.unshift({ id: tid, label, method, path, state: 'running', start: Date.now(), node: taskCtx.node, user: taskCtx.user });
    saveTasks();
    return tid;
  },
  update(id, patch) {
    const x = taskList.find((y) => y.id === id);
    if (!x) return;
    Object.assign(x, patch);
    saveTasks();
  },
  finish(id, { error, status, code } = {}) {
    const x = taskList.find((y) => y.id === id);
    if (!x) return;
    Object.assign(x, { state: error ? 'failed' : 'ok', error: error || '', end: Date.now(), status, code, progress: undefined });
    saveTasks();
  },
  /**
   * A synthetic row kept in sync with server state (update agent, pool rebuild):
   * upsert(id, {label, progress}) while running, upsert(id, null) when it is over
   * (upsert(id, null, {error}) when the server says it failed).
   */
  upsert(id, fields, { error } = {}) {
    const x = taskList.find((y) => y.id === id);
    if (fields) {
      if (x) Object.assign(x, fields, { state: 'running' });
      else taskList.unshift({ id, synthetic: true, state: 'running', start: Date.now(), node: taskCtx.node, user: '', ...fields });
    } else if (x && x.state === 'running') Object.assign(x, { state: error ? 'failed' : 'ok', error: error || '', end: Date.now(), progress: undefined });
    else return;
    saveTasks();
  },
  list() { return taskList; },
  running() { return taskList.filter((x) => x.state === 'running').length; },
  subscribe(fn) { taskSubs.add(fn); return () => taskSubs.delete(fn); },
};

activity.addEventListener('task', (ev) => {
  const d = ev.detail;
  const x = taskList.find((y) => y.id === d.id);
  if (!x) {
    taskList.unshift({ id: d.id, label: d.label, method: d.method, path: d.path, state: d.state, start: d.at, node: taskCtx.node, user: taskCtx.user });
  } else {
    Object.assign(x, { state: d.state, end: d.end, status: d.status, code: d.code, error: d.state === 'failed' ? errText(d.error || new ApiError(d.status, d.code, d.message)) : '' });
  }
  saveTasks();
});
