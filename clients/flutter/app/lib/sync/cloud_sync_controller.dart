// SPDX-License-Identifier: MPL-2.0
//
// SUB-012, SYNC-022: runs cloud sync rounds (Kinolune+). The core keeps the
// journals and seals them with the family key; this controller only decides
// when a round runs and hands it a `sync` service token of the signed-in
// account:
//
// - right after a change made here; changes in a row share a round;
// - when the backend says that another device wrote. While the app is in
//   front it keeps one request open on which the backend sends a number and,
//   when it is certain, which files changed (SYNC-025): the round reads
//   those and lists nothing;
// - when turned on, when the app comes to the front, and every few minutes,
//   whatever the two above do: the fallback.
//
// Rounds of the first two start at least [CloudSyncController.gap] apart
// (BUG-246): the server counts the requests of all devices of an account
// together, and a film that plays is a change every second. A server that is
// busy is left alone as long as it says, the event stream too, and then
// asked less often.
//
// Without Kinolune+ (or its read-only month) not one request goes out.
//
// SUB-039: the same open request carries the remote for devices away from
// home: who else listens and the sealed frames go to the core, what the core
// made ready is posted. That needs no cloud sync, only Kinolune+, a family
// and the app in front, or awake for a moment because the watch woke it.
//
// SUB-043: the same for a new device that asks the others of the account to
// let it in ([CloudSyncController.searching]), which has no family yet. And
// cloud sync goes on by itself for a subscriber with a second device; what
// happened is said once ([CloudSyncController.news]).
//
// SUB-051: before all that the account and the devices of the person come
// together ([CloudSyncController.step]): whoever signs in with Kinolune+ has
// everything at once, while the other devices are off.
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/widgets.dart';

import '../account/account_backend.dart';
import '../account/account_controller.dart';
import '../offline/network_watch.dart'
    show listenConnectivity, offlineNetworkOf;
import '../offline/offline_downloads.dart' show OfflineNetwork;
import '../services/preferences.dart';
import 'device_sync.dart';
import 'sync_pace.dart' show syncForeground;

class CloudSyncController extends ChangeNotifier {
  CloudSyncController({
    required this.sync,
    required this.accountId,
    required this.syncToken,
    required this.baseUrl,
    this.allowed = _always,
    this.events,
    this.remoteAllowed = _never,
    this.postRemote,
    this.postJoin,
    this.preferences,
    this.refused,
    this.account,
    this.every = const Duration(minutes: 5),
    this.settle = const Duration(milliseconds: 300),
    this.gap = const Duration(milliseconds: 1500),
    this.retry = const Duration(seconds: 5),
    this.awakeFor = const Duration(seconds: 30),
    this.retryMax = const Duration(minutes: 1),
    this.retryMaxReachable = const Duration(seconds: 15),
    this.lookAgain = const Duration(seconds: 12),
    Duration Function()? elapsed,
  }) : _elapsed = elapsed ?? _uptime {
    _changes = sync.events.listen((e) {
      switch (e.kind) {
        case SyncEventKind.cloudPending:
          _changed();
        // The family's key came: what waited for it can go.
        case SyncEventKind.paired || SyncEventKind.devicesChanged:
          if (_state.error == FolderSyncError.unpaired) _changed();
          _listen();
          unawaited(byItself());
        case SyncEventKind.remoteAway:
          if (e.payload case final body?) _post(body);
        case SyncEventKind.joinAway:
          if (e.payload case final body?) unawaited(_postJoin(body));
        case SyncEventKind.reconnecting:
          _awake();
        default:
      }
    });
    account?.addListener(_accountChanged);
  }

