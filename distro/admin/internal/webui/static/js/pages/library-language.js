// SPDX-License-Identifier: MPL-2.0
// The language films are described in (BUG-771): the media server asks its catalogues in it, and
// what it has found already is asked for again.

import { get, put } from '../api.js';
import { confirmDialog, currentLang, field, select, t, toast } from '../ui.js';

const API = '/api/v1/media/system/language';
const KNOWN = ['uk-UA', 'en-US', 'ru-RU', 'cs-CZ', 'da-DK', 'de-DE', 'es-ES', 'es-MX', 'fi-FI', 'fr-FR', 'hu-HU', 'it-IT', 'ja-JP', 'ko-KR', 'nb-NO', 'nl-NL', 'pl-PL', 'pt-BR', 'pt-PT', 'ro-RO', 'sk-SK', 'sv-SE', 'tr-TR', 'zh-CN', 'zh-TW'];

/** "Українська", "Português (Brasil)": a language is called by its own name. */
function nameOf(code) {
  const own = new Intl.DisplayNames([code], { type: 'language', languageDisplay: 'standard' });
  const [lang, land] = code.split('-');
  const twins = KNOWN.filter((c) => c.startsWith(`${lang}-`)).length > 1;
  const name = twins ? `${own.of(lang)} (${new Intl.DisplayNames([code], { type: 'region' }).of(land)})` : own.of(lang);
  return name[0].toLocaleUpperCase(code) + name.slice(1);
}

export const languageAction = (ctx) => ({ id: 'language', label: t('library.language'), hint: t('library.language_hint'), icon: 'globe', testid: 'library-language-open', run: () => askLanguage(ctx) });

async function askLanguage(ctx) {
  const now = (await get(API)).language;
  let to = now;
  const all = KNOWN.includes(now) ? KNOWN : [now, ...KNOWN];
  // The language of this page first: it is the one that is looked for.
  const list = [...all].sort((a, b) => b.startsWith(`${currentLang()}-`) - a.startsWith(`${currentLang()}-`));
  const done = await confirmDialog({
    title: t('library.language'), testid: 'library-language', ok: t('common.save'),
    extra: field({ label: t('library.language_label'), hint: t('library.language_text'), control: select({ options: list.map((c) => ({ value: c, label: nameOf(c) })), value: now, testid: 'language-of-films', onChange: (v) => { to = v; } }) }),
    run: () => (to === now ? null : put(API, { language: to }, { label: t('library.task_language') })),
  });
  if (!done || to === now) return;
  toast(t('library.language_set'), 'ok');
  await ctx.refresh(['libraryStatus']);
}
