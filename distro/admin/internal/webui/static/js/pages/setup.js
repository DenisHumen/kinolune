// SPDX-License-Identifier: MPL-2.0
// The first steps (DIST-052): from an empty server to a film on a phone. The server knows what is done,
// so the steps can be left, gone on with from another device, and count when they were done elsewhere.

import { createItems } from '../actions.js';
import { put } from '../api.js';
import { hostname, refs } from '../objects.js';
import { store } from '../store.js';
import { art, button, caseOf, h, icon, linkButton, live, obj, points, t, tasks, tn, toast } from '../ui.js';
import { errText } from '../words.js';
import { pick, uploading } from './files-upload.js';
import { filmFolder, filmPlace } from './film-place.js';
import { addressOf, filmPlaces, qrOf, serverAddress } from './home-jobs.js';
import { takeZone } from './system-machine.js';

const IDS = ['storage', 'films', 'folder', 'phone'];
const word = (id) => ({ storage: t('first.pool'), films: t('first.films'), folder: t('setup.folder'), phone: t('first.device') })[id];
const short = (id) => ({ storage: t('setup.s_storage'), films: t('setup.s_films'), folder: t('setup.s_folder'), phone: t('setup.s_phone') })[id];
const info = () => store.data('firstSteps');
const stepOf = (id) => info()?.steps.find((x) => x.id === id) || { id, state: 'unknown' };
const closedStep = (x) => ['done', 'skipped'].includes(x.state);
/** Where to go on: the step the server names, or the first that is open. */
const openStep = () => info()?.next || info()?.steps.find((x) => !closedStep(x))?.id || 'done';
const tell = async (body) => { await put('/api/v1/first-steps', body, { task: false }); await store.refresh(['firstSteps']); };

/* ---- on the first page ---- */

/** While there is no storage or no film, the first page begins with them: { title, text, main } or null. */
export function firstDay() {
  const d = info();
  if (!d || d.hidden || d.finished) return null;
  const [pool, films] = [stepOf('storage'), stepOf('films')];
  const go = linkButton({ label: d.steps.some(closedStep) ? t('setup.go_on') : t('setup.start'), href: '#/setup', kind: 'primary', testid: 'setup-open' });
  if (!closedStep(pool)) return { title: t('first.pool_title'), text: pool.state === 'none' ? t('first.no_disk') : t('first.pool_text'), main: go };
  return films.state === 'todo' ? { title: t('first.title'), text: t('first.text'), main: go } : null;
}
/** The line under it: what is done and what is left, until everything is done or the line is put away. */
export function firstLine() {
  const d = info();
  if (!d || d.hidden || d.finished) return null;
  return h('div.firstline', { 'data-testid': 'first-steps' }, h('ol.steps', { 'aria-label': t('first.label') }, d.steps.map((x) => h('li', { class: closedStep(x) ? 'done' : null },
    h('a', { href: `#/setup/${x.id}` }, x.state === 'done' ? icon('check') : h('i'), word(x.id), h('span.vh', `, ${x.state === 'done' ? t('first.done') : x.state === 'skipped' ? t('setup.skipped') : t('first.left')}`))))),
  button({ label: t('setup.hide'), small: true, kind: 'ghost', testid: 'setup-hide', onClick: () => tell({ hidden: true }) }));
}

/* ---- the steps ---- */

const maker = (id) => createItems().find((x) => x.id === id && !x.why);
const makeButton = (id, label) => { const m = maker(id); return m && button({ label, kind: 'primary', testid: 'setup-do', onClick: async () => { await m.run(); await store.refresh(['firstSteps', 'storage', 'sharing']); } }); };
const waits = (text) => h('p.wait', { role: 'status' }, icon('clock'), h('span', text));
const working = (...kinds) => tasks.running().find((x) => kinds.includes(x.kind));
/** The film folder when this browser may put files there. */
const films = () => (store.data('places')?.places || []).find((p) => p.id === 'media' && p.write);

