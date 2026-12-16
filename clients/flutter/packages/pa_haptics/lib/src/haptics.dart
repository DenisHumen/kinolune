// SPDX-License-Identifier: MPL-2.0

import 'dart:async';

import 'package:flutter/foundation.dart';

import 'backends.dart';
import 'haptic_event.dart';

/// The one place the app asks for haptic feedback (UI-062). Widgets call
/// [fire] with what happened; the service decides whether to play it:
///
/// * only where it is [supported] (phones; the app sets it by the form
///   factor), never on desktops and TVs;
/// * only while the setting «Тактильная отдача» is [enabled];
/// * with «Уменьшить движение» (reduce motion) on, decorative events
///   ([HapticEvent.decorative]) are skipped;
/// * a repeat faster than [HapticEvent.minGap] is dropped.
///
/// The system switches (Android «Виброотклик при касании», iOS «Системная
/// тактильная отдача») are honoured by the native part.
class Haptics {
  Haptics({
    HapticsBackend? backend,
    bool Function()? reduceMotion,
    DateTime Function()? clock,
  }) : backend = backend ?? platformHapticsBackend(),
       _reduceMotion = reduceMotion ?? _systemReduceMotion,
       _clock = clock ?? DateTime.now;

  /// The app's service. Tests replace it (see [debugReplace]).
  static Haptics instance = Haptics();

  /// Replaces [instance] for a test and returns the previous one.
  @visibleForTesting
  static Haptics debugReplace(Haptics haptics) {
    final previous = instance;
    instance = haptics;
    return previous;
  }

  /// Fires [event] on [instance].
  static void play(HapticEvent event) => instance.fire(event);

  final HapticsBackend backend;
  final bool Function() _reduceMotion;
  final DateTime Function() _clock;
  final _last = <HapticEvent, DateTime>{};

  /// The device has haptics worth playing: a phone (not a desktop, a TV
  /// or a phone app stretched over a desktop window).
  bool supported = false;

  /// The setting «Тактильная отдача»; on by default.
  final ValueNotifier<bool> enabled = ValueNotifier(true);

  /// The setting «Сила отдачи»; medium by default.
  final ValueNotifier<HapticIntensity> intensity = ValueNotifier(
    HapticIntensity.medium,
  );

  /// Whether [fire] plays anything at all now.
  bool get active => supported && enabled.value;

  /// Plays [event] if it is wanted now (see the class comment).
  void fire(HapticEvent event) {
    if (!active) return;
    if (event.decorative && _reduceMotion()) return;
    final now = _clock();
    final last = _last[event];
    if (last != null && now.difference(last) < event.minGap) return;
    _last[event] = now;
    unawaited(_play(event, intensity.value));
  }

  /// Plays [event] at [level] whatever the throttle says: the preview of
  /// the intensity setting.
  void preview(HapticEvent event, HapticIntensity level) {
    if (!supported) return;
    unawaited(_play(event, level));
  }

  Future<void> _play(HapticEvent event, HapticIntensity level) async {
    try {
      await backend.play(event, level);
    } catch (e) {
      debugPrint('Haptics: ${event.name}: $e');
    }
  }

  /// Android's «Remove animations» or Apple's «Reduce Motion» (BUG-134).
  static bool _systemReduceMotion() {
    final f = PlatformDispatcher.instance.accessibilityFeatures;
    return f.disableAnimations || f.reduceMotion;
  }
}