  /// With the app's account: its id, its backend and its service tokens.
  factory CloudSyncController.forAccount(
    DeviceSync sync,
    AccountController account, {
    Duration every = const Duration(minutes: 5),
    Preferences? preferences,
  }) => CloudSyncController(
    sync: sync,
    accountId: () => account.account?.id,
    syncToken: () async => (await account.serviceToken('sync')).token,
    baseUrl: () => account.backendUrl,
    allowed: () => account.cloudAllowed,
    events: account.syncEvents,
    remoteAllowed: () => account.remoteAwayAllowed,
    postRemote: (body) => account.paidRequest(
      'sync',
      method: 'POST',
      path: 'v1/sync/remote',
      body: utf8.encode(body),
    ),
    postJoin: (body) => account.paidRequest(
      'sync',
      method: 'POST',
      path: 'v1/sync/join',
      body: utf8.encode(body),
    ),
    preferences: preferences,
    refused: () {
      account.dropServiceToken('sync');
      unawaited(account.refresh());
    },
    account: account,
    every: every,
  );

  static bool _always() => true;
  static bool _never() => false;

  /// Time that never jumps.
  static Duration _uptime() => _clock.elapsed;
  static final _clock = Stopwatch()..start();
  final Duration Function() _elapsed;

  final DeviceSync sync;

  /// The signed-in account, null when signed out.
  final String? Function() accountId;

  /// A fresh `sync` service token; throws [AccountException].
  final Future<String> Function() syncToken;

  /// The backend, null when this build has none.
  final Uri? Function() baseUrl;

  /// Whether the account may use the cloud now; asked before any request.
  final bool Function() allowed;

  /// The event stream of the account; with `peer`, this device's id in its
  /// family, also the remote (SUB-039). Null: only the rounds every [every].
  final Stream<CloudEvent> Function({String? peer})? events;

  /// Whether the remote may reach devices away from home now.
  final bool Function() remoteAllowed;

  /// Posts a sealed frame of the remote; throws [AccountException].
  final Future<void> Function(String body)? postRemote;

  /// Posts a frame of a device that joins away from home (SUB-043).
  final Future<void> Function(String body)? postJoin;

  /// Keeps [news] until it was read.
  Preferences? preferences;

  /// The backend refused the account (a ban, Kinolune+ ended): ask it what
  /// happened.
  final VoidCallback? refused;

  /// What tells that the account changed ([allowed], [accountId]).
  final Listenable? account;
  final Duration every;

  /// How long a first change waits for the ones right behind it.
  final Duration settle;

  /// From the start of a round to the next one because of a change here or
  /// elsewhere. A film that plays on one of three open devices costs the
  /// account three requests per [gap].
  final Duration gap;

  /// The first wait after a failed round or a lost event stream; doubles up
  /// to [retryMax] with the app in front, to [retryMaxReachable] while the
  /// event stream shows that the server is there, to [every] otherwise and
  /// after what does not pass by itself (a full cloud, a refusal).
  final Duration retry;
  final Duration retryMax;
  final Duration retryMaxReachable;

  /// While another device has to be opened first ([AccountStep.waiting]):
  /// how often this one looks whether it was.
  final Duration lookAgain;

  /// How long the stream stays open for a phone that the watch woke.
  final Duration awakeFor;

  CloudSyncState _state = CloudSyncState.off;
  CloudSyncState get state => _state;

  /// Why the last round could not start (`plus_required`,
  /// `not_configured`, `network`…), null when it ran.
  String? _blocked;
  String? get blocked => _blocked;

  bool _busy = false;
  bool get busy => _busy;

  late final StreamSubscription<SyncEvent> _changes;
  Timer? _timer;
  Timer? _due;
  Duration _dueAt = Duration.zero;
  Timer? _retrying;
  int _failures = 0;

  /// Whether the last failure may pass by itself.
  bool _passing = true;

  /// When the last round started.
  Duration? _started;

  /// The server is busy: no round before this.
  Duration _busyUntil = Duration.zero;

  /// How much slower than [gap] the rounds go since the server was busy.
  int _slower = 1;
  static const _slowerMax = 8;

  /// How long. A server that names the files also says to the second how
  /// long to wait: after that it has room again. An older one may not.
  Duration get _slowerFor =>
      _names ? const Duration(minutes: 2) : const Duration(minutes: 10);
  bool _names = false;

  /// The wait when a busy server does not say how long (as in the core).
  static const _busyFor = Duration(seconds: 15);

