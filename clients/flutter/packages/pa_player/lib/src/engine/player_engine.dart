// SPDX-License-Identifier: MPL-2.0
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:pa_haptics/pa_haptics.dart' show FilmSoundSource;

import '../play_request.dart';
import '../subtitles/subtitle_rendering.dart';
import '../video/osd_model.dart';
import 'audio_processing.dart';
import 'audio_profile.dart';
import 'playback_error.dart';
import 'playback_stats.dart';

/// Repeat mode for a playlist.
enum QueueRepeat { off, all, one }

/// An audio, subtitle or video track as exposed to the UI.
@immutable
class MediaTrack {
  const MediaTrack({
    required this.id,
    this.title,
    this.language,
    this.codec,
    this.external = false,
    this.forced = false,
    this.hearingImpaired = false,
    this.isDefault = false,
    this.commentary = false,
    this.audioDescription = false,
    this.channels,
    this.width,
    this.height,
    this.fps,
    this.sourceId,
  });

  /// Engine-specific id. `'no'` means "off" (subtitles).
  final String id;
  final String? title;
  final String? language;
  final String? codec;

  /// Loaded from a separate file.
  final bool external;

  /// Subtitles: forced (only the foreign-language lines).
  final bool forced;

  /// Subtitles: SDH / hearing impaired.
  final bool hearingImpaired;

  /// Marked as the default track (container flag or file name).
  final bool isDefault;

  /// A commentary track (director's commentary): never picked by itself
  /// (PLAY-004).
  final bool commentary;

  /// Audio: audio description for the blind (container flag
  /// `visual-impaired` or the title); never picked by itself.
  final bool audioDescription;

  /// Audio: number of channels in the file (6 for 5.1), if known.
  final int? channels;

  /// Video: picture size and frame rate, if known (UI-014 video tab).
  final int? width;
  final int? height;
  final double? fps;

  /// Id of the stream in the container (libmpv's `src-id`: the PID of an
  /// MPEG-TS stream); null: not known.
  final int? sourceId;

  static const off = MediaTrack(id: 'no', title: 'Off');

  bool get isOff => id == 'no';

  /// Human-readable label: "English · ac3", "Track 2", "Off".
  String get label {
    if (isOff) return 'Off';
    final parts = <String>[
      if (title != null && title!.isNotEmpty) title!,
      if (language != null && language!.isNotEmpty) language!,
    ];
    final head = parts.isEmpty ? 'Track $id' : parts.join(' · ');
    return codec == null ? head : '$head ($codec)';
  }

  @override
  bool operator ==(Object other) => other is MediaTrack && other.id == id;

  @override
  int get hashCode => id.hashCode;
}

/// Immutable snapshot of the player.
@immutable
class EngineState {
  const EngineState({
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.buffer = Duration.zero,
    this.playing = false,
    this.buffering = false,
    this.completed = false,
    this.rate = 1.0,
    this.volume = 100,
    this.playlistIndex = 0,
    this.audioTracks = const [],
    this.subtitleTracks = const [],
    this.audioTrack,
    this.subtitleTrack,
    this.videoTracks = const [],
    this.videoTrack,
    this.videoWidth,
    this.videoHeight,
    this.info = const {},
    this.error,
    this.subtitleLines = const [],
    this.subtitleDelay = Duration.zero,
    this.audioDelay = Duration.zero,
    this.subtitleRenderer = SubtitleRenderer.overlay,
    this.chapters = const [],
    this.stats = const {},
    this.playbackStats,
  });

  final Duration position;
  final Duration duration;
  final Duration buffer;
  final bool playing;
  final bool buffering;

  /// End of the media (or of the whole playlist) was reached.
  /// libmpv says so too when it can read no more (the share or the drive
  /// is gone, BUG-233): it is the end only if [nearEnd].
  final bool completed;

  /// The position is at the duration, which some files overstate a little.
  bool get nearEnd {
    final slack = duration * 0.02;
    const least = Duration(seconds: 5);
    return duration - position <= (slack > least ? slack : least);
  }

  final double rate;

  /// 0..100.
  final double volume;

  /// Index of the current entry in the engine playlist.
  final int playlistIndex;
  final List<MediaTrack> audioTracks;

  /// Real subtitle tracks (without the synthetic "Off" entry).
  final List<MediaTrack> subtitleTracks;
  final MediaTrack? audioTrack;

  /// `null` or [MediaTrack.off] when subtitles are disabled.
  final MediaTrack? subtitleTrack;

  /// Video streams of the file (UI-014): more than one only in rare files
  /// (another angle, a 3D or a low-resolution copy). Filled by engines
  /// that implement [VideoTrackEngine].
  final List<MediaTrack> videoTracks;
  final MediaTrack? videoTrack;
  final int? videoWidth;
  final int? videoHeight;

  /// Technical summary for the info overlay (codec, resolution, ...).
  final Map<String, String> info;

  /// A failure that stops playback (BUG-003): set only for fatal engine
  /// errors, cleared when a file is opened or playback goes on. Harmless
  /// engine messages never set it.
  final PlaybackError? error;

