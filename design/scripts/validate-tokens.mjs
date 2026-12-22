// SPDX-License-Identifier: MPL-2.0
// Validates design/tokens (DSN-002):
//   1. DTCG structure, $type and literal values of every *.tokens.json;
//   2. every reference resolves, is type-compatible and acyclic — for each theme × density;
//   3. themes/* override only existing semantic tokens; density/* define identical token sets;
//   4. WCAG contrast of the pairs in tokens/contrast.pairs.json for every theme and palette.
// Usage: node scripts/validate-tokens.mjs [--report]   (no dependencies)

import { pathToFileURL } from 'node:url';
import { readFile, readdir } from 'node:fs/promises';
import path from 'node:path';
import { contrast, flatten, hexToRgb, over, resolve, validateSet } from './lib/dtcg.mjs';
import { DESIGN_DIR } from './lib/icons.mjs';
import { RECIPE_FILE, loadRecipe, paletteSets } from './lib/derive.mjs';

const TOKENS_DIR = path.join(DESIGN_DIR, 'tokens');

async function loadFile(dir, rel, errors) {
  const file = path.join(dir, rel);
  let tree;
  try {
    tree = JSON.parse(await readFile(file, 'utf8'));
  } catch (e) {
    errors.push(`${rel}: ${e.message}`);
    return new Map();
  }
  return flatten(tree, rel, errors);
}

const listFiles = async (dir, sub) =>
  (await readdir(path.join(dir, sub))).filter((f) => f.endsWith('.tokens.json')).sort();

const listOptional = async (dir, sub) => listFiles(dir, sub).catch((e) => (e.code === 'ENOENT' ? [] : Promise.reject(e)));

/**
 * One layer of a contrast stack: a colour token name, or (DSN-052, glass of
 * ADR-0258) a literal `{ "color": "#rrggbb", "alpha": a }`, a backdrop cap
 * `{ "cap": k }` (multiplies the sRGB-encoded values below it, as the glass
 * caps the brightness of what it covers) or a flat highlight
 * `{ "highlight": a }` (white at alpha a over what is below).
 */
export function layerColor(tokens, layer) {
  if (typeof layer === 'string') return resolve(tokens, layer);
  if (layer.color) return { components: hexToRgb(layer.color), alpha: layer.alpha ?? 1 };
  return null;
}

export const layerName = (layer) =>
  typeof layer === 'string'
    ? layer
    : layer.color
      ? `${layer.color}${layer.alpha != null && layer.alpha !== 1 ? ` ${Math.round(layer.alpha * 100)}%` : ''}`
      : layer.cap != null
        ? `cap ${layer.cap}`
        : `highlight ${layer.highlight}`;

/** Composites a stack of layers (top first) over an opaque backdrop. */
export function flattenStack(tokens, stack, backdrop) {
  let base = backdrop;
  for (const layer of [...stack].reverse()) {
    if (typeof layer === 'object' && layer.cap != null) base = base.map((c) => c * layer.cap);
    else if (typeof layer === 'object' && layer.highlight != null) base = over({ components: [1, 1, 1], alpha: layer.highlight }, base);
    else base = over(layerColor(tokens, layer), base);
  }
  return base;
}

