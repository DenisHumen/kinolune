// SPDX-License-Identifier: MPL-2.0
// The media library (#/library): how it is, what came last, the folders it looks in, and moving one
// of them to another storage. The data is the media server's own, through /api/v1/media/…

import { register } from '../actions.js';
import { post } from '../api.js';
import { levelOf } from '../objects.js';
import { poolTitle } from '../store.js';
import { art, blank, button, h, icon, linkButton, live, menuButton, num, page, panel, say, t, toast, tn } from '../ui.js';
import { day, placeOf } from './files-api.js';
import { moveBox, onMove, poolOf, startMove, whyNot } from './library-move.js';

const image = (id) => `/api/v1/media/items/${encodeURIComponent(id)}/images/poster`;
/** One film with its cover; without a cover the name is enough. */
export const poster = (x) => h('li', h('span', x.has_poster ? h('img', { src: image(x.id), alt: '', width: 240, height: 360, loading: 'lazy' }) : h('i.nopic'), h('b', x.title), x.year ? h('small', String(x.year)) : null));

const MEDIA_FILES = '#/shares/Media/files';
const canAdd = () => Boolean(placeOf('media')?.write);

async function scan(ctx) {
  await post('/api/v1/media/libraries/scan', undefined, { label: t('library.task_scan') });
  toast(t('library.scan_started'), 'ok');
  await ctx.refresh(['libraryStatus']);
}

register('library', (ctx) => {
  const status = ctx.store.data('libraryStatus');
  const why = whyNot();
  return [
    [
      canAdd() ? { id: 'add', label: t('library.add'), hint: t('library.add_hint'), icon: 'movie', href: MEDIA_FILES } : null,
      status?.libraries?.length ? { id: 'scan', label: t('library.scan'), hint: t('library.scan_hint'), icon: 'refresh', why: status.scan ? t('library.scanning') : undefined, run: () => scan(ctx) } : null,
    ],
    why === null || why === undefined ? null : [{ id: 'move', label: t('library.move'), hint: t('library.move_hint'), icon: 'swap', why: why || undefined, testid: 'library-move-open', run: () => startMove() }],
  ];
});

const kindWord = (l) => ({ video: t('library.kind_video'), music: t('library.kind_music'), personal: t('library.kind_personal') }[l.content] || '');
const trouble = (l) => (l.closed_folder ? t('library.folder_closed') : l.last_error || l.closed_disk ? t('library.not_read') : '');
const shown = (l) => (l.path || '').replace(/^\/var\/srv\/media\/?/, '') || t('share.name.Media');

/** A folder the server looks in: where it lies, how much is there, when it was seen. */
function row(l, scanning) {
  const pool = poolOf(l);
  const bad = trouble(l);
  const facts = [pool ? t('folder.in_pool', { pool: poolTitle(pool) }) : '', kindWord(l) === l.name ? '' : kindWord(l), l.files ? tn('library.files_n', l.files) : t('library.no_files'),
    l.last_scan_finished_ms ? t('library.seen_at', { when: day(l.last_scan_finished_ms) }) : t('library.never')].filter(Boolean);
  const why = whyNot();
  return h('li', { 'data-testid': `library-${l.id}` }, icon('folder'),
    h('span', h('b', l.name), scanning ? h('small', say('busy', t('library.scanning'))) : bad ? h('small', say('warn', bad)) : null, h('small', facts.join(', ')), h('small', h('code', shown(l))), l.closed_folder ? h('small', h('code', l.closed_folder.replace(/^\/var\/srv\/media\/?/, ''))) : null),
    why === '' ? menuButton({ label: t('common.actions_for', { name: l.name }), iconOnly: true, testid: `library-more-${l.id}`, items: () => [{ label: t('library.move'), icon: 'swap', onSelect: () => startMove(l.id) }] }) : null);
}

export function view(main, ctx) {
  const libs = () => ctx.store.data('libraryStatus')?.libraries || [];
  const body = page(main, {
    ctx, ref: 'library/all', keys: ['libraryStatus', 'services', 'libraries', 'storage', 'places'], testid: 'library',
    head: () => {
      const s = ctx.store.get('libraryStatus');
      const all = ctx.store.data('libraries')?.libraries || [];
      const films = all.reduce((n, l) => n + (l.movies || 0), 0);
      const shows = all.reduce((n, l) => n + (l.shows || 0), 0);
      const count = films + shows ? [films ? tn('library.films', films) : '', shows ? tn('library.shows', shows) : ''].filter(Boolean).join(', ') : '';
      const level = s.data?.scan ? 'busy' : s.status === 'ok' || s.status === 'loading' ? levelOf('library/all') : 'bad';
      return {
        level, state: s.data && !libs().length ? null : level === 'bad' ? t('library.silent') : s.status === 'loading' ? t('common.loading') : s.data?.scan ? t('library.scanning') : level === 'warn' ? t('mark.warn') : count || t('status.ok'),
        text: level === 'bad' ? t('library.failed_text') : [level === 'ok' ? '' : count, t('library.lead')].filter(Boolean).join('. '),
        main: canAdd() && libs().length ? linkButton({ label: t('library.add'), icon: 'add', href: MEDIA_FILES, kind: 'primary', testid: 'library-add' }) : null,
      };
    },
  });
  const list = h('div');
  const draw = () => {
    const now = ctx.store.data('libraryStatus')?.scan;
    const next = h('ul.facts.libs', libs().map((l) => row(l, now?.library_id === l.id)));
    if (list.firstChild?.isEqualNode(next) || list.querySelector('[aria-expanded="true"]')) return;
    list.replaceChildren(next);
  };
  onMove(ctx, draw);
  body.append(
    moveBox(ctx),
    live(ctx, 'recent', (d) => (d.items?.length ? panel({ title: t('library.newest'), cls: 'films' }, h('ul.posters', d.items.map(poster))) : null)),
    live(ctx, ['libraryStatus', 'storage'], () => {
      if (!libs().length) return blank({ art: art.folder([], 'movie'), title: t('library.none'), text: t('library.none_text') });
      draw();
      return panel({ title: t('library.where'), testid: 'library-panel', tools: button({ label: t('library.check'), small: true, testid: 'library-scan', onClick: () => scan(ctx) }) }, list, h('p.mut', t('library.only_reads')));
    }, { title: t('library.failed') }),
  );
}
