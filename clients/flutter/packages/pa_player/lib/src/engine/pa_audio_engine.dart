// SPDX-License-Identifier: MPL-2.0
//
// The own music engine (`pa-audio` of the Rust core, MUS-008) as a
// PlayerEngine (MUS-011): music only, no rate, no video.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../play_request.dart';
import '../system/pcm_output.dart';
import 'audio_profile.dart';
import 'playback_activity.dart';
import 'playback_error.dart';
import 'player_engine.dart';

/// The engine in the Rust core; the app passes `NativeMusicEngine` of
/// `pa_core` (this package does not depend on the core).
abstract interface class MusicCore {
  /// Commands and the status are those of `pa-frb`'s `music_engine.rs`.
  void command(Map<String, Object?> command);
  Map<String, Object?> status();
  PcmSource retainOutput();
  void dispose();
}

typedef MusicCoreFactory = MusicCore Function({
  required int sampleRate,
  required int channels,
});

/// Why the engine cannot go on, and where another one should.
typedef MusicFailure = ({PlaybackError error, int index, Duration position});

class PaAudioEngine implements PlayerEngine, PlaylistEditingEngine {
  PaAudioEngine({required MusicCoreFactory core, required PcmOutput output})
    : _newCore = core,
      _output = output {
    _output.onLost = (message) => _fail(
      PlaybackError(PlaybackErrorCode.interrupted, message),
      _state.value.playlistIndex,
      _state.value.position,
    );
  }

  static const _channels = 2;

  /// How often the state follows the engine while it plays.
  static const pollInterval = Duration(milliseconds: 250);

  final MusicCoreFactory _newCore;
  final PcmOutput _output;
  final ValueNotifier<EngineState> _state = ValueNotifier(const EngineState());

  MusicCore? _core;
  Future<MusicCore>? _starting;
  Timer? _poll;
  int _length = 0;
  QueueRepeat _repeat = QueueRepeat.off;
  AudioProfile _profile = const AudioProfile();
  bool _disposed = false;

  /// Counts [open] calls: an earlier one that is still starting gives way.
  int _opened = 0;

  /// A command was sent: the state is read again even while paused.
  bool _unread = false;

  MusicFailure? _failure;

  /// Set once the engine cannot play on; cleared by [open], [jump].
  MusicFailure? get failure => _failure;

  /// Called when [failure] is set.
  VoidCallback? onFailure;

  @override
  ValueListenable<EngineState> get state => _state;

  void _emit(EngineState s) {
    if (_disposed) return;
    _state.value = s;
    PlaybackActivity.report(this, playing: s.playing);
  }

  Future<MusicCore> _ensure() => _starting ??= _start();

  Future<MusicCore> _start() async {
    final rate = await _output.sampleRate();
    if (_disposed) throw StateError('disposed');
    final core = _newCore(sampleRate: rate, channels: _channels);
    try {
      await _output.attach(
        core.retainOutput(),
        sampleRate: rate,
        channels: _channels,
      );
    } catch (_) {
      core.dispose();
      rethrow;
    }
    if (_disposed) {
      core.dispose();
      await _output.detach();
      throw StateError('disposed');
    }
    _core = core;
    _sendSettings();
    _send({'cmd': 'repeat', 'mode': _repeat.name});
    _send({'cmd': 'volume', 'volume': _gain(_state.value.volume)});
    await _output.setEqualizer(_profile.equalizer);
    return core;
  }

  /// The gain of a volume of 0..100: cubic, as in mpv, so a change of the
  /// engine does not change the loudness.
  static double _gain(double volume) {
    final v = (volume / 100).clamp(0.0, 1.0);
    return v * v * v;
  }

  /// Before the first [open] the values wait for [_start].
  void _send(Map<String, Object?> command) {
    final core = _core;
    if (core == null) return;
    try {
      core.command(command);
    } on StateError catch (e) {
      // The core has stopped: the other engine does what was asked.
      final s = _state.value;
      _fail(
        PlaybackError(PlaybackErrorCode.interrupted, e.message),
        s.playlistIndex,
        s.position,
      );
      return;
    }
    _unread = true;
    _follow();
  }

