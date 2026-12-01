// SPDX-License-Identifier: MPL-2.0
//
// PLAY-AND-003 (ADR-NNNN): the REAL app on an Android device or emulator
// with «Плеер: Media3 (бета)» plays a film from a Samba share. The film
// opens in pa_player_android's PlayerActivity, Media3 reads it through
// CoreDataSource, and after the player closes the library has the position
// where it stopped.
//
// Not for CI. The runner starts Samba, runs this test and, once the player
// is up (logcat `CoreDataSource` says which path the reads took), presses
// Back on the device after the wanted playing time:
//
//   flutter test integration_test/media3_smb_test.dart -d <emulator-serial> \
//     --dart-define=PA_E2E_SMB=smb://10.0.2.2:<port>/<share> \
//     --dart-define=PA_E2E_SMB_USER=<user> --dart-define=PA_E2E_SMB_PASS=<pass> \
//     --dart-define=PA_E2E_TITLE=<word of the file name>
//
// Lines starting with `E2E ` are for the runner.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:kinolune/integration/android_player.dart';
import 'package:kinolune/main.dart' as app;
import 'package:kinolune/screens/playback.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:material_ui/material_ui.dart';

const _smb = String.fromEnvironment('PA_E2E_SMB');
const _user = String.fromEnvironment('PA_E2E_SMB_USER');
const _pass = String.fromEnvironment('PA_E2E_SMB_PASS');
const _title = String.fromEnvironment('PA_E2E_TITLE', defaultValue: 'Dune');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Media3 plays a film from Samba and keeps the position', (
    t,
  ) async {
    expect(_smb, isNotEmpty, reason: 'pass --dart-define=PA_E2E_SMB=…');
    await app.main(const []);
    // The first run shows the setup; Services are above it.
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
        name: 'Media3 e2e',
        address: _smb,
        username: _user,
        password: _pass,
      ),
    );
    await services.scan(sourceId: source.id);
    final found = await services.library.search(_title);
    expect(found, isNotEmpty, reason: 'the scan found no "$_title"');
    final item = found.first;
    // ignore: avoid_print
    print('E2E item ${item.id} ${item.playbackUri.split('/').last}');

    final started = DateTime.now();
    // ignore: avoid_print
    print('E2E play');
    await t.runAsync(() => playVideo(context, item));
    final played = DateTime.now().difference(started);
    final progress = await services.library.progress(item.id);
    // ignore: avoid_print
    print(
      'E2E closed after ${played.inSeconds} s, '
      'position ${progress?.positionMs} of ${progress?.durationMs} ms',
    );
    expect(progress, isNotNull);
    expect(progress!.positionMs, greaterThan(5000));
    expect(progress.durationMs, greaterThan(0));
  });
}
