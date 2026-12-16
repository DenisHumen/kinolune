// SPDX-License-Identifier: MPL-2.0
// Strings of the page: ru, uk, en (web/i18n/*.json, the same keys in each).

export const languages = { ru: 'Русский', uk: 'Українська', en: 'English' };
const KEY = 'kinolune.lang';
let strings = {};
export let lang = 'en';

function pick() {
  const saved = localStorage.getItem(KEY);
  if (saved in languages) return saved;
  for (const l of navigator.languages || [navigator.language]) {
    const two = String(l).slice(0, 2).toLowerCase();
    if (two in languages) return two;
  }
  return 'en';
}

export async function load() {
  lang = pick();
  document.documentElement.lang = lang;
  strings = await (await fetch(`/web/i18n/${lang}.json`)).json();
}

export function choose(l) {
  localStorage.setItem(KEY, l);
  location.reload();
}

/** The string `key` with `{name}` replaced from `values`. */
export function t(key, values = {}) {
  return (strings[key] ?? key).replace(/\{(\w+)\}/g, (all, name) => values[name] ?? all);
}

/** The plural form of `key` for `n`. */
export function tn(key, n) {
  const form = new Intl.PluralRules(lang).select(n);
  return t(strings[`${key}.${form}`] ? `${key}.${form}` : `${key}.other`, { n });
}