/** Each step → { title, lead, body, main } for its state. */
const VIEWS = {
  storage(x) {
    if (x.state === 'done') return { title: t('setup.storage_done'), lead: (store.data('storage')?.pools || []).some((p) => p.system) ? t('setup.storage_done_system') : t('setup.storage_done_text') };
    if (x.state === 'none') {
      return { title: t('setup.no_disks'), lead: t('setup.no_disks_text'), body: points([['hard-drive', t('setup.disks_any')], ['shield', t('setup.disks_two')]]),
        main: button({ label: t('setup.look_again'), kind: 'primary', testid: 'setup-do', onClick: () => store.refresh(['disks', 'storage', 'firstSteps']) }) };
    }
    const busy = working('pool_create', 'archive_add');
    return { title: x.count ? tn('setup.found', x.count) : t('setup.storage_title'), lead: t('first.pool_text'), body: busy ? waits(t('setup.storage_busy')) : points([['shield', t('setup.disks_two')], ['delete', t('setup.disks_erased')]]),
      main: busy ? null : makeButton('storage', t('pool.create')) };
  },
  films(x) {
    if (x.state === 'done') return { title: t('setup.films_done'), lead: t('setup.films_done_text') };
    const place = films();
    const at = filmFolder();
    const n = uploading();
    return { title: t('setup.films_title'), lead: t('setup.films_text'), body: [at ? [h('p', t('home.films_how')), filmPlaces(at)] : null, waits(n ? tn('setup.films_going', n) : t('setup.films_wait'))],
      main: place && at ? button({ label: t('setup.films_pick'), icon: 'upload', kind: 'primary', testid: 'setup-do', onClick: () => pick('media', at) }) : null };
  },
  folder(x) {
    if (x.state === 'done') return { title: t('setup.folder_done'), lead: t('setup.folder_done_text') };
    if (x.state === 'none') return { title: t('setup.folder_title'), lead: t('folder.need_pool'), main: linkButton({ label: t('first.pool'), href: '#/setup/storage', kind: 'primary' }) };
    return { title: t('setup.folder_title'), lead: t('setup.folder_text'), body: points([['laptop', t('setup.folder_open')], ['lock', t('setup.folder_who')]]), main: makeButton('share', t('folder.create')) };
  },
  phone(x, { net }) {
    if (x.state === 'done') return { title: t('setup.phone_done'), lead: t('setup.phone_done_text') };
    const closed = net && !net.open_to_lan;
    return { title: t('setup.phone_title'), lead: closed ? t('connect.closed') : t('setup.phone_text'), body: closed ? null : [
      net?.qr ? h('div.qrs', qrOf(net.qr), h('ol.how', h('li', h('span', t('connect.step_camera'))), h('li', h('span', t('connect.step_page'))), h('li', h('span', t('connect.step_sign'))))) : null,
      addressOf(net), waits(t('setup.phone_wait'))] };
  },
};

function finish() {
  // "none" after the storage: only an archive of films, there is nowhere to put a shared folder.
  const left = info().steps.filter((x) => !closedStep(x) && !(x.id === 'folder' && x.state === 'none' && closedStep(stepOf('storage'))));
  const more = ['person', 'container', 'backup'].map(maker).filter(Boolean);
  return {
    title: left.length ? t('setup.almost') : t('setup.ready'), lead: left.length ? t('setup.almost_text') : t('setup.ready_text'),
    body: [left.length ? h('ul.bare', left.map((x) => h('li', h('a.row', { href: `#/setup/${x.id}` }, h('i'), h('span', h('b', word(x.id))), icon('chevron-right'))))) : null,
      more.length ? h('div', h('h2', t('setup.more')), h('ul.bare', more.map((x) => h('li', h('button.row', { type: 'button', 'aria-haspopup': 'dialog', onclick: () => x.run() }, obj(x.sign, 'ok', 'x24'), h('span', h('b', x.long), x.hint ? h('small', x.hint) : null), icon('chevron-right')))))) : null],
    main: linkButton({ label: t('setup.home'), href: '#/home', kind: 'primary', testid: 'setup-home' }),
  };
}

