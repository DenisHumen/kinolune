// SPDX-License-Identifier: MPL-2.0
import 'dart:async';

import 'package:flutter/foundation.dart';

import '../engine/audio_profile.dart';
import '../engine/dsd_output.dart';
import '../engine/media_kit_engine.dart';
import '../engine/playback_error.dart';
import '../engine/player_engine.dart';
import '../engine/source_check.dart';
import '../play_request.dart';
import '../system/loudness.dart';
import '../system/media_session.dart';
import '../system/music_session.dart';
import 'audio_format.dart';
import 'music_queue.dart';

/// App-wide music player. The whole queue is handed to libmpv as a playlist
/// so track changes are gapless (`gapless-audio=yes`, `prefetch-playlist`);
/// loudness follows [audioProfile] (ReplayGain, MUS-002).
///
/// MUS-003: Play Next / Add to Queue, reordering and removing edit the
/// engine's playlist in place ([PlaylistEditingEngine]) so the playing
/// track goes on; [snapshot] / [restore] keep the queue across restarts;
/// [pauseForVideo] makes music global state that a video interrupts.
///
/// PLAY-AND-008: once something plays, the player is in the system media
/// session ([mediaSession], default [SystemMediaSession.instance]): the
/// notification, the lock screen and headset buttons control it, and it
/// keeps playing in the background.
class MusicPlayerController extends ChangeNotifier {
  MusicPlayerController({
    PlayerEngineFactory? engineFactory,
    MusicQueue? queue,
    AudioProfile audioProfile = const AudioProfile(),
    SystemMediaSession? mediaSession,
    this.loudness,
  }) : _factory = engineFactory ?? MediaKitEngine.create,
       queue = queue ?? MusicQueue(),
       _profile = audioProfile {
    _session = MusicSessionBinding(
      this,
      mediaSession ?? SystemMediaSession.instance,
    );
    loudness?.addListener(_onLoudness);
  }

  /// How loud the person set the app; null: as loud as the track.
  final PlayerLoudness? loudness;

  void _onLoudness() => unawaited(_engine?.setVolume(_volume));

  late final MusicSessionBinding _session;

  final PlayerEngineFactory _factory;
  final MusicQueue queue;
  PlayerEngine? _engine;
  bool _disposed = false;
  AudioProfile _profile;
  AudioProfile? _applied;

  /// The engine has the current queue: false after [restore] and [stop]
  /// until something plays.
  bool _loaded = false;

  /// Where a restored (not yet loaded) track resumes.
  Duration _pendingStart = Duration.zero;

  /// Engine edits in flight: its playlist index lags behind the queue.
  int _editing = 0;

  /// Loads in flight ([_whileLoading]): the engine still reports the index
  /// of the playlist it had (BUG-235).
  int _loading = 0;

  /// That index, until the engine reports another one: the new index may
  /// come after [PlayerEngine.open] or [PlayerEngine.jump] has finished
  /// (BUG-444). More than one after quick presses of "next": every track
  /// left on the way.
  final Set<int> _staleIndexes = {};
  PlayRequest? _lastRecorded;
  PlayRequest? _restored;
  bool _interrupted = false;

  /// The current track is the one [restore] put back, not a new play.
  bool get continued =>
      _restored != null && identical(queue.current, _restored);

  /// The user's audio settings ([ReplayGainMode.auto] unresolved).
  AudioProfile get audioProfile => _profile;

  /// What the engine gets: [audioProfile] with `auto` resolved against the
  /// current play order (album in order → album gain, else track gain).
  AudioProfile get effectiveAudioProfile =>
      _profile.resolveFor(queue.ordered, shuffled: queue.shuffle);

  /// Changes the audio settings; applies to the playing track.
  Future<void> setAudioProfile(AudioProfile profile) async {
    _profile = profile;
    await _applyProfile();
    notifyListeners();
  }

  Future<void> _applyProfile() async {
    final e = _engine;
    if (e == null) return;
    final p = effectiveAudioProfile;
    if (p == _applied) return;
    _applied = p;
    await e.setAudioProfile(p);
  }

  /// Restart the track instead of going back when past this point.
  static const restartThreshold = Duration(seconds: 3);

  PlayerEngine get _e {
    final e = _engine;
    if (e != null) return e;
    final created = _factory(video: false);
    created.state.addListener(_onEngine);
    // Untouched at 100: what goes to the output stays bit for bit.
    if (_volume != 100) unawaited(created.setVolume(_volume));
    return _engine = created;
  }

