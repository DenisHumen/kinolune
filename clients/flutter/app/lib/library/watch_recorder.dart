// SPDX-License-Identifier: MPL-2.0
//
// What the players tell «Для вас сейчас» (DSN-018,
// docs/design/recommendations.md §3): when a title started and how far it
// came. It goes to the journal of this device only, through calls of its
// own: the saved progress also hears of «mark as watched» and of other
// devices, and that is not watching. The core decides what is recorded
// (never personal media) and what was an accident.

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../integration/library.dart';

/// One player: its reports ([report], as often as it likes), then [close];
/// what it says after that (its screen goes a moment later) is not a new
/// play.
/// Another item (Up Next) ends the one before it. Nothing here can stop a
/// film: an error is logged without saying what was playing.
class WatchRecorder {
  WatchRecorder(
    this._library, {
    required this.allowed,
    this.onRecorded,
    DateTime Function()? clock,
    this.idle = const Duration(seconds: 5),
  }) : _clock = clock ?? DateTime.now;

  /// Null: the library keeps no journal.
  final LibraryForYou? _library;

  /// «Учитывать мои просмотры» is on, and the profile this player belongs to
  /// is the active one: a film on the TV may go on under another one.
  final bool Function() allowed;

  /// A play ended and may have changed the row.
  final VoidCallback? onRecorded;
  final DateTime Function() _clock;

  /// Without a report for so long the player is paused: the journal is told
  /// where, and loses nothing if the power goes.
  final Duration idle;

  _Play? _play;

  /// Not to be recorded, to its end: what a profile watched with the switch
  /// off does not begin in the middle, nor in the journal of the next one.
  String? _refused;
  Timer? _pause;
  bool _closed = false;

  /// The calls go one after another: the number of a play comes from its
  /// first, and it ends before the next one begins.
  Future<void> _calls = Future.value();

  /// [itemId] starts at [positionMs]. Only a player that tells nothing
  /// until its end (Media3) needs it; the first [report] says the same.
  void begin(String itemId, int positionMs) {
    if (_closed || _play?.itemId == itemId || _refused == itemId) return;
    leave();
    final library = _library;
    if (library == null) return;
    if (!allowed()) {
      _refused = itemId;
      return;
    }
    _play = _Play(library, _add, itemId, positionMs, _clock());
  }

  void report(String itemId, int positionMs, int durationMs) {
    begin(itemId, positionMs);
    final play = _play;
    if (play == null) return;
    play.report(positionMs, durationMs, _clock());
    _pause?.cancel();
    _pause = Timer(idle, () => play.report(positionMs, durationMs, _clock()));
  }

  /// The player closed. Completes when the journal has it (tests).
  Future<void> close() {
    _closed = true;
    return leave();
  }

  /// What played is over; the player goes on with something else.
  Future<void> leave() async {
    _pause?.cancel();
    _pause = null;
    final play = _play;
    _play = null;
    _refused = null;
    if (play != null && await play.end()) onRecorded?.call();
  }

  Future<void> _add(Future<void> Function() call) =>
      _calls = _calls.then((_) => call()).catchError((Object e) {
        // Only the kind of the error: a log never says what somebody watches.
        debugPrint('Watch journal: ${e.runtimeType}');
      });
}

class _Play {
  _Play(this._library, this._add, this.itemId, int positionMs, DateTime at) {
    _add(() async {
      _id = await _library.watchBegin(itemId, _ms(positionMs), at: at);
    });
  }

  /// A wait longer than this was a pause: a player tells every second.
  static const _paused = Duration(minutes: 2);

  final LibraryForYou _library;
  final Future<void> Function(Future<void> Function() call) _add;
  final String itemId;

  /// Null: it is not recorded (any more).
  int? _id;
  ({int position, int duration, DateTime at})? _last;

  static Duration _ms(int v) => Duration(milliseconds: v);

  void report(int position, int duration, DateTime at) {
    final last = _last;
    if (last != null && at.difference(last.at) > _paused) {
      // A jump forward after a long pause is a jump, not hours of watching.
      final before = at.subtract(const Duration(seconds: 1));
      _tell(last.position, last.duration, before);
    }
    _last = (position: position, duration: duration, at: at);
    _tell(position, duration, at);
  }

  void _tell(int position, int duration, DateTime at) => _add(() async {
    final id = _id;
    if (id == null) return;
    final on = await _library.watchReport(
      id,
      _ms(position),
      _ms(duration),
      at: at,
    );
    if (!on) _id = null;
  });

  /// True when there was something to record.
  Future<bool> end() async {
    var recorded = false;
    await _add(() async {
      final (id, last) = (_id, _last);
      if (id == null) return;
      recorded = true;
      // Closed before it played: nothing was watched.
      await _library.watchEnd(
        id,
        _ms(last?.position ?? 0),
        _ms(last?.duration ?? 0),
        at: last?.at,
      );
    });
    return recorded;
  }
}
