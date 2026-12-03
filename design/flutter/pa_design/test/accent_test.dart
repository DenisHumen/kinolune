// SPDX-License-Identifier: MPL-2.0
//
// DSN-012: dynamic accent — the dominant colour of art, WCAG contrast on the
// surface, text on the accent, PaArtAccent from an encoded image.

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_design/pa_design.dart';

/// Straight RGBA bytes: [parts] colours with their pixel counts.
Uint8List _rgba(List<(Color, int)> parts) {
  final out = <int>[];
  for (final (c, n) in parts) {
    for (var i = 0; i < n; i++) {
      out.addAll(<int>[
        (c.r * 255).round(),
        (c.g * 255).round(),
        (c.b * 255).round(),
        (c.a * 255).round(),
      ]);
    }
  }
  return Uint8List.fromList(out);
}

const _bordeaux = Color(0xFF8E2A3B);
const _teal = Color(0xFF1C7C7D);
const _grey = Color(0xFF7A7A7A);
const _nearBlack = Color(0xFF0E0E10);
const _white = Color(0xFFFFFFFF);

/// A PNG of [w]×[h] with the top [share] in [top] and the rest in [rest].
Future<Uint8List> _png(Color top, Color rest, double share,
    {int w = 40, int h = 60}) async {
  final rec = ui.PictureRecorder();
  final canvas = Canvas(rec);
  canvas.drawRect(
      Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()), Paint()..color = rest);
  canvas.drawRect(
      Rect.fromLTWH(0, 0, w.toDouble(), h * share), Paint()..color = top);
  final image = await rec.endRecording().toImage(w, h);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return data!.buffer.asUint8List();
}

