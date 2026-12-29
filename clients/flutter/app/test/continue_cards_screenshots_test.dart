// SPDX-License-Identifier: MPL-2.0
//
// Screenshots of Home's «Продолжить просмотр» (DSN-033) on a phone
// (390×844), a desktop (1440×900) and a TV (960×540 logical, 1920×1080
// pixels): movies, episodes and Twitch VODs of the demo, plus a VOD the
// core cache does not know (the owner's empty card) and, with the prefix
// `after-filled`, the same VOD once a list showed it (its snapshot kept on
// the device: title, channel, avatar, thumbnail). Nothing is asserted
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
import 'package:kinolune/twitch/twitch_models.dart';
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

  for (final filled in [false, true]) {
    for (final (name, ff, size, dpr) in targets) {
      final shot = filled ? '$prefix-filled' : prefix;
      testWidgets('continue row, $name${filled ? ', filled' : ''}', (t) async {
        setSurface(t, size, dpr: dpr);
        final services = await twitchServices(twitch: _backend());
        if (filled) {
          // What a list of the channel's VODs knew of the bare VOD.
          final demo = FakeTwitchBackend.demo(now: demoNow);
          final like = demo.allVideos.firstWhere(
            (v) =>
                v.thumbnailUrl != null &&
                v.chapters.isNotEmpty &&
                !demo.progress.any((p) => p.videoId == v.id),
          );
          await services.twitch.rememberVod(
            TwitchVideo(
              id: '2280001',
              userId: like.userId,
              login: like.login,
              displayName: like.displayName,
              title: like.title,
              publishedAt: like.publishedAt,
              duration: const Duration(minutes: 300),
              thumbnailUrl: like.thumbnailUrl,
              chapters: like.chapters,
            ),
          );
        }
        await t.pumpWidget(testApp(services, formFactor: ff));
        await settle(t, 20);
        // DSN-065: on a TV it is the first screen of Home.
        final row = find.byKey(
          ValueKey(ff == FormFactor.tv ? 'tv-home-first' : 'home-continue'),
        );
        await scrollHomeTo(t, row);
        // The row a little below the top, with its title in view.
        await t.runAsync(
          () => Scrollable.ensureVisible(t.element(row), alignment: .15),
        );
        await settle(t, 10);
        expect(row, findsOneWidget);
        await capture(t, '$shot-continue-$name');
        await t.pumpWidget(const SizedBox());
        await settle(t, 2);
      });
    }
  }
}
