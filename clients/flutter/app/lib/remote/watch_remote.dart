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
//
// EXT-005: the pages of the library (watch_library.dart) and `start`, which
// opens a title on a device of the family or here. «Nothing plays» is said
// only once it is known; the privacy fields are said at once.
//
// EXT-003: `notice`, a button of a notification about a title or a channel
// (ios/Runner/NoticeActions.swift), pressed on the iPhone or on the watch.

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../l10n/l10n.dart';
import '../sync/device_sync.dart';
import 'remote_controller.dart';
import 'remote_island.dart';
import 'remote_protocol.dart';
import 'remote_target.dart';
import 'watch_library.dart';

/// What the watch was told last.
enum _Told { nothing, player, idle, unknown }

/// The time Swift gives for an answer (`leftMs`), from now on.
class _Deadline {
  _Deadline(Object? leftMs)
    : _total = Duration(
        milliseconds: leftMs is int ? leftMs.clamp(0, _most) : _most,
      );

  static const _most = 22000;

  /// On the way back to Swift.
  static const _way = Duration(milliseconds: 300);

  final Duration _total;
  final _since = Stopwatch()..start();

  /// What is left before [spare].
  Duration left([Duration spare = _way]) {
    final d = _total - _since.elapsed - spare;
    return d.isNegative ? Duration.zero : d;
  }
}

/// One press of «play» on the watch, with its repeats.
class _Start {
  _Start(this.turn, this.attempt, this.id, this.device, {this.awake = false});

  final int turn;
  final String attempt;
  final String id;
  final String device;

  /// The family was woken for this press already.
  final bool awake;

  /// The work of the repeat that came first.
  Future<Map<String, Object?>>? running;

