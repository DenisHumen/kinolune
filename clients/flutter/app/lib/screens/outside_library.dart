// SPDX-License-Identifier: MPL-2.0

import 'package:material_ui/material_ui.dart';

import '../integration/player.dart';
import '../l10n/l10n.dart';
import '../platform/form_factor.dart';
import '../platform/subtitle_file_picker.dart';
import '../services/app_services.dart';
import '../tv_mode/quick_menu/quick_menu.dart' show quickMenuOverFilm;
import 'playback.dart'
    show claimPausedMusic, isLastVideo, offerMusicResume, pauseMusicForVideo;
import 'video_opening.dart';

/// Plays a video that is not a title of the library (BUG-291): a file from
/// the file browser or «Open with Kinolune», «Мои видео», a personal library.
/// The viewer gets the same player as for a film: the layout for a TV, the
/// languages and the sound of the profile, the sleep timer, the frame rate
/// of the screen, and the music it paused is offered back.
///
/// Such a video has no shared «Продолжить» and no sync; [onProgress] is for
/// a library that keeps the position itself. [pip] stands in for the system's
/// picture in picture. [route] opens the player with a route of its own.
///
/// UI-076: a film that still waits for the services gives way. Who has to wait
/// before calling this (for the address of the video) does it first, see
/// [OutsideVideo].
Future<void> playOutsideLibrary(
  BuildContext context,
  PlayRequest request, {
  void Function(int positionMs, int durationMs)? onProgress,
  PlayerEngineFactory? engineFactory,
  Future<UpNextItem?> Function()? loadNext,
  SystemPip? pip,
  Route<void> Function(WidgetBuilder builder)? route,
  OutsideVideo? video,
}) async {
  final mine = video ?? OutsideVideo(context);
  final services = Services.read(context);
  final navigator = Navigator.of(context, rootNavigator: true);
  final tv = FormFactorScope.of(context) == FormFactor.tv;
  try {
    pauseMusicForVideo(services.music);
    // PLAY-AND-005, PLAY-DSK-008: the screen follows the video's frame rate.
    final display = DisplayMatcher.forDevice(
      tv: services.displayMatch.value,
      onTv: tv,
      window: services.monitorFrameRate.value,
    );
    // PLAY-AND-004: read before the player opens, so the first audio is right.
    final passthrough = AudioPassthrough(mode: services.audioOutputMode.value);
    await passthrough.prepare();
    if (context.mounted && mine.wanted) {
      Widget player(BuildContext context) => PlayerScreen(
        loudness: Services.read(context).loudness,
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
        pickSubtitleFile: subtitleFilePicker,
        trackPolicy: services.trackPolicy.value,
        audioProcessing: services.audioProcessing,
        onAudioProcessing: services.setAudioProcessing,
        seekStep: Duration(seconds: services.skipSeconds.value),
        sleepTimer: services.sleepTimer,
        tvLayout: tv,
        onQuickMenu: quickMenuOverFilm(context),
      );
      await navigator.push(
        route?.call(player) ??
            MaterialPageRoute<void>(fullscreenDialog: true, builder: player),
      );
      await display.restore();
    }
  } finally {
    mine.ended();
  }
}

/// A video from outside the library from the moment it was asked for: it
/// takes the place of a film that still waits for the services (UI-076) and
/// answers for the music that film may have paused.
class OutsideVideo {
  OutsideVideo(BuildContext context)
    : _services = Services.read(context),
      _messenger = ScaffoldMessenger.maybeOf(context),
      _l = context.l10n {
    VideoOpening.drop(forVideo: true);
  }

  final AppServices _services;
  final ScaffoldMessengerState? _messenger;
  final AppLocalizations _l;
  final Object _claim = claimPausedMusic();

  /// No other video was started since.
  bool get wanted => isLastVideo(_claim);

  /// Closed, or not [played]: then the offer comes after the message that
  /// says why.
  void ended({bool played = true}) => offerMusicResume(
    _services,
    _messenger,
    _l,
    video: _claim,
    queued: !played,
  );
}
