// SPDX-License-Identifier: MPL-2.0
import 'package:flutter/foundation.dart';

/// How loud everything of the app plays (DSN-064): one level for the music
/// and for every film, which stays from one to the next. It is the level the
/// person set; a short sound of another app, the sleep timer and «mute» of a
/// film go on from it.
class PlayerLoudness extends ValueNotifier<double> {
  /// [level] 0..100.
  PlayerLoudness([double level = 100]) : super(level.clamp(0.0, 100.0)) {
    if (value > 0) _heard = value;
  }

  double _heard = 100;

  /// What comes back after silence: the last level that was heard.
  double get heard => _heard;

  @override
  set value(double level) {
    final to = level.clamp(0.0, 100.0);
    if (to > 0) _heard = to;
    super.value = to;
  }

  void step(double by) => value += by;

  /// Silent, or as loud as before.
  void toggle() => value = value > 0 ? 0 : _heard;
}