  /// Something happened during a round: one more after it.
  bool _again = false;

  /// The next round looks at everything, whatever the stream said.
  bool _full = true;
  bool _disposed = false;
  bool _foreground = true;

  StreamSubscription<CloudEvent>? _remote;

  /// Whom the open stream takes the remote's frames for, null: nobody.
  String? _peer;
  Timer? _sleep;

  /// When the app left the front, and how long after it a change may be the
  /// last thing it gets to send: the pace does not count then. An app that
  /// still runs later (a film in a minimized window) keeps the pace.
  Duration _left = Duration.zero;
  static const _leaving = Duration(seconds: 5);

  Timer? _reconnect;
  int _lost = 0;
  int? _seen;

  /// The last number of the stream that is open now.
  int? _heard;

  /// The files named since the last round began, up to the number
  /// [_changedTo]; null after a number that came without them.
  SyncChanged? _changedFiles;
  int? _changedTo;

  /// Whether the event stream is open.
  @visibleForTesting
  bool get listening => _remote != null;

  bool get _can =>
      !_disposed &&
      _state.enabled &&
      baseUrl() != null &&
      accountId() != null &&
      allowed();

  bool _searching = false;

  /// This device has no family yet and shows that it looks for the person's
  /// other ones (SUB-043): the stream brings their answers.
  set searching(bool on) {
    if (on == _searching || _disposed) return;
    _searching = on;
    _listen();
  }

  /// This device's id in its family while the remote reaches it here.
  String? get _remotePeer {
    if (_searching &&
        !_disposed &&
        postJoin != null &&
        baseUrl() != null &&
        accountId() != null &&
        allowed() &&
        !sync.paired &&
        sync.deviceId.isNotEmpty) {
      return sync.deviceId;
    }
    if (_disposed ||
        postRemote == null ||
        baseUrl() == null ||
        accountId() == null ||
        !remoteAllowed() ||
        !sync.paired) {
      return null;
    }
    for (final d in sync.devices()) {
      if (d.thisDevice) return d.id;
    }
    return null;
  }

  /// Reads the state the core keeps.
  Future<void> load() async {
    _state = await sync.cloudSync();
    _could = _can;
    _schedule();
    _listen();
    _notify();
    _tellAccount();
    if (_news == CloudNews.none &&
        _state.enabled &&
        await preferences?.read(Preferences.cloudNewsUnread) == 'true') {
      _news = CloudNews.turnedOn;
      _notify();
    }
    await byItself();
  }

  CloudNews _news = CloudNews.none;

  /// Cloud sync went on by itself and the person has not read it yet
  /// (SUB-043). [CloudNews.ask]: nothing is sent before they do. Nothing to
  /// say when the person signed out or has no Kinolune+ any more (BUG-757).
  CloudNews get news => baseUrl() != null && accountId() != null && allowed()
      ? _news
      : CloudNews.none;

  void _setNews(CloudNews news) {
    if (news == _news) return;
    _news = news;
    unawaited(
      preferences?.write(
        Preferences.cloudNewsUnread,
        news == CloudNews.turnedOn ? 'true' : null,
      ),
    );
    _notify();
  }

  /// «Понятно»: what was only asked about goes on now.
  Future<void> newsRead() async {
    final ask = _news == CloudNews.ask;
    _setNews(CloudNews.none);
    if (ask) await setEnabled(true);
  }

  /// How the account and the devices of the person stand; null: not known
  /// yet, or without Kinolune+.
  AccountStep? get step => _step;
  AccountStep? _step;

  /// Our backend keeps the key that lets the next device in by itself.
  bool get keys => switch (_step) {
    AccountStep.ready || AccountStep.joined || AccountStep.created => true,
    _ => false,
  };

  /// Nobody but the devices of the person has that key, and this is known for
  /// certain: only then may a text promise it.
  bool get noKeys => switch (_step) {
    AccountStep.waiting ||
    AccountStep.ask ||
    AccountStep.off ||
    AccountStep.separate ||
    AccountStep.unsupported => true,
    _ => false,
  };

