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
import '../plus/plus_store.dart' show plusEntitlements;
import '../services/preferences.dart';
import '../widgets/kinolune_plus.dart';
import 'availability.dart';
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
/// `unreachable`, `invalid`, `secrets`…, or a relay that is used up for now
/// ([refusal]).
class PlusRelayException implements Exception {
  const PlusRelayException(this.code, [this.message = '', this.refusal]);

  PlusRelayException.refused(RelayRefusal refusal)
    : this(refusal.reason.code, '', refusal);

  final String code;
  final String message;
  final RelayRefusal? refusal;

  @override
  String toString() => 'PlusRelayException($code: $message)';
}

/// Whether our relay runs at all, by the backend's own answer (SRV-029):
/// false after `relay_not_ready`, true once it granted a server, null while
/// it was not asked. Set by [PlusRelayController].
final relayRuns = ValueNotifier<bool?>(null);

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
    this.end,
    this.recall,
    this.remember,
    this.every = const Duration(hours: 12),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  /// With the app's account and the core's remote access.
  factory PlusRelayController.forAccount(
    CoreRemoteAccessLink link,
    AccountController account, {
    Preferences? preferences,
  }) => PlusRelayController(
    grant: link.grantPlusRelay,
    // A banned account asks for nothing, like cloud sync.
    accountId: () => account.account?.ban == null ? account.account?.id : null,
    relayToken: () async => (await account.serviceToken('relay')).token,
    baseUrl: () => account.backendUrl,
    allowed: () => kinolunePlusAllows('remote_relay'),
    end: link.endPlusRelay,
    recall: preferences == null ? null : () => preferences.read(_toldKey),
    remember: preferences == null
        ? null
        : (id) => preferences.write(_toldKey, id),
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

  /// Tells the own servers that this account has no Kinolune+ any more
  /// (SRV-029): they leave our relay.
  /// The number of servers that could not be told now.
  final Future<int> Function()? end;

  /// The account whose Kinolune+ the servers were told of, over restarts:
  /// a subscription may end while the app is closed.
  final Future<String?> Function()? recall;
  final Future<void> Function(String? accountId)? remember;
  static const _toldKey = 'plus_relay_told';

  /// The account that had Kinolune+: the servers must hear of the end.
  String? _had;
  bool _recalled = false;

  /// The account the servers heard of in this run.
  String? _heard;

  Future<void> _recall() async {
    if (_recalled) return;
    _recalled = true;
    try {
      _had ??= await recall?.call();
    } catch (e) {
      debugPrint('Not known whether servers were told of the subscription: $e');
    }
  }

  Future<void> _keep(String? id) async {
    if (_had == id) return;
    _had = id;
    try {
      await remember?.call(id);
    } catch (e) {
      debugPrint('Not kept whether servers were told of the subscription: $e');
    }
  }

  final Duration every;
  final DateTime Function() _now;

  DateTime? _last;
  bool _busy = false;
  Timer? _timer;

  /// BUG-349: our relay is used up. Asked again when it works again, and
  /// twice a day before (a limit may be raised).
  DateTime? _refusedUntil;
  String? _refusedAccount;
  Timer? _again;
  DateTime? _askedWhy;

  /// The last grant that went through.
  PlusRelayGrant? _granted;
  PlusRelayGrant? get granted => _granted;

  /// Why the last grant could not be sent (`plus_required`,
  /// `unreachable`…), null when it went through.
  String? _blocked;
  String? get blocked => _blocked;

  /// What the person has may have changed (SRV-029). Kinolune+ is new: the
  /// servers hear of it at once, while the person is at home. It ended: only
  /// the backend's own word counts, never a missing network or a sign-out
  /// (the person's other devices still use the server through our relay).
  Future<void> entitlementsChanged() async {
    final id = accountId();
    if (id == null) return;
    await _recall();
    if (allowed()) {
      if (_heard == id) return;
      _heard = id;
      return grantNow();
    }
    _heard = null;
    if (_had != id) return;
    try {
      await relayToken();
    } on AccountException catch (e) {
      await _ended(id, e.code);
    }
  }

  Future<void> _ended(String id, String code) async {
    final end = this.end;
    if (code != 'plus_required' || _had != id || end == null) return;
    try {
      // Who is out of reach now is told at the next chance.
      if (await end() == 0) await _keep(null);
    } catch (e) {
      debugPrint('Servers not told that the subscription ended: $e');
    }
  }

  /// Grants now unless the last grant is fresh ([force]: always).
  Future<void> grantNow({bool force = false}) async {
    final url = baseUrl();
    final id = accountId();
    if (_busy || url == null || id == null || !allowed()) return;
    await _recall();
    if (_busy) return;
    final last = _last;
    if (!force && last != null && _now().difference(last) < every) return;
    // Another account has its own month.
    if (_refusedAccount != null && _refusedAccount != id) _served();
    final wait = _refusedUntil;
    if (!force && wait != null && _now().isBefore(wait)) return;
    _busy = true;
    try {
      _granted = await grant(
        baseUrl: url,
        accountId: id,
        serviceToken: await relayToken(),
      );
      _heard = id;
      if ((_granted?.servers ?? 0) > 0) await _keep(id);
      _last = _now();
      _blocked = null;
      if (_granted?.url != null) relayRuns.value = true;
      _served();
    } on AccountException catch (e) {
      _blocked = e.code;
      await _ended(id, e.code);
    } on PlusRelayException catch (e) {
      _blocked = e.code;
      if (e.code == 'relay_not_ready') relayRuns.value = false;
      if (e.refusal case final r?) _refused(id, r);
      await _ended(id, e.code);
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  void _served() {
    _refusedUntil = null;
    _refusedAccount = null;
    _again?.cancel();
    _again = null;
    relayRefusal.value = null;
  }

  void _refused(String account, RelayRefusal r) {
    final now = _now();
    var wait = r.resetsAt?.difference(now) ?? every;
    if (wait > every) wait = every;
    // A clock that is ahead must not turn this into asking all the time.
    if (wait < _shortest) wait = _shortest;
    _refusedAccount = account;
    _refusedUntil = now.add(wait);
    relayRefusal.value = r;
    _again?.cancel();
    _again = Timer(wait, () {
      _again = null;
      // Its month is over, whether or not the backend answers now.
      if (relayRefusal.value?.isOver(_now()) ?? false) {
        relayRefusal.value = null;
      }
      unawaited(grantNow(force: true));
    });
  }

  static const _shortest = Duration(minutes: 5);

  /// The relay itself refused a connection as used up: the backend tells
  /// until when. Once per refusal, however many servers say so.
  Future<void> askWhy() async {
    final asked = _askedWhy;
    if (relayRefusal.value != null) return;
    if (asked != null && _now().difference(asked) < _shortest) return;
    _askedWhy = _now();
    await grantNow(force: true);
  }

  /// Renews every [every] while the app runs.
  void start() {
    _timer?.cancel();
    _timer = Timer.periodic(every, (_) {
      // While the relay is used up [_again] asks.
      if (_again == null) unawaited(grantNow(force: true));
    });
  }

  /// The app came to the front.
  void onResume() => unawaited(_look());

  DateTime? _asked;

  /// Grants, or tells the end that a server has not heard yet.
  Future<void> _look() async {
    if (allowed()) return grantNow();
    final asked = _asked;
    if (asked != null && _now().difference(asked) < const Duration(hours: 1)) {
      return;
    }
    _asked = _now();
    await entitlementsChanged();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _again?.cancel();
    super.dispose();
  }
}

/// Grants our relay with the app when this build has an account backend:
/// once the account is restored, on every return to the front (at most
/// twice a day), every half a day, and at once when a server on our relay
/// was checked at home or [availability] says that the relay is used up.
PlusRelayController watchPlusRelay(
  CoreRemoteAccessLink link,
  AccountController account, {
  AvailabilityService? availability,
  Preferences? preferences,
}) {
  final c = PlusRelayController.forAccount(
    link,
    account,
    preferences: preferences,
  )..start();
  plusEntitlements.addListener(() => unawaited(c.entitlementsChanged()));
  link.onPlusServer = () => unawaited(c.grantNow(force: true));
  availability?.addListener(() {
    final refused = availability.targets.any(
      (t) =>
          t.status == Availability.unavailable &&
          RelayRefusalReason.inText(t.reason) != null,
    );
    if (refused) unawaited(c.askWhy());
  });
  AppLifecycleListener(onResume: c.onResume);
  unawaited(account.restored().then((_) => c.onResume()));
  return c;
}
