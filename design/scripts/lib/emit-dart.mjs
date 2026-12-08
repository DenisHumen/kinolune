// SPDX-License-Identifier: MPL-2.0
// Dart emitter (Flutter package pa_design): PaTokens, PaColorScheme.dark|light,
// PaDensity.tv|desktop|tablet|phone. The API predates DSN-003 and must stay stable.

import { camelName, checkNames, firstFamily, fontFeatures, toMs, toPx } from './tokens-model.mjs';

const PACKAGE = 'pa_design';

const dbl = (n) => {
  const s = String(Math.round(n * 10000) / 10000);
  return s.includes('.') || s.includes('e') ? s : `${s}.0`;
};
const color = (c) => {
  const a = Math.round((c.alpha ?? 1) * 255);
  const [r, g, b] = c.components.map((x) => Math.round(x * 255));
  return `Color(0x${[a, r, g, b].map((x) => x.toString(16).padStart(2, '0')).join('').toUpperCase()})`;
};
const ms = (d) => `Duration(milliseconds: ${toMs(d)})`;
const px = (d) => dbl(toPx(d));
const weight = (w) => `FontWeight.w${Math.round(w / 100) * 100}`;

const TYPE = {
  color: 'Color', dimension: 'double', number: 'double', duration: 'Duration', cubicBezier: 'Cubic',
  shadow: 'BoxShadow', gradient: 'LinearGradient', transition: 'PaTransition', typography: 'TextStyle',
  fontWeight: 'FontWeight', fontFamily: 'String',
};

function value(type, v, ext) {
  switch (type) {
    case 'color': return color(v);
    case 'dimension': return px(v);
    case 'number': return dbl(v);
    case 'duration': return ms(v);
    case 'cubicBezier': return `Cubic(${v.map(dbl).join(', ')})`;
    case 'fontWeight': return weight(v);
    case 'fontFamily': return `'${firstFamily(v)}'`;
    case 'shadow': {
      const s = Array.isArray(v) ? v[0] : v;
      return `BoxShadow(color: ${color(s.color)}, offset: Offset(${px(s.offsetX)}, ${px(s.offsetY)}), blurRadius: ${px(s.blur)}, spreadRadius: ${px(s.spread ?? { value: 0, unit: 'px' })})`;
    }
    case 'gradient':
      // Position 0 is the edge that carries text (bottom of a backdrop).
      return `LinearGradient(begin: Alignment.bottomCenter, end: Alignment.topCenter, colors: [${v.map((s) => color(s.color)).join(', ')}], stops: [${v.map((s) => dbl(s.position)).join(', ')}])`;
    case 'transition':
      return `PaTransition(duration: ${ms(v.duration)}, delay: ${ms(v.delay)}, curve: Cubic(${v.timingFunction.map(dbl).join(', ')}))`;
    case 'typography': {
      const size = toPx(v.fontSize);
      const feats = fontFeatures(ext);
      const ff = feats.length ? `, fontFeatures: [${feats.map((f) => (f === 'tnum' ? 'FontFeature.tabularFigures()' : `FontFeature('${f}')`)).join(', ')}]` : '';
      // Inter has an optical-size axis 14–32: follow the font size.
      const opsz = Math.min(32, Math.max(14, size));
      return `TextStyle(fontFamily: '${firstFamily(v.fontFamily)}', package: '${PACKAGE}', fontSize: ${dbl(size)}, fontWeight: ${weight(v.fontWeight)}, letterSpacing: ${px(v.letterSpacing)}, height: ${dbl(v.lineHeight)}${ff}, fontVariations: [FontVariation('opsz', ${dbl(opsz)})])`;
    }
    default:
      throw new Error(`no Dart mapping for $type ${type}`);
  }
}

/**
 * Liquid-glass material (DSN-024): `glass.<level>.<field>` tokens regrouped per colour
 * scheme and palette, so PaGlass gets one value object per level. Palettes are applied on
 * top of the default theme (as in tokens-model). Returns '' when there are no glass tokens.
 */