  /// The person has to say something to Home's card about [step].
  bool get asks =>
      !_later && (_step == AccountStep.ask || _step == AccountStep.separate);
  bool _later = false;

  /// Nothing comes before another device is opened once: Home says so.
  bool get waits => !_later && _step == AccountStep.waiting;

  Timer? _looking;

  Future<void> _takeStep({
    bool agreed = false,
    bool alone = false,
    bool moves = false,
  }) async {
    _looking?.cancel();
    _looking = null;
    var again = false;
    try {
      final before = _step;
      final step = await sync.accountStep(
        baseUrl: baseUrl()!,
        accountId: accountId()!,
        serviceToken: await syncToken(),
        agreed: agreed,
        alone: alone,
        moves: moves,
      );
      if (_disposed) return;
      _step = step;
      again = step == AccountStep.waiting;
      if (before != step) _later = false;
      if (step == AccountStep.ask && before != step) {
        _later =
            await preferences?.read(Preferences.accountKeysLater) == 'true';
      }
      if (step == AccountStep.joined || step == AccountStep.created) {
        // Another family key: everything goes and comes anew.
        _state = await sync.cloudSync();
        unawaited(runNow());
      }
    } on AccountException catch (e) {
      again = _passes.contains(e.code);
    } on SyncException catch (e) {
      debugPrint('Account step: $e');
      again = true;
    }
    if (_disposed) return;
    if (again && _foreground) {
      _looking = Timer(lookAgain, () => unawaited(byItself()));
    }
    _notify();
  }

  /// «Включить»: the key goes to our backend.
  Future<void> agree() => byItself(agreed: true);

  /// «Объединить»: this device goes to the others of the account.
  Future<void> move() => byItself(moves: true);

  /// «Других устройств нет»: this device is the first one.
  Future<void> alone() => byItself(alone: true);

  /// «Не сейчас».
  void later() {
    _later = true;
    if (_step == AccountStep.ask) {
      unawaited(preferences?.write(Preferences.accountKeysLater, 'true'));
    }
    _notify();
    unawaited(byItself());
  }

  /// The person signed in or looks for the other devices.
  Future<void> look() async {
    try {
      await sync.accountForgive();
    } on SyncException catch (e) {
      debugPrint('Account step: $e');
    }
    await byItself();
  }

  /// The switch of the account page: whether our backend keeps the key.
  Future<void> setKeys(bool on) async {
    if (_deciding || baseUrl() == null || accountId() == null || !allowed()) {
      return;
    }
    _deciding = true;
    _keysFailed = false;
    try {
      _step = await sync.setAccountKeys(
        baseUrl: baseUrl()!,
        accountId: accountId()!,
        serviceToken: await syncToken(),
        on: on,
      );
      _state = await sync.cloudSync();
      unawaited(runNow());
    } on Object catch (e) {
      debugPrint('Account keys not switched: $e');
      _keysFailed = true;
    } finally {
      _deciding = false;
      _notify();
    }
  }

  /// The last press of that switch did nothing.
  bool get keysFailed => _keysFailed;
  bool _keysFailed = false;

  bool _deciding = false;
  Future<void> Function()? _then;

  /// Turns cloud sync on when the person has Kinolune+ and a second device
  /// and never switched it off (the core knows the last two); before that
  /// the account's step ([step]).
  Future<void> byItself({
    bool agreed = false,
    bool alone = false,
    bool moves = false,
  }) async {
    if (baseUrl() == null || accountId() == null || !allowed()) {
      _looking?.cancel();
      _step = null;
      return;
    }
    if (_deciding) {
      // What the person said is not lost.
      if (agreed || alone || moves) {
        _then = () => byItself(agreed: agreed, alone: alone, moves: moves);
      }
      return;
    }
    _deciding = true;
    try {
      await _takeStep(agreed: agreed, alone: alone, moves: moves);
      // One question at a time.
      if (_disposed || asks) return;
      var news = await sync.cloudByItself(signedIn: true);
      if (_disposed || news == CloudNews.none) return;
      if (news == CloudNews.ask && agreed) {
        await setEnabled(true);
        return;
      }
      if (news == CloudNews.turnedOn) {
        _state = await sync.cloudSync();
        _could = _can;
        _schedule();
        unawaited(runNow());
        _listen();
        // Said on the device that began it, and to whoever just agreed.
        if (_step == AccountStep.joined || agreed) news = CloudNews.none;
      }
      _setNews(news);
    } on SyncException catch (e) {
      debugPrint('Cloud sync by itself: $e');
    } finally {
      _deciding = false;
      final then = _then;
      _then = null;
      if (then != null && !_disposed) unawaited(then());
    }
  }

