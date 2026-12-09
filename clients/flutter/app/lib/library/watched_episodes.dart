// SPDX-License-Identifier: MPL-2.0
//
// Watched state of the episode cards outside the Show page (search,
// UI-068): one shared lookup for all cards on screen instead of a query
// per card, read again after every library change, so an episode marked
// watched (or unwatched, or played to the end) while the results are
// shown gets its muted look at once.

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../integration/library.dart';
import '../widgets/watched_art.dart' show WatchArt, watchArtOf;

/// Whether the episodes on screen are watched (the LIB-011 thresholds of
/// [watchArtOf]), kept up to date while a card listens.
class WatchedEpisodes {
  WatchedEpisodes(this._progress, this._changes);

  final Future<Progress?> Function(String id) _progress;

  /// The library's change signal; listened to only while a card is shown.
  final Stream<void> Function() _changes;

  final _entries = <String, _Entry>{};
  final _pending = <String>{};
  StreamSubscription<void>? _sub;
  bool _scheduled = false;
  bool _disposed = false;

  /// Whether the change signal is listened to now (a card is shown).
  @visibleForTesting
  bool get running => _sub != null;

  /// The watched state of episode [id]; call [release] with the same id
  /// when the card goes away.
  ValueListenable<bool> watch(String id) {
    final e = _entries.putIfAbsent(id, () {
      _pending.add(id);
      _schedule();
      return _Entry();
    });
    e.refs++;
    if (!_disposed) {
      _sub ??= _changes().listen((_) {
        _pending.addAll(_entries.keys);
        _schedule();
      }, onError: (Object _) {});
    }
    return e.value;
  }

  /// Stops following episode [id] for one card.
  void release(String id) {
    final e = _entries[id];
    if (e == null) return;
    if (--e.refs > 0) return;
    _entries.remove(id);
    _pending.remove(id);
    e.value.dispose();
    if (_entries.isEmpty) _stop();
  }

  void _schedule() {
    if (_scheduled || _disposed) return;
    _scheduled = true;
    scheduleMicrotask(() {
      _scheduled = false;
      unawaited(_refresh());
    });
  }

  // One round for every card waiting: the lookups run side by side.
  Future<void> _refresh() async {
    if (_disposed || _pending.isEmpty) return;
    final ids = _pending.toList();
    _pending.clear();
    await Future.wait([
      for (final id in ids)
        _progress(id).then((p) {
          final e = _entries[id];
          if (_disposed || e == null) return;
          e.value.value = watchArtOf(p) == WatchArt.watched;
        }, onError: (Object _) {}),
    ]);
  }

  void _stop() {
    unawaited(_sub?.cancel());
    _sub = null;
  }

  void dispose() {
    _disposed = true;
    _stop();
    for (final e in _entries.values) {
      e.value.dispose();
    }
    _entries.clear();
    _pending.clear();
  }
}

class _Entry {
  final value = ValueNotifier<bool>(false);
  int refs = 0;
}
