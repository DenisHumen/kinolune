// SPDX-License-Identifier: MPL-2.0
//
// The remote's side (UI-050): what plays on the other devices of this
// profile and the commands to them. The position runs on between two
// reports, and a button shows its effect at once, not a round trip later.

import 'dart:async';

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

/// A question to a device: open this title (EXT-005).
class _Question {
  bool opening = false;

  /// The last word of the device, once [answered].
  RemoteNo? no;
  bool answered = false;

  /// It went out at least once.
  bool sent = false;

  /// The device was in the network at some moment since the question.
  bool online = false;

  /// How long it was waited for, and of that with the device [online].
  /// Only while somebody waits: a phone may sleep between two calls.
  Duration waited = Duration.zero;
  Duration silent = Duration.zero;

  /// The calls that wait now; the first of them counts and sends.
  final calls = <Object>[];
  final _waits = <Completer<bool>>{};
  Timer? forget;

  /// True once [step] passed, false when something was heard before.
  Future<bool> pause(Duration step) async {
    final wait = Completer<bool>();
    final timer = Timer(step, () {
      if (!wait.isCompleted) wait.complete(true);
    });
    _waits.add(wait);
    final passed = await wait.future;
    timer.cancel();
    _waits.remove(wait);
    return passed;
  }

  void wake() {
    for (final wait in _waits) {
      if (!wait.isCompleted) wait.complete(false);
    }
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
    final at = _heard[frame.deviceId] = _clock();
    // Frames count in the order they came: «playing» and `ended` do not
    // overtake the state before them.
    while (_reading != null) {
      await _reading;
    }
    if (_disposed) return;
    switch (frame.kind) {
      case RemoteFrameKind.state:
        try {
          await (_reading = _onState(frame, at));
        } finally {
          _reading = null;
        }
      case RemoteFrameKind.ended:
        _drop(frame.deviceId);
      case RemoteFrameKind.command:
        _onAnswer(frame);
    }
  }

  /// The state that waits for the name of the profile.
  Future<void>? _reading;

