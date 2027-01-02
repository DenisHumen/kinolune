// SPDX-License-Identifier: MPL-2.0
import 'dart:async';
import 'dart:convert' show jsonDecode;
import 'dart:io' show File, Platform;
import 'dart:ui' show AppExitResponse;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart' as mk;
import 'package:media_kit_video/media_kit_video.dart' as mkv;
import 'package:pa_haptics/pa_haptics.dart' show FilmSoundSource;

import '../l10n/track_names.dart';
import '../music/audio_format.dart' show BitPerfectEngine;
import '../play_request.dart';
import '../subtitles/subtitle_policy.dart';
import '../subtitles/subtitle_rendering.dart';
import '../subtitles/subtitle_text.dart';
import '../system/hdr_window.dart';
import '../video/texture_size.dart';
import '../tracks/track_policy.dart';
import '../video/osd_model.dart';
import 'adaptive_buffer.dart';
import 'audio_processing.dart';
import 'audio_profile.dart';
import 'embed_probe.dart';
import '../system/linux_passthrough.dart';
import 'dsd_output.dart';
import 'exclusive_device.dart';
import 'exclusive_output.dart';
import 'level_tap.dart';
import 'macos_gl.dart';
import 'mpv_stats.dart';
import 'native_heap.dart';
import 'parts.dart';
import 'passthrough_guard.dart';
import 'playback_activity.dart';
import 'playback_error.dart';
import 'playback_stats.dart';
import 'player_engine.dart';
import 'seek_guard.dart';
import 'source_check.dart';

/// Initialises libmpv bindings. Call once in `main()` before `runApp`.
///
/// Throws when libmpv cannot be loaded (an iOS build without
/// `Mpv.framework`, BUG-094); the error is kept in [paPlayerInitError] and
/// `PlayerScreen` then shows "playback unavailable" with a way back instead
/// of failing on the first `Player()`.
void ensurePaPlayerInitialized() {
  try {
    mk.MediaKit.ensureInitialized(libmpv: bundledLibmpvPath());
    _initError = null;
  } catch (e) {
    _initError = e;
    rethrow;
  }
}

Object? _initError;

/// Why the last [ensurePaPlayerInitialized] failed, or null (BUG-094).
Object? get paPlayerInitError => _initError;

/// False after [ensurePaPlayerInitialized] failed: this build has no player
/// engine (libmpv), so the default [MediaKitEngine] cannot be created.
bool get paPlayerAvailable => _initError == null;

/// Thrown by [MediaKitEngine] in a build without libmpv (BUG-094): the
/// video player shows "playback unavailable" instead.
class PlayerEngineUnavailable implements Exception {
  const PlayerEngineUnavailable(this.cause);

  /// Why libmpv could not be loaded ([paPlayerInitError]).
  final Object cause;

  @override
  String toString() => 'PlayerEngineUnavailable: $cause';
}

/// Tests: pretend [ensurePaPlayerInitialized] failed with [error] (or reset).
@visibleForTesting
set debugPaPlayerInitError(Object? error) => _initError = error;

/// The LGPL libmpv shipped inside the Linux bundle (`lib/libmpv.so.2`, put
/// there by tools/mpv/bundle.sh, PLAY-002), or null to let media_kit search
/// (LIBMPV_LIBRARY_PATH, then the system). Opening it by path keeps a system
/// libmpv from being loaded next to the bundled one.
///
/// macOS (PKG-019): `Contents/Frameworks/Mpv.framework/Mpv` of the app
/// bundle, built from our libmpv by packaging/app/macos/mpv-frameworks.sh.
///
/// Windows (PKG-020): `libmpv-2.dll` next to `Kinolune.exe`, put there by
/// the media_kit_libs_windows_video package (packaging/app/windows).
String? bundledLibmpvPath() {
  if (kIsWeb) return null;
  if (Platform.environment['LIBMPV_LIBRARY_PATH'] != null) return null;
  final exeDir = File(Platform.resolvedExecutable).parent.path;
  final String path;
  if (Platform.isLinux) {
    path = '$exeDir/lib/libmpv.so.2';
  } else if (Platform.isMacOS) {
    path = '$exeDir/../Frameworks/Mpv.framework/Mpv';
  } else if (Platform.isWindows) {
    path = '$exeDir\\libmpv-2.dll';
  } else {
    return null;
  }
  return File(path).existsSync() ? path : null;
}

