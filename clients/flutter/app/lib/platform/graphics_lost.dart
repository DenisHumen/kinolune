// SPDX-License-Identifier: MPL-2.0
//
// BUG-427: Windows took the graphics device away (a new driver, a reset of
// the card, a laptop off its dock). Flutter draws nothing any more
// (flutter/flutter#198615), but Dart goes on: it pauses the film, so that its
// place is saved, and tells the runner with what the app starts again. The
// runner (windows/runner/graphics_watch.h) waits for a card that draws and
// starts the app where its window was.

import 'dart:async';
import 'dart:ui' show FrameTiming;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding;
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
    _drawing.start();
  }

  final _drawing = DrawWatch(() async {
    debugPrint('Graphics: a built frame does not come to the screen');
    try {
      await channel.invokeMethod<void>('still');
    } catch (e) {
      debugPrint('Graphics: ${e.runtimeType}');
    }
  });

  void dispose() {
    _drawing.stop();
    channel.setMethodCallHandler(null);
  }
}

/// BUG-827: a thread of Flutter went into the graphics driver and did not come
/// back: no error, no lost device, a window that stands still for good while
/// Dart goes on. Each built frame is answered by its timings once it has been
/// drawn; when that does not come for [patience], [still] asks the runner to
/// make sure. A window at rest builds nothing and is not looked at.
class DrawWatch {
  DrawWatch(this.still, {this.patience = const Duration(seconds: 10)});

  final VoidCallback still;
  final Duration patience;

  Timer? _waits;
  var _on = false, _listens = false;

  void start() {
    if (_on) return;
    _on = true;
    SchedulerBinding.instance.addTimingsCallback(_timings);
    // It cannot be taken back.
    if (!_listens) {
      _listens = true;
      SchedulerBinding.instance.addPersistentFrameCallback((_) => built());
    }
  }

  void stop() {
    if (!_on) return;
    _on = false;
    SchedulerBinding.instance.removeTimingsCallback(_timings);
    drawn();
  }

  void _timings(List<FrameTiming> _) => drawn();

  @visibleForTesting
  void built() {
    if (!_on || _waits != null) return;
    _waits = Timer(patience, () {
      // The next frame, if one is built at all, begins anew.
      _waits = null;
      still();
    });
  }

  @visibleForTesting
  void drawn() {
    _waits?.cancel();
    _waits = null;
  }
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
