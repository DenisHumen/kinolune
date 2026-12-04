// SPDX-License-Identifier: MPL-2.0
//
// SUB-010 (ADR-NNNN): the cloud account of this device — sign in with Apple
// or Google through the browser, the subscription status, sign out, delete
// the account, export its data. The session (token, last known account and
// subscription) lives in the platform keystore, so a subscription keeps
// working offline until its paid period ends (offline first, SUB-032).
//
// Whether a paid feature works is decided by the core's `Entitlements`
// (SUB-002): this controller only hands it what the backend granted and
// shows the answer. Signing out or deleting the account goes back to
// `LocalFree`; local profiles and their data are never touched.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:pa_core/pa_core.dart' as core;

import '../config.dart';
import '../services/secure_store.dart';
import 'account_backend.dart';

/// The core's `Entitlements` as the account controller sees it.
abstract class EntitlementsPort {
  /// Features available now (stable names).
  List<String> allowed();

  /// Every feature a subscription can include: the whole Kinolune+ plan.
  List<String> allFeatures();

  /// The backend granted [features] until [expiresAtMs]; returns the
  /// features available now.
  List<String> grant(List<String> features, int? expiresAtMs);

  /// Back to `LocalFree`.
  void reset();
}

/// [EntitlementsPort] over the Rust core (pa-frb `entitlements_*`).
class CoreEntitlements implements EntitlementsPort {
  const CoreEntitlements();

  @override
  List<String> allowed() => core.entitlementsAllowed();

  @override
  List<String> allFeatures() => core.entitlementsAllFeatures();

  @override
  List<String> grant(List<String> features, int? expiresAtMs) =>
      core.entitlementsGrant(
        features: features,
        // PlatformInt64 is `int` on native platforms.
        expiresAtMs: expiresAtMs,
      );

  @override
  void reset() => core.entitlementsReset();
}

/// [EntitlementsPort] in memory (tests, builds without the core). Mirrors
/// the core: an expired grant allows nothing.
class MemoryEntitlements implements EntitlementsPort {
  MemoryEntitlements({int Function()? nowMs, this.plan = _plan})
    : _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  // The order of ADR-0136 §2, as the core reports it.
  static const _plan = [
    'remote_relay',
    'cloud_sync',
    'push',
    'provider_quota',
    'ai',
    'beta_channel',
    'cosmetics',
  ];

  /// What [allFeatures] reports.
  final List<String> plan;

  final int Function() _nowMs;
  List<String> _features = const [];
  int? _expiresAtMs;

  @override
  List<String> allowed() =>
      _expiresAtMs != null && _nowMs() >= _expiresAtMs! ? const [] : _features;

  @override
  List<String> allFeatures() => plan;

  @override
  List<String> grant(List<String> features, int? expiresAtMs) {
    _features = List.unmodifiable(features);
    _expiresAtMs = expiresAtMs;
    return allowed();
  }

  @override
  void reset() {
    _features = const [];
    _expiresAtMs = null;
  }
}

/// Where the account flow stands.
enum AccountPhase {
  /// No account backend in this build (no `KINOLUNE_ACCOUNT_URL`).
  unavailable,
  signedOut,

  /// The sign-in page is open in the browser; waiting for the user.
  waitingForBrowser,
  signedIn,
}

/// Opens a URL outside the app; false when nothing could.
typedef AccountUrlOpener = Future<bool> Function(Uri url);

class AccountController extends ChangeNotifier {
  AccountController({
    required AccountBackend? backend,
    required this._store,
    required this._entitlements,
  }) : _backend = backend,
       _phase = backend == null
           ? AccountPhase.unavailable
           : AccountPhase.signedOut;

  /// The controller of this build: the backend from
  /// `--dart-define=KINOLUNE_ACCOUNT_URL` (none = accounts unavailable)
  /// and the core's `Entitlements`.
  factory AccountController.fromConfig(SecureStore store) {
    final url = Uri.tryParse(AppConfig.accountBackendUrl);
    final backend = url != null && HttpAccountBackend.isAllowedBase(url)
        ? HttpAccountBackend(url)
        : null;
    return AccountController(
      backend: backend,
      store: store,
      entitlements: const CoreEntitlements(),
    );
  }

