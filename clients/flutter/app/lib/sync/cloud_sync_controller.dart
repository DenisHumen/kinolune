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
import 'dart:async';
import 'dart:math';

import 'package:flutter/widgets.dart';

import '../account/account_backend.dart';
import '../account/account_controller.dart';
import '../offline/network_watch.dart'
    show listenConnectivity, offlineNetworkOf;
import '../offline/offline_downloads.dart' show OfflineNetwork;
import 'device_sync.dart';
import 'sync_pace.dart' show syncForeground;

class CloudSyncController extends ChangeNotifier {
  CloudSyncController({
    required this.sync,
    required this.accountId,
    required this.syncToken,
    required this.baseUrl,
    this.allowed = _always,
    this.remoteWrites,
    this.refused,
    this.account,
    this.every = const Duration(minutes: 5),
    this.settle = const Duration(milliseconds: 300),
    this.gap = const Duration(milliseconds: 1500),
    this.retry = const Duration(seconds: 5),
    this.retryMax = const Duration(minutes: 1),
    this.retryMaxReachable = const Duration(seconds: 15),
    Duration Function()? elapsed,
  }) : _elapsed = elapsed ?? _uptime {
    _changes = sync.events.listen((e) {
      switch (e.kind) {
        case SyncEventKind.cloudPending:
          _changed();
        // The family's key came: what waited for it can go.
        case SyncEventKind.paired || SyncEventKind.devicesChanged:
          if (_state.error == FolderSyncError.unpaired) _changed();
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
  }) => CloudSyncController(
    sync: sync,
    accountId: () => account.account?.id,
    syncToken: () async => (await account.serviceToken('sync')).token,
    baseUrl: () => account.backendUrl,
    allowed: () => account.cloudAllowed,
    remoteWrites: account.syncEvents,
    refused: () {
      account.dropServiceToken('sync');
      unawaited(account.refresh());
    },
    account: account,
    every: every,
  );

  static bool _always() => true;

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

  /// Numbers that grow when another device wrote, with the files; null: only
  /// the rounds every [every].
  final Stream<SyncSignal> Function()? remoteWrites;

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

  /// When the app left the front, and how long after it a change may be the
  /// last thing it gets to send: the pace does not count then. An app that
  /// still runs later (a film in a minimized window) keeps the pace.
  Duration _left = Duration.zero;
  static const _leaving = Duration(seconds: 5);

  StreamSubscription<SyncSignal>? _remote;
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

  /// Reads the state the core keeps.
  Future<void> load() async {
    _state = await sync.cloudSync();
    _schedule();
    _listen();
    _notify();
  }

  /// Turns cloud sync on (and runs a round) or off.
  Future<void> setEnabled(bool on) async {
    _state = await sync.setCloudSync(on);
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
      failed = _state.error != null && _state.error != FolderSyncError.unpaired;
      _passing = _state.error == FolderSyncError.unavailable;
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

  bool _could = false;

  /// Signed in or out, Kinolune+ came or went.
  void _accountChanged() {
    final can = _can;
    if (can == _could) return;
    _could = can;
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
    final open = remoteWrites;
    _could = _can;
    final want = open != null && _foreground && _could && !_state.readOnly;
    if (!want) {
      _reconnect?.cancel();
      _reconnect = null;
      unawaited(_remote?.cancel());
      _remote = null;
      _heard = null;
      return;
    }
    if (_remote != null || (_reconnect?.isActive ?? false)) return;
    // Opening it is a request like any other: not while the server is busy.
    final left = _busyUntil - _elapsed();
    if (left > Duration.zero) {
      _reconnect = Timer(left, _listen);
      return;
    }
    var passing = true;
    _remote = open().listen(
      (signal) {
        final n = signal.writes;
        _named(signal);
        // The stream is open again after rounds failed: the server is back,
        // what waits here goes now and not when its pause is over.
        final back = _heard == null && _failures > 0 && _passing;
        _heard = n;
        _lost = 0;
        if (back) {
          _failures = 0;
          _full = true;
        } else if (n == _seen) {
          return;
        }
        _seen = n;
        _wake(Duration.zero);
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

  /// The app came to the front.
  void onResume() {
    _foreground = true;
    _failures = 0;
    _reopen();
    unawaited(runNow());
  }

  /// The device got a network, or another one: what failed is tried now, and
  /// the stream of the old network is dead whether it knows it or not.
  void onNetwork() {
    _failures = 0;
    unawaited(_remote?.cancel());
    _remote = null;
    _heard = null;
    _reopen();
    unawaited(runNow());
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
    for (final t in [_timer, _due, _retrying, _reconnect]) {
      t?.cancel();
    }
    super.dispose();
  }
}

/// Starts cloud sync rounds with the app when this build has an account
/// backend: a round at start (once the account is restored), on every
/// return to the front, on changes here and elsewhere, and on the
/// controller's timer.
void watchCloudSync(DeviceSync sync, AccountController account) {
  final c = sharedCloudSyncController(sync, account);
  var front = syncForeground(WidgetsBinding.instance.lifecycleState);
  if (!front) c.onHide();
  AppLifecycleListener(
    onStateChange: (s) {
      final now = syncForeground(s);
      if (now == front) return;
      front = now;
      if (!now) return c.onHide();
      // Kinolune+ bought or ended elsewhere meanwhile.
      unawaited(account.refreshIfOlder(const Duration(minutes: 15)));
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
    if (before != null && before != now && now.isNotEmpty) c.onNetwork();
  }, what: 'cloud sync');
  unawaited(account.restored().then((_) => c.runNow()));
}

CloudSyncController? _shared;

/// The app's one controller (with the shared account controller).
CloudSyncController sharedCloudSyncController(
  DeviceSync sync,
  AccountController account,
) {
  final existing = _shared;
  if (existing != null) return existing;
  final c = _shared = CloudSyncController.forAccount(sync, account);
  unawaited(c.load());
  return c;
}
