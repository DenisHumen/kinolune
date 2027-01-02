// SPDX-License-Identifier: MPL-2.0
// Strings: distro/i18n/{ru,en,uk}.json, served as /static/i18n/. Russian is the default and the fallback.
// Locale formatters live here too (ui.js re-exports them), so every number,
// size, date and duration follows currentLang(), not the browser locale.

export const LANGS = ['ru', 'en', 'uk'];
const KEY = 'kinolune-admin-lang';
let dict = {};
let fallback = {};
let lang = 'ru';

async function load(l) {
  const res = await fetch(`/static/i18n/${l}.json`);
  if (!res.ok) throw new Error(`i18n ${l}: ${res.status}`);
  return res.json();
}

/** The language to start with: saved choice, then the OS install language, then the browser, then en. */
function pick(installLang) {
  const saved = localStorage.getItem(KEY);
  if (LANGS.includes(saved)) return saved;
  const cands = [installLang, ...(navigator.languages || [navigator.language])];
  for (const c of cands) {
    const base = String(c || '').toLowerCase().split(/[-_]/)[0];
    if (LANGS.includes(base)) return base;
  }
  return 'en';
}

/** Loads the language: saved choice, then the OS install language, then the browser's. */
export async function initI18n(installLang) {
  fallback = await load('ru');
  await setLang(pick(installLang), false);
}

/** True when the user picked a language on this browser (the login page then ignores the server's). */
export const langSaved = () => LANGS.includes(localStorage.getItem(KEY));

export async function setLang(l, save = true) {
  lang = LANGS.includes(l) ? l : 'ru';
  dict = lang === 'ru' ? fallback : await load(lang);
  document.documentElement.lang = lang;
  if (save) localStorage.setItem(KEY, lang);
}

export const currentLang = () => lang;

/** True when `key` exists in the current dictionary or the fallback. */
export const has = (key) => key in dict || key in fallback;

/** Translates `key`, replacing {name} placeholders from `vars` (`@system`, the system disk
 * among the pools, as words). A missing key returns the key. */
export function t(key, vars) {
  let s = dict[key] ?? fallback[key] ?? key;
  if (vars) s = s.replace(/\{(\w+)\}/g, (m, k) => (!(k in vars) ? m : vars[k] === '@system' ? t('pool.system') : String(vars[k])));
  return s;
}

/**
 * Plural: looks up `key.one|few|many|other` by Intl.PluralRules(currentLang()) and
 * fills {n} (formatted) plus `vars`. Every plural key has all four forms in all locales.
 */
export function tn(key, n, vars = {}) {
  const form = new Intl.PluralRules(lang).select(Number(n) || 0);
  const k = has(`${key}.${form}`) ? `${key}.${form}` : `${key}.other`;
  return t(k, { ...vars, n: num(n) });
}

// --- formatters ----------------------------------------------------------------------------

export const num = (n, digits = 0) => (Number.isFinite(Number(n))
  ? new Intl.NumberFormat(lang, { maximumFractionDigits: digits }).format(Number(n)) : '—');

/** 0.42 → "42%" (en) / "42 %" (ru): the locale's own percent format (Intl). */
export const percent = (frac, digits = 0) => (Number.isFinite(Number(frac)) && frac !== null && frac !== ''
  ? new Intl.NumberFormat(lang, { style: 'percent', maximumFractionDigits: digits }).format(Number(frac)) : '—');

/** Bytes as KB/MB/GB/TB (decimal, like disk vendors). 0 or bad input → "—" unless `zero` is set. */
export function bytes(n, { zero = false } = {}) {
  n = Number(n);
  if (!Number.isFinite(n) || n < 0 || (n === 0 && !zero)) return '—';
  const u = [t('unit.b'), t('unit.kb'), t('unit.mb'), t('unit.gb'), t('unit.tb')];
  let i = 0;
  while (n >= 999.5 && i < u.length - 1) { n /= 1000; i++; }
  return `${new Intl.NumberFormat(lang, { maximumFractionDigits: n < 10 && i ? 1 : 0 }).format(n)} ${u[i]}`;
}