function emitGlass(model) {
  const list = [...model.constant, ...model.byTheme].filter((e) => e.p.startsWith('glass.'));
  if (!list.length) return '';
  const levels = [...new Set(list.map((e) => e.p.split('.')[1]))];
  const fieldsOf = (l) => list.filter((e) => e.p.split('.')[1] === l).map((e) => e.p.split('.').slice(2).join('.'));
  const fields = fieldsOf(levels[0]);
  for (const l of levels) {
    if (JSON.stringify([...fieldsOf(l)].sort()) !== JSON.stringify([...fields].sort())) throw new Error(`glass.${l} has different fields than glass.${levels[0]}`);
  }
  const tok = (l, f) => list.find((e) => e.p === `glass.${l}.${f}`);
  const variants = [
    ...model.themes.map((t) => ({ name: t, id: t, val: (e) => e.value ?? e.values[t] })),
    ...(model.palettes ?? []).map((pl) => ({
      name: pl.name,
      id: camelName(pl.name),
      val: (e) => pl.entries.find((x) => x.p === e.p)?.value ?? e.value ?? e.values[model.themes[0]],
    })),
  ];
  checkNames(variants.map((v) => [v.name, v.id]), new Set(['values', 'of']), 'PaGlassScheme name');
  const level = (v, l) => `PaGlassTokens(\n${fields.map((f) => `      ${camelName(f)}: ${value(tok(l, f).type, v.val(tok(l, f)), tok(l, f).ext)},`).join('\n')}\n    )`;
  return `
/// One level of the liquid-glass material (DSN-024): the \`glass.<level>.*\` tokens.
final class PaGlassTokens {
  const PaGlassTokens({
${fields.map((f) => `    required this.${camelName(f)},`).join('\n')}
  });

${fields.map((f) => `  /// \`glass.<level>.${f}\`\n  final ${TYPE[tok(levels[0], f).type]} ${camelName(f)};`).join('\n')}
}

/// Liquid-glass material per colour scheme and palette (DSN-024). Palette values are
/// derived from the palette's roles by design/tokens/palette.derive.json.
final class PaGlassScheme {
  const PaGlassScheme._({
${levels.map((l) => `    required this.${camelName(l)},`).join('\n')}
  });

${variants.map((v) => `  /// \`${v.name}\`\n  static const ${v.id} = PaGlassScheme._(\n${levels.map((l) => `    ${camelName(l)}: ${level(v, l)},`).join('\n')}\n  );`).join('\n\n')}

  static const values = <String, PaGlassScheme>{${variants.map((v) => `'${v.name}': ${v.id}`).join(', ')}};

${levels.map((l) => `  /// \`glass.${l}.*\`\n  final PaGlassTokens ${camelName(l)};`).join('\n')}
}
`;
}

/**
 * Motion tokens (DSN-025): every `motion.*` token as one value object, so PaMotion can take
 * a substituted set (tests, a later redesign) without touching code. `standard` holds the
 * values from design/tokens; `copyWith` swaps single tokens. Returns '' without motion tokens.
 */
function emitMotion(model) {
  const list = model.constant.filter((e) => e.p.startsWith('motion.'));
  if (!list.length) return '';
  const varying = [...model.byTheme, ...model.byDensity].filter((e) => e.p.startsWith('motion.'));
  if (varying.length) throw new Error(`${varying[0].p}: motion tokens must not depend on theme or density`);
  const f = list.map((e) => ({ e, name: camelName(e.p.slice('motion.'.length)), type: TYPE[e.type] }));
  checkNames(f.map((x) => [x.e.p, x.name]), new Set(['standard', 'copyWith']), 'PaMotionTokens field');
  return `
