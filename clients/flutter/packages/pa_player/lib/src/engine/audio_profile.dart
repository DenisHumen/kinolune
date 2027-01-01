// SPDX-License-Identifier: MPL-2.0
import 'package:flutter/foundation.dart';

import '../play_request.dart';
import 'equalizer.dart';

export 'equalizer.dart';

/// Which ReplayGain value the engine applies (MUS-002).
enum ReplayGainMode {
  /// No loudness normalisation.
  off,

  /// Per-track gain: every track at the same loudness (shuffle, mixes).
  track,

  /// Per-album gain: keeps the loudness differences inside an album.
  album,

  /// `album` while an album plays in order, `track` otherwise
  /// (resolved by [AudioProfile.resolveFor]; engines treat it as `track`).
  auto,
}

/// Audio-mode settings for music playback (MUS-002, research 02 §5.2,
/// variant A: libmpv in audio mode). Engine-agnostic: [MediaKitEngine] maps
/// it to mpv properties with [mpvProperties]; a future Media3 or own engine
/// (MUS-008) maps the same fields.
///
/// The gain values themselves come from the files' tags (`REPLAYGAIN_*`, and
/// `R128_*` for Opus) — the same tags MUS-001 stores in `music_tracks.rg_*`.
@immutable
class AudioProfile {
  const AudioProfile({
    this.gapless = true,
    this.replayGain = ReplayGainMode.auto,
    this.preampDb = 0,
    this.preventClipping = true,
    this.fallbackDb = 0,
    this.exclusive = false,
    this.dsdToDac = false,
    this.equalizer = const Equalizer(),
  });

  /// Plays the next track without re-opening the audio output and decodes
  /// it ahead of time (`gapless-audio`, `prefetch-playlist`).
  final bool gapless;
  final ReplayGainMode replayGain;

  /// Added to the ReplayGain value, dB (-15..15).
  final double preampDb;

  /// Lowers the gain so that `gain × peak` does not exceed full scale.
  final bool preventClipping;

  /// Gain for files without ReplayGain tags, dB (-200..60).
  final double fallbackDb;

  /// The audio device belongs to the player alone while it plays (MUS-009):
  /// WASAPI exclusive on Windows, hog mode on a Mac, ALSA on Linux, a USB
  /// DAC on Android 14. How it is done is `ExclusiveDevice`.
  final bool exclusive;

  /// With [exclusive], on a desktop: a DSD file reaches the DAC as DSD (DoP,
  /// MUS-010) where nothing changes its sound. Only for a DAC that knows it.
  final bool dsdToDac;

  /// Whether DoP may go out with these settings. ReplayGain does not count:
  /// the DSD has no gain of its own then.
  bool get dopCapable =>
      exclusive && dsdToDac && !equalizer.active && fallbackDb == 0;

  /// The 10-band equalizer of the profile (MUS-015); off by default.
  final Equalizer equalizer;

  /// Nothing changes the samples on their way out: no equalizer. (Volume
  /// and ReplayGain are MUS-009's concern; this only says what MUS-015
  /// adds.)
  bool get bitPerfectCapable => !equalizer.active;

  AudioProfile copyWith({
    bool? gapless,
    ReplayGainMode? replayGain,
    double? preampDb,
    bool? preventClipping,
    double? fallbackDb,
    bool? exclusive,
    bool? dsdToDac,
    Equalizer? equalizer,
  }) => AudioProfile(
    gapless: gapless ?? this.gapless,
    replayGain: replayGain ?? this.replayGain,
    preampDb: preampDb ?? this.preampDb,
    preventClipping: preventClipping ?? this.preventClipping,
    fallbackDb: fallbackDb ?? this.fallbackDb,
    exclusive: exclusive ?? this.exclusive,
    dsdToDac: dsdToDac ?? this.dsdToDac,
    equalizer: equalizer ?? this.equalizer,
  );

  /// Replaces [ReplayGainMode.auto] by `album` when [order] (the play order)
  /// is one album in order — every track has the same album key
  /// ([PlayRequest.albumId], else [PlayRequest.album]) and [shuffled] is
  /// false — and by `track` otherwise.
  AudioProfile resolveFor(List<PlayRequest> order, {required bool shuffled}) {
    if (replayGain != ReplayGainMode.auto) return this;
    return copyWith(
      replayGain: !shuffled && isSingleAlbum(order)
          ? ReplayGainMode.album
          : ReplayGainMode.track,
    );
  }

  /// True when all [tracks] share one non-empty album key.
  static bool isSingleAlbum(List<PlayRequest> tracks) {
    String? key(PlayRequest t) {
      final k = t.albumId ?? t.album;
      return k == null || k.isEmpty ? null : k;
    }

    if (tracks.isEmpty) return false;
    final first = key(tracks.first);
    return first != null && tracks.every((t) => key(t) == first);
  }

  /// mpv properties (all of them can change while playing).
  Map<String, String> get mpvProperties => {
    // MUS-009: `yes` keeps the output of the first track and resamples the
    // rest to it; `weak` opens it anew where the format changes.
    'gapless-audio': !gapless
        ? 'no'
        : exclusive
        ? 'weak'
        : 'yes',
    'prefetch-playlist': gapless ? 'yes' : 'no',
    'replaygain': switch (replayGain) {
      ReplayGainMode.off => 'no',
      ReplayGainMode.track || ReplayGainMode.auto => 'track',
      ReplayGainMode.album => 'album',
    },
    'replaygain-preamp': _db(preampDb.clamp(-15, 15)),
    // mpv: "yes" *allows* clipping; "no" lowers the gain to avoid it.
    'replaygain-clip': preventClipping ? 'no' : 'yes',
    'replaygain-fallback': _db(fallbackDb.clamp(-200, 60)),
    'af': equalizer.mpvFilter,
  };

  static String _db(num v) => v.toStringAsFixed(2);

  @override
  bool operator ==(Object other) =>
      other is AudioProfile &&
      other.gapless == gapless &&
      other.replayGain == replayGain &&
      other.preampDb == preampDb &&
      other.preventClipping == preventClipping &&
      other.fallbackDb == fallbackDb &&
      other.exclusive == exclusive &&
      other.dsdToDac == dsdToDac &&
      other.equalizer == equalizer;

  @override
  int get hashCode => Object.hash(
    gapless,
    replayGain,
    preampDb,
    preventClipping,
    fallbackDb,
    exclusive,
    dsdToDac,
    equalizer,
  );

  @override
  String toString() => 'AudioProfile($mpvProperties)';
}
