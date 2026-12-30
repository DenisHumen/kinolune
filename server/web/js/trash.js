// SPDX-License-Identifier: MPL-2.0
// What was deleted to the trash: bring it back or delete it for good (SRV-030). Not on the
// page while the trash is empty.

import * as api from './api.js';
import { t, tn } from './i18n.js';
import { act, el, errorLine, every } from './ui.js';

const DAY = 24 * 60 * 60 * 1000;
const EXTRA = /\.(srt|ass|ssa|sub|idx|vtt|sup|smi|ttml|lrc|nfo|xml|bif|jpe?g|png|webp|gif|bmp|tbn)$/i;

/** A film with its subtitles and pictures is one line, as it was one film. */
export function lines(items) {
  const films = items.filter((i) => i.folder || !EXTRA.test(i.path)).map((i) => ({ ...i, with: [] }));
  const alone = [];
  for (const i of items) {
    if (i.folder || !EXTRA.test(i.path)) continue;
    const of = films.find((f) => {
      const stem = f.path.replace(/\.[^./]+$/, '');
      return !f.folder && f.library_id === i.library_id && Math.abs(f.deleted_ms - i.deleted_ms) < 60000
        && i.path.startsWith(stem) && '.-_'.includes(i.path[stem.length]);
    });
    if (of) of.with.push(i);
    else alone.push({ ...i, with: [] });
  }
  return [...films, ...alone].sort((a, b) => b.deleted_ms - a.deleted_ms);
}

export function trashSection() {
  const error = errorLine();
  const list = el('ul', { class: 'list' });
  const title = el('h2', { hidden: true }, t('trash.title'));
  const section = el('section', { class: 'panel', hidden: true, 'data-test': 'trash' },
    el('p', { class: 'muted small' }, t('trash.text')), list, error);
  let known = '';
  const load = async () => {
    const items = await api.trash();
    title.hidden = section.hidden = !items.length && error.hidden;
    const key = JSON.stringify(items);
    if (key === known) return;
    known = key;
    list.replaceChildren(...lines(items).map((i) => {
      const all = [i, ...i.with];
      const name = i.path.split('/').pop();
      const days = Math.max(1, Math.ceil((i.expires_ms - Date.now()) / DAY));
      const each = (f) => async () => {
        try { for (const x of all) await f(x.library_id, x.id); } finally { await load(); }
      };
      const back = el('button', { type: 'button', 'data-test': 'trash-restore' }, t('trash.restore'));
      const gone = el('button', { type: 'button', class: 'text', 'data-test': 'trash-delete' }, t('trash.delete'));
      back.addEventListener('click', () => act(back, error, each(api.restore), { 409: t('trash.taken') }));
      gone.addEventListener('click', () => {
        if (window.confirm(t('trash.confirm', { name }))) act(gone, error, each(api.purge));
      });
      return el('li', { class: 'row', 'data-trash': i.path }, el('div', { class: 'grow' }, name,
        el('p', { class: 'small muted' }, `${i.path === name ? '' : `${i.path} · `}${tn('trash.days', days)}`)), back, gone);
    }));
  };
  every(15000, section, load);
  return [title, section];
}