/** Bytes per second: "102 KB/s", "0 B/s". */
export const rate = (n) => `${bytes(n, { zero: true })}/${t('graph.sec')}`;

/** Seconds as "3 d 4 h" / "2 h 5 min" / "7 min". */
export function duration(sec) {
  sec = Math.max(0, Math.floor(sec || 0));
  const d = Math.floor(sec / 86400), h = Math.floor((sec % 86400) / 3600), m = Math.floor((sec % 3600) / 60);
  const words = d ? (h ? t('dur.dh', { d, h }) : t('dur.d', { d })) : h ? (m ? t('dur.hm', { h, m }) : t('dur.h', { h })) : t('dur.m', { m });
  return words.replaceAll(' ', '\u00a0');
}

const toDate = (s) => {
  if (s === null || s === undefined || s === '') return null;
  const d = s instanceof Date ? s : new Date(s);
  return Number.isNaN(d.getTime()) || d.getFullYear() < 2000 ? null : d;
};

/** "19 Dec 2026, 07:05" in the UI language, 24-hour. */
export function dateTime(s) {
  const d = toDate(s);
  return d ? new Intl.DateTimeFormat(lang, { dateStyle: 'medium', timeStyle: 'short', hourCycle: 'h23' }).format(d) : '—';
}

/** "19 Dec 2026". */
export function date(s) {
  const d = toDate(s);
  return d ? new Intl.DateTimeFormat(lang, { dateStyle: 'medium' }).format(d) : '—';
}

/** "07:05" or "07:05:09" (`seconds`), 24-hour. */
export function time(s, { seconds = false } = {}) {
  const d = toDate(s);
  return d ? d.toLocaleTimeString(lang, { hour: '2-digit', minute: '2-digit', second: seconds ? '2-digit' : undefined, hourCycle: 'h23' }) : '—';
}

/** Time today ("09:05"), else the short date: for lists of events. */
export function when(s) {
  const d = toDate(s);
  if (!d) return '—';
  const now = new Date();
  return d.toDateString() === now.toDateString() ? time(d) : date(d);
}

/** "3 days ago" / "in 2 hours" (Intl.RelativeTimeFormat, numeric auto). */
export function relTime(s) {
  const d = toDate(s);
  if (!d) return '—';
  const sec = (d.getTime() - Date.now()) / 1000;
  const fmt = new Intl.RelativeTimeFormat(lang, { numeric: 'auto' });
  const steps = [[60, 'second'], [3600, 'minute'], [86400, 'hour'], [86400 * 30, 'day'], [86400 * 365, 'month'], [Infinity, 'year']];
  const div = { second: 1, minute: 60, hour: 3600, day: 86400, month: 86400 * 30, year: 86400 * 365 };
  for (const [lim, unit] of steps) {
    if (Math.abs(sec) < lim) return fmt.format(Math.round(sec / div[unit]), unit);
  }
  return date(d);
}

/**
 * The two parts of an image version (distro/scripts/os-version.sh):
 * "0.1.0-alpha.1+45.20261218.1" → what people call it and the build. Images made
 * before BUG-428 and test images have one word for both.
 */
export function osVersion(version) {
  const v = String(version || '');
  const i = v.indexOf('+');
  return i > 0 ? { release: v.slice(0, i), build: v.slice(i + 1) } : { release: '', build: v };
}

/** Short name for a header: the version, the build when there is no version. */
export const osName = (version) => osVersion(version).release || osVersion(version).build;

/** Name inside a sentence about one of several builds: "0.1.0-alpha.1 (45.20261218.1)". */
export function osFullName(version) {
  const { release, build } = osVersion(version);
  return release ? `${release} (${build})` : build;
}

/** The name of a version that can come: with its build when the release is the one that runs already. */
export const nextVersion = (now, next) => (osVersion(next).release && osVersion(next).release === osVersion(now).release ? osFullName(next) : osVersion(next).release);

/** The build date of an image version → Date, or null. */
export function buildDate(version) {
  const m = /^\d+\.(\d{4})(\d{2})(\d{2})\.\w+$/.exec(osVersion(version).build);
  return m ? new Date(Number(m[1]), Number(m[2]) - 1, Number(m[3])) : null;
}
