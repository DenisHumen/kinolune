// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-004: the whole plugin on an iOS simulator or a Mac — the player
// controller is shown, libmpv and then our own engine play the sample, the OSD engine
// (osdMain below) gets events, seeks, asks for stats and closes the player,
// and `open` returns the final state.
//
// Run with flutter drive, so this file is the root library and the OSD
// engine finds `osdMain` (tool/make_sample.sh first):
//   flutter drive -d <device> --driver test_driver/integration_test.dart \
//     --target integration_test/player_test.dart
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player_apple/pa_player_apple.dart';
import 'package:pa_player_apple_example/main.dart' as example;

/// Scripted OSD: after 1 s of playback it reads the stats, pauses and plays
/// again, seeks to 4 s, and closes the player at 4.5 s.
@pragma('vm:entry-point')
void osdMain() {
  WidgetsFlutterBinding.ensureInitialized();
  final osd = PlayerOsdBridge();
  var step = 0;
  osd.updates.listen((update) async {
    final state = update.state;
    final position = (state['position_ms'] as num?)?.toInt() ?? 0;
    if (state['error'] != null) {
      await osd.close();
      return;
    }
    if (step == 0 && state['loaded'] == true && position >= 1000) {
      step = 1;
      final stats = await osd.stats();
      debugPrint('pa_player_apple smoke stats: ${jsonEncode(stats)}');
      await osd.pause();
      await osd.play();
      await osd.seek(4000);
    } else if (step == 1 && position >= 4500) {
      step = 2;
      await osd.close();
    }
  });
  runApp(const SizedBox.shrink());
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  for (final own in [false, true]) {
    final name = own ? 'our own engine' : 'libmpv';
    testWidgets('$name plays the sample under the Flutter OSD and returns the state on close', (tester) async {
      final path = await example.sampleFile();
      expect(path, isNotNull, reason: 'run tool/make_sample.sh before the test');

      final supported = await PaPlayerApple.isPictureInPictureSupported();
      debugPrint('pa_player_apple smoke: picture in picture supported: $supported');

      final state = await PaPlayerApple.open([
        PlayerItem(Uri.file(path!).toString(), title: 'Sample', subtitle: 'pa_player_apple'),
      ], ownEngine: own).timeout(const Duration(seconds: 90));

      debugPrint('pa_player_apple smoke final state: ${jsonEncode(state)}');
      expect(state, isNotNull);
      expect(state!['error'], isNull);
      expect(state['loaded'], isTrue);
      expect(state['duration_ms'] as num, greaterThan(10000));
      expect(state['position_ms'] as num, greaterThanOrEqualTo(4500));
      expect(state['video_width'], 640);
    });
  }
}
