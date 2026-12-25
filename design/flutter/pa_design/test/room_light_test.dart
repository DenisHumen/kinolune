// SPDX-License-Identifier: MPL-2.0
//
// DSN-053: the light a picture throws on the page. Whatever the picture, the
// page stays dark enough for its small text; the light has the colours of
// the picture, falls off below it and has no edge.
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_design/pa_design.dart';

const _ceiling = .012;
const _w = PaRoomField.width, _h = PaRoomField.height;

/// A picture of [w] × 9 pixels, coloured by column.
Uint8List _picture(int w, Color Function(double x) at) {
  final out = Uint8List(w * 9 * 4);
  for (var y = 0; y < 9; y++) {
    for (var x = 0; x < w; x++) {
      final c = at((x + .5) / w), p = (y * w + x) * 4;
      out[p] = (c.r * 255).round();
      out[p + 1] = (c.g * 255).round();
      out[p + 2] = (c.b * 255).round();
      out[p + 3] = 255;
    }
  }
  return out;
}

/// The light at ([x], [y]) in units of the screen, as the shader reads it.
Color _at(Uint8List f, double x, double y) {
  const a = PaRoomField.area;
  final i = ((x - a.left) / a.width * _w).floor().clamp(0, _w - 1);
  final j = ((y - a.top) / a.height * _h).floor().clamp(0, _h - 1);
  double v(int k) =>
      math.pow(f[(j * _w + i) * 4 + k] / 255, 2) * PaRoomField.scale;
  return Color.from(alpha: 1, red: v(0), green: v(1), blue: v(2));
}