  String? _toldAccount;

  /// The core recognises the person's other devices by the account.
  void _tellAccount() {
    final id = accountId();
    if (id == _toldAccount || _disposed) return;
    _toldAccount = id;
    unawaited(
      sync
          .setAccount(id)
          .then(
            (_) {},
            onError: (Object e) => debugPrint('Account not told to sync: $e'),
          ),
    );
  }

  bool _asked = false;
  SyncErrorCode? _notSwitched;

  /// Why the switch stayed as it was after the last press (BUG-416); null
  /// once it was turned.
  SyncErrorCode? get notSwitched => _notSwitched;

  /// What the last press of the switch asked for.
  bool get asked => _asked;

  /// Something failed that a press may put right: the switch itself, or the
  /// last round.
  bool get canRepeat =>
      _notSwitched != null ||
      _state.enabled &&
          (_state.error != null && _state.error != FolderSyncError.unpaired ||
              _blocked != null && _blocked != 'plus_required');

  /// Does again what [canRepeat] is about.
  Future<void> repeat() => _notSwitched != null ? setEnabled(_asked) : runNow();

  /// Turns cloud sync on (and runs a round) or off. A failure is told by
  /// [notSwitched].
  Future<void> setEnabled(bool on) async {
    // Said and answered by this very switch.
    _setNews(CloudNews.none);
    _asked = on;
    try {
      _state = await sync.setCloudSync(on);
    } on Object catch (e) {
      debugPrint('Cloud sync not switched: $e');
      _notSwitched = e is SyncException ? e.code : SyncErrorCode.other;
      _notify();
      return;
    }
    _notSwitched = null;
    _could = _can;
    _blocked = null;
    _failures = 0;
    _notify();
    _schedule();
    if (on) await runNow();
    _listen();
  }

  /// One round now that looks at everything, if cloud sync is on and the
  /// account can. During a round: one more after it.
  Future<void> runNow() {
    _full = true;
    return _round();
  }

  Future<void> _round() async {
    if (!_state.enabled || _disposed) return;
    if (!_can) {
      if (accountId() != null && baseUrl() != null && !allowed()) {
        _blocked = 'plus_required';
        _notify();
      }
      return;
    }
    if (_busy) {
      _again = true;
      return;
    }
    _due?.cancel();
    _due = null;
    _retrying?.cancel();
    final left = _busyUntil - _elapsed();
    if (left > Duration.zero) {
      _retrying = Timer(left, () => unawaited(runNow()));
      return;
    }
    if (-left > _slowerFor) _slower = 1;
    _started = _elapsed();
    _busy = true;
    _again = false;
    final heard = _full ? null : _heard;
    _full = false;
    final changed = heard == _changedTo ? _changedFiles : null;
    _changedFiles = null;
    _notify();
    var failed = false;
    Duration? wait;
    try {
      _state = await sync.cloudSyncNow(
        baseUrl: baseUrl()!,
        accountId: accountId()!,
        serviceToken: await syncToken(),
        heard: heard,
        changed: heard == null ? null : changed,
      );
      _blocked = null;
      // Without a family that is how it stands; with one (the account let
      // this device in) the key is a moment late (BUG-705).
      final late = _state.error == FolderSyncError.unpaired && keys;
      failed =
          late ||
          _state.error != null && _state.error != FolderSyncError.unpaired;
      _passing = late || _state.error == FolderSyncError.unavailable;
      wait = _state.retryAfter;
      // The token was refused: the account has to say why.
      if (_state.error == FolderSyncError.denied) refused?.call();
    } on AccountException catch (e) {
      _blocked = e.code;
      failed = true;
      _passing = _passes.contains(e.code);
      if (_refusals.contains(e.code)) refused?.call();
    } on SyncException catch (e) {
      _blocked = e.code.name;
      failed = true;
      _passing = e.code == SyncErrorCode.unavailable;
    } finally {
      _busy = false;
      _failures = failed ? _failures + 1 : 0;
      if (wait != null) {
        _busyUntil = _elapsed() + wait;
        // Asked again and refused again is still the same time.
        if (_failures <= 1) _slower = min(_slower * 2, _slowerMax);
      }
      if (failed && !_disposed) {
        _retrying?.cancel();
        _retrying = Timer(
          wait ?? _backoff(_failures, passing: _passing),
          () => unawaited(runNow()),
        );
      }
      _notify();
      if (_again) {
        // In the background the app may be stopped any moment: no waiting.
        _foreground || failed ? _wake(Duration.zero) : unawaited(_round());
      }
    }
  }

