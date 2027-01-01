// SPDX-License-Identifier: MPL-2.0
//
// MUS-011: music through the app's own engine (`pa-audio` in the core) on
// iPhone, iPad and Mac. An experiment, off until the user turns it on;
// libmpv takes over wherever the own engine cannot play.

import 'package:flutter/foundation.dart';
import 'package:pa_core/music_engine.dart';

import '../integration/player.dart';
import 'core_dsd_streams.dart';
import 'preferences.dart';

class OwnMusicEngine {
  OwnMusicEngine(this._preferences);

  final Preferences _preferences;

  /// Only where the native output exists (`pa_media_session/darwin`).
  static bool get available =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.macOS);

  /// The user's choice, on this device.
  final ValueNotifier<bool> enabled = ValueNotifier(false);

  Future<void> load() async => enabled.value =
      available &&
      await _preferences.read(Preferences.experimentalOwnAudio) == 'true';

  /// What plays now goes on in the other engine at the same place.
  Future<void> setEnabled(bool on) async {
    enabled.value = on;
    await _preferences.write(
      Preferences.experimentalOwnAudio,
      on ? 'true' : null,
    );
  }

  /// The engines of the music player; [present] is the one of every other
  /// player (null — media_kit, which gets DSD files through the core).
  PlayerEngineFactory engineFactory(PlayerEngineFactory? present) {
    final base =
        present ??
        ({bool video = true}) => video
            ? MediaKitEngine.create()
            : MediaKitEngine.createMusic(dsd: const CoreDsdStreams());
    return ({bool video = true}) => !available || video
        ? base(video: video)
        : MusicEngineSwitch(
            own: enabled,
            ownEngine: () =>
                PaAudioEngine(core: _CoreEngine.new, output: ApplePcmOutput()),
            fallback: () => base(video: false),
          );
  }

  void dispose() => enabled.dispose();
}

/// `pa_core`'s engine as `pa_player` wants it.
class _CoreEngine implements MusicCore {
  _CoreEngine({required int sampleRate, required int channels})
    : _engine = NativeMusicEngine(sampleRate: sampleRate, channels: channels);

  final NativeMusicEngine _engine;

  @override
  void command(Map<String, Object?> command) => _engine.command(command);

  @override
  Map<String, Object?> status() => _engine.status();

  @override
  PcmSource retainOutput() => _engine.retainOutput();

  @override
  void dispose() => _engine.dispose();
}
