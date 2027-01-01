// SPDX-License-Identifier: MPL-2.0
//
// BUG-427: Windows took the graphics device away (a new driver, a reset of
// the card, a laptop off its dock). Flutter draws nothing any more
// (flutter/flutter#198615), but Dart goes on: it pauses the film, so that its
// place is saved, and tells the runner with what the app starts again. The
// runner (windows/runner/graphics_watch.h) waits for a card that draws and
// starts the app where its window was.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../integration/player.dart';
import '../services/app_services.dart';
import '../tv_mode/tv_mode.dart' show kTvModeArgument;
import 'app_links.dart';
import 'outside_start.dart' show playingTitle;

/// The film goes on in the whole window, as it was watched.
const kFullWindowArgument = '--full-window'; // l10n-ignore

class GraphicsLost {
  GraphicsLost(this.services);

  /// Whose app this is now: the demo has services of its own.
  final AppServices Function() services;

  static const channel = MethodChannel('app.kinolune/graphics');

  void start() {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.windows) return;
    if (LaunchLinks.initial.contains(kFullWindowArgument)) {
      nextViewerFillsWindow();
    }
    channel.setMethodCallHandler((call) async {
      if (call.method != 'lost') throw MissingPluginException();
      return startAgainWith(services());
    });
  }

  void dispose() => channel.setMethodCallHandler(null);
}

/// Saves what is open here and returns the arguments that open it again: a
/// film that played goes on, a paused one waits on its page, a live stream is
/// opened anew.
@visibleForTesting
Future<List<String>> startAgainWith(AppServices services) async {
  final id = playingTitle(services);
  final engine = services.handoff.engine;
  final playing = engine?.state.value.playing ?? false;
  final full = windowFullscreen.value;
  Future<void> quietly(Future<void> Function() step) async {
    try {
      // The runner does not wait longer than three seconds for all of it.
      await step().timeout(const Duration(milliseconds: 800));
    } catch (e) {
      debugPrint('Graphics lost: ${e.runtimeType}');
    }
  }

  // A pause saves the place.
  if (playing) await quietly(engine!.pause);
  await quietly(services.musicQueue.save);
  // The runner reads where the window is: its own place, not the monitor's.
  if (full) await quietly(() => setWindowFullscreen(false));
  final tv = services.tvMode.on;
  final live = id == null ? services.twitchWatch.watching?.login : null;
  return [
    if (tv) kTvModeArgument,
    if (full && !tv && (live != null || playing && id != null))
      kFullWindowArgument,
    if (id != null)
      playing ? AppLink.play(id) : AppLink.item(id)
    else if (live != null)
      AppLink.twitchLive(live),
  ];
}