void main() {
  group('contrast', () {
    test('WCAG ratio', () {
      expect(PaContrast.ratio(_white, PaTokens.bgSunken), closeTo(21, 0.01));
      expect(PaContrast.ratio(_grey, _grey), 1);
      expect(PaContrast.ratio(_bordeaux, _white),
          PaContrast.ratio(_white, _bordeaux));
    });

    test('ensureContrast lightens on dark and darkens on light surfaces', () {
      final dark = PaColorScheme.dark.bgBase,
          light = PaColorScheme.light.bgBase;
      for (final seed in [_bordeaux, _teal, _nearBlack, _grey]) {
        final onDark = PaAccent.ensureContrast(seed, dark);
        expect(PaContrast.ratio(onDark, dark),
            greaterThanOrEqualTo(PaContrast.text),
            reason: '$seed on dark');
        final onLight = PaAccent.ensureContrast(seed, light);
        expect(PaContrast.ratio(onLight, light),
            greaterThanOrEqualTo(PaContrast.text),
            reason: '$seed on light');
      }
      // Bordeaux on the dark surface: lighter, same hue.
      final fixed =
          PaAccent.ensureContrast(_bordeaux, PaColorScheme.dark.bgBase);
      expect(
          fixed.computeLuminance(), greaterThan(_bordeaux.computeLuminance()));
      expect(HSLColor.fromColor(fixed).hue,
          closeTo(HSLColor.fromColor(_bordeaux).hue, 1.5));
    });

    test('a colour that passes is kept; lightness moves just enough', () {
      final ok = PaAccent.ensureContrast(_white, PaColorScheme.dark.bgBase);
      expect(ok, _white);
      final fixed =
          PaAccent.ensureContrast(_bordeaux, PaColorScheme.dark.bgBase);
      expect(PaContrast.ratio(fixed, PaColorScheme.dark.bgBase),
          lessThan(PaContrast.text + 0.2));
    });

    test('text on the accent is light or dark, whichever reads', () {
      expect(PaAccent.onColour(_bordeaux), PaTokens.textOnAccent);
      expect(PaAccent.onColour(const Color(0xFFF2D06B)), PaTokens.bgSunken);
      final r = PaAccent.resolve(_teal, PaColorScheme.dark.bgBase);
      expect(PaContrast.ratio(r.accent, r.onAccent),
          greaterThanOrEqualTo(PaContrast.ui));
    });

    test('muted art colours are calmer and darker', () {
      final m = PaAccent.muted(const Color(0xFFE8405A));
      final before = HSLColor.fromColor(const Color(0xFFE8405A));
      final after = HSLColor.fromColor(m);
      expect(after.saturation, lessThan(before.saturation));
      expect(after.lightness, lessThanOrEqualTo(0.45 + 1e-3));
    });
  });

  group('dominant colour', () {
    test('the vivid hue wins over grey, black and white', () {
      final c = PaAccent.dominant(_rgba([
        (_grey, 500),
        (_nearBlack, 300),
        (_white, 100),
        (_bordeaux, 120),
      ]))!;
      expect(HSLColor.fromColor(c).hue,
          closeTo(HSLColor.fromColor(_bordeaux).hue, 1));
    });

    test('the larger of two colours wins', () {
      final c = PaAccent.dominant(_rgba([(_teal, 400), (_bordeaux, 150)]))!;
      expect(c, _teal);
    });

    test('grey, black, white or transparent art has no dominant colour', () {
      expect(
          PaAccent.dominant(_rgba([(_grey, 800), (_nearBlack, 200)])), isNull);
      expect(PaAccent.dominant(_rgba([(_white, 50)])), isNull);
      expect(PaAccent.dominant(_rgba([(_bordeaux.withAlpha(0), 100)])), isNull);
      expect(PaAccent.dominant(Uint8List(0)), isNull);
      // A speck of colour is not enough.
      expect(
          PaAccent.dominant(_rgba([(_grey, 1000), (_bordeaux, 10)])), isNull);
    });

    test('a large image is sampled, not scanned in full', () {
      final c = PaAccent.dominant(_rgba([(_teal, 300 * 300)]));
      expect(c, _teal);
    });
  });

  group('scope', () {
    testWidgets('PaDynamicAccent: resolved seed, or the fallback',
        (tester) async {
      PaAccentColors? got, none;
      await tester.pumpWidget(Column(children: [
        PaDynamicAccent(
          seed: _bordeaux,
          background: PaColorScheme.dark.bgBase,
          child: Builder(builder: (context) {
            got = PaDynamicAccent.of(context, fallback: PaTokens.accentDefault);
            return const SizedBox();
          }),
        ),
        Builder(builder: (context) {
          none = PaDynamicAccent.of(context, fallback: PaTokens.accentDefault);
          return const SizedBox();
        }),
      ]));
      expect(got, PaAccent.resolve(_bordeaux, PaColorScheme.dark.bgBase));
      expect(none!.accent, PaTokens.accentDefault);
    });

    testWidgets('PaArtAccent extracts the colour of a poster', (tester) async {
      PaArtAccent.clearCache();
      final png = (await tester.runAsync(() => _png(_teal, _grey, 0.5)))!;
      final image = MemoryImage(png);
      PaAccentColors? got;
      final widget = PaArtAccent(
        image: image,
        background: PaColorScheme.dark.bgBase,
        child: Builder(builder: (context) {
          got = PaDynamicAccent.maybeOf(context);
          return const SizedBox();
        }),
      );
      await tester.pumpWidget(widget);
      expect(got, isNull, reason: 'theme accent until the art is read');
      for (var i = 0; i < 20 && got == null; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump();
      }
      // Resampling blends the edge, so compare the hue, not the bytes.
      expect(got, isNotNull);
      expect(HSLColor.fromColor(got!.accent).hue,
          closeTo(HSLColor.fromColor(_teal).hue, 3));
      expect(PaContrast.ratio(got!.accent, PaColorScheme.dark.bgBase),
          greaterThanOrEqualTo(PaContrast.text));
      // Cached: the next widget for the same art has it on the first frame.
      got = null;
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(widget);
      expect(got, isNotNull);
    });

    testWidgets('PaArtAccent: grey art keeps the theme accent', (tester) async {
      PaArtAccent.clearCache();
      final png = (await tester.runAsync(() => _png(_grey, _nearBlack, 0.5)))!;
      PaAccentColors? got;
      var builds = 0;
      await tester.pumpWidget(PaArtAccent(
        image: MemoryImage(png),
        background: PaColorScheme.dark.bgBase,
        child: Builder(builder: (context) {
          builds++;
          got = PaDynamicAccent.maybeOf(context);
          return const SizedBox();
        }),
      ));
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump();
      }
      expect(got, isNull);
      expect(builds, greaterThanOrEqualTo(1));
    });
  });
}
