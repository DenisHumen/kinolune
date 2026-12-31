// SPDX-License-Identifier: MPL-2.0
// Token code generation and CI gates (DSN-003): `npm test` in design/.

import assert from 'node:assert/strict';
import { test } from 'node:test';
import { cp, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { validate } from '../validate-tokens.mjs';
import { generateAll, staleTargets, TARGETS } from '../tokens-build.mjs';
import { buildModel, TOKENS_DIR } from '../lib/tokens-model.mjs';
import { emitSwift } from '../lib/emit-swift.mjs';
import { emitKotlin } from '../lib/emit-kotlin.mjs';
import { emitCss } from '../lib/emit-css.mjs';
import { emitDart } from '../lib/emit-dart.mjs';
import { derive, parseRecipe } from '../lib/derive.mjs';
import { flatten, hexToRgb } from '../lib/dtcg.mjs';
import { toOklch } from '../lib/oklch.mjs';

/** Copies design/tokens to a temp dir, lets `edit` change one JSON file, runs `fn(dir)`. */
async function withTokens(file, edit, fn) {
  const dir = await mkdtemp(path.join(tmpdir(), 'pa-tokens-'));
  try {
    await cp(TOKENS_DIR, dir, { recursive: true });
    const f = path.join(dir, file);
    const json = JSON.parse(await readFile(f, 'utf8'));
    edit(json);
    await writeFile(f, JSON.stringify(json));
    return await fn(dir);
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
}

const srgb = (hex, alpha) => ({
  colorSpace: 'srgb',
  components: [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16) / 255),
  hex,
  ...(alpha !== undefined && { alpha }),
});

test('committed token code is up to date for every platform', async () => {
  const stale = await staleTargets(await generateAll());
  assert.deepEqual(stale.map((o) => o.lang), []);
  assert.deepEqual(TARGETS.map((t) => t.lang), ['Dart', 'Swift', 'Kotlin', 'CSS', 'CSS (admin)', 'CSS (installer)']);
});

test('changing a token without regenerating makes every output stale', async () => {
  await withTokens('primitive.tokens.json', (j) => { j.color.lune['600'].$value = srgb('#00787e'); }, async (dir) => {
    const outputs = await generateAll(dir);
    const stale = await staleTargets(outputs);
    assert.deepEqual(stale.map((o) => o.lang), ['Dart', 'Swift', 'Kotlin', 'CSS', 'CSS (admin)', 'CSS (installer)']);
    const byLang = Object.fromEntries(outputs.map((o) => [o.lang, o.content]));
    assert.match(byLang.Dart, /accentDefault = Color\(0xFF00787E\)/);
    assert.match(byLang.Swift, /accentDefault: Color = Color\(paRGB: 0x00787E\)/);
    assert.match(byLang.Kotlin, /accentDefault: Int = 0xFF00787E\.toInt\(\)/);
    assert.match(byLang.CSS, /--pa-accent-default: #00787e;/);
  });
});

test('a text pair below 4.5:1 fails validation', async () => {
  await withTokens('semantic.tokens.json', (j) => { j.text.secondary.$value = srgb('#ffffff', 0.3); }, async (dir) => {
    const { errors } = await validate({ dir });
    assert.ok(errors.some((e) => /^contrast dark: text\.secondary on bg\.base = .* < 4\.5:1/.test(e)), errors.join('\n'));
  });
});

test('lowering a contrast minimum needs a note and never goes below 3:1', async () => {
  await withTokens('contrast.pairs.json', (j) => { j.pairs[0].min = 3; j.pairs[1].min = 2; }, async (dir) => {
    const errs = (await validate({ dir })).errors.join('\n');
    assert.match(errs, /text\.primary on bg\.base: min 3 < 4\.5 needs a "note"/);
    assert.match(errs, /text\.primary on bg\.elevated: min must be ≥ 3/);
  });
});

test('model splits tokens by theme and density; platforms share the shape', async () => {
  const m = await buildModel();
  assert.deepEqual(m.themes, ['dark', 'light']);
  assert.deepEqual(m.densities, ['desktop', 'phone', 'tablet', 'tv']);
  assert.ok(m.byTheme.some((e) => e.p === 'bg.base'));
  assert.ok(m.byDensity.some((e) => e.p === 'type.body'));
  assert.ok(m.constant.some((e) => e.p === 'accent.default'));
  const swift = emitSwift(m);
  const kotlin = emitKotlin(m);
  for (const e of [...m.constant, ...m.byTheme, ...m.byDensity].slice(0, 20)) {
    const name = e.p.split(/[.-]/).map((s, i) => (i ? s[0].toUpperCase() + s.slice(1) : s)).join('');
    assert.ok(swift.includes(` ${name}:`), `Swift misses ${name}`);
    assert.ok(kotlin.includes(` ${name}:`), `Kotlin misses ${name}`);
  }
  assert.match(swift, /static let tv = PaDensity\(/);
  assert.match(kotlin, /val tv = PaDensity\(/);
});

test('CSS: defaults on :root, overrides by data attributes, composite values', async () => {
  const css = emitCss(await buildModel());
  assert.match(css, /:root,\n\[data-theme="dark"\] \{\n {2}color-scheme: dark;/);
  assert.match(css, /\[data-theme="light"\] \{/);
  assert.match(css, /:root,\n\[data-density="desktop"\] \{/);
  assert.match(css, /\[data-density="tv"\] \{[^}]*--pa-type-body: 500 29px\/1\.241 "Inter", system-ui, sans-serif;/);
  assert.match(css, /--pa-type-timecode-font-feature-settings: "tnum";/);
  assert.match(css, /--pa-scrim-bottom: linear-gradient\(to top, #000000d9 0%, #00000000 100%\);/);
});

test('palettes override colour roles in CSS only and are contrast-checked', async () => {
  const m = await buildModel();
  const pal = m.palettes.find((x) => x.name === 'bordeaux-graphite');
  assert.ok(pal, 'palettes/bordeaux-graphite.tokens.json is loaded');
  assert.deepEqual(m.themes, ['dark', 'light'], 'palettes are not themes');
  const css = emitCss(m);
  assert.match(css, /\[data-palette="bordeaux-graphite"\] \{[^}]*--pa-bg-base: #161214;/);
  assert.match(css, /\[data-palette="bordeaux-graphite"\] \{[^}]*--pa-accent-default: #c27580;/);
  // Component tokens that point at a role follow the palette.
  assert.match(css, /\[data-palette="bordeaux-graphite"\] \{[^}]*--pa-dialog-bg: /);
  await withTokens('palettes/bordeaux-graphite.tokens.json', (j) => { j.text.secondary.$value = srgb('#3a3236'); }, async (dir) => {
    const { errors } = await validate({ dir });
    assert.ok(errors.some((e) => /^contrast palette:bordeaux-graphite: text\.secondary on bg\.base/.test(e)), errors.join('\n'));
  });
  await withTokens('palettes/bordeaux-graphite.tokens.json', (j) => { j.motion = { $type: 'duration', x: { $value: { value: 1, unit: 'ms' } } }; }, async (dir) => {
    const { errors } = await validate({ dir });
    assert.ok(errors.some((e) => /palettes may only override colours/.test(e)), errors.join('\n'));
  });
});

test('names that are keywords on a platform are rejected', () => {
  const model = { themes: ['dark'], densities: ['tv'], byTheme: [], byDensity: [], constant: [{ p: 'default', type: 'number', value: 1 }] };
  assert.throws(() => emitSwift(model), /reserved word/);
  model.constant[0].p = 'object';
  assert.throws(() => emitKotlin(model), /reserved word/);
});

test('glass is derived from each palette: swapping one palette file changes it (DSN-024)', async () => {
  const dir = await mkdtemp(path.join(tmpdir(), 'pa-tokens-'));
  try {
    await cp(TOKENS_DIR, dir, { recursive: true });
    // A second palette that differs from bordeaux-graphite only in page, surface and text.
    const src = JSON.parse(await readFile(path.join(dir, 'palettes/bordeaux-graphite.tokens.json'), 'utf8'));
    src.bg.base.$value = srgb('#0c1016');
    src.bg.elevated.$value = srgb('#121820');
    src.text.primary.$value = srgb('#e6eef7');
    await writeFile(path.join(dir, 'palettes/test-blue.tokens.json'), JSON.stringify(src));
    assert.deepEqual((await validate({ dir })).errors, []);

    const m = await buildModel(dir);
    const glass = (name) => Object.fromEntries(m.palettes.find((x) => x.name === name).entries.filter((e) => e.p.startsWith('glass.')).map((e) => [e.p, e.value]));
    const red = glass('bordeaux-graphite');
    const blue = glass('test-blue');
    // tint = page bg @ opacity (DSN-034), fallback = surface + 5 % text, solid (ADR-0258), rim and sheen = text.
    assert.equal(red['glass.thin.tint'].hex, '#161214');
    assert.equal(blue['glass.thin.tint'].hex, '#0c1016');
    assert.equal(blue['glass.thin.tint'].alpha, 0.38);
    assert.equal(blue['glass.regular.tint'].alpha, 0.46);
    assert.equal(blue['glass.thick.fallback'].hex, '#1a2129');
    assert.equal(blue['glass.thick.fallback'].alpha ?? 1, 1);
    assert.equal(red['glass.regular.highlight'].hex, '#efe6e6');
    assert.equal(blue['glass.regular.highlight'].hex, '#e6eef7');
    assert.equal(blue['glass.regular.sheen'].hex, '#e6eef7');
    // The shadow (a composite) follows its derived colour (bg.sunken, from the page bg).
    assert.equal(red['glass.thick.shadow'].color.hex, '#0e0b0d');
    assert.notEqual(blue['glass.thick.shadow'].color.hex, '#0e0b0d');
    // Everything not derived from page/surface/text is the same in both palettes.
    for (const p of Object.keys(red)) {
      if (/\.(tint|fallback|highlight|sheen|shadow-color|shadow)$/.test(p)) assert.notDeepEqual(red[p], blue[p], p);
      else assert.deepEqual(red[p], blue[p], p);
    }

    const dart = emitDart(m);
    assert.match(dart, /static const bordeauxGraphite = PaGlassScheme\._\(\n {4}thin: PaGlassTokens\([^)]*tint: Color\(0x61161214\)/);
    assert.match(dart, /static const testBlue = PaGlassScheme\._\(\n {4}thin: PaGlassTokens\([^)]*tint: Color\(0x610C1016\)/);
    // Other palettes of the repo (graphite-silver, DSN-036) may sit between them.
    assert.match(dart, /'bordeaux-graphite': bordeauxGraphite, 'bordeaux-graphite-light': bordeauxGraphiteLight, [^}]*'test-blue': testBlue, 'test-blue-light': testBlueLight/);
    const css = emitCss(m);
    assert.match(css, /\[data-palette="test-blue"\] \{[^}]*--pa-glass-thin-tint: #0c101661;/);
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
});

test('every palette is a full colour scheme with a light variant, derived in OKLab/OKLCH (DSN-030)', async () => {
  const m = await buildModel();
  const dark = m.palettes.find((x) => x.name === 'bordeaux-graphite');
  const light = m.palettes.find((x) => x.name === 'bordeaux-graphite-light');
  assert.equal(dark.brightness, 'dark');
  assert.equal(light.brightness, 'light');
  assert.equal(light.of, 'bordeaux-graphite');
  const val = (pl, p) => pl.entries.find((e) => e.p === p)?.value;
  // Base roles come from the file; the rest is derived.
  assert.equal(val(dark, 'bg.base').hex, '#161214');
  assert.equal(val(dark, 'accent.default').hex, '#c27580');
  assert.equal(val(dark, 'text.on-accent').hex, '#161214', 'the dark label reads better on the bordeaux accent');
  assert.equal(val(dark, 'focus.ring').hex, '#c27580');
  assert.equal(val(dark, 'button.primary.bg').hex, '#c27580', 'component tokens follow the palette');
  // The light variant keeps the hues: a warm off-white, dark text, a deeper accent.
  const L = (hex) => toOklch(hexToRgb(hex))[0];
  assert.ok(L(val(light, 'bg.base').hex) > 0.95);
  assert.ok(L(val(light, 'text.primary').hex) < 0.3);
  assert.ok(L(val(light, 'accent.default').hex) < L('#c27580'));
  assert.ok(Math.abs(toOklch(hexToRgb(val(light, 'accent.default').hex))[2] - toOklch(hexToRgb('#c27580'))[2]) < 6, 'accent hue kept');
  assert.equal(val(light, 'bg.sunken').hex, val(dark, 'bg.sunken').hex, 'behind video stays dark');
  // Both variants are contrast-checked.
  const { errors, pairs } = await validate();
  assert.deepEqual(errors, []);
  assert.ok(pairs > 100);
  const dart = emitDart(m);
  assert.match(dart, /static const bordeauxGraphiteLight = PaColorScheme\._\(\n {4}brightness: Brightness\.light,/);
  assert.match(dart, /final class PaPalette \{/);
  assert.match(dart, /dark: PaColorScheme\.bordeauxGraphite,\n {4}light: PaColorScheme\.bordeauxGraphiteLight,/);
  assert.match(dart, /\n  final Color accentDefault;/, 'palette-dependent constants are scheme fields too');
  await withTokens('palettes/bordeaux-graphite.tokens.json', (j) => { j.accent.default.$value = srgb('#5a3036'); }, async (dir) => {
    const { errors: e } = await validate({ dir });
    assert.ok(e.some((x) => /contrast palette:bordeaux-graphite: (focus\.ring|state\.watched|text\.on-accent)/.test(x)), e.join('\n'));
  });
});

test('«Графит и серебро» is neutral: no burgundy in surfaces, glass, buttons (DSN-036)', async () => {
  const m = await buildModel();
  const dark = m.palettes.find((x) => x.name === 'graphite-silver');
  const light = m.palettes.find((x) => x.name === 'graphite-silver-light');
  assert.ok(dark && light, 'palettes/graphite-silver.tokens.json gives a dark and a light variant');
  const val = (pl, p) => pl.entries.find((e) => e.p === p)?.value;
  const chroma = (hex) => toOklch(hexToRgb(hex))[1];
  // Surfaces, text, glass and the primary button stay grey (OKLCH chroma ≤ 0.02).
  for (const pl of [dark, light]) {
    for (const p of ['bg.base', 'bg.elevated', 'bg.elevated-2', 'text.primary', 'text.secondary', 'accent.default', 'accent.subtle', 'button.primary.bg', 'button.primary.label', 'glass.thin.tint', 'glass.regular.tint', 'glass.thick.tint', 'glass.regular.fallback']) {
      assert.ok(chroma(val(pl, p).hex) <= 0.02, `${pl.name} ${p} ${val(pl, p).hex} is neutral`);
    }
  }
  // Silver primary button with a graphite label (Apple TV style).
  assert.equal(val(dark, 'button.primary.bg').hex, '#c9ced6');
  assert.equal(val(dark, 'button.primary.label').hex, '#111214');
});

test('recipe forms: mix in OKLab and the best-contrast pick', () => {
  const errors = [];
  const recipe = parseRecipe({
    m: { $derive: { mix: ['{a}', '#000000', 0.5] } },
    c: { $derive: { contrast: ['{a}', '{b}'], on: '{a}' } },
    bad: { $derive: { mix: ['{a}', 'red', 2] } },
    bad2: { $derive: { contrast: ['{a}'], on: '{a}' } },
  }, errors);
  assert.match(errors.join('\n'), /bad: \$derive\.mix must be/);
  assert.match(errors.join('\n'), /bad2: \$derive\.contrast must be/);
  const set = flatten({ a: { $type: 'color', $value: srgb('#ffffff') }, b: { $type: 'color', $value: srgb('#000000') }, m: { $type: 'color', $value: srgb('#123456') }, c: { $type: 'color', $value: srgb('#123456') } }, 't', []);
  const out = derive(recipe, set);
  assert.equal(out.get('m').value.hex, '#636363', 'OKLab midpoint of white and black');
  assert.equal(out.get('c').value.hex, '#000000', 'black reads best on white');
});

test('the recipe owns derived roles: a palette may not set them, the opacity token drives the tint', async () => {
  await withTokens('palettes/bordeaux-graphite.tokens.json', (j) => { j.glass = { thin: { tint: { $type: 'color', $value: srgb('#251c1f', 0.4) } } }; }, async (dir) => {
    const { errors } = await validate({ dir });
    assert.ok(errors.some((e) => /glass\.thin\.tint is derived by palette\.derive\.json/.test(e)), errors.join('\n'));
  });
  await withTokens('semantic.tokens.json', (j) => { j.glass.regular.opacity.$value = 0.6; }, async (dir) => {
    const m = await buildModel(dir);
    const tint = m.palettes[0].entries.find((e) => e.p === 'glass.regular.tint').value;
    assert.equal(tint.alpha, 0.6);
  });
});

test('recipe errors: bad formulas and targets are reported', () => {
  const errors = [];
  const recipe = parseRecipe({
    a: { $derive: { color: '#fff', alpha: 0.5 } },
    b: { $derive: { color: '{c}', alpha: 2 } },
    g: { ok: { $derive: { color: '{c}', alpha: '{n}' } }, nope: { $derive: { color: '{c}', alpha: 0.5 } }, num: { $derive: { color: '{c}', alpha: 0.5 } } },
  }, errors);
  assert.match(errors.join('\n'), /a: \$derive\.color must be a reference/);
  assert.match(errors.join('\n'), /b: \$derive\.alpha must be a number in \[0, 1\]/);
  const set = flatten({
    c: { $type: 'color', $value: srgb('#102030', 0.5) },
    n: { $type: 'number', $value: 0.5 },
    g: { ok: { $type: 'color', $value: '{c}' }, num: { $type: 'number', $value: 1 } },
  }, 't', []);
  const derr = [];
  const out = derive(recipe, set, derr);
  assert.deepEqual(out.get('g.ok').value, { colorSpace: 'srgb', components: srgb('#102030').components.map((x) => Math.round(x * 10000) / 10000), hex: '#102030', alpha: 0.25 });
  assert.match(derr.join('\n'), /g\.nope is not a token/);
  assert.match(derr.join('\n'), /g\.num is number; only colours are derived/);
});

test('motion tokens become one PaMotionTokens set; a token edit changes it (DSN-025)', async () => {
  const dart = emitDart(await buildModel());
  // The palette-v2 hover rules and the duration scale are all there.
  assert.match(dart, /final class PaMotionTokens \{/);
  assert.match(dart, /durationInstant: Duration\(milliseconds: 100\),/);
  assert.match(dart, /durationFast: Duration\(milliseconds: 200\),/);
  assert.match(dart, /durationNormal: Duration\(milliseconds: 300\),/);
  assert.match(dart, /durationSlow: Duration\(milliseconds: 500\),/);
  assert.match(dart, /curveEmphasized: Cubic\(0\.2, 0\.0, 0\.0, 1\.0\),/);
  assert.match(dart, /previewDelay: Duration\(milliseconds: 3000\),/);
  assert.match(dart, /dimTransition: PaTransition\(duration: Duration\(milliseconds: 500\), delay: Duration\(milliseconds: 0\), curve: Cubic\(0\.4, 0\.0, 1\.0, 1\.0\)\),/);
  assert.match(dart, /focusDamping: 0\.8,/);
  assert.match(dart, /PaMotionTokens copyWith\(\{/);
  // Every motion token is in the set, and also stays a PaTokens constant (API of 0.1).
  const m = await buildModel();
  for (const e of m.constant.filter((x) => x.p.startsWith('motion.'))) {
    assert.match(dart, new RegExp(`/// \`${e.p.replaceAll('.', '\\.')}\`\\n  final `), e.p);
  }
  assert.match(dart, /static const Duration motionPreviewDelay = Duration\(milliseconds: 3000\);/);
  // Changing the JSON is all it takes to change the generated value.
  await withTokens('semantic.tokens.json', (j) => { j.motion.preview.delay.$value = { value: 2500, unit: 'ms' }; j.motion.duration.fast.$value = { value: 180, unit: 'ms' }; }, async (dir) => {
    const out = emitDart(await buildModel(dir));
    assert.match(out, /previewDelay: Duration\(milliseconds: 2500\),/);
    assert.match(out, /durationFast: Duration\(milliseconds: 180\),/);
  });
  // Every platform gets the new tokens.
  const outputs = Object.fromEntries((await generateAll()).map((o) => [o.lang, o.content]));
  assert.match(outputs.CSS, /--pa-motion-preview-delay: 3000ms;/);
  assert.match(outputs.Swift, /motionPreviewDelay/);
  assert.match(outputs.Kotlin, /motionPreviewDelay/);
});

// DSN-052: glass layers of ADR-0258 in the contrast stack.
test('a contrast stack composites literal colours, a backdrop cap and a highlight', async () => {
  const { flattenStack } = await import('../validate-tokens.mjs');
  const close = (a, b) => a.every((x, i) => Math.abs(x - b[i]) < 1e-9);
  assert.ok(close(flattenStack(new Map(), [{ cap: 0.5 }], [1, 1, 1]), [0.5, 0.5, 0.5]));
  assert.ok(close(flattenStack(new Map(), [{ highlight: 0.1 }], [0, 0, 0]), [0.1, 0.1, 0.1]));
  // top first: a black veil at 50 % over a capped white backdrop
  assert.ok(close(flattenStack(new Map(), [{ color: '#000000', alpha: 0.5 }, { cap: 0.6 }], [1, 1, 1]), [0.3, 0.3, 0.3]));
});

// DSN-052: every figure of the council's table is pinned; the gate notices each kind of change.
test('a broken glass pair fails the gate', async () => {
  const pair = (j, color, alpha) => j.pairs.find((p) => p.themes === undefined && p.fg.color === color && p.bg.length === 2 && p.bg[1].alpha === alpha && p.bg[0].alpha === 0.16);
  const broken = async (edit, expected) =>
    withTokens('contrast.pairs.json', edit, async (dir) => {
      const { errors } = await validate({ dir });
      assert.ok(errors.some((e) => expected.test(e)), errors.join('\n') || 'no error');
    });
  // a thinner veil: the figure of the decision is not reproduced
  await broken((j) => { pair(j, '#1A1A1B', 0.82).bg[1].alpha = 0.7; }, /the decision says 8\.37:1/);
  // a coloured light status on a selected row of light glass is what the decision forbids
  await broken((j) => {
    const p = pair(j, '#1A1A1B', 0.82);
    Object.assign(p, { fg: { color: '#2F6E42' }, min: 3, note: 'x' });
    delete p.expect;
  }, /#2F6E42 on .* = 2\.95:1 < 3:1/);
  await broken((j) => { j.pairs.at(-1).themes = ['palette:onix-light']; }, /no theme "palette:onix-light"/);
});

test('a pair with "themes" is checked only there', async () => {
  const all = (await validate()).pairs;
  await withTokens('contrast.pairs.json', (j) => { j.pairs.push({ fg: 'text.primary', bg: ['bg.base'], min: 4.5, themes: ['dark', 'light'] }); }, async (dir) => {
    assert.equal((await validate({ dir })).pairs, all + 2);
  });
});
