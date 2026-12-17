// SPDX-License-Identifier: MPL-2.0
//
// SUB-023: a short sound of the interface (an unlocked achievement) over
// whatever plays, with a small player of its own. Desktops and iOS; Android
// has SoundPool (pa_ui_sounds).

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart' as mk;

import 'media_kit_engine.dart' show paPlayerAvailable;

/// Plays the bundled [asset] (`packages/…/unlock.wav`) once. Never throws:
/// a sound is not worth an error.
Future<void> playShortSound(
  String asset, {
  Duration longest = const Duration(seconds: 3),
}) async {
  if (!paPlayerAvailable) return;
  mk.Player? player;
  try {
    player = mk.Player(
      configuration: const mk.PlayerConfiguration(
        title: 'Kinolune',
        logLevel: mk.MPVLogLevel.error,
      ),
    );
    final done = player.stream.completed.firstWhere((c) => c);
    await player.open(mk.Media('asset:///$asset'));
    await done.timeout(longest, onTimeout: () => true);
  } catch (e) {
    debugPrint('Short sound: $e');
  } finally {
    await player?.dispose();
  }
}
