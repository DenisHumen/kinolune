// SPDX-License-Identifier: MPL-2.0
//
// The remote on an Apple Watch (EXT-002, ADR-NNNN «watch remote»), on the
// channel `app.kinolune/watch_remote` (ios/Runner/WatchBridge.swift). The
// same players and keys as the Dynamic Island (remote_island.dart), and
// besides them the player of this iPhone and the family's devices that
// could play the title instead.
//
// The watch wakes a sleeping app with every key. Its connections are gone
// then, so they are made again before the watch is told that nothing plays.

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../sync/device_sync.dart';
import 'remote_controller.dart';
import 'remote_island.dart';
import 'remote_protocol.dart';
import 'remote_target.dart';

class WatchRemote {
  WatchRemote(
    this.remote, {
    this.channel = const MethodChannel('app.kinolune/watch_remote'),
    bool Function()? asleep,
    bool? supported,
    this.mayShowTitle,
    this.privacy,
  }) : _asleep = asleep ?? RemoteIsland.iosAsleep,
       supported = supported ?? (!kIsWeb && Platform.isIOS);

  /// More steps of the crown at once are a mistake, not a wish.
  static const maxTimes = 20;

  final RemoteController remote;
  final MethodChannel channel;
  final bool Function() _asleep;

  /// As on the Lock Screen ([RemoteIsland.mayShowTitle]): with App Lock or a
  /// PIN the watch names the device only; the keys work.
  final bool Function()? mayShowTitle;

  /// Tells that [mayShowTitle] may have changed.
  final Listenable? privacy;

  /// iPhones; an iPad has no watch and its native side does nothing.
  final bool supported;

  /// The player of this iPhone (set by [RemoteTargetHost]).
  RemoteTarget? get phone => _phone;
  RemoteTarget? _phone;
  set phone(RemoteTarget? value) {
    if (identical(value, _phone)) return;
    _phone?.here.removeListener(_onChange);
    _phone = value;
    value?.here.addListener(_onChange);
    _onChange();
  }

  /// The device picked on the watch; else what plays.
  String? _picked;
  Object? _shown;

  /// Where the shown clock starts, in ms of the wall clock.
  int _shownStart = 0;
  int _asking = 0;
  bool _running = false;
  bool _disposed = false;
  StreamSubscription<SyncEvent>? _sub;

  void start() {
    if (!supported || _running || _disposed) return;
    _running = true;
    channel.setMethodCallHandler(_onCall);
    remote.addListener(_onChange);
    privacy?.addListener(_onChange);
    _sub = remote.sync.events
        .where((e) => e.kind == SyncEventKind.devicesChanged)
        .listen((_) => _onChange());
    unawaited(_call('ready'));
    _onChange();
  }

  void dispose() {
    _disposed = true;
    _phone?.here.removeListener(_onChange);
    _phone = null;
    if (!_running) return;
    _running = false;
    remote.removeListener(_onChange);
    privacy?.removeListener(_onChange);
    unawaited(_sub?.cancel());
    channel.setMethodCallHandler(null);
  }

  SyncDevice? get _me =>
      remote.sync.devices().where((d) => d.thisDevice).firstOrNull;

  /// This iPhone; it may have no family yet.
  String get _myId => _me?.id ?? 'phone';

  /// Its connections may be gone. Not while it plays itself: iOS keeps such
  /// an app awake, and connecting again would only cut them.
  bool get _slept => _asleep() && _phone?.here.value?.state.playing != true;

  /// What plays: on the other devices, then here.
  List<RemotePlayer> get _players {
    final here = _phone?.here.value;
    return [
      ...remote.players,
      if (here != null)
        RemotePlayer(
          deviceId: _myId,
          deviceName: _me?.name,
          state: here.state,
          at: here.at,
        ),
    ];
  }

  RemotePlayer? _current(List<RemotePlayer> players) =>
      players.where((p) => p.deviceId == _picked).firstOrNull ??
      players.where((p) => p.state.playing).firstOrNull ??
      players.firstOrNull;

  /// Where the title is or could be: only the family (SYNC-005), and of it
  /// what has a screen for a film and is in the network now.
  List<Map<String, Object?>> _devices(List<RemotePlayer> players) {
    final playing = {for (final p in players) p.deviceId};
    Map<String, Object?> entry(String id, String name, SyncDeviceKind kind) => {
      'id': id,
      'name': name,
      'kind': kind.name,
      'plays': playing.contains(id),
    };
    return [
      for (final d in remote.sync.devices())
        if (!d.thisDevice &&
            (playing.contains(d.id) ||
                d.online &&
                    d.kind != SyncDeviceKind.phone &&
                    d.kind != SyncDeviceKind.server))
          entry(d.id, d.name, d.kind),
      if (playing.contains(_myId))
        entry(_myId, _me?.name ?? 'iPhone', SyncDeviceKind.phone),
    ];
  }