  EngineState get _s => _engine?.state.value ?? const EngineState();

  PlayRequest? get current => queue.current;
  bool get playing =>
      _waits || (_loaded && (_s.playing || (_asking && !_pausedByHand)));
  bool get buffering => _waits || _asking || (_loaded && _s.buffering);
  Duration get position => !_loaded
      ? _pendingStart
      : _asking
      ? _placeOf(queue.current)
      : _s.position;
  Duration get duration {
    final d = _loaded ? _s.duration : Duration.zero;
    if (d > Duration.zero) return d;
    final known = current?.durationMs;
    return known == null ? Duration.zero : Duration(milliseconds: known);
  }

  bool get shuffle => queue.shuffle;
  QueueRepeat get repeat => queue.repeat;
  bool get hasQueue => !queue.isEmpty;

  /// What the queue was started from ("Up next from: …").
  QueueSource? get source => queue.source;

  /// Recently played tracks, most recent first.
  List<PlayRequest> get recent => queue.recent;

  /// The stream format of the playing track (MUS-005): what the library
  /// read from the file, with the codec the engine decodes where the
  /// library has none. Null when nothing is known.
  AudioFormat? get audioFormat {
    // libmpv decodes the WAV file that was made of it.
    if (dsdStream case final dsd?) {
      return AudioFormat(codec: 'dsd', sampleRateHz: dsd.dsdRateHz);
    }
    final codec = _loaded ? engineCodec(_s.audioTrack?.codec) : null;
    final live = codec == null ? null : AudioFormat(codec: codec);
    return current?.audioFormat?.orElse(live) ?? live;
  }

  /// How the playing DSD file goes out (MUS-010); null for other music.
  DsdStream? get dsdStream => switch (_engine) {
    final DsdEngine e when _loaded => e.dsdStream,
    _ => null,
  };

  /// The samples reach the output device unchanged: the engine says so
  /// ([BitPerfectEngine]) and nothing here alters them (ReplayGain, ducking
  /// for another app). A shared output is never bit-perfect.
  bool get bitPerfect {
    final e = _engine;
    if (!_loaded || e is! BitPerfectEngine || _ducked) return false;
    // ReplayGain leaves DoP alone; PCM made of DSD is no longer the file.
    if (dsdStream case final dsd?) {
      return dsd.dop && (e as BitPerfectEngine).bitPerfect;
    }
    if (effectiveAudioProfile.replayGain != ReplayGainMode.off) return false;
    final f = audioFormat;
    if (f != null && !f.isLossless) return false; // MP3: nothing to keep
    final output = e as BitPerfectEngine;
    return output.bitPerfect && (f?.bitDepth ?? 0) <= output.exactBits;
  }

  /// «FLAC · 24/96 · bit-perfect» for the playing track; null if unknown.
  String? get formatLine =>
      audioFormatLine(audioFormat, bitPerfect: bitPerfect, dsd: dsdStream);

  /// Music was playing when a video started ([pauseForVideo]): the app
  /// offers to resume it when the video closes.
  bool get interruptedByVideo => _interrupted;

  void _onEngine() {
    final s = _s;
    if (_loading == 0 &&
        (!_staleIndexes.contains(s.playlistIndex) ||
            s.playlistIndex == queue.position)) {
      _staleIndexes.clear();
    }
    if (_loaded && _editing == 0 && _loading == 0 && _staleIndexes.isEmpty) {
      if (s.playlistIndex == queue.position) _listen(s);
      final moved =
          s.playlistIndex != queue.position &&
          s.playlistIndex >= 0 &&
          s.playlistIndex < queue.length;
      final failed = s.error != null && !identical(s.error, _told);
      if (moved || s.completed || failed) {
        if (!_asking && _brokeOff) unawaited(_askLost());
        if (moved && !_asking) {
          queue.moveTo(s.playlistIndex);
          _startOf = null;
          // An error that stays in the state is of the track left behind.
          _told = s.error;
          _listen(s);
        }
      }
    }
    _noteCurrent();
    if (_disposed) return;
    _watchSlow();
    notifyListeners();
  }

  // -- a lost connection (BUG-803) -------------------------------------------

  /// How the source of a track is asked whether it is there.
  @visibleForTesting
  static Future<SourceAnswer> Function(String uri) ask = (uri) =>
      askSource(uri, end: true);
  static const _askEvery = Duration(seconds: 5);