  /// Text of the subtitle shown now, one entry per line; drawn by the
  /// player's own overlay with the user's style (PLAY-007).
  final List<String> subtitleLines;

  /// Subtitle delay: positive shows subtitles later, negative earlier.
  final Duration subtitleDelay;

  /// Audio delay (PLAY-004): positive plays the sound later, negative
  /// earlier.
  final Duration audioDelay;

  /// Who draws the selected subtitle track (PLAY-006): the player's overlay
  /// from [subtitleLines], or the engine itself (styled ASS, PGS, VobSub),
  /// in which case the overlay stays empty.
  final SubtitleRenderer subtitleRenderer;

  /// Chapters of the open file, sorted by start (UI-013 scrubber markers);
  /// empty when it has none.
  final List<PlaybackChapter> chapters;

  /// Extra rows of the stats overlay that are not in [playbackStats]
  /// (live latency, A/V sync), filled only while
  /// [StatsEngine.setStatsActive] is on. Keys are English and translated
  /// by `PaPlayerStrings.engineInfoKey`.
  final Map<String, String> stats;

  /// The stats model every engine fills (PLAY-010), refreshed while
  /// [StatsEngine.setStatsActive] is on; null before the first reading.
  final PlaybackStats? playbackStats;

  EngineState copyWith({
    Duration? position,
    Duration? duration,
    Duration? buffer,
    bool? playing,
    bool? buffering,
    bool? completed,
    double? rate,
    double? volume,
    int? playlistIndex,
    List<MediaTrack>? audioTracks,
    List<MediaTrack>? subtitleTracks,
    MediaTrack? audioTrack,
    MediaTrack? subtitleTrack,
    List<MediaTrack>? videoTracks,
    MediaTrack? videoTrack,
    int? videoWidth,
    int? videoHeight,
    Map<String, String>? info,
    PlaybackError? error,
    bool clearError = false,
    List<String>? subtitleLines,
    Duration? subtitleDelay,
    Duration? audioDelay,
    SubtitleRenderer? subtitleRenderer,
    List<PlaybackChapter>? chapters,
    Map<String, String>? stats,
    PlaybackStats? playbackStats,
  }) {
    return EngineState(
      position: position ?? this.position,
      duration: duration ?? this.duration,
      buffer: buffer ?? this.buffer,
      playing: playing ?? this.playing,
      buffering: buffering ?? this.buffering,
      completed: completed ?? this.completed,
      rate: rate ?? this.rate,
      volume: volume ?? this.volume,
      playlistIndex: playlistIndex ?? this.playlistIndex,
      audioTracks: audioTracks ?? this.audioTracks,
      subtitleTracks: subtitleTracks ?? this.subtitleTracks,
      audioTrack: audioTrack ?? this.audioTrack,
      subtitleTrack: subtitleTrack ?? this.subtitleTrack,
      videoTracks: videoTracks ?? this.videoTracks,
      videoTrack: videoTrack ?? this.videoTrack,
      videoWidth: videoWidth ?? this.videoWidth,
      videoHeight: videoHeight ?? this.videoHeight,
      info: info ?? this.info,
      error: clearError ? null : error ?? this.error,
      subtitleLines: subtitleLines ?? this.subtitleLines,
      subtitleDelay: subtitleDelay ?? this.subtitleDelay,
      audioDelay: audioDelay ?? this.audioDelay,
      subtitleRenderer: subtitleRenderer ?? this.subtitleRenderer,
      chapters: chapters ?? this.chapters,
      stats: stats ?? this.stats,
      playbackStats: playbackStats ?? this.playbackStats,
    );
  }
}

/// Playback engine behind `pa_player` screens. Production code uses
/// [MediaKitEngine]; tests use a fake so they don't need libmpv.
abstract class PlayerEngine {
  /// Current state; listeners fire on every change (incl. position ticks).
  ValueListenable<EngineState> get state;

  /// Replaces the playlist with [uris] and starts at [index] / [start].
  ///
  /// [autoLoadSubtitles]: let the engine pick up subtitle files next to a
  /// local file by itself. Off when the caller passes the sidecars from
  /// the library ([addSubtitle]), so they are not loaded twice.
  Future<void> open(
    List<String> uris, {
    int index = 0,
    Duration start = Duration.zero,
    bool play = true,
    bool autoLoadSubtitles = true,
  });

  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration position);
  Future<void> setRate(double rate);
  Future<void> setVolume(double volume);

  /// Jumps to playlist entry [index].
  Future<void> jump(int index);
  Future<void> setRepeat(QueueRepeat mode);

  /// Music audio mode: gapless and ReplayGain (MUS-002). Can be called at any
  /// time; changes apply to the playing track.
  Future<void> setAudioProfile(AudioProfile profile);
  Future<void> setAudioTrack(MediaTrack track);

  /// [MediaTrack.off] disables subtitles.
  Future<void> setSubtitleTrack(MediaTrack track);

  /// Loads and selects an external subtitle file.
  Future<void> addExternalSubtitle(String uri, {String? title});

  /// Loads an external subtitle of the current file without selecting it
  /// (unless [select]); it shows up in [EngineState.subtitleTracks] titled
  /// [ExternalSubtitle.title], with its language and flags.
  Future<void> addSubtitle(ExternalSubtitle subtitle, {bool select = false});

  /// Shifts subtitles: positive shows them later, negative earlier.
  Future<void> setSubtitleDelay(Duration delay);

  /// The video surface. Audio-only engines may return an empty box.
  Widget buildVideo(BuildContext context, {BoxFit fit = BoxFit.contain});

  Future<void> dispose();
}

