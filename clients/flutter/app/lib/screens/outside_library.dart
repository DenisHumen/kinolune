// SPDX-License-Identifier: MPL-2.0

import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart' show MediaKitEngine;

import '../integration/player.dart';
import '../l10n/l10n.dart';
import '../platform/form_factor.dart';
import '../services/app_services.dart';
import 'playback.dart' show offerMusicResume;

/// Plays a video that is not a title of the library (BUG-291): a file from
/// the file browser or «Open with Kinolune», «Мои видео», a personal library.
/// The viewer gets the same player as for a film: the layout for a TV, the
/// languages and the sound of the profile, the sleep timer, the frame rate
/// of the screen, and the music it paused is offered back.
///
/// Such a video has no shared «Продолжить» and no sync; [onProgress] is for
/// a library that keeps the position itself. [pip] stands in for the system's
/// picture in picture. [route] opens the player with a route of its own.
Future<void> playOutsideLibrary(
  BuildContext context,
  PlayRequest request, {
  void Function(int positionMs, int durationMs)? onProgress,
  PlayerEngineFactory? engineFactory,
  Future<UpNextItem?> Function()? loadNext,
  SystemPip? pip,
  Route<void> Function(WidgetBuilder builder)? route,
}) async {
  final services = Services.read(context);
  final l = context.l10n;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final navigator = Navigator.of(context, rootNavigator: true);
  final tv = FormFactorScope.of(context) == FormFactor.tv;
  final musicInterrupted = services.music.pauseForVideo();
  // PLAY-AND-005, PLAY-DSK-008: the screen follows the video's frame rate.
  final display = DisplayMatcher.forDevice(
    tv: services.displayMatch.value,
    onTv: tv,
    window: services.monitorFrameRate.value,
  );
  // PLAY-AND-004: read before the player opens, so the first audio is right.
  final passthrough = AudioPassthrough(mode: services.audioOutputMode.value);
  await passthrough.prepare();
  if (context.mounted) {
    Widget player(BuildContext context) => PlayerScreen(
      filmHaptics: true,
      request: request,
      onProgress: onProgress ?? (_, _) {},
      pip: pip,
      engineFactory: display.wrap(
        passthrough.wrap(
          engineFactory ??
              services.playerEngineFactory ??
              MediaKitEngine.create,
        ),
      ),
      loadNext: loadNext,
      continuousPlayback: services.continuousPlayback.value,
      subtitleSettings: services.subtitleSettings,
      onSubtitleSettings: services.setSubtitleSettings,
      subtitleLanguages: services.subtitleLanguages,
      trackPolicy: services.trackPolicy.value,
      audioProcessing: services.audioProcessing,
      onAudioProcessing: services.setAudioProcessing,
      seekStep: Duration(seconds: services.skipSeconds.value),
      sleepTimer: services.sleepTimer,
      tvLayout: tv,
    );
    await navigator.push(
      route?.call(player) ??
          MaterialPageRoute<void>(fullscreenDialog: true, builder: player),
    );
    await display.restore();
  }
  if (musicInterrupted) offerMusicResume(services, messenger, l);
}