  static const _refusals = {
    'plus_required',
    'account_banned',
    'device_revoked',
    'unauthorized',
  };

  /// Failures that pass by themselves.
  static const _passes = {
    'network',
    'server',
    'rate_limited',
    'not_configured',
    'service_not_ready',
  };

  Duration _backoff(int failures, {required bool passing}) {
    final ms = retry.inMilliseconds * pow(2, min(failures, 10) - 1).toInt();
    final longest = !passing
        ? every
        : _heard != null
        ? retryMaxReachable
        : _foreground
        ? retryMax
        : every;
    return Duration(
      milliseconds: min(ms, min(longest.inMilliseconds, every.inMilliseconds)),
    );
  }

  /// A change was made here: a round once it settles.
  void _changed() => _wake(settle);

  /// A round in [after], or as soon as the pace allows; one for all that
  /// asked meanwhile.
  void _wake(Duration after) {
    if (!_state.enabled || _disposed) return;
    if (_busy) {
      _again = true;
      return;
    }
    final now = _elapsed();
    var at = now + after;
    if (_started case final started?) {
      // While rounds fail, changes do not ask at the full pace either.
      final failing = 1 << min(_failures, 3);
      final leaving = !_foreground && now - _left < _leaving;
      final pause = !leaving
          ? gap * max(_slower, failing)
          : _failures > 0
          ? gap * failing
          : Duration.zero;
      if (started + pause > at) at = started + pause;
    }
    if (_busyUntil > at) at = _busyUntil;
    if (_due?.isActive ?? false) {
      if (at >= _dueAt) return;
      _due?.cancel();
    }
    _dueAt = at;
    _due = Timer(at - now, () => unawaited(_round()));
  }

  /// What [_can] said when a round was last started for it. Only what starts
  /// a round sets it: else an account that came back would get none.
  bool _could = false;

  /// Signed in or out, Kinolune+ came or went.
  void _accountChanged() {
    _tellAccount();
    unawaited(byItself());
    final can = _can;
    if (can == _could) return _listen();
    _could = can;
    _notify();
    if (can) {
      _blocked = null;
      _failures = 0;
      unawaited(runNow());
    } else {
      _retrying?.cancel();
    }
    _listen();
  }

