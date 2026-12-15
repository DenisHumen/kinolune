// SPDX-License-Identifier: MPL-2.0
//
// DSN-036: the same screens in every palette of design/tokens/palettes — №12
// «Бордо и графит» (the default) and «Графит и серебро» — for the owner to
// compare: Home, the Shows grid, a show page, Settings and the player on a phone (390×844),
// a desktop (1440×900) and a TV (960×540 logical, 1920×1080 pixels). Only
// the demo library. The palette is picked the way the hidden «Палитра
// (сравнение)» row does it (AppServices.setDesignPalette). The images go to
// $KINOLUNE_SCREENSHOTS_DIR/<palette>/ when it is set
// (docs/qa/redesign-2026-12-10/dsn-036/); without it the test is skipped:
//   KINOLUNE_SCREENSHOTS_DIR=/tmp/shots flutter test test/palette_compare_screenshots_test.dart

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/movie_detail_screen.dart';
import 'package:kinolune/screens/show_detail_screen.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart'
    show PaAmbientLight, PaAmbientMode, PaPalette;
import 'package:pa_player/pa_player.dart' show PlayerScreen;
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

/// Only when the frames are written somewhere.
final _skip = (Platform.environment['KINOLUNE_SCREENSHOTS_DIR'] ?? '').isEmpty;

void main() {
  setUpAll(loadAppFonts);
  // The ambient light is part of the look (off in the other tests).
  setUp(() => PaAmbientLight.forceMode = PaAmbientMode.still);
  tearDown(() {
    PaAmbientLight.forceMode = PaAmbientMode.off;
    KColors.palette = KColors.defaultPalette;
  });

  final targets = <(String, FormFactor, Size, double)>[
    ('phone', FormFactor.phone, const Size(390, 844), 1),
    ('desktop', FormFactor.desktop, const Size(1440, 900), 1),
    ('tv', FormFactor.tv, const Size(960, 540), 2),
  ];

  for (final palette in PaPalette.values.keys) {
    // The default palette is «no choice».
    final pick = palette == KColors.defaultPalette.name ? null : palette;
    for (final (name, ff, size, dpr) in targets) {
      Future<void> open(WidgetTester t, Section section) async {
        setSurface(t, size, dpr: dpr);
        final s = await demoServices(
          // The hidden «Палитра (сравнение)» row shows in Appearance.
          advancedSettings: true,
          engineFactory: ({bool video = true}) =>
              FakePlayerEngine(loadedDuration: const Duration(minutes: 118)),
        );
        await s.setDesignPalette(pick);
        await t.pumpWidget(testApp(s, formFactor: ff, section: section));
        await settle(t, 20);
        expect(KColors.palette.name, palette);
      }

      testWidgets('$palette: home, $name', skip: _skip, (t) async {
        await open(t, Section.home);
        // TV: Down from the menu lands on the main action.
        if (ff == FormFactor.tv) {
          await pressKey(t, LogicalKeyboardKey.arrowDown);
        }
        await capture(t, '$palette/home-$name');
        await t.pumpWidget(const SizedBox());
        await settle(t, 2);
      });

      // The Shows grid: unwatched counts, «Новое» and watch marks on the
      // accent fill.
      testWidgets('$palette: library, $name', skip: _skip, (t) async {
        await open(t, Section.shows);
        await capture(t, '$palette/library-$name');
        await t.pumpWidget(const SizedBox());
        await settle(t, 2);
      });

      testWidgets('$palette: show, $name', skip: _skip, (t) async {
        await open(t, Section.shows);
        await t.tap(find.byType(PosterCard).first);
        await settle(t, 20);
        expect(find.byType(ShowDetailScreen), findsOneWidget);
        await capture(t, '$palette/show-$name');
        await t.pumpWidget(const SizedBox());
        await settle(t, 2);
      });

      testWidgets('$palette: settings, $name', skip: _skip, (t) async {
        await open(t, Section.settings);
        await capture(t, '$palette/settings-$name');
        await t.pumpWidget(const SizedBox());
        await settle(t, 2);
      });

      testWidgets('$palette: player, $name', skip: _skip, (t) async {
        await open(t, Section.movies);
        await t.tap(find.byType(PosterCard).first);
        await settle(t, 20);
        expect(find.byType(MovieDetailScreen), findsOneWidget);
        await t.tap(find.byKey(detailPlayKey));
        // The controls show at the start and hide after 4 s.
        await settle(t, 10);
        expect(find.byType(PlayerScreen), findsOneWidget);
        await capture(t, '$palette/player-$name');
        await t.pumpWidget(const SizedBox());
        await settle(t, 2);
      });
    }
  }
}
