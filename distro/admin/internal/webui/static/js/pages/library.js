// SPDX-License-Identifier: MPL-2.0
// The media library (#/library): how it is, the tabs over the modules library-<part>.js, and what can
// be done with it. The data is the media server's own, through /api/v1/media/…

import { register } from '../actions.js';
import { post } from '../api.js';
import { levelOf } from '../objects.js';
import { poolTitle } from '../store.js';
import { art, blank, button, errText, h, linkButton, num, page, t, tally, tn, toast } from '../ui.js';
import { moment, placeOf } from './files-api.js';
import { filmName, filmPlace } from './film-place.js';
import { deviceAction, deviceCount, devices } from './library-devices.js';
import { canOpen, folderAction, folderCount, folders, howToOpen, trouble } from './library-folders.js';
import { away } from './library-item.js';
import { languageAction } from './library-language.js';
import { moveBox, startMove, whyNot } from './library-move.js';
import { trash, trashAction, trashCount } from './library-trash.js';
import { unknown, unknownAction, unknownCount } from './library-unknown.js';
import { counts, wall } from './library-wall.js';

export { poster } from './library-item.js';

const canAdd = () => Boolean(placeOf('media')?.write);
/** The film folder in the browser: films are put in there. */
async function addFilms(ctx) {
  try { ctx.navigate(`#/shares/Media/files/${encodeURIComponent(await filmPlace())}`); } catch (e) { toast(errText(e), 'bad'); }
}
const addButton = (ctx, icon) => button({ label: t('library.add'), icon, kind: 'primary', testid: 'library-add', onClick: () => addFilms(ctx) });

export async function scan(ctx) {
  await post('/api/v1/media/libraries/scan', undefined, { label: t('library.task_scan') });
  toast(t('library.scan_started'), 'ok');
  await ctx.refresh(['libraryStatus']);
}

register('library', (ctx) => {
  const status = ctx.store.data('libraryStatus');
  const libs = status?.libraries || [];
  const why = whyNot();
  const last = Math.max(0, ...libs.map((l) => l.last_scan_finished_ms || 0));
  return [
    [
      canAdd() ? { id: 'add', label: t('library.add'), hint: t('library.add_hint', { folder: filmName() }), icon: 'movie', run: () => addFilms(ctx) } : null,
      libs.length ? { id: 'scan', label: t('library.scan'), hint: last ? t('library.last_scan', { when: moment(last) }) : t('library.scan_hint'), icon: 'refresh', why: status.scan ? t('library.scanning') : undefined, run: () => scan(ctx) } : null,
      status ? deviceAction() : null,
    ],
    [unknownAction(), folderAction(), trashAction(), status ? languageAction(ctx) : null],
    why === null || why === undefined ? null : [{ id: 'move', label: t('library.move'), hint: t('library.move_hint'), icon: 'swap', why: why || undefined, testid: 'library-move-open', run: () => startMove() }],
  ];
});

const lower = (s) => s.charAt(0).toLowerCase() + s.slice(1);
/** The white button of a library with a folder in trouble: how to open it, or where it is seen. */
const cure = (l) => (canOpen(l) ? button({ label: t('library.open_how'), kind: 'primary', testid: 'library-cure', onClick: () => howToOpen(l) })
  : linkButton({ label: t('library.see_folder'), href: '#/library/folders', kind: 'primary', testid: 'library-cure' }));

const TABS = { all: wall, unknown, folders, devices, trash };

/** Nothing to show and nothing on the way: the page is an invitation, not a wall. */
const empty = (store) => {
  const s = store.data('libraryStatus');
  return Boolean(s && counts()?.all === 0 && !s.scan && !s.queued_scans && !away().length);
};
const moon = (ctx) => blank({ art: art.moon(), level: 1, title: t('library.empty'), text: t('library.empty_text', { folder: filmName() }),
  action: h('div.go', canAdd() ? addButton(ctx) : null, linkButton({ label: t('library.take_folder'), href: '#/library/folders', testid: 'library-take' })) });

