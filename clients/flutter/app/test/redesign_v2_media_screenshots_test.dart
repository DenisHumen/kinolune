// SPDX-License-Identifier: MPL-2.0
//
// Before/after screenshots of the media screens in redesign v2 (DSN-030):
// the Movies grid (with the focused poster's plaque on TV), the list mode,
// Search (recent searches and results), Music and Streams on a phone
// (390×844), a desktop (1440×900) and a TV (960×540 logical, 1920×1080
// pixels). Only the demo library. Nothing is asserted beyond the screens
// building: the images go to $KINOLUNE_SCREENSHOTS_DIR when it is set
// (docs/qa/redesign-2026-12-09/media/), otherwise the test only renders them.
//   KINOLUNE_SCREENSHOTS_DIR=/tmp/shots \
//     flutter test test/redesign_v2_media_screenshots_test.dart

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaAmbientLight, PaAmbientMode;

import 'support/test_app.dart';

void main() {
  setUpAll(loadAppFonts);
  // The ambient light is part of the look (off in the other tests).
  setUp(() => PaAmbientLight.forceMode = PaAmbientMode.still);
  tearDown(() => PaAmbientLight.forceMode = PaAmbientMode.off);

  final targets = <(String, FormFactor, Size, double)>[
    ('phone', FormFactor.phone, const Size(390, 844), 1),
    ('desktop', FormFactor.desktop, const Size(1440, 900), 1),
    ('tv', FormFactor.tv, const Size(960, 540), 2),
  ];

  Future<void> done(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  }

  for (final (name, ff, size, dpr) in targets) {
    testWidgets('grid, $name', (t) async {
      setSurface(t, size, dpr: dpr);
      await t.pumpWidget(
        testApp(await demoServices(), formFactor: ff, section: Section.movies),
      );
      await settle(t, 20);
      expect(find.byType(PosterCard), findsWidgets);
      if (ff == FormFactor.tv) {
        // Down past the filters into the grid: the plaque of the poster.
        await pressKey(t, LogicalKeyboardKey.arrowDown);
        await pressKey(t, LogicalKeyboardKey.arrowDown);
        await settle(t, 6);
      }
      await capture(t, 'grid-$name');
      await done(t);
    });

    testWidgets('list, $name', (t) async {
      setSurface(t, size, dpr: dpr);
      final prefs = MemoryPreferences();
      await prefs.write(Preferences.libraryLayout('movies'), 'list');
      await t.pumpWidget(
        testApp(
          await demoServices(preferences: prefs),
          formFactor: ff,
          section: Section.movies,
        ),
      );
      await settle(t, 20);
      if (ff == FormFactor.tv) {
        // Into the content (the first row), not the top menu.
        await pressKey(t, LogicalKeyboardKey.arrowDown);
        await pressKey(t, LogicalKeyboardKey.arrowDown);
        await settle(t, 6);
      }
      await capture(t, 'list-$name');
      await done(t);
    });

    testWidgets('search history, $name', (t) async {
      setSurface(t, size, dpr: dpr);
      final prefs = MemoryPreferences();
      await prefs.write(
        Preferences.searchHistory,
        '["orbit","harbor lights","nocturne","lighthouse"]',
      );
      await t.pumpWidget(
        testApp(
          await demoServices(preferences: prefs),
          formFactor: ff,
          section: Section.search,
        ),
      );
      await settle(t, 20);
      if (ff == FormFactor.tv) {
        // The search field holds the focus, not the top menu.
        await t.showKeyboard(find.byType(TextField));
        await settle(t, 6);
      }
      await capture(t, 'search-$name');
      await done(t);
    });

    testWidgets('search results, $name', (t) async {
      setSurface(t, size, dpr: dpr);
      await t.pumpWidget(
        testApp(await demoServices(), formFactor: ff, section: Section.search),
      );
      await settle(t, 20);
      await t.enterText(find.byType(TextField), 'the');
      await t.testTextInput.receiveAction(TextInputAction.search);
      await settle(t, 20);
      await capture(t, 'search-results-$name');
      await done(t);
    });

    testWidgets('music, $name', (t) async {
      setSurface(t, size, dpr: dpr);
      await t.pumpWidget(
        testApp(await demoServices(), formFactor: ff, section: Section.music),
      );
      await settle(t, 20);
      await capture(t, 'music-$name');
      await done(t);
    });

    testWidgets('streams, $name', (t) async {
      setSurface(t, size, dpr: dpr);
      final AppServices s = await twitchServices();
      await t.pumpWidget(testApp(s, formFactor: ff, section: Section.twitch));
      await settle(t, 20);
      await capture(t, 'streams-$name');
      await done(t);
    });
  }
}
