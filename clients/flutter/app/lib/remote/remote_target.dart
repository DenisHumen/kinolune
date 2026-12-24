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
import 'package:pa_player/pa_player.dart'
    show
        EngineState,
        MediaSessionCommand,
        MediaSessionKind,
        PlayerEngine,
        PlayerScreen,
        SystemMediaSession;

import '../platform/key_press.dart';
import '../sync/device_sync.dart';
import '../sync/handoff.dart';
import 'remote_protocol.dart';

/// The state is sent again this often (`pa_sync::remote::RESEND_MS`).
const remoteResend = Duration(seconds: 5);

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
    required this.open,
    this.announce = true,
    SystemMediaSession? mediaSession,
  }) : _media = mediaSession ?? SystemMediaSession.instance;

  final DeviceSync sync;
  final HandoffController handoff;

  /// Title of a library item; null: not to be announced.
  final Future<RemoteTitle?> Function(String itemId) describe;
  final GlobalKey<NavigatorState> navigator;

  /// «Домой»: closes the player and shows Home.
  final VoidCallback goHome;

  /// «Управление с других устройств».
  final ValueListenable<bool> allowed;

  /// Plays a library item here from [positionMs], where the other device
  /// is; false: it cannot (App Lock, no such title).
  final Future<bool> Function(String itemId, int positionMs) open;

  /// False on a phone: it tells the family nothing and takes no commands
  /// from it; [here] and [run] serve the user's own watch (EXT-002).
  final bool announce;

  /// Where the next episode is known (the player's «next»).
  final SystemMediaSession _media;

  /// What the player here does, and when that was true.
  final ValueNotifier<({RemoteState state, DateTime at})?> here = ValueNotifier(
    null,
  );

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
  bool _sentNext = false;

  /// The volume asked for last. The engine reports it a moment later, and
  /// steps of a crown come faster than that.
  double? _volumeAsked;
  final Stopwatch _volumeSince = Stopwatch();
  final Stopwatch _since = Stopwatch();

  void start() {
    if (announce) _sub ??= sync.events.listen(_onEvent);
    handoff.session.addListener(_onSession);
    allowed.addListener(_onSession);
    _onSession();
  }

  void dispose() {
    unawaited(_sub?.cancel());
    handoff.session.removeListener(_onSession);
    allowed.removeListener(_onSession);
    _leave();
    here.dispose();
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
    _volumeAsked = null;
    _itemId = null;
    _title = null;
    _sent = null;
    _resend?.cancel();
    _resend = null;
    here.value = null;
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
        _hasNext != _sentNext ||
        s.duration != was.duration ||
        (s.volume - was.volume).abs() >= 1 ||
        jump > const Duration(milliseconds: 1500)) {
      _tell();
    }
  }

  /// The player here knows a next episode.
  bool get _hasNext {
    final info = _media.active?.info;
    return info != null && info.kind == MediaSessionKind.video && info.hasNext;
  }

  void _tell() {
    final s = _engine?.state.value, title = _title;
    if (s == null || title == null) return;
    _sent = s;
    _since
      ..reset()
      ..start();
    _sentNext = _hasNext;
    RemoteState state(String profile) => RemoteState(
      profile: profile,
      title: title.title,
      subtitle: title.subtitle,
      posterUrl: title.poster,
      positionMs: s.position.inMilliseconds,
      durationMs: s.duration.inMilliseconds,
      playing: s.playing,
      rate: s.rate,
      volume: s.volume,
      next: _sentNext,
    );
    here.value = (state: state(''), at: DateTime.now());
    if (!announce) return;
    _announced = true;
    // Read now: the notifier may tell again before the profile is known.
    final now = here.value!.state;
    unawaited(
      _quiet(() async {
        await sync.sendRemote(
          RemoteFrameKind.state,
          now.of(await sync.syncProfile()).encode(),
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
    if (command == null) return;
    unawaited(_quiet(() => _obey(command, frame.deviceId)));
  }

  /// A remote works while a title plays here, for the profile that watches.
  Future<void> _obey(RemoteCommand command, String sender) async {
    if (!allowed.value) return;
    final take = command.button == RemoteButton.take;
    if (_engine == null && !take) return;
    if (command.profile != await sync.syncProfile()) return;
    if (take) return _take(command, sender);
    final id = command.id;
    if (id == null || !_done.contains(id)) {
      if (id != null) _remember(id);
      await run(command);
    }
    // The answer: the remote sees that the key arrived.
    _tell();
  }

  /// Plays here what another device plays (EXT-002). The answer is the
  /// state of the player that opens, or at once `ended`: it cannot.
  Future<void> _take(RemoteCommand c, String sender) async {
    final id = c.id;
    // Sent again while the title opens.
    if (id != null && _done.contains(id)) return;
    if (id != null) _remember(id);
    final item = await _playsOn(c.from);
    if (item != null && await open(item.id, item.positionMs)) return;
    await sync.sendRemote(RemoteFrameKind.ended, '{"v":1}', to: sender);
    if (_engine != null) _tell();
  }

  /// The title [device] plays, in this library, and where it is. Its
  /// heartbeat may still be on the way.
  Future<({String id, int positionMs})?> _playsOn(String? device) async {
    for (var i = 0; i < 4; i++) {
      if (i > 0) await Future<void>.delayed(const Duration(milliseconds: 500));
      await handoff.refreshElsewhere();
      final there = handoff.elsewhere
          .where((p) => p.deviceId == device)
          .firstOrNull;
      final id = there?.itemId;
      if (there != null && id != null) {
        return (id: id, positionMs: there.positionMs);
      }
    }
    return null;
  }

  void _remember(String id) {
    _done.add(id);
    if (_done.length > 32) _done.removeAt(0);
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
        pressKey(LogicalKeyboardKey.arrowUp, PhysicalKeyboardKey.arrowUp);
      case RemoteButton.down:
        pressKey(LogicalKeyboardKey.arrowDown, PhysicalKeyboardKey.arrowDown);
      case RemoteButton.left:
        pressKey(LogicalKeyboardKey.arrowLeft, PhysicalKeyboardKey.arrowLeft);
      case RemoteButton.right:
        pressKey(LogicalKeyboardKey.arrowRight, PhysicalKeyboardKey.arrowRight);
      case RemoteButton.ok:
        pressKey(LogicalKeyboardKey.select, PhysicalKeyboardKey.select);
      case RemoteButton.back:
        if (!pressKey(LogicalKeyboardKey.goBack, PhysicalKeyboardKey.escape)) {
          await navigator.currentState?.maybePop();
        }
      // The player has nothing for a hold yet, and its keys act as soon as
      // they are down: a hold would pause or go back (BUG-257).
      case RemoteButton.okHold || RemoteButton.backHold
          when PlayerScreen.anyOpen.value:
        break;
      case RemoteButton.okHold:
        holdKey(LogicalKeyboardKey.select, PhysicalKeyboardKey.select);
      case RemoteButton.backHold:
        if (!holdKey(LogicalKeyboardKey.goBack, PhysicalKeyboardKey.escape)) {
          await navigator.currentState?.maybePop();
        }
      case RemoteButton.home:
        goHome();
      case RemoteButton.next:
        if (_hasNext) _media.send(MediaSessionCommand.next);
      case RemoteButton.take:
        break; // [_take]: it needs a sender to answer.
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

  /// By then the engine has reported the volume it was given.
  static const _volumeReport = Duration(seconds: 1);

  Future<void> _volume(double by) async {
    final engine = _engine;
    if (engine == null) return;
    final asked = _volumeAsked;
    final from = asked != null && _volumeSince.elapsed < _volumeReport
        ? asked
        : engine.state.value.volume;
    final double to = (from + by).clamp(0, 100);
    _volumeAsked = to;
    _volumeSince
      ..reset()
      ..start();
    await engine.setVolume(to);
  }
}
