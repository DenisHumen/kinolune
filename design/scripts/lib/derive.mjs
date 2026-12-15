// SPDX-License-Identifier: MPL-2.0
// Palette derivation (DSN-024, DSN-030): tokens/palette.derive.json lists colour roles that
// every palette (tokens/palettes/*) gets from its base roles by formula, so a palette stays
// a file of six base colours (docs/design/palette-v2.md «Требование 1»). Used by
// tokens-build (code for every platform) and validate-tokens (layer rules, contrast).
//
// Recipe leaves (applied in file order; a leaf may use roles derived above it):
//   { "$derive": { "color": "{role}", "alpha": 0.5 | "{number.token}" } }
//       the colour with its alpha multiplied by `alpha`;
//   { "$derive": { "mix": ["{role}", "{role}" | "#rrggbb", 0.14], "alpha"?: … } }
//       `w` of the second colour mixed into the first in OKLab (CSS color-mix(in oklab));
//   { "$derive": { "contrast": ["{role}", "{role}", …], "on": "{role}" } }
//       the candidate with the highest WCAG contrast on `on` (labels on accents).
//
// Every palette also gets a light variant (`<name>-light`, lightVariant): its base roles are
// moved in OKLCH (hue kept: light background and surface, dark text, accents darkened until
// they reach WCAG AA on the light surfaces), then the same recipe runs on top of the light
// theme.

import { readFile } from 'node:fs/promises';
import path from 'node:path';
import { hexToRgb, isRef, refPath, resolve } from './dtcg.mjs';
import { ensureContrast, fromOklch, mixOklab, ratio, toOklch } from './oklch.mjs';

export const RECIPE_FILE = 'palette.derive.json';

/** Base roles of a palette (the six colours of palette-v2 plus optional statuses). */
export const BASE_ROLES = ['bg.base', 'bg.elevated', 'text.primary', 'text.secondary', 'accent.default', 'text.link'];
export const STATUS_ROLES = ['status.success', 'status.warning', 'status.danger'];

const isObj = (v) => v !== null && typeof v === 'object' && !Array.isArray(v);
const isHex = (v) => typeof v === 'string' && /^#[0-9a-fA-F]{6}$/.test(v);
const round4 = (x) => Math.round(x * 10000) / 10000;
const hex = (components) => `#${components.map((c) => Math.round(c * 255).toString(16).padStart(2, '0')).join('')}`;
const isAlpha = (a) => a === undefined || isRef(a) || (typeof a === 'number' && a >= 0 && a <= 1);

/**
 * Flattens a recipe tree into Map<path, {kind, …, description}>; structural problems go
 * to `errors`.
 */
export function parseRecipe(tree, errors = [], file = RECIPE_FILE) {
  const out = new Map();
  const walk = (node, at) => {
    for (const [k, v] of Object.entries(node)) {
      if (k.startsWith('$')) continue;
      const p = [...at, k];
      const id = p.join('.');
      if (!isObj(v)) {
        errors.push(`${file}: ${id}: expected a group or a {"$derive": …} leaf`);
        continue;
      }
      if (!('$derive' in v)) {
        walk(v, p);
        continue;
      }
      const d = v.$derive;
      const description = v.$description;
      if (isObj(d) && 'mix' in d) {
        const [a, b, w] = Array.isArray(d.mix) ? d.mix : [];
        if (!(Array.isArray(d.mix) && d.mix.length === 3 && isRef(a) && (isRef(b) || isHex(b)) && typeof w === 'number' && w >= 0 && w <= 1))
          errors.push(`${file}: ${id}: $derive.mix must be ["{role}", "{role}" | "#rrggbb", weight in [0, 1]]`);
        else if (!isAlpha(d.alpha)) errors.push(`${file}: ${id}: $derive.alpha must be a number in [0, 1] or a reference to a number token`);
        else out.set(id, { kind: 'mix', a, b, w, alpha: d.alpha ?? 1, description });
      } else if (isObj(d) && 'contrast' in d) {
        if (!(Array.isArray(d.contrast) && d.contrast.length >= 2 && d.contrast.every(isRef) && isRef(d.on)))
          errors.push(`${file}: ${id}: $derive.contrast must be a list of two or more role references with "on": "{role}"`);
        else out.set(id, { kind: 'contrast', candidates: d.contrast, on: d.on, description });
      } else if (!isObj(d) || !isRef(d.color)) errors.push(`${file}: ${id}: $derive.color must be a reference to a colour role`);
      else if (d.alpha === undefined || !isAlpha(d.alpha))
        errors.push(`${file}: ${id}: $derive.alpha must be a number in [0, 1] or a reference to a number token`);
      else out.set(id, { kind: 'alpha', color: d.color, alpha: d.alpha, description });
    }
  };
  if (isObj(tree)) walk(tree, []);
  return out;
}

/** Loads the recipe from a tokens dir; a missing file is an empty recipe. */
export async function loadRecipe(dir, errors = []) {
  let text;
  try {
    text = await readFile(path.join(dir, RECIPE_FILE), 'utf8');
  } catch (e) {
    if (e.code === 'ENOENT') return new Map();
    throw e;
  }
  try {
    return parseRecipe(JSON.parse(text), errors);
  } catch (e) {
    errors.push(`${RECIPE_FILE}: ${e.message}`);
    return new Map();
  }
}

/** A literal colour token value. */
export function colourValue(components, alpha = 1) {
  const c = components.map(round4);
  const a = round4(alpha);
  return { colorSpace: 'srgb', components: c, hex: hex(c), ...(a !== 1 && { alpha: a }) };
}

const colourToken = (value, description, file = RECIPE_FILE) => ({ type: 'color', value, file, declaredType: 'color', description });

