// SPDX-License-Identifier: MPL-2.0
//
// SUB-010 (ADR-0222): the cloud account of this device — sign in with Apple
// or Google through the browser, the subscription status, sign out, delete
// the account, export its data. The session (token, last known account and
// subscription) lives in the platform keystore, so a subscription keeps
// working offline until its paid period ends (offline first, SUB-032).
//
// Whether a paid feature works is decided by the core's `Entitlements`
// (SUB-002): this controller only hands it what the backend granted and
// shows the answer. Signing out or deleting the account goes back to
// `LocalFree`; local profiles and their data are never touched.
//
// SUB-033 (ADR-0217): once signed in, the device gets its own key (kept in
// the core's secret store, `device_keys.dart`) and registers it with the
// backend; the entitlement token, service tokens and paid requests are
// then signed by it (`Kinolune-Proof`). Store purchases are tied to the
// account through its purchase reference and claimed right after the
// purchase. Without the device key everything free and the subscription
// status still work; only the paid services need it.

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart';
import 'package:pa_core/pa_core.dart' as core;
import 'package:pa_purchases/pa_purchases.dart';

import '../config.dart';
import '../platform/come_forward.dart';
import '../plus/plus_store.dart' show plusEntitlements;
import '../services/secure_store.dart';
import 'account_avatar.dart';
import 'account_backend.dart';
import 'apple_sheet.dart';
import 'device_keys.dart';
import 'sign_in_ways.dart';
import 'sign_in_port.dart';
import 'sign_in_window.dart';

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
    'achievements',
    'remote_control',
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
    this._deviceKeys,
    this.platform,
    int Function()? nowMs,
    this.claimFollowUp = const Duration(seconds: 20),
    this.avatarFollowUp = kAvatarFollowUp,
    this.readAgain = const Duration(seconds: 3),
    this.keyAgain = const Duration(seconds: 1),
    this.askAgain = const Duration(seconds: 2),
    this._askApple,
    this._askWindow,
    this._openPort,
    this._comeForward,
  }) : _backend = backend,
       _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch),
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
      deviceKeys: backend == null ? null : const CoreDeviceKeys(),
      platform: kIsWeb ? null : defaultTargetPlatform.name.toLowerCase(),
      askApple: appleSheetHere(),
      askWindow: signInWindowHere(),
      openPort: signInPortHere(),
      comeForward: comeForwardHere(),
    );
  }

  /// Key of the session in the platform keystore.
  static const sessionKey = 'kinolune_account_session';

  /// Key of a browser sign-in that is not finished (SUB-040): Android may end
  /// the app while the person is in the browser.
  static const pendingKey = 'kinolune_account_pending';

  final AccountBackend? _backend;
  final SecureStore _store;
  final EntitlementsPort _entitlements;

  /// The device keys (null: no device binding, e.g. tests of other parts).
  final DeviceKeys? _deviceKeys;

  /// The platform name sent with the device registration (`android`,
  /// `ios`, `macos`…).
  final String? platform;
  final int Function() _nowMs;

  /// The system window of Sign in with Apple (null: the browser does it).
  final AskAppleSheet? _askApple;

  /// The sign-in window of the system, where there is one (SUB-050).
  final AskSignInWindow? _askWindow;

  /// Where the browser of a computer brings the answer (SUB-052).
  final OpenSignInPort? _openPort;

  /// Brings the app over that browser once its answer is here.
  final VoidCallback? _comeForward;

  /// After a claim that waits for the store's notification, the status is
  /// asked for again this much later (the webhook binds the purchase).
  final Duration claimFollowUp;
  Timer? _claimFollowUpTimer;

  /// After a sign-in with Google its photo is asked for again after these
  /// waits (SUB-042).
  final List<Duration> avatarFollowUp;

  /// The photo of the account; it tells its own listeners.
  late final avatar = AccountAvatar(
    _backend,
    lookAgainAfter: avatarFollowUp,
    onSessionEnded: () async {
      await _forget();
      _error = 'unauthorized';
      notifyListeners();
    },
  );

  /// Identity tokens already sent (their hash codes, not the tokens): the
  /// backend accepts each one once, a second try only fails there.
  final _sentIdTokens = <int>{};

  /// This device as the backend registered it, and the thumbprint of the
  /// key it was registered with.
  String? _deviceId;
  String? _deviceThumbprint;
  String? _deviceError;
  final _serviceTokens = <String, ServiceToken>{};

  AccountPhase _phase;
  CloudAccount? _account;
  AccountSubscription _subscription = AccountSubscription.none;
  String? _token;
  BrowserSignIn? _pending;
  int _attempt = 0;
  bool _busy = false;

  /// The request [busy] speaks of: one that began earlier and answers late
  /// does not end it.
  int _work = 0;

  int _begin({bool keepError = false}) {
    final work = ++_work;
    _busy = true;
    if (!keepError) _error = null;
    notifyListeners();
    return work;
  }

  void _end(int work) {
    if (work == _work) _busy = false;
    notifyListeners();
  }

  String? _error;
  bool _offline = false;
  bool _storeSubscriptionMayContinue = false;
  bool _claimRefused = false;

  AccountPhase get phase => _phase;
  CloudAccount? get account => _account;

  /// The backend's base URL (cloud sync talks to it from the core), null
  /// without a backend in this build.
  Uri? get backendUrl => switch (_backend) {
    final HttpAccountBackend b => b.baseUrl,
    _ => null,
  };
  AccountSubscription get subscription => _subscription;

  /// The sign-in page while [phase] is [AccountPhase.waitingForBrowser]
  /// (shown as a link and a QR code for a TV).
  Uri? get pendingUrl => _pending?.url;

  /// Whether that page may be opened on another device too. The one that
  /// brings the answer to a port of this computer may not.
  bool get pendingAnywhere => !(_pending?.toApp ?? false);

  /// The confirmation code the user enters on the sign-in page while
  /// [phase] is [AccountPhase.waitingForBrowser]; null when the backend
  /// sent none.
  String? get pendingCode => _pending?.userCode;
  bool get busy => _busy;

  AccountProvider? _signingInWith;

  /// The way of the sign-in that runs; null: none does. It outlives the page
  /// it was started on (BUG-794).
  AccountProvider? get signingInWith => _signingInWith;

  Set<AccountProvider>? _offered;

  /// Whether the backend said which ways it takes, be it that it is too old
  /// to know; false: asked, but the answer was lost; null: not asked yet.
  bool? _waysAnswered;

  /// SUB-040: the ways to sign in, in the order to draw them.
  List<SignInWay> get signInWays =>
      signInWaysHere(_offered, lost: _waysAnswered == false);

  /// Asks the backend which ways it takes; call it when the sign-in is
  /// shown. Never throws: without an answer the last known ways stay.
  Future<void> loadSignInWays() async {
    final backend = _backend;
    if (backend is! SignInProvidersSource) return;
    try {
      final offered = await (backend as SignInProvidersSource)
          .signInProviders();
      if (_disposed) return;
      final same = _waysAnswered != false && setEquals(offered, _offered);
      _waysAnswered = true;
      if (same) return;
      _offered = offered;
      notifyListeners();
    } on AccountException catch (e) {
      debugPrint('Ways to sign in not known: $e');
      if (_disposed || _waysAnswered != null || !_lost(e)) return;
      _waysAnswered = false;
      notifyListeners();
    }
  }

  bool _reconnecting = false;
  bool _disposed = false;

  /// While a sign-in waits for the browser, or for the session after the
  /// window of the system: the backend does not answer now, the app keeps
  /// asking.
  bool get reconnecting => _reconnecting;

  /// Code of the last failure (see [AccountException.code]), until the
  /// next action.
  String? get error => _error;

  /// The keychain did not take the last sign-in or sign-out: the next start
  /// would not find it.
  bool get notSaved => _unsaved && _storedToken != _token;

  /// The last refresh could not reach the backend; the shown status is the
  /// last known one.
  bool get offline => _offline;

  /// The store has a subscription that the backend did not bind to this
  /// account, such as one bound to another account (ADR-0217), and nothing
  /// else gives Kinolune+ here.
  bool get purchaseNotLinked =>
      _claimRefused &&
      _phase == AccountPhase.signedIn &&
      !_subscription.status.entitles;

  /// After [deleteAccount]: a store subscription may still be running and
  /// must be cancelled in the store.
  bool get storeSubscriptionMayContinue => _storeSubscriptionMayContinue;

  /// Whether the cloud may be asked at all now: signed in, not banned, and
  /// Kinolune+ with cloud sync, or the read-only month after it ended. Off:
  /// not one request of cloud sync leaves the device.
  bool get cloudAllowed =>
      _inForce && (allows('cloud_sync') || _subscription.cloudReadOnly);

  /// Signed in and not banned.
  bool get _inForce => _phase == AccountPhase.signedIn && _account?.ban == null;

  /// Whether this account's Kinolune+ gives [feature] now, wherever it came
  /// from: a store, the web, another device, a gift. Without network the
  /// last known subscription counts until its end.
  bool allows(String feature) => _inForce && allowedFeatures.contains(feature);

  /// Whether the remote may reach devices away from home (SUB-039). Off:
  /// not one request of it leaves the device; at home nothing asks.
  bool get remoteAwayAllowed => allows('remote_control');

  /// Features `Entitlements` allows now.
  List<String> get allowedFeatures => _entitlements.allowed();

  /// The backend's id of this device once its key is registered (SUB-033).
  String? get deviceId => _deviceId;

  /// Why this device has no registered key (`device_limit`, a secret store
  /// code…); null when it has one or no account is signed in.
  String? get deviceError => _deviceError;

  /// [deviceError]: too many new devices joined the account lately.
  static const deviceRotationLimit = 'device_rotation_limit';

  /// BUG-679: the account takes no more devices, so nothing comes to this one
  /// through our backend: `device_limit` or [deviceRotationLimit].
  String? get deviceRefused => switch (_deviceError) {
    final e? when e == 'device_limit' || e == deviceRotationLimit => e,
    _ => null,
  };

  /// Who the next store purchase is for: the signed-in account and its
  /// purchase reference; null without an account (the purchase still
  /// works, it is bound later through "Restore purchases" and `claim`).
  PurchaseBinding? get purchaseBinding {
    final a = _account;
    final ref = a?.purchaseRef;
    if (_phase != AccountPhase.signedIn || a == null || ref == null) {
      return null;
    }
    return PurchaseBinding(accountId: a.id, purchaseRef: ref);
  }

  Future<void>? _restoring;

  /// BUG-259: the keychain refused the saved session (the app was started
  /// on a locked iPhone). It is unknown, not absent, until the app comes to
  /// the front.
  bool _unread = false;

  /// BUG-494: the person pressed Deny on a Mac. Nothing asks again by itself;
  /// the next press on "Sign in" does.
  bool _readDenied = false;
  bool _writeDenied = false;

  /// BUG-494: the keychain did not answer in time: on a Mac its question may
  /// still be open.
  bool _readLate = false;

  /// How long "Sign in" waits for the answer to that question.
  static const _questionOpen = Duration(minutes: 1);
  Future<void>? _readingKept;

  /// Reads the saved session for "Sign in". A second press waits for the same
  /// reading.
  Future<void> _readKept() => _readingKept ??= () async {
    try {
      final until = DateTime.now().add(_questionOpen);
      await restore();
      while (_readLate &&
          _busy &&
          !_disposed &&
          DateTime.now().isBefore(until)) {
        await Future<void>.delayed(_askKept);
        if (_busy && !_disposed) await restore();
      }
    } finally {
      _readingKept = null;
    }
  }();
  static const _askKept = Duration(milliseconds: 500);

  /// BUG-494: the pause before a keychain that did not answer in time is asked
  /// again; each next one is twice as long. A slow start of the device is no
  /// reason to look signed out until the app is opened anew.
  final Duration readAgain;
  static const _readTries = 5;
  int _readTry = 0;
  Timer? _readTimer;

  /// BUG-704: the pause before the store of the device key is asked again;
  /// each next one is twice as long. At a start the session may be read
  /// before that store is open. Without the key there is no cloud sync, and
  /// nothing else would ask before the app comes to the front much later.
  final Duration keyAgain;
  static const _keyTries = 6;
  int _keyTry = 0;
  Timer? _keyTimer;

  /// BUG-727: the pause before a [refresh] that got lost on the way, or left
  /// this device unregistered, is made again; each next one is twice as long,
  /// up to [_askMax]. One lost request after a sign-in must not leave the
  /// device without Kinolune+.
  final Duration askAgain;
  static const _askMax = Duration(minutes: 5);
  int _askTry = 0;
  Timer? _askTimer;

  /// Why the registration of this device is worth another try soon.
  AccountException? _deviceLost;

  /// This device has no key at the backend yet, and it was not refused.
  bool _deviceLater = false;

  /// The session was read, asked for once more in front, or replaced by a
  /// new sign-in.
  final _known = Completer<void>();

  /// The token the keychain holds; differs from [_token] after a failed
  /// write.
  String? _storedToken;
  bool _unsaved = false;

  /// Completes once a [restore] started earlier has finished (at once
  /// when none was started). A session a locked device refused to give is
  /// waited for until [cameToFront]. Other failures also come in front, where
  /// nothing would end the wait: they hold nobody.
  Future<void> restored() async {
    await _restoring;
    if (_unread) await _known.future;
  }

  /// Restores the saved session and refreshes it.
  Future<void> restore() => _restoring = _restore();

  /// The app came to the front, so the device is unlocked: reads a session
  /// the keychain refused before, writes one it did not take.
  Future<void> cameToFront() async {
    await _restoring;
    if (_unread) {
      if (_readDenied) return;
      if (_phase != AccountPhase.signedOut || _busy) return;
      _unread = false; // Coming twice at once reads once.
      await restore();
      if (!_known.isCompleted) _known.complete();
    } else if (_unsaved) {
      await _persist(byItself: true);
      if (!_unsaved && _error == 'not_saved') _error = null;
      notifyListeners();
    }
  }

  Future<void> _restore() async {
    if (_backend == null) return;
    final String? raw;
    try {
      raw = await _store.read(sessionKey);
      _unread = _readDenied = _readLate = false;
    } on SecureStoreException catch (e) {
      debugPrint('Account session not read: $e');
      _unread = true;
      _readDenied = e.code == 'denied';
      _readLate = e.code == 'timeout';
      if (e.code != 'locked') {
        if (!_known.isCompleted) _known.complete();
        if (!_readDenied && _readTry < _readTries) {
          _readTimer?.cancel();
          _readTimer = Timer(
            readAgain * (1 << _readTry++),
            () => unawaited(cameToFront()),
          );
        }
      }
      return;
    }
    if (raw == null) return _resumeSignIn();
    try {
      final j = jsonDecode(raw) as Map<String, Object?>;
      _token = j['token']! as String;
      _account = CloudAccount.fromJson(j['account']! as Map<String, Object?>);
      _deviceId = j['device_id'] as String?;
      _deviceThumbprint = j['device_thumbprint'] as String?;
      if (j['subscription'] case final Map<String, Object?> s) {
        _subscription = AccountSubscription.fromJson(s);
      }
    } catch (_) {
      _token = null;
      await _persist();
      return;
    }
    _storedToken = _token;
    _phase = AccountPhase.signedIn;
    avatar.begin(_token!);
    _applyGrant();
    notifyListeners();
    await refresh();
  }

  /// Opens the sign-in page of [provider] with [openUrl] and waits until
  /// the user finishes there. Apple on its own devices has a system window,
  /// which comes first (SUB-046). The page is in [language]. Returns whether
  /// the user is now signed in. [browserHere]: the page opens on this device.
  /// A television shows it to a phone, which cannot answer to a port here.
  Future<bool> signIn(
    AccountProvider provider,
    AccountUrlOpener openUrl, {
    String? language,
    bool browserHere = true,
  }) async {
    final backend = _backend;
    if (backend == null || _phase == AccountPhase.signedIn) return false;
    var attempt = ++_attempt;
    _signingInWith = provider;
    _error = null;
    _busy = true;
    notifyListeners();
    if (_readDenied || _readLate) {
      // The account may still be there, behind the question of the Mac: no
      // browser over it.
      await _readKept();
      if (_phase == AccountPhase.signedIn) {
        _signingInWith = null;
        return true;
      }
      if (attempt != _attempt) {
        // It was there, but ended at the backend: a new one, then.
        if (_error != 'unauthorized') return false;
        attempt = ++_attempt;
        _error = null;
        _busy = true;
        notifyListeners();
      }
    }
    try {
      if (provider == AccountProvider.apple) {
        final done = await _signInWithSheet(backend, attempt);
        if (done != null) return done;
      }
      var (page, done) = await _signInWithWindow(
        backend,
        provider,
        language,
        attempt,
      );
      if (page == null && done == null && browserHere) {
        (page, done) = await _signInAtPort(
          backend,
          provider,
          openUrl,
          language,
          attempt,
        );
      }
      if (done != null) return done;
      final request = (page ?? await backend.startBrowserSignIn(provider))
          .speaking(language);
      if (attempt != _attempt) return false;
      _wait(request);
      final deadline = DateTime.now().add(request.expiresIn);
      // Not waited for: a slow keychain must not hold the browser.
      unawaited(_keepPending(request, deadline.millisecondsSinceEpoch));
      await openUrl(request.url);
      return await _finishInBrowser(backend, request, attempt, deadline);
    } on AccountException catch (e) {
      if (attempt == _attempt) _failSignIn(e.code);
      return false;
    }
  }

  /// The system window of Apple. Null: there is none here, or the backend
  /// takes no tokens of it yet, so the browser is next.
  Future<bool?> _signInWithSheet(AccountBackend backend, int attempt) async {
    final ask = _askApple;
    if (ask == null) return null;
    final nonce = newSignInNonce();
    final answer = await ask(nonce);
    if (attempt != _attempt) return false;
    switch (answer) {
      case AppleSheetUnavailable():
        return null;
      case AppleSheetCancelled():
        // Closed by the person: nothing went wrong, nothing to say.
        cancelSignIn();
        return false;
      case AppleSheetToken(:final idToken):
        final AccountSession session;
        try {
          session = await backend.signInWithIdToken(
            AccountProvider.apple,
            idToken,
            nonce: nonce,
          );
        } on AccountException catch (e) {
          if (attempt != _attempt) return false;
          if (e.code == 'not_configured') return null;
          rethrow;
        }
        if (attempt != _attempt) return false;
        await _signedIn(session);
        return true;
    }
  }

  /// The window of the system, which brings the answer back itself. Nothing
  /// comes back when there is no window; a page when the backend has only the
  /// one that asks for the code.
  Future<(BrowserSignIn?, bool?)> _signInWithWindow(
    AccountBackend backend,
    AccountProvider provider,
    String? language,
    int attempt,
  ) async {
    final ask = _askWindow;
    if (ask == null || backend is! SignInWindowSource) return (null, null);
    final source = backend as SignInWindowSource;
    final verifier = newSignInNonce();
    final request = await source.startWindowSignIn(
      provider,
      _challenge(verifier),
    );
    if (attempt != _attempt) return (null, false);
    if (!request.toApp) return (request, null);
    final deadline = DateTime.now().add(request.expiresIn);
    final answer = await ask(request.speaking(language).url);
    if (attempt != _attempt) return (null, false);
    switch (answer) {
      case SignInWindowUnavailable():
        return (null, null);
      case SignInWindowClosed():
        cancelSignIn();
        return (null, false);
      case SignInWindowDone(:final link):
        final done = await _takeTicket(
          source,
          request,
          link,
          verifier,
          attempt,
          deadline,
        );
        return (null, done);
    }
  }

  /// The browser of a computer, which brings the answer to a port of it.
  /// Returns what [_signInWithWindow] does.
  Future<(BrowserSignIn?, bool?)> _signInAtPort(
    AccountBackend backend,
    AccountProvider provider,
    AccountUrlOpener openUrl,
    String? language,
    int attempt,
  ) async {
    final open = _openPort;
    // Apple answers with a form, and a browser may not follow that one to an
    // address of this computer: its page asks for the code.
    if (open == null ||
        provider != AccountProvider.google ||
        backend is! SignInWindowSource) {
      return (null, null);
    }
    final source = backend as SignInWindowSource;
    final here = await open(language: language);
    if (attempt != _attempt) {
      unawaited(here?.close());
      return (null, false);
    }
    if (here == null) return (null, null);
    try {
      final verifier = newSignInNonce();
      final request = (await source.startWindowSignIn(
        provider,
        _challenge(verifier),
        port: here.port,
      )).speaking(language);
      if (attempt != _attempt) return (null, false);
      if (!request.toApp) return (request, null);
      final deadline = DateTime.now().add(request.expiresIn);
      _wait(request);
      // No browser opened: the page with the code can go to a phone.
      if (!await openUrl(request.url)) {
        return attempt == _attempt ? (null, null) : (null, false);
      }
      while (attempt == _attempt) {
        final link = await here.link
            .then<Uri?>((l) => l)
            .timeout(const Duration(milliseconds: 500), onTimeout: () => null);
        if (attempt != _attempt) break;
        if (link != null) {
          _comeForward?.call();
          final done = await _takeTicket(
            source,
            request,
            link,
            verifier,
            attempt,
            deadline,
          );
          return (null, done);
        }
        if (DateTime.now().isAfter(deadline)) {
          throw const AccountException('expired');
        }
      }
      return (null, false);
    } finally {
      unawaited(here.close());
    }
  }

  static String _challenge(String verifier) => base64Url
      .encode(sha256.convert(ascii.encode(verifier)).bytes)
      .replaceAll('=', '');

  /// The session for the ticket in the address the page ended at.
  Future<bool> _takeTicket(
    SignInWindowSource source,
    BrowserSignIn request,
    Uri link,
    String verifier,
    int attempt,
    DateTime deadline,
  ) async {
    final ticket = link.queryParameters['ticket'];
    if (ticket == null || ticket.isEmpty) {
      // Said no on the page is a closed window.
      final error = link.queryParameters['error'];
      if (error == 'denied') {
        cancelSignIn();
        return false;
      }
      throw AccountException(error == 'expired' ? 'expired' : 'server');
    }
    return _finish(
      () => source.finishWindowSignIn(
        request,
        ticket: ticket,
        verifier: verifier,
      ),
      request.interval,
      attempt,
      deadline,
    );
  }

  void _wait(BrowserSignIn request) {
    _pending = request;
    _phase = AccountPhase.waitingForBrowser;
    _busy = false;
    _reconnecting = false;
    notifyListeners();
  }

  /// Asks until the person is done in the browser. A lost connection or a
  /// backend that restarts ends nothing before [deadline]: a phone loses its
  /// connection the moment the browser covers the app.
  Future<bool> _finishInBrowser(
    AccountBackend backend,
    BrowserSignIn request,
    int attempt,
    DateTime deadline,
  ) => _finish(
    () => backend.pollBrowserSignIn(request),
    request.interval,
    attempt,
    deadline,
  );

  Future<bool> _finish(
    Future<AccountSession?> Function() poll,
    Duration interval,
    int attempt,
    DateTime deadline,
  ) async {
    var failures = 0;
    var late = 0;
    while (attempt == _attempt) {
      var pause = interval;
      try {
        final session = await poll();
        if (attempt != _attempt) return false;
        if (session != null) {
          await _signedIn(session);
          return true;
        }
        failures = 0;
      } on AccountException catch (e) {
        if (attempt != _attempt) return false;
        if (!_passes(e)) rethrow;
        // Back in front after the deadline the phone may still look for its
        // network, and the backend keeps an approved sign-in longer.
        if (DateTime.now().isAfter(deadline) && ++late > _lateTries) rethrow;
        pause = Duration(seconds: min(++failures + 1, 5));
      }
      if (_reconnecting != failures > 0) {
        _reconnecting = failures > 0;
        notifyListeners();
      }
      if (failures == 0 && DateTime.now().isAfter(deadline)) {
        throw const AccountException('expired');
      }
      await Future<void>.delayed(pause);
    }
    return false;
  }

  /// Failed polls taken after the deadline before the sign-in is given up.
  static const _lateTries = 5;

  /// How long after its deadline the backend may still hold a sign-in that
  /// was finished in the browser (`PICKUP_MS` there).
  static const _pickup = Duration(minutes: 10);

  /// Whether a failed poll says nothing about the sign-in itself.
  static bool _passes(AccountException e) => switch (e.code) {
    'network' || 'rate_limited' || 'not_configured' => true,
    'server' => e.message?.startsWith('HTTP 5') ?? false,
    _ => false,
  };

  Future<void> _keepPending(BrowserSignIn? r, [int? untilMs]) async {
    try {
      await _store.write(
        pendingKey,
        r == null
            ? null
            : jsonEncode({
                'request_id': r.requestId,
                'provider': r.provider.wire,
                'url': r.url.toString(),
                'user_code': ?r.userCode,
                'interval_ms': r.interval.inMilliseconds,
                'until_ms': untilMs,
              }),
      );
    } on SecureStoreException catch (e) {
      debugPrint('Sign-in in progress not kept: $e');
    }
  }

  /// The app was ended while the person was in the browser: goes on waiting
  /// for that sign-in, with the same code on the screen.
  Future<void> _resumeSignIn() async {
    final backend = _backend;
    if (backend == null) return;
    final BrowserSignIn request;
    final DateTime until;
    try {
      final raw = await _store.read(pendingKey);
      if (raw == null) return;
      final j = jsonDecode(raw) as Map<String, Object?>;
      until = DateTime.fromMillisecondsSinceEpoch(j['until_ms']! as int);
      request = BrowserSignIn(
        requestId: j['request_id']! as String,
        provider: AccountProvider.fromWire(j['provider'] as String?)!,
        url: Uri.parse(j['url']! as String),
        userCode: j['user_code'] as String?,
        interval: Duration(milliseconds: j['interval_ms']! as int),
      );
    } on SecureStoreException catch (e) {
      debugPrint('Sign-in in progress not read: $e');
      return;
    } catch (_) {
      return _keepPending(null);
    }
    // Late, it is asked for once more: it may be finished in the browser.
    final late = DateTime.now().isAfter(until);
    if (DateTime.now().isAfter(until.add(_pickup))) return _keepPending(null);
    if (_phase != AccountPhase.signedOut || _busy) return;
    final attempt = ++_attempt;
    _wait(request);
    // Nobody waits for it: the start of the app goes on.
    unawaited(
      _finishInBrowser(backend, request, attempt, until).then(
        (_) {},
        onError: (Object e) {
          if (attempt != _attempt) return;
          final code = e is AccountException ? e.code : 'server';
          // Given up long ago: no news to anybody.
          if (code == 'expired' && late) return cancelSignIn();
          _failSignIn(code);
        },
      ),
    );
  }

  /// Stops waiting for the browser.
  void cancelSignIn() {
    if (_phase != AccountPhase.waitingForBrowser && !_busy) return;
    _attempt++;
    _signingInWith = null;
    _pending = null;
    _busy = false;
    _reconnecting = false;
    _phase = AccountPhase.signedOut;
    notifyListeners();
    unawaited(_keepPending(null));
  }

  void _failSignIn(String code) {
    _signingInWith = null;
    _pending = null;
    _busy = false;
    _reconnecting = false;
    _error = code;
    _phase = AccountPhase.signedOut;
    notifyListeners();
    unawaited(_keepPending(null));
  }

  /// A fresh random nonce for one native sign-in (base64url, 256 bits).
  /// The sheet gets it (Apple: its SHA-256 in hex) and puts it in the
  /// identity token; the same raw value goes to [signInWithIdToken]. With
  /// Google it also makes Play services issue a new token instead of a
  /// cached one.
  static String newSignInNonce() {
    final r = Random.secure();
    return base64Url
        .encode(List<int>.generate(32, (_) => r.nextInt(256)))
        .replaceAll('=', '');
  }

  /// Signs in with an identity token of the native Apple or Google sheet.
  /// Every sign-in needs a token the sheet has just issued: the backend
  /// takes each identity token once (QA-024), so one that was sent before
  /// fails here (`id_token_reused`) without a request — ask the sheet
  /// again, with a new [newSignInNonce].
  Future<bool> signInWithIdToken(
    AccountProvider provider,
    String idToken, {
    String? nonce,
  }) async {
    final backend = _backend;
    if (backend == null) return false;
    if (!_sentIdTokens.add(idToken.hashCode)) {
      _failSignIn('id_token_reused');
      return false;
    }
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

  /// The sign-in of this run made the account: it has no other devices.
  bool get isNew => _isNew;
  bool _isNew = false;

  Future<void> _signedIn(AccountSession session) async {
    _isNew = session.created;
    if (session.token != _token) {
      // A new session belongs to no device key yet: it registers this
      // device's key again (same key, same device at the backend) before
      // it can sign anything (QA-024: one session, one key).
      _deviceId = null;
      _deviceThumbprint = null;
      _serviceTokens.clear();
      _askTry = 0;
    }
    _token = session.token;
    _account = session.account;
    avatar.begin(session.token);
    _pending = null;
    _signingInWith = null;
    _phase = AccountPhase.signedIn;
    _busy = false;
    _reconnecting = false;
    _unread = _readDenied = _readLate = false;
    if (!_known.isCompleted) _known.complete();
    await _persist();
    await _keepPending(null);
    notifyListeners();
    await refresh();
    if (_token == session.token &&
        session.account.provider == AccountProvider.google) {
      avatar.lookAgain();
    }
  }

  /// When the backend last answered a [refresh], Unix ms; null while this
  /// device still has to be registered.
  int? _refreshedAtMs;

  /// [refresh] unless the backend answered one within [age]: Kinolune+
  /// bought, ended or taken away elsewhere shows here without a restart.
  Future<void> refreshIfOlder(Duration age) async {
    final at = _refreshedAtMs;
    final end = _subscription.expiresAtMs;
    final ended = at != null && end != null && end > at && end <= _nowMs();
    if (_busy || (at != null && !ended && _nowMs() - at < age.inMilliseconds)) {
      return;
    }
    await refresh();
  }

  /// BUG-801: a renewed subscription has a later end, and only the backend
  /// knows it. Asked when the known one is over; a renewal may reach the
  /// backend a little late, so a few times.
  Timer? _endTimer;
  int? _endsAtMs;
  int _endTry = 0;
  static const _endTries = 6;

  void _followEnd() {
    _endTimer?.cancel();
    if (_token == null || _account?.ban != null || _disposed) {
      _endsAtMs = null;
      return;
    }
    final known = _subscription.status.entitles
        ? _subscription.expiresAtMs
        : null;
    if (known != null && known > _nowMs()) {
      _endsAtMs = known;
      _endTry = 0;
    }
    final end = _endsAtMs;
    if (end == null || _endTry >= _endTries) return;
    final left = Duration(milliseconds: end - _nowMs());
    // Nobody keeps the app in front that long: a return to it asks anyway.
    if (left > const Duration(days: 1)) return;
    if (left <= Duration.zero) _endTry++;
    _endTimer = Timer(
      left > Duration.zero
          ? left + const Duration(seconds: 1)
          : const Duration(seconds: 10),
      () => unawaited(refresh()),
    );
  }

  /// The device got a network, or another one: what was lost is asked now.
  void onNetwork() {
    _askTry = 0;
    if (_token == null) return;
    if (_refreshedAtMs == null || (_askTimer?.isActive ?? false)) _askNow();
  }

  void _askNow() {
    _askTimer?.cancel();
    if (_busy) {
      // Not into the middle of a sign-out or another refresh.
      _askTimer = Timer(askAgain, _askNow);
    } else {
      unawaited(refresh());
    }
  }

  /// Makes [refresh] again after [lost]; null: nothing was.
  void _askLater(AccountException? lost) {
    _askTimer?.cancel();
    if (lost == null || _disposed) {
      _askTry = 0;
      return;
    }
    var pause = askAgain * (1 << min(_askTry++, 10));
    if (pause > _askMax) pause = _askMax;
    if (lost.retryAfter case final told? when told > pause) pause = told;
    _askTimer = Timer(pause, _askNow);
  }

  /// Whether the same request may go through later. A Wi-Fi with a sign-in
  /// page of its own answers, too, only not as our backend does.
  static bool _lost(AccountException e) =>
      e.message != deviceRotationLimit && (_passes(e) || e.code == 'server');

  /// Asks the backend for the account and the subscription again.
  Future<void> refresh() async {
    final backend = _backend;
    final token = _token;
    if (backend == null || token == null) return;
    // Signed out meanwhile, perhaps in to another account: the answers are of
    // nobody here any more and change nothing.
    bool stale() => _token != token;
    final work = _begin(keepError: true);
    final asked = avatar.mark;
    AccountException? lost;
    try {
      final account = await backend.account(token);
      if (stale()) return;
      _account = account;
      avatar.take(account, asked);
      if (account.ban != null) {
        // SUB-027: the backend gives a banned account no subscription and
        // no device. The session stays, so the app can say why; whatever
        // is paid stops here too.
        _subscription = AccountSubscription.none;
        _serviceTokens.clear();
        _deviceLost = null;
        _deviceLater = false;
      } else {
        await _ensureDevice(backend, token);
        if (stale()) return;
        final subscription = await _boundSubscription(backend, token);
        if (stale()) return;
        _subscription = subscription;
      }
      lost = _deviceLost;
      _refreshedAtMs = _deviceLater ? null : _nowMs();
      _offline = false;
      _error = null;
      _applyGrant();
      await _persist(byItself: true);
    } on AccountException catch (e) {
      if (stale()) return;
      if (e.code == 'unauthorized') {
        await _forget();
        _error = e.code;
      } else {
        _offline = e.code == 'network';
        _error = e.code;
        if (_lost(e)) lost = e;
      }
    } finally {
      if (!stale()) {
        _askLater(lost);
        _followEnd();
      }
      _end(work);
    }
  }

  /// SUB-013: registers (or with [remove] drops) this device's push
  /// address. Throws [AccountException] (`not_configured` without an
  /// account or device key, `push_not_configured` on the backend).
  Future<void> pushTarget(
    String platform,
    String pushToken, {
    bool remove = false,
  }) async {
    final backend = _backend;
    final token = _token;
    final prove = _prover;
    if (backend == null || token == null || prove == null) {
      throw const AccountException('not_configured', 'no registered device');
    }
    await backend.pushTarget(
      token,
      platform: platform,
      pushToken: pushToken,
      prove: prove,
      remove: remove,
    );
  }

  /// Redeems a gift code (SUB-028) and refreshes the subscription. Returns
  /// the end of Kinolune+ by gift; throws [AccountException] with the
  /// backend's code (`gift_code_used`, …).
  Future<int> redeemGift(String code) async {
    final backend = _backend;
    final token = _token;
    if (backend == null || token == null) {
      throw const AccountException('unauthorized');
    }
    final until = await backend.redeemGift(token, code.trim());
    await refresh();
    return until;
  }

  /// Runs first in [signOut], while the session still signs requests: the
  /// backend keeps this device's push address otherwise (BUG-267).
  Future<void> Function()? beforeSignOut;

  /// Signs out on this device. The backend session ends too when the
  /// backend is reachable; local data stays.
  Future<void> signOut() async {
    final token = _token;
    // Busy from here on: coming to the front asks for nothing meanwhile.
    final work = _begin();
    if (token != null) {
      try {
        await beforeSignOut?.call().timeout(const Duration(seconds: 5));
      } catch (e) {
        debugPrint('Before sign-out: $e');
      }
      try {
        await _backend?.signOut(token);
      } on AccountException catch (_) {
        // Signed out locally anyway; the token expires on the backend.
      }
    }
    if (_token == token) {
      _error = null;
      await _forget();
    }
    _end(work);
  }

  /// Signs out the device [id] of this account (SUB-043: it asked to be let
  /// in and the person said it is not theirs).
  Future<bool> signOutDevice(String id) async {
    final backend = _backend;
    final token = _token;
    if (backend is! AccountDevicesSource || token == null) return false;
    try {
      await (backend as AccountDevicesSource).removeDevice(token, id);
      return true;
    } on AccountException catch (e) {
      debugPrint('Device not signed out: ${e.code}');
      return false;
    }
  }

  /// Whether the devices of the account can be shown (BUG-410).
  bool get knowsDevices => _token != null && _backend is AccountSessionsSource;

  /// The devices of the account; null when they cannot be read now. A
  /// sign-in that ended meanwhile ends here too.
  Future<List<AccountDevice>?> accountDevices() async {
    final backend = _backend;
    final token = _token;
    if (backend is! AccountSessionsSource || token == null) return null;
    try {
      return await (backend as AccountSessionsSource).accountDevices(token);
    } on AccountException catch (e) {
      debugPrint('Devices of the account not read: ${e.code}');
      if (e.code == 'unauthorized' && _token == token) await _forget();
      return null;
    }
  }

  /// Ends every sign-in of the account, this device's too (BUG-410). False:
  /// the backend did not, and everything is as it was.
  Future<bool> signOutEverywhere() async {
    final backend = _backend;
    final token = _token;
    if (backend is! AccountSessionsSource || token == null) return false;
    final work = _begin();
    try {
      try {
        await beforeSignOut?.call().timeout(const Duration(seconds: 5));
      } catch (e) {
        debugPrint('Before sign-out everywhere: $e');
      }
      await (backend as AccountSessionsSource).signOutEverywhere(token);
      if (_token == token) await _forget();
      return true;
    } on AccountException catch (e) {
      debugPrint('Not signed out everywhere: ${e.code}');
      if (e.code == 'unauthorized' && _token == token) await _forget();
      return false;
    } finally {
      _end(work);
    }
  }

  /// Signs out every device of this account but this one (SUB-043). False:
  /// not all of them.
  Future<bool> signOutOthers() async {
    final backend = _backend;
    final token = _token, me = _deviceId;
    // Without its own id this device would sign itself out.
    if (backend is! AccountDevicesSource || token == null || me == null) {
      return false;
    }
    final source = backend as AccountDevicesSource;
    try {
      for (final id in await source.devices(token)) {
        if (id != me) await source.removeDevice(token, id);
      }
      return true;
    } on AccountException catch (e) {
      debugPrint('Other devices not signed out: ${e.code}');
      return false;
    }
  }

  /// Deletes the cloud account. Fails (and keeps the session) when the
  /// backend cannot be reached: deletion must really happen there. With an
  /// ended session it fails too ([error] `unauthorized`), signed out here.
  Future<bool> deleteAccount() async {
    final backend = _backend;
    final token = _token;
    if (backend == null || token == null) return false;
    _storeSubscriptionMayContinue = false;
    final work = _begin();
    try {
      final storeContinues = await backend.deleteAccount(token);
      if (_token != token) return true;
      await _forgetDeviceKey();
      await _forget();
      _storeSubscriptionMayContinue = storeContinues;
      return true;
    } on AccountException catch (e) {
      if (_token != token) return false;
      // The session had ended before: nothing was deleted there.
      if (e.code == 'unauthorized') await _forget();
      _error = e.code;
      return false;
    } finally {
      _end(work);
    }
  }

  /// Everything the backend keeps about the account, as JSON bytes; null
  /// on failure ([error] says why).
  Future<Uint8List?> exportData() async {
    final backend = _backend;
    final token = _token;
    if (backend == null || token == null) return null;
    final work = _begin();
    try {
      final data = await backend.exportData(token);
      return _token == token ? data : null;
    } on AccountException catch (e) {
      if (_token != token) return null;
      if (e.code == 'unauthorized') await _forget();
      _error = e.code;
      return null;
    } finally {
      _end(work);
    }
  }

  /// Signs requests with this device's key, once the key is registered.
  RequestProver? get _prover {
    final keys = _deviceKeys;
    final id = _account?.id;
    if (keys == null || id == null || _deviceId == null) return null;
    return _proverFor(keys, id);
  }

  static RequestProver _proverFor(DeviceKeys keys, String accountId) =>
      ({
        required String method,
        required String path,
        required List<int> body,
        String? token,
      }) => keys.prove(
        accountId,
        method: method,
        path: path,
        body: body,
        token: token,
      );

  /// Makes sure this device's key exists and the backend knows it. Never
  /// fails the refresh: without a registered key the account and the
  /// status still work, only paid services do not ([deviceError]).
  Future<void> _ensureDevice(AccountBackend backend, String token) async {
    final keys = _deviceKeys;
    final id = _account?.id;
    _deviceLost = null;
    _deviceLater = false;
    if (keys == null || id == null) return;
    try {
      var key = await keys.ensure(id);
      if (_token != token) return;
      _keyTimer?.cancel();
      _keyTry = 0;
      if (!key.created &&
          _deviceId != null &&
          _deviceThumbprint == key.thumbprint) {
        _deviceError = null;
        return;
      }
      for (var attempt = 0; ; attempt++) {
        try {
          final device = await backend.registerDevice(
            token,
            publicKey: key.publicKey,
            platform: platform,
            prove: _proverFor(keys, id),
          );
          if (_token != token) return;
          _deviceId = device.id;
          _deviceThumbprint = key.thumbprint;
          _deviceError = null;
          return;
        } on AccountException catch (e) {
          // This key was removed from the account (or belonged to another
          // one): the backend never takes it again. One new key.
          if (e.code == 'device_key_taken' && attempt == 0) {
            key = await keys.rotate(id);
            continue;
          }
          rethrow;
        }
      }
    } on DeviceKeyException catch (e) {
      if (_token != token) return;
      _unregistered(e.code);
      _deviceLater = true;
      if (_keyTry < _keyTries && !_disposed) {
        _keyTimer?.cancel();
        _keyTimer = Timer(
          keyAgain * (1 << _keyTry++),
          () => unawaited(refresh()),
        );
      }
    } on AccountException catch (e) {
      if (_token != token) return;
      // The session itself is gone: the refresh handles it.
      if (e.code == 'unauthorized') rethrow;
      // BUG-679: too many new devices lately is not just a busy backend.
      _unregistered(
        e.message == deviceRotationLimit ? deviceRotationLimit : e.code,
      );
      if (_lost(e)) {
        _deviceLost = e;
        _deviceLater = true;
      }
    }
  }

  void _unregistered(String code) {
    _deviceId = null;
    _deviceThumbprint = null;
    _deviceError = code;
  }

  /// The entitlement token, bound to this device when it is registered.
  /// A device removed elsewhere is registered again with a new key; a
  /// refused proof falls back to an unbound token.
  Future<AccountSubscription> _boundSubscription(
    AccountBackend backend,
    String token,
  ) async {
    final prove = _prover;
    if (prove == null) return backend.subscription(token);
    try {
      return await backend.subscription(token, prove: prove);
    } on AccountException catch (e) {
      if (_token != token) rethrow;
      switch (e.code) {
        case 'device_revoked' || 'device_unknown':
          _unregistered(e.code);
          if (e.code == 'device_revoked') {
            final id = _account?.id;
            try {
              if (id != null) await _deviceKeys?.rotate(id);
            } on DeviceKeyException catch (k) {
              _unregistered(k.code);
              return backend.subscription(token);
            }
          }
          await _ensureDevice(backend, token);
          final again = _prover;
          return again == null
              ? backend.subscription(token)
              : backend.subscription(token, prove: again);
        // This session enrolled another key (the key was replaced after
        // the registration): the status still comes, unbound; the next
        // sign-in registers the current key.
        case 'proof_rejected' || 'session_device_bound':
          return backend.subscription(token);
        default:
          rethrow;
      }
    }
  }

  Future<void> _forgetDeviceKey() async {
    final id = _account?.id;
    if (id == null) return;
    try {
      await _deviceKeys?.forget(id);
    } on DeviceKeyException catch (_) {
      // The backend no longer knows the account; a stale key is harmless.
    }
  }

  /// Asks the backend to check a store purchase and bind it to this
  /// account (after a purchase), then refreshes the status. Null without
  /// an account or when the backend cannot be reached: the store's own
  /// notification to the backend catches up later.
  Future<PurchaseClaim?> claimPurchase(StoreReceipt receipt) async {
    final backend = _backend;
    final token = _token;
    if (backend == null || token == null) return null;
    try {
      final claim = await backend.claimPurchase(
        token,
        source: receipt.source,
        id: receipt.id,
      );
      if (_token != token) return claim;
      if (claim.applied) {
        _claimRefused = false;
        await refresh();
      } else if (claim.awaitsStoreNotification) {
        // RevenueCat's webhook binds the purchase in a moment.
        _claimFollowUpTimer?.cancel();
        _claimFollowUpTimer = Timer(claimFollowUp, () => unawaited(refresh()));
      } else {
        _claimRefused = true;
        notifyListeners();
      }
      return claim;
    } on AccountException catch (e) {
      if (e.code == 'unauthorized' && _token == token) {
        await _forget();
        notifyListeners();
      }
      return null;
    }
  }

  /// A service token for [audience] (`relay`, `sync`, `push`, `proxy`,
  /// `ai`), reused until shortly before it expires. Throws
  /// [AccountException]: `not_configured` without an account or a
  /// registered device key, `plus_required` without Kinolune+.
  Future<ServiceToken> serviceToken(String audience) async {
    final backend = _backend;
    final token = _token;
    final prove = _prover;
    if (backend == null || token == null || prove == null) {
      throw const AccountException('not_configured', 'no registered device');
    }
    final kept = _serviceTokens[audience];
    if (kept != null && kept.expiresAtMs - 30000 > _nowMs()) return kept;
    // Two callers at once (a round and the event stream) ask once.
    final asked = _asking[audience];
    if (asked != null) return asked;
    final answer = _askServiceToken(backend, token, audience, prove);
    _asking[audience] = answer;
    try {
      return await answer;
    } finally {
      _asking.remove(audience);
    }
  }

  final _asking = <String, Future<ServiceToken>>{};

  Future<ServiceToken> _askServiceToken(
    AccountBackend backend,
    String token,
    String audience,
    RequestProver prove,
  ) async {
    final fresh = await backend.serviceToken(
      token,
      audience: audience,
      prove: prove,
    );
    // Signed out meanwhile: the token is of nobody here any more.
    if (_token != token) throw const AccountException('unauthorized');
    return _serviceTokens[audience] = fresh;
  }

  /// Forgets the kept token of [audience]: the service refused it.
  void dropServiceToken(String audience) => _serviceTokens.remove(audience);

  /// SYNC-022: "another device wrote to the cloud"
  /// ([AccountBackend.syncEvents]). Throws like [serviceToken].
  Stream<CloudEvent> syncEvents({String? peer}) =>
      Stream.fromFuture(serviceToken('sync'))
          .asyncExpand((service) {
            final backend = _backend;
            final prove = _prover;
            if (backend == null || prove == null) {
              throw const AccountException(
                'not_configured',
                'no registered device',
              );
            }
            return backend.syncEvents(service.token, peer: peer, prove: prove);
          })
          .handleError((Object e) {
            if (e is AccountException && e.code != 'network') {
              _serviceTokens.remove('sync');
            }
            Error.throwWithStackTrace(e, StackTrace.current);
          });

  /// One request to the paid service [audience]: its service token and a
  /// `Kinolune-Proof` of this device. A token the service refuses is
  /// dropped, so the next call fetches a new one.
  Future<PaidResponse> paidRequest(
    String audience, {
    required String method,
    required String path,
    List<int> body = const [],
  }) async {
    final backend = _backend;
    final prove = _prover;
    if (backend == null || prove == null) {
      throw const AccountException('not_configured', 'no registered device');
    }
    final service = await serviceToken(audience);
    try {
      return await backend.paidRequest(
        service.token,
        method: method,
        path: path,
        body: body,
        prove: prove,
      );
    } on AccountException {
      _serviceTokens.remove(audience);
      rethrow;
    }
  }

  /// What the backend answered after the end interests nobody.
  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _attempt++;
    _claimFollowUpTimer?.cancel();
    _readTimer?.cancel();
    _keyTimer?.cancel();
    _askTimer?.cancel();
    _endTimer?.cancel();
    avatar.dispose();
    super.dispose();
  }

  void _applyGrant() {
    final s = _subscription;
    if (s.status.entitles) {
      _entitlements.grant(
        s.features.isNotEmpty
            ? s.features
            : [
                for (final f in _entitlements.allFeatures())
                  // SUB-014: promised only while the backend has it.
                  if (f != 'provider_quota' || s.services.contains(f)) f,
              ],
        s.expiresAtMs,
      );
    } else {
      _entitlements.reset();
    }
  }

  /// Writes the session as it is now; without a token, removes it. When the
  /// keychain refuses, the session goes on, [error] is `not_saved` if the
  /// next start would not find the same sign-in, and [cameToFront] tries
  /// again. [byItself]: no step of the person, so nothing is asked after a
  /// Deny.
  Future<void> _persist({bool byItself = false}) async {
    if (byItself && _writeDenied) {
      if (notSaved) _error = 'not_saved';
      return;
    }
    final token = _token;
    final session = token == null
        ? null
        : jsonEncode({
            'token': token,
            'account': _account?.toJson(),
            'subscription': _subscription.toJson(),
            'device_id': ?_deviceId,
            'device_thumbprint': ?_deviceThumbprint,
          });
    try {
      await _store.write(sessionKey, session);
      _storedToken = token;
      _unsaved = false;
      _writeDenied = false;
    } on SecureStoreException catch (e) {
      debugPrint('Account session not saved: $e');
      _unsaved = true;
      _writeDenied = e.code == 'denied';
      if (notSaved) _error = 'not_saved';
    }
  }

  Future<void> _forget() async {
    _attempt++;
    _work++; // Whatever was asked for this account is over.
    _busy = false;
    _claimFollowUpTimer?.cancel();
    _claimRefused = false;
    _keyTimer?.cancel();
    _keyTry = 0;
    _askTimer?.cancel();
    _askTry = 0;
    _endTimer?.cancel();
    _endsAtMs = null;
    _deviceLost = null;
    _deviceLater = false;
    _token = null;
    _account = null;
    _isNew = false;
    avatar.end();
    _pending = null;
    _subscription = AccountSubscription.none;
    _offline = false;
    // The key stays for the next sign-in of this account (the same device,
    // no new device slot); only its registration is forgotten.
    _deviceId = null;
    _deviceThumbprint = null;
    _deviceError = null;
    _serviceTokens.clear();
    _refreshedAtMs = null;
    _phase = _backend == null
        ? AccountPhase.unavailable
        : AccountPhase.signedOut;
    _entitlements.reset();
    await _persist();
  }
}

AccountController? _shared;

/// The account of [sharedAccountController] in tests.
@visibleForTesting
set debugSharedAccount(AccountController? c) => _shared = c;

/// The account controller if the app has made one (the paywall ties store
/// purchases to it); null before the account slot was first shown.
AccountController? get currentAccountController => _shared;

/// The app's one account controller, created (and its saved session
/// restored) on first use.
AccountController sharedAccountController(SecureStore store) {
  final existing = _shared;
  if (existing != null) return existing;
  final c = _shared = AccountController.fromConfig(store);
  plusEntitlements.followAccount(c, c.allows);
  unawaited(c.restore());
  return c;
}
