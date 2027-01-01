// SPDX-License-Identifier: MPL-2.0
//
// The quiet step of the TV mode (DSN-062, docs/design/tv-mode.md 4.1). What a
// computer is able to draw is not known from its name: the small boxes with
// Kinolune OS are computers too. So the first time the mode opens on a screen
// a trial scene is drawn under the curtain ([tryOut]), and the frames are
// timed while the mode is on. One that cannot keep up gets the materials of a weak TV box: no blur,
// the light stands. Never before the eyes: under the curtain or with the next
// change of the page.
// It is kept for this size of the screen.

import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;
import 'dart:ui' show FramePhase;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:pa_design/pa_design.dart' show PaPerformanceProfile;

import '../services/preferences.dart';

/// Counts the frames of a minute; two bad minutes in a row are too slow.
class TvFrameMinutes {
  /// A frame in time, and the share of them there has to be.
  static const inTime = Duration(milliseconds: 12);
  static const share = .95;
  static const minute = Duration(seconds: 60);

  /// Fewer frames than this say nothing: the screen stood still.
  static const enough = 240;

  Duration? _start;
  int _all = 0, _late = 0;
  bool _badBefore = false;

  /// One frame, whose slower half took [took] and which ended at [at]. True
  /// when the device cannot keep up.
  bool add(Duration took, Duration at) {
    final start = _start ??= at;
    var slow = false;
    if (at - start >= minute) {
      if (_all >= enough) {
        final bad = _late > _all * (1 - share);
        slow = bad && _badBefore;
        _badBefore = bad;
      }
      _start = at;
      _all = _late = 0;
    }
    _all++;
    if (took > inTime) _late++;
    return slow;
  }

  /// Forgets everything: the time before belongs to another page.
  void clear() {
    _start = null;
    _all = _late = 0;
    _badBefore = false;
  }
}

/// The frames of the trial scene.
class TvTrialFrames {
  /// The first ones build the page under it and compile the shaders.
  static const warmUp = 6;

  /// So many are enough to say; after [longest] what there is has to do.
  static const enough = 75;
  static const longest = Duration(seconds: 2);

  /// With fewer the screen was not drawn at all (the window is hidden).
  static const least = 10;

  int _seen = 0, _late = 0;
  int get _counted => math.max(0, _seen - warmUp);

  /// True when there are enough.
  bool add(Duration took) {
    _seen++;
    if (_seen > warmUp && took > TvFrameMinutes.inTime) _late++;
    return _counted >= enough;
  }

  /// Whether the device keeps up; null: nothing can be said.
  bool? get inTime =>
      _counted < least ? null : _late <= _counted * (1 - TvFrameMinutes.share);
}

class TvQuality extends ChangeNotifier {
  TvQuality(this.preferences, {this.log});

  final Preferences preferences;
  final void Function(String text)? log;

  /// A widget test draws no frames that could be timed.
  static bool get timesFrames =>
      !kIsWeb && !Platform.environment.containsKey('FLUTTER_TEST');

  /// A film is drawn, or what is over the pages: its frames are not ours.
  bool Function() busy = () => false;

  final _minutes = TvFrameMinutes();
  final _slow = <String>{};
  final _tried = <String>{};
  TvTrialFrames? _trial;
  Completer<void>? _enough;
  String? _screen;
  bool _watching = false, _due = false;

  /// The materials of a weak device are used now.
  bool get quiet => _screen != null && _slow.contains(_screen);

  /// The mode is on, on a screen this device was not tried on.
  bool get untried => _watching && !quiet && !_tried.contains(_screen);

  /// Times the trial scene, which is drawn now and not seen.
  Future<void> tryOut() async {
    final screen = _screen;
    if (!untried || _trial != null) return;
    final trial = _trial = TvTrialFrames();
    final enough = _enough = Completer<void>();
    await enough.future.timeout(TvTrialFrames.longest, onTimeout: () {});
    _trial = null;
    _enough = null;
    _minutes.clear();
    final inTime = trial.inTime;
    // Another screen came meanwhile, or the mode was left.
    if (inTime == null || screen == null || screen != _screen) return;
    if (inTime) {
      _tried.add(screen);
      await preferences.write(Preferences.tvTriedScreens, _tried.join(','));
    } else {
      _quiet(screen);
    }
  }

  void _quiet(String screen) {
    _slow.add(screen);
    log?.call('Frames are late at $screen: the quiet step'); // l10n-ignore
    notifyListeners();
    unawaited(preferences.write(Preferences.tvQuietScreens, _slow.join(',')));
  }

  /// What a device of [own] draws with in the TV mode.
  PaPerformanceProfile of(PaPerformanceProfile own) =>
      quiet ? PaPerformanceProfile.reduced : own;

  Future<void> load() async {
    final tried = await preferences.read(Preferences.tvTriedScreens);
    if (tried != null && tried.isNotEmpty) _tried.addAll(tried.split(','));
    final saved = await preferences.read(Preferences.tvQuietScreens);
    if (saved == null || saved.isEmpty) return;
    _slow.addAll(saved.split(','));
    if (quiet) notifyListeners();
  }

  /// The mode is on, over a screen of [width] by [height] pixels.
  void start(double width, double height) {
    final screen = '${width.round()}x${height.round()}';
    if (screen != _screen) {
      final before = quiet;
      _screen = screen;
      _due = false;
      _minutes.clear();
      if (quiet != before) scheduleMicrotask(notifyListeners);
    }
    if (_watching) return;
    _watching = true;
    SchedulerBinding.instance.addTimingsCallback(_timed);
  }

  void stop() {
    if (!_watching) return;
    _watching = false;
    _due = false;
    _enoughNow();
    _minutes.clear();
    SchedulerBinding.instance.removeTimingsCallback(_timed);
  }

  void _enoughNow() {
    final enough = _enough;
    if (enough != null && !enough.isCompleted) enough.complete();
  }

  void _timed(List<FrameTiming> frames) {
    for (final f in frames) {
      timed(
        Duration(
          microseconds: math.max(
            f.buildDuration.inMicroseconds,
            f.rasterDuration.inMicroseconds,
          ),
        ),
        Duration(
          microseconds: f.timestampInMicroseconds(FramePhase.rasterFinish),
        ),
      );
    }
  }

  @visibleForTesting
  void timed(Duration took, Duration at) {
    if (_trial case final trial?) {
      if (trial.add(took)) _enoughNow();
      return;
    }
    if (quiet || _due) return;
    if (busy()) return _minutes.clear();
    _due = _minutes.add(took, at);
  }

  /// Another page is shown: the time for what is due.
  void pageChanged() {
    final screen = _screen;
    if (!_due || screen == null) return;
    _due = false;
    _quiet(screen);
  }

  /// The person chose how much glass there is: measured anew from here.
  Future<void> forget() async {
    _slow.clear();
    _tried.clear();
    _due = false;
    _minutes.clear();
    notifyListeners();
    await preferences.write(Preferences.tvQuietScreens, null);
    await preferences.write(Preferences.tvTriedScreens, null);
  }

  @override
  void dispose() {
    stop();
    super.dispose();
  }
}
