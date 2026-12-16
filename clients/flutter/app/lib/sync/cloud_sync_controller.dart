// SPDX-License-Identifier: MPL-2.0
//
// SUB-012, SYNC-022: runs cloud sync rounds (Kinolune+). The core keeps the
// journals and seals them with the family key; this controller only decides
// when a round runs and hands it a `sync` service token of the signed-in
// account:
//
// - right after a change made here: a second later, changes in a row share
//   one round (at most [CloudSyncController.settleMax] apart);
// - when the backend says that another device wrote. While the app is in
//   front it keeps one request open on which the backend sends a number and
//   nothing about what changed;
// - when turned on, when the app comes to the front, and every few minutes,
//   whatever the two above do: the fallback.
//
// Without Kinolune+ (or its read-only month) not one request goes out.
import 'dart:async';
import 'dart:math';

import 'package:flutter/widgets.dart';

import '../account/account_backend.dart';
import '../account/account_controller.dart';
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
    this.settle = const Duration(seconds: 1),
    this.settleMax = const Duration(seconds: 2),
    this.retry = const Duration(seconds: 5),
  }) {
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

  final DeviceSync sync;

  /// The signed-in account, null when signed out.
  final String? Function() accountId;

  /// A fresh `sync` service token; throws [AccountException].
  final Future<String> Function() syncToken;

  /// The backend, null when this build has none.
  final Uri? Function() baseUrl;

  /// Whether the account may use the cloud now; asked before any request.
  final bool Function() allowed;

  /// Numbers that grow when another device wrote; null: only the rounds
  /// every [every].
  final Stream<int> Function()? remoteWrites;

  /// The backend refused the account (a ban, Kinolune+ ended): ask it what
  /// happened.
  final VoidCallback? refused;

  /// What tells that the account changed ([allowed], [accountId]).
  final Listenable? account;
  final Duration every;

  /// How long changes settle before a round, and at most.
  final Duration settle;
  final Duration settleMax;

  /// The first wait after a failed round or a lost event stream; doubles
  /// up to [every].
  final Duration retry;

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
  Timer? _settling;
  DateTime? _settlingSince;
  Timer? _retrying;
  int _failures = 0;

  /// Something happened during a round: one more after it.
  bool _again = false;
  bool _disposed = false;
  bool _foreground = true;

  StreamSubscription<int>? _remote;
  Timer? _reconnect;
  int _lost = 0;
  int? _seen;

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

  /// One round now, if cloud sync is on and the account can. During a
  /// round: one more right after it.
  Future<void> runNow() async {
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
    _settling?.cancel();
    _settling = null;
    _settlingSince = null;
    _retrying?.cancel();
    _busy = true;
    _notify();
    var failed = false;
    try {
      do {
        _again = false;
        _state = await sync.cloudSyncNow(
          baseUrl: baseUrl()!,
          accountId: accountId()!,
          serviceToken: await syncToken(),
        );
        _blocked = null;
        failed =
            _state.error != null && _state.error != FolderSyncError.unpaired;
        // The token was refused: the account has to say why.
        if (_state.error == FolderSyncError.denied) refused?.call();
      } while (_again && !failed && _can);
    } on AccountException catch (e) {
      _blocked = e.code;
      failed = true;
      if (_refusals.contains(e.code)) refused?.call();
    } on SyncException catch (e) {
      _blocked = e.code.name;
      failed = true;
    } finally {
      _busy = false;
      _failures = failed ? _failures + 1 : 0;
      if (failed) {
        _retrying?.cancel();
        _retrying = Timer(_backoff(_failures), () => unawaited(runNow()));
      }
      _notify();
    }
  }

  static const _refusals = {
    'plus_required',
    'account_banned',
    'device_revoked',
    'unauthorized',
  };

  Duration _backoff(int failures) {
    final ms = retry.inMilliseconds * pow(2, min(failures, 10) - 1);
    return Duration(milliseconds: min(ms.toInt(), every.inMilliseconds));
  }

  /// A change was made here: a round once it settles.
  void _changed() {
    if (!_state.enabled) return;
    final now = DateTime.now();
    final since = _settlingSince ??= now;
    final left = settleMax - now.difference(since);
    _settling?.cancel();
    _settling = Timer(left < settle ? left : settle, () {
      _settlingSince = null;
      unawaited(runNow());
    });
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
      return;
    }
    if (_remote != null || (_reconnect?.isActive ?? false)) return;
    _remote = open().listen(
      (n) {
        _lost = 0;
        if (n == _seen) return;
        _seen = n;
        unawaited(runNow());
      },
      onError: (Object e) {
        _lost++;
        if (e is AccountException && _refusals.contains(e.code)) {
          refused?.call();
        }
      },
      onDone: () {
        _remote = null;
        // Closed in good order (the token ran out, a deploy): at once, a
        // little apart from everybody else's.
        final wait =
            (_lost == 0 ? const Duration(seconds: 1) : _backoff(_lost)) *
            (0.5 + Random().nextDouble());
        _reconnect?.cancel();
        _reconnect = Timer(wait, _listen);
      },
      cancelOnError: false,
    );
  }

  /// The app came to the front.
  void onResume() {
    _foreground = true;
    _reconnect?.cancel();
    _reconnect = null;
    _lost = 0;
    _listen();
    unawaited(runNow());
  }

  /// The app left the front: no open request in the background.
  void onHide() {
    _foreground = false;
    // What was changed just now still goes out.
    if (_settling != null) unawaited(runNow());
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
    for (final t in [_timer, _settling, _retrying, _reconnect]) {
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