/// The page under that light: base + light × (1 − base), one more step of
/// noise on top.
Color _page(Color b, Color light) {
  double on(double b, double l) => math.min(1, b + l * (1 - b) + 1 / 255);
  return Color.from(
    alpha: 1,
    red: on(b.r, light.r),
    green: on(b.g, light.g),
    blue: on(b.b, light.b),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(PaRoomField.clear);

  const white = Color(0xFFFFFFFF);
  const films = <String, Color>{
    'white': white,
    'red': Color(0xFFFF0000),
    'green': Color(0xFF00FF00),
    'blue': Color(0xFF0000FF),
    'yellow': Color(0xFFFFFF00),
    'dark': Color(0xFF101418),
  };

  // Small text on the bare page and on the matte of a panel, every palette.
  for (final palette in PaPalette.values.values) {
    final c = palette.dark;
    const matte = Color(0x0EFFFFFF);
    final words = [
      (c.textSecondary, const Color(0x00FFFFFF)),
      (c.textSecondary, matte),
    ];
    final ceiling = PaRoomField.ceilingFor(c.bgBase, words);
    for (final MapEntry(key: name, value: colour) in films.entries) {
      test(
          'small text keeps 4.5:1 in the light of a $name film, '
          '${palette.name}', () {
        for (final aspect in [.92, 1.78, 2.67]) {
          final f = PaRoomField.compute(
              _picture(16, (_) => colour), 16, 9, aspect, ceiling);
          for (final (text, matte) in words) {
            var worst = double.infinity;
            for (var p = 0; p < _w * _h; p++) {
              double v(int k) =>
                  math.pow(f[p * 4 + k] / 255, 2) * PaRoomField.scale;
              final page = Color.alphaBlend(
                matte,
                _page(c.bgBase,
                    Color.from(alpha: 1, red: v(0), green: v(1), blue: v(2))),
              );
              worst = math.min(
                  worst, PaContrast.ratio(Color.alphaBlend(text, page), page));
            }
            expect(worst, greaterThanOrEqualTo(4.48),
                reason: 'aspect $aspect, matte $matte');
          }
        }
      });
    }
  }

  test('the light falls off below the screen and is gone at the end', () {
    final f = PaRoomField.compute(
        _picture(16, (_) => const Color(0xFFFFC040)), 16, 9, 2.67, _ceiling);
    final l = [
      for (final y in [.7, 1.05, 1.4, 1.8, 2.15]) _at(f, .5, y).g,
    ];
    for (var i = 1; i < l.length; i++) {
      expect(l[i], lessThan(l[i - 1]));
    }
    expect(l.first, greaterThan(.06));
    expect(l.last, lessThan(.012));
  });

  test('each side of the page takes the colour above it', () {
    final f = PaRoomField.compute(
      _picture(16, (x) => x < .5 ? films['red']! : films['blue']!),
      16,
      9,
      1.78,
      _ceiling,
    );
    final left = _at(f, .1, 1.2), right = _at(f, .9, 1.2);
    expect(left.r, greaterThan(left.b * 1.5));
    expect(right.b, greaterThan(right.r * 1.5));
  });

  testWidgets('a field is worked out once per picture and shape', (
    tester,
  ) async {
    PaRoomField.synchronous = true;
    addTearDown(() => PaRoomField.synchronous = false);
    await tester.runAsync(() async {
      final a = await PaRoomField.solid(films['red']!, 1.78, _ceiling);
      expect(a, isNotNull);
      expect(PaRoomField.peek(films['red']!, 1.78, _ceiling), same(a));
      expect(await PaRoomField.solid(films['red']!, 1.8, _ceiling), same(a));
      expect(await PaRoomField.solid(films['red']!, 2.7, _ceiling),
          isNot(same(a)));
      expect(PaRoomField.pending, 0);
    });
  });

  testWidgets('without a lamp the page is its plain colour', (tester) async {
    const base = Color(0xFF08080A);
    final recorder = ui.PictureRecorder();
    PaRoomLightPainter(base: base, brush: PaRoomBrush())
        .paint(Canvas(recorder), const Size(4, 4));
    await tester.runAsync(() async {
      final image = await recorder.endRecording().toImage(4, 4);
      final data = await image.toByteData();
      expect(data!.getUint8(0), 8);
      expect(data.getUint8(2), 10);
    });
  });

  test('the light is a pool near the picture, not a tint of the page', () {
    double at(Color c, double y) {
      final f =
          PaRoomField.compute(_picture(16, (_) => c), 16, 9, 2.2, _ceiling);
      final l = _at(f, .5, y);
      return math.max(l.r, math.max(l.g, l.b));
    }

    // Grey: gone where the rows begin. Colourful: a screen further down.
    expect(at(const Color(0xFFB0B0B0), 1.35), lessThan(.005));
    expect(at(const Color(0xFF60A030), 1.2), greaterThan(.02));
    expect(at(const Color(0xFF60A030), 2.0), lessThan(.005));
  });

  test('a film without colour leaves the room near black', () {
    double under(Color c) {
      final f =
          PaRoomField.compute(_picture(16, (_) => c), 16, 9, 1.78, _ceiling);
      final l = _at(f, .5, 1.1);
      return .2126 * l.r + .7152 * l.g + .0722 * l.b;
    }

    // The same brightness, grey and coloured.
    expect(under(const Color(0xFF8A8A8A)),
        lessThan(under(const Color(0xFFB07A40)) * .85));
  });

  testWidgets('a small lamp: round, never over the ceiling, gone at the edge',
      (t) async {
    const ceiling = .02;
    late Uint8List px;
    await t.runAsync(() async {
      final f = await PaRoomField.lamp(const Color(0xFF6A86D8), 1, ceiling);
      px = (await f!.image.toByteData())!.buffer.asUint8List();
    });
    double at(double u, double v) {
      const a = PaRoomField.area;
      final x = ((u - a.left) / a.width * PaRoomField.width).floor();
      final y = ((v - a.top) / a.height * PaRoomField.height).floor();
      final p = (y.clamp(0, PaRoomField.height - 1) * PaRoomField.width +
              x.clamp(0, PaRoomField.width - 1)) *
          4;
      double lin(int i) => math
          .pow(math.pow(px[p + i] / 255, 2) * PaRoomField.scale, 2.2)
          .toDouble();
      return .2126 * lin(0) + .7152 * lin(1) + .0722 * lin(2);
    }

    expect(at(.5, .5), lessThanOrEqualTo(ceiling * 1.02));
    expect(at(.5, .5), greaterThan(ceiling * .6));
    // As far to the side as down: the same light.
    expect(at(1.1, .5), closeTo(at(.5, 1.1), ceiling * .05));
    expect(at(.5, 1.1), lessThan(at(.5, .8)));
    for (final edge in [at(-.7, .5), at(1.7, .5), at(.5, -1), at(.5, 2.2)]) {
      expect(edge, lessThan(1e-5));
    }
  });
}
