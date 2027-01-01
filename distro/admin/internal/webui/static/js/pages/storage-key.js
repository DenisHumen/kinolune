// SPDX-License-Identifier: MPL-2.0
// The recovery key of an encrypted storage (DIST-063). The server tells it once: when the storage
// is made and when a new key is given. So it is shown, copied or saved, and its end is typed back.

import { post } from '../api.js';
import { hostname } from '../objects.js';
import { store } from '../store.js';
import { button, confirmDialog, copyButton, date, dialog, field, h, t, toast } from '../ui.js';
import { ask, call, enc, SLOW, titleOf, warnLine } from './storage-parts.js';

const keyPlate = (key) => h('p.st-key', { 'data-testid': 'pool-key' }, key.split('-').map((g) => h('span', g)));

function save(key, title) {
  const text = [t('pools.key_file', { name: title, host: hostname(), date: date(new Date()) }), '', key, '', t('pool.key_text'), ''].join('\r\n');
  const url = URL.createObjectURL(new Blob([text], { type: 'text/plain' }));
  const a = h('a', { href: url, download: 'kinolune-storage-key.txt' });
  document.body.append(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}

/** Shows the key until its last four letters are typed back, or the person leaves knowingly. */
export async function showKey(key, title) {
  const end = key.replace(/[^a-z0-9]/gi, '').slice(-4).toLowerCase();
  const input = h('input', { autocomplete: 'off', autocapitalize: 'none', spellcheck: 'false', maxlength: 9, 'data-testid': 'pool-key-end' });
  const last = field({ label: t('pool.key_type'), hint: t('pools.key_type_hint'), control: input });
  const sure = () => {
    const ok = input.value.replace(/[^a-z0-9]/gi, '').slice(-4).toLowerCase() === end;
    last.setError(ok ? '' : t('pools.key_type_wrong'));
    return ok;
  };
  for (;;) {
    const kept = await dialog({
      title: t('pools.key_title'), testid: 'pool-key-window', wide: true,
      body: h('div.stack', h('p', t('pool.key_text')), keyPlate(key),
        h('div.row', copyButton(key, t('pools.key_what')), button({ label: t('pools.key_save'), icon: 'download', small: true, testid: 'pool-key-save', onClick: () => save(key, title) })),
        warnLine(t('pool.key_warning')), last),
      buttons: [{ label: t('pools.key_later'), value: null }, { label: t('pools.key_done'), kind: 'primary', testid: 'confirm', onClick: sure }],
    });
    if (kept) { toast(t('pool.key_kept', { name: title }), 'ok'); return true; }
    const leave = await confirmDialog({
      title: t('pools.key_leave'), text: t('pools.key_leave_text'), ok: t('pools.key_leave_ok'), danger: true, testid: 'pool-key-leave',
    });
    if (leave) { toast(t('pool.key_skipped', { name: title }), 'warn', { ms: 15000 }); return false; }
  }
}

/** Why a new key cannot be given now, or nothing. */
export const keyWaits = (p) => (p.mounted && (!p.health || p.health.state === 'ok') ? undefined : t('pool.key_renew_later'));

/** Another key instead of the old one. */
export async function renewKey(p) {
  let key = '';
  const done = await ask({
    title: t('pools.key_renew'), testid: 'pool-key-renew', ok: t('pools.key_renew'),
    draw: () => h('p', t('pool.key_renew_text', { name: titleOf(p) })),
    run: async (pw) => {
      const r = await call(() => post(`/api/v1/storage/pools/${enc(p.name)}/recovery-key`, { admin_password: pw }, { label: `${t('pools.key_renew')}: ${titleOf(p)}`, timeout: SLOW }));
      key = (r && r.recovery_key) || '';
    },
  });
  await store.refresh(['storage']);
  if (done && key) await showKey(key, titleOf(p));
}