/** At the right: the server as it is now. Only to look at, the same things are on its page. */
function server() {
  const on = stepOf('films').state === 'done';
  const posters = (on && store.data('recent')?.items || []).filter((x) => x.has_poster).slice(0, 4).map((x) => `/api/v1/media/items/${encodeURIComponent(x.id)}/images/poster`);
  const own = refs('share').length > 0 && stepOf('folder').state === 'done';
  return h('div.rgt', { 'aria-hidden': 'true', inert: true }, h('div.rig', caseOf({ header: [h('span.nm', obj('server', 'ok', 'x24'), h('b', hostname())), h('span.spacer'), h('span', location.hostname)] }),
    h('div.shelf2', h('span', art.folder(on ? posters : [], 'movie', on ? 'ok' : 'off')), h('span', art.folder([], '', own ? 'ok' : 'off')), posters.map((src) => h('img', { src, alt: '' })))));
}

export function view(main, ctx) {
  const at = ctx.params.step;
  const first = at ? null : store.refresh(['firstSteps']);
  if (first) return first.then(() => { if (ctx.alive()) location.replace(`#/setup/${openStep()}`); });
  if (at !== 'done' && !IDS.includes(at)) { location.replace('#/setup'); return undefined; }
  ctx.setTitle(t('setup.title'));
  if (info()?.finished === false) takeZone().catch(() => {}); // it can be chosen in the settings of the system
  const n = IDS.indexOf(at);
  const next = () => `#/setup/${IDS.slice(n + 1).find((id) => stepOf(id).state !== 'done') || 'done'}`;
  const seen = { net: null };
  const right = h('div');
  const skip = async () => { await tell({ skipped: [...new Set([...info().steps.filter((x) => x.state === 'skipped').map((x) => x.id), at])] }); ctx.navigate(next()); };
  const left = live(ctx, ['firstSteps', 'storage', 'sharing', 'places', 'tasks', 'libraryStatus'], () => {
    const x = stepOf(at);
    const v = n < 0 ? finish() : VIEWS[at](x, seen);
    const ahead = x.state === 'done' ? linkButton({ label: t('setup.next'), href: next(), kind: 'primary', testid: 'setup-next' })
      : button({ label: t('setup.skip'), testid: 'setup-skip', onClick: skip });
    return [
      h('ol.dots', { 'aria-label': t('first.label') }, IDS.map((id) => { const done = stepOf(id).state === 'done'; return h('li', h('a', { href: `#/setup/${id}`, 'aria-current': id === at ? 'step' : null }, done ? icon('check') : null, short(id), done ? h('span.vh', `, ${t('first.done')}`) : null)); })),
      h('h1', { tabIndex: -1 }, v.title), h('p.lead', v.lead),
      x.state === 'unknown' && n >= 0 ? h('p.mut', t('setup.unknown')) : null,
      h('div.fields', v.body),
      h('div.go', v.main, n < 0 ? null : ahead, n > 0 ? linkButton({ label: t('common.back_to'), href: `#/setup/${IDS[n - 1]}` }) : null),
    ];
  }, { title: t('setup.unread') });
  main.append(h('div.setup', h('div.lft', h('header', h('img', { src: '/static/icon.svg', alt: '', width: 32, height: 32 }), h('b', 'Kinolune OS')), left,
    h('footer', n < 0 ? null : linkButton({ label: t('setup.later'), href: '#/home', small: true, testid: 'setup-later' }))), right));
  ctx.watch(['firstSteps', 'storage', 'disks', 'apps', ...(ctx.features.media ? ['recent'] : [])], () => { const s = server(); if (!right.firstChild?.isEqualNode(s)) right.replaceChildren(s); });
  if (at === 'films' && ctx.features.media && stepOf('films').state !== 'done') store.refresh(['libraryStatus']).then(filmPlace).catch((e) => toast(errText(e), 'bad'));
  if (at === 'phone') return serverAddress().then((net) => { seen.net = net; if (ctx.alive()) store.touch('firstSteps'); });
  return undefined;
}
