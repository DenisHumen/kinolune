// SPDX-License-Identifier: MPL-2.0
// The Kinolune account of the owner (SUB-044), on the tab "Devices" of the library: a server that is
// signed in is found by the phones and televisions of the same account, without an address or a code.
//   accountPanel(ctx)  the panel; empty while this build knows no account service

import { del, post, put } from '../api.js';
import { store } from '../store.js';
import { button, confirmDialog, copyButton, dialog, h, icon, panel, t, toast } from '../ui.js';
import { ask, MEDIA } from './library-ask.js';

const API = `${MEDIA}/system/account`;
const PAGE = `${API}/sign-in`;
const NAMES = { apple: 'Apple', google: 'Google' };
const nameOf = (provider) => NAMES[provider] || provider;

const look = () => store.refresh(['account']);

/** The page of the sign-in opens in a tab of its own; the code is typed there. */
async function signIn(provider) {
  const name = nameOf(provider);
  let first;
  try { first = await ask(() => post(PAGE, { provider }, { task: false })); } catch { toast(t('account.no_page'), 'bad'); return; }
  if (!first.page) { toast(t('account.no_page'), 'bad'); return; }
  const { url, user_code: code, expires_in_secs: secs } = first.page;
  const ends = performance.now() + secs * 1000;
  const left = h('p.mut');
  const news = h('div', { role: 'status' });
  const steps = h('div.stack',
    h('section.stack', h('p', t('account.step_open')), h('p', h('a.btn.main', { href: url, target: '_blank', rel: 'noopener noreferrer', 'data-testid': 'account-page' }, icon('external-link'), t('account.open', { name })))),
    h('section.stack', h('p', t('account.step_code')), h('div.codebox', h('div.digits', h('output.pin', { 'data-testid': 'account-code', 'aria-label': [...code].join(' ') }, code), copyButton(code, t('library.code'))), left)));
  let ended = false;
  const over = (text, good = false) => {
    ended = true;
    clearInterval(clock);
    clearInterval(asking);
    steps.hidden = true;
    news.replaceChildren(h('p.wait', icon(good ? 'check' : 'warn'), text));
  };
  const tick = () => {
    const s = Math.max(0, Math.ceil((ends - performance.now()) / 1000));
    left.textContent = t('library.code_left', { time: `${Math.floor(s / 60)}:${String(s % 60).padStart(2, '0')}` });
  };
  const clock = setInterval(tick, 1000);
  const asking = setInterval(async () => {
    if (document.hidden) return; // the person is on the other page
    await look().catch(() => {});
    const now = store.data('account');
    if (!now || now.state === 'signing_in') return;
    if (now.state === 'signed_out') over(t({ denied: 'account.was_denied', expired: 'account.was_late' }[now.error] || 'account.was_bad'));
    else over(t('account.came', { name }), true);
  }, 2000);
  tick();
  await dialog({ title: t('account.sign_in', { name }), testid: 'account-sign-in', body: h('div.stack', steps, news), buttons: [{ label: t('common.close') }] });
  clearInterval(clock);
  clearInterval(asking);
  // Closed half way: nobody else may finish it. The list may not know yet that it began.
  if (!ended) await del(PAGE, undefined, { task: false }).catch(() => {});
  await look().catch(() => {});
}

async function signOut(ctx, name) {
  const yes = await confirmDialog({
    title: t('account.out_title'), ok: t('account.out'), testid: 'account-out',
    points: [['smartphone', t('account.out_keeps')], ['cast', t('account.out_open')]],
    run: () => ask(() => del(API, undefined, { label: t('account.task_out', { name }) })),
  });
  if (!yes) return;
  await ctx.refresh(['account']);
}

/** The account lets new devices in until it is told not to, also after the sign-out. */
async function close(ctx) {
  const yes = await confirmDialog({
    title: t('account.close_title'), ok: t('account.close'), testid: 'account-close',
    points: [['key', t('account.close_new')], ['smartphone', t('account.out_keeps')], ['warn', t('account.close_again')]],
    run: () => ask(() => del(`${API}?close=true`, undefined, { label: t('account.task_close') })),
  });
  if (!yes) return;
  await ctx.refresh(['account', 'devices']);
}