/// Motion tokens (DSN-025): durations, curves, focus spring, preview delay, neighbour
/// grey-out and rolling numbers. Read them through \`PaMotion.of(context)\`, which applies
/// Reduce Motion; [standard] is the set generated from design/tokens.
final class PaMotionTokens {
  const PaMotionTokens({
${f.map((x) => `    required this.${x.name},`).join('\n')}
  });

  /// The values from design/tokens.
  static const standard = PaMotionTokens(
${f.map((x) => `    ${x.name}: ${value(x.e.type, x.e.value, x.e.ext)},`).join('\n')}
  );

${f.map((x) => `  /// \`${x.e.p}\`\n  final ${x.type} ${x.name};`).join('\n')}

  /// A copy with some tokens replaced.
  PaMotionTokens copyWith({
${f.map((x) => `    ${x.type}? ${x.name},`).join('\n')}
  }) =>
      PaMotionTokens(
${f.map((x) => `        ${x.name}: ${x.name} ?? this.${x.name},`).join('\n')}
      );
}
`;
}

/**
 * Colour schemes (DSN-030): the themes (dark, light) and both variants of every palette
 * (`<name>`, `<name>-light`) as values of one class. Its fields are the tokens that depend on
 * the theme plus the theme-independent colour tokens a palette changes (accent, its label,
 * the deepest background…), so a widget never mixes PaTokens colours with a palette.
 * PaPalette pairs the variants of a palette with their glass.
 */
function emitColorScheme(model) {
  const pals = model.palettes ?? [];
  const COLOURISH = new Set(['color', 'shadow', 'gradient']);
  const extra = model.constant.filter((e) => COLOURISH.has(e.type) && pals.some((pl) => pl.entries.some((x) => x.p === e.p)));
  const list = [...model.byTheme, ...extra];
  const def = (e) => e.value ?? e.values[model.themes[0]];
  const variants = [
    ...model.themes.map((t) => ({ name: t, id: t, val: (e) => e.value ?? e.values[t] })),
    ...pals.map((pl) => ({ name: pl.name, id: camelName(pl.name), val: (e) => pl.entries.find((x) => x.p === e.p)?.value ?? def(e) })),
  ];
  checkNames(variants.map((v) => [v.name, v.id]), new Set(['values', 'of', 'brightness']), 'PaColorScheme name');
  const fields = list.map((e) => `  /// \`${e.p}\`\n  final ${TYPE[e.type]} ${camelName(e.p)};`).join('\n');
  const ctor = `  const PaColorScheme._({\n    required this.brightness,\n${list.map((e) => `    required this.${camelName(e.p)},`).join('\n')}\n  });`;
  const brightness = (v) => (v.name === 'light' || pals.find((pl) => pl.name === v.name)?.brightness === 'light' ? 'Brightness.light' : 'Brightness.dark');
  const consts = variants
    .map((v) => `  /// \`${v.name}\`\n  static const ${v.id} = PaColorScheme._(\n    brightness: ${brightness(v)},\n${list.map((e) => `    ${camelName(e.p)}: ${value(e.type, v.val(e), e.ext)},`).join('\n')}\n  );`)
    .join('\n\n');
  const palettes = [...new Set(pals.map((pl) => pl.of))];
  const palette = palettes.length
    ? `
/// A palette (design/tokens/palettes, DSN-030): its dark and light colour schemes and glass,
/// all derived from one file of base colours.
final class PaPalette {
  const PaPalette._({required this.name, required this.dark, required this.light, required this.glassDark, required this.glassLight});

${palettes
  .map((n) => {
    const d = pals.find((pl) => pl.of === n && pl.brightness === 'dark');
    const l = pals.find((pl) => pl.of === n && pl.brightness === 'light') ?? d;
    return `  /// \`${n}\`\n  static const ${camelName(n)} = PaPalette._(\n    name: '${n}',\n    dark: PaColorScheme.${camelName(d.name)},\n    light: PaColorScheme.${camelName(l.name)},\n    glassDark: PaGlassScheme.${camelName(d.name)},\n    glassLight: PaGlassScheme.${camelName(l.name)},\n  );`;
  })
  .join('\n\n')}

  static const values = <String, PaPalette>{${palettes.map((n) => `'${n}': ${camelName(n)}`).join(', ')}};

  /// File name of the palette (\`palettes/<name>.tokens.json\`).
  final String name;

  /// Dark variant (the app's default).
  final PaColorScheme dark;

  /// Light variant, derived from the same base colours.
  final PaColorScheme light;

  /// Glass of [dark].
  final PaGlassScheme glassDark;

  /// Glass of [light].
  final PaGlassScheme glassLight;

  /// The scheme for [brightness].
  PaColorScheme scheme(Brightness brightness) => brightness == Brightness.light ? light : dark;

  /// The glass for [brightness].
  PaGlassScheme glass(Brightness brightness) => brightness == Brightness.light ? glassLight : glassDark;
}
`
    : '';
  return `/// Tokens that depend on the colour theme or palette. Dark is the default (01 §4.1); TV is