/// An engine whose picture can be drawn a second time, for the light round
/// it (DSN-053). Optional, as the other abilities.
abstract interface class AmbientVideoEngine {
  /// The current frame filling its box; null while it cannot be copied (the
  /// video is in a window of its own).
  Widget? buildAmbient(BuildContext context);
}

/// An engine that can measure playback (dropped frames, bitrates, cache)
/// for the stats overlay (UI-013). Optional: the OSD checks for it, so
/// other [PlayerEngine]s keep compiling.
abstract interface class StatsEngine {
  /// Starts or stops filling [EngineState.playbackStats] and
  /// [EngineState.stats]; measuring costs a few property reads a second,
  /// so it runs only while the overlay is shown (the adaptive buffer
  /// samples on its own, PLAY-010).
  Future<void> setStatsActive(bool active);

  /// Rows another layer adds to [EngineState.stats], e.g. the live latency
  /// of `LivePlaybackController` (TWI-006); same keys convention. Shown
  /// with the engine's own rows while the overlay is active.
  void setExtraStats(Map<String, String> rows);
}

/// An engine that can draw subtitles itself (PLAY-006): styled ASS/SSA and
/// bitmap subtitles (PGS, VobSub, DVB). Optional like [StatsEngine]: other
/// [PlayerEngine]s leave everything to the overlay.
abstract interface class SubtitleRenderingEngine {
  /// Applies [options] to the selected track now and to every track
  /// selected later; [EngineState.subtitleRenderer] tells the result.
  Future<void> setSubtitleRendering(SubtitleRenderOptions options);
}

/// An engine that processes the sound of a video (PLAY-004): stereo
/// downmix, LFE, Volume Boost with a limiter, and the audio delay.
/// Optional like [StatsEngine].
abstract interface class AudioProcessingEngine {
  /// Applies [processing] now; it stays for the files opened later.
  Future<void> setAudioProcessing(AudioProcessing processing);

  /// Shifts the sound: positive plays it later, negative earlier
  /// ([EngineState.audioDelay]).
  Future<void> setAudioDelay(Duration delay);
}

/// An engine that can send compressed sound untouched to a receiver
/// (PLAY-AND-004: passthrough over HDMI). Optional like [StatsEngine].
abstract interface class AudioPassthroughEngine {
  /// The codecs that go out untouched, in mpv's `audio-spdif` form
  /// (`ac3,eac3,dts,dts-hd,truehd` or a part of it); empty decodes
  /// everything to PCM. Applies from the next audio (re)start.
  Future<void> setAudioPassthrough(String codecs);
}

/// An engine that can say how loud its film is, moment by moment
/// (PLAY-023: the phone vibrates with the sound). Optional like
/// [StatsEngine].
abstract interface class SoundLevelsEngine {
  /// Null: this engine cannot, as it is set up.
  FilmSoundSource? get soundLevels;
}

/// An engine that lists the video streams of a file and switches between
/// them (UI-014 video tab). Optional like [StatsEngine].
abstract interface class VideoTrackEngine {
  /// Plays video stream [track] of [EngineState.videoTracks].
  Future<void> setVideoTrack(MediaTrack track);
}

/// An engine that names tracks without a language from what the app knows
/// about the file (PLAY-017: the languages of a disc's streams are in its
/// playlist, not in its `.m2ts` clips). Optional like [StatsEngine].
abstract interface class StreamLanguageEngine {
  /// Languages by the container's stream id (`src-id` in libmpv: the PID
  /// of an MPEG-TS stream) for the files opened next; empty clears them.
  void setStreamLanguages(Map<int, String> bySourceId);
}

/// An engine that chooses how to play a file by what the library knows about
/// it (PLAY-APL-014). Optional like [StatsEngine].
abstract interface class FileFactsEngine {
  /// [PlayRequest.fileFacts] of the file opened next; empty: nothing is
  /// known.
  void setFileFacts(Map<String, Object?> facts);
}

/// An engine whose playlist can be edited while it plays (MUS-003): the
/// music queue inserts, removes and reorders tracks without reopening the
/// playing one (no gap, no restart). Optional like [StatsEngine]: for
/// other engines the controller re-sends the whole playlist.
abstract interface class PlaylistEditingEngine {
  /// Inserts [uri] so that it becomes playlist entry [index].
  Future<void> insertAt(int index, String uri);

  /// Removes playlist entry [index] (never the playing one).
  Future<void> removeAt(int index);

  /// Moves entry [from] so that it ends up at index [to].
  Future<void> move(int from, int to);
}

/// Creates the engine used by a screen/controller.
typedef PlayerEngineFactory = PlayerEngine Function({bool video});
