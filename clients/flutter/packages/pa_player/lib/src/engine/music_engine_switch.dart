// SPDX-License-Identifier: MPL-2.0
//
// The music player on the own engine with libmpv behind it (MUS-011): one of
// them exists at a time.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../music/audio_format.dart';
import '../play_request.dart';
import 'audio_profile.dart';
import 'dsd_output.dart';
import 'pa_audio_engine.dart';
import 'player_engine.dart';

/// Plays with the own engine while [own] is true, and with the present one
/// ([fallback], libmpv) otherwise and wherever the own engine is no match:
///
/// - the exclusive, bit-perfect output (MUS-009, [AudioProfile.exclusive]);
/// - a rate other than 1;
/// - a track the own engine cannot open or read, or an output that does not
///   start: libmpv goes on at the same place, until the next [open].
///
/// A change of any of these moves the queue over at the same position.
class MusicEngineSwitch
    implements
        PlayerEngine,
        PlaylistEditingEngine,
        BitPerfectEngine,
        DsdEngine {
  MusicEngineSwitch({
    required ValueListenable<bool> own,
    required PaAudioEngine Function() ownEngine,
    required PlayerEngine Function() fallback,
  }) : _own = own,
       _newOwn = ownEngine,
       _newFallback = fallback {
    _own.addListener(_reconsider);
  }

  final ValueListenable<bool> _own;
  final PaAudioEngine Function() _newOwn;
  final PlayerEngine Function() _newFallback;
  final ValueNotifier<EngineState> _state = ValueNotifier(const EngineState());

  PlayerEngine? _engine;
  VoidCallback? _unlisten;
  List<String> _uris = const [];
  QueueRepeat _repeat = QueueRepeat.off;
  AudioProfile _profile = const AudioProfile();
  double _volume = 100;
  double _rate = 1;
  bool _disposed = false;

  /// The own engine failed on this queue.
  bool _failed = false;

  /// The entry a fresh engine was opened at, until it reports one itself.
  int? _awaited;

  /// Whether the own engine plays now.
  @visibleForTesting
  bool get playsOwn => _engine is PaAudioEngine;

  bool get _wantsOwn =>
      _own.value && !_failed && !_profile.exclusive && _rate == 1;

  @override
  ValueListenable<EngineState> get state => _state;

  late Future<void> _last = Future.value();

  /// One call after the other: a move to the other engine is several steps.
  Future<void> _run(Future<void> Function() step) {
    final done = _last.then<void>((_) async {
      if (!_disposed) await step();
    });
    _last = done.then<void>((_) {}, onError: (_) {});
    return done;
  }

  void _mirror() {
    final e = _engine;
    if (e == null || _disposed) return;
    var s = e.state.value;
    if (_awaited case final at?) {
      // A fresh engine says 0 until it has the playlist.
      if (s.playlistIndex == 0 && at != 0) {
        s = s.copyWith(playlistIndex: at);
      } else {
        _awaited = null;
      }
    }
    _state.value = s;
  }

  /// Opens the queue in the engine that should play it.
  Future<void> _load({
    required int index,
    required Duration start,
    required bool play,
  }) async {
    final own = _wantsOwn;
    final present = _engine;
    final fresh = present == null || playsOwn != own;
    if (fresh) await _drop();
    final engine = fresh ? (own ? _makeOwn() : _newFallback()) : present;
    _engine = engine;
    try {
      if (fresh) {
        await engine.setRepeat(_repeat);
        await engine.setAudioProfile(_profile);
        if (_volume != 100) await engine.setVolume(_volume);
        if (_rate != 1) await engine.setRate(_rate);
      }
      final opening = engine.open(
        [..._uris],
        index: index,
        start: start,
        play: play,
      );
      if (fresh) {
        _awaited = index;
        engine.state.addListener(_mirror);
        _unlisten = () => engine.state.removeListener(_mirror);
        _mirror();
      }
      await opening;
    } catch (e) {
      if (!own) rethrow;
      debugPrint('pa_player: the own music engine did not start: $e');
      _failed = true;
      await _load(index: index, start: start, play: play);
    }
  }

  PaAudioEngine _makeOwn() {
    final engine = _newOwn();
    engine.onFailure = () => _giveUp(engine);
    return engine;
  }

  /// The present engine goes, quietly and before the next one starts.
  Future<void> _drop() async {
    _unlisten?.call();
    _unlisten = null;
    final old = _engine;
    _engine = null;
    if (old == null) return;
    // One that cannot pause has to go all the same.
    for (final step in [old.pause, old.dispose]) {
      try {
        await step();
      } catch (e) {
        debugPrint('pa_player: a music engine did not close: $e');
      }
    }
  }

  void _giveUp(PaAudioEngine engine) {
    unawaited(
      _run(() async {
        final failure = engine.failure;
        // Another track or queue was picked meanwhile.
        if (failure == null || !identical(_engine, engine)) return;
        debugPrint('pa_player: music goes on in libmpv: ${failure.error}');
        _failed = true;
        await _load(
          index: failure.index,
          start: failure.position,
          play: _state.value.playing,
        );
      }).catchError(_report),
    );
  }

  /// The setting, the output or the rate changed: maybe the other engine is
  /// due.
  void _reconsider() => unawaited(_run(_moveIfDue).catchError(_report));

  static void _report(Object e) =>
      debugPrint('pa_player: the music engine was not changed: $e');

  /// Whether the other engine took over (it has every setting then).
  Future<bool> _moveIfDue() async {
    if (_engine == null || _uris.isEmpty || playsOwn == _wantsOwn) return false;
    final s = _state.value;
    await _load(
      index: s.playlistIndex,
      // After the end the last track starts over.
      start: s.completed ? Duration.zero : s.position,
      play: s.playing,
    );
    return true;
  }

  @override
  Future<void> open(
    List<String> uris, {
    int index = 0,
    Duration start = Duration.zero,
    bool play = true,
    bool autoLoadSubtitles = true,
  }) => _run(() {
    _uris = [...uris];
    _failed = false;
    return _load(index: index, start: start, play: play);
  });

  Future<void> _tell(Future<void> Function(PlayerEngine e) call) =>
      _run(() async {
        final e = _engine;
        if (e != null) await call(e);
      });

  @override
  Future<void> play() => _tell((e) => e.play());

  @override
  Future<void> pause() => _tell((e) => e.pause());

  @override
  Future<void> seek(Duration position) => _tell((e) => e.seek(position));

  @override
  Future<void> jump(int index) => _tell((e) => e.jump(index));

  @override
  Future<void> setRepeat(QueueRepeat mode) {
    _repeat = mode;
    return _tell((e) => e.setRepeat(mode));
  }

  @override
  Future<void> setVolume(double volume) {
    _volume = volume;
    // Before the first queue nobody else says it.
    if (_engine == null) _state.value = _state.value.copyWith(volume: volume);
    return _tell((e) => e.setVolume(volume));
  }

  @override
  Future<void> setAudioProfile(AudioProfile profile) => _run(() async {
    _profile = profile;
    if (await _moveIfDue()) return;
    await _engine?.setAudioProfile(profile);
  });

  @override
  Future<void> setRate(double rate) => _run(() async {
    _rate = rate;
    if (_engine == null) _state.value = _state.value.copyWith(rate: rate);
    if (await _moveIfDue()) return;
    await _engine?.setRate(rate);
  });

  // -- queue editing ----------------------------------------------------------

  Future<void> _edit(
    void Function(List<String> uris) change,
    Future<void> Function(PlaylistEditingEngine e) inPlace,
  ) => _run(() async {
    change(_uris);
    if (_engine case final PlaylistEditingEngine e) await inPlace(e);
  });

  @override
  Future<void> insertAt(int index, String uri) =>
      _edit((l) => l.insert(index, uri), (e) => e.insertAt(index, uri));

  @override
  Future<void> removeAt(int index) =>
      _edit((l) => l.removeAt(index), (e) => e.removeAt(index));

  @override
  Future<void> move(int from, int to) =>
      _edit((l) => l.insert(to, l.removeAt(from)), (e) => e.move(from, to));

  // -- bit-perfect (MUS-009): only libmpv's exclusive output is ---------------

  @override
  bool get bitPerfect => switch (_engine) {
    final BitPerfectEngine e => e.bitPerfect,
    _ => false,
  };

  @override
  int get exactBits => switch (_engine) {
    final BitPerfectEngine e => e.exactBits,
    _ => 0,
  };

  @override
  DsdStream? get dsdStream => switch (_engine) {
    final DsdEngine e => e.dsdStream,
    _ => null,
  };

  // -- not for music ----------------------------------------------------------

  @override
  Future<void> setAudioTrack(MediaTrack track) =>
      _tell((e) => e.setAudioTrack(track));

  @override
  Future<void> setSubtitleTrack(MediaTrack track) =>
      _tell((e) => e.setSubtitleTrack(track));

  @override
  Future<void> addExternalSubtitle(String uri, {String? title}) =>
      _tell((e) => e.addExternalSubtitle(uri, title: title));

  @override
  Future<void> addSubtitle(ExternalSubtitle subtitle, {bool select = false}) =>
      _tell((e) => e.addSubtitle(subtitle, select: select));

  @override
  Future<void> setSubtitleDelay(Duration delay) =>
      _tell((e) => e.setSubtitleDelay(delay));

  @override
  Widget buildVideo(BuildContext context, {BoxFit fit = BoxFit.contain}) =>
      const SizedBox.shrink();

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _own.removeListener(_reconsider);
    await _last;
    await _drop();
    _state.dispose();
  }
}