/**
 * Computes the derived tokens for one merged token set (primitive + semantic + palette …).
 * Returns Map<path, token> in the shape of dtcg.flatten, with literal colour values. Leaves
 * see the roles derived before them. Roles in `pinned` keep the value they have in `set`.
 * `errors` collects targets that are not semantic colours and unresolvable inputs.
 */
export function derive(recipe, set, errors = [], label = RECIPE_FILE, pinned = new Set()) {
  const out = new Map();
  const work = new Map(set);
  const colour = (p, ref) => {
    const src = work.get(refPath(ref));
    if (!src || src.type !== 'color') {
      errors.push(`${label}: ${p}: ${ref} is not a colour token`);
      return null;
    }
    return resolve(work, refPath(ref));
  };
  const number = (p, a) => {
    if (!isRef(a)) return a;
    const t = work.get(refPath(a));
    if (!t || t.type !== 'number') {
      errors.push(`${label}: ${p}: ${a} is not a number token`);
      return null;
    }
    const v = resolve(work, refPath(a));
    if (!(v >= 0 && v <= 1)) {
      errors.push(`${label}: ${p}: ${a} = ${v} is outside [0, 1]`);
      return null;
    }
    return v;
  };
  for (const [p, r] of recipe) {
    if (pinned.has(p)) continue;
    const target = work.get(p);
    if (!target) {
      errors.push(`${label}: ${p} is not a token (the recipe may only derive existing semantic colours)`);
      continue;
    }
    if (target.type !== 'color') {
      errors.push(`${label}: ${p} is ${target.type}; only colours are derived`);
      continue;
    }
    let value;
    if (r.kind === 'alpha') {
      const c = colour(p, r.color);
      const a = number(p, r.alpha);
      if (!c || a === null) continue;
      value = colourValue(c.components, (c.alpha ?? 1) * a);
    } else if (r.kind === 'mix') {
      const a = colour(p, r.a);
      const b = isHex(r.b) ? { components: hexToRgb(r.b) } : colour(p, r.b);
      const alpha = number(p, r.alpha);
      if (!a || !b || alpha === null) continue;
      value = colourValue(mixOklab(a.components, b.components, r.w), alpha);
    } else {
      const on = colour(p, r.on);
      const cands = r.candidates.map((c) => colour(p, c));
      if (!on || cands.some((c) => !c)) continue;
      const best = cands.reduce((x, y) => (ratio(y.components, on.components) > ratio(x.components, on.components) ? y : x));
      value = colourValue(best.components, best.alpha ?? 1);
    }
    const tok = colourToken(value, r.description);
    out.set(p, tok);
    work.set(p, tok);
  }
  return out;
}

const rgbOf = (set, p) => resolve(set, p).components;

/**
 * Base roles of the light variant of a palette, from its derived dark set (OKLCH, hue kept):
 * background L 0.965 and surface L 0.995 with a trace of the palette's chroma, text L 0.22,
 * muted text L 0.45, accents and statuses darkened until they reach 4.5:1 on both light
 * surfaces. `bg.sunken` (behind video) stays the dark one. Returns Map<path, token>.
 */
export function lightVariant(dark, file) {
  const lch = (p) => toOklch(rgbOf(dark, p));
  const [, cBg, hBg] = lch('bg.base');
  const [, cSurf, hSurf] = lch('bg.elevated');
  const [, cText, hText] = lch('text.primary');
  const [, cMuted, hMuted] = lch('text.secondary');
  const bg = fromOklch([0.965, Math.min(cBg * 1.2, 0.014), hBg]);
  const surface = fromOklch([0.995, Math.min(cSurf, 0.006), hSurf]);
  const text = fromOklch([0.22, Math.min(cText * 1.5, 0.02), hText]);
  const muted = ensureContrast(fromOklch([0.48, Math.min(cMuted, 0.03), hMuted]), [bg, surface], 4.6);
  const darken = (p, min = 4.6) => ensureContrast(rgbOf(dark, p), [bg, surface], min);
  const out = new Map();
  const put = (p, rgb, d) => out.set(p, colourToken(colourValue(rgb), d, file));
  put('bg.base', bg, 'light variant: bg L 0.965');
  put('bg.elevated', surface, 'light variant: surface L 0.995');
  put('text.primary', text, 'light variant: text L 0.22');
  put('text.secondary', muted, 'light variant: muted L ≈ 0.48, ≥ 4.6:1');
  put('accent.default', darken('accent.default'), 'light variant: accent darkened to ≥ 4.6:1');
  put('text.link', darken('text.link'), 'light variant: accent 2 darkened to ≥ 4.6:1');
  for (const p of STATUS_ROLES) put(p, darken(p), 'light variant: status darkened to ≥ 4.6:1');
  out.set('bg.sunken', { ...dark.get('bg.sunken'), file });
  return out;
}

/**
 * The dark and light token sets of one palette file: `darkBase` / `lightBase` are the merged
 * sets of the default dark and the light theme (primitive + semantic + theme + …), `pal` the
 * palette's own tokens. Returns {dark, light} (Map<path, token>, derived roles included).
 */
export function paletteSets(recipe, darkBase, lightBase, pal, errors = [], label = RECIPE_FILE) {
  const dark = new Map([...darkBase, ...pal]);
  for (const [p, tok] of derive(recipe, dark, errors, label)) dark.set(p, tok);
  if (errors.length) return { dark, light: null };
  const base = lightVariant(dark, label);
  const light = new Map([...lightBase, ...base]);
  for (const [p, tok] of derive(recipe, light, errors, `${label} (light)`, new Set(base.keys()))) light.set(p, tok);
  return { dark, light };
}
