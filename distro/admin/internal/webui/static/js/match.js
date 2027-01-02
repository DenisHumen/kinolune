// SPDX-License-Identifier: MPL-2.0
// How "Find or do" compares what a person typed with names: the beginning of a word, another ending,
// another word for the same thing, a name written by ear (пихол is Pi-hole) or with the other keyboard
// layout (вщслук is docker). No imports: match_test.mjs runs it with node.

export const norm = (s) => String(s ?? '').toLowerCase().replaceAll('ё', 'е').replace(/[’'ʼ`]/g, '').replace(/[-‑–_«»"().,/:+]/g, ' ').replace(/\s+/g, ' ').trim();
const bare = (s) => s.replaceAll(' ', '');

// Endings of Russian and Ukrainian, then of English. What is left has at least three letters.
const TAIL = /(ами|ями|ого|его|ому|ему|ыми|ими|ать|ять|ить|еть|ати|яти|ити|іти|ів|їв|ою|єю|ов|ев|ей|ой|ый|ий|ая|яя|ое|ее|ые|ие|ую|юю|ам|ям|ах|ях|ом|ем|ия|ию|ии|ія|ію|ії|ть|[аяоеыиуюьіїє])$/;
const ENDING = /(ing|ed|es|s)$/;
export function stem(w) {
  const s = w.replace(/[a-z]$/.test(w) ? ENDING : TAIL, '');
  return s.length > 2 ? s : w;
}

/** Words that say nothing about what is looked for: "вход через google", "sign in with google". */
const SMALL = /^(в|во|на|из|с|со|к|по|для|от|через|у|до|з|із|зі|від|the|a|an|to|in|on|of|for|from|with|my)$/;

/**
 * How well q (after norm) fits: 0 the name begins so, 1 words of the name, 2 the note, 3 another word for it,
 * and a half more in the middle of a word;
 * null: not at all. Every word of q has to be found somewhere.
 */
export function rank(q, name, note = '', words = '') {
  const n = norm(name);
  if (n.startsWith(q) || (bare(q).length > 2 && bare(n).startsWith(bare(q)))) return 0;
  const fields = [n, norm(note), norm(words)];
  let worst = 0;
  const said = q.split(' ');
  const telling = said.filter((w) => !SMALL.test(w));
  for (const w of telling.length ? telling : said) {
    const s = stem(w);
    // In the middle of a word it counts for less: a key (ключ) is hardly meant by подключить.
    const fit = fields.map((f, i) => (f.split(' ').some((x) => x.startsWith(s)) ? i + 1 : s.length > 3 && bare(f).includes(s) ? i + 1.5 : null)).filter(Boolean);
    if (!fit.length) return null;
    worst = Math.max(worst, Math.min(...fit));
  }
  return worst;
}

const LAT = {
  а: 'a', б: 'b', в: 'v', г: 'g', ґ: 'g', д: 'd', е: 'e', є: 'e', ж: 'zh', з: 'z', и: 'i', і: 'i', ї: 'i', й: 'y', к: 'k', л: 'l', м: 'm', н: 'n', о: 'o', п: 'p', р: 'r', с: 's', т: 't', у: 'u',
  ф: 'f', х: 'h', ц: 'c', ч: 'ch', ш: 'sh', щ: 'sh', ы: 'y', ь: '', ъ: '', э: 'e', ю: 'yu', я: 'ya',
};
/** One letter for what sounds alike, so that "некстклауд" and "Nextcloud" meet. */
const sound = (s) => s.replace(/dzh/g, 'i').replace(/ph/g, 'f').replace(/ck|[cq]/g, 'k').replace(/x/g, 'ks').replace(/w/g, 'v').replace(/ou/g, 'au').replace(/[yj]/g, 'i').replace(/(.)\1+/g, '$1');
/** A Latin name typed in Cyrillic, as it is heard. */
export function byEar(q, name) {
  const l = [...bare(q)].map((c) => LAT[c] ?? c).join('');
  return l.length > 3 && l !== bare(q) && sound(bare(norm(name))).startsWith(sound(l)) ? 1 : null;
}

const KEYS = { ru: 'йцукенгшщзхъфывапролджэячсмитьбю', uk: 'йцукенгшщзхїфівапролджєячсмитьбю', en: "qwertyuiop[]asdfghjkl;'zxcvbnm,." };
/** The same keys with the other layout switched on: [] when there is nothing to switch. */
export function otherLayouts(text) {
  const s = String(text).toLowerCase();
  const swap = (from, to) => [...s].map((c) => { const i = KEYS[from].indexOf(c); return i < 0 ? c : KEYS[to][i]; }).join('');
  const pairs = /[a-z]/.test(s) ? [['en', 'ru'], ['en', 'uk']] : [['ru', 'en'], ['uk', 'en']];
  return [...new Set(pairs.map(([a, b]) => norm(swap(a, b))))].filter((x) => x && x !== norm(s));
}

/** The best of them: [{ r, key, … }] without what did not fit and without repeats of key. */
export function best(list, max) {
  const seen = new Set();
  return list.filter((x) => x.r !== null).sort((a, b) => a.r - b.r).filter((x) => !seen.has(x.key) && seen.add(x.key)).slice(0, max);
}
/** Of actions that differ only by their object three are enough: the next word narrows them. */
export function few(list, max = 3) {
  const n = {};
  return list.filter((x) => { n[x.name] = (n[x.name] || 0) + 1; return n[x.name] <= max; });
}
