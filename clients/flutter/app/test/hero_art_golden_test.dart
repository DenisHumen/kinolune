// SPDX-License-Identifier: MPL-2.0
//
// BUG-083: the art of the Home shelf — a wide backdrop fills it, a square
// picture stands whole on the end side over a blurred copy, no picture
// gives the placeholder; on a phone, a desktop and a TV. Refresh
// deliberately (the CI images are rendered on Linux):
//   flutter test --update-goldens test/hero_art_golden_test.dart

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:kinolune/widgets/artwork.dart';
import 'package:kinolune/widgets/hero_art.dart';
import 'package:material_ui/material_ui.dart';

/// A PNG of [w]×[h]: two colour bands and a disc, so the fit shows.
Future<Uint8List> _png(int w, int h) async {
  final rec = ui.PictureRecorder();
  final c = Canvas(rec);
  c.drawRect(
    Rect.fromLTWH(0, 0, w.toDouble(), h / 2),
    Paint()..color = const Color(0xFF3D6FB6),
  );
  c.drawRect(
    Rect.fromLTWH(0, h / 2, w.toDouble(), h / 2),
    Paint()..color = const Color(0xFFB65A3D),
  );
  c.drawCircle(
    Offset(w / 2, h / 2),
    h / 4,
    Paint()..color = const Color(0xFFF2E6C9),
  );
  final img = await rec.endRecording().toImage(w, h);
  final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
  return bytes!.buffer.asUint8List();
}

void main() {
  final densities = <(String, FormFactor, Size)>[
    ('phone', FormFactor.phone, const Size(390, 340)),
    ('desktop', FormFactor.desktop, const Size(1280, 380)),
    ('tv', FormFactor.tv, const Size(960, 250)),
  ];
  late Map<String, Uint8List> pictures;

  setUpAll(() async {
    pictures = {'wide': await _png(1280, 720), 'square': await _png(600, 600)};
  });

  for (final (name, ff, size) in densities) {
    for (final kind in ['wide', 'square', 'none']) {
      testWidgets('$kind art on $name', (t) async {
        t.view.physicalSize = size;
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        final bytes = pictures[kind];
        final provider = bytes == null ? null : MemoryImage(bytes);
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
                backdropUrl: bytes == null
                    ? null
                    : 'https://example.org/$kind.jpg',
                posterUrl: null,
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
        expect(
          find.byKey(const ValueKey('hero-art-narrow')),
          kind == 'square' ? findsOneWidget : findsNothing,
        );
        await expectLater(
          find.byKey(const ValueKey('shot')),
          matchesGoldenFile('goldens/hero_art_${kind}_$name.png'),
        );
      });
    }
  }

  testWidgets('a poster alone stands whole over its blur', (t) async {
    final bytes = await t.runAsync(() => _png(400, 600));
    final provider = MemoryImage(bytes!);
    await t.pumpWidget(
      MaterialApp(
        theme: buildKinoluneTheme(FormFactor.desktop),
        home: HeroArt(
          backdropUrl: null,
          posterUrl: 'https://example.org/poster.jpg',
          seed: 'item-2',
          providerOf: (_, _) => provider,
        ),
      ),
    );
    await t.runAsync(
      () => precacheImage(provider, t.element(find.byType(HeroArt))),
    );
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('hero-art-narrow')), findsOneWidget);
  });
}
