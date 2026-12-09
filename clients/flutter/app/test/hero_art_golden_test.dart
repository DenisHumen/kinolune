// SPDX-License-Identifier: MPL-2.0
//
// BUG-083, DSN-040: the art of a hero (Home, Detail). A backdrop covers a
// 16:9 window's hero; on 21:9 and 32:9 it keeps its size and the hero is
// continued in its edge colours, its sides dissolving into them; a poster
// alone stands almost whole over the same extension; no picture gives the
// placeholder. Phone, desktop (16:9, 21:9, 32:9) and TV. Refresh
// deliberately (the CI images are rendered on Linux):
//   flutter test --update-goldens test/hero_art_golden_test.dart

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:kinolune/widgets/art_edges.dart';
import 'package:kinolune/widgets/artwork.dart';
import 'package:kinolune/widgets/hero_art.dart';
import 'package:material_ui/material_ui.dart';

/// A PNG of [w]×[h]: a sky over warm ground with a sun, a teal left edge
/// and a violet right one, so the extension of each side shows.
Future<Uint8List> _png(int w, int h) async {
  final rec = ui.PictureRecorder();
  final c = Canvas(rec);
  final r = Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble());
  c.drawRect(
    r,
    Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0xFF1D3B7A), Color(0xFFD9774A), Color(0xFF5A2E1E)],
        stops: [0, .6, 1],
      ).createShader(r),
  );
  c.drawRect(
    r,
    Paint()
      ..shader = const LinearGradient(
        colors: [
          Color(0x9926A69A),
          Color(0x0026A69A),
          Color(0x007E57C2),
          Color(0x997E57C2),
        ],
        stops: [0, .3, .7, 1],
      ).createShader(r),
  );
  c.drawCircle(
    Offset(w * .55, h * .5),
    h / 6,
    Paint()..color = const Color(0xFFF2E6C9),
  );
  final img = await rec.endRecording().toImage(w, h);
  final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
  return bytes!.buffer.asUint8List();
}