/// [PlayerEngine] on media_kit / libmpv (ADR-0012).
class MediaKitEngine
    implements
        PlayerEngine,
        StatsEngine,
        StreamLanguageEngine,
        SubtitleRenderingEngine,
        PlaylistEditingEngine,
        AudioProcessingEngine,
        AudioPassthroughEngine,
        AmbientVideoEngine,
        BitPerfectEngine,
        DsdEngine,
        VideoTrackEngine,
        SoundLevelsEngine,
        NativeVideoEngine {
  ///
  /// [videoTexture]: `false` plays video without a Flutter texture (no
  /// VideoController), for tests on real libmpv with `vo=null`: the video
  /// settings (subtitles, deinterlacing) are applied as in the app.
  MediaKitEngine({
    bool video = true,
    this.mpvOptions = const {},
    DsdStreams? dsd,
    @visibleForTesting bool videoTexture = true,
    @visibleForTesting ExclusiveDevice? device,
  }) : _isVideo = video,
       _dsd = dsd,
       _device = device ?? ExclusiveDevice.forThisSystem(),
       _player = _newPlayer() {
    if (video && videoTexture) {
      _controller = mkv.VideoController(
        _player,
        // PKG-021: the CPU output where macOS has no accelerated OpenGL
        // renderer (media_kit_video would crash on a nil pixel format).
        configuration: mkv.VideoControllerConfiguration(
          enableHardwareAcceleration: gpuVideoOutputAvailable(),
        ),
      );
      if (!kIsWeb && Platform.isWindows) unawaited(_sizeTexture());
    }
    _live.add(this);
    EngineShutdown.ensureListening();
    _subscribe();
    _ready = _configure(video: video);
  }

  /// BUG-094: fails fast with [PlayerEngineUnavailable] when libmpv could
  /// not be loaded, instead of media_kit's "ensureInitialized must be
  /// called" assertion.
  static mk.Player _newPlayer() {
    final error = _initError;
    if (error != null) throw PlayerEngineUnavailable(error);
    return mk.Player(
      configuration: const mk.PlayerConfiguration(
        title: 'Kinolune',
        logLevel: mk.MPVLogLevel.warn,
      ),
    );
  }

  /// Engines not yet disposed, for [disposeAll].
  static final Set<MediaKitEngine> _live = {};

  /// Disposes every engine still alive: the host is about to destroy the
  /// Flutter engine (ADR-0068), and libmpv must not call back into a dead
  /// isolate.
  static Future<void> disposeAll() async {
    final all = _live.toList();
    for (final e in all) {
      await e.dispose();
    }
  }

  /// Factory matching [PlayerEngineFactory].
  static PlayerEngine create({bool video = true}) =>
      MediaKitEngine(video: video, mpvOptions: defaultMpvOptions);

  /// The same for music whose DSD files [dsd] reads (MUS-010).
  static PlayerEngine createMusic({DsdStreams? dsd}) =>
      MediaKitEngine(video: false, mpvOptions: defaultMpvOptions, dsd: dsd);

  /// Versions of libmpv and its FFmpeg (`mpv`, `ffmpeg`) for the
  /// «Состояние» screen (UI-017), read from a short-lived player that
  /// opens nothing. Empty where libmpv is not loaded.
  static Future<Map<String, String>> engineVersions() async {
    final player = mk.Player(
      configuration: const mk.PlayerConfiguration(
        title: 'Kinolune',
        logLevel: mk.MPVLogLevel.error,
      ),
    );
    try {
      final p = player.platform;
      if (p is! mk.NativePlayer) return const {};
      Future<String?> prop(String name) async {
        try {
          final v = (await p.getProperty(name)).trim();
          return v.isEmpty ? null : v;
        } catch (_) {
          return null;
        }
      }

      return mpvVersions(
        mpv: await prop('mpv-version'),
        ffmpeg: await prop('ffmpeg-version'),
      );
    } finally {
      await player.dispose();
    }
  }

  /// Extra mpv properties applied to every engine made by [create]
  /// (diagnostics, e.g. `{'ao': 'null'}` on a headless machine).
  static Map<String, String> defaultMpvOptions = const {};

  /// Extra mpv properties for this engine.
  final Map<String, String> mpvOptions;

  final mk.Player _player;

  /// A video engine (a player screen), not music or a book.
  final bool _isVideo;
  mkv.VideoController? _controller;
  final ValueNotifier<EngineState> _state = ValueNotifier(const EngineState());
  final List<StreamSubscription<Object?>> _subs = [];
  bool _disposed = false;
  late final Future<void> _ready;

  /// PLAY-DSK-001 (ADR-0009): measures the texture path and prints one
  /// `SPIKE_RESULT` line; null unless `KINOLUNE_EMBED_PROBE` is set.
  late final EmbedProbe? _probe = _isVideo ? _makeProbe() : null;

  EmbedProbe? _makeProbe() {
    final config = EmbedProbeConfig.fromEnvironment(Platform.environment);
    if (config == null) return null;
    return EmbedProbe(config, (name) async {
      final p = _player.platform;
      if (_disposed || p is! mk.NativePlayer) return null;
      return p.getProperty(name);
    });
  }

  int _chapterGeneration = 0;
  Timer? _statsTimer;

  /// Adaptive read-ahead of the open item (PLAY-010); its timer samples
  /// the cache while a share or a server stream plays.
  AdaptiveBuffer _buffer = AdaptiveBuffer(PlaybackSource.local);
  Timer? _bufferTimer;
  BufferPlan? _appliedPlan;
  bool _wasBuffering = false;
  DateTime _lastSeek = DateTime.fromMillisecondsSinceEpoch(0);
  Duration _lastSeekTo = Duration.zero;
  final SeekGuard _guard = SeekGuard();

  /// The entry [open] starts with: it is not a move in the playlist.
  int? _openIndex;

  /// [open] was asked to start a file in the middle and it has not played
  /// yet ([_startOnce]).
  bool _startsInside = false;

  /// False until the first buffer sample after open or a seek (QA-007).
  bool _speedWarm = false;

  /// Subtitles added with [addSubtitle], by track title: their flags are
  /// not in mpv's track list.
  final Map<String, ExternalSubtitle> _external = {};

  /// Copies in UTF-8 of the open film's subtitle files (BUG-265); every
  /// film has its own.
  SubtitleCopies _copies = SubtitleCopies();

  /// The URI last opened with [open]: an `edl://` timeline of parts gets
  /// the subtitles of its later parts shifted onto it ([addSubtitle]).
  String? _opened;

  /// How subtitles are drawn (PLAY-006): set by the screen from the user's
  /// settings, applied on every track change.
  SubtitleRenderOptions _renderOptions = const SubtitleRenderOptions();

  /// Android: system fonts for libass (`sub-fonts-dir`), see
  /// [SubtitleFontDir].
  SubtitleFontDir? _fonts;

  /// Subtitle properties last set on mpv, to skip repeats.
  final Map<String, String> _subProps = {};

  /// The tracks of the open file and the selected ones. media_kit forgets
  /// both when the file ends, though mpv keeps it open (`keep-open`) and
  /// does not list them again: a film wound back had empty track menus.
  mk.Tracks _tracks = const mk.Tracks();
  mk.Track _track = const mk.Track();

  /// Container flags of the tracks mpv lists (`track-list`), by
  /// `<type>:<id>`: media_kit does not carry `forced`,
  /// `hearing-impaired` and `visual-impaired`.
  Map<String, _TrackFlags> _flags = const {};
  int _flagsGeneration = 0;

  /// Languages of a disc's streams by `src-id` (PLAY-017).
  Map<int, String> _streamLanguages = const {};

  @override
  void setStreamLanguages(Map<int, String> bySourceId) =>
      _streamLanguages = bySourceId;

  /// [language] of a track, else the disc's language of its stream.
  String? _languageOf(String? language, _TrackFlags? f) {
    if (language != null && language.isNotEmpty) return language;
    final known = f?.sourceId == null ? null : _streamLanguages[f!.sourceId];
    return known == null || known.isEmpty ? language : known;
  }

  /// Tells fatal mpv errors from harmless ones (BUG-003).
  final PlaybackErrorTracker _errors = PlaybackErrorTracker();

  /// Position when the current error was set: playback moving on from it
  /// clears the error.
  Duration _errorAt = Duration.zero;

  /// Direct access for advanced use (diagnostics, app-specific mpv options).
  mk.Player get player => _player;

  @override
  ValueListenable<EngineState> get state => _state;

  void _set(EngineState s) {
    if (_disposed) return;
    _state.value = s;
    _reportActivity();
  }

  /// PKG-024: silent updates wait while this plays or a video is open.
  void _reportActivity() => PlaybackActivity.report(
    this,
    playing: _state.value.playing,
    holding: _isVideo && _opened != null,
  );

  /// How long a silent server is waited for, seconds.
  static const networkPatienceSecs = 30;

  /// How often a segment of a film is asked for again before it is left out
  /// (media_kit: 5). The loopback proxy refuses at most every two seconds,
  /// so this is ten minutes without a network (BUG-802).
  static const segmentTries = 300;

  Future<void> _configure({required bool video}) async {
    final p = _player.platform;
    if (p is! mk.NativePlayer) return;
    try {
      // Gapless playback for music queues (mpv: "weak" by default).
      await p.setProperty('gapless-audio', 'yes');
      await p.setProperty('prefetch-playlist', 'yes');
      // External subtitles next to the file are picked up automatically,
      // unless the library passes them (open(autoLoadSubtitles: false)).
      await p.setProperty('sub-auto', 'fuzzy');
      if (!video) await p.setProperty('vid', 'no');
      // BUG-222: without it libmpv shares the audio session with other
      // apps, and iOS gives such an app no lock screen controls.
      if (_iosSession) await p.setProperty('audio-exclusive', 'yes');
      // BUG-722: media_kit gives a server five seconds. On mobile data the
      // first bytes of a film from home take longer, and each new try began
      // from nothing. A live stream keeps them: there it is better to ask
      // again.
      if (!mpvOptions.containsKey('cache')) {
        await p.setProperty('network-timeout', '$networkPatienceSecs');
        await p.command([
          'change-list',
          'demuxer-lavf-o',
          'append',
          'seg_max_retry=$segmentTries',
        ]);
      }
      for (final e in mpvOptions.entries) {
        await p.setProperty(e.key, e.value);
      }
    } catch (e) {
      debugPrint('pa_player: mpv option failed: $e');
    }
    if (!video) return;
    // PLAY-DSK-007: recordings of TV and old discs come in half-frames.
    // `auto` puts bwdif in only for frames marked so; a film is not touched.
    // A system libmpv before 0.39 does not know the word and reports it as
    // an error event, which reached the player's errors (BUG-202): there
    // the option is left as it was.
    if (!mpvOptions.containsKey('deinterlace')) {
      try {
        final version = await p.getProperty('mpv-version');
        if (mpvKnowsAutoDeinterlace(version)) {
          await p.setProperty('deinterlace', 'auto');
        } else {
          debugPrint('pa_player: $version has no automatic deinterlacing');
        }
      } catch (e) {
        debugPrint('pa_player: no automatic deinterlacing: $e');
      }
    }
    // libass on Android has no system font provider: give it the system
    // fonts through a directory of links (PLAY-006).
    final fonts = _fonts = await SubtitleFontDir.android();
    if (fonts != null && !mpvOptions.containsKey('sub-fonts-dir')) {
      try {
        await p.setProperty('sub-fonts-dir', fonts.path);
        // Before any track is set up; per-language later.
        final family = fonts.fallbackFamily(null);
        await p.setProperty('sub-font', family);
        _subProps['sub-font'] = family;
      } catch (e) {
        debugPrint('pa_player: subtitle fonts failed: $e');
      }
    }
    // PLAY-DSK-003. The gamma is empty while the output is set up again: that
    // is not a new video.
    for (final name in const [
      'video-params/gamma',
      'current-tracks/video/dolby-vision-profile',
    ]) {
      unawaited(
        p
            .observeProperty(name, (value) async {
              if (_disposed) return;
              if (name != 'video-params/gamma') {
                _dvProfile = value;
              } else if (value.isNotEmpty) {
                _gamma = value;
              }
              _windowUse.value = VideoWindowUse.of(_gamma, _dvProfile);
            })
            .catchError((Object e) => debugPrint('pa_player: $name: $e')),
      );
    }
    // mpv's own selection is the truth: media_kit does not see tracks
    // selected by mpv or by `sub-add … select`.
    // Not awaited: media_kit waits for the video controller first.
    unawaited(
      p
          .observeProperty('sid', (_) async => _applySubtitleRendering())
          .catchError((Object e) => debugPrint('pa_player: sid: $e')),
    );
  }

  @override
  Future<void> setSubtitleRendering(SubtitleRenderOptions options) async {
    _renderOptions = options;
    await _ready;
    await _applySubtitleRendering();
  }

  /// Lets libmpv draw the selected subtitle track (styled ASS, bitmaps) or
  /// leaves it to the overlay, and publishes the choice in
  /// [EngineState.subtitleRenderer].
  Future<void> _applySubtitleRendering() =>
      _subtitleApply = _subtitleApply.then((_) => _applySubtitleRenderingNow());

  /// Serialises [_applySubtitleRendering] calls (track changes, settings).
  Future<void> _subtitleApply = Future.value();

  /// The subtitle track mpv shows now, with codec and language.
  Future<MediaTrack?> _selectedSubtitle() async {
    final p = _player.platform;
    if (!_disposed && p is mk.NativePlayer) {
      try {
        final sid = (await p.getProperty('sid')).trim();
        if (sid.isEmpty || sid == 'no' || sid == 'auto') return MediaTrack.off;
        final codec = (await p.getProperty('current-tracks/sub/codec')).trim();
        final lang = (await p.getProperty('current-tracks/sub/lang')).trim();
        return MediaTrack(
          id: sid,
          codec: codec.isEmpty ? null : codec,
          language: lang.isEmpty ? null : lang,
        );
      } catch (e) {
        debugPrint('pa_player: subtitle track not read: $e');
      }
    }
    final s = _state.value;
    final selected = s.subtitleTrack;
    if (selected == null || selected.isOff) return selected;
    return s.subtitleTracks.where((t) => t.id == selected.id).firstOrNull ??
        selected;
  }

  Future<void> _applySubtitleRenderingNow() async {
    if (_disposed) return;
    final track = await _selectedSubtitle();
    final renderer = subtitleRendererFor(track, _renderOptions);
    final props = <String, String>{};
    final fonts = _fonts;
    if (fonts != null && renderer == SubtitleRenderer.engine) {
      // libass reads the fallback family only when the track's renderer is
      // set up (`sub-font` itself just redraws): put it first, and when it
      // changes under an engine-drawn track, set the renderer up again
      // (`sub-ass` is a "hard" subtitle option in mpv).
      final family = fonts.fallbackFamily(track?.language);
      if (_subProps['sub-font'] != family) {
        props['sub-font'] = family;
        if (_subProps['sub-ass'] == 'yes') props['sub-ass'] = 'no';
      }
    }
    final wanted = mpvSubtitleProperties(renderer, _renderOptions);
    if (props['sub-ass'] == 'no' && wanted['sub-ass'] == 'yes') {
      await _setSubProps(props);
      props.clear();
    }
    props.addAll(wanted);
    final now = _state.value;
    // media_kit does not see a track mpv selected itself (`subs-fallback`,
    // `sub-add … select`): take mpv's selection, so the track panel and
    // the overlay agree with what is on screen.
    final listed = track == null || track.isOff
        ? null
        : now.subtitleTracks.where((t) => t.id == track.id).firstOrNull;
    final syncTrack = listed != null && (now.subtitleTrack?.id != listed.id);
    if (now.subtitleRenderer != renderer || syncTrack) {
      _set(
        now.copyWith(
          subtitleRenderer: renderer,
          subtitleTrack: syncTrack ? listed : null,
        ),
      );
    }
    await _setSubProps(props);
  }

  /// Sets [props] in order, skipping values mpv already has.
  Future<void> _setSubProps(Map<String, String> props) async {
    final p = _player.platform;
    if (_disposed || p is! mk.NativePlayer) return;
    for (final e in props.entries) {
      // Diagnostics overrides (mpvOptions) win.
      if (mpvOptions.containsKey(e.key) || _subProps[e.key] == e.value) {
        continue;
      }
      try {
        await p.setProperty(e.key, e.value);
        _subProps[e.key] = e.value;
      } catch (err) {
        debugPrint('pa_player: mpv ${e.key}=${e.value} failed: $err');
      }
    }
  }

  void _subscribe() {
    final s = _player.stream;
    _subs
      ..add(s.position.listen(_onPosition))
      ..add(
        s.duration.listen((v) {
          _set(_state.value.copyWith(duration: v));
          if (v > Duration.zero) _readChapters();
          // Paused while it was opening: it is there and waits for Play.
          if (v > Duration.zero && !_state.value.playing) _started();
        }),
      )
      ..add(s.buffer.listen((v) => _set(_state.value.copyWith(buffer: v))))
      ..add(
        s.playing.listen((v) {
          _set(_state.value.copyWith(playing: v));
          if (!v && _state.value.duration > Duration.zero) _started();
          _onPlaying(v);
        }),
      )
      ..add(
        s.buffering.listen((v) {
          _onBuffering(v);
          _set(_state.value.copyWith(buffering: v || _starting));
        }),
      )
      ..add(
        s.completed.listen((v) {
          _set(_state.value.copyWith(completed: v));
          if (v) _started();
          if (v && _seekedRecently) unawaited(_playingAfterEnd());
        }),
      )
      ..add(s.rate.listen((v) => _set(_state.value.copyWith(rate: v))))
      ..add(s.volume.listen((v) => _set(_state.value.copyWith(volume: v))))
      ..add(
        s.playlist.listen((v) {
          if (v.index != _state.value.playlistIndex) {
            if (v.index != _openIndex) _guard.moved();
            _openIndex = null;
          }
          _set(_state.value.copyWith(playlistIndex: v.index));
        }),
      )
      ..add(s.width.listen((v) => _set(_state.value.copyWith(videoWidth: v))))
      ..add(s.height.listen((v) => _set(_state.value.copyWith(videoHeight: v))))
      ..add(
        s.subtitle.listen(
          (v) => _set(
            _state.value.copyWith(
              subtitleLines: [
                for (final line in v)
                  if (line.trim().isNotEmpty) line.trim(),
              ],
            ),
          ),
        ),
      )
      ..add(s.tracks.listen(_onTracks))
      ..add(s.track.listen(_onTrack))
      ..add(s.videoParams.listen((_) => _refreshInfo()))
      ..add(s.audioParams.listen((_) => _refreshInfo()))
      // Every mpv error goes to the log; only a fatal one stops playback
      // (BUG-003): the hardware decoder probe and broken frames do not.
      ..add(s.error.listen((e) => debugPrint('pa_player: mpv error: $e')))
      ..add(s.log.listen(_onLog));
  }

  void _onLog(mk.PlayerLog log) {
    // PLAY-DSK-004: the device does not take the format (any more).
    final refused = _passthrough.onLog(prefix: log.prefix, text: log.text);
    if (refused.decode) {
      debugPrint('pa_player: the device refuses passthrough, decoding');
      unawaited(setAudioPassthrough(''));
    }
    if (refused.about) return;
    if (_windowTrial.covers(prefix: log.prefix, text: log.text)) {
      debugPrint('pa_player: HDR output: ${log.prefix}: ${log.text.trim()}');
      return;
    }
    final s = _state.value;
    final tracks = _tracks;
    // MUS-009: the device is not to be had for this player alone.
    // Not an error yet: the shared output may work.
    if (_exclusive.active && _isOutput(log.prefix)) {
      if (_exclusiveSet &&
          _exclusive.refusedBy(prefix: log.prefix, text: log.text)) {
        debugPrint('pa_player: no exclusive audio output, sharing it');
        unawaited(_shareOutput());
      }
      return;
    }
    final error = _errors.onLog(
      prefix: log.prefix,
      level: log.level,
      text: log.text,
      loaded: s.duration > Duration.zero,
      hasVideo: _isVideo && tracks.video.any((t) => _real(t.id)),
      hasAudio: tracks.audio.any((t) => _real(t.id)),
    );
    if (error == null) return;
    debugPrint('pa_player: playback failed: $error');
    if (worthAsking(error, _opened)) {
      unawaited(_askWhy(error));
      return;
    }
    _fail(error);
  }

  /// A file was opened and does not move yet. mpv calls that «buffering»
  /// only for a moment: over a slow network the screen stayed black, and
  /// nothing asked for a lower quality (BUG-802).
  bool _starting = false;
  Duration? _lastReported;

  void _started() {
    if (!_starting) return;
    _starting = false;
    _set(_state.value.copyWith(buffering: _wasBuffering));
  }

  /// It moves: two places close to each other, not a jump to the start.
  void _watchStart(Duration reported) {
    if (!_starting || _state.value.duration <= Duration.zero) return;
    final last = _lastReported;
    _lastReported = reported;
    if (last == null) return;
    final step = reported - last;
    if (step > Duration.zero && step < const Duration(seconds: 2)) _started();
  }

  void _fail(PlaybackError error) {
    _started();
    final s = _state.value;
    _errorAt = s.position;
    _set(s.copyWith(error: error));
  }

  int _opens = 0;
  int? _asking;

  /// BUG-417: before a file is called damaged, its server is asked. mpv has
  /// more than one message about the same failure: one question is enough.
  Future<void> _askWhy(PlaybackError error) async {
    final open = _opens;
    if (_asking == open) return;
    _asking = open;
    final answer = await askSource(_opened!);
    if (_disposed || open != _opens || _state.value.error != null) return;
    _fail(explained(error, answer));
  }

  /// The part of mpv that logs under [prefix] is the audio output.
  static bool _isOutput(String prefix) =>
      prefix == 'ao' || prefix.startsWith('ao/');

  void _onPosition(Duration reported) {
    _watchStart(reported);
    final s = _state.value;
    if (_startsInside && reported > Duration.zero) unawaited(_startOnce());
    final v = _guard.reported(reported, s);
    // Playback moves on after an error: it is over (BUG-003). Only
    // forward: a stopped player may report the position back at zero.
    final recovered =
        s.error != null &&
        s.playing &&
        v - _errorAt >= const Duration(seconds: 1);
    _set(s.copyWith(position: v, clearError: recovered));
  }

  /// media_kit starts a file at the place given to [open] each time the file
  /// loads: a queue that repeats would play that track from the middle every
  /// time (BUG-444). The place counts once.
  Future<void> _startOnce() async {
    _startsInside = false;
    final p = _player.platform;
    if (p is! mk.NativePlayer) return;
    p.current = [
      for (final m in p.current)
        m.start == null
            ? m
            : mk.Media(m.uri, extras: m.extras, httpHeaders: m.httpHeaders),
    ];
    try {
      // Repeating one track does not load it again.
      await p.setProperty('start', 'none');
    } catch (e) {
      debugPrint('pa_player: mpv start failed: $e');
    }
  }

  MediaTrack _audio(mk.AudioTrack t) {
    final f = _flags['audio:${t.id}'];
    final byTitle = audioFlagsFromTitle(t.title);
    return MediaTrack(
      id: t.id,
      title: t.title,
      language: _languageOf(t.language, f),
      codec: t.codec,
      external: t.uri,
      isDefault: f?.isDefault ?? t.isDefault ?? false,
      commentary: (f?.commentary ?? false) || byTitle.commentary,
      audioDescription:
          (f?.visualImpaired ?? false) || byTitle.audioDescription,
      channels: f?.channels ?? t.channelscount ?? t.audiochannels,
      sourceId: f?.sourceId,
    );
  }

  MediaTrack _sub(mk.SubtitleTrack t) {
    final ext = t.title == null ? null : _external[t.title];
    if (ext != null) {
      return MediaTrack(
        id: t.id,
        title: t.title,
        language: ext.language ?? t.language,
        codec: t.codec,
        external: true,
        forced: ext.forced,
        hearingImpaired: ext.hearingImpaired,
        isDefault: ext.isDefault,
      );
    }
    final flags = flagsFromTitle(t.title);
    final f = _flags['sub:${t.id}'];
    return MediaTrack(
      id: t.id,
      title: t.title,
      language: _languageOf(t.language, f),
      codec: t.codec,
      external: t.uri || t.data || (f?.external ?? false),
      forced: (f?.forced ?? false) || flags.forced,
      hearingImpaired: (f?.hearingImpaired ?? false) || flags.hearingImpaired,
      isDefault: f?.isDefault ?? t.isDefault ?? false,
      commentary:
          (f?.commentary ?? false) || audioFlagsFromTitle(t.title).commentary,
      sourceId: f?.sourceId,
    );
  }

  static MediaTrack _video(mk.VideoTrack t) => MediaTrack(
    id: t.id,
    title: t.title,
    language: t.language,
    codec: t.codec,
    isDefault: t.isDefault ?? false,
    width: t.w,
    height: t.h,
    fps: t.fps,
  );

  static bool _real(String id) => id != 'auto' && id != 'no';

  void _onTracks(mk.Tracks t) {
    if (_player.state.completed && t == const mk.Tracks()) return;
    _tracks = t;
    _publishTracks(t);
    _refreshInfo();
    _readTrackFlags();
    // mpv may have chosen a track before it was listed here (BUG-633).
    unawaited(_applySubtitleRendering());
    _recode = _recode.then((_) => _recodeFound());
  }

  void _publishTracks(mk.Tracks t) {
    final audio = t.audio.where((a) => _real(a.id)).map(_audio).toList();
    final selected = _state.value.audioTrack?.id;
    final video = t.video.where((v) => _real(v.id)).map(_video).toList();
    final selectedVideo = _state.value.videoTrack?.id;
    _set(
      _state.value.copyWith(
        videoTracks: video,
        videoTrack: video.where((v) => v.id == selectedVideo).firstOrNull,
        audioTracks: audio,
        subtitleTracks: t.subtitle.where((a) => _real(a.id)).map(_sub).toList(),
        audioTrack: audio.where((a) => a.id == selected).firstOrNull,
      ),
    );
  }

  /// Reads the container flags of the tracks from mpv (`track-list` as
  /// JSON) and publishes the tracks again with them.
  Future<void> _readTrackFlags() async {
    final p = _player.platform;
    if (_disposed || p is! mk.NativePlayer) return;
    final generation = ++_flagsGeneration;
    Map<String, _TrackFlags> flags;
    try {
      flags = _TrackFlags.parse(await p.getProperty('track-list'));
    } catch (e) {
      debugPrint('pa_player: track-list not read: $e');
      return;
    }
    if (_disposed || generation != _flagsGeneration) return;
    if (mapEquals(flags, _flags)) return;
    _flags = flags;
    _publishTracks(_tracks);
  }

  void _onTrack(mk.Track t) {
    if (_player.state.completed && t == const mk.Track()) return;
    _track = t;
    final subtitle = _real(t.subtitle.id) ? _sub(t.subtitle) : MediaTrack.off;
    final listed = _state.value.audioTracks
        .where((a) => a.id == t.audio.id)
        .firstOrNull;
    _set(
      _state.value.copyWith(
        audioTrack: listed ?? _audio(t.audio),
        subtitleTrack: subtitle,
        videoTrack: _real(t.video.id)
            ? (_state.value.videoTracks
                      .where((v) => v.id == t.video.id)
                      .firstOrNull ??
                  _video(t.video))
            : null,
      ),
    );
    // BUG-633: «auto» says nothing about what mpv shows, and it comes again
    // with every other track media_kit is told to take: ask mpv.
    if (t.subtitle.id == 'auto') unawaited(_applySubtitleRendering());
    _refreshInfo();
  }

  void _refreshInfo() {
    final st = _player.state;
    final v = st.videoParams;
    final a = st.audioParams;
    final vt = _track.video;
    final at = _track.audio;
    final videoTrack = _tracks.video.where((t) => t.id == vt.id).firstOrNull;
    final audioTrack = _tracks.audio.where((t) => t.id == at.id).firstOrNull;
    final info = <String, String>{
      if (st.playlist.medias.isNotEmpty &&
          st.playlist.index < st.playlist.medias.length)
        'File': mediaDisplayName(st.playlist.medias[st.playlist.index].uri),
      if (v.w != null && v.h != null) 'Resolution': '${v.w}×${v.h}',
      if (videoTrack?.codec != null) 'Video codec': videoTrack!.codec!,
      if (videoTrack?.fps != null)
        'Frame rate': '${videoTrack!.fps!.toStringAsFixed(3)} fps',
      if (v.pixelformat != null) 'Pixel format': v.pixelformat!,
      if (v.hwPixelformat != null) 'HW format': v.hwPixelformat!,
      if (v.primaries != null) 'Primaries': v.primaries!,
      if (v.gamma != null) 'Transfer': v.gamma!,
      if (audioTrack?.codec != null) 'Audio codec': audioTrack!.codec!,
      if (a.sampleRate != null) 'Sample rate': '${a.sampleRate} Hz',
      if (a.hrChannels != null || a.channels != null)
        'Channels': (a.hrChannels ?? a.channels)!,
      'Engine': 'media_kit / libmpv',
    };
    _set(_state.value.copyWith(info: info));
  }

  /// Reads the chapters of the open file from mpv (`chapter-list`): the
  /// container's chapters, or one per part of an EDL timeline (LIB-020).
  Future<void> _readChapters() async {
    final p = _player.platform;
    if (_disposed || p is! mk.NativePlayer) return;
    final generation = ++_chapterGeneration;
    final parts = partsOf(_opened ?? '') ?? const <String>[];
    try {
      final count = int.tryParse(await p.getProperty('chapter-list/count'));
      final out = <PlaybackChapter>[];
      for (var i = 0; i < (count ?? 0); i++) {
        final time = double.tryParse(
          await p.getProperty('chapter-list/$i/time'),
        );
        if (time == null || time < 0) continue;
        final title = await p.getProperty('chapter-list/$i/title');
        out.add(
          PlaybackChapter(
            start: Duration(milliseconds: (time * 1000).round()),
            title: chapterTitle(title, parts),
          ),
        );
      }
      out.sort((a, b) => a.start.compareTo(b.start));
      if (_disposed || generation != _chapterGeneration) return;
      _set(_state.value.copyWith(chapters: out));
    } catch (e) {
      debugPrint('pa_player: chapters not read: $e');
    }
  }

  /// Rows set by [setExtraStats] (live latency, TWI-006).
  Map<String, String> extraStats = const {};

  @override
  void setExtraStats(Map<String, String> rows) => extraStats = rows;

  @override
  Future<void> setStatsActive(bool active) async {
    _statsTimer?.cancel();
    _statsTimer = null;
    if (!active || _disposed) return;
    await _readStats();
    _statsTimer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => _readStats(),
    );
  }

  /// What the display does for this video; the `DisplayMatcher` knows.
  AfrStatus afr = AfrStatus.off;

  /// Live numbers for the stats overlay, from mpv properties: the
  /// [PlaybackStats] model (PLAY-010) and a few libmpv-only extras.
  Future<void> _readStats() async {
    final p = _player.platform;
    if (_disposed || p is! mk.NativePlayer) return;
    final stats = await readMpvStats(
      (name) async {
        try {
          final v = await p.getProperty(name);
          return v.trim().isEmpty ? null : v.trim();
        } catch (_) {
          return null;
        }
      },
      buffer: _buffer,
      duration: _state.value.duration,
      afr: afr,
    );
    if (_disposed) return;
    final avsync = double.tryParse(
      await p.getProperty('avsync').catchError((Object _) => ''),
    );
    _set(
      _state.value.copyWith(
        playbackStats: stats,
        stats: {
          if (avsync != null)
            'A/V sync': '${(avsync * 1000).toStringAsFixed(0)} ms',
          ...extraStats,
        },
      ),
    );
  }

  /// Adaptive buffer for the item at [uri] (PLAY-010): a new one per
  /// file, its plan applied before the file opens, then sampled every 2 s.
  /// Engines with their own cache options (live, `mpvOptions`) keep them.
  Future<void> _startBuffer(String? uri) async {
    _bufferTimer?.cancel();
    _bufferTimer = null;
    _wasBuffering = false;
    _speedWarm = false;
    final own = mpvOptions.containsKey('cache');
    final source = uri == null
        ? PlaybackSource.local
        : (own ? PlaybackSource.live : sourceOfUri(uri));
    final mobile = !kIsWeb && (Platform.isAndroid || Platform.isIOS);
    _buffer = AdaptiveBuffer(
      source,
      maxBytesCap: mobile
          ? AdaptiveBuffer.mobileCap
          : AdaptiveBuffer.desktopCap,
    );
    if (!_buffer.enabled) {
      // A local file after a share: back to libmpv's own read-ahead.
      if (_appliedPlan != null) await _applyPlan(null);
      return;
    }
    await _applyPlan(_buffer.plan);
    _bufferTimer = Timer.periodic(
      const Duration(seconds: 2),
      (_) => _sampleBuffer(),
    );
  }

  /// libmpv's defaults, restored for local files.
  static const _defaultCache = {
    'cache': 'auto',
    'cache-secs': '3600000',
    'demuxer-readahead-secs': '1',
    'demuxer-max-bytes': '${32 << 20}',
    'cache-pause-wait': '1',
  };

  Future<void> _applyPlan(BufferPlan? plan) async {
    final p = _player.platform;
    if (_disposed || p is! mk.NativePlayer) return;
    if (plan == _appliedPlan) return;
    _appliedPlan = plan;
    for (final e in (plan?.mpvProperties ?? _defaultCache).entries) {
      if (mpvOptions.containsKey(e.key)) continue;
      try {
        await p.setProperty(e.key, e.value);
      } catch (err) {
        debugPrint('pa_player: mpv ${e.key}=${e.value} failed: $err');
      }
    }
  }

  Future<void> _sampleBuffer() async {
    final p = _player.platform;
    if (_disposed || p is! mk.NativePlayer) return;
    Future<double?> num(String name) async {
      try {
        return double.tryParse((await p.getProperty(name)).trim());
      } catch (_) {
        return null;
      }
    }

    Future<String?> str(String name) async {
      try {
        return (await p.getProperty(name)).trim();
      } catch (_) {
        return null;
      }
    }

    final speed = await num('cache-speed');
    final cached = await num('demuxer-cache-duration');
    final idle = await str('demuxer-cache-idle');
    final bitrate = mpvBitrate(
      video: await num('video-bitrate'),
      audio: await num('audio-bitrate'),
      fileSize: await num('file-size'),
      duration: _state.value.duration,
      played: mpvPlayed(await str('time-pos')),
    );
    // The first sample after open or a seek: libmpv's one-second speed
    // window still holds the connection setup (about 85 % of the link on a
    // throttled one), and the smoothed speed would start low (QA-007).
    final warm = _speedWarm;
    _speedWarm = true;
    _buffer.sample(
      bitrateBps: bitrate,
      speedBps: speed == null || !warm ? null : (speed * 8).round(),
      bufferedSecs: cached,
      idle: idle == null ? null : idle == 'yes',
    );
    await _applyPlan(_buffer.plan);
  }

  /// A stall: buffering starts while playing, not right after open or a
  /// seek (those refill on purpose).
  void _onBuffering(bool buffering) {
    final was = _wasBuffering;
    _wasBuffering = buffering;
    if (!buffering || was) return;
    final s = _state.value;
    final afterSeek =
        DateTime.now().difference(_lastSeek) < const Duration(seconds: 3);
    if (s.duration > Duration.zero &&
        s.position > const Duration(seconds: 1) &&
        !afterSeek) {
      _buffer.stall();
      unawaited(_applyPlan(_buffer.plan));
    }
  }

  @override
  Future<void> open(
    List<String> uris, {
    int index = 0,
    Duration start = Duration.zero,
    bool play = true,
    bool autoLoadSubtitles = true,
  }) async {
    final dopRates = play && _dsd != null && uris.any(isDsdUri)
        ? await _takeForDop()
        : const <int>[];
    _external.clear();
    final oldCopies = _copies;
    _copies = SubtitleCopies();
    _findsSubtitles = autoLoadSubtitles && _isVideo;
    _opened = index < uris.length ? uris[index] : null;
    _opens++;
    _reportActivity();
    // Until the new file reports its own, nothing of the old one counts:
    // listeners wait for a duration to know the file is loaded. It plays on
    // until the new one is here: its place is not a place in this one, a
    // skip in the credits would jump over the next episode (BUG-480).
    _guard.opening(start);
    _starting = play;
    _lastReported = null;
    _set(
      _state.value.copyWith(
        buffering: _starting ? true : null,
        position: start,
        completed: false,
        duration: Duration.zero,
        clearError: true,
        // PLAY-004: the audio pick waits for this file's tracks.
        audioTracks: const [],
        subtitleTracks: const [],
        subtitleLines: const [],
        chapters: const [],
      ),
    );
    try {
      _flags = const {};
      _flagsGeneration++;
      _chapterGeneration++;
      _errors.reset();
      _audioCodec = _audioId = '';
      if (_receiver.isNotEmpty) unawaited(_followPassthrough());
      _retryExclusive();
      await _ready;
      await _startBuffer(_opened);
      // Linux and macOS: the device is being taken for passthrough (PLAY-DSK-004).
      if (_exclusive.passthrough) await _exclusiveStep;
      final p = _player.platform;
      if (!_disposed &&
          p is mk.NativePlayer &&
          !mpvOptions.containsKey('sub-auto')) {
        try {
          await p.setProperty('sub-auto', autoLoadSubtitles ? 'fuzzy' : 'no');
        } catch (e) {
          debugPrint('pa_player: mpv sub-auto failed: $e');
        }
      }
      // The volume may have been changed since the device was asked.
      _dopRates = _dopWanted ? dopRates : const [];
      final medias = <mk.Media>[
        for (var i = 0; i < uris.length; i++)
          mk.Media(
            _address(uris[i]),
            start: i == index && start > Duration.zero ? start : null,
          ),
      ];
      _levels?.jumped();
      _openIndex = index;
      _startsInside = false;
      await _openNow(mk.Playlist(medias, index: index), play: play);
      _startsInside = start > Duration.zero;
    } finally {
      _guard.opened();
    }
    unawaited(oldCopies.clear());
    _probe?.start();
  }

  // -- DSD (MUS-010) -----------------------------------------------------------

  final DsdStreams? _dsd;

  /// The rates at which DSD goes to the DAC as it is (DoP), for the queue that
  /// is open now. Empty: every DSD file is PCM.
  List<int> _dopRates = const [];

  /// What the device that is taken said, until it is given back.
  List<int>? _deviceRates;

  /// The DSD files behind the addresses [_dsd] gave, by the way media_kit
  /// writes those.
  final Map<String, ({String file, String url})> _dsdFiles = {};
  bool _dopSettings = false;
  double _wantedVolume = 100;
  double _wantedRate = 1;

  /// DoP goes out only if nothing touches it: one changed bit is noise.
  bool get _dopWanted =>
      _dsd != null &&
      _dopSettings &&
      _processing.isEmpty &&
      _wantedVolume == 100 &&
      _wantedRate == 1;

  String _address(String uri) {
    if (!isDsdUri(uri)) return _normalise(uri);
    final url = _dsd?.url(uri, dopRates: _dopRates);
    if (url == null) return _normalise(uri);
    _dsdFiles[mk.Media(url).uri] = (file: uri, url: url);
    return url;
  }

  @override
  DsdStream? get dsdStream {
    final medias = _player.state.playlist.medias;
    final at = _state.value.playlistIndex;
    if (at < 0 || at >= medias.length) return null;
    return switch (_dsdFiles[medias[at].uri]) {
      final dsd? => _dsd?.stream(dsd.url),
      null => null,
    };
  }

  /// The queue that is being handed to libmpv: until it is there, the one
  /// before it cannot be opened anew.
  Future<void>? _opening;

  /// What was handed to libmpv last. media_kit forgets the queue while it
  /// opens one, until libmpv tells it back.
  ({mk.Playlist queue, bool play})? _handed;

  Future<void> _openNow(mk.Playlist queue, {required bool play}) async {
    final rates = _dopRates;
    _handed = (queue: queue, play: play);
    final opening = _opening = _player.open(queue, play: play);
    try {
      await opening;
    } finally {
      if (identical(_opening, opening)) _opening = null;
    }
    // The DoP of the queue before it is gone, and that of this one has the
    // device to itself. Unless it was lost on the way: then another queue
    // follows.
    if (identical(rates, _dopRates) && (rates.isEmpty || _exclusiveSet)) {
      await _hush(on: false);
    }
  }

  bool _hushed = false;

  /// The last line of defence: while the device is not this player's, DoP in
  /// the queue is silent, whatever starts libmpv (its next track does).
  Future<void> _hush({required bool on}) async {
    final p = _player.platform;
    if (_disposed || p is! mk.NativePlayer || _hushed == on) return;
    _hushed = on;
    await p.setProperty('mute', on ? 'yes' : 'no');
  }

  /// Windows: DoP goes to the device that was asked, not to the default one.
  /// That may change at any moment (headphones are plugged in), and libmpv
  /// would take the next one along.
  bool _pinned = false;

  /// Takes the device before any DoP sounds, and asks it which DSD it can
  /// carry: in the system's mix DoP would be a hiss.
  Future<List<int>> _takeForDop() async {
    if (!_dopWanted) return const [];
    await _ready;
    _release?.cancel();
    _exclusive
      ..playing = true
      ..retry();
    await _applyExclusive();
    if (_disposed || !_exclusiveSet) return const [];
    final rates = _deviceRates ??=
        _device.takesRates(dopCarrierRates) ?? await _pinnedRates();
    // Something may have changed while the device was asked.
    return _dopWanted && _exclusiveSet ? rates : const [];
  }

  Future<List<int>> _pinnedRates() async {
    final p = _player.platform;
    // Diagnostics chose another device: nobody was asked about that one.
    if (p is! mk.NativePlayer || mpvOptions.containsKey('audio-device')) {
      return const [];
    }
    final found = await _dsd!.systemRates(dopCarrierRates);
    if (_disposed || !_exclusiveSet || found.rates.isEmpty) return const [];
    _pinned = true;
    await p.setProperty('audio-device', found.device);
    return found.rates;
  }

  /// Opens the queue anew at the same place with DSD as PCM: the device does
  /// not carry it, or something is about to change the sound. Returns when
  /// it is safe to do so.
  Future<void> _leaveDop() {
    if (_leaving case final leaving?) return leaving;
    if (_dopRates.isEmpty || _disposed) return Future.value();
    return _leaving = _leaveDopNow().whenComplete(() => _leaving = null);
  }

  Future<void> _leaveDopNow() async {
    try {
      await _opening;
    } catch (_) {
      // Who opened it hears of it.
    }
    if (!_disposed) await _openAgain(const []);
  }

  Future<void>? _leaving;

  /// [_dopWanted] no longer holds for what sounds now.
  bool get _dopSpoilt =>
      (_dopRates.isNotEmpty || _leaving != null) && !_dopWanted;

  /// The device is gone or refused: on to the system's mix without a sound
  /// of DoP there.
  Future<void> _shareWithoutDop({required bool play}) async {
    // At once: a track that starts meanwhile must not ask for the device.
    _dopRates = const [];
    await _hush(on: true);
    await _applyExclusive();
    if (!_disposed) await _openAgain(const [], play: play);
  }

  Future<void> _openAgain(List<int> dopRates, {int? index, bool? play}) async {
    final s = _state.value;
    final known = _player.state.playlist.medias;
    final handed = known.isEmpty ? _handed : null;
    final medias = handed?.queue.medias ?? known;
    _dopRates = dopRates;
    if (medias.isEmpty) return;
    // What else the queue holds stays as it is.
    final again = [
      for (final m in medias)
        switch (_dsdFiles[m.uri]) {
          final dsd? => _address(dsd.file),
          null => m.uri,
        },
    ];
    final at =
        index ??
        handed?.queue.index ??
        s.playlistIndex.clamp(0, medias.length - 1);
    final start = index == null && !s.completed ? s.position : Duration.zero;
    _guard.opening(start);
    _openIndex = at;
    _startsInside = false;
    _errors.reset();
    try {
      await _openNow(
        mk.Playlist([
          for (var i = 0; i < again.length; i++)
            mk.Media(
              again[i],
              start: i == at && start > Duration.zero ? start : null,
            ),
        ], index: at),
        play: play ?? handed?.play ?? s.playing,
      );
      _startsInside = start > Duration.zero;
    } finally {
      _guard.opened();
    }
  }

  /// The music is about to sound (again), at [index] if given. True when the
  /// queue had to be opened anew for it, which also starts it.
  Future<bool> _startsAnew({int? index}) async {
    final known = _player.state.playlist.medias;
    final medias = known.isEmpty ? _handed?.queue.medias : known;
    final dsd = medias?.any((m) => _dsdFiles.containsKey(m.uri)) ?? false;
    if (!dsd || _dopRates.isEmpty && !_dopWanted) return false;
    final rates = await _takeForDop();
    if (_disposed) return false;
    if (listEquals(rates, _dopRates)) {
      if (rates.isNotEmpty) await _hush(on: false);
      return false;
    }
    await _openAgain(rates, index: index, play: true);
    return true;
  }

  /// Our libmpv keeps a DAC in DSD between two sounds: it fills them with the
  /// silence of DSD (tools/mpv, patch 0010). Another libmpv does not know the
  /// option, and the DAC then mutes by itself.
  Future<void> _setDopSilence(mk.NativePlayer p, {required bool on}) =>
      p.setProperty('audio-dop', on ? 'yes' : 'no');

  /// Accepts plain paths as well as URIs.
  static String _normalise(String uri) {
    if (uri.startsWith('/')) return Uri.file(uri).toString();
    return uri;
  }

  @override
  Future<void> play() async {
    if (_dsd != null && await _startsAnew()) return;
    _retryExclusive();
    if (await _overWhilePaused()) {
      _set(_state.value.copyWith(playing: false, completed: true));
      return;
    }
    await _player.play();
  }

  /// BUG-480: a paused file moved to its end. media_kit drops what libmpv
  /// says about the end during a pause, and Play would then stand on the last
  /// frame for ever: nothing more comes. Asks libmpv.
  Future<bool> _overWhilePaused() async {
    final s = _state.value;
    final p = _player.platform;
    if (s.playing || s.completed || s.duration <= Duration.zero || !s.nearEnd) {
      return false;
    }
    // A list goes on with its next entry by itself.
    if (s.playlistIndex < _player.state.playlist.medias.length - 1) {
      return false;
    }
    if (p is! mk.NativePlayer) return false;
    try {
      return await p.getProperty('eof-reached') == 'yes';
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> pause() {
    if (_handed case final h?) _handed = (queue: h.queue, play: false);
    return _player.pause();
  }

  @override
  Future<void> seek(Duration position) async {
    _lastSeek = DateTime.now();
    _lastSeekTo = position;
    _speedWarm = false;
    _levels?.jumped();
    final s = _state.value;
    final atEnd = s.completed;
    // At once: the next step counts from here (BUG-354).
    _guard.asked(position);
    _set(s.copyWith(position: position, completed: false));
    // It plays on from there, and the device was given back.
    if (_dsd != null && atEnd) await _startsAnew();
    await _player.seek(position);
    if (atEnd) await _playingAfterEnd();
  }

  bool get _seekedRecently =>
      DateTime.now().difference(_lastSeek) < const Duration(seconds: 1);

  /// BUG-296: libmpv says the file ended a moment before it pauses itself on
  /// the last frame. A seek in between and it plays on, while media_kit has
  /// already said «paused»: the sound goes, the button offers to play. Asks
  /// libmpv which it is.
  Future<void> _playingAfterEnd() async {
    final p = _player.platform;
    if (p is! mk.NativePlayer) return;
    try {
      if (_disposed || await p.getProperty('eof-reached') != 'no') return;
      if (_disposed || await p.getProperty('pause') != 'no') return;
      if (_disposed || _state.value.playing) return;
      // media_kit starts a file it takes for finished from the beginning.
      if (_player.state.completed) await _player.seek(_lastSeekTo);
      if (!_disposed) await _player.play();
    } catch (_) {
      // The player is closing.
    }
  }

  @override
  Future<void> setRate(double rate) async {
    _wantedRate = rate;
    if (_dopSpoilt) await _leaveDop();
    if (_isVideo && rate != 1.0 && !_speedFilter) await _keepSpeedFilter();
    await _player.setRate(rate);
  }

  /// mpv puts its pitch-keeping filter into the sound when the speed leaves
  /// 1× and takes it out at 1× again: a click each time (BUG-158, a live
  /// stream that catches up). Named in `af`, it stays and passes 1× through.
  bool _speedFilter = false;

  Future<void> _keepSpeedFilter() async {
    if (_disposed || mpvOptions.containsKey('af')) return;
    _speedFilter = true;
    await _applyAf();
  }

  /// The filter of [AudioProcessing], and the one that measures the sound
  /// (PLAY-023); with [_speedFilter] they make mpv's `af`.
  String _processing = '';
  String? _tap;

  Future<bool> _applyAf() async {
    final p = _player.platform;
    // Diagnostics overrides (mpvOptions) win.
    if (_disposed || p is! mk.NativePlayer || mpvOptions.containsKey('af')) {
      return false;
    }
    final af = LevelFilter.chain(
      tap: _tap,
      processing: _processing,
      speed: _speedFilter,
    );
    if (_audioProps['af'] == af) return true;
    // Before the call: another one may come while it waits.
    _audioProps['af'] = af;
    try {
      await p.setProperty('af', af);
      return true;
    } catch (err) {
      _audioProps.remove('af');
      debugPrint('pa_player: mpv af=$af failed: $err');
      return false;
    }
  }

  @override
  FilmSoundSource? get soundLevels =>
      _levels ??= _isVideo && !mpvOptions.containsKey('af')
      ? MpvLevelTap(
          setTap: (filter) async {
            await _ready;
            // The filter goes with libmpv, and the pipe must outlive it.
            if (_disposed) await _gone.future;
            _tap = filter;
            return _applyAf();
          },
          audioPts: () async {
            final p = _player.platform;
            if (_disposed || p is! mk.NativePlayer) return null;
            return double.tryParse((await p.getProperty('audio-pts')).trim());
          },
        )
      : null;
  MpvLevelTap? _levels;
  final Completer<void> _gone = Completer();

  @override
  Future<void> setVolume(double volume) async {
    _wantedVolume = volume;
    if (_dopSpoilt) await _leaveDop();
    await _player.setVolume(volume);
    await _holdSilentAudio(silent: volume <= 0);
  }

  /// The app's audio session decides who controls the lock screen.
  static final bool _iosSession = !kIsWeb && Platform.isIOS;
  bool _silentStart = false;

  /// BUG-222: a player made silent before it opens anything (the banner's
  /// trailer) leaves its sound closed until it is wanted: opening it would
  /// stop the music of other apps.
  Future<void> _holdSilentAudio({required bool silent}) async {
    final p = _player.platform;
    if (!_iosSession || _disposed || p is! mk.NativePlayer) return;
    final hold = silent && (_opened == null || _silentStart);
    if (hold == _silentStart) return;
    _silentStart = hold;
    try {
      await p.setProperty('aid', hold ? 'no' : 'auto');
    } catch (e) {
      debugPrint('pa_player: aid failed: $e');
    }
  }

  @override
  Future<void> jump(int index) async {
    if (_dsd != null && await _startsAnew(index: index)) return;
    _retryExclusive();
    _guard.moved();
    _levels?.jumped();
    await _player.jump(index);
  }

  @override
  Future<void> insertAt(int index, String uri) async {
    final last = _player.state.playlist.medias.length;
    await _player.add(mk.Media(_address(uri)));
    if (index < last) await _player.move(last, index);
  }

  @override
  Future<void> removeAt(int index) {
    _handed = null;
    return _player.remove(index);
  }

  @override
  Future<void> move(int from, int to) {
    if (from == to) return Future.value();
    // mpv `playlist-move` puts the entry before the one now at the target
    // index: moving down needs the index after the destination.
    return _player.move(from, from < to ? to + 1 : to);
  }

  @override
  Future<void> setRepeat(QueueRepeat mode) =>
      _player.setPlaylistMode(switch (mode) {
        QueueRepeat.off => mk.PlaylistMode.none,
        QueueRepeat.all => mk.PlaylistMode.loop,
        QueueRepeat.one => mk.PlaylistMode.single,
      });

  @override
  Future<void> setAudioProfile(AudioProfile profile) async {
    await _ready;
    final p = _player.platform;
    if (_disposed || p is! mk.NativePlayer) return;
    _dopSettings = profile.dopCapable;
    if (_dopSpoilt) await _leaveDop();
    for (final e in profile.mpvProperties.entries) {
      // Diagnostics overrides (mpvOptions) win over the profile.
      if (mpvOptions.containsKey(e.key)) continue;
      try {
        await p.setProperty(e.key, e.value);
      } catch (err) {
        debugPrint('pa_player: mpv ${e.key}=${e.value} failed: $err');
      }
    }
    _exclusive
      ..wanted = profile.exclusive
      ..retry();
    await _applyExclusive();
    if (_dopWanted && _state.value.playing) await _startsAnew();
  }

  /// MUS-009: whether the audio device is this player's alone.
  final ExclusiveOutput _exclusive = ExclusiveOutput();
  final ExclusiveDevice _device;
  bool _exclusiveSet = false;

  /// What the device was last asked for, where it is taken for one format
  /// ([ExclusiveDevice.perFormat]), and whether it packs 24 bits.
  AudioShape? _shape;
  bool _packed = false;
  bool _watchesOutput = false;
  bool _unchanged = false;
  int _exactBits = 32;

  @override
  int get exactBits => _exactBits;

  /// Known only for an exclusive output; [MusicPlayerController] adds what
  /// it does itself (ReplayGain, ducking).
  @override
  bool get bitPerfect {
    final s = _state.value;
    final dsd = dsdStream;
    if (dsd != null && !dsd.dop) return false;
    return _exclusiveSet && _unchanged && s.volume == 100 && s.rate == 1;
  }

  /// The device is given back a moment later ([ExclusiveDevice.linger]).
  Timer? _release;

  void _onPlaying(bool playing) {
    _release?.cancel();
    if (playing) {
      _exclusive.playing = true;
      // The next track was slow to come, and the device was given back: it
      // is asked anew, it may be another one now.
      unawaited(
        _dopRates.isNotEmpty && (!_exclusiveSet || _hushed)
            ? _startsAnew()
            : _applyExclusive(),
      );
    } else {
      _release = Timer(_device.linger, () {
        // A queue that is slow to open is no pause.
        if (_opening != null) return _onPlaying(false);
        _exclusive.playing = false;
        unawaited(_applyExclusive());
      });
    }
  }

  /// The user starts something: the device may be free by now.
  void _retryExclusive() {
    _exclusive.retry();
    unawaited(_applyExclusive());
  }

  /// One change at a time: the device is asked for and given back over
  /// several steps.
  Future<void> _applyExclusive() =>
      _exclusiveStep = _exclusiveStep.then((_) => _applyExclusiveNow());
  Future<void> _exclusiveStep = Future.value();

  Future<void> _applyExclusiveNow() async {
    final p = _player.platform;
    if (_disposed || _iosSession || p is! mk.NativePlayer) return;
    if (_device.shared.keys.any(mpvOptions.containsKey)) return;
    if (_device.perFormat) return _applyPerFormat(p);
    if (_exclusive.active == _exclusiveSet) return;
    try {
      if (_exclusiveSet) {
        // First of all: who starts meanwhile has to ask for the device.
        _exclusiveSet = _unchanged = false;
        if (_dopRates.isNotEmpty) await _hush(on: true);
        final film = _spdifSet;
        if (film) {
          _spdifSet = false;
          _passthrough.codecs = '';
          await p.setProperty('audio-spdif', '');
        }
        _deviceRates = null;
        if (_dsd != null) await _setDopSilence(p, on: false);
        await _setOutput(p, _device.shared);
        if (_pinned) {
          _pinned = false;
          await p.setProperty('audio-device', 'auto');
        }
        await _device.give();
        // libmpv drops the audio track when the device takes PCM neither.
        if (film && !_disposed && await p.getProperty('aid') == 'no') {
          // By its number: «auto» means none here. Dropped at once, it was
          // never reported, then the first one.
          final id = _audioId.isNotEmpty
              ? _audioId
              : _tracks.audio.map((t) => t.id).where(_real).firstOrNull;
          if (id != null) await p.setProperty('aid', id);
        }
        return;
      }
      final own = await _device.take(onLost: _onDeviceLost);
      if (own == null) {
        debugPrint('pa_player: no exclusive audio output, sharing it');
        _exclusive.refuse();
        return;
      }
      if (_disposed) return await _device.give();
      _exclusiveSet = true;
      await _watchOutput(p);
      if (_exclusive.passthrough) {
        _spdifSet = true;
        _passthrough.codecs = _receiver;
        await p.setProperty('audio-spdif', _receiver);
      }
      // Before the output is opened: it reads the option only then.
      if (_dsd != null) await _setDopSilence(p, on: _dopWanted);
      await _setOutput(p, own);
    } catch (e) {
      debugPrint('pa_player: exclusive audio output failed: $e');
    }
  }

  Future<void> _watchOutput(mk.NativePlayer p) async {
    if (_watchesOutput) return;
    _watchesOutput = true;
    for (final name in ExclusiveOutput.properties) {
      // Not awaited: media_kit hands out no event before the listener is
      // done, and taking the DAC waits for the answer to a command.
      await p.observeProperty(name, (_) async => unawaited(_readOutput(p)));
    }
  }

  /// Android: the DAC is taken anew for every format. A track it does not
  /// take, or an MP3, plays the shared way; the next one may fit again.
  Future<void> _applyPerFormat(mk.NativePlayer p) async {
    try {
      final active = _exclusive.wanted && _exclusive.active;
      if (active) await _watchOutput(p);
      final shape = active ? await _decoded(p) : null;
      // Between two tracks nothing is decoded: the next one tells.
      if (_disposed || active && shape == null || shape == _shape) return;
      _shape = shape;
      _unchanged = false;
      final own = shape == null
          ? null
          : await _device.take(onLost: _onDeviceLost, shape: shape);
      if (shape == null) await _device.give();
      if (_disposed) return await _device.give();
      if (own == null && !_exclusiveSet) return;
      _exclusiveSet = own != null;
      _packed = own?['aaudio-pcm-format'] == 's24';
      await _setOutput(p, own ?? _device.shared);
      // The stream has to be opened after the DAC was given its format, even
      // where the properties are the same as before.
      await p.command(const ['ao-reload']);
      // To the same place: what was buffered is heard after all. Without it
      // libmpv stands still when it is reloaded twice in a row (a new track,
      // then a pause).
      await p.command(const ['seek', '0', 'relative+exact']);
      // The same format as before the reload may come without an event.
      await _checkOutput(p);
    } catch (e) {
      debugPrint('pa_player: exclusive audio output failed: $e');
    }
  }

  /// The samples of the track that plays, or null while there are none.
  static Future<AudioShape?> _decoded(mk.NativePlayer p) async {
    final rate = int.tryParse(await p.getProperty('audio-params/samplerate'));
    final channels = await p.getProperty('audio-params/channels');
    final format = await p.getProperty('audio-params/format');
    if (rate == null || channels.isEmpty || format.isEmpty) return null;
    return AudioShape(sampleRate: rate, channels: channels, format: format);
  }

  static Future<void> _setOutput(
    mk.NativePlayer p,
    Map<String, String> properties,
  ) async {
    for (final e in properties.entries) {
      await p.setProperty(e.key, e.value);
    }
  }

  /// Another program needs the device more.
  void _onDeviceLost() {
    _exclusive.refuse();
    unawaited(
      _dopRates.isEmpty
          ? _applyExclusive()
          : _shareWithoutDop(play: _state.value.playing),
    );
  }

  /// After a refused device libmpv has closed the track (nothing is left to
  /// play in it): open it again, from the same place, on the shared output.
  Future<void> _shareOutput() async {
    if (_dopRates.isNotEmpty) return _shareWithoutDop(play: true);
    final at = _state.value.position;
    final index = _state.value.playlistIndex;
    await _applyExclusive();
    if (_disposed) return;
    try {
      await _player.jump(index);
      await _player.play();
      if (at > const Duration(seconds: 1)) {
        await _player.stream.duration
            .firstWhere((d) => d > Duration.zero)
            .timeout(const Duration(seconds: 5));
        if (!_disposed) await seek(at);
      }
    } catch (e) {
      debugPrint('pa_player: audio output not reopened: $e');
    }
  }

  Future<void> _readOutput(mk.NativePlayer p) async {
    if (_disposed) return;
    if (_device.perFormat) await _applyExclusive();
    await _checkOutput(p);
  }

  Future<void> _checkOutput(mk.NativePlayer p) async {
    if (_disposed || !_exclusiveSet) return;
    try {
      final output = {
        for (final name in ExclusiveOutput.properties)
          name: await p.getProperty(name),
      };
      _exactBits = ExclusiveOutput.exactBits(
        output['audio-out-params/format'] ?? '',
        packed: _packed,
      );
      _unchanged = ExclusiveOutput.unchanged(output);
      if (ExclusiveOutput.changed(output) && (dsdStream?.dop ?? false)) {
        _dopCheck ??= Timer(const Duration(milliseconds: 200), () {
          _dopCheck = null;
          unawaited(_recheckDop(p));
        });
      }
    } catch (e) {
      debugPrint('pa_player: audio output not read: $e');
    }
  }

  /// While the output changes over to the next track, the two formats differ
  /// for a moment. Later than that, the device took DoP and alters it.
  Timer? _dopCheck;

  Future<void> _recheckDop(mk.NativePlayer p) async {
    if (_disposed || !_exclusiveSet || !(dsdStream?.dop ?? false)) return;
    final output = {
      for (final name in ExclusiveOutput.properties)
        name: await p.getProperty(name),
    };
    if (_disposed || !ExclusiveOutput.changed(output)) return;
    debugPrint('pa_player: the device does not take DoP as it is');
    _deviceRates = const [];
    await _leaveDop();
  }

  /// Sound processing (PLAY-004) last applied, to skip repeats.
  final Map<String, String> _audioProps = {};

  @override
  Future<void> setAudioProcessing(AudioProcessing processing) async {
    await _ready;
    final p = _player.platform;
    if (_disposed || p is! mk.NativePlayer) return;
    for (final e in processing.mpvProperties.entries) {
      if (e.key == 'af') {
        _processing = e.value;
        if (_dopSpoilt) await _leaveDop();
        await _applyAf();
        continue;
      }
      if (mpvOptions.containsKey(e.key) || _audioProps[e.key] == e.value) {
        continue;
      }
      try {
        await p.setProperty(e.key, e.value);
        _audioProps[e.key] = e.value;
      } catch (err) {
        debugPrint('pa_player: mpv ${e.key}=${e.value} failed: $err');
      }
    }
  }

  @override
  Future<void> setAudioDelay(Duration delay) async {
    await _ready;
    final p = _player.platform;
    if (_disposed || p is! mk.NativePlayer) return;
    try {
      // mpv: positive values delay the audio.
      await p.setProperty(
        'audio-delay',
        (delay.inMilliseconds / 1000).toStringAsFixed(3),
      );
      _set(_state.value.copyWith(audioDelay: delay));
    } catch (e) {
      debugPrint('pa_player: audio-delay failed: $e');
    }
  }

  /// PLAY-AND-004: mpv's `audio-spdif`. On Android its `audiotrack` output
  /// sends these codecs as IEC 61937 to the HDMI receiver; the stats show
  /// it as `spdif-…` in `audio-out-params/format` (passthrough).
  @override
  Future<void> setAudioPassthrough(String codecs) async {
    await _ready;
    final p = _player.platform;
    // Diagnostics overrides (mpvOptions) win.
    if (_disposed || p is! mk.NativePlayer) return;
    if (mpvOptions.containsKey('audio-spdif')) return;
    // Android's own output opens the receiver by itself.
    if (_device is! MpvExclusiveDevice && !_device.perFormat) {
      _receiver = codecs;
      _exclusive.retry();
      // First of all: [open] waits for the device.
      final step = _followPassthrough();
      if (codecs.isNotEmpty) await _watchCodec(p);
      return step;
    }
    if (Platform.isWindows) _passthrough.codecs = codecs;
    try {
      await p.setProperty('audio-spdif', codecs);
    } catch (e) {
      debugPrint('pa_player: audio-spdif failed: $e');
    }
  }

  /// Given codecs on the desktops: there libmpv stops without sound
  /// when the device refuses them.
  final PassthroughGuard _passthrough = PassthroughGuard();

  /// Linux and macOS: what the receiver takes. The system's mix does not pass
  /// it on (on Linux unless the user has set it up), so the player goes to the
  /// device itself, but only for a track that is one of these; the others stay
  /// in the mix, with its volume.
  String _receiver = '';
  bool _spdifSet = false;

  /// The codec of the playing audio track, as mpv says, and its number;
  /// empty before.
  String _audioCodec = '';
  String _audioId = '';
  bool _watchesCodec = false;

  Future<void> _watchCodec(mk.NativePlayer p) async {
    if (_watchesCodec) return;
    _watchesCodec = true;
    await p.observeProperty('current-tracks/audio/id', (id) async {
      if (id.isNotEmpty) _audioId = id;
    });
    await p.observeProperty('current-tracks/audio/codec', (codec) async {
      if (codec.isEmpty || codec == _audioCodec) return;
      _audioCodec = codec;
      await _followPassthrough();
    });
  }

  /// Before the track is known the device is taken, so that the first sound
  /// already starts the right way.
  Future<void> _followPassthrough() {
    final on =
        _receiver.isNotEmpty &&
        (_audioCodec.isEmpty ||
            LinuxPassthrough.passes(_audioCodec, _receiver));
    if (on == _exclusive.passthrough) return _exclusiveStep;
    _exclusive.passthrough = on;
    return _applyExclusive();
  }

  @override
  Future<void> setVideoTrack(MediaTrack track) async {
    final t = _tracks.video.where((v) => v.id == track.id);
    if (t.isNotEmpty) await _player.setVideoTrack(t.first);
  }

  @override
  Future<void> setAudioTrack(MediaTrack track) async {
    final t = _tracks.audio.where((a) => a.id == track.id);
    if (t.isEmpty) return;
    _levels?.jumped();
    await _player.setAudioTrack(t.first);
  }

  @override
  Future<void> setSubtitleTrack(MediaTrack track) async {
    if (track.isOff) {
      await _player.setSubtitleTrack(mk.SubtitleTrack.no());
      return;
    }
    final t = _tracks.subtitle.where((a) => a.id == track.id);
    if (t.isNotEmpty) await _player.setSubtitleTrack(t.first);
  }

  /// mpv looks for subtitle files next to the film; the library names them.
  bool _findsSubtitles = false;
  Future<void> _recode = Future.value();

  /// BUG-265: of the files that mpv found by itself, those not in UTF-8 make
  /// way for their copies.
  Future<void> _recodeFound() async {
    final p = _player.platform;
    final copies = _copies;
    if (!_findsSubtitles || _disposed || p is! mk.NativePlayer) return;
    try {
      final tracks = jsonDecode(await p.getProperty('track-list'));
      if (tracks is! List) return;
      for (final track in tracks) {
        if (track is! Map || track['type'] != 'sub') continue;
        final file = track['external-filename'];
        if (file is! String) continue;
        final copy = await copies.readable(file);
        if (copy == file) continue;
        if (_disposed || !identical(copies, _copies)) return;
        final id = '${track['id']}';
        final shown = (await p.getProperty('sid')).trim() == id;
        final title = track['title'];
        final language = track['lang'];
        await p.command([
          'sub-add',
          copy,
          shown ? 'select' : 'auto',
          title is String ? title : file.split(RegExp(r'[/\\]')).last,
          if (language is String) language,
        ]);
        await p.command(['sub-remove', id]);
      }
    } catch (e) {
      debugPrint('pa_player: subtitles next to the film: $e');
    }
  }

  @override
  Future<void> addExternalSubtitle(String uri, {String? title}) async {
    final copies = _copies;
    final file = await copies.readable(uri, title: title);
    // Another film was opened meanwhile.
    if (_disposed || !identical(copies, _copies)) return;
    final name = title ?? uri.split(RegExp(r'[/\\]')).last;
    await _player.setSubtitleTrack(
      mk.SubtitleTrack.uri(
        _normalise(file),
        title: name,
        // Without one media_kit writes «auto» there.
        language: subtitleFileLanguage(name) ?? 'und',
      ),
    );
  }

  @override
  Future<void> addSubtitle(
    ExternalSubtitle subtitle, {
    bool select = false,
  }) async {
    await _ready;
    final p = _player.platform;
    if (_disposed || p is! mk.NativePlayer) return;
    _external[subtitle.title] = subtitle;
    final copies = _copies;
    Future<String> path(String uri) => copies.readable(
      uri.startsWith('file://') ? Uri.parse(uri).toFilePath() : uri,
      title: subtitle.title,
    );
    final String uri;
    final parts = subtitle.parts;
    if (parts != null && parts.length > 1) {
      // LIB-021: the subtitles of a later part (`Movie.cd2.srt`) start
      // where that part starts on the EDL timeline.
      final files = [
        for (final part in parts) part == null ? null : await path(part),
      ];
      final joined = await _partSubtitles(files) ?? files.first;
      if (joined == null) {
        debugPrint(
          'pa_player: no part timeline for subtitle ${subtitle.logName}',
        );
        return;
      }
      uri = joined;
    } else {
      uri = await path(subtitle.uri);
    }
    if (_disposed || !identical(copies, _copies)) return;
    try {
      await p.command([
        'sub-add',
        uri,
        select ? 'select' : 'auto',
        subtitle.title,
        if (subtitle.language != null) subtitle.language!,
      ]);
    } catch (e) {
      debugPrint('pa_player: no subtitle ${subtitle.logName}: $e');
    }
  }

  /// One subtitle track of [files] (one per part, null where a part has
  /// none) on the EDL timeline of the open file ([partSubtitlesUri]); the
  /// part lengths come from mpv's chapters of the parts. Null if the open
  /// file is not a timeline of as many parts or mpv does not tell.
  Future<String?> _partSubtitles(List<String?> files) async {
    final p = _player.platform;
    final parts = _opened == null ? null : partsOf(_opened!);
    if (p is! mk.NativePlayer || parts == null) return null;
    if (parts.length != files.length) return null;
    try {
      final count = int.tryParse(await p.getProperty('chapter-list/count'));
      final chapters = <(String, Duration)>[];
      for (var i = 0; i < (count ?? 0); i++) {
        final time = double.tryParse(
          await p.getProperty('chapter-list/$i/time'),
        );
        if (time == null) continue;
        chapters.add((
          await p.getProperty('chapter-list/$i/title'),
          Duration(microseconds: (time * 1e6).round()),
        ));
      }
      final total = double.tryParse(await p.getProperty('duration'));
      if (total == null) return null;
      final lengths = partLengths(
        parts,
        chapters,
        Duration(microseconds: (total * 1e6).round()),
      );
      return lengths == null ? null : partSubtitlesUri(files, lengths);
    } catch (e) {
      debugPrint('pa_player: part timeline not read: $e');
      return null;
    }
  }

  @override
  Future<void> setSubtitleDelay(Duration delay) async {
    await _ready;
    final p = _player.platform;
    if (_disposed || p is! mk.NativePlayer) return;
    try {
      await p.setProperty(
        'sub-delay',
        (delay.inMilliseconds / 1000).toStringAsFixed(3),
      );
      _set(_state.value.copyWith(subtitleDelay: delay));
    } catch (e) {
      debugPrint('pa_player: sub-delay failed: $e');
    }
  }

  /// PLAY-DSK-010: the texture has the pixels of the screen, not the film's.
  final TextureSizer _sizer = TextureSizer();

  Future<void> _sizeTexture() async {
    try {
      final c = await _controller!.platform.future;
      if (_disposed) return;
      c.textureSize = _sizer.of;
      _sizer.onChanged = c.updateTextureSize;
    } catch (_) {
      // No video output: the controller has logged it.
    }
  }

  /// DSN-053: the same texture once more.
  @override
  Widget? buildAmbient(BuildContext context) {
    final c = _controller;
    if (c == null || _window.value != null) return null;
    return ValueListenableBuilder<int?>(
      valueListenable: c.id,
      builder: (context, id, _) => id == null
          ? const SizedBox.shrink()
          : Texture(textureId: id, filterQuality: FilterQuality.low),
    );
  }

  @override
  Widget buildVideo(BuildContext context, {BoxFit fit = BoxFit.contain}) {
    final c = _controller;
    if (c == null) return const SizedBox.expand();
    final texture = mkv.Video(
      controller: c,
      fit: fit,
      fill: const Color(0xFF000000),
      controls: mkv.NoVideoControls,
      // Keyboard/remote handling and wakelock live in PlayerScreen.
      wakelock: true,
      // Text subtitles are drawn by PlayerScreen's SubtitleOverlay in the
      // user's style (PLAY-007) from EngineState.subtitleLines; styled ASS
      // and bitmaps by libmpv into the video (PLAY-006).
      subtitleViewConfiguration: const mkv.SubtitleViewConfiguration(
        visible: false,
      ),
    );
    return ValueListenableBuilder<NativeVideoTarget?>(
      valueListenable: _window,
      child: texture,
      builder: (context, window, child) {
        if (window != null) unawaited(_fitWindow(fit));
        _sizer.fit = fit;
        return Stack(
          fit: StackFit.expand,
          children: [
            child!,
            if (window != null)
              VideoHole(onPlaced: window.place)
            else if (!kIsWeb && Platform.isWindows)
              VideoHole.placeOnly(onPlaced: (r) => _sizer.box = r.size),
          ],
        );
      },
    );
  }

  // ---- PLAY-DSK-003: HDR video in a window of its own -----------------------

  String _gamma = '';
  String _dvProfile = '';
  final ValueNotifier<VideoWindowUse> _windowUse = ValueNotifier(
    VideoWindowUse.none,
  );
  final ValueNotifier<NativeVideoTarget?> _window = ValueNotifier(null);
  BoxFit? _windowFit;
  final _windowTrial = WindowTrial();

  @override
  ValueListenable<VideoWindowUse> get windowUse => _windowUse;

  @override
  Future<bool> showInWindow(NativeVideoTarget target) async {
    final p = _player.platform;
    if (_disposed || p is! mk.NativePlayer) return false;
    try {
      final vid = await p.getProperty('vid');
      final item = await p.getProperty('playlist-pos');
      final at = await p.getProperty('time-pos');
      final silent =
          (await p.getProperty('current-tracks/audio/id')).isEmpty ||
          (await p.getProperty('current-ao')).isEmpty;
      final opens = _opens;
      _windowTrial.begin();
      await p.setProperty('wid', '${target.handle}');
      if (Platform.isMacOS) {
        // The Metal layer, through MoltenVK.
        await p.setProperty('gpu-api', 'vulkan');
        await p.setProperty('gpu-context', 'moltenvk');
      } else if (Platform.isLinux) {
        // The app's Wayland surface (tools/mpv, patch 0009).
        await p.setProperty('gpu-api', 'vulkan');
        await p.setProperty('gpu-context', 'waylandembed');
        // Live checks on a server without a graphics card (tools/qa/linux).
        if (Platform.environment['PA_VULKAN_SOFTWARE'] == '1') {
          await p.setProperty('gpu-sw', 'yes');
        }
      } else {
        await p.setProperty('gpu-api', 'd3d11');
      }
      // The film's own colours and brightness go to the monitor.
      await p.setProperty('target-colorspace-hint', 'yes');
      await p.setProperty('vo', 'gpu-next');
      final vo = await p.getProperty('current-vo');
      if (vo != 'gpu-next') {
        debugPrint('pa_player: no HDR output (vo: $vo)');
        await _textureOutput(p);
        // mpv drops the video track when it cannot open the output.
        await p.setProperty('vid', vid);
        if (silent) await _playAgain(p, opens, item, at);
        return false;
      }
      _windowTrial.succeeded();
      _windowFit = null;
      _window.value = target;
      return true;
    } catch (e) {
      debugPrint('pa_player: HDR output failed: $e');
      return false;
    }
  }

  /// Without sound the video was all there was: mpv has closed the file, and
  /// it is opened once more where it was.
  Future<void> _playAgain(
    mk.NativePlayer p,
    int opens,
    String item,
    String at,
  ) async {
    bool gone() => _disposed || opens != _opens;
    Future<bool> until(String property, bool Function(String) ok) async {
      for (var i = 0; i < 100; i++) {
        if (gone()) return false;
        if (ok(await p.getProperty(property))) return true;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      return false;
    }

    if (item.isEmpty || at.isEmpty) return;
    if (!await until('idle-active', (v) => v == 'yes')) return;
    await p.setProperty('start', at);
    await p.command(['playlist-play-index', item]);
    await until('time-pos', (v) => v.isNotEmpty);
    await p.setProperty('start', 'none');
  }

  @override
  Future<void> showInTexture() async {
    final p = _player.platform;
    if (_window.value == null || p is! mk.NativePlayer) return;
    _window.value = null;
    try {
      await _textureOutput(p);
    } catch (e) {
      debugPrint('pa_player: texture output failed: $e');
    }
  }

  static Future<void> _textureOutput(mk.NativePlayer p) async {
    await p.setProperty('vo', 'libmpv');
    await p.setProperty('wid', '-1');
    // The texture takes the shape of the video; the widget fits it.
    await p.setProperty('panscan', '0');
    await p.setProperty('keepaspect', 'yes');
  }

  /// In its own window mpv fits the picture, not the widget.
  Future<void> _fitWindow(BoxFit fit) async {
    final p = _player.platform;
    if (_windowFit == fit || _disposed || p is! mk.NativePlayer) return;
    _windowFit = fit;
    try {
      await p.setProperty('panscan', fit == BoxFit.cover ? '1' : '0');
      await p.setProperty('keepaspect', fit == BoxFit.fill ? 'no' : 'yes');
    } catch (e) {
      debugPrint('pa_player: video fit failed: $e');
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    // The window goes before libmpv, which ends some seconds later.
    final window = _window.value;
    if (window != null) {
      await showInTexture();
      await window.close();
    }
    if (_disposed) return;
    _disposed = true;
    _live.remove(this);
    PlaybackActivity.forget(this);
    _probe?.cancel();
    _sizer.dispose();
    _statsTimer?.cancel();
    _bufferTimer?.cancel();
    _release?.cancel();
    for (final s in _subs) {
      await s.cancel();
    }
    await _player.dispose();
    _gone.complete();
    unawaited(_levels?.stop());
    unawaited(_copies.clear());
    // MUS-009: the device goes back to the others.
    unawaited(_exclusiveStep.then((_) => _device.give()));
    // BUG-001: hand the freed libmpv memory back to the system on Linux.
    NativeHeap.afterPlayerDisposed();
    // _state is left to GC: widgets may still detach listeners after this.
  }
}

/// Channel `app.kinolune/engine`, method `shutdown` (ADR-0068): the Android
/// host destroys a Flutter engine that outlived its activity only after the
/// libmpv players in it are gone; a player left running would call back
/// into the dead isolate and crash the process. A computer asks before it
/// quits (BUG-253), with the same end if a film is still on. An engine that
/// can hand its film to libmpv ends with them ([disposeToo]).
class EngineShutdown {
  EngineShutdown._();

  static const channelName = 'app.kinolune/engine';
  static bool _listening = false;

  /// Disposes the engines that are not [MediaKitEngine]s (PLAY-APL-014). By
  /// the time it returns, before its future is done, none of them may make a
  /// [MediaKitEngine] any more.
  static Future<void> Function()? disposeToo;

  /// Every film ends. Together: one that hangs does not keep the others.
  @visibleForTesting
  static Future<void> disposeAll() =>
      Future.wait([?disposeToo?.call(), MediaKitEngine.disposeAll()]);

  static void ensureListening() {
    if (_listening || kIsWeb || Platform.isIOS) return;
    if (Platform.environment.containsKey('FLUTTER_TEST')) return;
    _listening = true;
    if (!Platform.isAndroid) {
      onExit(disposeAll);
      return;
    }
    const MethodChannel(channelName).setMethodCallHandler((call) async {
      if (call.method != 'shutdown') return null;
      debugPrint(
        'engine: shutdown, disposing ${MediaKitEngine._live.length} players',
      );
      await MediaKitEngine.disposeAll();
      return null;
    });
  }

  /// Runs [dispose] before the app quits. One that hangs, on a dead network
  /// folder say, does not keep the app open longer than [limit].
  @visibleForTesting
  static AppLifecycleListener onExit(
    Future<void> Function() dispose, {
    Duration limit = const Duration(seconds: 3),
  }) => AppLifecycleListener(
    onExitRequested: () async {
      try {
        await dispose().timeout(limit);
      } catch (e) {
        debugPrint('engine: players at the exit: $e');
      }
      return AppExitResponse.exit;
    },
  );
}

/// Flags of one track in mpv's `track-list`.
@immutable
class _TrackFlags {
  const _TrackFlags({
    this.isDefault = false,
    this.forced = false,
    this.hearingImpaired = false,
    this.visualImpaired = false,
    this.commentary = false,
    this.external = false,
    this.channels,
    this.sourceId,
  });

  final bool isDefault;
  final bool forced;
  final bool hearingImpaired;
  final bool visualImpaired;

  /// mpv 0.38+: the container's commentary flag.
  final bool commentary;

  /// A file beside the video that mpv found itself.
  final bool external;
  final int? channels;

  /// The container's id of the stream (`src-id`: the PID in MPEG-TS).
  final int? sourceId;

  /// `track-list` as mpv prints it (a JSON array), by `<type>:<id>`.
  static Map<String, _TrackFlags> parse(String json) {
    final list = jsonDecode(json);
    if (list is! List) return const {};
    return {
      for (final t in list)
        if (t is Map && t['type'] is String && t['id'] != null)
          '${t['type']}:${t['id']}': _TrackFlags(
            isDefault: t['default'] == true,
            forced: t['forced'] == true,
            hearingImpaired: t['hearing-impaired'] == true,
            visualImpaired: t['visual-impaired'] == true,
            commentary: t['commentary'] == true,
            external: t['external'] == true,
            channels: switch (t['demux-channel-count']) {
              final int n when n > 0 => n,
              _ => null,
            },
            sourceId: switch (t['src-id']) {
              final int n => n,
              _ => null,
            },
          ),
    };
  }

  @override
  bool operator ==(Object other) =>
      other is _TrackFlags &&
      other.isDefault == isDefault &&
      other.forced == forced &&
      other.hearingImpaired == hearingImpaired &&
      other.visualImpaired == visualImpaired &&
      other.commentary == commentary &&
      other.external == external &&
      other.channels == channels &&
      other.sourceId == sourceId;

  @override
  int get hashCode => Object.hash(
    isDefault,
    forced,
    hearingImpaired,
    visualImpaired,
    commentary,
    external,
    channels,
    sourceId,
  );
}
