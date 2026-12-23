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
//
// SUB-039: the same open request carries the remote for devices away from
// home: who else listens and the sealed frames go to the core, what the core
// made ready is posted. That needs no cloud sync, only Kinolune+, a family
// and the app in front, or awake for a moment because the watch woke it.
import 'dart:async';
import 'dart:convert';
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
    this.events,
    this.remoteAllowed = _never,
    this.postRemote,
    this.refused,
    this.account,
    this.every = const Duration(minutes: 5),
    this.settle = const Duration(seconds: 1),
    this.settleMax = const Duration(seconds: 2),
    this.retry = const Duration(seconds: 5),
    this.awakeFor = const Duration(seconds: 30),
  }) {
    _changes = sync.events.listen((e) {
      switch (e.kind) {
        case SyncEventKind.cloudPending:
          _changed();
        // The family's key came: what waited for it can go.
        case SyncEventKind.paired || SyncEventKind.devicesChanged:
          if (_state.error == FolderSyncError.unpaired) _changed();
          _listen();
        case SyncEventKind.remoteAway:
          if (e.payload case final body?) _post(body);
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
    refused: () {
      account.dropServiceToken('sync');
      unawaited(account.refresh());
    },
    account: account,
    every: every,
  );

  static bool _always() => true;
  static bool _never() => false;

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
  Timer? _settling;
  DateTime? _settlingSince;
  Timer? _retrying;
  int _failures = 0;

  /// Something happened during a round: one more after it.
  bool _again = false;
  bool _disposed = false;
  bool _foreground = true;

  StreamSubscription<CloudEvent>? _remote;

  /// Whom the open stream takes the remote's frames for, null: nobody.
  String? _peer;
  Timer? _sleep;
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

  /// This device's id in its family while the remote reaches it here.
  String? get _remotePeer {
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
  }

  /// Turns cloud sync on (and runs a round) or off.
  Future<void> setEnabled(bool on) async {
    _state = await sync.setCloudSync(on);
    _could = _can;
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

  /// What [_can] said when a round was last started for it. Only what starts
  /// a round sets it: else an account that came back would get none.
  bool _could = false;

  /// Signed in or out, Kinolune+ came or went.
  void _accountChanged() {
    final can = _can;
    if (can == _could) return _listen();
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
    _peer = peer;
    _remote = open(peer: peer).listen(
      (event) {
        _lost = 0;
        switch (event) {
          case CloudWrites(:final count):
            if (!_can || count == _seen) return;
            _seen = count;
            unawaited(runNow());
          case CloudHere(:final devices):
            if (_peer != null) sync.remoteHere(devices);
          case CloudRemoteFrame(:final json):
            if (_peer != null) sync.remoteFrame(json);
        }
      },
      onError: (Object e) {
        _lost++;
        if (e is AccountException && _refusals.contains(e.code)) {
          refused?.call();
        }
      },
      onDone: () {
        _remote = null;
        _nobodyHere();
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

  void _close() {
    unawaited(_remote?.cancel());
    _remote = null;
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
    _reconnect?.cancel();
    _reconnect = null;
    _lost = 0;
    _listen();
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

  /// A little less than the core gives a command.
  static const _frameLife = Duration(seconds: 8);

  /// The app came to the front.
  void onResume() {
    _foreground = true;
    _sleep?.cancel();
    _sleep = null;
    _reconnect?.cancel();
    _reconnect = null;
    _lost = 0;
    _could = _can;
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
    for (final t in [_timer, _settling, _retrying, _reconnect, _sleep]) {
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
