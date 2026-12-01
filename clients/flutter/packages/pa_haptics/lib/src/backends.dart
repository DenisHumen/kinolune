// SPDX-License-Identifier: MPL-2.0

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'haptic_event.dart';

/// Plays the pattern of an event on the device (UI-062).
abstract class HapticsBackend {
  const HapticsBackend();

  Future<void> play(HapticEvent event, HapticIntensity intensity);
}

/// Desktops, TVs, tests: nothing.
class NoopHapticsBackend extends HapticsBackend {
  const NoopHapticsBackend();

  @override
  Future<void> play(HapticEvent event, HapticIntensity intensity) async {}
}

/// The native part of this package: `PaHapticsPlugin` on Android
/// (VibrationEffect) and iOS (Core Haptics, UIFeedbackGenerator).
class MethodChannelHapticsBackend extends HapticsBackend {
  const MethodChannelHapticsBackend();

  static const channel = MethodChannel('app.kinolune/haptics');

  @override
  Future<void> play(HapticEvent event, HapticIntensity intensity) async {
    try {
      await channel.invokeMethod<bool>('play', {
        'event': event.name,
        'intensity': intensity.name,
      });
    } on MissingPluginException {
      // An embedder without the plugin (an iOS build before its runner
      // registers plugins): stay silent.
    } on PlatformException catch (e) {
      debugPrint('Haptics: ${event.name}: ${e.message}');
    }
  }
}

/// Records what would be played: for tests.
class FakeHapticsBackend extends HapticsBackend {
  final played = <(HapticEvent, HapticIntensity)>[];

  List<HapticEvent> get events => [for (final p in played) p.$1];

  void clear() => played.clear();

  @override
  Future<void> play(HapticEvent event, HapticIntensity intensity) async =>
      played.add((event, intensity));
}

/// The backend of this platform.
HapticsBackend platformHapticsBackend() {
  if (kIsWeb) return const NoopHapticsBackend();
  return switch (defaultTargetPlatform) {
    TargetPlatform.android ||
    TargetPlatform.iOS => const MethodChannelHapticsBackend(),
    _ => const NoopHapticsBackend(),
  };
}