  void _sendSettings() => _send({
    'cmd': 'settings',
    'replay_gain': switch (_profile.replayGain) {
      ReplayGainMode.off => 'off',
      ReplayGainMode.track || ReplayGainMode.auto => 'track',
      ReplayGainMode.album => 'album',
    },
    'preamp_db': _profile.preampDb,
    'fallback_db': _profile.fallbackDb,
    'clip_protection': _profile.preventClipping,
  });

  /// Reads the engine now and then for as long as something changes.
  void _follow() {
    if (_disposed || _core == null) return;
    if (_state.value.playing || _unread) {
      _poll ??= Timer.periodic(pollInterval, (_) => _read());
    } else {
      _poll?.cancel();
      _poll = null;
    }
  }

  void _read() {
    final core = _core;
    if (core == null || _disposed) return;
    final s = core.status();
    final was = _state.value;
    if (s['stopped'] == true) {
      _fail(
        const PlaybackError(PlaybackErrorCode.interrupted, 'the core stopped'),
        was.playlistIndex,
        was.position,
      );
      return;
    }
    if (s['pending'] == true) {
      // It describes what was before the last command.
      if (was.playing && !was.buffering) _emit(was.copyWith(buffering: true));
      return;
    }
    _unread = false;
    final index = s['index'] as int? ?? was.playlistIndex;
    final position = _ms(s['position_ms']);
    if (s['ended'] == true) {
      if (s['failed'] case {
        'index': final int failed,
        'message': final String message,
      }) {
        _fail(
          PlaybackError(PlaybackErrorCode.openFailed, message),
          failed,
          // It broke off in the middle, or never began: the first one keeps
          // the place it was asked to start at.
          failed == s['index']
              ? position
              : s['index'] == null
              ? was.position
              : Duration.zero,
        );
        return;
      }
      if (!was.completed && _length > 0) {
        _emit(
          was.copyWith(
            playlistIndex: index,
            position: was.duration,
            playing: false,
            buffering: false,
            completed: true,
          ),
        );
        unawaited(_quiet());
      }
    } else if (s['index'] != null) {
      _emit(
        was.copyWith(
          playlistIndex: index,
          position: position,
          duration: _ms(s['duration_ms']),
          buffering: was.playing && s['buffering'] == true,
        ),
      );
    }
    _follow();
  }

  static Duration _ms(Object? value) =>
      Duration(milliseconds: value is int ? value : 0);

  void _fail(PlaybackError error, int index, Duration position) {
    if (_disposed || _failure != null) return;
    _failure = (error: error, index: index, position: position);
    _poll?.cancel();
    _poll = null;
    onFailure?.call();
  }

  /// Stops the output; it may be gone already.
  Future<void> _quiet() async {
    try {
      await _output.stop();
    } catch (e) {
      debugPrint('pa_player: the music output did not stop: $e');
    }
  }

  /// Throws if the engine or its output cannot start.
  @override
  Future<void> open(
    List<String> uris, {
    int index = 0,
    Duration start = Duration.zero,
    bool play = true,
    bool autoLoadSubtitles = true,
  }) async {
    final opened = ++_opened;
    _failure = null;
    _length = uris.length;
    _emit(
      _state.value.copyWith(
        playlistIndex: index,
        position: start,
        duration: Duration.zero,
        playing: play,
        buffering: play,
        completed: false,
        clearError: true,
      ),
    );
    await _ensure();
    if (opened != _opened || _disposed) return;
    _send({
      'cmd': 'open',
      'uris': uris,
      'index': index,
      'position_ms': start.inMilliseconds,
    });
    // Paused or resumed while it was starting.
    final playing = _state.value.playing;
    _send({'cmd': 'pause', 'paused': !playing});
    if (playing) await _output.start();
  }

  @override
  Future<void> play() async {
    final s = _state.value;
    _emit(s.copyWith(playing: true, completed: false));
    if (_core == null) return;
    // From the end it starts the last track again.
    if (s.completed) _go(s.playlistIndex);
    try {
      await _output.start();
    } catch (e) {
      _fail(
        PlaybackError(PlaybackErrorCode.interrupted, '$e'),
        s.playlistIndex,
        s.completed ? Duration.zero : s.position,
      );
      return;
    }
    // Paused again meanwhile.
    if (_state.value.playing) _send({'cmd': 'pause', 'paused': false});
  }

