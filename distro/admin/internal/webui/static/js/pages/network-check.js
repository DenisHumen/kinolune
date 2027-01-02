// SPDX-License-Identifier: MPL-2.0
// "Check the connection" (DIST-071): from the cable outwards, and the first thing that does not work
// is the answer. The server asks public name servers only now, when somebody pressed the button.

import { post } from '../api.js';
import { alert, dialog, errText, h, icon, num, obj, points, say, spinner, t } from '../ui.js';

const STEPS = ['cable', 'address', 'router', 'internet', 'names'];
const SIGN = { cable: 'server', address: 'pin', internet: 'globe', names: 'search' };
const sign = (s) => (s.what === 'router' ? obj('network', 'ok', 'x24') : icon(s.what === 'cable' && s.kind === 'wifi' ? 'wifi' : SIGN[s.what] || 'info'));
const called = (s) => ({ cable: s.kind === 'wifi' ? t('net.wifi') : t('net.kind.ethernet'), address: t('net.addr.title'), router: t('net.router'), internet: t('net.internet'), names: t('chk.names') }[s.what] || s.what);
const speed = (n) => (n >= 1000 ? t('chk.gbit', { n: num(n / 1000, n % 1000 ? 1 : 0) }) : t('chk.mbit', { n: num(n) }));

function found(s) {
  if (s.state === 'skipped') return t('chk.skipped');
  if (s.state === 'unknown') return t('chk.unknown');
  const ok = s.state === 'ok';
  switch (s.what) {
    case 'cable': return !ok ? t('chk.cable_bad') : !s.speed ? t('chk.cable_ok') : s.kind === 'ethernet' && s.speed < 1000 ? `${speed(s.speed)}. ${t('chk.cable_slow')}` : t('chk.cable_speed', { speed: speed(s.speed) });
    case 'address': return ok ? s.address : s.why === 'local' ? t('chk.address_local', { address: s.address }) : t('chk.address_bad');
    case 'router': return ok ? t('chk.router_ok', { address: s.address }) : s.why === 'none' ? t('chk.router_none') : t('chk.router_bad', { address: s.address });
    case 'internet': return ok ? (s.ms ? t('chk.internet_ms', { ms: num(s.ms) }) : t('net.there')) : s.why === 'portal' ? t('chk.portal') : t('net.not_there');
    default: return ok ? t('chk.names_ok') : t('chk.names_bad');
  }
}
const LEVEL = { bad: 'bad', unknown: 'unknown', skipped: 'off' };
const step = (s) => h('li', { 'data-testid': `check-${s.what}`, 'data-state': s.state }, sign(s),
  h('span', h('b', called(s)), h('small', found(s))), s.state === 'ok' ? icon('check', 'done') : say(LEVEL[s.state] || 'unknown', '', { 'aria-hidden': 'true' }));

/** What it means, and what to do about it: [sentence, [[sign, advice], …]]. */
function verdict(r) {
  const at = r.steps.find((s) => s.what === r.broken);
  switch (r.broken) {
    case 'cable': return [t('chk.v_cable'), [['server', t('net.check_cable')], ['swap', t('chk.do_port')], ['power', t('chk.do_router_on')]]];
    case 'address': return [t('chk.v_address'), [['refresh', t('net.check_router')], ['globe', t('chk.do_address')]]];
    case 'router': return at?.why === 'none' ? [t('chk.v_router_none'), [['globe', t('chk.do_gateway')]]] : [t('chk.v_router'), [['refresh', t('net.check_router')], ['globe', t('chk.do_gateway')]]];
    case 'internet': return at?.why === 'portal' ? [t('chk.v_portal'), [['info', t('chk.do_portal')]]] : [t('chk.v_internet'), [['check', t('net.check_home')], ['refresh', t('net.check_router')], ['clock', t('net.check_call')]]];
    case 'names': return [t('chk.v_names'), [['globe', t('chk.do_names')], ['refresh', t('net.check_router')]]];
    default: return [r.steps.some((s) => s.state === 'unknown') ? t('chk.v_partly') : t('chk.v_ok'), []];
  }
}

/** The window of the check; it starts at once. */
export function checkNetwork() {
  const head = h('p.w-verdict', { role: 'status', 'data-testid': 'check-verdict' });
  const list = h('ul.facts');
  const advice = h('div');
  let busy = false;
  async function run() {
    if (busy) return;
    busy = true;
    head.replaceChildren(h('span.spinner', spinner()), h('b', t('chk.running')));
    advice.replaceChildren();
    list.replaceChildren(...STEPS.map((what) => h('li', sign({ what }), h('span', h('b', called({ what })), h('small', t('chk.waiting'))))));
    try {
      const r = await post('/api/v1/network/check', undefined, { task: false });
      const [text, todo] = verdict(r);
      head.replaceChildren(r.broken ? say('bad', text) : h('span.say', icon(r.steps.every((s) => s.state === 'ok') ? 'check' : 'info'), h('span', text)));
      list.replaceChildren(...r.steps.map(step));
      if (todo.length) advice.append(points(todo));
    } catch (e) {
      head.replaceChildren();
      list.replaceChildren();
      advice.append(alert('bad', h('p', t('chk.failed')), h('p', errText(e))));
    } finally { busy = false; }
  }
  setTimeout(run);
  return dialog({
    title: t('chk.title'), testid: 'check-form',
    body: h('div.stack.st-win', head, list, advice, h('p.caption', t('chk.asks'))),
    buttons: [{ label: t('net.check_again'), testid: 'check-again', onClick: async () => { await run(); return false; } }, { label: t('common.done'), kind: 'primary', testid: 'check-done', value: true }],
  });
}