  /// Longer than this nobody expects the music to start by itself.
  static const _waitFor = Duration(minutes: 10);

  /// A track that says nothing for so long may have no source.
  static const _silence = Duration(seconds: 15);

  /// A track may end this much before its stated length.
  static const _short = Duration(seconds: 5);

  /// The track [_heard] is about, and where it was heard last; null: not yet.
  PlayRequest? _heardOf;
  Duration? _heard;
  Duration _heardLength = Duration.zero;

  /// What the engine said of the place when the track became the current one:
  /// it may still be that of the track before.
  Duration? _leftAt;
  Timer? _silent;

  /// The engine went on, and the source of the current track is asked why.
  bool _asking = false;

  /// The source was there: it is the file that broke off.
  PlayRequest? _answered;

  /// The error of the engine that was looked at already.
  PlaybackError? _told;

  /// Where a track was asked to start: its place until it is heard.
  PlayRequest? _startOf;
  Duration _startAt = Duration.zero;

  /// The track that broke off while its source was there, and where: opened
  /// anew once at a place.
  PlayRequest? _reopenedOf;
  Duration _reopenedAt = Duration.zero;

  Duration _placeOf(PlayRequest? t) =>
      (identical(t, _heardOf) ? _heard : null) ??
      (identical(t, _startOf) ? _startAt : Duration.zero);

  /// The network took the music away: the current track waits for it.
  bool get waitsForSource => _waits;

  /// The track has been waiting for the network long enough to say so.
  bool get slow => _waits || _slow;
  bool _slow = false;
  Timer? _slowTimer;
  static const _slowAfter = Duration(seconds: 2);

  void _watchSlow() {
    if (!_waits && buffering && playing && _fromNetwork(queue.current)) {
      _slowTimer ??= Timer(_slowAfter, () {
        _slow = true;
        notifyListeners();
      });
      return;
    }
    _slowTimer?.cancel();
    _slowTimer = null;
    _slow = false;
  }

  bool _waits = false;
  bool _pausedByHand = false;
  Timer? _again;
  Duration _waited = Duration.zero;

  void _listen(EngineState s) {
    final t = queue.current;
    if (!identical(t, _heardOf)) {
      _heardOf = t;
      _heard = null;
      _heardLength = Duration.zero;
      _leftAt = s.position;
      _silent?.cancel();
      if (_fromNetwork(t)) _silent = Timer(_silence, _onSilence);
    }
    if (_heard == null && s.position == _leftAt) return;
    if (s.duration <= Duration.zero) return;
    _silent?.cancel();
    // A drop to the start is the next track, whose number is not here yet.
    final before = _heard;
    if (before != null &&
        s.position < const Duration(seconds: 1) &&
        before - s.position > _short) {
      return;
    }
    _heard = s.position;
    _heardLength = s.duration;
  }

  void _onSilence() {
    if (!_loaded || _asking || _heard != null || !_s.playing) return;
    if (_fromNetwork(queue.current)) unawaited(_askLost());
  }

  static bool _fromNetwork(PlayRequest? t) =>
      t?.uri.startsWith('http') ?? false;

  /// The engine left the current track, and it was not at its end.
  bool get _brokeOff {
    final t = queue.current;
    if (!_fromNetwork(t) || identical(t, _answered) || _pausedByHand) {
      return false;
    }
    final heard = identical(t, _heardOf) ? _heard : null;
    return heard == null || _heardLength - heard > _short;
  }

  /// The engine skips what it cannot open: without a network it ran through
  /// the whole queue. Until the source has answered the queue stands still.
  Future<void> _askLost() async {
    final t = queue.current!;
    _asking = true;
    final SourceAnswer answer;
    try {
      answer = await ask(t.uri);
    } finally {
      _asking = false;
    }
    if (_disposed || !_loaded || !identical(t, queue.current)) return;
    final heard = identical(t, _heardOf) ? _heard : null;
    if (answer != SourceAnswer.away) {
      if (_s.playlistIndex == queue.position &&
          !_s.completed &&
          (_s.error == null || identical(_s.error, _told))) {
        // Only slow: looked at again.
        _silent?.cancel();
        _silent = Timer(_silence, _onSilence);
      } else if (answer == SourceAnswer.gives &&
          heard != null &&
          !_pausedByHand &&
          _heardLength - heard > _short &&
          !(identical(t, _reopenedOf) && heard - _reopenedAt < _short)) {
        // The network was away for a moment only: the rest of the track.
        _reopenedOf = t;
        _reopenedAt = heard;
        _loaded = false;
        _pendingStart = heard;
        await _ensureLoaded();
        return notifyListeners();
      } else {
        _answered = t;
        _told = _s.error;
      }
      return _onEngine();
    }
    // As after [restore]: the engine opens the queue anew from this place.
    _pendingStart = _placeOf(t);
    _loaded = false;
    unawaited(_engine?.pause());
    _silent?.cancel();
    _heardOf = null;
    if (!_pausedByHand) {
      _waits = true;
      _waited = Duration.zero;
      _again = Timer(_askEvery, _askAgain);
    }
    _watchSlow();
    notifyListeners();
  }

