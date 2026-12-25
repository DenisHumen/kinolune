// SPDX-License-Identifier: MPL-2.0
//
// Live stats of the streams on screen (TWI-044): one shared poll of Helix
// `GET /streams?user_id=…` for every live card, channel page and player
// that shows a viewer count, instead of one request each. Up to 100 ids go
// in one request (the Helix maximum); the period is 60 s by default and
// never shorter than 30 s (Helix rate limits, ADR-0049 keeps us on the
// official API for this). The poll runs only while the app is in the
// foreground and someone listens; a failed poll (429 included: the core
// reports it as a network error) doubles the period up to 10 minutes, the
// next good one restores it.
//
// What it gives: the stream as Helix returns it (viewers, title, category,
// start) with `fetchedAt`, which versions the preview frame (TWI-043); or
// "offline" once Helix no longer lists the channel.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'twitch_backend.dart';
import 'twitch_models.dart';

/// The poll period without trouble.
const liveStatsInterval = Duration(seconds: 60);

/// Never two polls closer than this (Helix rate limits).
const liveStatsMinInterval = Duration(seconds: 30);

/// The longest period after repeated failures.
const liveStatsMaxBackoff = Duration(minutes: 10);

/// Helix `streams` takes at most this many `user_id`s.
const liveStatsBatch = 100;

/// A new subscriber without data waits this long, so everything a screen
/// shows in one go lands in one request.
const liveStatsGather = Duration(milliseconds: 300);

/// What one subscriber sees: the live stream, or null when unknown yet or
/// offline ([offline] tells which).
abstract interface class LiveStatsEntry
    implements ValueListenable<TwitchStream?> {
  /// Helix answered and the channel is not live.
  bool get offline;
}

class _Entry extends ChangeNotifier implements LiveStatsEntry {
  _Entry({this.userId, this.login});

  String? userId;
  final String? login;
  int subscribers = 0;

  /// When [value] was last confirmed (a seed or a poll); null: no data.
  DateTime? updatedAt;
  bool known = false;

  /// The login matched no channel: nothing to ask Helix about.
  bool unknownLogin = false;

  /// No longer polled (all subscribers left).
  bool detached = false;
  TwitchStream? _value;

  @override
  TwitchStream? get value => _value;

  @override
  bool get offline => known && _value == null;

  void set(TwitchStream? s, DateTime at) {
    if (detached) return;
    updatedAt = at;
    final changed = !known || _value != s;
    known = true;
    _value = s;
    if (changed) _tell();
  }

  /// A page that is being built may bring a newer listing than the one a
  /// count already on screen shows (the same channel twice on a page): that
  /// count follows after the frame.
  void _tell() {
    final scheduler = SchedulerBinding.instance;
    if (scheduler.schedulerPhase != SchedulerPhase.persistentCallbacks) {
      return notifyListeners();
    }
    scheduler.addPostFrameCallback((_) {
      if (!detached) notifyListeners();
    });
  }
}

/// A subscription: listen to [entry], [cancel] when off screen.
class LiveStatsSubscription {
  LiveStatsSubscription._(this._stats, this._key, this.entry);

  final LiveStats _stats;
  final String _key;
  final LiveStatsEntry entry;
  bool _cancelled = false;

  /// A newer stream from the screen's own listing (newer wins).
  void offer(TwitchStream stream) {
    if (!_cancelled) _stats._offer(_key, stream);
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _stats._release(_key);
  }
}

class LiveStats {
  LiveStats({
    required this.backend,
    DateTime Function()? clock,
    this.interval = liveStatsInterval,
    bool observeLifecycle = false,
  }) : assert(interval >= liveStatsMinInterval),
       clock = clock ?? DateTime.now,
       _period = interval {
    if (observeLifecycle) {
      final state = WidgetsBinding.instance.lifecycleState;
      _foreground = state == null || _isForeground(state);
      _lifecycle = _Lifecycle(this);
      WidgetsBinding.instance.addObserver(_lifecycle!);
    }
  }

  final TwitchBackend backend;
  final DateTime Function() clock;

  /// The period without trouble (default 60 s, at least 30 s).
  final Duration interval;

  final _entries = <String, _Entry>{};
  _Lifecycle? _lifecycle;
  bool _foreground = true;
  Timer? _timer;
  bool _polling = false;
  DateTime? _lastPoll;

  /// The current period: [interval], or longer after failures.
  Duration get period => _period;
  Duration _period;

  /// A poll is planned (foreground with subscribers).
  bool get scheduled => _timer?.isActive ?? false;

  /// A desktop window without focus still counts: people watch a stream
  /// in a window beside their work. Hidden, paused or gone does not.
  static bool _isForeground(AppLifecycleState s) =>
      s == AppLifecycleState.resumed || s == AppLifecycleState.inactive;

  /// The app came to (true) or left (false) the foreground.
  void setForeground(bool foreground) {
    if (_foreground == foreground) return;
    _foreground = foreground;
    _reschedule();
  }