  @override
  Future<void> pause() async {
    _emit(_state.value.copyWith(playing: false, buffering: false));
    if (_core == null) return;
    _send({'cmd': 'pause', 'paused': true});
    await _quiet();
  }

  @override
  Future<void> seek(Duration position) async {
    final to = position.isNegative ? Duration.zero : position;
    _emit(_state.value.copyWith(position: to, completed: false));
    _send({'cmd': 'seek', 'position_ms': to.inMilliseconds});
  }

  void _go(int index) {
    _failure = null;
    _emit(
      _state.value.copyWith(
        playlistIndex: index,
        position: Duration.zero,
        completed: false,
      ),
    );
    _send({'cmd': 'jump', 'index': index});
  }

  /// Plays entry [index], as libmpv does, also when paused.
  @override
  Future<void> jump(int index) async {
    _go(index);
    if (!_state.value.playing) await play();
  }

  @override
  Future<void> setRepeat(QueueRepeat mode) async {
    _repeat = mode;
    _send({'cmd': 'repeat', 'mode': mode.name});
  }

  @override
  Future<void> setAudioProfile(AudioProfile profile) async {
    final equalizer = profile.equalizer != _profile.equalizer;
    _profile = profile;
    _sendSettings();
    if (equalizer && _core != null) {
      await _output.setEqualizer(profile.equalizer);
    }
  }

  @override
  Future<void> setVolume(double volume) async {
    _emit(_state.value.copyWith(volume: volume));
    _send({'cmd': 'volume', 'volume': _gain(volume)});
  }

  /// Only 1: another rate is libmpv's (`MusicEngineSwitch`).
  @override
  Future<void> setRate(double rate) async {
    if (rate != 1) throw UnsupportedError('the music engine has one rate');
  }

  // -- queue editing ----------------------------------------------------------

  @override
  Future<void> insertAt(int index, String uri) async {
    _length++;
    final at = _state.value.playlistIndex;
    if (index <= at) _emit(_state.value.copyWith(playlistIndex: at + 1));
    _send({'cmd': 'insert', 'index': index, 'uri': uri});
  }

  @override
  Future<void> removeAt(int index) async {
    _length--;
    final at = _state.value.playlistIndex;
    if (index < at) _emit(_state.value.copyWith(playlistIndex: at - 1));
    _send({'cmd': 'remove', 'index': index});
  }

  @override
  Future<void> move(int from, int to) async {
    final at = _state.value.playlistIndex;
    final next = switch (at) {
      _ when at == from => to,
      _ when from < at && to >= at => at - 1,
      _ when from > at && to <= at => at + 1,
      _ => at,
    };
    if (next != at) _emit(_state.value.copyWith(playlistIndex: next));
    _send({'cmd': 'move', 'from': from, 'to': to});
  }

  // -- not for music ----------------------------------------------------------

  @override
  Future<void> setAudioTrack(MediaTrack track) async {}

  @override
  Future<void> setSubtitleTrack(MediaTrack track) async {}

  @override
  Future<void> addExternalSubtitle(String uri, {String? title}) async {}

  @override
  Future<void> addSubtitle(
    ExternalSubtitle subtitle, {
    bool select = false,
  }) async {}

  @override
  Future<void> setSubtitleDelay(Duration delay) async {}

  @override
  Widget buildVideo(BuildContext context, {BoxFit fit = BoxFit.contain}) =>
      const SizedBox.shrink();

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _poll?.cancel();
    _output.onLost = null;
    PlaybackActivity.forget(this);
    final core = _core;
    _core = null;
    if (core != null) {
      core.command({'cmd': 'pause', 'paused': true});
      core.dispose();
    }
    try {
      await _output.detach();
    } catch (e) {
      debugPrint('pa_player: the music output did not close: $e');
    }
    _state.dispose();
  }
}
