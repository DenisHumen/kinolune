// SPDX-License-Identifier: MPL-2.0
//
// UI-076: what the first frame needs to know about the device.

import 'dart:async';
import 'dart:io' show Platform;

import 'package:pa_design/pa_design.dart'
    show PaCrescentShader, PaLiquidGlass, PaPerformanceProfile, PaSpectral;
import 'package:pa_haptics/pa_haptics.dart';
import 'package:pa_ui_sounds/pa_ui_sounds.dart';
import 'package:path_provider/path_provider.dart';

import '../integration/player.dart' show PlayerScreen;
import '../platform/form_factor.dart';
import '../platform/performance_profile.dart';
import 'start_trace.dart';

class StartDevice {
  const StartDevice({
    required this.formFactor,
    required this.performance,
    required this.dataDir,
  });

  final FormFactor formFactor;
  final PaPerformanceProfile performance;

  /// The app's folder: the library, the settings, the logs.
  final String dataDir;
}

/// Asks the platform, all at once.
Future<StartDevice> readStartDevice() async {
  final (formFactor, performance, dir) = await StartTrace.instance.step(
    'device',
    () => (
      detectFormFactor(),
      // DSN-012: Fire TV and weak TV boxes get the liquid glass without blur.
      detectPerformanceProfile(),
      getApplicationSupportDirectory(),
    ).wait,
  );
  // DSN-050: the liquid glass lens; without it (Skia, an old GPU) PaGlass
  // keeps the frosted recipe. Loaded before the first frame so the glass
  // does not change under the eye.
  // DSN-053: the ring of light around the first button; without it a plain
  // rim would change into it a moment later. For all: it has no blur. On
  // Windows it grows out of the plain rim with the lens (late_lens.dart).
  await StartTrace.instance.step(
    'glass',
    () => [
      if (performance == PaPerformanceProfile.full) PaLiquidGlass.preload(),
      PaSpectral.preload(),
    ].wait,
  );
  // DSN-054: the glass moon of the first run. Nothing waits for it: the
  // light comes up on the moon after the first frame.
  unawaited(PaCrescentShader.preload());
  // UI-062: haptic feedback only on phones; TVs and desktops play nothing.
  Haptics.instance.supported = formFactor == FormFactor.phone;
  // PLAY-023: a film's bass in the hand; on by itself on the iPhone only.
  FilmHaptics.instance.onByDefault = Platform.isIOS;
  unawaited(FilmHaptics.instance.detect());
  // UI-065: soft interface sounds, on by default on TV only, and that is what
  // a computer is in its TV mode (AppServices turns them on with it). Android
  // and Windows play them, elsewhere the backend is silent; never over a video.
  UiSounds.instance
    ..onByDefault =
        formFactor == FormFactor.tv || formFactor == FormFactor.desktop
    ..quiet = (() => PlayerScreen.anyOpen.value)
    ..supported = formFactor != FormFactor.desktop;
  return StartDevice(
    formFactor: formFactor,
    performance: performance,
    dataDir: dir.path,
  );
}
