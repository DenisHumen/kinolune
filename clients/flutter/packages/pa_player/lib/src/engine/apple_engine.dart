// SPDX-License-Identifier: MPL-2.0
//
// PLAY-APL-014: the player screen on our own Apple engine (Mac, iPhone, iPad).
// The film is drawn by the system in a view below the Flutter one
// (pa_player_apple, AppEngineHost.swift) and seen through a [VideoHole]; the
// controls, subtitles in the user's style, Now Playing and the progress stay
// what they are. What the engine cannot do goes on in the usual one, from the
// same place.

import 'dart:async';
import 'dart:convert' show jsonDecode;
import 'dart:io' show Directory, File, Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../play_request.dart';
import '../subtitles/subtitle_policy.dart' show flagsFromTitle;
import '../subtitles/subtitle_rendering.dart';
import '../system/hdr_window.dart';
import '../system/linux_passthrough.dart' show LinuxPassthrough;
import '../system/pip.dart' show SystemPipEngine;
import '../tracks/track_policy.dart' show audioFlagsFromTitle;
import '../video/osd_model.dart';
import 'audio_processing.dart';
import 'audio_profile.dart';
import 'media_kit_engine.dart'
    show EngineShutdown, MediaKitEngine, PlayerEngineUnavailable;
import 'playback_activity.dart';
import 'playback_error.dart';
import 'playback_stats.dart';
import 'player_engine.dart';

