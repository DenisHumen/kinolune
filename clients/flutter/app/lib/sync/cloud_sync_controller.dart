// SPDX-License-Identifier: MPL-2.0
//
// SUB-012: runs cloud sync rounds (Kinolune+). The core keeps the journals
// and seals them with the family key; this controller only decides when a
// round runs and hands it a fresh `sync` service token of the signed-in
// account: when turned on, when the app comes to the front, and every few
// minutes while it is in front.
import 'dart:async';

import 'package:flutter/widgets.dart';

import '../account/account_backend.dart';
import '../account/account_controller.dart';
import 'device_sync.dart';

class CloudSyncController extends ChangeNotifier {
  CloudSyncController({
    required this.sync,
    required this.accountId,
    required this.syncToken,
    required this.baseUrl,
    this.every = const Duration(minutes: 5),
  });

  /// With the app's account: its id, its backend and its service tokens.
  factory CloudSyncController.forAccount(
    DeviceSync sync,
    AccountController account,
  ) => CloudSyncController(
    sync: sync,
    accountId: () => account.account?.id,
    syncToken: () async => (await account.serviceToken('sync')).token,
    baseUrl: () => account.backendUrl,
  );

  final DeviceSync sync;

  /// The signed-in account, null when signed out.
  final String? Function() accountId;

  /// A fresh `sync` service token; throws [AccountException].
  final Future<String> Function() syncToken;

  /// The backend, null when this build has none.
  final Uri? Function() baseUrl;
  final Duration every;

  CloudSyncState _state = CloudSyncState.off;
  CloudSyncState get state => _state;

  /// Why the last round could not start (`plus_required`,
  /// `not_configured`, `network`…), null when it ran.
  String? _blocked;
  String? get blocked => _blocked;

  bool _busy = false;
  bool get busy => _busy;

  Timer? _timer;

  /// Reads the state the core keeps.
  Future<void> load() async {
    _state = await sync.cloudSync();
    _schedule();
    notifyListeners();
  }

  /// Turns cloud sync on (and runs a round) or off.
  Future<void> setEnabled(bool on) async {
    _state = await sync.setCloudSync(on);
    _blocked = null;
    notifyListeners();
    _schedule();
    if (on) await runNow();
  }

  /// One round now, if cloud sync is on and the account can.
  Future<void> runNow() async {
    final url = baseUrl();
    final id = accountId();
    if (!_state.enabled || _busy || url == null || id == null) return;
    _busy = true;
    notifyListeners();
    try {
      _state = await sync.cloudSyncNow(
        baseUrl: url,
        accountId: id,
        serviceToken: await syncToken(),
      );
      _blocked = null;
    } on AccountException catch (e) {
      _blocked = e.code;
    } on SyncException catch (e) {
      _blocked = e.code.name;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// The app came to the front.
  void onResume() => unawaited(runNow());

  void _schedule() {
    _timer?.cancel();
    _timer = _state.enabled
        ? Timer.periodic(every, (_) => unawaited(runNow()))
        : null;
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

/// Starts cloud sync rounds with the app when this build has an account
/// backend: a round at start (once the account is restored), on every
/// return to the front and on the controller's timer.
void watchCloudSync(DeviceSync sync, AccountController account) {
  final c = sharedCloudSyncController(sync, account);
  AppLifecycleListener(onResume: c.onResume);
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
