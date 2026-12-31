// SPDX-License-Identifier: MPL-2.0

import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:pa_player_android/pa_player_android.dart';

import 'library.dart';

/// Which player plays videos on Android (PLAY-AND-003, ADR-0179).
enum AndroidPlayer {
  /// media_kit (libmpv) with the app's OSD.
  standard,

  /// Media3 (ExoPlayer) in a native Activity, beta.
  media3;

  /// `media3`; anything else is [standard].
  static AndroidPlayer fromName(String? name) =>
      name == media3.name ? media3 : standard;
}

/// Where a Media3 playback stopped, for the progress.
typedef Media3Result = ({int positionMs, int durationMs});

/// The position to keep from the Media3 engine [state] (`EngineState` JSON):
/// the end of a finished video, else where it stopped ([startMs] if the
/// state has no position).
Media3Result media3Position(
  Map<String, Object?> state, {
  required int startMs,
  int? durationMs,
}) {
  final duration = _int(state['duration_ms']) ?? durationMs ?? 0;
  final completed = state['completed'] == true;
  final position = completed && duration > 0
      ? duration
      : _int(state['position_ms']) ?? startMs;
  return (positionMs: position, durationMs: duration);
}

int? _int(Object? v) => v is num ? v.toInt() : null;

/// Stands in for [PaPlayerAndroid.takeLastPlayback] in tests of the start.
@visibleForTesting
Future<({String tag, Map<String, Object?> state})?> Function()?
debugTakeLastPlayback;

/// On start (Android): a Media3 playback whose answer was lost — the system
/// destroyed the app's screen or process while the player was in front —
/// gets its position saved now, so «Продолжить» shows it. [take] is
/// replaceable in tests. [stillWanted] is asked before the write (the
/// profile that watched is active); a place kept since [since] is newer.
Future<void> restoreMedia3Progress(
  Library library, {
  bool Function()? stillWanted,
  DateTime? since,
  Future<({String tag, Map<String, Object?> state})?> Function()? take,
  DateTime Function() clock = DateTime.now,
}) async {
  // The system itself, not [defaultTargetPlatform]: a widget test is
  // «Android», but nobody answers there, and a profile switch waits for this.
  take ??= debugTakeLastPlayback;
  if (take == null && !Platform.isAndroid) return;
  final ({String tag, Map<String, Object?> state})? last;
  try {
    last = await (take ?? PaPlayerAndroid.takeLastPlayback)();
  } on MissingPluginException {
    return;
  } on PlatformException catch (e) {
    debugPrint('Media3 last playback not read: $e');
    return;
  }
  // Without a name: a guest watched it (DSN-073).
  if (last == null || last.tag.isEmpty) return;
  final p = media3Position(last.state, startMs: 0);
  if (p.positionMs <= 0 || p.durationMs <= 0) return;
  try {
    final kept = since == null ? null : await library.progress(last.tag);
    if (kept != null && !kept.updatedAt.isBefore(since!)) return;
    if (!(stillWanted?.call() ?? true)) return;
    // DSN-018: the journal hears the end of what it saw begin.
    if (library case final LibraryForYou journal) {
      try {
        await journal.watchRecover(
          last.tag,
          Duration(milliseconds: p.positionMs),
          Duration(milliseconds: p.durationMs),
          at: clock(),
        );
      } catch (e) {
        debugPrint('Watch journal: ${e.runtimeType}');
      }
    }
    await library.saveProgress(
      Progress(
        itemId: last.tag,
        positionMs: p.positionMs,
        durationMs: p.durationMs,
        updatedAt: clock(),
      ),
    );
  } catch (e) {
    debugPrint('Media3 position of ${last.tag} not saved: $e');
  }
}
