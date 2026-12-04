// SPDX-License-Identifier: MPL-2.0
//
// BUG-029: a live Twitch embed in WebKitGTK (store builds on Linux) may
// stay on one frame after an ad break — «Commercial break in progress ·
// Ad (0:00)» or the last picture of the stream — for as long as it is left
// open; the same stream in our own player, or a new embed, goes on. The
// embed API has no event for it (no error, no ended), so the page reports
// the player's position every few seconds ([TwitchEmbedEventKind.tick])
// and this watchdog notices that the position no longer moves while the
// player says it is playing. The screen then opens a new embed at the
// live edge, which is what the viewer would do by hand.
//
// Twitch rules: ads are never skipped or hidden. An ad break that plays
// moves the position like the stream does (the ads are stitched into it:
// two 3-minute breaks in WebKitGTK on 2026-12-04, the position went on
// all the time), so the watchdog does not see one; a new embed plays the
// ads Twitch gives it.

import 'package:flutter/foundation.dart';

/// What the watchdog sees.
enum TwitchEmbedStall {
  /// The position moves, the player is paused, or nothing is known yet.
  none,

  /// The position has not moved for [TwitchEmbedWatchdog.stuckAfter]
  /// while the player was playing.
  stuck,
}

class TwitchEmbedWatchdog {
  TwitchEmbedWatchdog({
    this.stuckAfter = defaultStuckAfter,
    this.maxReloads = 3,
    this.reloadWindow = const Duration(minutes: 30),
    DateTime Function()? clock,
  }) : clock = clock ?? DateTime.now;

  /// Far longer than any buffering the stream gets over by itself.
  static const defaultStuckAfter = Duration(seconds: 90);

  /// The position moved: anything beyond the jitter of one report.
  static const _moved = Duration(milliseconds: 500);

  final Duration stuckAfter;

  /// Automatic reloads within [reloadWindow]; past them the screen only
  /// says the stream is stuck and offers the reload button (a stream
  /// that freezes every time is not reloaded in a loop).
  final int maxReloads;
  final Duration reloadWindow;
  final DateTime Function() clock;

  Duration? _last;
  DateTime? _movedAt;

  /// The position has moved at least once in this embed: a page whose
  /// player never reports a moving position is never judged.
  var _armed = false;
  final _reloads = <DateTime>[];

  /// A report of the page: the player's position and whether it is
  /// paused (or not playing at all: offline, ended, failed).
  TwitchEmbedStall tick(Duration position, {required bool paused}) {
    final now = clock();
    final last = _last;
    _last = position;
    if (paused) {
      _movedAt = null;
      return TwitchEmbedStall.none;
    }
    if (last == null || (position - last).abs() > _moved) {
      if (last != null) _armed = true;
      _movedAt = now;
      return TwitchEmbedStall.none;
    }
    final since = _movedAt;
    if (since == null) {
      // Playing again after a pause: count from here.
      _movedAt = now;
      return TwitchEmbedStall.none;
    }
    if (!_armed || now.difference(since) < stuckAfter) {
      return TwitchEmbedStall.none;
    }
    return TwitchEmbedStall.stuck;
  }

  /// May the screen reload the embed now: records the reload when yes.
  bool takeReload() {
    final now = clock();
    _reloads.removeWhere((at) => now.difference(at) >= reloadWindow);
    if (_reloads.length >= maxReloads) return false;
    _reloads.add(now);
    return true;
  }

  /// A new embed page: positions start over, the reload history stays.
  void restart() {
    _last = null;
    _movedAt = null;
    _armed = false;
  }

  @visibleForTesting
  int get reloadsInWindow => _reloads.length;
}
