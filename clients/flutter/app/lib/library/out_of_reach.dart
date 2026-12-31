// SPDX-License-Identifier: MPL-2.0
//
// UI-085: titles that cannot be played now, because the only server or disk
// that has them does not answer, or no longer lets us in (BUG-517). Their cards lose the colour and come back
// to life by themselves; the page of a film says which server is off. One
// lookup for the whole app, kept up to date while anything shows it: what
// is down comes from the monitor (NET-024), what it means from the library.
//
// A short break shows nothing: a source counts as off after
// [outOfReachAfter]. What answers again counts at once. A downloaded copy
// needs no server.

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../sources/availability.dart';

/// How long a source is silent before its titles lose their colour.
const outOfReachAfter = Duration(seconds: 10);

class OutOfReach extends ChangeNotifier
    implements ValueListenable<Set<String>> {
  OutOfReach({
    required this.availability,
    required this.unreachable,
    required this.changes,
    this.downloaded,
    this.isDownloaded,
    this.downloads,
    this.after = outOfReachAfter,
  });

  final AvailabilityService availability;

  /// The titles that only the given sources have.
  final Future<Set<String>> Function(Set<String> down) unreachable;

  /// The library changed: a copy came or went.
  final Stream<void> Function() changes;

  /// Fires when a download ends or is deleted.
  final Listenable? downloaded;
  final bool Function(String id)? isDownloaded;

  /// Ids of what is downloaded: what [unreachable] says is asked again when
  /// they change (a show with an episode here is not out of reach).
  final Set<String> Function()? downloads;
  Set<String> _here = const {};
  final Duration after;

  Set<String> _off = const {};
  Set<String> _value = const {};
  Set<String> _down = const {};
  Set<String> _refused = const {};

  /// Silent, not long enough yet; each waits on its own.
  final _waiting = <String, Timer>{};
  StreamSubscription<void>? _sub;
  bool _running = false;
  bool _disposed = false;
  int _round = 0;

  /// Ids of the titles that cannot be played now.
  @override
  Set<String> get value => _value;

  bool contains(String id) => _value.contains(id);

  /// The sources that are off now.
  Set<String> get down => _down;

  @override
  void addListener(VoidCallback listener) {
    super.addListener(listener);
    if (_running || _disposed) return;
    _running = true;
    availability.addListener(_look);
    _here = downloads?.call() ?? const {};
    downloaded?.addListener(_onDownloads);
    _sub = changes().listen((_) => unawaited(_ask()), onError: (Object _) {});
    // The card that listens is being built now.
    scheduleMicrotask(_look);
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (!hasListeners) _stop();
  }

  void _stop() {
    if (!_running) return;
    _running = false;
    availability.removeListener(_look);
    downloaded?.removeListener(_onDownloads);
    unawaited(_sub?.cancel());
    _sub = null;
    for (final t in _waiting.values) {
      t.cancel();
    }
    _waiting.clear();
  }

  static bool _silent(TargetAvailability t) => switch (t.status) {
    Availability.unavailable || Availability.noAccess => true,
    // Without a network a folder of this device still plays.
    Availability.noNetwork => t.kind != 'local', // l10n-ignore
    _ => false,
  };

  void _look() {
    if (!_running) return;
    final silent = {
      for (final t in availability.targets)
        if (t.sourceId case final id? when _silent(t)) id,
    };
    _waiting.removeWhere((id, timer) {
      if (silent.contains(id)) return false;
      timer.cancel();
      return true;
    });
    for (final id in silent) {
      if (_down.contains(id) || _waiting.containsKey(id)) continue;
      _waiting[id] = Timer(after, () {
        _waiting.remove(id);
        _setDown({..._down, id});
        _refused = _refusedNow();
      });
    }
    _setDown(_down.intersection(silent));
    // Off or refusing us: the titles are the same, the words are not.
    final refused = _refusedNow();
    if (setEquals(refused, _refused)) return;
    _refused = refused;
    if (_value.isNotEmpty) notifyListeners();
  }

  Set<String> _refusedNow() => {
    for (final t in availability.targets)
      if (t.sourceId case final id?
          when t.status == Availability.noAccess && _down.contains(id))
        id,
  };

  void _setDown(Set<String> down) {
    if (setEquals(down, _down)) return;
    _down = down;
    unawaited(_ask());
  }

  Future<void> _ask() async {
    final round = ++_round;
    var off = const <String>{};
    if (_down.isNotEmpty) {
      try {
        off = await unreachable(_down);
      } catch (e) {
        debugPrint('Titles out of reach not read: $e');
        return;
      }
    }
    // The answer to an older question.
    if (_disposed || round != _round) return;
    _off = off;
    _publish();
  }

  void _onDownloads() {
    _publish();
    final here = downloads?.call() ?? const <String>{};
    if (setEquals(here, _here)) return;
    _here = here;
    if (_down.isNotEmpty) unawaited(_ask());
  }

  void _publish() {
    if (_disposed) return;
    final here = isDownloaded;
    final next = here == null
        ? _off
        : {
            for (final id in _off)
              if (!here(id)) id,
          };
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