/// always dark. Palettes (DSN-030) come in a dark and a light variant.
final class PaColorScheme {
${ctor}

${consts}

  static const values = <String, PaColorScheme>{${variants.map((v) => `'${v.name}': ${v.id}`).join(', ')}};

  /// Whether the scheme is dark or light.
  final Brightness brightness;

${fields}
}
${palette}`;
}

/** @param {import('./tokens-model.mjs').TokenModel} model */
export function emitDart(model) {
  const all = [...model.constant, ...model.byTheme, ...model.byDensity];
  for (const e of all) if (!TYPE[e.type]) throw new Error(`${e.p}: unsupported type ${e.type}`);
  checkNames(all.map((e) => [e.p, camelName(e.p)]), new Set(), 'Dart name');

  const cls = (className, doc, list, variants, extOf) => {
    const fields = list.map((e) => `  /// \`${e.p}\`\n  final ${TYPE[e.type]} ${camelName(e.p)};`).join('\n');
    const ctor = `  const ${className}._({\n${list.map((e) => `    required this.${camelName(e.p)},`).join('\n')}\n  });`;
    const consts = variants
      .map((v) => `  static const ${v} = ${className}._(\n${list.map((e) => `    ${camelName(e.p)}: ${value(e.type, e.values[v], extOf(e, v))},`).join('\n')}\n  );`)
      .join('\n\n');
    return `/// ${doc}\nfinal class ${className} {\n${ctor}\n\n${consts}\n\n  static const values = <String, ${className}>{${variants.map((v) => `'${v}': ${v}`).join(', ')}};\n\n${fields}\n}\n`;
  };

  return `// SPDX-License-Identifier: MPL-2.0
// GENERATED by design/scripts/tokens-build.mjs from design/tokens (W3C DTCG). Do not edit;
// change the JSON and run \`just design tokens\`.

// ignore_for_file: constant_identifier_names, lines_longer_than_80_chars

import 'package:flutter/widgets.dart';

/// Transition token (DTCG \`transition\`).
final class PaTransition {
  const PaTransition({required this.duration, required this.delay, required this.curve});
  final Duration duration;
  final Duration delay;
  final Curve curve;
}

/// Theme-independent, density-independent tokens.
abstract final class PaTokens {
${model.constant.map((e) => `  /// \`${e.p}\`\n  static const ${TYPE[e.type]} ${camelName(e.p)} = ${value(e.type, e.value, e.ext)};`).join('\n')}
}

${emitColorScheme(model)}
${cls('PaDensity', 'Tokens that depend on the density profile: tv (10-foot UI, 1920×1080 logical px), desktop, tablet, phone.', model.byDensity, model.densities, (e, d) => e.exts[d])}${emitGlass(model)}${emitMotion(model)}`;
}
