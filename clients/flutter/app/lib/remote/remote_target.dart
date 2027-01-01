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
import '../tv_mode/tv_input_signal.dart';
import 'remote_protocol.dart';

/// The state is sent again this often (`pa_sync::remote::RESEND_MS`).
const remoteResend = Duration(seconds: 5);

/// Names of what plays, for the remote.
typedef RemoteTitle = ({String title, String? subtitle, String? poster});

/// Opens the player with an item of this library: at [positionMs], or
/// without it at its newest place. Null: the player was asked for; else why
/// not. Once [wanted] says no, it gives up: something newer opens.
typedef OpenTitle = Future<RemoteNo?> Function(
  String itemId, {
  int? positionMs,
  required bool Function() wanted,
});

/// A question to open a title here, kept to answer its repeats.
class _Ask {
  /// What the asking device was told last.
  RemoteAnswer? told;

  /// How it ended, for [RemoteTarget.openHere].
  final done = Completer<RemoteNo?>();
}

/// The title that opens here now.
class _Opening {
  _Opening(this.itemId, this.before);

  final String itemId;

  /// The player there was before: not the one that was asked for.
  Object? before;

  /// [RemoteTarget.open] has asked for the player.
  bool requested = false;

  /// The file is open; only the family is still to be told.
  bool loaded = false;
  PlayerEngine? engine;

  /// The last position while it played without buffering.
  Duration? at;
  Timer? deadline;

  /// Null: it plays.
  final done = Completer<RemoteNo?>();
}

class RemoteTarget {
  RemoteTarget({
    required this.sync,
    required this.handoff,
    required this.describe,
    required this.navigator,
    required this.goHome,
    required this.allowed,
    required this.open,
    this.gate,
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

  /// Plays a library item here.
  final OpenTitle open;

  /// Why no title may open here now; null: it may.
  final RemoteNo? Function()? gate;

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

  /// Until [_title] was read.
  Future<void> _described = Future.value();
  PlayerEngine? _engine;
  bool _announced = false;

  /// Keys already done, by id.
  final _done = <String>[];

  /// A title that does not play by then did not open (EXT-005).
  static const openLimit = Duration(seconds: 45);

  /// The last questions to open a title, by who asked and the id.
  final _asks = <(String, String), _Ask>{};

  /// Questions are numbered as they come: the newest wins.
  int _number = 0;
  int _newest = 0;
  _Opening? _opening;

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
    _letArrowGo();
    handoff.session.removeListener(_onSession);
    allowed.removeListener(_onSession);
    if (_opening case final o?) _finish(o, RemoteNo.failed);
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
      unawaited(_described = _describe(id));
    }
    _resend ??= Timer.periodic(remoteResend, (_) => _tell());
    // The engine may come after the title was read.
    if (_sent == null) unawaited(_tell());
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
    unawaited(_tell());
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
    if (was == null) {
      unawaited(_tell());
      return;
    }
    final moved = was.playing ? _since.elapsed * was.rate : Duration.zero;
    final jump = (s.position - was.position - moved).abs();
    if (s.playing != was.playing ||
        s.rate != was.rate ||
        _hasNext != _sentNext ||
        s.duration != was.duration ||
        (s.volume - was.volume).abs() >= 1 ||
        jump > const Duration(milliseconds: 1500)) {
      unawaited(_tell());
    }
  }

  /// The player here knows a next episode.
  bool get _hasNext {
    final info = _media.active?.info;
    return info != null && info.kind == MediaSessionKind.video && info.hasNext;
  }

  /// Tells what the player does; done once the family was told.
  Future<void> _tell() {
    final s = _engine?.state.value, title = _title;
    if (s == null || title == null) return Future.value();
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
    if (!announce) return Future.value();
    _announced = true;
    // Read now: the notifier may tell again before the profile is known.
    final now = here.value!.state;
    return _quiet(() async {
      await sync.sendRemote(
        RemoteFrameKind.state,
        now.of(await sync.syncProfile()).encode(),
      );
    });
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
    if (command.button == RemoteButton.open) return _asked(command, sender);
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
    await _tell();
  }