  /// Live stats of a channel by [userId] (preferred) or [login] (resolved
  /// with one `users` request). [seed]: what the screen already knows
  /// (a card's stream), shown at once and polled only when it ages.
  LiveStatsSubscription subscribe({
    String? userId,
    String? login,
    TwitchStream? seed,
  }) {
    final id = userId == null || userId.isEmpty ? null : userId;
    final name = login?.toLowerCase();
    assert(id != null || (name != null && name.isNotEmpty));
    final key = id != null ? 'id:$id' : 'login:$name';
    final e = _entries.putIfAbsent(key, () => _Entry(userId: id, login: name));
    e.subscribers++;
    if (seed != null) _offer(key, seed);
    _reschedule();
    return LiveStatsSubscription._(this, key, e);
  }

  void _offer(String key, TwitchStream seed) {
    final e = _entries[key];
    if (e == null) return;
    final at = seed.fetchedAt ?? clock();
    if (e.updatedAt == null || !at.isBefore(e.updatedAt!)) e.set(seed, at);
    _reschedule();
  }

  void _release(String key) {
    final e = _entries[key];
    if (e == null) return;
    if (--e.subscribers <= 0) {
      // Not disposed: a widget may still hold it until its next build.
      _entries.remove(key);
      e.detached = true;
    }
    _reschedule();
  }

  bool get _active => _foreground && _entries.isNotEmpty;

  DateTime? _due() {
    final now = clock();
    final entries = _entries.values;
    DateTime due;
    if (entries.any((e) => e.updatedAt == null)) {
      due = now.add(liveStatsGather);
    } else {
      final oldest = entries
          .map((e) => e.updatedAt!)
          .reduce((a, b) => a.isBefore(b) ? a : b);
      due = oldest.add(_period);
    }
    final last = _lastPoll;
    if (last != null) {
      // After a failure the whole backed-off period, otherwise the floor.
      final gap = _period > interval ? _period : liveStatsMinInterval;
      final earliest = last.add(gap);
      if (due.isBefore(earliest)) due = earliest;
    }
    return due;
  }

  void _reschedule() {
    _timer?.cancel();
    _timer = null;
    if (!_active || _polling) return;
    final due = _due();
    if (due == null) return;
    final wait = due.difference(clock());
    _timer = Timer(wait.isNegative ? Duration.zero : wait, _poll);
  }

  Future<void> _poll() async {
    _timer = null;
    if (!_active || _polling) return;
    _polling = true;
    _lastPoll = clock();
    try {
      await _resolveLogins();
      final ids = <String>{for (final e in _entries.values) ?e.userId}.toList();
      final found = <String, TwitchStream>{};
      for (var i = 0; i < ids.length; i += liveStatsBatch) {
        final chunk = ids.sublist(i, math.min(i + liveStatsBatch, ids.length));
        for (final s in await backend.liveStreams(chunk)) {
          found[s.userId] = s;
        }
      }
      final at = clock();
      for (final e in _entries.values.toList()) {
        final id = e.userId;
        if (id != null && ids.contains(id)) e.set(found[id], at);
      }
      _period = interval;
    } on Object catch (e) {
      // 429 and other trouble: ask less often, never give up while shown.
      final doubled = _period * 2;
      _period = doubled > liveStatsMaxBackoff ? liveStatsMaxBackoff : doubled;
      debugPrint('LiveStats: poll failed (${e.runtimeType}), next in $_period');
    } finally {
      _polling = false;
      _reschedule();
    }
  }

  /// Entries known by login only get their user id (one request per 100).
  Future<void> _resolveLogins() async {
    final pending = [
      for (final e in _entries.values)
        if (e.userId == null && e.login != null && !e.unknownLogin) e,
    ];
    if (pending.isEmpty) return;
    final logins = {for (final e in pending) e.login!}.toList();
    final ids = <String, String>{};
    for (var i = 0; i < logins.length; i += liveStatsBatch) {
      final chunk = logins.sublist(
        i,
        math.min(i + liveStatsBatch, logins.length),
      );
      for (final c in await backend.users(logins: chunk)) {
        final id = c.userId;
        if (id != null && id.isNotEmpty) ids[c.login.toLowerCase()] = id;
      }
    }
    final at = clock();
    for (final e in pending) {
      final id = ids[e.login];
      if (id != null) {
        e.userId = id;
      } else {
        // No such channel: nothing to count.
        e.unknownLogin = true;
        e.set(null, at);
      }
    }
  }

  /// Stops polling for good (tests; the app keeps one for its lifetime).
  void dispose() {
    _timer?.cancel();
    _timer = null;
    if (_lifecycle case final l?) WidgetsBinding.instance.removeObserver(l);
    _lifecycle = null;
    for (final e in _entries.values) {
      e.detached = true;
    }
    _entries.clear();
  }
}

/// Puts a [LiveStats] above a subtree (tests, previews); the app's own is
/// found through its services otherwise.
class LiveStatsScope extends InheritedWidget {
  const LiveStatsScope({super.key, required this.stats, required super.child});

  final LiveStats stats;

  static LiveStats? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<LiveStatsScope>()?.stats;

  @override
  bool updateShouldNotify(LiveStatsScope old) => !identical(old.stats, stats);
}

/// Follows the app lifecycle without the strict state machine of
/// `AppLifecycleListener` (platforms and tests may skip a state).
class _Lifecycle with WidgetsBindingObserver {
  _Lifecycle(this.stats);

  final LiveStats stats;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) =>
      stats.setForeground(LiveStats._isForeground(state));
}