void main() {
  // Heroes of windows: phone, a 16:9, a 21:9 and a 32:9 desktop, TV (the
  // hero is about 0.6 of the window's height).
  final heroes = <(String, FormFactor, Size)>[
    ('phone', FormFactor.phone, const Size(390, 340)),
    ('desktop', FormFactor.desktop, const Size(1280, 432)),
    ('desktop_21x9', FormFactor.desktop, const Size(1680, 432)),
    ('desktop_32x9', FormFactor.desktop, const Size(2560, 432)),
    ('tv', FormFactor.tv, const Size(960, 356)),
  ];
  late Map<String, Uint8List> pictures;

  setUpAll(() async {
    pictures = {'wide': await _png(1280, 720), 'poster': await _png(400, 600)};
  });
  setUp(ArtEdgesCache.clear);

  Future<void> shoot(
    WidgetTester t,
    String kind,
    FormFactor ff,
    Size size,
  ) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final bytes = pictures[kind];
    final provider = bytes == null ? null : MemoryImage(bytes);
    final url = 'https://example.org/$kind.jpg';
    // The edge colours are measured before the shot (an isolate).
    if (provider != null) {
      await t.runAsync(() => ArtEdgesCache.load(url, provider));
    }
    // No picture: the placeholder asset, loaded before the shot.
    final ImageProvider shown =
        provider ?? AssetImage(placeholderAsset(ArtStyle.backdrop));
    await t.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildKinoluneTheme(ff),
        home: RepaintBoundary(
          key: const ValueKey('shot'),
          child: HeroArt(
            backdropUrl: kind == 'wide' ? url : null,
            posterUrl: kind == 'poster' ? url : null,
            seed: 'item-1',
            providerOf: (_, _) => provider!,
          ),
        ),
      ),
    );
    await t.runAsync(() async {
      final ctx = t.element(find.byType(HeroArt));
      await precacheImage(shown, ctx);
    });
    await t.pumpAndSettle();
  }

  for (final (name, ff, size) in heroes) {
    for (final kind in ['wide', 'poster', 'none']) {
      // The placeholder looks the same everywhere: phone, desktop, TV.
      if (kind == 'none' && name.contains('x9')) continue;
      testWidgets('$kind art on $name', (t) async {
        await shoot(t, kind, ff, size);
        final extended = kind == 'poster' || name.contains('x9');
        expect(
          find.byKey(const ValueKey('hero-art-extended')),
          extended ? findsOneWidget : findsNothing,
        );
        await expectLater(
          find.byKey(const ValueKey('shot')),
          matchesGoldenFile('goldens/hero_art_${kind}_$name.png'),
        );
      });
    }
  }

  test('a backdrop covers 16:9, keeps its size on ultrawide', () {
    // 16:9 window: the hero is ~3:1, the 16:9 picture zoomed to cover it.
    var r = heroArtRect(const Size(1280, 432), 16 / 9);
    expect(r.left, lessThanOrEqualTo(0));
    expect(r.right, greaterThanOrEqualTo(1280));
    expect(r.top, lessThanOrEqualTo(0));
    expect(r.height, greaterThanOrEqualTo(432));
    // 32:9: no more than the zoom limit, the rest is the extension.
    r = heroArtRect(const Size(2560, 432), 16 / 9);
    expect(r.height, closeTo(432 * kHeroMaxZoom, .01));
    expect(r.left, greaterThan(0));
    expect(r.right, lessThan(2560));
    // More room on the start side (the title's side) than on the end side.
    expect(r.left, greaterThan(2560 - r.right));
    // A poster stays almost whole.
    r = heroArtRect(const Size(1280, 432), 2 / 3, maxZoom: kHeroNarrowMaxZoom);
    expect(r.height, closeTo(432 * kHeroNarrowMaxZoom, .01));
    // A phone's hero is taller than wide: the backdrop covers, centred.
    r = heroArtRect(const Size(390, 340), 16 / 9);
    expect(r.left, closeTo((390 - r.width) / 2, .01));
  });

  test('the backdrop closest to the hero shape is picked', () {
    const wide = ArtCandidate('w', width: 3840, height: 1080);
    const tv = ArtCandidate('t', width: 1920, height: 1080);
    const square = ArtCandidate('s', width: 1000, height: 1000);
    expect(pickBackdrop([tv, wide, square], 5.9), 'w');
    expect(pickBackdrop([tv, wide, square], 1.9), 't');
    expect(pickBackdrop([tv, wide, square], .8), 's');
    // Unknown sizes count as 16:9; the first of equals wins.
    expect(pickBackdrop([const ArtCandidate('a'), tv], 3), 'a');
    expect(pickBackdrop(const [], 3), isNull);
  });

  test('edge colours are the outer columns, row by row', () {
    // 20×4: left columns red, right columns blue, the middle green.
    const w = 20, h = 4;
    final rgba = Uint8List(w * h * 4);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final i = (y * w + x) * 4;
        rgba[i] = x < 2 ? 255 : 0;
        rgba[i + 1] = x >= 2 && x < 18 ? 255 : 0;
        rgba[i + 2] = x >= 18 ? 255 : 0;
        rgba[i + 3] = 255;
      }
    }
    final e = ArtEdges.measure(rgba, w, h);
    expect(e.start, hasLength(h));
    expect(e.end, hasLength(h));
    for (final c in e.start) {
      expect(c.r, greaterThan(.9));
      expect(c.b, lessThan(.1));
    }
    for (final c in e.end) {
      expect(c.b, greaterThan(.9));
      expect(c.r, lessThan(.1));
    }
  });

  testWidgets('edges are measured once per picture', (t) async {
    final bytes = await t.runAsync(() => _png(160, 90));
    final provider = MemoryImage(bytes!);
    final a = await t.runAsync(() => ArtEdgesCache.load('k', provider));
    expect(a, isNotNull);
    expect(ArtEdgesCache.peek('k'), same(a));
    final b = await t.runAsync(() => ArtEdgesCache.load('k', provider));
    expect(b, same(a));
  });
}
