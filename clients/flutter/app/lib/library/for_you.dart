// SPDX-License-Identifier: MPL-2.0
//
// «Для вас сейчас» in the app (DSN-018, docs/design/recommendations.md):
// the switch of each profile, the row Home shows and when it may change.
// The core counts and keeps everything, on this device only.
//
// The row never moves under the hand. While it is on the screen its order
// stays; a card may only leave, and the next one comes to the end. A new
// row is taken when nobody sees it: Home is behind another page, or the
// row is outside of the screen ([mayChange]).

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../integration/library.dart';
import '../services/preferences.dart';
import 'watch_recorder.dart';

/// What [ForYouController.dismiss] took away, for «Отменить».
class ForYouDismissed {
  const ForYouDismissed._(this.item, this.index, this._before, this._session);

  final LibraryItem item;

  /// Where the card stood.
  final int index;
  final ForYouRow _before;
  final int _session;
}

class ForYouController extends ChangeNotifier {
  ForYouController(
    this._library, {
    required this.preferences,
    required this.profile,
    required this.language,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  /// Null: the library cannot (a demo, an old core). There is no row then.
  final LibraryForYou? _library;
  final Preferences preferences;

  /// `syncId` of the active profile.
  final String Function() profile;
  final String Function() language;
  final DateTime Function() _clock;

  static const cards = 12;

  bool get available => _library != null;

  /// «Учитывать мои просмотры» of the active profile. On by default.
  final ValueNotifier<bool> enabled = ValueNotifier(true);

  ForYouRow get row => _row;
  ForYouRow _row = const ForYouRow();

  /// Counted, but not shown yet: somebody looks at the old one.
  ForYouRow? _fresh;

  /// Asked before the row changes; [sameHeight]: nothing below it would
  /// move. Null: Home is not there, nobody sees it.
  bool Function({required bool sameHeight})? mayChange;

  /// Another profile, or switched off: what was asked before is not for the
  /// one who looks now.
  int _session = 0;

  /// A mark or a clearing: a row counted before it is wrong.
  int _marks = 0;
  bool _stale = true;
  bool _counting = false, _again = false, _disposed = false;

  /// The part of the day, the day and the language [_row] is for.
  (int, int, String)? _moment;
  DateTime? _countedAt;

  /// Seen today already, by the day of the viewer.
  final _seen = <String>{};
  int _seenDay = 0;

  /// Calls that switch the core go one after another.
  Future<void> _switching = Future.value();

  static String preferenceOf(String profile) =>
      Preferences.profileRecommendations(profile);

  /// On start and after every change of the profile: the core records and
  /// answers nothing until then.
  Future<void> load() async {
    _drop();
    final session = _session;
    final own = await preferences.read(preferenceOf(profile()));
    // One switch for everybody before DSN-018.
    final on =
        (own ?? await preferences.read(Preferences.recommendationsEnabled)) !=
        'false';
    if (_disposed || session != _session) return;
    enabled.value = on;
    await _switch();
    unawaited(refresh());
  }

  /// The profile is about to change: its row goes first.
  void leave() => _drop();

  Future<void> setEnabled(bool on) async {
    if (!on) _drop();
    enabled.value = on;
    await preferences.write(preferenceOf(profile()), '$on');
    await _switch();
    if (on) unawaited(refresh());
  }

  Future<void> _switch() => _switching = _switching.then((_) async {
    try {
      await _library?.setRecommendations(enabled: enabled.value);
    } catch (e) {
      _log(e);
    }
  });

  void _drop() {
    _session++;
    _marks++;
    _stale = true;
    _fresh = null;
    _seen.clear();
    _show(const ForYouRow());
  }

  void _show(ForYouRow row) {
    if (_disposed || (row.items.isEmpty && _row.items.isEmpty)) return;
    _row = row;
    notifyListeners();
  }

  /// For a player.
  WatchRecorder recorder() => WatchRecorder(
    _library,
    allowed: () => enabled.value,
    onRecorded: () {
      _stale = true;
      unawaited(refresh());
    },
    clock: _clock,
  );

  // ------------------------------------------------------------- the row

  /// 05:00 begins a day, as in the core (`DayPart`, `viewer_day`).
  (int, int, String) _now() {
    final now = _clock();
    final part = switch (now.hour) {
      >= 5 && < 12 => 0,
      >= 12 && < 18 => 1,
      >= 18 && < 22 => 2,
      _ => 3,
    };
    return (_day(now), part, language());
  }

  static int _day(DateTime now) {
    final d = now.subtract(const Duration(hours: 5));
    return DateTime.utc(d.year, d.month, d.day).millisecondsSinceEpoch ~/
        Duration.millisecondsPerDay;
  }

  /// Home is in front (again).
  void opened() {
    if (_stale || _moment != _now()) {
      unawaited(refresh());
    } else {
      settle();
    }
  }

  /// Home is behind another page: the time to change what stood still.
  void closed() {
    settle();
    if (_stale) unawaited(refresh());
  }

  /// The library changed: the row is counted anew when Home is next opened
  /// or left.
  void changed() => _stale = true;

  /// Counts the row; it is shown when it may change.
  Future<void> refresh() async {
    final library = _library;
    if (library == null || !enabled.value || _disposed) return;
    _again = true;
    if (_counting) return;
    _counting = true;
    try {
      while (_again && enabled.value && !_disposed) {
        _again = false;
        _stale = false;
        final (marks, moment, at) = (_marks, _now(), _clock());
        final row = await library.forYou(
          language: moment.$3,
          limit: cards,
          at: at,
        );
        if (marks != _marks) {
          _again = true;
          continue;
        }
        _moment = moment;
        _countedAt = at;
        _fresh = row;
        settle();
      }
    } catch (e) {
      // Tried again when Home opens.
      _stale = true;
      _log(e);
    } finally {
      _counting = false;
    }
  }

  /// Shows what waits, if it may.
  void settle() {
    final fresh = _fresh;
    if (fresh == null || _disposed) return;
    final sameHeight =
        fresh.items.isEmpty == _row.items.isEmpty &&
        fresh.reason == _row.reason;
    if (!(mayChange?.call(sameHeight: sameHeight) ?? true)) return;
    _fresh = null;
    _show(fresh);
  }

  /// Takes out the cards that are no longer to be offered: [gone] says so
  /// of a title and of when the row was counted.
  Future<void> prune(
    Future<bool> Function(LibraryItem item, DateTime counted) gone,
  ) async {
    final (session, counted) = (_session, _countedAt);
    if (counted == null) return;
    final out = <String>{};
    for (final i in _row.items) {
      try {
        if (await gone(i.item, counted)) out.add(i.item.id);
      } catch (e) {
        _log(e);
      }
    }
    if (out.isEmpty || session != _session) return;
    _show(_without(out));
  }

  ForYouRow _without(Set<String> ids) => ForYouRow(
    reason: _row.reason,
    items: [
      for (final i in _row.items)
        if (!ids.contains(i.item.id)) i,
    ],
  );

  /// «Не интересно», with [similar] «Меньше похожего». The card goes at
  /// once; null when nothing happened.
  Future<ForYouDismissed?> dismiss(
    LibraryItem item, {
    bool similar = false,
  }) async {
    final library = _library;
    final (before, session) = (_row, _session);
    final index = before.items.indexWhere((i) => i.item.id == item.id);
    if (library == null || index < 0) return null;
    try {
      if (!await library.notInterested(item.id, similar: similar)) return null;
    } catch (e) {
      _log(e);
      return null;
    }
    if (session != _session) return null;
    final marks = ++_marks;
    _stale = true;
    _fresh = null;
    _show(_without({item.id}));
    unawaited(_fill(library, marks));
    return ForYouDismissed._(item, index, before, session);
  }

  /// The next title takes the free place at the end.
  Future<void> _fill(LibraryForYou library, int marks) async {
    try {
      final next = await library.forYou(
        language: language(),
        limit: cards,
        at: _clock(),
      );
      if (marks != _marks) return;
      final here = {for (final i in _row.items) i.item.id};
      _show(
        ForYouRow(
          reason: _row.reason,
          items: [
            ..._row.items,
            ...next.items.where((i) => !here.contains(i.item.id)),
          ].take(cards).toList(),
        ),
      );
    } catch (e) {
      _log(e);
    }
  }

  /// «Отменить»: the row is again what it was.
  Future<void> undo(ForYouDismissed d) async {
    if (d._session != _session) return;
    try {
      await _library?.interestedAgain(d.item.id);
    } catch (e) {
      _log(e);
      return;
    }
    if (d._session != _session) return;
    _marks++;
    _show(d._before);
  }

  /// These cards were on the screen long enough to be seen; the core hears
  /// of each once a day.
  Future<void> seen(Iterable<String> ids) async {
    final day = _day(_clock());
    if (day != _seenDay) _seen.clear();
    _seenDay = day;
    final fresh = ids.where(_seen.add).toList();
    if (fresh.isEmpty || !enabled.value) return;
    try {
      await _library?.forYouShown(fresh, at: _clock());
    } catch (e) {
      _log(e);
    }
  }

  // ------------------------------------------------------------ settings

  Future<RecommendationsState> state() async =>
      await _library?.recommendationsState() ?? const RecommendationsState();

  /// «Вернуть все».
  Future<void> showAll() async {
    await _library?.interestedAgainAll();
    _marks++;
    _stale = true;
    unawaited(refresh());
  }

  /// «Очистить историю подборок».
  Future<void> clear() async {
    await _library?.clearRecommendations();
    _drop();
    unawaited(refresh());
  }

  // Only the kind of the error: never a title.
  static void _log(Object e) => debugPrint('For you: ${e.runtimeType}');

  @override
  void dispose() {
    _disposed = true;
    enabled.dispose();
    super.dispose();
  }
}