  /// Plays here what another device plays (EXT-002). The answer is the
  /// state of the player that opens, or `ended`: it cannot.
  Future<void> _take(RemoteCommand c, String sender) async {
    final id = c.id;
    // Sent again while the title opens.
    if (id != null && _done.contains(id)) return;
    if (id != null) _remember(id);
    final number = ++_number;
    final item = await _playsOn(c.from);
    if (item != null &&
        await _play(item.id, number, positionMs: item.positionMs) == null) {
      return;
    }
    await sync.sendRemote(RemoteFrameKind.ended, '{"v":1}', to: sender);
    await _tell();
  }

  // ---- opening a title (EXT-005)

  /// Another device asks to play a title here. It is told at once whether
  /// the title opens, and later whether it plays; before that the source is
  /// not read, so a sleeping disk does not look like a silent device.
  Future<void> _asked(RemoteCommand c, String sender) async {
    final id = c.id, key = c.key;
    if (id == null || key == null) return;
    if (_asks[(sender, id)] case final known?) {
      // The answer was lost, or there is none yet.
      if (known.told case final told?) await _say(sender, told);
      return;
    }
    final ask = _keep(sender, id);
    final number = ++_number;
    Future<void> say(RemoteAnswerAt at, [RemoteNo? why]) =>
        _say(sender, ask.told = RemoteAnswer(id, at, why: why));

    if (!allowed.value) return say(RemoteAnswerAt.no, RemoteNo.disabled);
    final closed = gate?.call();
    if (closed != null) return say(RemoteAnswerAt.no, closed);
    final String? item;
    try {
      if (c.profile != await sync.syncProfile()) {
        return await say(RemoteAnswerAt.no, RemoteNo.profile);
      }
      item = await sync.itemByKeys(key, c.aliases);
    } catch (e) {
      debugPrint('Remote: title not looked up: $e');
      return say(RemoteAnswerAt.no, RemoteNo.failed);
    }
    if (item == null) return say(RemoteAnswerAt.no, RemoteNo.notFound);
    unawaited(say(RemoteAnswerAt.opening));
    final no = await _play(item, number);
    await say(no == null ? RemoteAnswerAt.playing : RemoteAnswerAt.no, no);
  }

  Future<void> _say(String to, RemoteAnswer answer) => _quiet(
    () => sync.sendRemote(
      RemoteFrameKind.command,
      answer.encode(id: newRemoteId()),
      to: to,
    ),
  );

  _Ask _keep(String sender, String id) {
    final ask = _asks[(sender, id)] = _Ask();
    if (_asks.length > 32) _asks.remove(_asks.keys.first);
    return ask;
  }

  /// Plays [itemId] on this very device for the user's watch, without
  /// frames. Null: it plays. [RemoteNo.opening] after [limit]: ask again
  /// with the same [id], nothing opens twice.
  Future<RemoteNo?> openHere(
    String itemId, {
    required String id,
    required Duration limit,
  }) {
    final known = _asks[('', id)];
    final ask = known ?? _keep('', id);
    if (known == null) {
      final closed = gate?.call();
      if (closed != null) {
        ask.done.complete(closed);
      } else {
        ask.done.complete(_play(itemId, ++_number));
      }
    }
    return ask.done.future.timeout(limit, onTimeout: () => RemoteNo.opening);
  }

  /// The one queue of [_take], [_asked] and [openHere]: null once [itemId]
  /// plays here, else why it does not. The newest [number] wins; the same
  /// title is never opened twice.
  Future<RemoteNo?> _play(String itemId, int number, {int? positionMs}) {
    final now = _opening;
    final older = number < _newest;
    if (!older) _newest = number;
    if (now?.itemId == itemId) return now!.done.future;
    // What plays may go on for an older one, but not in place of a newer.
    if (older && (now != null || handoff.playingItemId != itemId)) {
      return Future.value(RemoteNo.failed);
    }
    if (now != null) _finish(now, RemoteNo.failed);
    final o = _opening = _Opening(itemId, handoff.player);
    o.deadline = Timer(openLimit, () => _finish(o, RemoteNo.failed));
    unawaited(_open(o, positionMs));
    return o.done.future;
  }

  Future<void> _open(_Opening o, int? positionMs) async {
    try {
      final engine = handoff.playingItemId == o.itemId ? handoff.engine : null;
      final s = engine?.state.value;
      if (engine != null && s != null && s.error == null && !s.completed) {
        // It plays here already.
        o.before = null;
        if (positionMs != null) {
          await engine.seek(Duration(milliseconds: positionMs));
        }
        if (!s.playing) await engine.play();
      } else {
        final no = await open(
          o.itemId,
          positionMs: positionMs,
          wanted: () => identical(o, _opening),
        );
        if (no != null) return _finish(o, no);
      }
    } catch (e) {
      debugPrint('Remote: title not opened: $e');
      return _finish(o, RemoteNo.failed);
    }
    if (!identical(o, _opening)) return;
    o.requested = true;
    handoff.session.addListener(_check);
    _check();
  }

