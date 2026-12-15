// SPDX-License-Identifier: MPL-2.0
//
// PLAY-AND-007 (ADR-0200): the REAL app on an Android emulator with
// «Плеер: Media3 (бета)» plays the QA-002 fallback samples — AVI (MPEG-4
// ASP + MP3) and WMV (WMV2 + WMA2) — through the libmpv fallback: the
// core's Auto (asked through pa_player_android, refined by the device's
// decoders) answers `mpv`, the standard player opens without Media3, the
// position moves, and after closing the library keeps it.
//
// Not for CI. Generate the samples (`python3 tools/qa/media/generate.py`),
// share `synthetic/video` over Samba as in media3_smb_test.dart, then:
//
//   flutter test integration_test/media3_fallback_test.dart -d <emulator-serial> \
//     --dart-define=PA_E2E_SMB=smb://10.0.2.2:<port>/<share> \
//     --dart-define=PA_E2E_SMB_USER=<user> --dart-define=PA_E2E_SMB_PASS=<pass>
//
// Lines starting with `E2E ` are for the runner.
//
// A clean install needs no taps: the test turns off the app's «Allow
// notifications?» prompt (AppConfig.askNotifications, BUG-062).

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:kinolune/config.dart';
import 'package:kinolune/integration/android_player.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/main.dart' as app;
import 'package:kinolune/screens/playback.dart';
import 'package:kinolune/screens/playback_media3.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart' show PlayerScreen;
import 'package:pa_player_android/pa_player_android.dart';

const _smb = String.fromEnvironment('PA_E2E_SMB');
const _user = String.fromEnvironment('PA_E2E_SMB_USER');
const _pass = String.fromEnvironment('PA_E2E_SMB_PASS');

/// Words of the QA-002 file names (tools/qa/media/manifest.toml).
const _samples = ['mpeg4-asp-mp3', 'wmv2-wmav2'];

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('AVI and WMV play through the libmpv fallback', (t) async {
    expect(_smb, isNotEmpty, reason: 'pass --dart-define=PA_E2E_SMB=…');
    final errorBuilder = ErrorWidget.builder;
    addTearDown(() => ErrorWidget.builder = errorBuilder);
    // BUG-062: no «Allow notifications?» dialog over the app; it holds
    // back PlayerActivity's result and the test waits forever.
    AppConfig.askNotifications = false;
    await app.main(const []);
    final root = find.byType(Navigator);
    for (var i = 0; i < 120 && root.evaluate().isEmpty; i++) {
      await t.pump(const Duration(milliseconds: 500));
    }
    final context = t.element(root.first);
    final services = Services.read(context);

    await services.setAndroidPlayer(AndroidPlayer.media3);
    final source = await services.createSource(
      SourceDraft(
        type: SourceType.smb,
        name: 'Fallback e2e',
        address: _smb,
        username: _user,
        password: _pass,
      ),
    );
    await services.scan(sourceId: source.id);

    for (final word in _samples) {
      final found = await services.library.search(word);
      expect(found, isNotEmpty, reason: 'the scan found no "$word"');
      final item = found.first;

      // The core's answer on this device, through the plugin.
      final tech = services.library is LibraryDetails
          ? (await (services.library as LibraryDetails).details(item.id)).tech
          : null;
      final engine = await PaPlayerAndroid.chooseEngine(
        engineFacts(item.playbackUri, tech),
      );
      // ignore: avoid_print
      print('E2E $word: ${tech?.container} ${tech?.videoCodec} -> $engine');
      expect(engine, 'mpv');

      final started = DateTime.now();
      final done = playVideo(context, item);
      final player = find.byType(PlayerScreen);
      for (var i = 0; i < 60 && player.evaluate().isEmpty; i++) {
        await t.pump(const Duration(milliseconds: 250));
      }
      expect(player, findsOneWidget, reason: 'the standard player opened');
      // ignore: avoid_print
      print(
        'E2E $word: standard player after '
        '${DateTime.now().difference(started).inMilliseconds} ms',
      );
      // Let it play (the samples are 3 s long), then close it like the user.
      for (var i = 0; i < 4; i++) {
        await t.pump(const Duration(milliseconds: 250));
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 250)),
        );
      }
      Navigator.of(t.element(player), rootNavigator: true).pop();
      // Not pumpAndSettle: the library behind keeps animating (BUG-062).
      for (var i = 0; i < 8; i++) {
        await t.pump(const Duration(milliseconds: 250));
      }
      await t.runAsync(() => done);
      final progress = await services.library.progress(item.id);
      // ignore: avoid_print
      print(
        'E2E $word: position ${progress?.positionMs} of '
        '${progress?.durationMs} ms',
      );
      expect(progress, isNotNull);
      expect(progress!.positionMs, greaterThan(0));
    }
  });
}
