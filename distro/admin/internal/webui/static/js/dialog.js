// SPDX-License-Identifier: MPL-2.0
// Dialogs: one look, focus kept inside and given back, Esc closes.

import { ApiError } from './api.js';
import { button, field, select } from './controls.js';
import { afterAnimation, h, uid } from './dom.js';
import { t } from './i18n.js';
import { icon } from './icons.js';
import { focusRef, refocus } from './menu.js';
import { errText } from './words.js';

const openDialogs = new Set();

/** Closes every open dialog and sheet at once (session expiry). */
export function closeAllDialogs() { for (const d of [...openDialogs]) d.close(null, true); }

/** A native <dialog> that gives focus back. `grave`: a click beside it does not close it. */
export function openDialog({ cls = '', title, label, testid, build, onClosed, opener, labelId, initialFocus }) {
  const back = focusRef(opener || document.activeElement);
  const tid = labelId || uid('dlg');
  const dlg = h('dialog', { class: `win glass ${cls}`.trim(), 'aria-labelledby': title ? tid : null, 'aria-label': title ? null : label, 'data-testid': testid });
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
    if (ev.target !== dlg || dlg.classList.contains('grave')) return;
    const r = dlg.getBoundingClientRect();
    if (ev.clientX < r.left || ev.clientX > r.right || ev.clientY < r.top || ev.clientY > r.bottom) close(null);
  });
  document.body.append(dlg);
  openDialogs.add(entry);
  dlg.showModal();
  const first = initialFocus ? initialFocus(dlg) : dlg.querySelector('input:not([type=hidden]):not([disabled]), select, textarea');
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
      cls: [wide ? 'wide' : '', buttons.some((b) => b.kind === 'danger') ? 'grave' : ''].filter(Boolean).join(' '), title, testid,
      onClosed: resolve,
      initialFocus: (dlg) => dlg.querySelector('input:not([type=hidden]):not([disabled]), select, textarea')
        || (buttons.some((b) => b.kind === 'danger') ? dlg.querySelector('.barrow button') : dlg.querySelector('.barrow button:last-child')),
      build: (close) => {
        const btns = buttons.map((b) => button({
          label: b.label, kind: b.kind || '', testid: b.testid, icon: b.icon, disabled: b.disabled,
          onClick: async () => {
            if (!b.onClick) { close(b.value ?? null); return; }
            const r = await b.onClick();
            if (r) close(r === true ? (b.value ?? true) : r);
            else wrap.querySelector('.alert.bad:not([hidden]), .er:not(:empty)')?.scrollIntoView({ block: 'nearest' }); // in a long window on a phone
          },
        }));
        const wrap = h('div.dialog-content', h('div.dialog-body', body), h('div.barrow', btns));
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

/** Lines of what will happen: points([['clock', t('…')], …]). */
export const points = (list) => h('ul.points', list.filter(Boolean).map(([i, text]) => h('li', icon(i), h('span', text))));

/**
 * A question before something that stops others or loses data:
 * confirmDialog({title, text, points, ok, danger, extra, testid, typeToConfirm, password, run}).
 * `ok` names the action ("Shut down"), `points` say what happens ([[icon, text]]).
 * `danger`: no white button, Cancel has focus, a click beside does not close.
 * typeToConfirm: the action waits until this name is typed. password: it also
 * asks for the administrator's own password. run(password): does the work with
 * the dialog open; an error is shown in it, a wrong password at its field.
 * Resolves true (the password, when one was asked for) or false.
 */
export async function confirmDialog({ title, text, points: list, ok, danger = false, extra, testid, typeToConfirm, password = false, run }) {
  const name = typeToConfirm ? h('input', { autocomplete: 'off', spellcheck: 'false', autocapitalize: 'none', 'data-testid': 'type-to-confirm' }) : null;
  const pw = password ? h('input', { type: 'password', autocomplete: 'current-password', 'data-testid': 'admin-password' }) : null;
  const pwField = pw ? field({ label: t('users.your_password'), control: pw }) : null;
  const err = h('div.alert.bad', { hidden: true, role: 'alert' });
  const waits = Boolean(name || pw);
  const done = () => (pw ? pw.value : true);
  const body = h('div.stack', text ? h('p', text) : null, list ? points(list) : null, extra || null,
    name ? field({ label: t('common.type_to_confirm', { text: typeToConfirm }), control: name }) : null, pwField, err);
  body.addEventListener('input', () => {
    const okBtn = body.closest('dialog').querySelector('[data-testid="confirm"]');
    okBtn.disabled = (name && name.value.trim() !== typeToConfirm) || (pw && !pw.value);
  });
  const r = await dialog({
    title, testid, body,
    buttons: [
      { label: t('common.cancel'), value: false },
      {
        label: ok, kind: danger ? 'danger' : 'primary', testid: 'confirm', disabled: waits,
        onClick: async () => {
          if (!run) return done();
          err.hidden = true;
          if (pwField) pwField.setError('');
          try { await run(pw ? pw.value : undefined); } catch (e) {
            if (e instanceof ApiError && e.status === 401) return false;
            if (pwField && e.code === 'wrong_admin_password') { pwField.setError(errText(e)); return false; }
            err.textContent = errText(e);
            err.hidden = false;
            return false;
          }
          return done();
        },
      },
    ],
  });
  return r || false;
}

/**
 * A form in a dialog (a bottom sheet on phones):
 * formDialog({title, intro, fields, submit: {label, kind, testid}, testid, wide, onSubmit}).
 * fields: [{name, label, type ('text'|'password'|'number'|'select'|'checkbox'|'textarea'),
 *   value, hint, placeholder, autocomplete, required, options, validate(value, values) → error text|'',
 *   testid, attrs, show(values) → false hides the field and leaves it unchecked} or {node: an element of the caller}].
 * onSubmit(values, {setError(name, text), formError(text)}) may be async; return false (or throw) to keep it open.
 * Resolves with onSubmit's result (or the values when it returns undefined/true), or null when cancelled.
 */
export function formDialog({ title, intro, fields, submit, testid, wide, onSubmit }) {
  const wraps = {};
  const controls = {};
  const formErr = h('div.alert.bad', { hidden: true, role: 'alert' });
  const nodes = fields.map((f) => {
    if (f.node) return f.node;
    let c;
    if (f.type === 'select') c = select({ options: f.options || [], value: f.value, testid: f.testid });
    else if (f.type === 'textarea') c = h('textarea', { placeholder: f.placeholder, 'data-testid': f.testid, ...(f.attrs || {}) }, f.value || '');
    else if (f.type === 'checkbox') {
      c = h('input', { type: 'checkbox', checked: f.value, 'data-testid': f.testid, ...(f.attrs || {}) });
      controls[f.name] = c;
      return h('div.field.check', h('label', c, h('span', f.label)), f.hint ? h('div.field-hint', f.hint) : null);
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
  fields = fields.filter((f) => !f.node);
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
