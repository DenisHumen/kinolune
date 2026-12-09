// SPDX-License-Identifier: MPL-2.0
//
// Ids of the fully watched movies and shows (UI-068): every poster of a
// grid or a row (Home, sections, search, collections) asks here whether
// its title is watched, so the card can be muted without each screen
// loading watch states itself. A show counts once all its episodes are
// watched (the core's `watched` filter of LIB-009).

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../integration/library.dart';
import 'library_queries.dart';

/// Watched movies and shows by id, now and after every library change.
/// The queries start with the first listener (the first card on screen)
/// and run until [dispose].
class WatchedTitles extends ChangeNotifier
    implements ValueListenable<Set<String>> {
  WatchedTitles(this._badges);

  final Stream<Map<String, ItemBadge>> Function(ItemKind kind) _badges;

  final _subs = <StreamSubscription<Map<String, ItemBadge>>>[];
  Set<String> _movies = const {};
  Set<String> _shows = const {};
  Set<String> _value = const {};
  bool _started = false;
  bool _disposed = false;

  @override
  Set<String> get value => _value;

  /// Whether the movie or show [id] is fully watched.
  bool contains(String id) => _value.contains(id);

  @override
  void addListener(VoidCallback listener) {
    super.addListener(listener);
    _start();
  }

  void _start() {
    if (_started || _disposed) return;
    _started = true;
    Set<String> watched(Map<String, ItemBadge> b) => {
      for (final e in b.entries)
        if (e.value.state == WatchState.watched) e.key,
    };
    _subs
      ..add(
        _badges(ItemKind.movie).listen(
          (b) => _set(movies: watched(b)),
          onError: (Object _) {},
        ),
      )
      ..add(
        _badges(ItemKind.show).listen(
          (b) => _set(shows: watched(b)),
          onError: (Object _) {},
        ),
      );
  }

  void _set({Set<String>? movies, Set<String>? shows}) {
    if (_disposed) return;
    _movies = movies ?? _movies;
    _shows = shows ?? _shows;
    final next = {..._movies, ..._shows};
    if (setEquals(next, _value)) return;
    _value = next;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    _subs.clear();
    super.dispose();
  }
}
