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
Color _page(Color light) {
  final b = PaPalette.onyx.dark.bgBase;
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

  for (final MapEntry(key: name, value: colour) in films.entries) {
    test('small text keeps 4.5:1 anywhere in the light of a $name film', () {
      final text = PaPalette.onyx.dark.textSecondary;
      for (final aspect in [.92, 1.78, 2.67]) {
        final f = PaRoomField.compute(
          _picture(16, (_) => colour),
          16,
          9,
          aspect,
        );
        var worst = double.infinity;
        for (var p = 0; p < _w * _h; p++) {
          double v(int k) =>
              math.pow(f[p * 4 + k] / 255, 2) * PaRoomField.scale;
          final page = _page(
            Color.from(alpha: 1, red: v(0), green: v(1), blue: v(2)),
          );
          worst = math.min(worst, PaContrast.ratio(text, page));
        }
        expect(worst, greaterThanOrEqualTo(4.5), reason: 'aspect $aspect');
      }
    });
  }

  test('the light falls off below the screen and is gone at the end', () {
    final f = PaRoomField.compute(_picture(16, (_) => const Color(0xFFFFC040)), 16, 9, 2.67);
    final l = [
      for (final y in [1.05, 1.5, 2.0, 2.6, 3.15]) _at(f, .5, y).g,
    ];
    for (var i = 1; i < l.length; i++) {
      expect(l[i], lessThan(l[i - 1]));
    }
    expect(l.first, greaterThan(.08));
    expect(l.last, lessThan(.012));
  });

  test('each side of the page takes the colour above it', () {
    final f = PaRoomField.compute(
      _picture(16, (x) => x < .5 ? films['red']! : films['blue']!),
      16,
      9,
      1.78,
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
      final a = await PaRoomField.solid(films['red']!, 1.78);
      expect(a, isNotNull);
      expect(PaRoomField.peek(films['red']!, 1.78), same(a));
      expect(await PaRoomField.solid(films['red']!, 1.8), same(a));
      expect(await PaRoomField.solid(films['red']!, 2.7), isNot(same(a)));
      expect(PaRoomField.pending, 0);
    });
  });

  testWidgets('without a lamp the page is its plain colour', (tester) async {
    const base = Color(0xFF08080A);
    final recorder = ui.PictureRecorder();
    const PaRoomLightPainter(base: base)
        .paint(Canvas(recorder), const Size(4, 4));
    await tester.runAsync(() async {
      final image = await recorder.endRecording().toImage(4, 4);
      final data = await image.toByteData();
      expect(data!.getUint8(0), 8);
      expect(data.getUint8(2), 10);
    });
  });

  test('a film without colour leaves the room near black', () {
    double under(Color c) {
      final f = PaRoomField.compute(_picture(16, (_) => c), 16, 9, 1.78);
      final l = _at(f, .5, 1.3);
      return .2126 * l.r + .7152 * l.g + .0722 * l.b;
    }

    // The same brightness, grey and coloured.
    expect(under(const Color(0xFF8A8A8A)),
        lessThan(under(const Color(0xFFB07A40)) * .85));
  });
}
