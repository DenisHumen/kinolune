// SPDX-License-Identifier: MPL-2.0
//
// PLAY-023: when the phone does not vibrate with the film. Pure rules over
// what the platform reports.

import 'dart:math' as math;

import 'package:flutter/foundation.dart';

/// Where the sound goes.
enum SoundRoute {
  /// The phone's own speaker (or its receiver).
  speaker,
  headphones,
  airplay,

  /// Another device plays the film (Chromecast).
  cast,

  /// HDMI, DisplayPort.
  display,

  /// USB, line out, a car, anything else.
  other;

  static SoundRoute fromName(Object? name) => SoundRoute.values.firstWhere(
    (r) => r.name == name,
    orElse: () => SoundRoute.other,
  );
}

/// Why the phone does not vibrate now.
enum FilmHapticsBlock {
  /// The switch, «Тактильная отдача» or a strength of 0 %.
  off,

  /// The device has nothing to play it with.
  unsupported,
  background,
  pictureInPicture,
  headphones,
  airplay,
  cast,
  externalDisplay,
  otherOutput,
  lowPowerMode,
  lowBattery,

  /// The phone lies on a table or stands in a holder.
  notInHand,
}

/// What the platform knows, as sent by the native side.
@immutable
class FilmHapticsSurroundings {
  const FilmHapticsSurroundings({
    this.routes = const {SoundRoute.speaker},
    this.externalDisplay = false,
    this.lowPowerMode = false,
    this.battery,
  });

  factory FilmHapticsSurroundings.fromMap(Map<Object?, Object?> map) {
    final battery = map['battery'];
    return FilmHapticsSurroundings(
      routes: {
        for (final r in map['routes'] as List? ?? const [])
          SoundRoute.fromName(r),
      },
      externalDisplay: map['externalDisplay'] == true,
      lowPowerMode: map['lowPowerMode'] == true,
      // Negative: the system does not say.
      battery: battery is num && battery >= 0 ? battery.toDouble() : null,
    );
  }

  /// Empty while nothing plays.
  final Set<SoundRoute> routes;
  final bool externalDisplay;
  final bool lowPowerMode;

  /// 0..1; null: unknown.
  final double? battery;
}

/// The rules, in the order they are asked.
class FilmHapticsGate {
  FilmHapticsGate._();

  /// Below this charge the motor rests.
  static const double lowBattery = 0.20;

  static FilmHapticsBlock? check({
    required bool enabled,
    required bool supported,
    required bool foreground,
    required bool pictureInPicture,
    required bool inHand,
    required FilmHapticsSurroundings around,
  }) {
    if (!supported) return FilmHapticsBlock.unsupported;
    if (!enabled) return FilmHapticsBlock.off;
    if (!foreground) return FilmHapticsBlock.background;
    if (pictureInPicture) return FilmHapticsBlock.pictureInPicture;
    for (final route in around.routes) {
      switch (route) {
        case SoundRoute.speaker:
          break;
        case SoundRoute.headphones:
          return FilmHapticsBlock.headphones;
        case SoundRoute.airplay:
          return FilmHapticsBlock.airplay;
        case SoundRoute.cast:
          return FilmHapticsBlock.cast;
        case SoundRoute.display:
          return FilmHapticsBlock.externalDisplay;
        case SoundRoute.other:
          return FilmHapticsBlock.otherOutput;
      }
    }
    if (around.externalDisplay) return FilmHapticsBlock.externalDisplay;
    if (around.lowPowerMode) return FilmHapticsBlock.lowPowerMode;
    final battery = around.battery;
    if (battery != null && battery < lowBattery) {
      return FilmHapticsBlock.lowBattery;
    }
    if (!inHand) return FilmHapticsBlock.notInHand;
    return null;
  }
}

/// How the phone was held during about a second.
@immutable
class HoldSample {
  const HoldSample({
    required this.seconds,
    required this.tilt,
    required this.faceDown,
  });

  factory HoldSample.fromMap(Map<Object?, Object?> map) => HoldSample(
    seconds: (map['seconds'] as num?)?.toDouble() ?? 0,
    tilt: (map['tilt'] as num?)?.toDouble() ?? 0,
    faceDown: map['faceDown'] == true,
  );

  final double seconds;

  /// How far the direction of gravity moved, degrees. A hand is never still;
  /// the phone's own vibration does not tilt it, so it does not count.
  final double tilt;
  final bool faceDown;
}

/// Tells a phone in the hand from one on a table or in a holder.
class HoldDetector {
  /// A phone that tilts less than this within a second is not held…
  static const double stillTilt = 0.15;

  /// …and one that tilts more has been picked up.
  static const double movedTilt = 0.40;

  /// Seconds without movement until the phone counts as put down.
  static const double restAfter = 8;
  static const double faceDownAfter = 2;

  double _still = 0;
  double _faceDown = 0;

  bool get inHand => _inHand;
  bool _inHand = true;

  /// True when [inHand] changed.
  bool add(HoldSample s) {
    final was = _inHand;
    _faceDown = s.faceDown ? math.min(_faceDown + s.seconds, 60) : 0;
    if (s.tilt < stillTilt) {
      _still = math.min(_still + s.seconds, 60);
    } else if (s.tilt >= movedTilt || _inHand) {
      _still = 0;
    }
    _inHand = _still < restAfter && _faceDown < faceDownAfter;
    return _inHand != was;
  }

  void reset() {
    _still = _faceDown = 0;
    _inHand = true;
  }
}
