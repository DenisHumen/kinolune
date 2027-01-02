// SPDX-License-Identifier: MPL-2.0
// Folders of the media server in words: what they hold and where they lie.

import { poolTitle, store } from '../store.js';
import { t } from '../ui.js';

/** The share "Media": the one place the media server of this system looks in. */
export const TOP = '/var/srv/media';
const below = (path) => (path || '').replace(/^\/var\/srv\/media\/?/, '');
/** A path as the person knows it: from the share on. */
export const shown = (path) => below(path) || t('share.name.Media');
/** A storage stands in the share under its own name. */
export const poolAt = (path) => { const name = below(path); return (store.data('storage')?.pools || []).some((p) => p.name === name) ? name : ''; };
/** What a folder is called in a list. */
export const title = (path) => { const pool = poolAt(path); return pool ? poolTitle(pool) : below(path).split('/').pop() || t('share.name.Media'); };

export const kinds = () => [
  { value: 'video', label: t('library.kind_video'), note: t('library.kind_video_note') },
  { value: 'personal', label: t('library.kind_personal'), note: t('library.kind_personal_note') },
  { value: 'music', label: t('library.kind_music'), note: t('library.kind_music_note') },
];
export const kindWord = (content) => kinds().find((k) => k.value === content)?.label || '';
