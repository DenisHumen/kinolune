// SPDX-License-Identifier: MPL-2.0
//
// The controlled side of a remote (UI-050): tells the family what the
// player here does and does what a remote says. What plays comes from the
// handoff session, so the user's own videos (their player has none) are
// never announced. Off with «Управление с других устройств».

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:pa_player/pa_player.dart' show EngineState, PlayerEngine;

import '../sync/device_sync.dart';
import '../sync/handoff.dart';
import 'remote_protocol.dart';

/// The state is sent again this often (`pa_sync::remote::RESEND_MS`).
const remoteResend = Duration(seconds: 5);

/// A step of the volume buttons.
const remoteVolumeStep = 5.0;

/// Names of what plays, for the remote.
typedef RemoteTitle = ({String title, String? subtitle, String? poster});

class RemoteTarget {
  RemoteTarget({
    required this.sync,
    required this.handoff,
    required this.describe,
    required this.navigator,
    required this.goHome,
    required this.allowed,
  });

  final DeviceSync sync;
  final HandoffController handoff;

  /// Title of a library item; null: not to be announced.
  final Future<RemoteTitle?> Function(String itemId) describe;
  final GlobalKey<NavigatorState> navigator;

  /// «Домой»: closes the player and shows Home.
  final VoidCallback goHome;

  /// «Управление с других устройств».
  final ValueListenable<bool> allowed;

  StreamSubscription<SyncEvent>? _sub;
  Timer? _resend;
  String? _itemId;
  RemoteTitle? _title;
  PlayerEngine? _engine;
  bool _announced = false;

  /// Keys already done, by id.
  final _done = <String>[];

  /// What was sent last and when: a jump is what does not fit it.
  EngineState? _sent;
  final Stopwatch _since = Stopwatch();

  void start() {
    _sub ??= sync.events.listen(_onEvent);
    handoff.session.addListener(_onSession);
    allowed.addListener(_onSession);
    _onSession();
  }

  void dispose() {
    unawaited(_sub?.cancel());
    handoff.session.removeListener(_onSession);
    allowed.removeListener(_onSession);
    _leave();
  }

  // ---- telling

  void _onSession() {
    final id = allowed.value ? handoff.playingItemId : null;
    final engine = id == null ? null : handoff.engine;
    if (id == null) return _leave();
    if (!identical(engine, _engine)) {
      _engine?.state.removeListener(_onEngine);
      _engine = engine?..state.addListener(_onEngine);
    }
    if (id != _itemId) {
      _itemId = id;
      _title = null;
      _sent = null;
      unawaited(_describe(id));
    }
    _resend ??= Timer.periodic(remoteResend, (_) => _tell());
    // The engine may come after the title was read.
    if (_sent == null) _tell();
  }

  Future<void> _describe(String id) async {
    RemoteTitle? title;
    try {
      title = await describe(id);
    } catch (e) {
      debugPrint('Remote: title not read: $e');
    }
    if (id != _itemId) return;
    _title = title;
    _tell();
  }

  void _leave() {
    _engine?.state.removeListener(_onEngine);
    _engine = null;
    _itemId = null;
    _title = null;
    _sent = null;
    _resend?.cancel();
    _resend = null;
    if (!_announced) return;
    _announced = false;
    unawaited(_quiet(() => sync.sendRemote(RemoteFrameKind.ended, '{"v":1}')));
  }

  void _onEngine() {
    final s = _engine?.state.value, was = _sent;
    if (s == null) return;
    if (was == null) return _tell();
    final moved = was.playing ? _since.elapsed * was.rate : Duration.zero;
    final jump = (s.position - was.position - moved).abs();
    if (s.playing != was.playing ||
        s.rate != was.rate ||
        s.duration != was.duration ||
        (s.volume - was.volume).abs() >= 1 ||
        jump > const Duration(milliseconds: 1500)) {
      _tell();
    }
  }

  void _tell() {
    final s = _engine?.state.value, title = _title;
    if (s == null || title == null) return;
    _sent = s;
    _since
      ..reset()
      ..start();
    _announced = true;
    unawaited(
      _quiet(() async {
        await sync.sendRemote(
          RemoteFrameKind.state,
          RemoteState(
            profile: await sync.syncProfile(),
            title: title.title,
            subtitle: title.subtitle,
            posterUrl: title.poster,
            positionMs: s.position.inMilliseconds,
            durationMs: s.duration.inMilliseconds,
            playing: s.playing,
            rate: s.rate,
            volume: s.volume,
          ).encode(),
        );
      }),
    );
  }

