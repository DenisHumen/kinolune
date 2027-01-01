// SPDX-License-Identifier: MPL-2.0
// The server: what stands in the case, what needs attention, how hard it worked today and who takes the memory.
// Tabs Updates, Services and Access are shared with the page of the system (services.js).

import { troubleWords, unreadWhy, unreadWords } from '../notices.js';
import { signOf } from '../objects.js';
import { store } from '../store.js';
import { art, button, caseOf, duration, h, keepFocus, linkButton, num, obj, osName, page, panel, t, tn, withMark } from '../ui.js';
import { access } from './server-access.js';
import { dayShort, eaters, load } from './server-day.js';
import { nextName, updates } from './server-updates.js';
import { serviceTable } from './services.js';

const HEALTH = ['system', 'notices', 'services', 'disks', 'storage', 'network', 'sharing', 'backups', 'snapshots', 'apps', 'libraryStatus', 'users', 'update'];
export const addressOf = () => (store.data('network')?.devices || []).find((d) => d.ipv4?.length && d.type !== 'loopback')?.ipv4[0].replace(/\/\d+$/, '') || '';

/** The worst of what is wrong stands in the head, the others in a list under the case. */
function head() {
  const hl = store.health;
  const s = store.data('system');
  const first = hl.troubles[0];
  const up = s?.uptime_seconds ? t('srv.up', { d: duration(s.uptime_seconds) }) : '';
  const tech = [addressOf(), s?.os_version ? `Kinolune OS ${osName(s.os_version)}` : ''].filter(Boolean).join(', ');
  if (hl.offline) return { art: withMark(art.server('off'), 'bad'), level: 'bad', state: t('srv.silent'), text: t('srv.silent_text'), blind: t('srv.blind'), tech };
  if (first) {
    const w = troubleWords(first);
    const others = hl.troubles.length - 1;
    return { art: withMark(art.server(), first.level), level: first.level, state: w.title, text: [w.text, others ? tn('srv.more_troubles', others) : ''].filter(Boolean).join(' '), main: linkButton({ label: w.go, href: w.href, kind: 'primary', testid: 'srv-fix' }), tech: [tech, up && up[0].toLocaleLowerCase() + up.slice(1)].filter(Boolean).join(', ') };
  }
  if (!hl.loaded) return { art: art.server(), level: 'unknown', state: t('node.health_checking'), tech };
  if (hl.failed.length) return { art: withMark(art.server(), 'unknown'), level: 'unknown', state: unreadWords(hl), text: unreadWhy(hl), main: button({ label: t('common.retry'), icon: 'refresh', kind: 'primary', testid: 'health-retry', onClick: () => store.refresh(hl.failed) }), tech };
  const next = store.data('update')?.available;
  return { art: art.server(), level: 'ok', state: up || t('status.ok'), text: next ? t('srv.fine_update', { v: nextName(store) }) : t('srv.fine'), main: next ? linkButton({ label: t('upd.look'), href: '#/node/updates', kind: 'primary' }) : null, tech };
}

const SHOWN = 3;
/** Every other trouble, a few at first. */
function attention(ctx) {
  const list = h('ul.also');
  const box = panel({ title: t('srv.also'), testid: 'health' }, list);
  let all = false;
  const draw = (s) => {
    const rest = s.health.offline ? [] : s.health.troubles.slice(1);
    box.hidden = !rest.length;
    const shown = all ? rest : rest.slice(0, SHOWN);
    const next = h('ul', shown.map((x) => {
      const w = troubleWords(x);
      return h('li', obj(signOf(x.ref), x.level, 'x24'), h('p', h('b', w.text ? `${w.title}:` : w.title), ' ', w.text), linkButton({ label: w.go, href: w.href, small: true }));
    }), rest.length > shown.length ? h('li', h('button.ln', { type: 'button', onclick: () => { all = true; draw(store); list.children[SHOWN]?.querySelector('a')?.focus(); } }, t('home.more', { n: num(rest.length - shown.length) }))) : null);
    if (next.innerHTML !== list.innerHTML) keepFocus(list, () => list.replaceChildren(...next.childNodes));
  };
  ctx.watch(HEALTH, draw);
  return box;
}

function overview(body, ctx) {
  const inside = h('div.live');
  ctx.watch(['disks', 'storage', 'apps', 'notices', 'services'], (s) => {
    const next = caseOf({ stale: s.health.offline });
    if (!inside.firstChild?.isEqualNode(next)) keepFocus(inside, () => inside.replaceChildren(next));
  });
  body.append(panel({ title: t('srv.inside') }, inside), attention(ctx), dayShort(ctx), eaters(ctx));
}

const TABS = { summary: overview, load, updates, services: serviceTable, access };
export function view(main, ctx) {
  const tab = ctx.params.tab || 'summary';
  if (!TABS[tab] || tab === 'summary' && ctx.params.tab) { location.replace('#/node'); return; }
  const body = page(main, {
    ctx, ref: 'server/all', keys: [...HEALTH, 'network'], head, active: tab, testid: 'node-page',
    tabs: [
      { id: 'summary', label: t('tab.summary') }, { id: 'load', label: t('load.tab') },
      { id: 'updates', label: t('tab.updates'), testid: 'nav-updates', count: store.data('update')?.available ? 1 : null },
      { id: 'services', label: t('tree.services') }, { id: 'access', label: t('tab.access') },
    ],
  });
  TABS[tab](body, ctx);
}
