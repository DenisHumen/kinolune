// SPDX-License-Identifier: MPL-2.0

import 'music/audio_format.dart';
import 'subtitles/subtitle_search.dart';
import 'tracks/track_policy.dart';
import 'trickplay.dart';
import 'video/osd_model.dart';
import 'engine/quality_governor.dart' show QualitySource;

/// What to play. The first four fields are the release 0.1 contract
/// (docs/dev/release-0.1-contract.md); the rest are optional extras used by
/// the music UI.
class PlayRequest {
  const PlayRequest({
    required this.uri,
    required this.title,
    this.startPositionMs = 0,
    this.subtitleUri,
    this.artist,
    this.album,
    this.albumId,
    String? artworkUri,
    this.artworkLater,
    this.durationMs,
    this.subtitles,
    this.seriesKey,
    this.subtitleMemory,
    this.originalLanguage,
    this.trickplay,
    this.chapters,
    this.skipSegments = const [],
    this.refreshSkipSegments,
    this.itemId,
    this.subtitleSearch,
    this.audioFormat,
    this.angles = const [],
    this.streamLanguages = const {},
    this.audioStream,
    this.subtitleStream,
    this.fileFacts = const {},
    this.quality,
    this.outsideName,
  }) : _artworkUri = artworkUri;

  /// File path, `file://` URI or any URI libmpv understands.
  final String uri;
  final String title;

  /// What the lock screen, the notification and the media panel show instead
  /// of [title], artist, album and cover (BUG-267): a video of a library
  /// behind a PIN is not named where nobody asks for it. Null: its own.
  final String? outsideName;

  /// Resume position. `0` starts from the beginning.
  final int startPositionMs;

  /// External subtitle (SRT/ASS/VTT) to load on open.
  final String? subtitleUri;

  /// Music: track artist (shown under the title). An episode: its series,
  /// for the system's player widget.
  final String? artist;

  /// Music: album name.
  final String? album;

  /// Music: library album id (MUS-001 `music_albums.id`). Groups tracks for
  /// album ReplayGain ([ReplayGainMode.auto]); falls back to [album].
  final String? albumId;

  /// Music: cover art (file path or http(s) URL).
  String? get artworkUri => _artworkUri ?? artworkLater?.call();
  final String? _artworkUri;

  /// The cover while the app may still be looking for it (UI-076): asked
  /// each time it is shown, null until it is found.
  final String? Function()? artworkLater;

  /// Known duration (e.g. from the library) for display before the file opens.
  final int? durationMs;

  /// Sidecar subtitles from the library (PLAY-007), loaded on open. Null:
  /// unknown, the engine looks for subtitle files next to a local file by
  /// itself; empty: the library knows there are none.
  final List<ExternalSubtitle>? subtitles;

  /// Series the item belongs to: the subtitle choice and delay are kept
  /// per series ([PlayerScreen.onSubtitleMemory]). Null: not remembered.
  final String? seriesKey;

  /// What was remembered for [seriesKey]: subtitle and audio choices and
  /// delays (PLAY-007, PLAY-004).
  final TrackMemory? subtitleMemory;

  /// Original language of the title (TMDB `original_language`, ISO 639-1
  /// or 639-2), for the "Original" audio and subtitle languages
  /// (PLAY-004). Null: unknown.
  final String? originalLanguage;

  /// Seek previews of the file (PLAY-009), shown while scrubbing. The
  /// player owns it: [PlayerScreen] disposes it when the file stops.
  final TrickplaySource? trickplay;

  /// Chapters known to the app (Twitch VOD chapters, TWI-008; probe data,
  /// LIB-006). Null: the OSD shows the chapters the engine reads from the
  /// file ([EngineState.chapters]).
  final List<PlaybackChapter>? chapters;

  /// Parts the user may skip (intro, recap, credits; PLAY-011 finds
  /// them). The OSD shows "Skip Intro" while the playhead is in one.
  final List<SkipSegment> skipSegments;

  /// Reads the segments again (BUG-084): the season of an episode is
  /// analysed in the background while it plays, so the player asks again
  /// now and then until segments come ([PlayerScreen] polls it). Null:
  /// [skipSegments] is all there is.
  final Future<List<SkipSegment>> Function()? refreshSkipSegments;

  /// Library item id of the file (music: the track id, MUS-003). Lets the
  /// app find the track again after a restart, when [uri] may have
  /// changed (a network stream gets a new loopback address).
  final String? itemId;

  /// Subtitles from the internet for this file (PLAY-008): «Найти
  /// субтитры» in the subtitle menu. Null: no such row (no library file,
  /// a stream).
  final SubtitleSearch? subtitleSearch;

  /// Music: the stream's codec, sample rate and bit depth as the library
  /// read them from the file (MUS-001), for the Now Playing format line
  /// (MUS-005). Null: unknown; the engine's codec is shown if it has one.
  final AudioFormat? audioFormat;

