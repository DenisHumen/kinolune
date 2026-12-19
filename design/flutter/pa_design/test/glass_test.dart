// SPDX-License-Identifier: MPL-2.0
//
// DSN-024: the liquid-glass material. Goldens of the three levels in glass
// mode and in the opaque fallback; the fallback switches on by the
// performance profile, the «Reduce transparency» setting and high contrast;
// the tokens follow the scheme and the palette; no literal colours in the
// hand-written sources (same rule as the app's UI-003 lint).

import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_design/pa_design.dart';

/// Diagonal stripes of token colours: something busy for the blur to show.
class _Backdrop extends CustomPainter {
  const _Backdrop(this.colors);

  final List<Color> colors;

  @override
  void paint(Canvas canvas, Size size) {
    const w = 24.0;
    final paint = Paint();
    var i = 0;
    for (var x = -size.height; x < size.width; x += w, i++) {
      paint.color = colors[i % colors.length];
      canvas.drawPath(
        Path()
          ..moveTo(x, size.height)
          ..lineTo(x + w, size.height)
          ..lineTo(x + w + size.height, 0)
          ..lineTo(x + size.height, 0)
          ..close(),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_Backdrop old) => false;
}

const _stripes = <Color>[
  PaTokens.accentDefault,
  PaTokens.accentLive,
  PaTokens.textOnAccent,
  PaTokens.bgSunken,
];

/// DSN-034 recipe boards: a light page, a dark page and a colourful one.
final _backdrops = <String, List<Color>>{
  'light': <Color>[
    PaColorScheme.light.bgBase,
    PaColorScheme.light.bgElevated,
    PaColorScheme.light.textSecondary,
    PaColorScheme.light.bgBase,
  ],
  'dark': <Color>[
    PaColorScheme.bordeauxGraphite.bgBase,
    PaColorScheme.bordeauxGraphite.bgElevated,
    PaColorScheme.bordeauxGraphite.textSecondary,
    PaTokens.bgSunken,
  ],
  'colour': <Color>[
    PaTokens.accentDefault,
    PaTokens.accentLive,
    PaColorScheme.dark.statusSuccess,
    PaColorScheme.bordeauxGraphite.textLink,
    PaColorScheme.dark.statusWarning,
  ],
};

/// The three levels side by side over the stripes.
Widget _board({
  PaGlassScheme scheme = PaGlassScheme.dark,
  PaGlassMode? mode,
  List<Color> backdrop = _stripes,
}) {
  return Directionality(
    textDirection: TextDirection.ltr,
    child: PaGlassSettings(
      scheme: scheme,
      child: Center(
        child: RepaintBoundary(
          key: const ValueKey('board'),
          child: SizedBox(
            width: 480,
            height: 200,
            child: Stack(
              children: [
                Positioned.fill(
                  child: CustomPaint(painter: _Backdrop(backdrop)),
                ),
                Padding(
                  padding: const EdgeInsets.all(24),
                  child: Row(
                    children: [
                      for (final level in PaGlassLevel.values) ...[
                        if (level != PaGlassLevel.thin)
                          const SizedBox(width: 24),
                        Expanded(
                          child: PaGlass(
                            level: level,
                            mode: mode,
                            borderRadius: BorderRadius.circular(20),
                            child: const SizedBox.expand(),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

Widget _one({
  PaPerformanceProfile performance = PaPerformanceProfile.full,
  bool reduceTransparency = false,
  bool highContrast = false,
  PaGlassMode? mode,
}) {
  return MediaQuery(
    data: MediaQueryData(highContrast: highContrast),
    child: Directionality(
      textDirection: TextDirection.ltr,
      child: PaGlassSettings(
        performance: performance,
        reduceTransparency: reduceTransparency,
        child: Center(
          child: PaGlass(
            mode: mode,
            child: const SizedBox(width: 100, height: 60),
          ),
        ),
      ),
    ),
  );
}

void main() {
  group('tokens', () {
    test('glass scheme mirrors the colour scheme', () {
      for (final MapEntry(key: name, value: glass) in {
        'dark': PaGlassScheme.dark,
        'light': PaGlassScheme.light,
      }.entries) {
        final c = PaColorScheme.values[name]!;
        expect(glass.thin.tint, c.glassThinTint, reason: name);
        expect(glass.regular.highlight, c.glassRegularHighlight, reason: name);
        expect(glass.thick.fallback, c.glassThickFallback, reason: name);
        expect(glass.thick.shadow, c.glassThickShadow, reason: name);
      }
      expect(PaGlassScheme.dark.thin.blur, PaTokens.glassThinBlur);
      expect(
          PaGlassScheme.dark.thick.saturation, PaTokens.glassThickSaturation);
    });

    test('palette glass is derived from the palette page, surface and text',
        () {
      expect(PaGlassScheme.values.keys,
          containsAll(<String>['dark', 'light', 'bordeaux-graphite']));
      final g = PaGlassScheme.bordeauxGraphite;
      final c = PaColorScheme.bordeauxGraphite;
      for (final (level, t) in [
        (PaGlassLevel.thin, g.thin),
        (PaGlassLevel.regular, g.regular),
        (PaGlassLevel.thick, g.thick),
      ]) {
        // DSN-034: the tint is a veil of the page colour at the level's
        // opacity (not the warm surface colour); without blur it is the
        // surface lifted by 5 % of the text colour, solid (ADR-0258).
        expect(t.tint.withAlpha(255), c.bgBase, reason: '$level');
        expect(t.fallback.computeLuminance(),
            greaterThan(c.bgElevated.computeLuminance()),
            reason: '$level');
        expect(t.tint.a, closeTo(t.opacity, 0.01), reason: '$level');
        expect(t.tint.a, lessThan(0.6), reason: '$level');
        // The content beneath comes through more saturated.
        expect(t.saturation, greaterThanOrEqualTo(1.6), reason: '$level');
        expect(t.fallback.a, 1.0, reason: '$level');
        // Edge and sheen are the palette text colour.
        expect(t.highlight.withAlpha(255), t.sheen.withAlpha(255),
            reason: '$level');
        expect(g.level(level), same(t));
      }
      // Thicker glass is more opaque.
      expect(g.thin.tint.a, lessThan(g.regular.tint.a));
      expect(g.regular.tint.a, lessThan(g.thick.tint.a));
    });

    test('text stays legible over bright content (worst case, computed)', () {
      // DSN-034 review: the veil is thinner and the blur more saturated,
      // so check the worst case by numbers: text.primary on the veil over
      // a flat grey backdrop (what a blurred bright poster becomes;
      // saturation leaves greys alone), the brightest grey that still
      // gives 4.5:1. Pure white is beyond any translucent glass (Apple's
      // too): there text sits on the opaque fallback or a thicker level.
      double contrast(Color a, Color b) {
        final la = a.computeLuminance(), lb = b.computeLuminance();
        return (math.max(la, lb) + .05) / (math.min(la, lb) + .05);
      }

      int brightestGrey(PaGlassTokens t, Color text) {
        var best = -1;
        for (var v = 0; v < 256; v++) {
          final under = Color.alphaBlend(t.tint, Color.fromARGB(255, v, v, v));
          if (contrast(text, under) >= 4.5) best = v;
        }
        return best;
      }

      final g = PaGlassScheme.bordeauxGraphite;
      final text = PaColorScheme.bordeauxGraphite.textPrimary;
      // Before DSN-034 (45/50/55 % of the surface): 165, 179, 195. Thin
      // is chrome over the dark page (sidebar, chips), not over posters;
      // the banner and sheets are thick.
      expect(brightestGrey(g.thin, text), greaterThanOrEqualTo(155));
      expect(brightestGrey(g.regular, text), greaterThanOrEqualTo(175));
      expect(brightestGrey(g.thick, text), greaterThanOrEqualTo(200));
      // The opaque fallback is AA on its own.
      for (final t in [g.thin, g.regular, g.thick]) {
        final under =
            Color.alphaBlend(t.fallback, PaColorScheme.bordeauxGraphite.bgBase);
        expect(contrast(text, under), greaterThanOrEqualTo(4.5));
      }
    });
  });

  group('fallback', () {
    testWidgets('glass by default: blurred backdrop', (tester) async {
      await tester.pumpWidget(_one());
      expect(find.byType(BackdropFilter), findsOneWidget);
    });

    testWidgets('reduced performance profile: no blur', (tester) async {
      await tester.pumpWidget(_one(performance: PaPerformanceProfile.reduced));
      expect(find.byType(BackdropFilter), findsNothing);
    });

    testWidgets('Reduce transparency setting: no blur', (tester) async {
      await tester.pumpWidget(_one(reduceTransparency: true));
      expect(find.byType(BackdropFilter), findsNothing);
    });

    testWidgets('high contrast: no blur', (tester) async {
      await tester.pumpWidget(_one(highContrast: true));
      expect(find.byType(BackdropFilter), findsNothing);
    });

    testWidgets('explicit mode wins over the settings', (tester) async {
      await tester.pumpWidget(
        _one(reduceTransparency: true, mode: PaGlassMode.glass),
      );
      expect(find.byType(BackdropFilter), findsOneWidget);
      await tester.pumpWidget(_one(mode: PaGlassMode.opaque));
      expect(find.byType(BackdropFilter), findsNothing);
    });

    testWidgets('settings resolve the mode and the scheme', (tester) async {
      late PaGlassMode mode;
      late PaGlassScheme scheme;
      await tester.pumpWidget(PaGlassSettings(
        scheme: PaGlassScheme.light,
        reduceTransparency: true,
        child: Builder(builder: (context) {
          mode = PaGlassSettings.modeOf(context);
          scheme = PaGlassSettings.schemeOf(context);
          return const SizedBox();
        }),
      ));
      expect(mode, PaGlassMode.opaque);
      expect(scheme, same(PaGlassScheme.light));
    });

    test('helpers: blur sigma and saturation matrix', () {
      expect(PaGlass.sigmaOf(0), 0);
      expect(PaGlass.sigmaOf(30), closeTo(17.82, 0.01));
      final m = PaGlass.saturationMatrix(1);
      expect(m.sublist(0, 5), <double>[1, 0, 0, 0, 0]);
      expect(m.sublist(6, 7), <double>[1]);
    });
  });

  group('goldens', () {
    for (final mode in PaGlassMode.values) {
      testWidgets('three levels, dark, ${mode.name}', (tester) async {
        await tester.pumpWidget(_board(mode: mode));
        await expectLater(find.byKey(const ValueKey('board')),
            matchesGoldenFile('goldens/glass_dark_${mode.name}.png'));
      });
    }

    testWidgets('three levels, light, glass', (tester) async {
      await tester.pumpWidget(_board(scheme: PaGlassScheme.light));
      await expectLater(find.byKey(const ValueKey('board')),
          matchesGoldenFile('goldens/glass_light_glass.png'));
    });

    for (final mode in PaGlassMode.values) {
      testWidgets('three levels, bordeaux-graphite, ${mode.name}',
          (tester) async {
        await tester.pumpWidget(
            _board(scheme: PaGlassScheme.bordeauxGraphite, mode: mode));
        await expectLater(find.byKey(const ValueKey('board')),
            matchesGoldenFile('goldens/glass_bordeaux_${mode.name}.png'));
      });
    }
  });

  group('recipe (DSN-034)', () {
    for (final MapEntry(key: name, value: colors) in _backdrops.entries) {
      testWidgets('bordeaux-graphite glass over a $name page', (tester) async {
        await tester.pumpWidget(
            _board(scheme: PaGlassScheme.bordeauxGraphite, backdrop: colors));
        await expectLater(find.byKey(const ValueKey('board')),
            matchesGoldenFile('goldens/glass_recipe_$name.png'));
      });
    }

    testWidgets('one filter: blur, then saturation', (tester) async {
      await tester.pumpWidget(_one());
      final f = tester.widget<BackdropFilter>(find.byType(BackdropFilter));
      expect(f.filter, PaGlass.backdropFilterOf(PaGlassScheme.dark.regular));
    });
  });

  test('hand-written sources use token colours only (UI-003 rule)', () {
    final literal = RegExp(
      r'\bColors\.(?!transparent\b)[a-z]\w*|\bColor\(\s*0x|\bColor\.from(?:ARGB|RGBO)\(',
    );
    // Literals that predate the rule; the count may only go down.
    const legacy = <String, int>{'lib/src/icon_view.dart': 1};
    final counts = <String, int>{};
    for (final f in Directory('lib').listSync(recursive: true)) {
      if (f is! File || !f.path.endsWith('.dart')) continue;
      if (f.path.endsWith('.g.dart')) continue;
      final n = f.readAsLinesSync().where(literal.hasMatch).length;
      if (n > 0) counts[f.path.replaceAll(r'\\', '/')] = n;
    }
    expect(counts, legacy);
  });
}