  /// Opens the event stream when there is a reason to have one, closes it
  /// when there is none.
  void _listen() {
    final open = events;
    final can = _can;
    if (!can) _could = false;
    final peer = _foreground || _sleep != null ? _remotePeer : null;
    final want =
        open != null &&
        (peer != null || (_foreground && can && !_state.readOnly));
    if (!want) {
      _reconnect?.cancel();
      _reconnect = null;
      _close();
      return;
    }
    // Paired or bought just now, or no longer: another request.
    if (_remote != null && peer != _peer) _close();
    if (_remote != null || (_reconnect?.isActive ?? false)) return;
    // Opening it is a request like any other: not while the server is busy.
    final left = _busyUntil - _elapsed();
    if (left > Duration.zero) {
      _reconnect = Timer(left, _listen);
      return;
    }
    var passing = true;
    _peer = peer;
    _remote = open(peer: peer).listen(
      (event) {
        _lost = 0;
        switch (event) {
          case SyncSignal():
            if (_can) _wrote(event);
          case CloudHere(:final devices):
            if (_peer != null) sync.remoteHere(devices);
          case CloudRemoteFrame(:final json):
            if (_peer != null) sync.remoteFrame(json);
          case CloudJoinFrame(:final json):
            if (_peer != null) unawaited(_joinFrame(json));
        }
      },
      onError: (Object e) {
        _lost++;
        if (e is! AccountException) return;
        passing = _passes.contains(e.code);
        if (e.code == 'rate_limited') {
          final until = _elapsed() + (e.retryAfter ?? _busyFor);
          if (until > _busyUntil) _busyUntil = until;
        }
        if (_refusals.contains(e.code)) refused?.call();
      },
      onDone: () {
        _remote = null;
        _nobodyHere();
        _heard = null;
        // Closed in good order (the token ran out, a deploy): at once, a
        // little apart from everybody else's.
        final wait =
            (_lost == 0
                ? const Duration(seconds: 1)
                : _backoff(_lost, passing: passing)) *
            (0.5 + Random().nextDouble());
        _reconnect?.cancel();
        _reconnect = Timer(wait, _listen);
      },
      cancelOnError: false,
    );
  }

  void _close() {
    unawaited(_remote?.cancel());
    _remote = null;
    _heard = null;
    _nobodyHere();
  }

  /// Without the stream nobody can be reached away from home.
  void _nobodyHere() {
    if (_peer == null) return;
    _peer = null;
    sync.remoteHere(const []);
  }

  /// The watch woke the phone: it listens for a moment without the front.
  void _awake() {
    if (_foreground || _disposed) return;
    _sleep?.cancel();
    _sleep = Timer(awakeFor, () {
      _sleep = null;
      _listen();
    });
    _reopen();
  }

  /// Another device wrote to the cloud.
  void _wrote(SyncSignal signal) {
    final n = signal.writes;
    _named(signal);
    // The stream is open again after rounds failed: the server is back,
    // what waits here goes now and not when its pause is over.
    final back = _heard == null && _failures > 0 && _passing;
    _heard = n;
    if (back) {
      _failures = 0;
      _full = true;
    } else if (n == _seen) {
      return;
    }
    _seen = n;
    _wake(Duration.zero);
  }

  /// Keeps what the numbers so far named. Files count together only without
  /// a gap: one number unexplained, and the round has to look itself.
  void _named(SyncSignal signal) {
    final next = signal.changed;
    // A stream opened again starts with the number known already.
    if (next == null && signal.writes == _changedTo) return;
    final had = _changedFiles;
    _changedFiles = had != null && next != null && next.since == _changedTo
        ? had.followedBy(next)
        : next;
    _changedTo = signal.writes;
    _names |= next != null;
  }

  Future<void> _posting = Future.value();

  /// Frames go one after another, as the keys were pressed. One that waited
  /// too long is old: the other device would not take it.
  void _post(String body) {
    final post = postRemote;
    if (post == null) return;
    final since = DateTime.now();
    _posting = _posting.then((_) async {
      if (_disposed || DateTime.now().difference(since) > _frameLife) return;
      try {
        await post(body).timeout(_frameLife);
      } on TimeoutException {
        // Late anyway.
      } on AccountException catch (e) {
        if (_refusals.contains(e.code)) refused?.call();
      } on Object {
        // One lost frame does not hold the next ones.
      }
    });
  }

  Future<void> _joinFrame(String json) async {
    try {
      await sync.joinAwayFrame(json);
    } on SyncException catch (e) {
      debugPrint('Join frame not taken: $e');
    }
  }

