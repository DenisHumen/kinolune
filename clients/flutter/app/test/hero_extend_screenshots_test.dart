// SPDX-License-Identifier: MPL-2.0
//
// Before/after screenshots of DSN-040: the hero of Home and the backdrop of
// a movie page with a real picture (a 16:9 backdrop drawn here, no third
// party art) on a phone (390×844), a 16:9 (1280×720), a 21:9 (1680×720),
// a 32:9 (2560×720), a maximised 1080p (1920×1032) and a 1440p
// (2560×1440) desktop and a TV (960×540 logical, 1920×1080 pixels), and a
// title with a poster only on the 16:9 desktop. The images
// go to $KINOLUNE_SCREENSHOTS_DIR when it is set
// (docs/qa/redesign-2026-12-10/dsn-040/); without it the test is skipped
// (hero_art_golden_test covers the behaviour):
//   KINOLUNE_SCREENSHOTS_DIR=/tmp/shots flutter test test/hero_extend_screenshots_test.dart

import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/movie_detail_screen.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaAmbientLight, PaAmbientMode;

import 'support/test_app.dart';

/// Only when the frames are written somewhere.
final _skip = (Platform.environment['KINOLUNE_SCREENSHOTS_DIR'] ?? '').isEmpty;

/// A landscape at dusk of [w]×[h]: a sky, a sun, three ridges of hills and
/// a lake, with different colours on the left and the right.
Future<File> _scene(Directory dir, String name, int w, int h) async {
  final rec = ui.PictureRecorder();
  final c = Canvas(rec);
  final W = w.toDouble(), H = h.toDouble();
  final all = Rect.fromLTWH(0, 0, W, H);
  c.drawRect(
    all,
    Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0xFF0E1C3F), Color(0xFF3B3A78), Color(0xFFE08A5A)],
        stops: [0, .45, .72],
      ).createShader(all),
  );
  // Cooler on the left, warmer on the right.
  c.drawRect(
    all,
    Paint()
      ..shader = const LinearGradient(
        colors: [
          Color(0x66167A8C),
          Color(0x00167A8C),
          Color(0x00C2455E),
          Color(0x55C2455E),
        ],
        stops: [0, .35, .65, 1],
      ).createShader(all),
  );
  final sun = Offset(W * .62, H * .6);
  c.drawCircle(
    sun,
    H * .22,
    Paint()
      ..shader = RadialGradient(
        colors: const [Color(0x88FFD9A0), Color(0x00FFD9A0)],
      ).createShader(Rect.fromCircle(center: sun, radius: H * .22)),
  );
  c.drawCircle(sun, H * .07, Paint()..color = const Color(0xFFFFE7C2));
  void ridge(double base, double amp, double freq, double phase, Color col) {
    final p = Path()..moveTo(0, H);
    for (var x = 0.0; x <= W; x += W / 120) {
      final t = x / W;
      final y =
          base +
          amp * math.sin(t * freq * math.pi * 2 + phase) +
          amp * .4 * math.sin(t * freq * 5.3 + phase * 2);
      p.lineTo(x, y);
    }
    p
      ..lineTo(W, H)
      ..close();
    c.drawPath(p, Paint()..color = col);
  }

  ridge(H * .62, H * .06, 1.3, .4, const Color(0xFF5B4A7A));
  ridge(H * .7, H * .05, 2.1, 1.9, const Color(0xFF3A2F55));
  ridge(H * .8, H * .04, 3.2, .7, const Color(0xFF221B36));
  c.drawRect(
    Rect.fromLTWH(0, H * .86, W, H * .14),
    Paint()..color = const Color(0xFF151127),
  );
  final img = await rec.endRecording().toImage(w, h);
  final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
  final f = File('${dir.path}/$name.png');
  await f.writeAsBytes(bytes!.buffer.asUint8List());
  return f;
}

LibraryItem _movie(String id, {String? backdrop, String? poster}) =>
    LibraryItem(
      id: id,
      kind: ItemKind.movie,
      title: 'Рассвет над долиной',
      filePath: '/media/$id.mkv',
      year: 2024,
      overview:
          'Смотритель маяка на краю долины замечает, что рассвет каждый '
          'день наступает на минуту позже, и отправляется выяснить почему.',
      durationMs: 6780000,
      backdropUrl: backdrop,
      posterUrl: poster,
    );

/// Lets the files load and the edge colours be measured (real time).
Future<void> _load(WidgetTester t) async {
  for (var i = 0; i < 12; i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 80)),
    );
    await t.pump(const Duration(milliseconds: 100));
  }
  await settle(t, 8);
}

void main() {
  setUpAll(loadAppFonts);
  setUp(() => PaAmbientLight.forceMode = PaAmbientMode.still);
  tearDown(() => PaAmbientLight.forceMode = PaAmbientMode.off);

  late Directory dir;
  late File backdrop, poster;
  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('dsn040');
    backdrop = await _scene(dir, 'backdrop', 1280, 720);
    poster = await _scene(dir, 'poster', 600, 900);
  });
  tearDownAll(() => dir.delete(recursive: true));

  final targets = <(String, FormFactor, Size, double)>[
    ('phone', FormFactor.phone, const Size(390, 844), 1),
    ('desktop-16x9', FormFactor.desktop, const Size(1280, 720), 1),
    ('desktop-21x9', FormFactor.desktop, const Size(1680, 720), 1),
    ('desktop-32x9', FormFactor.desktop, const Size(2560, 720), 1),
    // A maximised 1080p window with a taskbar, and 1440p (or 4K at
    // 150 %): the most common desktops.
    ('desktop-1080p', FormFactor.desktop, const Size(1920, 1032), 1),
    ('desktop-1440p', FormFactor.desktop, const Size(2560, 1440), 1),
    ('tv', FormFactor.tv, const Size(960, 540), 2),
  ];

  Future<void> shoot(
    WidgetTester t,
    String name,
    FormFactor ff,
    Size size,
    double dpr,
    LibraryItem item,
  ) async {
    setSurface(t, size, dpr: dpr);
    final services = await demoServices(library: FakeLibrary.items([item]));
    await t.pumpWidget(testApp(services, formFactor: ff));
    await _load(t);
    // DSN-065: a TV has no banner, the words under the card open the page.
    final tv = ff == FormFactor.tv;
    expect(
      find.byKey(ValueKey(tv ? 'tv-home-first' : 'home-hero')),
      findsOneWidget,
    );
    await capture(t, 'home-$name');
    await t.tap(
      tv
          ? find.byKey(ValueKey('tv-first-${item.id}'))
          : find.byKey(const ValueKey('home-hero-details')),
    );
    await _load(t);
    expect(find.byType(MovieDetailScreen), findsOneWidget);
    await capture(t, 'detail-$name');
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  }

  for (final (name, ff, size, dpr) in targets) {
    testWidgets('backdrop, $name', skip: _skip, (t) async {
      await shoot(
        t,
        name,
        ff,
        size,
        dpr,
        _movie('m1', backdrop: backdrop.path, poster: poster.path),
      );
    });
  }

  testWidgets('poster only, desktop 16:9', skip: _skip, (t) async {
    await shoot(
      t,
      'poster-only-desktop-16x9',
      FormFactor.desktop,
      const Size(1280, 720),
      1,
      _movie('m2', poster: poster.path),
    );
  });
}
