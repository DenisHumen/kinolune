// SPDX-License-Identifier: MPL-2.0
//
// SUB-011: our relay (Kinolune+). Our relay lets in only the nodes a
// subscriber granted: this device (its node is derived from the account's
// device key) and the own servers that use our relay
// (`relay = "kinolune-plus"` in their config). The core sends the grant;
// this controller decides when: at start, on coming to the front when the
// last grant is older than half a day, every half a day while the app runs,
// and right after a server on our relay was checked at home. A grant lasts
// about a week, so a server stays reachable while its owner's apps are
// closed for a few days.
import 'dart:async';

import 'package:flutter/widgets.dart';

import '../account/account_backend.dart';
import '../account/account_controller.dart';
import '../widgets/kinolune_plus.dart';
import 'remote_access.dart';

/// What one grant did.
@immutable
class PlusRelayGrant {
  const PlusRelayGrant({
    required this.device,
    required this.servers,
    this.url,
    this.expiresMs,
  });

  /// This device's node at our relay.
  final String device;

  /// Own servers granted; 0: no server uses our relay, nothing was sent.
  final int servers;

  /// Our relay's URL, when granted.
  final String? url;

  /// When the grant runs out.
  final int? expiresMs;
}

/// A grant the core could not send: `plus_required`, `unauthorized`,
/// `unreachable`, `invalid`, `secrets`…
class PlusRelayException implements Exception {
  const PlusRelayException(this.code, [this.message = '']);

  final String code;
  final String message;

  @override
  String toString() => 'PlusRelayException($code: $message)';
}

/// Sends one grant (the core); throws [PlusRelayException].
typedef PlusRelayGrantCall = Future<PlusRelayGrant> Function({
  required Uri baseUrl,
  required String accountId,
  required String serviceToken,
});

class PlusRelayController extends ChangeNotifier {
  PlusRelayController({
    required this.grant,
    required this.accountId,
    required this.relayToken,
    required this.baseUrl,
    required this.allowed,
    this.every = const Duration(hours: 12),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  /// With the app's account and the core's remote access.
  factory PlusRelayController.forAccount(
    CoreRemoteAccessLink link,
    AccountController account,
  ) => PlusRelayController(
    grant: link.grantPlusRelay,
    // A banned account asks for nothing, like cloud sync.
    accountId: () => account.account?.ban == null ? account.account?.id : null,
    relayToken: () async => (await account.serviceToken('relay')).token,
    baseUrl: () => account.backendUrl,
    allowed: () => kinolunePlusAllows('remote_relay'),
  );

  final PlusRelayGrantCall grant;

  /// The signed-in account, null when signed out.
  final String? Function() accountId;

  /// A fresh `relay` service token; throws [AccountException].
  final Future<String> Function() relayToken;

  /// The backend, null when this build has none.
  final Uri? Function() baseUrl;

  /// Kinolune+ shows our relay (what to show only: our relay itself
  /// checks the subscription at every connection).
  final bool Function() allowed;
  final Duration every;
  final DateTime Function() _now;

  DateTime? _last;
  bool _busy = false;
  Timer? _timer;

  /// The last grant that went through.
  PlusRelayGrant? _granted;
  PlusRelayGrant? get granted => _granted;

  /// Why the last grant could not be sent (`plus_required`,
  /// `unreachable`…), null when it went through.
  String? _blocked;
  String? get blocked => _blocked;

  /// Grants now unless the last grant is fresh ([force]: always).
  Future<void> grantNow({bool force = false}) async {
    final url = baseUrl();
    final id = accountId();
    if (_busy || url == null || id == null || !allowed()) return;
    final last = _last;
    if (!force && last != null && _now().difference(last) < every) return;
    _busy = true;
    try {
      _granted = await grant(
        baseUrl: url,
        accountId: id,
        serviceToken: await relayToken(),
      );
      _last = _now();
      _blocked = null;
    } on AccountException catch (e) {
      _blocked = e.code;
    } on PlusRelayException catch (e) {
      _blocked = e.code;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// Renews every [every] while the app runs.
  void start() {
    _timer?.cancel();
    _timer = Timer.periodic(every, (_) => unawaited(grantNow(force: true)));
  }

  /// The app came to the front.
  void onResume() => unawaited(grantNow());

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

/// Grants our relay with the app when this build has an account backend:
/// once the account is restored, on every return to the front (at most
/// twice a day), every half a day, and at once when a server on our relay
/// was checked at home.
PlusRelayController watchPlusRelay(
  CoreRemoteAccessLink link,
  AccountController account,
) {
  final c = PlusRelayController.forAccount(link, account)..start();
  link.onPlusServer = () => unawaited(c.grantNow(force: true));
  AppLifecycleListener(onResume: c.onResume);
  unawaited(account.restored().then((_) => c.grantNow()));
  return c;
}
