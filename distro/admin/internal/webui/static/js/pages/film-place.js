// SPDX-License-Identifier: MPL-2.0
// Where films go to (DIST-048): the folder of the first library, below "Media". The server makes it
// with the first storage, or when somebody wants to put films in and there is none yet.

import { post } from '../api.js';
import { currentLang, t } from '../i18n.js';
import { store } from '../store.js';

const ROOT = '/var/srv/media/';
/** "tank/Films", or "" while there is no library of films. */
export const filmFolder = () => (store.data('libraryStatus')?.libraries || []).filter((l) => (l.content || 'video') === 'video' && l.path?.startsWith(ROOT)).map((l) => l.path.slice(ROOT.length))[0] || '';

/** The name of that folder for a sentence: only what lies in it is looked at, not all of "Media". */
export const filmName = () => filmFolder().split('/').pop() || t('library.films_folder');

let asking = null;
/** The same, and makes the folder with its library if there is none. */
export function filmPlace() {
  if (filmFolder()) return Promise.resolve(filmFolder());
  asking ??= post('/api/v1/library-films', { name: t('library.films_folder'), language: currentLang() }, { task: false })
    .then(async (r) => { await store.refresh(['libraryStatus', 'places']); return r.path; })
    .finally(() => { asking = null; });
  return asking;
}
