// SPDX-License-Identifier: MPL-2.0
// Looking at files in place: pictures, video, sound and plain text, one after another.

import { button } from '../controls.js';
import { dialog } from '../dialog.js';
import { h } from '../dom.js';
import { bytes, t } from '../i18n.js';
import { icon } from '../icons.js';
import { day, download, fileUrl, glyphOf, join, moment, shownAs } from './files-api.js';

const TEXT_MAX = 256 * 1024;

const cannot = (e, text) => h('div.cannot', icon(glyphOf(e)), h('p', text));

/** What is on the stage for a file; alive() is false when another one has taken its place. */
function picture(e, src, stage, alive) {
  const broken = () => { if (alive()) stage.querySelector('.show').replaceChildren(cannot(e, t('files.cannot_show'))); };
  const kind = shownAs(e.name);
  if (kind === 'photo') return h('img', { src, alt: e.name, onerror: broken });
  if (kind === 'movie') return h('video', { src, controls: true, playsinline: true, preload: 'metadata', 'aria-label': e.name, onerror: broken });
  if (kind === 'music') return h('div.sound', icon('music'), h('audio', { src, controls: true, preload: 'metadata', 'aria-label': e.name, onerror: broken }));
  if (kind !== 'text') return cannot(e, t('files.only_save'));
  const pre = h('pre.code', { tabIndex: 0, 'aria-label': e.name });
  fetch(src, { headers: e.size > TEXT_MAX ? { Range: `bytes=0-${TEXT_MAX - 1}` } : {} })
    .then((r) => { if (!r.ok) throw new Error(String(r.status)); return r.text(); })
    .then((text) => { if (!alive()) return; pre.textContent = text; if (e.size > TEXT_MAX) pre.after(h('p.mut', t('files.text_start', { size: bytes(TEXT_MAX) }))); }, broken);
  return [pre];
}

/**
 * view({ place, dir, entries, at, version }) opens the file number `at` of these files.
 * version: { id, time } shows it as it was then. Left and right go to the next ones, Esc closes.
 */
export function view({ place, dir, entries, at = 0, version }) {
  let i = at;
  let turn = 0;
  const show = h('div.show');
  const prev = button({ label: t('files.prev'), icon: 'chevron-right', iconOnly: true, testid: 'view-prev', onClick: () => go(-1) });
  const next = button({ label: t('files.next'), icon: 'chevron-right', iconOnly: true, testid: 'view-next', onClick: () => go(1) });
  prev.classList.add('prev');
  next.classList.add('next');
  const stage = h('div.stage', show, entries.length > 1 ? [prev, next] : null);
  const about = h('span');
  const nth = h('span', { role: 'status' });
  const body = h('div.viewer', stage, h('p.about', about, nth));
  const result = dialog({
    title: entries[i].name, wide: true, testid: 'viewer', body,
    buttons: [
      { label: t('files.download'), icon: 'download', testid: 'view-download', onClick: () => { if (version) { location.assign(fileUrl(place, join(dir, entries[i].name), { version: version.id, download: true })); } else download(place, dir, [entries[i]]); } },
      { label: t('common.close'), kind: 'primary', value: null },
    ],
  });
  const win = body.closest('dialog');
  win.classList.add('view');
  const go = (d) => { i = (i + d + entries.length) % entries.length; put(); };
  function put() {
    const e = entries[i];
    const mine = ++turn;
    win.querySelector('h2').textContent = e.name;
    // What played before must fall silent at once.
    for (const m of show.querySelectorAll('video, audio')) { m.pause(); m.removeAttribute('src'); m.load(); }
    show.replaceChildren(...[picture(e, fileUrl(place, join(dir, e.name), { version: version?.id }), stage, () => mine === turn && show.isConnected)].flat());
    stage.classList.toggle('plain', !['photo', 'movie'].includes(shownAs(e.name)));
    about.textContent = [bytes(e.size, { zero: true }), version ? t('files.as_it_was', { when: moment(version.time) }) : t('files.changed_at', { when: day(e.time) })].join(', ');
    nth.textContent = entries.length > 1 ? t('files.nth', { n: i + 1, all: entries.length }) : '';
  }
  win.addEventListener('keydown', (ev) => {
    const d = { ArrowLeft: -1, ArrowRight: 1 }[ev.key];
    if (!d || entries.length < 2 || ev.target.closest('video, audio, pre')) return;
    ev.preventDefault();
    go(d);
  });
  put();
  return result.then(() => { turn++; for (const m of show.querySelectorAll('video, audio')) m.pause(); });
}