/// Our own Apple engine, and [fallback] for what it does not play: a file it
/// refuses or breaks on, a movie of several parts, HLS, and settings only
/// libmpv has (the sound shifted or processed, untouched to a receiver, ASS
/// in the user's style).
///
/// The fallback takes over inside the engine: the screen sees one film going
/// on. The next film starts with our engine again.
class AppleEngine
    implements
        PlayerEngine,
        StatsEngine,
        SubtitleRenderingEngine,
        AudioProcessingEngine,
        AudioPassthroughEngine,
        VideoTrackEngine,
        StreamLanguageEngine,
        FileFactsEngine,
        NativeVideoEngine,
        SystemPipEngine {
  AppleEngine({
    required PlayerEngineFactory fallback,
    MethodChannel channel = const MethodChannel(channelName),
  }) : _makeFallback = fallback,
       _channel = channel {
    _channel.setMethodCallHandler(_onCall);
    _all.add(this);
    EngineShutdown.disposeToo = disposeAll;
    EngineShutdown.ensureListening();
  }

  /// Engines not yet disposed.
  static final Set<AppleEngine> _all = {};

  /// Before the app quits (BUG-253): the films end while Dart still hears the
  /// native side, and none of them goes to a libmpv nobody would dispose.
  static Future<void> disposeAll() =>
      Future.wait([for (final e in _all.toList()) e.dispose()]);

  static const channelName = 'app.kinolune/apple_engine';

  /// Whether this build has the engine ([probe]).
  static ValueListenable<bool> get available => _available;
  static final ValueNotifier<bool> _available = ValueNotifier(false);

  /// Asks the native side once at the start of the app. It is not in every
  /// build (packaging/app/apple-engine.sh). Films that a former run of Dart
  /// left open (hot restart) are closed.
  static Future<bool> probe({
    MethodChannel channel = const MethodChannel(channelName),
    bool? supported,
  }) async {
    final here = supported ?? (!kIsWeb && (Platform.isMacOS || Platform.isIOS));
    if (!here) return false;
    try {
      _available.value = await channel.invokeMethod<bool>('probe') ?? false;
    } on MissingPluginException {
      _available.value = false;
    } on PlatformException catch (e) {
      debugPrint('pa_player: apple engine: $e');
      _available.value = false;
    }
    return _available.value;
  }

  /// Films on our engine, everything else and the rest of a refused film on
  /// [base], libmpv when null.
  static PlayerEngineFactory wrap([PlayerEngineFactory? base]) {
    final usual = base ?? MediaKitEngine.create;
    return ({bool video = true}) =>
        video ? AppleEngine(fallback: usual) : usual(video: video);
  }

  static final Map<int, AppleEngine> _live = {};

  static Future<Object?> _onCall(MethodCall call) async {
    if (call.method != 'event') return null;
    final args = (call.arguments as Map).cast<String, Object?>();
    _live[args['id']]?._onEvent(args);
    return null;
  }

  final PlayerEngineFactory _makeFallback;
  final MethodChannel _channel;
  final ValueNotifier<EngineState> _state = ValueNotifier(const EngineState());

  /// The native film, made with the first `open`; null once it is closed.
  Future<int?>? _native;
  int? _nativeId;

  /// The usual engine while it plays instead.
  PlayerEngine? _fallback;

  /// Counts the films: an answer about an older one is dropped.
  int _film = 0;
  String? _uri;
  bool _disposed = false;

  // What the app asked for, for whichever engine comes next.
  bool _play = false;
  double _rate = 1;
  double _volume = 100;
  QueueRepeat _repeat = QueueRepeat.off;
  bool _autoSubtitles = true;
  Duration _subtitleDelay = Duration.zero;
  Duration _audioDelay = Duration.zero;
  AudioProcessing _processing = const AudioProcessing();
  SubtitleRenderOptions _rendering = const SubtitleRenderOptions();
  String? _passthrough;
  Map<int, String> _languages = const {};
  Map<String, Object?> _facts = const {};
  Map<String, String> _extraStats = const {};
  bool _statsActive = false;
  Timer? _statsTimer;

  /// Subtitle files of this film, in order.
  final Map<String, ExternalSubtitle> _external = {};

  /// Seeks on their way: a position from before them is old.
  int _seeks = 0;

  /// The usual engine plays this film from the start ([_refusal]).
  bool _refused = false;

  /// Our engine has this film open.
  bool _loaded = false;

  /// It has told where the film is: until then its state says zero.
  bool _positioned = false;

  @override
  ValueListenable<EngineState> get state => _state;

  void _set(EngineState s) {
    if (_disposed) return;
    _state.value = s;
    // The usual engine reports for itself.
    if (_fallback == null) {
      PlaybackActivity.report(this, playing: s.playing, holding: _uri != null);
    }
  }

  // ---- open and the way to the usual engine --------------------------------

  /// Why [uris] go to the usual engine at once, or null.
  String? _refusal(List<String> uris) {
    if (uris.length != 1) return 'a playlist';
    if (_audioDelay != Duration.zero) return 'the sound is shifted';
    if (_processing != const AudioProcessing()) return 'the sound is processed';
    if (_languages.isNotEmpty) return 'a disc names its tracks';
    final uri = uris.single;
    if (uri.startsWith('/')) return null;
    final parsed = Uri.tryParse(uri);
    if (parsed == null) return null;
    if (!const {'', 'file', 'http', 'https'}.contains(parsed.scheme)) {
      return '${parsed.scheme}://';
    }
    final path = parsed.path.toLowerCase();
    if (path.endsWith('.m3u8') || path.endsWith('.mpd')) return 'a stream';
    return null;
  }

  @override
  Future<void> open(
    List<String> uris, {
    int index = 0,
    Duration start = Duration.zero,
    bool play = true,
    bool autoLoadSubtitles = true,
  }) async {
    if (_disposed || uris.isEmpty) return;
    final film = ++_film;
    _uri = uris[index.clamp(0, uris.length - 1)];
    _play = play;
    _autoSubtitles = autoLoadSubtitles;
    _external.clear();
    _seeks = 0;
    _hold = null;
    _loaded = _positioned = false;
    final refusal = _refusal(uris);
    _refused = refusal != null;
    final dropped = _refused ? null : _dropFallback();
    // Before anything is waited for: the screen sets the delays right after
    // this call, and what then goes to the usual engine must start from here,
    // not from where the film before it was.
    if (_fallback == null) {
      _surface.value = _Surface.none;
      _set(
        EngineState(
          position: start,
          buffering: true,
          rate: _rate,
          volume: _volume,
          subtitleDelay: _subtitleDelay,
          stats: _state.value.stats,
        ),
      );
    }
    if (refusal != null) {
      debugPrint('pa_player: the usual engine plays: $refusal');
      await _closeNative(releaseAudio: false);
      if (_disposed || film != _film) return;
      final engine = _fallback ?? _startFallback();
      return engine?.open(
        uris,
        index: index,
        start: start,
        play: play,
        autoLoadSubtitles: autoLoadSubtitles,
      );
    }
    await dropped;
    // A setting only the usual engine has may have come meanwhile.
    if (_disposed || film != _film || _fallback != null) return;
    try {
      await _command('open', {
        'film': film,
        'uri': _uri,
        'start_ms': start.inMilliseconds,
        'play': play,
        // The core's rules choose the engine by them.
        if (_facts.isNotEmpty) 'facts': _facts,
      });
    } on PlatformException catch (e) {
      await _giveUp(film, '$e');
    }
  }

  /// Our engine cannot go on with this film: the usual one does, from the
  /// same place, with the same tracks, speed and volume.
  Future<void> _giveUp(int film, String why) async {
    if (_disposed || film != _film || _fallback != null || _refused) return;
    final uri = _uri;
    if (uri == null) return;
    debugPrint('pa_player: the usual engine takes over: $why');
    final from = _state.value;
    final loaded = _loaded;
    // Until the usual engine has the film the screen keeps the place: a zero
    // here would be saved as the progress.
    _hold = from;
    final engine = _startFallback();
    // The sound session stays: the other engine needs it at once.
    unawaited(_closeNative(releaseAudio: false));
    if (engine == null) return;
    final ready = loaded ? _loadedState(engine) : null;
    await engine.open(
      [uri],
      start: from.completed ? Duration.zero : from.position,
      play: _play,
      // Those next to the film are in [_external] already.
      autoLoadSubtitles: _autoSubtitles && !loaded,
    );
    if (ready == null) return;
    await ready;
    if (_disposed || film != _film || _fallback != engine) return;
    // The screen has chosen already and will not do it again.
    for (final e in _external.values.toList()) {
      await engine.addSubtitle(e);
    }
    await _sameTrack(
      engine,
      from.audioTracks,
      from.audioTrack,
      (s) => s.audioTracks,
      engine.setAudioTrack,
    );
    final subtitle = from.subtitleTrack;
    if (subtitle == null || subtitle.isOff) {
      await engine.setSubtitleTrack(MediaTrack.off);
    } else {
      await _sameTrack(
        engine,
        from.subtitleTracks,
        subtitle,
        (s) => s.subtitleTracks,
        engine.setSubtitleTrack,
      );
    }
  }

  /// Chooses in [engine] the track that was [chosen]: an external one by its
  /// title, another one by its place among those of the file.
  static Future<void> _sameTrack(
    PlayerEngine engine,
    List<MediaTrack> before,
    MediaTrack? chosen,
    List<MediaTrack> Function(EngineState s) list,
    Future<void> Function(MediaTrack track) choose,
  ) async {
    if (chosen == null) return;
    MediaTrack? find() {
      final now = list(engine.state.value);
      if (chosen.external) {
        return now.where((t) => t.title == chosen.title).firstOrNull;
      }
      final i = before.where((t) => !t.external).toList().indexOf(chosen);
      return now.where((t) => !t.external).elementAtOrNull(i < 0 ? 1 << 30 : i);
    }

    final track =
        find() ??
        await _until(engine, (_) => find() != null).then((_) => find());
    if (track != null) await choose(track);
  }

  static Future<void> _loadedState(PlayerEngine engine) => _until(
    engine,
    (s) => s.duration > Duration.zero,
    limit: const Duration(seconds: 30),
  );

  /// Waits until [test] holds or [limit] is over.
  static Future<void> _until(
    PlayerEngine engine,
    bool Function(EngineState s) test, {
    Duration limit = const Duration(seconds: 3),
  }) {
    final done = Completer<void>();
    void look() {
      if (!done.isCompleted && test(engine.state.value)) done.complete();
    }

    engine.state.addListener(look);
    return done.future
        .timeout(limit, onTimeout: () {})
        .whenComplete(() => engine.state.removeListener(look));
  }

  /// The state at the moment our engine gave up, until the usual one has the
  /// film.
  EngineState? _hold;

  /// Makes the usual engine with everything the app asked for so far.
  PlayerEngine? _startFallback() {
    final PlayerEngine engine;
    try {
      engine = _makeFallback(video: true);
    } on PlayerEngineUnavailable catch (e) {
      _set(
        _state.value.copyWith(
          playing: false,
          buffering: false,
          error: PlaybackError(PlaybackErrorCode.unsupportedFormat, '$e'),
        ),
      );
      return null;
    }
    _fallback = engine;
    _statsTimer?.cancel();
    PlaybackActivity.forget(this);
    if (engine is StreamLanguageEngine) {
      (engine as StreamLanguageEngine).setStreamLanguages(_languages);
    }
    if (engine is SubtitleRenderingEngine) {
      (engine as SubtitleRenderingEngine).setSubtitleRendering(_rendering);
    }
    if (engine is AudioProcessingEngine) {
      final audio = engine as AudioProcessingEngine;
      audio.setAudioProcessing(_processing);
      if (_audioDelay != Duration.zero) audio.setAudioDelay(_audioDelay);
    }
    if (_passthrough case final codecs? when engine is AudioPassthroughEngine) {
      (engine as AudioPassthroughEngine).setAudioPassthrough(codecs);
    }
    if (engine is StatsEngine) {
      final stats = engine as StatsEngine;
      stats.setExtraStats(_extraStats);
      if (_statsActive) stats.setStatsActive(true);
    }
    if (_subtitleDelay != Duration.zero) {
      engine.setSubtitleDelay(_subtitleDelay);
    }
    if (_rate != 1) engine.setRate(_rate);
    if (_volume != 100) engine.setVolume(_volume);
    if (_repeat != QueueRepeat.off) engine.setRepeat(_repeat);
    engine.state.addListener(_mirror);
    if (engine is NativeVideoEngine) {
      (engine as NativeVideoEngine).windowUse.addListener(_mirrorWindow);
      _mirrorWindow();
    }
    _systemPip.value = false;
    _surface.value = _Surface.fallback;
    _mirror();
    return engine;
  }

  void _mirror() {
    final engine = _fallback;
    if (engine == null) return;
    var s = engine.state.value;
    if (_hold case final hold?) {
      if (s.duration > Duration.zero ||
          s.position > Duration.zero ||
          s.error != null) {
        _hold = null;
      } else {
        s = s.copyWith(
          position: hold.position,
          duration: hold.duration,
          playing: _play,
          buffering: true,
          videoWidth: hold.videoWidth,
          videoHeight: hold.videoHeight,
        );
      }
    }
    _set(s);
  }

  void _mirrorWindow() {
    final engine = _fallback;
    if (engine is NativeVideoEngine) {
      _windowUse.value = (engine as NativeVideoEngine).windowUse.value;
    }
  }

  Future<void> _dropFallback() async {
    final engine = _fallback;
    if (engine == null) return;
    _fallback = null;
    engine.state.removeListener(_mirror);
    if (engine is NativeVideoEngine) {
      (engine as NativeVideoEngine).windowUse.removeListener(_mirrorWindow);
    }
    _windowUse.value = VideoWindowUse.none;
    await engine.dispose();
  }

  // ---- the native side -----------------------------------------------------

  Future<int?> _create() async {
    final id = await _channel.invokeMethod<int>('create');
    if (id == null) return null;
    if (_disposed) {
      await _channel.invokeMethod<void>('close', {'id': id});
      return null;
    }
    _nativeId = id;
    _live[id] = this;
    // What was asked for before there was a film.
    final settings = [
      if (_rate != 1) ('setRate', {'rate': _rate}),
      if (_volume != 100) ('setVolume', {'volume': _volume}),
      if (_repeat == QueueRepeat.one) ('setRepeat', {'one': true}),
      if (_subtitleDelay != Duration.zero)
        ('setSubtitleDelay', {'delay_ms': _subtitleDelay.inMilliseconds}),
    ];
    for (final (method, args) in settings) {
      unawaited(
        _channel
            .invokeMethod<void>(method, {'id': id, ...args})
            .catchError((Object e) => debugPrint('pa_player: $method: $e')),
      );
    }
    return id;
  }

  /// Sends a command to the film. Throws [PlatformException] when the engine
  /// refuses it or there is none.
  Future<Object?> _command(
    String method, [
    Map<String, Object?> args = const {},
  ]) async {
    final int? id;
    try {
      id = await (_native ??= _create());
    } on MissingPluginException {
      _native = null;
      throw PlatformException(code: 'missing', message: 'no native engine');
    } on PlatformException {
      _native = null;
      rethrow;
    }
    if (id == null || _nativeId != id) return null;
    return _channel.invokeMethod<Object?>(method, {'id': id, ...args});
  }

  /// A command that may fail without harm to the film.
  Future<void> _try(
    String method, [
    Map<String, Object?> args = const {},
  ]) async {
    if (_native == null) return;
    try {
      await _command(method, args);
    } on PlatformException catch (e) {
      debugPrint('pa_player: apple engine, $method: $e');
    }
  }

  Future<void> _closeNative({required bool releaseAudio}) async {
    final native = _native;
    if (native == null) return;
    _native = null;
    _systemPip.value = false;
    _statsTimer?.cancel();
    try {
      final id = await native;
      if (id == null) return;
      _live.remove(id);
      if (_nativeId == id) _nativeId = null;
      await _channel.invokeMethod<void>('close', {
        'id': id,
        'release_audio': releaseAudio,
      });
    } on MissingPluginException {
      // It was never there.
    } on PlatformException catch (e) {
      debugPrint('pa_player: apple engine not closed: $e');
    }
  }

  void _onEvent(Map<String, Object?> event) {
    if (_disposed || _fallback != null || _native == null) return;
    // What was on its way when the next film was opened.
    if (event['film'] case final int film when film != _film) return;
    switch (event['type']) {
      case 'position':
        if (!_loaded) return;
        _positioned = true;
        if (_seeks > 0) return;
        _set(
          _state.value.copyWith(
            position: _ms(event['position_ms']),
            buffer: _ms(event['buffered_ms']),
          ),
        );
      case 'subtitle':
        final text = event['text'] as String?;
        _set(
          _state.value.copyWith(
            subtitleLines: [
              for (final line in (text ?? '').split('\n'))
                if (line.trim().isNotEmpty) line.trim(),
            ],
          ),
        );
      case 'opened':
        _onOpened(event);
      case 'state':
        _onState((jsonDecode(event['state']! as String) as Map).cast());
    }
  }

  static Duration _ms(Object? v) =>
      Duration(milliseconds: v is num ? v.toInt() : 0);

  void _onOpened(Map<String, Object?> event) {
    final stats = _stats(event['stats']);
    if (_untouched(stats.audioCodec)) {
      unawaited(_giveUp(_film, 'the receiver takes ${stats.audioCodec}'));
      return;
    }
    final chapters = [
      for (final c in (event['chapters'] as List? ?? const []).cast<Map>())
        PlaybackChapter(
          start: _ms(c['start_ms']),
          end: c['end_ms'] == null ? null : _ms(c['end_ms']),
          title: c['title'] as String?,
        ),
    ];
    final video = stats.videoCodec == null
        ? null
        : MediaTrack(
            id: '1',
            codec: stats.videoCodec,
            isDefault: true,
            width: stats.videoWidth,
            height: stats.videoHeight,
            fps: stats.videoFps,
          );
    _set(
      _state.value.copyWith(
        chapters: chapters,
        videoTracks: [?video],
        videoTrack: video,
        info: {
          if (stats.videoWidth != null && stats.videoHeight != null)
            'Resolution': '${stats.videoWidth}×${stats.videoHeight}',
          'Video codec': ?stats.videoCodec,
          if (stats.videoFps != null)
            'Frame rate': '${stats.videoFps!.toStringAsFixed(3)} fps',
          'Audio codec': ?stats.audioCodec,
          if (stats.audioSampleRate != null)
            'Sample rate': '${stats.audioSampleRate} Hz',
          if (stats.audioChannels != null) 'Channels': '${stats.audioChannels}',
          'Engine': stats.engine ?? 'Kinolune',
        },
      ),
    );
    _surface.value = _Surface.native;
    _systemPip.value = stats.videoCodec != null;
    if (_autoSubtitles) unawaited(_addNeighbours(_film));
    if (_statsActive) _startStats();
  }

  void _onState(Map<String, Object?> s) {
    final error = s['error'];
    if (error != null) {
      unawaited(_giveUp(_film, '$error'));
      return;
    }
    final loaded = _loaded = s['loaded'] == true;
    final playing = s['playing'] == true;
    // Also what the user did in the window of the system (PiP).
    if (loaded && playing != _state.value.playing) _play = playing;
    final audio = [
      for (final t in (s['audio_tracks'] as List? ?? const []).cast<Map>())
        _audio(t.cast()),
    ];
    final subtitles = [
      for (final t in (s['subtitle_tracks'] as List? ?? const []).cast<Map>())
        _subtitle(t.cast()),
    ];
    final subtitle = s['subtitle_track'] == null
        ? MediaTrack.off
        : subtitles.where((t) => t.id == s['subtitle_track']).firstOrNull;
    if (_rendering.overrideAssStyle && isAssSubtitle(subtitle?.codec)) {
      _set(_state.value.copyWith(subtitleTrack: subtitle));
      unawaited(_giveUp(_film, 'ASS in the style of the user'));
      return;
    }
    _set(
      _state.value.copyWith(
        position: loaded && _positioned && _seeks == 0
            ? _ms(s['position_ms'])
            : null,
        buffer: loaded ? _ms(s['buffered_ms']) : null,
        duration: loaded ? _ms(s['duration_ms']) : null,
        playing: playing,
        buffering: !loaded || s['buffering'] == true,
        completed: s['completed'] == true,
        rate: (s['rate'] as num?)?.toDouble(),
        volume: (s['volume'] as num?)?.toDouble(),
        audioTracks: audio,
        subtitleTracks: subtitles,
        audioTrack: audio.where((t) => t.id == s['audio_track']).firstOrNull,
        subtitleTrack: subtitle,
        subtitleRenderer: subtitleRendererFor(subtitle, _rendering),
        videoWidth: (s['video_width'] as num?)?.toInt(),
        videoHeight: (s['video_height'] as num?)?.toInt(),
      ),
    );
  }

  static MediaTrack _audio(Map<String, Object?> t) {
    final title = t['title'] as String?;
    final flags = audioFlagsFromTitle(title);
    return MediaTrack(
      id: '${t['id']}',
      title: title,
      language: t['language'] as String?,
      codec: t['codec'] as String?,
      channels: (t['channels'] as num?)?.toInt(),
      isDefault: t['default'] == true,
      commentary: flags.commentary,
      audioDescription: flags.audioDescription,
    );
  }

  MediaTrack _subtitle(Map<String, Object?> t) {
    final title = t['title'] as String?;
    final external = t['external'] == true;
    final file = external ? _external[title] : null;
    final flags = flagsFromTitle(title);
    return MediaTrack(
      id: '${t['id']}',
      title: title,
      language: file?.language ?? t['language'] as String?,
      codec: t['codec'] as String?,
      external: external,
      forced: file?.forced ?? (t['forced'] == true || flags.forced),
      hearingImpaired: file?.hearingImpaired ?? flags.hearingImpaired,
      isDefault: file?.isDefault ?? t['default'] == true,
      commentary: audioFlagsFromTitle(title).commentary,
    );
  }

  // ---- commands ------------------------------------------------------------

  @override
  Future<void> play() async {
    _play = true;
    await (_fallback?.play() ?? _try('play'));
  }

  @override
  Future<void> pause() async {
    _play = false;
    await (_fallback?.pause() ?? _try('pause'));
  }

  @override
  Future<void> seek(Duration position) async {
    if (_fallback case final engine?) return engine.seek(position);
    if (_native == null) return;
    final film = _film;
    _seeks++;
    _set(_state.value.copyWith(position: position, completed: false));
    await _try('seek', {'position_ms': position.inMilliseconds});
    if (film == _film && _seeks > 0) _seeks--;
  }

  @override
  Future<void> setRate(double rate) async {
    _rate = rate;
    if (_fallback case final engine?) return engine.setRate(rate);
    if (_native == null) {
      return _set(_state.value.copyWith(rate: rate));
    }
    await _orGiveUp('setRate', {'rate': rate});
  }

  @override
  Future<void> setVolume(double volume) async {
    _volume = volume;
    if (_fallback case final engine?) return engine.setVolume(volume);
    if (_native == null) {
      return _set(_state.value.copyWith(volume: volume));
    }
    await _try('setVolume', {'volume': volume});
  }

  /// A command the user asked for: what our engine refuses, the usual one
  /// does.
  Future<void> _orGiveUp(String method, Map<String, Object?> args) async {
    final film = _film;
    try {
      await _command(method, args);
    } on PlatformException catch (e) {
      if (e.code == 'unsupported') return _giveUp(film, '$method: $e');
      debugPrint('pa_player: apple engine, $method: $e');
    }
  }

  @override
  Future<void> jump(int index) async {
    // One film at a time: only the usual engine has a playlist.
    await _fallback?.jump(index);
  }

  @override
  Future<void> setRepeat(QueueRepeat mode) async {
    _repeat = mode;
    if (_fallback case final engine?) return engine.setRepeat(mode);
    await _try('setRepeat', {'one': mode != QueueRepeat.off});
  }

  @override
  Future<void> setAudioProfile(AudioProfile profile) async {
    // Gapless and ReplayGain are for music.
    await _fallback?.setAudioProfile(profile);
  }

  @override
  Future<void> setAudioTrack(MediaTrack track) async {
    if (_fallback case final engine?) return engine.setAudioTrack(track);
    final known = _state.value.audioTracks.where((t) => t == track).firstOrNull;
    if (known != null && _untouched(known.codec)) {
      _set(_state.value.copyWith(audioTrack: known));
      return _giveUp(_film, 'the receiver takes ${known.codec}');
    }
    await _orGiveUp('setAudioTrack', {'track': track.id});
  }

  @override
  Future<void> setVideoTrack(MediaTrack track) async {
    final engine = _fallback;
    if (engine is VideoTrackEngine) {
      await (engine as VideoTrackEngine).setVideoTrack(track);
    }
  }

  // ---- subtitles -----------------------------------------------------------

  @override
  Future<void> setSubtitleTrack(MediaTrack track) async {
    if (_fallback case final engine?) return engine.setSubtitleTrack(track);
    await _orGiveUp('setSubtitleTrack', {
      'track': track.isOff ? null : track.id,
    });
  }

  @override
  Future<void> addExternalSubtitle(String uri, {String? title}) => addSubtitle(
    ExternalSubtitle(uri: uri, title: title ?? _plain(uri).split('/').last),
    select: true,
  );

  static String _plain(String uri) =>
      uri.startsWith('file://') ? Uri.parse(uri).toFilePath() : uri;

  /// The formats our engine reads from a file.
  static const _subtitleFiles = {'srt', 'vtt', 'ass', 'ssa'};

  static String _extension(String uri) {
    final path = uri.contains('://') ? (Uri.tryParse(uri)?.path ?? uri) : uri;
    final name = path.split('/').last;
    final dot = name.lastIndexOf('.');
    return dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
  }

  @override
  Future<void> addSubtitle(
    ExternalSubtitle subtitle, {
    bool select = false,
  }) async {
    if (_fallback case final engine?) {
      return engine.addSubtitle(subtitle, select: select);
    }
    if (_native == null) return;
    final film = _film;
    _external[subtitle.title] = subtitle;
    final extension = _extension(subtitle.uri);
    try {
      if (extension.isNotEmpty && !_subtitleFiles.contains(extension)) {
        throw PlatformException(code: 'unsupported', message: '.$extension');
      }
      await _command('addSubtitle', {
        'uri': subtitle.uri,
        'title': subtitle.title,
        'language': subtitle.language,
        'select': select,
      });
    } on PlatformException catch (e) {
      if (e.code != 'unsupported') {
        // Not there or broken: the film plays without it, as in libmpv.
        _external.remove(subtitle.title);
        debugPrint('pa_player: subtitle ${subtitle.logName} not loaded: $e');
        return;
      }
      await _giveUp(film, 'subtitles: $e');
      final engine = _fallback;
      if (select && engine != null && film == _film) {
        await _sameTrack(
          engine,
          const [],
          MediaTrack(id: '', title: subtitle.title, external: true),
          (s) => s.subtitleTracks,
          engine.setSubtitleTrack,
        );
      }
    }
  }

  /// Subtitle files next to a local film, when the library did not name them
  /// (libmpv does the same by itself).
  Future<void> _addNeighbours(int film) async {
    final uri = _uri;
    if (uri == null || uri.startsWith('http')) return;
    try {
      final path = _plain(uri);
      final name = path.split('/').last;
      final dot = name.lastIndexOf('.');
      final base = (dot < 0 ? name : name.substring(0, dot)).toLowerCase();
      final files = await Directory(File(path).parent.path)
          .list()
          .where((f) {
            final other = f.path.split('/').last.toLowerCase();
            return f is File &&
                other.startsWith(base) &&
                _subtitleFiles.contains(_extension(f.path));
          })
          .map((f) => f.path)
          .toList();
      files.sort();
      for (final file in files) {
        if (_disposed || film != _film) return;
        await addSubtitle(
          ExternalSubtitle(uri: file, title: file.split('/').last),
        );
      }
    } on Object catch (e) {
      // A folder the app may not list.
      debugPrint('pa_player: no subtitles next to the film: $e');
    }
  }

  @override
  Future<void> setSubtitleDelay(Duration delay) async {
    _subtitleDelay = delay;
    if (_fallback case final engine?) return engine.setSubtitleDelay(delay);
    _set(_state.value.copyWith(subtitleDelay: delay));
    await _try('setSubtitleDelay', {'delay_ms': delay.inMilliseconds});
  }

  @override
  Future<void> setSubtitleRendering(SubtitleRenderOptions options) async {
    _rendering = options;
    final engine = _fallback;
    if (engine is SubtitleRenderingEngine) {
      return (engine as SubtitleRenderingEngine).setSubtitleRendering(options);
    }
    if (engine == null &&
        options.overrideAssStyle &&
        isAssSubtitle(_state.value.subtitleTrack?.codec)) {
      await _giveUp(_film, 'ASS in the style of the user');
    }
  }

  // ---- sound only libmpv can do --------------------------------------------

  @override
  Future<void> setAudioProcessing(AudioProcessing processing) async {
    if (processing == _processing) return;
    _processing = processing;
    final engine = _fallback;
    if (engine is AudioProcessingEngine) {
      return (engine as AudioProcessingEngine).setAudioProcessing(processing);
    }
    if (engine == null && processing != const AudioProcessing()) {
      await _giveUp(_film, 'the sound is processed');
    }
  }

  @override
  Future<void> setAudioDelay(Duration delay) async {
    if (delay == _audioDelay) return;
    _audioDelay = delay;
    final engine = _fallback;
    if (engine is AudioProcessingEngine) {
      return (engine as AudioProcessingEngine).setAudioDelay(delay);
    }
    if (engine == null && delay != Duration.zero) {
      await _giveUp(_film, 'the sound is shifted');
    }
  }

  /// The user wants [codec] sent to the receiver as it is (PLAY-DSK-004): on
  /// a Mac only libmpv does that. Tracks in other codecs stay here.
  bool _untouched(String? codec) =>
      LinuxPassthrough.passes(codec, _passthrough ?? '');

  @override
  Future<void> setAudioPassthrough(String codecs) async {
    _passthrough = codecs;
    final engine = _fallback;
    if (engine is AudioPassthroughEngine) {
      await (engine as AudioPassthroughEngine).setAudioPassthrough(codecs);
    }
  }

  @override
  void setStreamLanguages(Map<int, String> bySourceId) {
    _languages = bySourceId;
    final engine = _fallback;
    if (engine is StreamLanguageEngine) {
      (engine as StreamLanguageEngine).setStreamLanguages(bySourceId);
    }
  }

  @override
  void setFileFacts(Map<String, Object?> facts) => _facts = facts;

  // ---- statistics ----------------------------------------------------------

  PlaybackStats _stats(Object? json) {
    final map = (json as Map? ?? const {}).cast<String, Object?>();
    return PlaybackStats.fromJson({
      ...map,
      if (map['source'] == null && (_uri ?? '').startsWith('http'))
        'source': PlaybackSource.network.wire,
    });
  }

  @override
  Future<void> setStatsActive(bool active) async {
    _statsActive = active;
    final engine = _fallback;
    if (engine is StatsEngine) {
      return (engine as StatsEngine).setStatsActive(active);
    }
    _statsTimer?.cancel();
    if (!active) return;
    _startStats();
    await _readStats();
  }

  void _startStats() {
    _statsTimer?.cancel();
    _statsTimer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => unawaited(_readStats()),
    );
  }

  Future<void> _readStats() async {
    if (_native == null || !_loaded) return;
    final film = _film;
    try {
      final json = await _command('stats');
      if (_disposed || film != _film || _fallback != null) return;
      if (json == null) return;
      _set(
        _state.value.copyWith(playbackStats: _stats(json), stats: _extraStats),
      );
    } on PlatformException catch (e) {
      debugPrint('pa_player: apple engine, stats: $e');
    }
  }

  @override
  void setExtraStats(Map<String, String> rows) {
    _extraStats = rows;
    final engine = _fallback;
    if (engine is StatsEngine) {
      (engine as StatsEngine).setExtraStats(rows);
    } else if (_statsActive) {
      _set(_state.value.copyWith(stats: rows));
    }
  }

  // ---- picture -------------------------------------------------------------

  final ValueNotifier<_Surface> _surface = ValueNotifier(_Surface.none);
  final ValueNotifier<bool> _systemPip = ValueNotifier(false);
  final ValueNotifier<VideoWindowUse> _windowUse = ValueNotifier(
    VideoWindowUse.none,
  );
  Rect? _rect;
  BoxFit _fit = BoxFit.contain;

  @override
  ValueListenable<bool> get systemPip => _systemPip;

  /// Our engine shows HDR where it is; only the usual one needs the window.
  @override
  ValueListenable<VideoWindowUse> get windowUse => _windowUse;

  @override
  Future<bool> showInWindow(NativeVideoTarget target) async {
    final engine = _fallback;
    return engine is NativeVideoEngine &&
        await (engine as NativeVideoEngine).showInWindow(target);
  }

  @override
  Future<void> showInTexture() async {
    final engine = _fallback;
    if (engine is NativeVideoEngine) {
      await (engine as NativeVideoEngine).showInTexture();
    }
  }

  void _place(Rect rect) {
    _rect = rect;
    unawaited(
      _try('place', {
        'x': rect.left,
        'y': rect.top,
        'width': rect.width,
        'height': rect.height,
        'fit': _fit.name,
      }),
    );
  }

  @override
  Widget buildVideo(BuildContext context, {BoxFit fit = BoxFit.contain}) {
    if (fit != _fit) {
      _fit = fit;
      if (_rect case final rect?) _place(rect);
    }
    return ValueListenableBuilder<_Surface>(
      valueListenable: _surface,
      builder: (context, surface, _) => switch (surface) {
        _Surface.native => VideoHole(onPlaced: _place),
        _Surface.fallback =>
          _fallback?.buildVideo(context, fit: fit) ?? const SizedBox.expand(),
        // Black until the first picture: nothing of the app shows through.
        _Surface.none => const ColoredBox(
          color: Color(0xFF000000),
          child: SizedBox.expand(),
        ),
      },
    );
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _film++;
    _disposed = true;
    _all.remove(this);
    _statsTimer?.cancel();
    PlaybackActivity.forget(this);
    await _closeNative(releaseAudio: _fallback == null);
    await _dropFallback();
  }
}

/// What [AppleEngine.buildVideo] shows.
enum _Surface { none, native, fallback }
