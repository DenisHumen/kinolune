// SPDX-License-Identifier: MPL-2.0
// Buttons, switches, lists and fields. Every one works from the keyboard and keeps focus while it is busy.

import { h, uid } from './dom.js';
import { t } from './i18n.js';
import { icon, mark, said } from './icons.js';
import { fail, toast } from './toast.js';

/** The mark of a state in a box of its own, to swap in place; fine shows nothing. */
export const lamp = (level = 'unknown', label) => h(`span.dot.${level}`, label && level !== 'ok' ? { role: 'img', 'aria-label': label } : { 'aria-hidden': 'true' }, mark(level));

/** Mark and word: say('warn', t('disk.health.warning')). Never colour alone. */
export const say = (level, text, props = {}) => h(`span.say.${level}`, props, mark(level), h('span', text));

/** A name with the mark of its object, for a screen reader. */
export const spoken = (level) => (said(level) ? h('span.vh', `, ${said(level)}`) : null);

/** The small ring of work under way. */
export const spinner = (label) => h('span.spin', label ? { role: 'img', 'aria-label': label } : { 'aria-hidden': 'true' });

/** A small word in a frame: tag(t('disk.system')). */
export const tag = (text) => h('span.tag', text);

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
export const busyRuns = new WeakMap();

const look = (kind, small, iconOnly) => [iconOnly ? 'ico' : 'btn', kind === 'primary' ? 'main' : kind, small && !iconOnly ? 'small' : ''].filter(Boolean).join(' ');

/**
 * button({label, icon, kind: 'primary'|'danger'|'ghost', small, onClick, testid,
 *   disabled, title, ariaLabel, type, iconOnly}) → <button>. 'primary' is the one
 * white button of a page or a dialog. An async onClick
 * runs under busy(); errors from it go to fail() (a toast).
 */
export function button({ label, icon: ic, kind = '', small = false, onClick, testid, disabled, held, busyNow, title, ariaLabel, type = 'button', iconOnly = false, id, controls, expanded }) {
  const cls = look(kind, small, iconOnly);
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
    class: look(kind, small), href, 'data-testid': testid,
    target: external ? '_blank' : null, rel: external ? 'noopener noreferrer' : null,
  }, ic ? icon(ic) : null, h('span.label', label), external ? icon('external-link', 'trail') : null);
}

/**
 * A switch (checkbox role=switch). Name it with `labelledby` (id of visible
 * text) or `label` (vh text). onChange(checked) may be async; if it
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
  return h('span.switch', input);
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

/** A number after the name of a tab or of a filter: a screen reader says "Updates, 1", not "Updates1". */
export const tally = (n) => [h('i.vh', ', '), h('span', String(n))];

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
    if (text) { control.setAttribute('aria-invalid', 'true'); control.focus(); errEl.scrollIntoView({ block: 'nearest' }); } else control.removeAttribute('aria-invalid');
  };
  wrap.control = control;
  return wrap;
}

/** Copies text to the clipboard (with the textarea fallback) and confirms with a toast. */
export async function copyText(text) {
  try {
    await navigator.clipboard.writeText(text);
  } catch {
    const ta = h('textarea.vh', { readonly: true }, text);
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
