// SPDX-License-Identifier: MPL-2.0
// Palette derivation (DSN-024): tokens/palette.derive.json lists colour roles that every
// palette (tokens/palettes/*) gets from its base roles by formula, so a palette stays a
// file of base colours (docs/design/palette-v2.md «Требование 1»). Used by tokens-build
// (code for every platform) and validate-tokens (layer rules, contrast).
//
// Recipe leaf: { "$derive": { "color": "{role}", "alpha": 0.5 | "{number.token}" } }.
// Result: the resolved colour with its alpha multiplied by `alpha`.

import { readFile } from 'node:fs/promises';
import path from 'node:path';
import { isRef, refPath, resolve } from './dtcg.mjs';

export const RECIPE_FILE = 'palette.derive.json';

const isObj = (v) => v !== null && typeof v === 'object' && !Array.isArray(v);
const round4 = (x) => Math.round(x * 10000) / 10000;
const hex = (components) => `#${components.map((c) => Math.round(c * 255).toString(16).padStart(2, '0')).join('')}`;

/**
 * Flattens a recipe tree into Map<path, {color, alpha, description}>; structural problems go
 * to `errors`.
 */
export function parseRecipe(tree, errors = [], file = RECIPE_FILE) {
  const out = new Map();
  const walk = (node, at) => {
    for (const [k, v] of Object.entries(node)) {
      if (k.startsWith('$')) continue;
      const p = [...at, k];
      if (!isObj(v)) {
        errors.push(`${file}: ${p.join('.')}: expected a group or a {"$derive": …} leaf`);
        continue;
      }
      if ('$derive' in v) {
        const d = v.$derive;
        if (!isObj(d) || !isRef(d.color)) errors.push(`${file}: ${p.join('.')}: $derive.color must be a reference to a colour role`);
        else if (!(isRef(d.alpha) || (typeof d.alpha === 'number' && d.alpha >= 0 && d.alpha <= 1)))
          errors.push(`${file}: ${p.join('.')}: $derive.alpha must be a number in [0, 1] or a reference to a number token`);
        else out.set(p.join('.'), { color: d.color, alpha: d.alpha, description: v.$description });
        continue;
      }
      walk(v, p);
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

/**
 * Computes the derived tokens for one merged token set (primitive + semantic + palette …).
 * Returns Map<path, token> in the shape of dtcg.flatten, with literal colour values.
 * `errors` collects targets that are not semantic colours and unresolvable inputs.
 */
export function derive(recipe, set, errors = [], label = RECIPE_FILE) {
  const out = new Map();
  for (const [p, r] of recipe) {
    const target = set.get(p);
    if (!target) {
      errors.push(`${label}: ${p} is not a token (the recipe may only derive existing semantic colours)`);
      continue;
    }
    if (target.type !== 'color') {
      errors.push(`${label}: ${p} is ${target.type}; only colours are derived`);
      continue;
    }
    const src = set.get(refPath(r.color));
    if (!src || src.type !== 'color') {
      errors.push(`${label}: ${p}: ${r.color} is not a colour token`);
      continue;
    }
    let alpha = r.alpha;
    if (isRef(alpha)) {
      const t = set.get(refPath(alpha));
      if (!t || t.type !== 'number') {
        errors.push(`${label}: ${p}: ${alpha} is not a number token`);
        continue;
      }
      alpha = resolve(set, refPath(alpha));
      if (!(alpha >= 0 && alpha <= 1)) {
        errors.push(`${label}: ${p}: ${r.alpha} = ${alpha} is outside [0, 1]`);
        continue;
      }
    }
    const c = resolve(set, refPath(r.color));
    const components = c.components.map(round4);
    const a = round4((c.alpha ?? 1) * alpha);
    out.set(p, {
      type: 'color',
      value: { colorSpace: 'srgb', components, hex: hex(components), ...(a !== 1 && { alpha: a }) },
      file: RECIPE_FILE,
      declaredType: 'color',
      description: r.description,
    });
  }
  return out;
}
