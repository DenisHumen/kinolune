// SPDX-License-Identifier: MPL-2.0
//
// Before/after screenshots of DSN-039: the tab pills with the liquid bubble
// (the season tabs of a show, the Twitch tabs, the music tabs) on a phone
// (390×844), a desktop (1440×900) and a TV (960×540 logical, 1920×1080
// pixels), with frames of a switch at 0, 40, 80, 140, 220 ms and at rest.
// Only the demo library; the tabs are found by their keys, so the same test
// takes the «before» shots on main. The images go to
// $KINOLUNE_SCREENSHOTS_DIR when it is set (docs/qa/redesign-2026-12-10/
// dsn-039/); without it the test is skipped (liquid_tabs_test.dart covers
// the behaviour):
//   KINOLUNE_SCREENSHOTS_DIR=/tmp/shots flutter test test/liquid_tabs_screenshots_test.dart

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaAmbientLight, PaAmbientMode;

import 'support/test_app.dart';

/// Only when the frames are written somewhere.
final _skip = (Platform.environment['KINOLUNE_SCREENSHOTS_DIR'] ?? '').isEmpty;

/// Moments of a switch to capture (ms after the tap).
const _frames = [0, 40, 80, 140, 220];

void main() {
  setUpAll(loadAppFonts);
  setUp(() => PaAmbientLight.forceMode = PaAmbientMode.still);
  tearDown(() => PaAmbientLight.forceMode = PaAmbientMode.off);

  final targets = <(String, FormFactor, Size, double)>[
    ('phone', FormFactor.phone, const Size(390, 844), 1),
    ('desktop', FormFactor.desktop, const Size(1440, 900), 1),
    ('tv', FormFactor.tv, const Size(960, 540), 2),
  ];

  /// Taps (or on a TV focuses and presses OK on) [tab] and captures the
  /// frames of the switch as `<name>-<ms>ms` and `<name>-rest`.
  Future<void> travel(
    WidgetTester t,
    Finder tab,
    String name, {
    required bool tv,
  }) async {
    if (tv) {
      Focus.of(t.element(find.descendant(of: tab, matching: find.byType(Text))))
          .requestFocus();
      await settle(t, 4);
      await capture(t, '$name-focus');
      await t.sendKeyEvent(LogicalKeyboardKey.select);
    } else {
      await t.tap(tab);
    }
    var at = 0;
    for (final ms in _frames) {
      await t.pump(Duration(milliseconds: ms - at));
      at = ms;
      await capture(t, '$name-${ms}ms');
    }
    await settle(t, 12);
    await capture(t, '$name-rest');
  }

  for (final (name, ff, size, dpr) in targets) {
    testWidgets('season tabs, $name', skip: _skip, (t) async {
      setSurface(t, size, dpr: dpr);
      await t.pumpWidget(
        testApp(await demoServices(), formFactor: ff, section: Section.shows),
      );
      await settle(t, 20);
      await t.tap(find.byType(PosterCard).first);
      await settle(t, 20);
      final seasons = find.byWidgetPredicate(
        (w) =>
            w.key is ValueKey<String> &&
            (w.key! as ValueKey<String>).value.startsWith('show-season-'),
      );
      expect(seasons, findsAtLeastNWidgets(2));
      await t.drag(
        find.byType(CustomScrollView).last,
        Offset(0, -size.height * .45),
      );
      await settle(t, 10);
      await capture(t, 'seasons-$name');
      // The last season: a jump over all of them on a long show.
      await travel(t, seasons.last, 'seasons-$name', tv: ff == FormFactor.tv);
      // And back to the first one.
      await travel(
        t,
        seasons.first,
        'seasons-back-$name',
        tv: ff == FormFactor.tv,
      );
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });

    testWidgets('twitch tabs, $name', skip: _skip, (t) async {
      setSurface(t, size, dpr: dpr);
      final AppServices s = await twitchServices();
      await t.pumpWidget(testApp(s, formFactor: ff, section: Section.twitch));
      await settle(t, 20);
      await capture(t, 'twitch-$name');
      await travel(
        t,
        find.byKey(const ValueKey('twitch-tab-channels')),
        'twitch-$name',
        tv: ff == FormFactor.tv,
      );
      // The channel filters of that tab are the liquid tabs too.
      final live = find.byKey(const ValueKey('twitch-filter-live'));
      if (live.evaluate().isNotEmpty) {
        await travel(t, live, 'twitch-filter-$name', tv: ff == FormFactor.tv);
      }
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });

    testWidgets('music tabs, $name', skip: _skip, (t) async {
      setSurface(t, size, dpr: dpr);
      await t.pumpWidget(
        testApp(await demoServices(), formFactor: ff, section: Section.music),
      );
      await settle(t, 20);
      final library = find.byKey(const ValueKey('music-section-albums'));
      if (library.evaluate().isEmpty) return;
      await travel(t, library, 'music-$name', tv: ff == FormFactor.tv);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }
}
