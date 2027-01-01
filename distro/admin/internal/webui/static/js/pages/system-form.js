// SPDX-License-Identifier: MPL-2.0
// A window with fields of our own, for what formDialog cannot do: lines that change while somebody
// types, a third button. And saving where notices go, one change after another.

import { ApiError, get, put } from '../api.js';
import { store } from '../store.js';
import { dialog, errText, h, t } from '../ui.js';

/**
 * windowForm({ title, body, ok, kind, testid, also, onOk }) → true, the value of a button of `also`, or null.
 * onOk(tell) does the work; false or an error keeps the window open, tell(text) says why above the buttons.
 */
export function windowForm({ title, body, ok, kind = 'primary', testid, also = [], onOk }) {
  const err = h('div.alert.bad', { hidden: true, role: 'alert' });
  const tell = (text) => { err.textContent = text || ''; err.hidden = !text; };
  return dialog({
    title, testid, body: h('div.stack.form', body, err),
    buttons: [{ label: t('common.cancel'), value: null }, ...also, {
      label: ok, kind, testid: 'confirm',
      onClick: async () => {
        tell('');
        try { return (await onOk(tell)) !== false; } catch (e) {
          if (!(e instanceof ApiError && e.status === 401)) tell(errText(e));
          return false;
        }
      },
    }],
  });
}

let tail = Promise.resolve();
/** The settings go as a whole: each change waits for the one before it and starts from its answer. */
export function saveNotify(change, label = t('task.k.notify')) {
  const run = tail.catch(() => {}).then(async () => {
    const settings = structuredClone((await get('/api/v1/notify')).settings || {});
    change(settings);
    await put('/api/v1/notify', settings, { label });
    await store.refresh(['notify']);
  });
  tail = run;
  return run;
}