  static Future<void> _quiet(Future<void> Function() f) async {
    try {
      await f();
    } catch (e) {
      debugPrint('Remote: $e');
    }
  }

  // ---- doing

  void _onEvent(SyncEvent e) {
    final frame = e.remote;
    if (frame == null || frame.kind != RemoteFrameKind.command) return;
    final command = RemoteCommand.decode(frame.body);
    if (command != null) unawaited(_quiet(() => _obey(command)));
  }

  /// A remote works while a title plays here, for the profile that watches.
  Future<void> _obey(RemoteCommand command) async {
    if (!allowed.value || _engine == null) return;
    if (command.profile != await sync.syncProfile()) return;
    final id = command.id;
    if (id == null || !_done.contains(id)) {
      if (id != null) {
        _done.add(id);
        if (_done.length > 32) _done.removeAt(0);
      }
      await run(command);
    }
    // The answer: the remote sees that the key arrived.
    _tell();
  }

  /// Does [c] here.
  Future<void> run(RemoteCommand c) async {
    final engine = _engine;
    switch (c.button) {
      case RemoteButton.play:
        await engine?.play();
      case RemoteButton.pause:
        await engine?.pause();
      case RemoteButton.seek:
        await _seek(Duration(milliseconds: c.ms));
      case RemoteButton.skip:
        final at = engine?.state.value.position;
        if (at != null) await _seek(at + Duration(milliseconds: c.ms));
      case RemoteButton.volumeUp:
        await _volume(remoteVolumeStep);
      case RemoteButton.volumeDown:
        await _volume(-remoteVolumeStep);
      case RemoteButton.up:
        _key(LogicalKeyboardKey.arrowUp, PhysicalKeyboardKey.arrowUp);
      case RemoteButton.down:
        _key(LogicalKeyboardKey.arrowDown, PhysicalKeyboardKey.arrowDown);
      case RemoteButton.left:
        _key(LogicalKeyboardKey.arrowLeft, PhysicalKeyboardKey.arrowLeft);
      case RemoteButton.right:
        _key(LogicalKeyboardKey.arrowRight, PhysicalKeyboardKey.arrowRight);
      case RemoteButton.ok:
        _key(LogicalKeyboardKey.select, PhysicalKeyboardKey.select);
      case RemoteButton.back:
        if (!_key(LogicalKeyboardKey.goBack, PhysicalKeyboardKey.escape)) {
          await navigator.currentState?.maybePop();
        }
      case RemoteButton.home:
        goHome();
    }
  }

  Future<void> _seek(Duration to) async {
    final engine = _engine;
    if (engine == null) return;
    final end = engine.state.value.duration;
    await engine.seek(
      to < Duration.zero
          ? Duration.zero
          : end > Duration.zero && to > end
          ? end
          : to,
    );
  }

  Future<void> _volume(double by) async {
    final engine = _engine;
    if (engine == null) return;
    await engine.setVolume((engine.state.value.volume + by).clamp(0, 100));
  }

  /// A press of a key as from a hardware remote: the focused widget first,
  /// then those around it. True when one of them took it.
  static bool _key(LogicalKeyboardKey key, PhysicalKeyboardKey physical) {
    final focus = FocusManager.instance;
    final node = focus.primaryFocus;
    if (node == null) return false;
    final down = KeyDownEvent(
      physicalKey: physical,
      logicalKey: key,
      timeStamp: Duration.zero,
    );
    final up = KeyUpEvent(
      physicalKey: physical,
      logicalKey: key,
      timeStamp: Duration.zero,
    );
    var handled = false;
    for (final event in [down, up]) {
      for (final n in [node, ...node.ancestors]) {
        if (n.context == null && n != focus.rootScope) continue;
        final result = n.onKeyEvent?.call(n, event) ?? KeyEventResult.ignored;
        if (result == KeyEventResult.handled) handled = true;
        if (result != KeyEventResult.ignored) break;
      }
    }
    return handled;
  }
}
