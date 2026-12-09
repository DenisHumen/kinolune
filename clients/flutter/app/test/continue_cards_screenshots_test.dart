// SPDX-License-Identifier: MPL-2.0
//
// Screenshots of Home's «Продолжить просмотр» (DSN-033) on a phone
// (390×844), a desktop (1440×900) and a TV (960×540 logical, 1920×1080
// pixels): movies, episodes and Twitch VODs of the demo, plus a VOD the
// core cache does not know (the owner's empty card). Nothing is asserted
// beyond the row building: the images go to $KINOLUNE_SCREENSHOTS_DIR when
// it is set (docs/qa/redesign-2026-12-10/dsn-033/), named with
// $KINOLUNE_SCREENSHOTS_PREFIX (default `after`).
//   KINOLUNE_SCREENSHOTS_DIR=/tmp/shots flutter test test/continue_cards_screenshots_test.dart

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_twitch.dart';
import 'package:kinolune/integration/library.dart' show Progress;
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/twitch/twitch_backend.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaAmbientLight, PaAmbientMode;

import 'support/test_app.dart';

/// The demo backend with one more started VOD it knows nothing about.
FakeTwitchBackend _backend() {
  final demo = FakeTwitchBackend.demo(now: demoNow);
  return FakeTwitchBackend(
    now: demoNow,
    channels: demo.channels,
    live: demo.live,
    videos: demo.allVideos,
    clips: demo.allClips,
    schedules: demo.schedules,
    categories: demo.categories,
    top: demo.top,
    follows: demo.follows,
    progress: [
      TwitchProgressEntry(
        videoId: '2280001',
        progress: Progress(
          itemId: 'twitch:vod:2280001',
          positionMs: const Duration(minutes: 14).inMilliseconds,
          durationMs: const Duration(minutes: 300).inMilliseconds,
          updatedAt: demoNow.add(const Duration(hours: 1)),
        ),
      ),
      ...demo.progress,
    ],
  );
}

void main() {
  setUpAll(loadAppFonts);
  setUp(() => PaAmbientLight.forceMode = PaAmbientMode.still);
  tearDown(() => PaAmbientLight.forceMode = PaAmbientMode.off);

  final prefix = Platform.environment['KINOLUNE_SCREENSHOTS_PREFIX'] ?? 'after';
  final targets = <(String, FormFactor, Size, double)>[
    ('phone', FormFactor.phone, const Size(390, 844), 1),
    ('desktop', FormFactor.desktop, const Size(1440, 900), 1),
    ('tv', FormFactor.tv, const Size(960, 540), 2),
  ];

  for (final (name, ff, size, dpr) in targets) {
    testWidgets('continue row, $name', (t) async {
      setSurface(t, size, dpr: dpr);
      await t.pumpWidget(
        testApp(await twitchServices(twitch: _backend()), formFactor: ff),
      );
      await settle(t, 20);
      final row = find.byKey(const ValueKey('home-continue'));
      await scrollHomeTo(t, row);
      // The row a little below the top, with its title in view.
      await t.runAsync(
        () => Scrollable.ensureVisible(t.element(row), alignment: .15),
      );
      await settle(t, 10);
      expect(row, findsOneWidget);
      await capture(t, '$prefix-continue-$name');
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }
}