  /// Follows the player that was asked for until its file is open.
  void _check() {
    final o = _opening;
    if (o == null || !o.requested || o.loaded) return;
    final item = handoff.playingItemId;
    if (item == null || identical(handoff.player, o.before)) {
      // Closed before the file opened, or not there yet.
      if (o.engine != null) _finish(o, RemoteNo.failed);
      return;
    }
    // Somebody started another title here by hand.
    if (item != o.itemId) return _finish(o, RemoteNo.failed);
    final engine = handoff.engine;
    if (engine == null) return;
    if (!identical(engine, o.engine)) {
      o.engine?.state.removeListener(_check);
      o.engine = engine..state.addListener(_check);
    }
    final s = engine.state.value;
    if (s.error != null) return _finish(o, RemoteNo.failed);
    if (s.duration > Duration.zero || _moves(o, s)) {
      o.loaded = true;
      unawaited(_loaded(o));
    }
  }

  /// A file without a known length plays: its position goes on. The jump to
  /// the place where it starts does not count.
  static bool _moves(_Opening o, EngineState s) {
    final last = o.at;
    o.at = s.playing && !s.buffering ? s.position : null;
    if (o.at == null || last == null) return false;
    final step = s.position - last;
    return step > Duration.zero && step < const Duration(seconds: 5);
  }

  /// The family hears what plays before the one that asked hears «playing».
  Future<void> _loaded(_Opening o) async {
    await _described.timeout(const Duration(seconds: 1), onTimeout: () {});
    await _tell();
    _finish(o, null);
  }

  void _finish(_Opening o, RemoteNo? no) {
    if (o.done.isCompleted) return;
    o.deadline?.cancel();
    o.engine?.state.removeListener(_check);
    if (identical(o, _opening)) {
      handoff.session.removeListener(_check);
      _opening = null;
    }
    o.done.complete(no);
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

  /// The arrow the phone holds down over a film: a key of its own, down until
  /// the repeats stay away, so the film runs as under a real remote (DSN-068).
  KeyPair? _arrow;
  Timer? _arrowEnd;

  /// The repeats come every 160 ms; a busy network may hold some back.
  static const _arrowGap = Duration(milliseconds: 600);

  void _holdArrow(KeyPair key) {
    final (logical, physical) = key;
    if (_arrow != key) {
      _letArrowGo();
      _arrow = key;
      sendKeyEvent(
        KeyDownEvent(
          physicalKey: physical,
          logicalKey: logical,
          timeStamp: Duration.zero,
        ),
      );
    }
    sendKeyEvent(
      KeyRepeatEvent(
        physicalKey: physical,
        logicalKey: logical,
        timeStamp: Duration.zero,
      ),
    );
    _arrowEnd?.cancel();
    _arrowEnd = Timer(_arrowGap, _letArrowGo);
  }

  void _letArrowGo() {
    _arrowEnd?.cancel();
    _arrowEnd = null;
    final key = _arrow;
    if (key == null) return;
    _arrow = null;
    sendKeyEvent(
      KeyUpEvent(
        physicalKey: key.$2,
        logicalKey: key.$1,
        timeStamp: Duration.zero,
      ),
    );
  }

  /// Does [c] here.
  Future<void> run(RemoteCommand c) async {
    final engine = _engine;
    // DSN-061: a button of the phone is input like any other.
    TvInputSignal.instance.report();
    final arrow = switch (c.button) {
      RemoteButton.left => (
        LogicalKeyboardKey.arrowLeft,
        PhysicalKeyboardKey.arrowLeft,
      ),
      RemoteButton.right => (
        LogicalKeyboardKey.arrowRight,
        PhysicalKeyboardKey.arrowRight,
      ),
      _ => null,
    };
    if (arrow != null && c.held && PlayerScreen.anyOpen.value) {
      return _holdArrow(arrow);
    }
    _letArrowGo();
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
      case RemoteButton.take || RemoteButton.open:
        break; // [_take], [_asked]: they need a sender to answer.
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
