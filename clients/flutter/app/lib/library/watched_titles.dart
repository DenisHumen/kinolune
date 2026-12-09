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

/// Watched movies and shows by id, now and after every library change.
/// One watched-only query per kind ([LibraryQueries.watchedIds]) runs while
/// a card listens: it starts with the first listener and stops with the
/// last one; the last known ids are kept, so a card shown again is right
/// at once and the next result only corrects it.
class WatchedTitles extends ChangeNotifier
    implements ValueListenable<Set<String>> {
  WatchedTitles(this._watchedIds);

  final Stream<Set<String>> Function(ItemKind kind) _watchedIds;

  final _subs = <StreamSubscription<Set<String>>>[];
  Set<String> _movies = const {};
  Set<String> _shows = const {};
  Set<String> _value = const {};
  bool _disposed = false;

  @override
  Set<String> get value => _value;

  /// Whether the movie or show [id] is fully watched.
  bool contains(String id) => _value.contains(id);

  /// Whether the queries run now (a card listens).
  @visibleForTesting
  bool get running => _subs.isNotEmpty;

  @override
  void addListener(VoidCallback listener) {
    super.addListener(listener);
    _start();
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (!hasListeners) _stop();
  }

  void _start() {
    if (_subs.isNotEmpty || _disposed) return;
    _subs
      ..add(
        _watchedIds(ItemKind.movie)
            .listen((ids) => _set(movies: ids), onError: (Object _) {}),
      )
      ..add(
        _watchedIds(ItemKind.show)
            .listen((ids) => _set(shows: ids), onError: (Object _) {}),
      );
  }

  void _stop() {
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    _subs.clear();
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
    _stop();
    super.dispose();
  }
}