  /// Another title was chosen on the watch.
  final dropped = Completer<void>();
}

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

  /// The library for the watch; set by AppServices before [start].
  WatchLibrary? library;

  /// `scope`, `keep` and `locked`; null: not read yet.
  Map<String, Object?>? _privacy;
  bool _reading = false;
  bool _readAgain = false;

  /// The [_privacy] the watch has.
  String _door = '';
  _Told _told = _Told.nothing;

  /// Sync has started, or failed to.
  final _family = Completer<void>();

  /// The family had time to say what plays: silence is an answer.
  bool _settled = false;
  Timer? _settling;

  _Start? _starting;
  int _turn = 0;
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
    library?.changes.addListener(_onDoor);
    // Swift shows it when Dart cannot be asked (EXT-003).
    unawaited(_call('ready', {'fallback': ?library?.l10n.noticeOpenOnPhone}));
    _onDoor();
    _onChange();
  }

  /// Sync has started or failed to: what needs the family goes on. After
  /// [settleTime] in front of the user nothing heard means nothing plays.
  void familyStarted() {
    if (_disposed || _family.isCompleted) return;
    _family.complete();
    if (!_running) return;
    var seconds = 0;
    _settling = Timer.periodic(const Duration(seconds: 1), (_) {
      seconds = _asleep() ? 0 : seconds + 1;
      if (seconds >= settleTime.inSeconds) _settle();
    });
  }

  static const settleTime = Duration(seconds: 6);

  void _settle() {
    _settling?.cancel();
    _settling = null;
    if (_settled) return;
    _settled = true;
    _tell();
  }

  /// The family is ready within [time].
  Future<bool> _ready(_Deadline time) async {
    if (_family.isCompleted) return true;
    try {
      await _family.future.timeout(time.left(const Duration(seconds: 1)));
      return true;
    } on TimeoutException {
      return false;
    }
  }

  void _onDoor() => unawaited(_readPrivacy());

  Future<void> _readPrivacy() async {
    final library = this.library;
    if (library == null) return;
    if (_reading) {
      _readAgain = true;
      return;
    }
    _reading = true;
    try {
      do {
        _readAgain = false;
        final privacy = await library.privacy();
        if (!_running) return;
        _privacy = privacy;
        _tell();
      } while (_readAgain);
    } finally {
      _reading = false;
    }
  }

  void dispose() {
    _disposed = true;
    _phone?.here.removeListener(_onChange);
    _phone = null;
    _settling?.cancel();
    if (!_running) return;
    _running = false;
    library?.changes.removeListener(_onDoor);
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
  /// what has a screen for a film and can be reached now. What plays
  /// comes first, then the biggest screen. [start]: where a title could be
  /// started; other phones are not, this one is while it is in front.
  List<Map<String, Object?>> _devices(
    List<RemotePlayer> players, {
    bool start = false,
  }) {
    final playing = {for (final p in players) p.deviceId};
    bool offered(SyncDevice d) => switch (d.kind) {
      SyncDeviceKind.phone ||
      SyncDeviceKind.server => !start && playing.contains(d.id),
      _ => d.reachable || playing.contains(d.id),
    };
    final all = [
      for (final d in remote.sync.devices())
        if (!d.thisDevice && offered(d)) (d.id, d.name, d.kind),
      if (playing.contains(_myId) || start && _phone != null && !_asleep())
        (_myId, _me?.name ?? 'iPhone', SyncDeviceKind.phone),
    ];
    const order = [
      SyncDeviceKind.tv,
      SyncDeviceKind.desktop,
      SyncDeviceKind.tablet,
    ];
    int rank((String, String, SyncDeviceKind) d) {
      final i = order.indexOf(d.$3);
      return (playing.contains(d.$1) ? 0 : 10) + (i < 0 ? order.length : i);
    }

    return [
      for (final (id, name, kind) in all..sort((a, b) => rank(a) - rank(b)))
        {
          'id': id,
          'name': name,
          'kind': kind.name,
          'plays': playing.contains(id),
        },
    ];
  }

  void _onChange() => _tell();

  /// [sure]: the devices were asked just now, silence is an answer.
  void _tell({bool sure = false}) {
    if (!_running) return;
    final privacy = _privacy;
    // It is on the way, and [_readPrivacy] tells then.
    if (library != null && privacy == null) return;
    final door = '${privacy ?? ''}';
    final players = _players;
    final p = _current(players);
    if (p == null) {
      // Without connections silence says nothing.
      final deaf = _asleep() && (remote.fellSilent || _told != _Told.player);
      if (!_settled || !sure && (_asking > 0 || deaf)) {
        // Only for the sake of privacy, which never waits.
        if (privacy == null || privacy.isEmpty || door == _door) return;
        _told = _Told.unknown;
        _door = door;
        _shown = null;
        unawaited(_call('show', {'unknown': true, ...privacy}));
        return;
      }
      final devices = _devices(players);
      final shown = (devices.join(), door);
      if (_told == _Told.idle && shown == _shown) return;
      _told = _Told.idle;
      _door = door;
      _shown = shown;
      unawaited(_call('show', {'idle': true, 'devices': devices, ...?privacy}));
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
      door,
    );
    if (shown == _shown && (start - _shownStart).abs() < 1500) return;
    _told = _Told.player;
    _door = door;
    _shown = shown;
    _shownStart = start;
    unawaited(
      _call('show', {
        'device': p.deviceId,
        'name': p.deviceName ?? '',
        'title': open ? s.title : p.deviceName ?? '',
        'subtitle': ?(open ? s.subtitle : null),
        'posMs': p.positionAt(remote.now),
        'durMs': s.durationMs,
        'playing': s.playing,
        'rate': s.rate,
        'volume': s.volume.round(),
        'next': s.next,
        'devices': devices,
        ...?privacy,
      }),
    );
  }

  Future<Object?> _onCall(MethodCall call) async {
    final args = call.arguments is Map ? call.arguments as Map : const {};
    final time = _Deadline(args['leftMs']);
    try {
      switch (call.method) {
        case 'refresh' || 'key' || 'select':
          return await _control(call.method, args, time);
        case 'devices':
          return await _whereTo(time);
        case 'start':
          return await _start(args, time);
        case 'notice':
          return await _notice(args, time);
      }
      final library = this.library;
      if (library == null) return _no('starting');
      final answer = await library
          .answer(call.method, args)
          .timeout(time.left(), onTimeout: () => _no('starting'));
      return answer ?? {'ok': false};
    } catch (e) {
      // The text of an error may hold a path or a title.
      debugPrint('Watch remote: ${call.method} failed: ${e.runtimeType}');
      return _no('starting');
    }
  }

  static Map<String, Object?> _no(String why) => {'ok': false, 'no': why};

  static Map<String, Object?> _refused(RemoteNo why) => {
    'ok': false,
    'no': 'refused',
    'why': why.wire,
  };

  /// The remote itself: true when it was done.
  Future<bool> _control(String method, Map args, _Deadline time) async {
    var done = false, asked = false;
    _asking++;
    try {
      if (await _ready(time)) {
        done = await _obey(method, args).timeout(time.left());
        asked = true;
        if (method == 'refresh') _settle();
      }
    } catch (e) {
      // Out of time or not sent: the watch asks again.
      debugPrint('Watch remote: $method failed: ${e.runtimeType}');
    } finally {
      _asking--;
    }
    // A watch whose key did nothing has to see what is true now.
    if (!done) _shown = null;
    _tell(sure: asked && _asking == 0);
    return done;
  }

  Future<bool> _obey(String method, Map args) async {
    final device = args['device'];
    switch (method) {
      case 'refresh':
        if (_slept) await remote.freshen();
        return true;
      case 'key' when device is String:
        final ms = args['ms'], times = args['times'];
        final command = RemoteIsland.keyOf(
          '${args['key']}',
          ms is int ? ms : null,
        );
        if (command == null) return false;
        return _press(device, command, times is int ? times : 1);
      case 'select' when device is String:
        return _select(device);
    }
    return false;
  }

  // ---- starting a title (EXT-005)

  Future<Map<String, Object?>> _whereTo(_Deadline time) async {
    final library = this.library;
    if (library == null) return _no('starting');
    if (library.gate case final no?) return _no(no);
    if (!await _ready(time)) return _no('starting');
    if (_slept) await _wake(time);
    final last = await library.lastDevice();
    if (library.gate case final no?) return _no(no);
    final devices = _devices(_players, start: true);
    final to =
        devices.where((d) => d['plays'] == true).firstOrNull ??
        devices.where((d) => d['id'] == last).firstOrNull ??
        devices.firstOrNull;
    final chosen = to?['id'];
    return {
      'ok': true,
      'page': {'devices': devices, 'chosen': ?chosen},
    };
  }

  /// Connects to the family again. An app that has just started has its
  /// connections already, but not yet the devices: they get the same time.
  Future<void> _wake(_Deadline time) async {
    final left = time.left(const Duration(seconds: 1));
    const most = Duration(seconds: 3);
    final limit = left < most ? left : most;
    final since = Stopwatch()..start();
    await remote.wakeFamily(limit: limit);
    bool alone() {
      final others = remote.sync.devices().where((d) => !d.thisDevice);
      return others.isNotEmpty && !others.any((d) => d.reachable);
    }

    while (alone() && since.elapsed < limit) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  /// The watch repeats `start` with the same `try` until the last word; a
  /// repeat joins the work, another `try` takes its place.
  Future<Map<String, Object?>> _start(
    Map args,
    _Deadline time, {
    bool awake = false,
  }) async {
    final library = this.library;
    if (library == null) return _no('starting');
    if (library.gate case final no?) return _no(no);
    final id = args['id'], device = args['device'], attempt = args['try'];
    if (id is! String ||
        device is! String ||
        attempt is! String ||
        attempt.isEmpty ||
        attempt.length > 64) {
      return _no('gone');
    }
    // A repeat is not looked up again: a film that has just opened may have
    // left the lists of the «just watch» mode.
    if (_starting?.attempt != attempt) {
      final turn = ++_turn;
      final item = await library
          .startable(id)
          .timeout(time.left(const Duration(seconds: 1)));
      if (library.gate case final no?) return _no(no);
      if (item == null) return _no('gone');
      if (item.unplayable != null) return _refused(RemoteNo.unplayable);
      final now = _starting;
      if (now?.attempt != attempt) {
        // A newer press was looked up faster.
        if (now != null && now.turn > turn) return _refused(RemoteNo.failed);
        now?.dropped.complete();
        _starting = _Start(turn, attempt, id, device, awake: awake);
      }
    }
    final s = _starting!;
    final work = s.running ??= _open(s, library, time).whenComplete(() {
      s.running = null;
    });
    return Future.any([
      work,
      s.dropped.future.then((_) => _refused(RemoteNo.failed)),
    ]).timeout(time.left(), onTimeout: () => _no('opening'));
  }

  /// Swift needs an answer this long before its time is up.
  static const _startSpare = Duration(milliseconds: 2500);

  Future<Map<String, Object?>> _open(
    _Start s,
    WatchLibrary library,
    _Deadline time,
  ) async {
    try {
      // The id of this iPhone may change when the family is known.
      final here = s.device == _myId;
      final RemoteNo? no;
      if (here) {
        final phone = _phone;
        if (phone == null) return _no('starting');
        if (library.gate case final closed?) return _no(closed);
        no = await phone.openHere(
          s.id,
          id: s.attempt,
          limit: time.left(_startSpare),
        );
      } else {
        if (!await _ready(time)) return _no('starting');
        if (_slept && !s.awake) await _wake(time);
        if (!remote.sync.devices().any(
          (d) => d.id == s.device && !d.thisDevice,
        )) {
          return _refused(RemoteNo.offline);
        }
        final title = await remote.sync.itemKeys(s.id);
        if (title == null) return _refused(RemoteNo.noKey);
        if (library.gate case final closed?) return _no(closed);
        no = await _ask(s, title, time);
      }
      if (s.dropped.isCompleted) return _refused(RemoteNo.failed);
      if (no != null) {
        final again = no == RemoteNo.opening || no == RemoteNo.starting;
        return again ? _no(no.wire) : _refused(no);
      }
      _picked = s.device;
      unawaited(library.startedOn(s.device));
      await _heard(s.device, time);
      _tell();
      return {'ok': true};
    } catch (e) {
      debugPrint('Watch remote: title not started: ${e.runtimeType}');
      return _refused(RemoteNo.failed);
    }
  }

  /// Asks in short calls, which go on with the same question
  /// ([RemoteController.askToOpen]): once another title is chosen on the
  /// watch, this one is not asked for again.
  Future<RemoteNo?> _ask(_Start s, ItemKeys title, _Deadline time) async {
    RemoteNo? no = RemoteNo.starting;
    while (!s.dropped.isCompleted && !_disposed) {
      final left = time.left(_startSpare);
      if (left == Duration.zero) return no;
      const part = RemoteController.askAgain;
      final said = await remote.askToOpen(
        s.device,
        title,
        id: s.attempt,
        limit: left < part ? left : part,
      );
      if (said != RemoteNo.opening && said != RemoteNo.starting) return said;
      no = said;
    }
    return RemoteNo.failed;
  }

  /// Waits a moment for the player of [device].
  Future<void> _heard(String device, _Deadline time) async {
    final since = Stopwatch()..start();
    final left = time.left(const Duration(milliseconds: 500));
    const most = Duration(seconds: 2);
    while (!_players.any((p) => p.deviceId == device) &&
        since.elapsed < (left < most ? left : most)) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }

  // ---- buttons of a notification (EXT-003)

  /// `ok`, or with it `say`: the one line of the notification that takes the
  /// place of the old one. `bare`: that one names no title.
  Future<Map<String, Object?>> _notice(Map args, _Deadline time) async {
    final library = this.library;
    if (library == null || library.gate == 'starting') return _no('starting');
    if (args case {'do': 'mute', 'login': final String login}) {
      await library.muteChannel(login);
      return {'ok': true};
    }
    if (args case {
      'do': 'tv',
      'id': final String id,
      'scope': final String scope,
      'try': final String attempt,
    }) {
      return _onTv(library, id, scope, attempt, time);
    }
    return {'ok': false};
  }

  Future<Map<String, Object?>> _onTv(
    WatchLibrary library,
    String id,
    String scope,
    String attempt,
    _Deadline time,
  ) async {
    final l = library.l10n;
    // The device is a TV here, and nobody confirms it.
    Future<Map<String, Object?>> say(
      Map<String, Object?> no, {
      String device = '',
      String? text,
    }) async {
      final privacy = await library.privacy();
      final why = no['no'];
      return {
        ...no,
        'say':
            text ??
            switch (why) {
              'refused' => refusalText(l, no['why'] as String?, device),
              'opening' => l.noticeTvSlow(device),
              'gone' => l.noticeTitleGone,
              _ => l.noticeOpenOnPhone,
            },
        if (why == 'gone' ||
            privacy['keep'] != true ||
            privacy['scope'] != scope)
          'bare': true,
      };
    }

    if (library.gate case final no?) return say(_no(no));
    // The notice of another profile.
    if ((await library.privacy())['scope'] != scope) return say(_no('gone'));
    if (await library.startable(id) == null) return say(_no('gone'));
    if (!await _ready(time)) return say(_no('starting'));
    if (_slept) await _wake(time);
    final devices = _devices(_players, start: true);
    final tv = noticeTv(devices, last: await library.lastDevice());
    if (tv == null) {
      return say(_refused(RemoteNo.offline), text: l.noticeTvNone);
    }
    final name = devices.firstWhere((d) => d['id'] == tv)['name']! as String;
    final done = await _start(
      {'id': id, 'device': tv, 'try': attempt},
      time,
      awake: true,
    );
    // Another title was asked for since: that one has the last word, and
    // «cannot open the file» would not be true of this one.
    if (done['why'] == RemoteNo.failed.wire && _starting?.attempt != attempt) {
      return {'ok': true};
    }
    return done['ok'] == true ? done : say(done, device: name);
  }

  /// The TV for a press nobody confirms: the last one, one that plays
  /// nothing, the first one. Never a computer: the button says «TV».
  @visibleForTesting
  static String? noticeTv(List<Map<String, Object?>> devices, {String? last}) {
    final tvs = devices.where((d) => d['kind'] == SyncDeviceKind.tv.name);
    final to =
        tvs.where((d) => d['id'] == last).firstOrNull ??
        tvs.where((d) => d['plays'] != true).firstOrNull ??
        tvs.firstOrNull;
    return to?['id'] as String?;
  }

  /// The five texts of docs/design/watch/contract.md §1.7.
  @visibleForTesting
  static String refusalText(AppLocalizations l, String? why, String device) {
    final no = RemoteNo.values.where((n) => n.wire == why).firstOrNull;
    return switch (no) {
      RemoteNo.notFound || RemoteNo.noKey => l.noticeTvNoFile(device),
      RemoteNo.background ||
      RemoteNo.locked ||
      RemoteNo.picker ||
      RemoteNo.profile ||
      RemoteNo.notReady => l.noticeTvOpenThere(device),
      RemoteNo.disabled => l.noticeTvDisabled(device),
      RemoteNo.offline || RemoteNo.silent => l.noticeTvSilent(device),
      _ => l.noticeTvCannotOpen(device),
    };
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