  /// Key of the session in the platform keystore.
  static const sessionKey = 'kinolune_account_session';

  final AccountBackend? _backend;
  final SecureStore _store;
  final EntitlementsPort _entitlements;

  AccountPhase _phase;
  CloudAccount? _account;
  AccountSubscription _subscription = AccountSubscription.none;
  String? _token;
  BrowserSignIn? _pending;
  int _attempt = 0;
  bool _busy = false;
  String? _error;
  bool _offline = false;
  bool _storeSubscriptionMayContinue = false;

  AccountPhase get phase => _phase;
  CloudAccount? get account => _account;
  AccountSubscription get subscription => _subscription;

  /// The sign-in page while [phase] is [AccountPhase.waitingForBrowser]
  /// (shown as a link and a QR code for a TV).
  Uri? get pendingUrl => _pending?.url;
  bool get busy => _busy;

  /// Code of the last failure (see [AccountException.code]), until the
  /// next action.
  String? get error => _error;

  /// The last refresh could not reach the backend; the shown status is the
  /// last known one.
  bool get offline => _offline;

  /// After [deleteAccount]: a store subscription may still be running and
  /// must be cancelled in the store.
  bool get storeSubscriptionMayContinue => _storeSubscriptionMayContinue;

  /// Features `Entitlements` allows now.
  List<String> get allowedFeatures => _entitlements.allowed();

  /// Restores the saved session and refreshes it.
  Future<void> restore() async {
    if (_backend == null) return;
    final raw = await _store.read(sessionKey);
    if (raw == null) return;
    try {
      final j = jsonDecode(raw) as Map<String, Object?>;
      _token = j['token']! as String;
      _account = CloudAccount.fromJson(j['account']! as Map<String, Object?>);
      if (j['subscription'] case final Map<String, Object?> s) {
        _subscription = AccountSubscription.fromJson(s);
      }
    } catch (_) {
      await _store.write(sessionKey, null);
      return;
    }
    _phase = AccountPhase.signedIn;
    _applyGrant();
    notifyListeners();
    await refresh();
  }

  /// Opens the sign-in page of [provider] with [openUrl] and waits until
  /// the user finishes there. Returns whether the user is now signed in.
  Future<bool> signIn(
    AccountProvider provider,
    AccountUrlOpener openUrl,
  ) async {
    final backend = _backend;
    if (backend == null || _phase == AccountPhase.signedIn) return false;
    final attempt = ++_attempt;
    _error = null;
    _busy = true;
    notifyListeners();
    try {
      final request = await backend.startBrowserSignIn(provider);
      if (attempt != _attempt) return false;
      _pending = request;
      _phase = AccountPhase.waitingForBrowser;
      _busy = false;
      notifyListeners();
      await openUrl(request.url);
      final deadline = DateTime.now().add(request.expiresIn);
      while (attempt == _attempt) {
        final session = await backend.pollBrowserSignIn(request);
        if (attempt != _attempt) return false;
        if (session != null) {
          await _signedIn(session);
          return true;
        }
        if (DateTime.now().isAfter(deadline)) {
          throw const AccountException('expired');
        }
        await Future<void>.delayed(request.interval);
      }
      return false;
    } on AccountException catch (e) {
      if (attempt == _attempt) _failSignIn(e.code);
      return false;
    }
  }

  /// Stops waiting for the browser.
  void cancelSignIn() {
    if (_phase != AccountPhase.waitingForBrowser && !_busy) return;
    _attempt++;
    _pending = null;
    _busy = false;
    _phase = AccountPhase.signedOut;
    notifyListeners();
  }

  void _failSignIn(String code) {
    _pending = null;
    _busy = false;
    _error = code;
    _phase = AccountPhase.signedOut;
    notifyListeners();
  }