  Future<void> _askAgain() async {
    final t = queue.current;
    if (!_waits || t == null) return;
    final answer = await ask(t.uri);
    if (_disposed || !_waits || !identical(t, queue.current)) return;
    if (answer != SourceAnswer.away) {
      await _ensureLoaded();
      return notifyListeners();
    }
    _waited += _askEvery;
    if (_waited >= _waitFor) {
      _stopWaiting();
      return notifyListeners();
    }
    _again = Timer(_askEvery, _askAgain);
  }

  void _stopWaiting() {
    _waits = false;
    _again?.cancel();
    _again = null;
  }

  /// Adds the current track to [recent] once it plays.
  void _noteCurrent() {
    final t = queue.current;
    if (t == null || !_loaded || identical(t, _lastRecorded)) return;
    _lastRecorded = t;
    queue.recordPlayed(t);
  }

  Future<void> _load({Duration start = Duration.zero, bool play = true}) async {
    _stopWaiting();
    _heardOf = null;
    _answered = null;
    _pausedByHand = !play;
    _loaded = true;
    _pendingStart = Duration.zero;
    _startOf = queue.current;
    _startAt = start;
    _told = _s.error;
    await _whileLoading(
      () => _e.open(
        [for (final t in queue.ordered) t.uri],
        index: queue.position,
        start: start,
        play: play,
      ),
    );
    _noteCurrent();
  }

  /// Runs [load], which hands a new queue to the engine: until the engine is
  /// there, its playlist index does not move [queue].
  Future<void> _whileLoading(Future<void> Function() load) async {
    if (_loading == 0) {
      _staleIndexes
        ..clear()
        ..add(_s.playlistIndex);
    }
    _loading++;
    try {
      await load();
    } finally {
      _loading--;
    }
    // What the engine reported meanwhile (it skipped a broken file).
    if (_loading == 0) _onEngine();
  }

  /// Opens the restored queue in the engine (first play after [restore]).
  Future<void> _ensureLoaded({bool play = true}) async {
    if (_loaded || queue.isEmpty) return;
    await _e.setRepeat(queue.repeat);
    await _applyProfile();
    await _load(start: _pendingStart, play: play);
  }

  /// Replaces the queue with [queue] and starts playing at [index].
  /// [source] names where the tracks come from ("Up next from: …").
  Future<void> play(
    List<PlayRequest> queue, {
    int index = 0,
    QueueSource? source,
  }) async {
    _interrupted = false;
    this.queue.replace(queue, index: index, source: source);
    if (this.queue.isEmpty) return;
    final first = this.queue.current!;
    await _whileLoading(() async {
      await _e.setRepeat(this.queue.repeat);
      await _applyProfile();
      await _load(start: Duration(milliseconds: first.startPositionMs));
    });
    notifyListeners();
  }

  void pause() {
    _pausedByHand = true;
    final said = _waits || _asking;
    _stopWaiting();
    _engine?.pause();
    if (said) notifyListeners();
  }

  /// Volume while another app's short sound plays over the music (audio
  /// focus "may duck", PLAY-AND-008), 0..100.
  static const duckedVolume = 20.0;
  bool _ducked = false;

  /// Plays quieter while [ducked] (audio focus).
  bool get ducked => _ducked;

  Future<void> setDucked(bool ducked) async {
    if (ducked == _ducked) return;
    _ducked = ducked;
    await _engine?.setVolume(_volume);
  }

  double _fade = 1;
  double get _volume =>
      (_ducked ? duckedVolume : 100) * _fade * ((loudness?.value ?? 100) / 100);

  /// The sleep timer fades the music out before the pause; 1 is its volume.
  Future<void> setFade(double factor) async {
    if (factor == _fade) return;
    _fade = factor;
    await _engine?.setVolume(_volume);
  }