  /// A Blu-ray or DVD title shot from several angles (PLAY-017): one URI
  /// per angle, [uri] being one of them. The video tab lists them; a pick
  /// reopens the title at the same position. Empty: no angles.
  final List<String> angles;

  /// Languages of a disc's streams by the id libmpv reports as `src-id`
  /// (the PID of a Blu-ray stream, PLAY-017): an `.m2ts` does not carry
  /// them, the disc's playlist does. Used for tracks without a language.
  final Map<int, String> streamLanguages;

  /// The audio and subtitle streams chosen in the menu of a disc
  /// (PLAY-018), by the ids of [streamLanguages]; they win over the usual
  /// choice. Subtitle 0: none. Null: nothing was chosen.
  final int? audioStream;
  final int? subtitleStream;

  /// What the library knows about the file, for an engine that chooses by it
  /// (PLAY-APL-014): the names of the core's `AppleMediaFacts`. Empty:
  /// unknown.
  final Map<String, Object?> fileFacts;

  /// The film can be had in a lower quality while it plays (SRV-031): the
  /// player follows the connection away from home. Null: one quality.
  final QualitySource? quality;

  /// The same request playing [uri] from [startPositionMs] (another angle
  /// of a disc title).
  PlayRequest withUri(String uri, {required int startPositionMs}) =>
      _copy(uri: uri, startPositionMs: startPositionMs);

  /// The same request with [segments] found since it was made (BUG-084).
  PlayRequest withSkipSegments(List<SkipSegment> segments) =>
      _copy(skipSegments: segments);

  /// The same request with subtitle files the user opened together with it
  /// (UI-079): the first is shown, the others are in the list.
  PlayRequest withOpenedSubtitles(List<ExternalSubtitle> opened) =>
      opened.isEmpty
      ? this
      : _copy(
          subtitleUri: opened.first.uri,
          subtitles: opened.length == 1
              ? null
              : [...?subtitles, ...opened.skip(1)],
        );

  PlayRequest _copy({
    String? uri,
    String? subtitleUri,
    List<ExternalSubtitle>? subtitles,
    int? startPositionMs,
    List<SkipSegment>? skipSegments,
  }) => PlayRequest(
    uri: uri ?? this.uri,
    title: title,
    startPositionMs: startPositionMs ?? this.startPositionMs,
    subtitleUri: subtitleUri ?? this.subtitleUri,
    artist: artist,
    album: album,
    albumId: albumId,
    artworkUri: _artworkUri,
    artworkLater: artworkLater,
    durationMs: durationMs,
    subtitles: subtitles ?? this.subtitles,
    seriesKey: seriesKey,
    subtitleMemory: subtitleMemory,
    originalLanguage: originalLanguage,
    trickplay: trickplay,
    chapters: chapters,
    skipSegments: skipSegments ?? this.skipSegments,
    refreshSkipSegments: refreshSkipSegments,
    itemId: itemId,
    subtitleSearch: subtitleSearch,
    audioFormat: audioFormat,
    angles: angles,
    streamLanguages: streamLanguages,
    audioStream: audioStream,
    subtitleStream: subtitleStream,
    // Those of another file are not known.
    fileFacts: uri == null || uri == this.uri ? fileFacts : const {},
    quality: quality,
  );

  /// The name of this item in the log: its id, never the title (BUG-400).
  String get logName => itemId ?? 'a file outside the library';

  @override
  String toString() => 'PlayRequest($title, $uri)';
}

/// A subtitle file for the current video (a sidecar from the library).
class ExternalSubtitle {
  const ExternalSubtitle({
    required this.uri,
    required this.title,
    this.language,
    this.forced = false,
    this.hearingImpaired = false,
    this.isDefault = false,
    this.parts,
  });

  /// Local path or URL (loopback stream proxy for network sources). For a
  /// subtitle of several [parts]: the first file it has.
  final String uri;

  /// A movie of several parts played as one timeline (LIB-020, LIB-021):
  /// the subtitle file of each part in play order (`Movie.cd1.srt`,
  /// `Movie.cd2.srt`), null where a part has none. The engine joins them
  /// into one track on the common timeline (`partSubtitlesUri`); an engine
  /// that cannot loads [uri] if it belongs to part 1, else nothing. Null
  /// for a subtitle of the whole file or timeline.
  final List<String?>? parts;

  /// Track title; also identifies the loaded track, so it should be unique
  /// among the subtitles of a file (the file name is).
  final String title;

  /// ISO 639 code, if known.
  final String? language;
  final bool forced;
  final bool hearingImpaired;
  final bool isDefault;

  /// The name of this subtitle in the log. The title is a file name, so
  /// only the language and the format are told (BUG-400).
  String get logName {
    final dot = title.lastIndexOf('.');
    final format = dot < 0 ? '' : title.substring(dot + 1).toLowerCase();
    return '(${[language ?? 'und', if (RegExp(r'^[a-z]{2,5}$').hasMatch(format)) format].join(', ')})';
  }

  @override
  String toString() => 'ExternalSubtitle($title)';
}