  Future<void> _onState(RemoteControlFrame frame, DateTime at) async {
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
        at: at,
      ),
    );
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
        await _reconnect();
      }
      final body = command
          .by(await sync.syncProfile(), id: newRemoteId())
          .encode();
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
      ).by(mine, id: newRemoteId()).encode();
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
      await _reconnect();
    } catch (e) {
      debugPrint('Remote: not connected again: $e');
    }
    await state.timeout(wait, onTimeout: () {});
  }

  // ---- waking the family and opening a title there (EXT-005)

  DateTime? _connectedAt;

  /// Sync has just (re)started: its connections are new.
  void connected() => _connectedAt = _clock();

  Future<void> _reconnect() async {
    await sync.reconnect();
    connected();
  }

  Future<void>? _waking;

  /// Connects to the family again after a sleep and waits, [limit] in all,
  /// until some device is there. Unlike [freshen] it does not need one that
  /// plays. Does nothing while the connections are fresh. Only for who
  /// knows that the app slept.
  Future<void> wakeFamily({Duration limit = const Duration(seconds: 3)}) {
    if (_waking case final waking?) return waking;
    final now = _clock();
    if ([
      ?_connectedAt,
      ..._heard.values,
    ].any((t) => now.difference(t) <= remoteStateTtl ~/ 2)) {
      return Future.value();
    }
    return _waking = _wake(limit).whenComplete(() => _waking = null);
  }

  Future<void> _wake(Duration limit) async {
    final there = Completer<void>();
    void done() {
      if (!there.isCompleted) there.complete();
    }

    final sub = sync.events.listen((e) {
      // Stopping the old connections changes the devices too.
      if (e.remote != null ||
          e.kind == SyncEventKind.devicesChanged &&
              sync.devices().any((d) => !d.thisDevice && d.online)) {
        done();
      }
    });
    final timer = Timer(limit, done);
    unawaited(
      _reconnect().catchError((Object e) {
        debugPrint('Remote: not connected again: $e');
        done();
      }),
    );
    await there.future;
    timer.cancel();
    unawaited(sub.cancel());
  }

  /// The question goes again this often until its last answer.
  static const askAgain = Duration(milliseconds: 1500);

  /// A device that was not in the network this long is off.
  static const askOffline = Duration(seconds: 8);

  /// One in the network that says nothing this long does not know `open`.
  static const askSilent = Duration(seconds: 12);

  /// How long a question is remembered after the last call.
  static const askKept = Duration(seconds: 60);

  final _questions = <(String, String), _Question>{};

  /// Asks the device [to] to play [title] from its newest place, for up to
  /// [limit]. Null: it plays. [RemoteNo.opening] and [RemoteNo.starting] are
  /// not final: ask again with the same [id], the first question goes on and
  /// the title is not opened twice.
  Future<RemoteNo?> askToOpen(
    String to,
    ItemKeys title, {
    required String id,
    required Duration limit,
  }) async {
    if (_disposed) return RemoteNo.starting;
    start();
    final q = _questions.putIfAbsent((to, id), _Question.new);
    q.forget?.cancel();
    final call = Object();
    q.calls.add(call);
    final command = RemoteCommand(
      RemoteButton.open,
      key: title.key,
      aliases: title.aliases,
    );
    const step = Duration(milliseconds: 500);
    var left = limit, untilSend = Duration.zero;
    try {
      while (!_disposed) {
        if (q.answered) return q.no;
        q.online =
            q.online || sync.devices().any((d) => d.id == to && d.online);
        if (!q.opening) {
          if (!q.online && q.waited >= askOffline) return RemoteNo.offline;
          if (q.silent >= askSilent) return RemoteNo.silent;
        }
        if (left <= Duration.zero) break;
        final first = identical(q.calls.first, call);
        if (first && untilSend <= Duration.zero) {
          untilSend = askAgain;
          unawaited(_question(q, command, to, id));
        }
        final part = left < step ? left : step;
        if (!await q.pause(part)) continue;
        left -= part;
        untilSend -= part;
        if (first) {
          q.waited += part;
          if (q.online) q.silent += part;
        }
      }
      return q.opening || q.sent ? RemoteNo.opening : RemoteNo.starting;
    } finally {
      q.calls.remove(call);
      if (q.calls.isEmpty && !_disposed) {
        q.forget = Timer(askKept, () => _questions.remove((to, id)));
      }
    }
  }

  Future<void> _question(
    _Question q,
    RemoteCommand command,
    String to,
    String id,
  ) async {
    try {
      final body = command.by(await sync.syncProfile(), id: id).encode();
      if (await sync.sendRemote(RemoteFrameKind.command, body, to: to)) {
        q.sent = true;
      }
    } catch (e) {
      debugPrint('Remote: not asked to open: $e');
    }
  }

  void _onAnswer(RemoteControlFrame frame) {
    final answer = RemoteAnswer.decode(frame.body);
    final q = answer == null ? null : _questions[(frame.deviceId, answer.re)];
    if (answer == null || q == null || q.answered) return;
    if (answer.at == RemoteAnswerAt.opening) {
      if (q.opening) return;
      q.opening = true;
    } else {
      q
        ..answered = true
        ..no = answer.why;
    }
    q.wake();
  }

  /// The next word of [deviceId] about its player; an answer to an `open`
  /// says nothing about a key.
  Future<bool> _answer(String deviceId) => sync.events
      .map((e) => e.remote)
      .where(
        (f) =>
            f != null &&
            f.deviceId == deviceId &&
            f.kind != RemoteFrameKind.command,
      )
      .first
      .then((_) => true, onError: (_) => false);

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
    for (final q in _questions.values) {
      q.forget?.cancel();
      q.wake();
    }
    super.dispose();
  }
}