export async function validate({ report = false, dir = TOKENS_DIR } = {}) {
  const errors = [];
  const load = (rel, errs) => loadFile(dir, rel, errs);
  const tokenFiles = (sub) => listFiles(dir, sub);
  const primitive = await load('primitive.tokens.json', errors);
  const semantic = await load('semantic.tokens.json', errors);
  const component = await load('component.tokens.json', errors);
  const themes = { dark: new Map() };
  for (const f of await tokenFiles('themes')) themes[f.replace('.tokens.json', '')] = await load(`themes/${f}`, errors);
  const densities = {};
  for (const f of await tokenFiles('density')) densities[f.replace('.tokens.json', '')] = await load(`density/${f}`, errors);
  // Palettes (palettes/*, DSN-017) override colour roles on top of the dark theme; they are
  // checked like themes: layer rules, resolution and contrast.
  // Roles listed in palette.derive.json are computed from each palette (DSN-024).
  const recipe = await loadRecipe(dir, errors);
  for (const f of await listOptional(dir, 'palettes')) {
    const pal = await load(`palettes/${f}`, errors);
    for (const [p, tok] of pal) {
      if (tok.type !== 'color') errors.push(`palettes/${f}: ${p}: palettes may only override colours`);
      else if (recipe.has(p)) errors.push(`palettes/${f}: ${p} is derived by ${RECIPE_FILE}; remove it from the palette`);
    }
    // Dark variant on top of the default theme, light variant (DSN-030) on top of themes/light.
    const name = f.replace('.tokens.json', '');
    const darkBase = new Map([...primitive, ...semantic]);
    const lightBase = new Map([...primitive, ...semantic, ...(themes.light ?? new Map())]);
    const before = errors.length;
    const { dark, light } = paletteSets(recipe, darkBase, lightBase, pal, errors, `palettes/${f}`);
    if (errors.length > before) continue;
    // Only semantic roles go into the theme layer (the sets also hold primitives).
    const roles = (set) => new Map([...set].filter(([p]) => semantic.has(p)));
    themes[`palette:${name}`] = roles(dark);
    if (light) themes[`palette:${name}-light`] = roles(light);
  }

  // Layer rules.
  for (const [name, t] of Object.entries(themes)) {
    for (const [p, tok] of t) {
      const base = semantic.get(p);
      if (!base) errors.push(`themes/${name}: ${p} does not exist in semantic.tokens.json (themes may only override)`);
      else if (base.type !== tok.type) errors.push(`themes/${name}: ${p} is ${tok.type}, semantic has ${base.type}`);
    }
  }
  const dnames = Object.keys(densities);
  if (!dnames.length) errors.push('density/: no density profiles');
  const ref = densities[dnames[0]] ?? new Map();
  for (const n of dnames) {
    const d = densities[n];
    for (const p of ref.keys()) if (!d.has(p)) errors.push(`density/${n}: missing ${p} (defined in density/${dnames[0]})`);
    for (const [p, t] of d) {
      if (!ref.has(p)) errors.push(`density/${n}: ${p} not defined in density/${dnames[0]}`);
      else if (ref.get(p).type !== t.type) errors.push(`density/${n}: ${p} type ${t.type} differs from density/${dnames[0]}`);
      if (t.type === 'color') errors.push(`density/${n}: ${p}: density profiles must not define colours`);
    }
  }
  const layers = { primitive, semantic, density: ref, component };
  const seen = new Map();
  for (const [layer, m] of Object.entries(layers)) {
    for (const p of m.keys()) {
      if (seen.has(p)) errors.push(`${p} is defined in both ${seen.get(p)} and ${layer} layers`);
      else seen.set(p, layer);
    }
  }

  // Resolve every theme × density combination.
  const sets = [];
  for (const [tn, theme] of Object.entries(themes)) {
    for (const [dn, density] of Object.entries(densities)) {
      const all = new Map([...primitive, ...semantic, ...theme, ...density, ...component]);
      const label = `[${tn}/${dn}]`;
      const errs = validateSet(all, label);
      // Same error repeats across combinations; keep the first occurrence of each message body.
      for (const e of errs) {
        const body = e.slice(label.length);
        if (!errors.some((x) => x.endsWith(body))) errors.push(e);
      }
      sets.push({ tn, dn, all });
    }
  }

  // Contrast — colours do not depend on density, so one combination per theme.
  const pairs = JSON.parse(await readFile(path.join(dir, 'contrast.pairs.json'), 'utf8')).pairs;
  // Lowering a pair below WCAG AA for normal text needs a written reason; nothing goes below 3:1.
  for (const pair of pairs) {
    const id = `${layerName(pair.fg)} on ${pair.bg.map(layerName).join(' / ')}`;
    if (!(typeof pair.min === 'number' && pair.min >= 3)) errors.push(`contrast.pairs.json: ${id}: min must be ≥ 3 (4.5 for normal text)`);
    else if (pair.min < 4.5 && !pair.note) errors.push(`contrast.pairs.json: ${id}: min ${pair.min} < 4.5 needs a "note" (large/inactive text or non-text UI)`);
    // A misspelt theme would switch the pair off without a word.
    for (const t of pair.themes ?? []) if (!themes[t]) errors.push(`contrast.pairs.json: ${id}: no theme "${t}"`);
  }
  const rows = [];
  if (!errors.length) {
    for (const [tn] of Object.entries(themes)) {
      const all = sets.find((s) => s.tn === tn).all;
      for (const pair of pairs) {
        if (pair.themes && !pair.themes.includes(tn)) continue;
        const backdrops = (pair.backdrops ?? [null]).map((h) => (h ? hexToRgb(h) : null));
        for (const bd of backdrops) {
          const bottom = layerColor(all, pair.bg.at(-1));
          if (!bd && (!bottom || (bottom.alpha ?? 1) < 1)) {
            errors.push(`contrast ${tn}: ${layerName(pair.bg.at(-1))} is translucent; add "backdrops" to the pair`);
            continue;
          }
          const bg = flattenStack(all, pair.bg, bd ?? [0, 0, 0]);
          const fg = over(layerColor(all, pair.fg), bg);
          const ratio = contrast(fg, bg);
          const fgName = layerName(pair.fg);
          const on = pair.bg.map(layerName).join(' / ') + (pair.backdrops ? ` over ${pair.backdrops[backdrops.indexOf(bd)]}` : '');
          rows.push({ theme: tn, fg: fgName, on, ratio, min: pair.min });
          if (ratio + 1e-9 < pair.min) errors.push(`contrast ${tn}: ${fgName} on ${on} = ${ratio.toFixed(2)}:1 < ${pair.min}:1`);
          // A pair that carries the figure the design decision computed must reproduce it (DSN-052).
          const expected = Array.isArray(pair.expect) ? pair.expect[backdrops.indexOf(bd)] : pair.expect;
          if (expected != null && Math.abs(Number(ratio.toFixed(2)) - expected) > 0.0001)
            errors.push(`contrast ${tn}: ${fgName} on ${on} = ${ratio.toFixed(2)}:1, the decision says ${expected}:1`);
        }
      }
    }
  }

  if (report) {
    console.log('| Тема | Текст | Фон | Контраст | Минимум |\n|---|---|---|---|---|');
    for (const r of rows) console.log(`| ${r.theme} | \`${r.fg}\` | \`${r.on}\` | ${r.ratio.toFixed(2)}:1 | ${r.min}:1 |`);
  }
  const count = primitive.size + semantic.size + component.size + ref.size;
  return { errors, count, combos: sets.length, pairs: rows.length };
}

async function main() {
  const { errors, count, combos, pairs } = await validate({ report: process.argv.includes('--report') });
  if (errors.length) {
    console.error(errors.join('\n'));
    console.error(`\ntokens:validate failed: ${errors.length} problem(s)`);
    process.exit(1);
  }
  console.log(`tokens:validate OK: ${count} tokens, ${combos} theme×density sets resolved, ${pairs} contrast checks ≥ AA`);
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) main();