  void resume() {
    _interrupted = false;
    _pausedByHand = false;
    if (!_loaded) {
      _ensureLoaded().then((_) => notifyListeners());
      return;
    }
    _engine?.play();
  }

  void togglePlay() => playing ? pause() : resume();

  /// A video starts: pauses the music and remembers whether it was
  /// playing ([interruptedByVideo]). Returns that.
  bool pauseForVideo() {
    _interrupted = playing;
    if (_interrupted) pause();
    notifyListeners();
    return _interrupted;
  }

  /// The video closed and the user chose to go on with the music.
  void resumeAfterVideo() {
    if (!_interrupted) return;
    resume();
    notifyListeners();
  }

  /// The user did not take the offer to resume.
  void dismissInterruption() {
    if (!_interrupted) return;
    _interrupted = false;
    notifyListeners();
  }

  Future<void> _jumpTo(int p) async {
    final from = queue.position;
    queue.moveTo(p);
    _startOf = null;
    if (_loaded) {
      // A jump plays.
      _pausedByHand = false;
      _staleIndexes.addAll([_s.playlistIndex, from]);
      await _e.jump(p);
    } else {
      _pendingStart = Duration.zero;
      await _ensureLoaded();
    }
    notifyListeners();
  }

  void next() {
    final p = queue.nextPosition();
    if (p == null) return;
    _jumpTo(p);
  }

  void previous() {
    if (position > restartThreshold) {
      seek(Duration.zero);
      return;
    }
    final p = queue.previousPosition();
    if (p == null) {
      seek(Duration.zero);
      return;
    }
    _jumpTo(p);
  }

  void seek(Duration d) {
    if (!_loaded) {
      _pendingStart = d;
      notifyListeners();
      return;
    }
    if (_heard == null) {
      _startOf = queue.current;
      _startAt = d;
    }
    _engine?.seek(d);
  }

  /// Plays the track at [position] of the play order.
  void jumpTo(int position) {
    if (position < 0 || position >= queue.length) return;
    _jumpTo(position);
  }

  // -- queue editing (MUS-003) ------------------------------------------------

  /// Runs an edit of the engine playlist: in place when the engine can,
  /// else by re-sending the playlist and continuing the current track.
  Future<void> _edit(
    Future<void> Function(PlaylistEditingEngine e) inPlace,
  ) async {
    if (!_loaded) return;
    final e = _e;
    if (e case final PlaylistEditingEngine p) {
      _editing++;
      try {
        await inPlace(p);
      } finally {
        _editing--;
      }
      return;
    }
    await _load(start: position, play: playing);
  }

  /// Play Next: [tracks] play right after the current one. With nothing
  /// queued they start playing at once.
  Future<void> playNext(List<PlayRequest> tracks) async {
    if (tracks.isEmpty) return;
    if (queue.isEmpty) return play(tracks);
    final at = queue.playNext(tracks);
    await _edit((e) async {
      for (var i = 0; i < tracks.length; i++) {
        await e.insertAt(at + i, tracks[i].uri);
      }
    });
    await _applyProfile();
    notifyListeners();
  }

  /// Add to Queue: [tracks] play after what the user already queued.
  Future<void> addToQueue(List<PlayRequest> tracks) async {
    if (tracks.isEmpty) return;
    if (queue.isEmpty) return play(tracks);
    final at = queue.addToQueue(tracks);
    await _edit((e) async {
      for (var i = 0; i < tracks.length; i++) {
        await e.insertAt(at + i, tracks[i].uri);
      }
    });
    await _applyProfile();
    notifyListeners();
  }

  /// Plays [track] now, keeping the rest of the queue after it.
  Future<void> playNow(PlayRequest track) async {
    if (queue.isEmpty) return play([track]);
    final at = queue.playNext([track]);
    await _edit((e) => e.insertAt(at, track.uri));
    await _jumpTo(at);
  }

  /// Drag to reorder: moves up-next track [from] to [to] (indices into
  /// [MusicQueue.upNextEntries]).
  Future<void> moveUpNext(int from, int to) async {
    final n = queue.length - queue.position - 1;
    if (from < 0 || from >= n || to < 0 || to >= n || from == to) return;
    final base = queue.position + 1;
    queue.moveUpNext(from, to);
    await _edit((e) => e.move(base + from, base + to));
    notifyListeners();
  }

