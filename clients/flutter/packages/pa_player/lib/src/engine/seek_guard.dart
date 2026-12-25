// SPDX-License-Identifier: MPL-2.0
import 'player_engine.dart';

/// Which of the positions libmpv reports are to be believed.
///
/// While a seek is under way libmpv may still tell the place it started
/// from, or the target of the seek before. A step counted from there is
/// lost (BUG-354): until the seek lands, the position is the place asked for.
///
/// A seek that cannot be served (the server is gone) ends the file, and
/// `keep-open` with a video track then goes to the last frame it can show:
/// the last one buffered, or none at all, and the position becomes the
/// duration, as if the film had been watched to the end (BUG-352). Nobody
/// asked to go there, so the place stays what it was.
///
/// While another file is being opened libmpv still plays the one before it:
/// its last positions are not places in the new file.
class SeekGuard {
  /// The place asked for, while the seek there has not landed.
  Duration? _asked;

  /// The last position believed; null when any may come next.
  Duration? _last;

  /// Playback somewhere else than asked: since where, and up to where.
  Duration? _strayFrom;
  Duration _strayTo = Duration.zero;

  /// A leap nobody asked for, until it is clear whether the film plays on
  /// from there or is over.
  Duration? _leap;

  /// Files being opened now: the old one may still play.
  int _opening = 0;

  static const _beside = Duration(seconds: 1);
  static const _playsOn = Duration(seconds: 2);
  static const _leapLength = Duration(seconds: 5);

  /// Another file is to be opened at [start]; [opened] follows.
  void opening(Duration start) {
    _opening++;
    moved();
    asked(start);
  }

  /// The old file is stopped, the new one is loading.
  void opened() {
    _opening--;
    // At the start of a file any position may come next.
    if (_asked == Duration.zero) _asked = null;
  }

  /// A seek to [target].
  void asked(Duration target) {
    _asked = target;
    _strayFrom = null;
    _leap = null;
  }

  /// Another entry of the playlist plays: the seek was in the last one.
  void moved() => _asked = _last = _leap = null;

  /// libmpv reports [now] while the engine is in state [s]: the position to
  /// publish.
  Duration reported(Duration now, EngineState s) {
    final to = _asked;
    if (_opening > 0) return to ?? Duration.zero;
    final place = to ?? _last;
    if (place == null) return _at(now);
    if (s.completed && s.duration > Duration.zero) {
      final there = _isBeside(now, place) || (_end(now, s) && _end(place, s));
      return there ? _at(now) : place;
    }
    if (to != null) return _landed(now, to) ? _at(now) : to;
    // To the very beginning: another track, or the same one again.
    if (now > _beside && (now - place).abs() > _leapLength) {
      final before = _leap;
      _leap = now;
      if (before == null || now <= before) return place;
    }
    return _at(now);
  }

  Duration _at(Duration now) {
    _asked = _leap = null;
    return _last = now;
  }

  /// At [to]; or it plays on from another place, where the seek brought it
  /// or left it (a refused one, a keyframe far away).
  bool _landed(Duration now, Duration to) {
    if (_isBeside(now, to)) return true;
    final from = _strayFrom;
    if (from == null || now < _strayTo || !_isBeside(now, _strayTo)) {
      _strayFrom = now;
    }
    _strayTo = now;
    return now - _strayFrom! >= _playsOn;
  }

  static bool _isBeside(Duration a, Duration b) => (a - b).abs() <= _beside;

  static bool _end(Duration at, EngineState s) =>
      s.copyWith(position: at).nearEnd;
}