  void _onChange() => _tell();

  /// [sure]: the devices were asked just now, silence is an answer.
  void _tell({bool sure = false}) {
    if (!_running) return;
    final players = _players;
    final p = _current(players);
    if (p == null) {
      if (!sure && (_asking > 0 || remote.fellSilent && _asleep())) return;
      if (_shown == 'idle') return;
      _shown = 'idle';
      unawaited(_call('show', {'idle': true}));
      return;
    }
    final s = p.state, devices = _devices(players);
    final open = mayShowTitle?.call() ?? true;
    // The watch runs the clock on: the same state again is no news, a jump is.
    final start = s.playing
        ? p.at.millisecondsSinceEpoch - s.positionMs ~/ s.rate
        : s.positionMs;
    final shown = (
      p.deviceId,
      p.deviceName,
      open,
      s.title,
      s.subtitle,
      s.durationMs,
      s.playing,
      s.rate,
      s.volume.round(),
      s.next,
      devices.join(),
    );
    if (shown == _shown && (start - _shownStart).abs() < 1500) return;
    _shown = shown;
    _shownStart = start;
    unawaited(
      _call('show', {
        'device': p.deviceId,
        'name': p.deviceName ?? '',
        'title': open ? s.title : p.deviceName ?? '',
        'subtitle': open ? s.subtitle : null,
        'posMs': p.positionAt(remote.now),
        'durMs': s.durationMs,
        'playing': s.playing,
        'rate': s.rate,
        'volume': s.volume.round(),
        'next': s.next,
        'devices': devices,
      }),
    );
  }

  Future<Object?> _onCall(MethodCall call) async {
    final args = call.arguments is Map ? call.arguments as Map : const {};
    final device = args['device'];
    _asking++;
    var done = false;
    try {
      switch (call.method) {
        case 'refresh':
          if (_slept) await remote.freshen();
          done = true;
        case 'key' when device is String:
          final ms = args['ms'], times = args['times'];
          final command = RemoteIsland.keyOf(
            '${args['key']}',
            ms is int ? ms : null,
          );
          if (command == null) break;
          done = await _press(device, command, times is int ? times : 1);
        case 'select' when device is String:
          done = await _select(device);
      }
    } finally {
      _asking--;
    }
    // A watch whose key did nothing has to see what is true now.
    if (!done) _shown = null;
    _tell(sure: _asking == 0);
    return done;
  }

  Future<bool> _press(String device, RemoteCommand command, int times) async {
    final n = times.clamp(1, maxTimes);
    if (device == _myId) {
      final phone = _phone;
      if (phone == null || phone.here.value == null) return false;
      for (var i = 0; i < n; i++) {
        await phone.run(command);
      }
      return true;
    }
    // Only the family (the list of the watch may be old).
    if (!remote.sync.devices().any((d) => d.id == device)) return false;
    if (!await remote.sendSurely(device, command)) return false;
    for (var i = 1; i < n; i++) {
      await remote.send(device, command);
    }
    return true;
  }

  /// The watch controls [device]; one that plays nothing takes the title.
  Future<bool> _select(String device) async {
    if (_slept) await remote.freshen();
    final players = _players;
    final from = _current(players);
    if (players.any((p) => p.deviceId == device)) {
      _picked = device;
      return true;
    }
    if (from == null || !_devices(players).any((d) => d['id'] == device)) {
      return false;
    }
    // Others see a title only while it plays (`playing_elsewhere`).
    final paused = !from.state.playing;
    if (paused) {
      await _press(from.deviceId, const RemoteCommand(RemoteButton.play), 1);
    }
    final taken = await remote.askToTake(device, from: from.deviceId);
    if (taken) _picked = device;
    if (taken || paused) {
      await _press(from.deviceId, const RemoteCommand(RemoteButton.pause), 1);
    }
    return taken;
  }

  Future<void> _call(String method, [Map<String, Object?>? args]) async {
    try {
      await channel.invokeMethod<void>(method, args);
    } on MissingPluginException {
      // A test or an older runner.
    } on PlatformException catch (e) {
      debugPrint('Watch remote: $e');
    }
  }
}