  /// Signs in with an identity token of the native Apple or Google sheet.
  Future<bool> signInWithIdToken(
    AccountProvider provider,
    String idToken, {
    String? nonce,
  }) async {
    final backend = _backend;
    if (backend == null) return false;
    _error = null;
    _busy = true;
    notifyListeners();
    try {
      await _signedIn(
        await backend.signInWithIdToken(provider, idToken, nonce: nonce),
      );
      return true;
    } on AccountException catch (e) {
      _failSignIn(e.code);
      return false;
    }
  }

  Future<void> _signedIn(AccountSession session) async {
    _token = session.token;
    _account = session.account;
    _pending = null;
    _phase = AccountPhase.signedIn;
    _busy = false;
    await _save();
    notifyListeners();
    await refresh();
  }

  /// Asks the backend for the account and the subscription again.
  Future<void> refresh() async {
    final backend = _backend;
    final token = _token;
    if (backend == null || token == null) return;
    _busy = true;
    notifyListeners();
    try {
      _account = await backend.account(token);
      _subscription = await backend.subscription(token);
      _offline = false;
      _error = null;
      _applyGrant();
      await _save();
    } on AccountException catch (e) {
      if (e.code == 'unauthorized') {
        await _forget();
        _error = e.code;
      } else {
        _offline = e.code == 'network';
        _error = e.code;
      }
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// Signs out on this device. The backend session ends too when the
  /// backend is reachable; local data stays.
  Future<void> signOut() async {
    final token = _token;
    if (token != null) {
      try {
        await _backend?.signOut(token);
      } on AccountException catch (_) {
        // Signed out locally anyway; the token expires on the backend.
      }
    }
    await _forget();
    notifyListeners();
  }

  /// Deletes the cloud account. Fails (and keeps the session) when the
  /// backend cannot be reached: deletion must really happen there.
  Future<bool> deleteAccount() async {
    final backend = _backend;
    final token = _token;
    if (backend == null || token == null) return false;
    _busy = true;
    _error = null;
    _storeSubscriptionMayContinue = false;
    notifyListeners();
    try {
      final storeContinues = await backend.deleteAccount(token);
      await _forget();
      _storeSubscriptionMayContinue = storeContinues;
      return true;
    } on AccountException catch (e) {
      if (e.code == 'unauthorized') {
        await _forget();
        return true;
      }
      _error = e.code;
      return false;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// Everything the backend keeps about the account, as JSON bytes; null
  /// on failure ([error] says why).
  Future<Uint8List?> exportData() async {
    final backend = _backend;
    final token = _token;
    if (backend == null || token == null) return null;
    _busy = true;
    _error = null;
    notifyListeners();
    try {
      return await backend.exportData(token);
    } on AccountException catch (e) {
      if (e.code == 'unauthorized') await _forget();
      _error = e.code;
      return null;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  void _applyGrant() {
    final s = _subscription;
    if (s.status.entitles) {
      _entitlements.grant(
        s.features.isEmpty ? _entitlements.allFeatures() : s.features,
        s.expiresAtMs,
      );
    } else {
      _entitlements.reset();
    }
  }

  Future<void> _save() => _store.write(
    sessionKey,
    jsonEncode({
      'token': _token,
      'account': _account?.toJson(),
      'subscription': _subscription.toJson(),
    }),
  );

  Future<void> _forget() async {
    _attempt++;
    _token = null;
    _account = null;
    _pending = null;
    _subscription = AccountSubscription.none;
    _offline = false;
    _phase = _backend == null
        ? AccountPhase.unavailable
        : AccountPhase.signedOut;
    _entitlements.reset();
    await _store.write(sessionKey, null);
  }
}

AccountController? _shared;

/// The app's one account controller, created (and its saved session
/// restored) on first use.
AccountController sharedAccountController(SecureStore store) {
  final existing = _shared;
  if (existing != null) return existing;
  final c = _shared = AccountController.fromConfig(store);
  unawaited(c.restore());
  return c;
}