  /// Not repeated: the core asks again by itself.
  Future<void> _postJoin(String body) async {
    final post = postJoin;
    if (post == null || accountId() == null || !allowed()) return;
    try {
      await post(body).timeout(const Duration(seconds: 20));
    } on AccountException catch (e) {
      if (_refusals.contains(e.code)) refused?.call();
    } on Object catch (e) {
      debugPrint('Join frame not sent: ${e.runtimeType}');
    }
  }

  /// A little less than the core gives a command.
  static const _frameLife = Duration(seconds: 8);

  /// The app came to the front.
  void onResume() {
    _foreground = true;
    _sleep?.cancel();
    _sleep = null;
    _failures = 0;
    _could = _can;
    _reopen();
    unawaited(runNow());
    if (!keys) unawaited(byItself());
  }

  /// The device got a network, or another one: what failed is tried now, and
  /// the stream of the old network is dead whether it knows it or not.
  void onNetwork() {
    _failures = 0;
    _close();
    _could = _can;
    _reopen();
    unawaited(runNow());
    if (!keys) unawaited(byItself());
  }

  void _reopen() {
    _reconnect?.cancel();
    _reconnect = null;
    _lost = 0;
    _listen();
  }

  /// The app left the front: no open request in the background.
  void onHide() {
    _foreground = false;
    _looking?.cancel();
    _left = _elapsed();
    // What was changed just now still goes out.
    if (_due?.isActive ?? false) unawaited(_round());
    _listen();
  }

  void _schedule() {
    _timer?.cancel();
    _timer = _state.enabled
        ? Timer.periodic(every, (_) => unawaited(runNow()))
        : null;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    account?.removeListener(_accountChanged);
    unawaited(_changes.cancel());
    unawaited(_remote?.cancel());
    for (final t in [_timer, _due, _retrying, _reconnect, _sleep, _looking]) {
      t?.cancel();
    }
    super.dispose();
  }
}

/// Starts cloud sync rounds with the app when this build has an account
/// backend: a round at start (once the account is restored), on every
/// return to the front, on changes here and elsewhere, and on the
/// controller's timer.
void watchCloudSync(
  DeviceSync sync,
  AccountController account, {
  Preferences? preferences,
}) {
  final c = sharedCloudSyncController(sync, account, preferences: preferences);
  var front = syncForeground(WidgetsBinding.instance.lifecycleState);
  if (!front) c.onHide();
  AppLifecycleListener(
    onStateChange: (s) {
      final now = syncForeground(s);
      if (now == front) return;
      front = now;
      if (!now) return c.onHide();
      // Kinolune+ bought or ended elsewhere meanwhile.
      unawaited(
        account.refreshIfOlder(
          account.cloudAllowed
              ? const Duration(minutes: 15)
              : const Duration(seconds: 30),
        ),
      );
      c.onResume();
    },
  );
  // Null until the first report: that one is the network the app starts on.
  String? network;
  listenConnectivity((r) {
    final now = offlineNetworkOf(r) == OfflineNetwork.offline
        ? ''
        : ([for (final kind in r) kind.name]..sort()).join(' ');
    final before = network;
    network = now;
    if (before != null && before != now && now.isNotEmpty) {
      // BUG-727: without an answer about the account no round would start.
      account.onNetwork();
      c.onNetwork();
    }
  }, what: 'cloud sync');
  unawaited(account.restored().then((_) => c.runNow()));
}

CloudSyncController? _shared;

/// The app's one controller once there is one (Home says what
/// it has to say).
final cloudSyncOfApp = ValueNotifier<CloudSyncController?>(null);

/// The app's one controller (with the shared account controller).
CloudSyncController sharedCloudSyncController(
  DeviceSync sync,
  AccountController account, {
  Preferences? preferences,
}) {
  final existing = _shared;
  if (existing != null) return existing..preferences ??= preferences;
  final c = _shared = CloudSyncController.forAccount(
    sync,
    account,
    preferences: preferences,
  );
  // Not while a page builds: Home listens to it.
  scheduleMicrotask(() => cloudSyncOfApp.value = c);
  unawaited(c.load());
  return c;
}
