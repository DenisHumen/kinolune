// SPDX-License-Identifier: MPL-2.0
//
// The remote's side (UI-050): what plays on the other devices of this
// profile and the commands to them. The position runs on between two
// reports, and a button shows its effect at once, not a round trip later.

import 'dart:async';
import 'dart:math' show Random;

import 'package:flutter/foundation.dart';

import '../sync/device_sync.dart';
import 'remote_protocol.dart';

/// A device that says nothing this long plays nothing any more
/// (`pa_sync::remote::STATE_TTL_MS`).
const remoteStateTtl = Duration(seconds: 15);

/// A player on another device.
@immutable
class RemotePlayer {
  const RemotePlayer({
    required this.deviceId,
    required this.deviceName,
    required this.state,
    required this.at,
  });

  final String deviceId;
  final String? deviceName;
  final RemoteState state;

  /// When [state] was true.
  final DateTime at;

  /// The position at [now].
  int positionAt(DateTime now) {
    if (!state.playing) return state.positionMs;
    final on = now.difference(at).inMilliseconds * state.rate;
    final pos = state.positionMs + on.round().clamp(0, 1 << 31);
    return state.durationMs > 0 ? pos.clamp(0, state.durationMs) : pos;
  }
}

class RemoteController extends ChangeNotifier {
  RemoteController(this.sync, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final DeviceSync sync;
  final DateTime Function() _clock;

  final _players = <String, RemotePlayer>{};
  final _expiry = <String, Timer>{};
  StreamSubscription<SyncEvent>? _sub;
  bool _disposed = false;

  DateTime get now => _clock();

  /// What plays elsewhere, the latest to start first.
  List<RemotePlayer> get players => _players.values.toList().reversed.toList();

  /// [players] the user did not swipe away.
  List<RemotePlayer> get shown => [
    for (final p in players)
      if (_hidden[p.deviceId] != p.state.title) p,
  ];

  /// Title swiped away by device.
  final _hidden = <String, String>{};

  /// The strip of [p] goes until that device plays something else.
  void hide(RemotePlayer p) {
    _hidden[p.deviceId] = p.state.title;
    notifyListeners();
  }

  RemotePlayer? operator [](String deviceId) => _players[deviceId];

  /// The player of [deviceId] when it plays right now (BUG-262): at once if
  /// the device was just heard, else when it speaks next, every 5 s while it
  /// plays (`remoteResend`). Null when it says nothing for [wait]. A phone
  /// that slept and an app that just started do not know yet.
  Future<RemotePlayer?> playing(
    String deviceId, {
    Duration wait = const Duration(seconds: 8),
  }) async {
    if (_disposed) return null;
    final asked = _clock();
    RemotePlayer? fresh() {
      final heard = _heard[deviceId];
      if (heard == null || asked.difference(heard) > remoteStateTtl ~/ 2) {
        return null;
      }
      return _players[deviceId];
    }

    if (fresh() case final player?) return player;
    final spoke = Completer<RemotePlayer?>();
    void onChange() {
      final player = fresh();
      if (player != null && !spoke.isCompleted) spoke.complete(player);
    }

    addListener(onChange);
    try {
      return await spoke.future.timeout(wait, onTimeout: () => null);
    } finally {
      removeListener(onChange);
    }
  }

  void start() => _sub ??= sync.events.listen((e) => unawaited(_onEvent(e)));

  Future<void> _onEvent(SyncEvent e) async {
    final frame = e.remote;
    if (frame == null) return;
    _heard[frame.deviceId] = _clock();
    switch (frame.kind) {
      case RemoteFrameKind.state:
        final state = RemoteState.decode(frame.body);
        if (state == null) return;
        final String mine;
        try {
          mine = await sync.syncProfile();
        } catch (_) {
          return;
        }
        if (_disposed) return;
        if (state.profile != mine) return _drop(frame.deviceId);
        _put(
          RemotePlayer(
            deviceId: frame.deviceId,
            deviceName: frame.deviceName,
            state: state,
            at: _clock(),
          ),
        );
      case RemoteFrameKind.ended:
        _drop(frame.deviceId);
      case RemoteFrameKind.command:
        break;
    }
  }

  void _put(RemotePlayer p) {
    _players[p.deviceId] = p;
    _expiry.remove(p.deviceId)?.cancel();
    _expiry[p.deviceId] = Timer(
      remoteStateTtl,
      () => _drop(p.deviceId, silent: true),
    );
    notifyListeners();
  }

  /// The last one to go said nothing any more, rather than that it ended.
  bool get fellSilent => _fellSilent;
  bool _fellSilent = false;

  void _drop(String deviceId, {bool silent = false}) {
    _fellSilent = silent;
    _expiry.remove(deviceId)?.cancel();
    _hidden.remove(deviceId);
    if (_players.remove(deviceId) != null && !_disposed) notifyListeners();
  }

  /// Sends [command] to [deviceId]; false when it cannot be reached.
  Future<bool> send(String deviceId, RemoteCommand command) async {
    _expect(deviceId, command);
    try {
      return await sync.sendRemote(
        RemoteFrameKind.command,
        command.by(await sync.syncProfile()).encode(),
        to: deviceId,
      );
    } catch (e) {
      debugPrint('Remote: command not sent: $e');
      return false;
    }
  }

  /// [send] for a phone that slept (a key of the Dynamic Island): its
  /// connections are gone, so they are made again, and the key goes until
  /// [deviceId] answers. It is done once ([RemoteCommand.id]).
  Future<bool> sendSurely(
    String deviceId,
    RemoteCommand command, {
    int tries = 4,
    Duration wait = const Duration(milliseconds: 1500),
  }) async {
    final heard = _clock();
    final last = _heard[deviceId];
    _expect(deviceId, command);
    try {
      if (last == null || heard.difference(last) > remoteStateTtl ~/ 2) {
        await sync.reconnect();
      }
      final body = command.by(await sync.syncProfile(), id: _newId()).encode();
      for (var i = 0; i < tries; i++) {
        final answer = _answer(deviceId);
        await sync.sendRemote(RemoteFrameKind.command, body, to: deviceId);
        if (await answer.timeout(wait, onTimeout: () => false)) return true;
      }
    } catch (e) {
      debugPrint('Remote: key not sent: $e');
    }
    return false;
  }

  /// Asks [to] to play what [from] plays, from its place; true once it does.
  /// A device that cannot says so with `ended`; an older one says nothing.
  Future<bool> askToTake(
    String to, {
    required String from,
    int tries = 6,
    Duration wait = const Duration(milliseconds: 1500),
  }) async {
    final String mine;
    try {
      mine = await sync.syncProfile();
    } catch (e) {
      debugPrint('Remote: no profile to ask for: $e');
      return false;
    }
    final answer = Completer<bool>();
    final sub = sync.events.listen((e) {
      final f = e.remote;
      if (f == null || f.deviceId != to || answer.isCompleted) return;
      switch (f.kind) {
        case RemoteFrameKind.state:
          // Another profile may be watching there: that is no «yes».
          if (RemoteState.decode(f.body)?.profile == mine) {
            answer.complete(true);
          }
        case RemoteFrameKind.ended:
          answer.complete(false);
        case RemoteFrameKind.command:
          break;
      }
    });
    try {
      final body = RemoteCommand(
        RemoteButton.take,
        from: from,
      ).by(mine, id: _newId()).encode();
      for (var i = 0; i < tries && !answer.isCompleted; i++) {
        await sync.sendRemote(RemoteFrameKind.command, body, to: to);
        await Future.any([answer.future, Future<void>.delayed(wait)]);
      }
    } catch (e) {
      debugPrint('Remote: not asked to play there: $e');
    } finally {
      await sub.cancel();
    }
    return answer.isCompleted && await answer.future;
  }

  /// After a sleep the connections are gone: makes them again and waits up
  /// to [wait] for a player to report. Does nothing while one is heard.
  Future<void> freshen({Duration wait = const Duration(seconds: 6)}) async {
    final now = _clock();
    if (_heard.values.any((t) => now.difference(t) <= remoteStateTtl ~/ 2)) {
      return;
    }
    final state = sync.events
        .where((e) => e.remote?.kind == RemoteFrameKind.state)
        .first
        .then((_) {}, onError: (_) {});
    try {
      await sync.reconnect();
    } catch (e) {
      debugPrint('Remote: not connected again: $e');
    }
    await state.timeout(wait, onTimeout: () {});
  }

  /// The next frame of [deviceId].
  Future<bool> _answer(String deviceId) => sync.events
      .map((e) => e.remote)
      .where((f) => f?.deviceId == deviceId)
      .first
      .then((_) => true, onError: (_) => false);

  static final _random = Random();

  String _newId() =>
      '${_clock().microsecondsSinceEpoch}-${_random.nextInt(1 << 32)}';

  /// When each device was heard last.
  final _heard = <String, DateTime>{};

  /// What [command] will have done; the next report corrects it.
  void _expect(String deviceId, RemoteCommand command) {
    final p = _players[deviceId];
    if (p == null) return;
    final at = _clock();
    final pos = p.positionAt(at);
    final end = p.state.durationMs;
    int within(int ms) => end > 0 ? ms.clamp(0, end) : (ms < 0 ? 0 : ms);
    final s = p.state;
    final next = switch (command.button) {
      RemoteButton.play => s.copyWith(positionMs: pos, playing: true),
      RemoteButton.pause => s.copyWith(positionMs: pos, playing: false),
      RemoteButton.seek => s.copyWith(positionMs: within(command.ms)),
      RemoteButton.skip => s.copyWith(positionMs: within(pos + command.ms)),
      RemoteButton.volumeUp => s.copyWith(
        positionMs: pos,
        volume: (s.volume + remoteVolumeStep).clamp(0, 100),
      ),
      RemoteButton.volumeDown => s.copyWith(
        positionMs: pos,
        volume: (s.volume - remoteVolumeStep).clamp(0, 100),
      ),
      _ => null,
    };
    if (next == null) return;
    _players[deviceId] = RemotePlayer(
      deviceId: p.deviceId,
      deviceName: p.deviceName,
      state: next,
      at: at,
    );
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_sub?.cancel());
    for (final t in _expiry.values) {
      t.cancel();
    }
    super.dispose();
  }
}