export function view(main, ctx, tab = 'all') {
  const { store } = ctx;
  const libs = () => store.data('libraryStatus')?.libraries || [];
  const body = page(main, {
    ctx, ref: 'library/all', keys: ['libraryStatus', 'services', 'libraries', 'storage', 'places', 'review', 'deletions'], testid: 'library', active: tab,
    tabs: [{ id: 'all', label: t('library.tab_all') }, { id: 'unknown', label: t('library.tab_unknown') }, { id: 'folders', label: t('library.tab_folders') }, { id: 'devices', label: t('library.tab_devices') }, { id: 'trash', label: t('library.tab_trash') }],
    head: () => {
      const s = store.get('libraryStatus');
      const n = counts();
      const gone = away();
      if (gone.length) {
        const pool = poolTitle(gone[0].pool.name);
        return {
          level: 'bad', state: t('library.away', { pool }), text: t('library.away_text', { pool }),
          main: linkButton({ label: t('library.see_pool'), href: `#/storage/pool/${encodeURIComponent(gone[0].pool.name)}`, kind: 'primary', testid: 'library-pool' }),
          blind: gone.length === libs().length ? t('library.blind') : undefined,
        };
      }
      const count = n?.all ? [n.film ? tn('library.films', n.film) : '', n.show ? tn('library.shows', n.show) : ''].filter(Boolean).join(', ') : '';
      const sick = libs().find(trouble);
      const level = s.data?.scan ? 'busy' : s.status === 'ok' || s.status === 'loading' ? levelOf('library/all') : 'bad';
      return {
        level, state: s.data && !libs().length ? null : level === 'bad' ? t('library.silent') : s.status === 'loading' ? t('common.loading') : s.data?.scan ? t('library.scanning') : level === 'warn' && sick ? `${sick.name}: ${lower(trouble(sick))}` : count || t('status.ok'),
        text: level === 'bad' ? t('library.failed_text') : [level === 'ok' ? '' : count, t('library.lead')].filter(Boolean).join('. '),
        main: level === 'warn' && sick && tab !== 'folders' ? cure(sick) : canAdd() && libs().length ? addButton(ctx, 'add') : null,
      };
    },
  });
  const frame = main.querySelector('.page');

  // The tabs say how much is behind them.
  const many = { unknown: unknownCount, folders: folderCount, devices: deviceCount, trash: trashCount };
  ctx.watch(['review', 'libraryStatus', 'devices', 'deletions'], () => {
    const bar = frame.querySelector('.tabs');
    const was = bar?.textContent;
    for (const [id, count] of Object.entries(many)) {
      const a = frame.querySelector(`.tabs [data-tab="${id}"]`);
      const n = count();
      a?.querySelectorAll('i, span').forEach((x) => x.remove());
      if (n) a?.append(...tally(num(n)));
    }
    // The numbers made the row longer: on a phone the open tab must still be seen whole.
    const on = bar?.querySelector('[aria-current]');
    if (on && bar.textContent !== was && on.getBoundingClientRect().right > bar.getBoundingClientRect().right - 16) bar.scrollLeft = bar.scrollWidth;
  });

  if (tab !== 'folders') body.append(moveBox(ctx));
  if (tab !== 'all') { TABS[tab](body, ctx); return; }
  const films = h('div');
  const none = h('div.moon', { hidden: true });
  body.append(films, none);
  wall(films, ctx);
  ctx.watch(['libraries', 'libraryStatus', 'storage', 'deletions', 'places'], () => {
    const bare = empty(store);
    if (bare && !none.firstChild?.isEqualNode(moon(ctx))) none.replaceChildren(moon(ctx));
    films.hidden = bare;
    none.hidden = !bare;
    // With no music, no home videos and nothing in the trash either there is nothing for the head and the tabs to tell.
    const alone = bare && !trashCount() && !libs().some((l) => l.files);
    const held = alone && frame.contains(document.activeElement) && !none.contains(document.activeElement);
    frame.classList.toggle('alone', alone);
    if (held) none.querySelector('h1').focus({ preventScroll: true });
  });
}