const answer = (body) => ask(() => put(API, body, { label: t('account.task_join') }));

async function again(ctx, body = {}) {
  try { await answer(body); } catch { toast(t('account.no_answer'), 'bad'); }
  await ctx.refresh(['account', 'devices']);
}

async function agree(ctx, what) {
  const all = {
    separate: { title: 'account.move_title', ok: 'account.move', danger: true, points: [['smartphone', t('account.move_lost')], ['movie', t('account.move_files')]], body: { moves: true } },
    ask: { title: 'account.keys_title', ok: 'account.keys_ok', points: [['key', t('account.keys_why')], ['visible', t('account.keys_price')]], body: { agreed: true } },
    waiting_for_device: { title: 'account.alone_title', ok: 'account.alone_ok', points: [['smartphone', t('account.alone_text')]], body: { alone: true } },
  }[what];
  const yes = await confirmDialog({ title: t(all.title), ok: t(all.ok), danger: all.danger, points: all.points, testid: `account-${what}`, run: () => answer(all.body) });
  if (yes) await ctx.refresh(['account', 'devices']);
}

/** What is said in each state, and the buttons before "Sign out". */
function stateOf(now, ctx) {
  const check = button({ label: t('account.check'), icon: 'refresh', small: true, testid: 'account-check', onClick: () => again(ctx) });
  const choose = (label, what, kind = 'primary') => button({ label: t(label), small: true, kind, testid: `account-${what}-open`, onClick: () => agree(ctx, what) });
  switch (now.state) {
    case 'ready': return ['check', t('account.ready'), []];
    case 'joining': return ['clock', t('account.joining'), []];
    case 'plus_required': return ['warn', t('account.plus'), [check]];
    case 'separate': return ['warn', t('account.separate'), [choose('account.move', 'separate')]];
    case 'ask': return ['key', t('account.ask'), [choose('account.keys_open', 'ask')]];
    case 'waiting_for_device': return ['smartphone', t('account.waiting'), [check, choose('account.alone_open', 'waiting_for_device', '')]];
    case 'off': return ['warn', t('account.off'), [check]];
    case 'removed': return ['warn', t('account.removed'), []];
    case 'unsupported': return ['warn', t('account.unsupported'), []];
    default: return ['offline', t('account.unreachable'), [check]];
  }
}

export function accountPanel(ctx) {
  const box = h('div.part', { hidden: true });
  const draw = () => {
    const now = store.data('account');
    box.hidden = !now?.available;
    if (box.hidden) return;
    const had = box.contains(document.activeElement) ? document.activeElement.dataset.testid : null;
    const signedIn = Boolean(now.provider);
    const name = nameOf(now.provider);
    const [sign, words, acts] = signedIn ? stateOf(now, ctx) : [];
    box.replaceChildren(panel({ title: t('account.title'), testid: 'account' }, signedIn
      ? [h('p.wait', icon(sign), h('span', { 'data-testid': 'account-state' }, words)),
        h('div.barrow.start', acts, button({ label: t('account.out_x', { name }), small: true, testid: 'account-out-open', onClick: () => signOut(ctx, name) }))]
      : [h('p', t('account.text')), h('p.mut', t('account.needs')), h('p.mut', t('account.price')),
        now.providers.length
          ? h('div.barrow.start', now.providers.map((p) => button({ label: t('account.sign_in', { name: nameOf(p) }), small: true, testid: `account-${p}`, onClick: () => signIn(p) })))
          : h('p.wait', icon('offline'), t('account.unreachable')),
        now.lets_in ? [h('p.wait', icon('key'), h('span', { 'data-testid': 'account-lets-in' }, t('account.lets_in'))),
          h('div.barrow.start', button({ label: t('account.close'), small: true, testid: 'account-close-open', onClick: () => close(ctx) }))] : null]));
    if (had) box.querySelector(`[data-testid="${had}"]`)?.focus();
  };
  ctx.watch(['account'], draw);
  return box;
}