  /// Removes up-next track [index] (index into
  /// [MusicQueue.upNextEntries]).
  Future<void> removeUpNext(int index) async {
    final at = queue.position + 1 + index;
    if (index < 0 || at >= queue.length) return;
    queue.removeUpNext(index);
    await _edit((e) => e.removeAt(at));
    await _applyProfile();
    notifyListeners();
  }

  /// "Clear queue": removes every track after the current one.
  Future<void> clearUpNext() async {
    final from = queue.position + 1;
    final n = queue.length - from;
    if (n <= 0) return;
    queue.clearUpNext();
    await _edit((e) async {
      for (var i = n - 1; i >= 0; i--) {
        await e.removeAt(from + i);
      }
    });
    await _applyProfile();
    notifyListeners();
  }

  /// The user closed the mini player (BUG-071): the music stops and the
  /// queue is emptied, as when nothing has been played yet.
  Future<void> close() => stop();

  /// Stops and empties the queue (e.g. another profile became active).
  Future<void> stop() async {
    _interrupted = false;
    _stopWaiting();
    _silent?.cancel();
    if (_loaded) await _engine?.pause();
    _loaded = false;
    _pendingStart = Duration.zero;
    _lastRecorded = null;
    queue.clear();
    queue.clearRecent();
    notifyListeners();
  }

  Future<void> setShuffle(bool on) async {
    if (on == queue.shuffle) return;
    queue.setShuffle(on);
    if (_loaded && _engine != null && !queue.isEmpty) {
      await _whileLoading(() async {
        await _applyProfile();
        // Re-send the playlist in the new order, continuing the current track.
        await _load(start: position, play: playing);
      });
    } else {
      await _applyProfile();
    }
    notifyListeners();
  }

  Future<void> toggleShuffle() => setShuffle(!queue.shuffle);

  Future<void> cycleRepeat() async {
    final m = queue.cycleRepeat();
    await _engine?.setRepeat(m);
    notifyListeners();
  }

  Future<void> setRepeat(QueueRepeat m) async {
    queue.setRepeat(m);
    await _engine?.setRepeat(m);
    notifyListeners();
  }

  // -- persistence (MUS-003) --------------------------------------------------

  /// The queue and the playhead as JSON, for [restore] after a restart.
  Map<String, Object?> snapshot() => {
    ...queue.toJson(),
    'positionMs': position.inMilliseconds,
  };

  /// Puts back a [snapshot] without playing: the current track waits,
  /// paused at its saved position, until the user presses play. [resolve]
  /// may update or drop tracks (see [MusicQueue.restore]). Returns
  /// `false` for unreadable data.
  Future<bool> restore(
    Map<String, Object?> snapshot, {
    PlayRequest? Function(PlayRequest)? resolve,
  }) async {
    if (!queue.restore(snapshot, resolve: resolve)) return false;
    _restored = queue.current;
    _stopWaiting();
    _silent?.cancel();
    // First on its own: the engine tells of its pause with the index of the
    // queue it had, and would move the one put back (BUG-454).
    final plays = _loaded;
    _loaded = false;
    if (plays) await _engine?.pause();
    _interrupted = false;
    final ms = snapshot['positionMs'];
    // The saved playhead belongs to the saved current track, which
    // [resolve] may have dropped, or given another id.
    final tracks = snapshot['tracks'] as List;
    final at = snapshot['position'];
    var saved = at is int && at >= 0 && at < tracks.length
        ? musicRequestFromJson(tracks[at])
        : null;
    if (saved != null && resolve != null) saved = resolve(saved);
    final cur = queue.current;
    final same =
        saved != null &&
        cur != null &&
        (saved.itemId ?? saved.uri) == (cur.itemId ?? cur.uri);
    _pendingStart = ms is int && ms > 0 && same
        ? Duration(milliseconds: ms)
        : Duration.zero;
    // The restored current track is already the top of [recent].
    _lastRecorded = queue.current;
    await _engine?.setRepeat(queue.repeat);
    notifyListeners();
    return true;
  }

  /// A [PlayRequest.artworkLater] of the queue may say more now.
  void artworkFound() {
    if (!_disposed && hasQueue) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _stopWaiting();
    _slowTimer?.cancel();
    _silent?.cancel();
    loudness?.removeListener(_onLoudness);
    _session.dispose();
    _engine?.state.removeListener(_onEngine);
    _engine?.dispose();
    super.dispose();
  }
}
