// SPDX-License-Identifier: MPL-2.0
//
// What the app knows about updates of Kinolune OS on this device (DIST-036):
// the agent is asked now and then; a version not shown yet becomes a short
// notice in the top right corner, and while something goes on (a download,
// the menu is open) the agent is asked every few seconds.

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../sources/server_admin.dart';
import 'local_os_update.dart';

class OsUpdateController extends ChangeNotifier {
  OsUpdateController(
    this.agent, {
    this.firstLook = const Duration(seconds: 20),
    this.every = const Duration(minutes: 30),
    this.fast = const Duration(seconds: 3),
  });

  final OsUpdateAgent agent;

  /// The first question after the start: the agent itself looks for
  /// updates a little later, so the first answer is usually what it saw
  /// before the last restart.
  final Duration firstLook;
  final Duration every;

  /// While an operation runs or the menu is open.
  final Duration fast;

  ServerOsUpdate? _state;
  ServerOsUpdate? get state => _state;

  /// The version to announce now; null when there is nothing new.
  String? get notice => _notice;
  String? _notice;
  String? _announced;

  /// The last refusal or failure of an action; null after a success.
  Object? get failure => _failure;
  Object? _failure;

  /// An action was sent and the device restarts (install, roll back).
  bool get restarting => _restarting;
  bool _restarting = false;

  /// An action is being sent.
  bool get sending => _sending;
  bool _sending = false;

  Timer? _timer;
  int _watchers = 0;
  bool _disposed = false;

  /// There is something to install (or it waits for the window).
  bool get hasUpdate {
    final s = _state;
    if (s == null) return false;
    return s.state == ServerOsState.available ||
        s.state == ServerOsState.downloaded ||
        s.state == ServerOsState.staged;
  }

  void start() => _schedule(firstLook);

  /// The menu is open: ask often until [unwatch].
  void watch() {
    _watchers++;
    _schedule(Duration.zero);
  }

  void unwatch() {
    if (_watchers > 0) _watchers--;
  }

  /// The notice was shown.
  void dismissNotice() {
    if (_notice == null) return;
    _notice = null;
    notifyListeners();
  }

  /// Asks the agent now.
  Future<void> refresh() async {
    try {
      final s = await agent.status();
      if (_disposed) return;
      _state = s;
      final v = s.availableVersion;
      if (hasUpdate && v != null && v != _announced) {
        _announced = v;
        _notice = v;
      }
    } catch (e) {
      // The agent is restarting with the device, or not there for a moment:
      // keep what was known.
      debugPrint('os update: $e');
    }
    if (!_disposed) notifyListeners();
  }

  /// Sends [action]; the answer comes with the next status.
  Future<void> act(ServerOsAction action) async {
    _sending = true;
    _failure = null;
    notifyListeners();
    try {
      await agent.act(action);
      if (action == ServerOsAction.install ||
          action == ServerOsAction.rollback) {
        _restarting = true;
      }
    } catch (e) {
      _failure = e;
    } finally {
      _sending = false;
    }
    if (_disposed) return;
    notifyListeners();
    await refresh();
    _schedule(fast);
  }

  void _schedule(Duration after) {
    _timer?.cancel();
    if (_disposed) return;
    _timer = Timer(after, () async {
      await refresh();
      final busy = _state?.operation != null || _sending || _restarting;
      _schedule(_watchers > 0 || busy ? fast : every);
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    super.dispose();
  }
}

/// The controller for this device; null off Kinolune OS.
OsUpdateController? openOsUpdates({required bool demo}) {
  if (demo) return null;
  final agent = LocalOsUpdateAgent.open();
  if (agent == null) return null;
  return OsUpdateController(agent)..start();
}
