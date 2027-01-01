// SPDX-License-Identifier: MPL-2.0
//
// SUB-010 (ADR-0222, docs/adr/0222-cloud-account-client.md): the client of
// our account backend (SUB-024). A cloud account has no password: the user
// signs in with Apple or Google, and a Kinolune+ subscription needs such an
// account (owner decision 2026-11-22). The backend's base URL comes from
// the build (`--dart-define=KINOLUNE_ACCOUNT_URL`); there is no production
// URL yet, so ordinary builds have no accounts at all. Everything free works
// without an account.
//
// The backend itself lives in a private repository; the app talks to it
// only through [AccountBackend], and tests use fakes of that interface (or
// a fake server on loopback), never the real service.
//
// The sign-in goes through the system browser on every platform: the app
// asks the backend for a sign-in page, opens it, and polls until the user
// has finished there (like a device-code flow). No provider SDK and no
// callback scheme is needed, so it works on desktops ("through the
// browser", ROADMAP SUB-010), on F-Droid builds and on TVs (QR code later).
// The app shows a short confirmation code from the start; the sign-in page
// asks for it before it goes on to Apple or Google, so a sign-in link sent
// by somebody else is useless without this screen (link phishing, login
// CSRF; ADR-0222 §3).
// The native Apple and Google sheets plug in through [signInWithIdToken].

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'sync_events.dart';

export 'sync_events.dart';

/// Identity providers of a cloud account.
enum AccountProvider {
  apple,
  google;

  /// Name in the backend API.
  String get wire => name;

  static AccountProvider? fromWire(String? v) =>
      values.where((p) => p.wire == v).firstOrNull;
}

/// A ban of the account (SUB-027): why, and until when (null = until
/// lifted). Cloud features stop; everything local keeps working.
class AccountBan {
  const AccountBan({
    required this.reason,
    this.untilMs,
    this.cancelInStore = const [],
  });

  final String reason;
  final int? untilMs;

  /// Subscriptions only the user can stop (`app_store`, `store`): the
  /// backend cancelled the others itself (SUB-027).
  final List<String> cancelInStore;

  static AccountBan? fromWire(Object? j) => switch (j) {
    {'reason': final String reason} => AccountBan(
      reason: reason,
      untilMs: switch (j['until_ms']) {
        final num u => u.toInt(),
        _ => null,
      },
      cancelInStore: switch (j['cancel_in_store']) {
        final List<Object?> l => [...l.whereType<String>()],
        _ => const [],
      },
    ),
    _ => null,
  };

  AccountBan withCancelInStore(Object? wire) => AccountBan(
    reason: reason,
    untilMs: untilMs,
    cancelInStore: switch (wire) {
      final List<Object?> l => [...l.whereType<String>()],
      _ => cancelInStore,
    },
  );

  Map<String, Object?> toJson() => {
    'reason': reason,
    'until_ms': ?untilMs,
    if (cancelInStore.isNotEmpty) 'cancel_in_store': cancelInStore,
  };
}

/// The signed-in cloud account.
class CloudAccount {
  const CloudAccount({
    required this.id,
    required this.provider,
    this.email,
    this.name,
    this.purchaseRef,
    this.ban,
    this.avatars = false,
    this.avatarKey,
  });

  /// The backend keeps account photos (SUB-042): it named the field, with a
  /// photo or without. Neither this nor [avatarKey] is saved.
  final bool avatars;

  /// Names the account's photo of now; null without one.
  final String? avatarKey;

  /// A ban in force, as the backend reported it (SUB-027).
  final AccountBan? ban;

  /// Opaque account id of the backend.
  final String id;
  final AccountProvider provider;

  /// For service mail only (may be Apple's private relay address).
  final String? email;
  final String? name;

  /// The account's purchase reference (SUB-033): StoreKit
  /// `appAccountToken` and Play `obfuscatedAccountId` of its purchases.
  /// Opaque, not the account id; null until `GET v1/account` named it.
  final String? purchaseRef;

  /// What the account screen shows after "Signed in as".
  String get label => email ?? name ?? id;

  /// The saved form ([toJson]).
  factory CloudAccount.fromJson(Map<String, Object?> j) => CloudAccount(
    id: j['id']! as String,
    provider:
        AccountProvider.fromWire(j['provider'] as String?) ??
        AccountProvider.google,
    email: j['email'] as String?,
    name: j['name'] as String?,
    purchaseRef: j['purchase_ref'] as String?,
    ban: AccountBan.fromWire(j['ban']),
  );

  /// The backend's `GET v1/account`: `{account_id, identities: [{provider,
  /// email?}], purchase_ref}`. The first identity names the provider; [fallback] is the
  /// provider the user just signed in with.
  factory CloudAccount.fromWire(
    Map<String, Object?> j, {
    AccountProvider fallback = AccountProvider.google,
  }) {
    final id = j['account_id'];
    if (id is! String || id.isEmpty) {
      throw const AccountException('server', 'no account id');
    }
    final first = switch (j['identities']) {
      [final Map<String, Object?> i, ...] => i,
      _ => const <String, Object?>{},
    };
    return CloudAccount(
      id: id,
      provider:
          AccountProvider.fromWire(first['provider'] as String?) ?? fallback,
      email: first['email'] as String?,
      purchaseRef: switch (j['purchase_ref']) {
        final String r when r.isNotEmpty => r,
        _ => null,
      },
      ban: AccountBan.fromWire(j['ban'])
          ?.withCancelInStore(j['cancel_in_store']),
      avatars: j.containsKey('avatar'),
      avatarKey: switch (j['avatar']) {
        {'key': final String key} when avatarKeyPattern.hasMatch(key) => key,
        _ => null,
      },
    );
  }

  /// What the key of a photo may look like; it goes into a path.
  static final avatarKeyPattern = RegExp(r'^[A-Za-z0-9_-]{22,64}$');

  Map<String, Object?> toJson() => {
    'id': id,
    'provider': provider.wire,
    'email': ?email,
    'name': ?name,
    'purchase_ref': ?purchaseRef,
    'ban': ?ban?.toJson(),
  };
}

/// State of the Kinolune+ subscription as the backend reports it.
enum SubscriptionStatus {
  none,
  trial,
  active,

  /// Payment failed, the store still keeps the features on for a while.
  grace,
  expired;

  static SubscriptionStatus fromWire(String? v) =>
      values.where((s) => s.name == v).firstOrNull ?? none;

  /// Whether the features of the plan are on.
  bool get entitles => this == trial || this == active || this == grace;
}

/// The subscription of the account. The features are the stable names of
/// `Entitlements` (`push`, `cloud_sync`…, ADR-0136 §2); whether a feature
/// works is decided by the core's `Entitlements`, not by this object.
class AccountSubscription {
  const AccountSubscription({
    this.status = SubscriptionStatus.none,
    this.plan,
    this.features = const [],
    this.expiresAtMs,
    this.willRenew = false,
    this.store,
    this.token,
    this.tokenExpiresAtMs,
    this.cloudReadOnly = false,
    this.services = const [],
    this.freeUntilMs,
  });

  static const none = AccountSubscription();

  final SubscriptionStatus status;

  /// `plus`, `monthly`, `annual`…; null without a subscription.
  final String? plan;

  /// Features of the plan; empty with an entitling [status] means the
  /// whole Kinolune+ plan (every feature `Entitlements` knows).
  final List<String> features;

  /// End of the paid (or trial) period, Unix ms.
  final int? expiresAtMs;
  final bool willRenew;

  /// Where it was bought: `app_store`, `play`, `web`; null without one.
  final String? store;

  /// The signed entitlement token of the backend (Ed25519, verified offline
  /// by `pa-plus-token` once the core wires it, SUB-032); kept with the
  /// session, never shown.
  final String? token;

  /// When [token] must be fetched again, Unix ms.
  final int? tokenExpiresAtMs;

  /// Kinolune+ ended a short while ago: what is in the cloud can still be
  /// read (restored on a new device), nothing is written.
  final bool cloudReadOnly;

  /// What the backend's services give this account now (stable names).
  /// Metadata through Kinolune+ (`provider_quota`, SUB-014) is offered only
  /// when it is named here: a backend may have no provider to ask.
  final List<String> services;

  /// When Kinolune+ given for free (a gift code) ends or ended, Unix ms;
  /// null without one and while anything bought runs (SUB-028).
  final int? freeUntilMs;

  /// The backend's `GET v1/entitlement`: `{token, plan: free|plus,
  /// until_ms?, read_only, exp_ms, services?, free_until_ms?}`. `plus` is the whole plan
  /// until `until_ms`.
  factory AccountSubscription.fromWire(Map<String, Object?> j) {
    final plus = j['plan'] == 'plus';
    return AccountSubscription(
      status: plus ? SubscriptionStatus.active : SubscriptionStatus.none,
      plan: plus ? 'plus' : null,
      expiresAtMs: plus ? (j['until_ms'] as num?)?.toInt() : null,
      token: j['token'] as String?,
      tokenExpiresAtMs: (j['exp_ms'] as num?)?.toInt(),
      cloudReadOnly: !plus && j['read_only'] == true,
      services: _strings(j['services']),
      freeUntilMs: (j['free_until_ms'] as num?)?.toInt(),
    );
  }

  factory AccountSubscription.fromJson(Map<String, Object?> j) =>
      AccountSubscription(
        status: SubscriptionStatus.fromWire(j['status'] as String?),
        plan: j['plan'] as String?,
        features: _strings(j['features']),
        expiresAtMs: (j['expires_at_ms'] as num?)?.toInt(),
        willRenew: j['will_renew'] == true,
        store: j['store'] as String?,
        token: j['token'] as String?,
        tokenExpiresAtMs: (j['token_expires_at_ms'] as num?)?.toInt(),
        cloudReadOnly: j['cloud_read_only'] == true,
        services: _strings(j['services']),
        freeUntilMs: (j['free_until_ms'] as num?)?.toInt(),
      );

  static List<String> _strings(Object? list) => [
    if (list is List)
      for (final s in list)
        if (s is String) s,
  ];

  Map<String, Object?> toJson() => {
    'status': status.name,
    'plan': ?plan,
    'features': features,
    'expires_at_ms': ?expiresAtMs,
    'will_renew': willRenew,
    'store': ?store,
    'token': ?token,
    'token_expires_at_ms': ?tokenExpiresAtMs,
    if (cloudReadOnly) 'cloud_read_only': true,
    if (services.isNotEmpty) 'services': services,
    'free_until_ms': ?freeUntilMs,
  };
}

/// A browser sign-in that the user finishes in the browser.
class BrowserSignIn {
  const BrowserSignIn({
    required this.requestId,
    required this.url,
    this.provider = AccountProvider.google,
    this.interval = const Duration(seconds: 2),
    this.expiresIn = const Duration(minutes: 10),
    this.userCode,
    this.toApp = false,
  });

  final String requestId;
  final AccountProvider provider;

  /// The page to open (our backend, which redirects to Apple or Google).
  final Uri url;

  /// The confirmation code the user enters on that page (`XXXX-XXXX`);
  /// null when the backend did not send one.
  final String? userCode;
  final Duration interval;
  final Duration expiresIn;

  /// The page ends in the window of this app with a ticket and asks for no
  /// code ([SignInWindowSource]).
  final bool toApp;

  /// The page speaks [language] (`uk`), the one of the app: the browser may
  /// have another. A backend that does not know it goes by the browser.
  BrowserSignIn speaking(String? language) => language == null
      ? this
      : BrowserSignIn(
          requestId: requestId,
          url: url.replace(
            queryParameters: {...url.queryParameters, 'hl': language},
          ),
          provider: provider,
          interval: interval,
          expiresIn: expiresIn,
          userCode: userCode,
          toApp: toApp,
        );
}

/// A signed-in session: the bearer token and the account.
class AccountSession {
  const AccountSession({
    required this.token,
    required this.account,
    this.created = false,
  });

  final String token;
  final CloudAccount account;

  /// Nobody had this account before this very sign-in.
  final bool created;
}

/// Why an account call failed. [code]: `not_configured`, `network`,
/// `unauthorized` (the session is gone), `denied` (the user cancelled in
/// the browser, or the backend refused), `expired` (the sign-in page timed
/// out), `server`; for device keys and paid requests (SUB-033) also
/// `proof_rejected` (the request proof did not pass; the session is fine),
/// `device_revoked`, `device_unknown`, `device_key_taken`, `device_limit`,
/// `rate_limited`, `plus_required`, `read_only`, `service_not_ready`;
/// `provider_disabled` (this way to sign in is off on the backend).
class AccountException implements Exception {
  const AccountException(this.code, [this.message, this.retryAfter]);

  final String code;
  final String? message;

  /// How long the backend asked to be left alone (`rate_limited`), when it
  /// said so.
  final Duration? retryAfter;

  @override
  String toString() =>
      'AccountException($code${message == null ? '' : ': $message'})';
}

/// Signs one request with this device's key: returns the `Kinolune-Proof`
/// header for [method], [path] (with the query, exactly as sent), the raw
/// [body] and the bearer [token] the request carries (SUB-033).
typedef RequestProver = Future<String> Function({
  required String method,
  required String path,
  required List<int> body,
  String? token,
});

/// This device as the backend registered it.
class RegisteredDevice {
  const RegisteredDevice({required this.id, required this.thumbprint});

  final String id;

  /// Thumbprint of the device key the backend knows.
  final String thumbprint;
}

/// The backend's answer to a purchase `claim`: `applied`, `duplicate`,
/// `ignored` or `refused` (with a reason code).
class PurchaseClaim {
  const PurchaseClaim({required this.status, this.reason});

  final String status;
  final String? reason;

  /// The purchase now counts for this account.
  bool get applied => status == 'applied' || status == 'duplicate';

  /// A bare App Store transaction number of a purchase that names no
  /// account: not an error, the store's notification (RevenueCat) binds it
  /// shortly; only StoreKit's signed transaction would bind it at once.
  bool get awaitsStoreNotification =>
      status == 'refused' && reason == 'signed transaction required';
}

/// A short token for one paid service, bound to this device's key.
class ServiceToken {
  const ServiceToken({
    required this.token,
    required this.audience,
    required this.expiresAtMs,
    this.readOnly = false,
  });

  final String token;

  /// The service: `relay`, `sync`, `push`, `proxy`, `ai`.
  final String audience;
  final int expiresAtMs;

  /// Only the 30 read-only days of the cloud after Kinolune+ ended.
  final bool readOnly;
}

/// The answer of a paid service.
class PaidResponse {
  const PaidResponse(this.status, this.body);

  final int status;
  final Uint8List body;
}

/// A backend that says which ways to sign in it takes (SUB-040). Apart from
/// [AccountBackend]: older backends and simple fakes do not know it.
abstract interface class SignInProvidersSource {
  /// Null when the backend is too old to say.
  Future<Set<AccountProvider>?> signInProviders();
}

/// A backend whose sign-in page can end in the window of the app (SUB-050).
/// Apart from [AccountBackend] for the same reason as [SignInProvidersSource].
abstract interface class SignInWindowSource {
  /// Starts a sign-in for a window. [challenge] is the SHA-256 (base64url) of
  /// a secret this device keeps until [finishWindowSignIn]. A backend that
  /// does not know windows answers with the page that asks for the code
  /// (`toApp` is false).
  Future<BrowserSignIn> startWindowSignIn(
    AccountProvider provider,
    String challenge, {
    int? port,
  });

  /// The session for the ticket the window brought.
  Future<AccountSession?> finishWindowSignIn(
    BrowserSignIn request, {
    required String ticket,
    required String verifier,
  });
}

/// A backend that keeps a photo of the account (SUB-042). Apart from
/// [AccountBackend] for the same reason as [SignInProvidersSource]. Every
/// call needs the session of the account the photo is of.
abstract interface class AccountAvatarSource {
  /// The photo [key] as JPEG; null when there is no such photo (any more).
  Future<Uint8List?> avatar(String token, String key);

  /// Replaces the photo with [png]; returns the key of the new one.
  Future<String> setAvatar(String token, Uint8List png);

  /// Takes the photo away; a later sign-in does not bring it back.
  Future<void> removeAvatar(String token);
}

/// A device of the account as the backend knows it (BUG-410).
class AccountDevice {
  const AccountDevice({required this.id, this.platform, this.lastSeen});

  final String id;

  /// `android`, `ios`, `windows`…; null when it did not say.
  final String? platform;
  final DateTime? lastSeen;
}

/// A backend that shows the devices of the account to its person and ends
/// every sign-in at once (BUG-410).
abstract interface class AccountSessionsSource {
  /// Without those that are signed out already, seen last first.
  Future<List<AccountDevice>> accountDevices(String token);

  /// Ends every sign-in of the account, this one too, also those of
  /// devices that are not in the list.
  Future<void> signOutEverywhere(String token);
}

/// A backend that lists the devices of the account and signs one out
/// (SUB-043). Apart from [AccountBackend] for the same reason as
/// [SignInProvidersSource].
abstract interface class AccountDevicesSource {
  /// Their ids at the backend, this device among them.
  Future<List<String>> devices(String token);

  /// Its session and tokens end at once.
  Future<void> removeDevice(String token, String id);
}

/// Our account backend (SUB-024, private repository). The calls the app
/// makes are described in ADR-0222.
abstract class AccountBackend {
  /// Starts a browser sign-in with [provider].
  Future<BrowserSignIn> startBrowserSignIn(AccountProvider provider);

  /// The session once the user has finished in the browser, null while
  /// still waiting. Throws `denied` or `expired`.
  Future<AccountSession?> pollBrowserSignIn(BrowserSignIn request);

  /// Signs in with an identity token of the native Apple or Google sheet.
  Future<AccountSession> signInWithIdToken(
    AccountProvider provider,
    String idToken, {
    String? nonce,
  });

  Future<CloudAccount> account(String token);

  /// The entitlement token. With [prove] (a registered device) the backend
  /// binds the token to this device.
  Future<AccountSubscription> subscription(
    String token, {
    RequestProver? prove,
  });

  /// Registers this device's key: [prove] must sign with that very key
  /// (`POST v1/devices`, SUB-033). Registering the same key again is fine.
  Future<RegisteredDevice> registerDevice(
    String token, {
    required String publicKey,
    String? platform,
    required RequestProver prove,
  });

  /// Asks the backend to check a store purchase with the store and bind it
  /// to this account (`POST v1/purchases/claim`): after a purchase, so the
  /// account does not wait for the store's notification.
  Future<PurchaseClaim> claimPurchase(
    String token, {
    required String source,
    required String id,
  });

  /// A service token for [audience], bound to this device
  /// (`POST v1/service-token`).
  Future<ServiceToken> serviceToken(
    String token, {
    required String audience,
    required RequestProver prove,
  });

  /// One request to a paid service with [serviceToken] and a proof by this
  /// device. Answers other than 2xx come back as they are, except that a
  /// refused proof or token throws.
  Future<PaidResponse> paidRequest(
    String serviceToken, {
    required String method,
    required String path,
    List<int> body,
    required RequestProver prove,
  });

  /// SYNC-022: numbers that grow when another device of the account wrote
  /// to the cloud (`GET v1/sync/events`, with a `sync` [serviceToken]), the
  /// first one at once, with the files changed since the one before if the
  /// backend names them (SYNC-025). The stream ends when
  /// the backend closes it (the token ran out, a deploy); it fails with
  /// [AccountException] when it is refused or the connection is lost.
  ///
  /// With [peer], the id of this device in its family, also who else
  /// listens and the frames of the remote for it (SUB-039).
  Stream<CloudEvent> syncEvents(
    String serviceToken, {
    String? peer,
    required RequestProver prove,
  });

  /// SUB-013: this device gets pushes at [pushToken] of [platform]
  /// (`apns`, `fcm`, `unifiedpush`); [remove] stops it. Signed with the
  /// device key. Throws `push_not_configured` where the backend has no
  /// keys for that platform.
  Future<void> pushTarget(
    String token, {
    required String platform,
    required String pushToken,
    required RequestProver prove,
    bool remove = false,
  });

  /// Redeems a gift code (`POST v1/gift/redeem`, SUB-028): returns the end
  /// of Kinolune+ by gift. Throws `gift_code_invalid`, `gift_code_unknown`,
  /// `gift_code_used`, `gift_code_expired` or `rate_limited`.
  Future<int> redeemGift(String token, String code);

  /// Ends the session on the backend.
  Future<void> signOut(String token);

  /// Deletes the account and everything the backend keeps about it
  /// (App Store 5.1.1(v)). Local data on the devices stays. Returns whether
  /// a store subscription may still be running: Apple and Google do not let
  /// us cancel it, the user does that in the store.
  Future<bool> deleteAccount(String token);

  /// Everything the backend keeps about the account, as JSON (GDPR art. 20).
  Future<Uint8List> exportData(String token);
}

/// [AccountBackend] over HTTPS with `dart:io`.
class HttpAccountBackend
    implements
        AccountBackend,
        SignInProvidersSource,
        SignInWindowSource,
        AccountAvatarSource,
        AccountDevicesSource,
        AccountSessionsSource {
  HttpAccountBackend(this.baseUrl, {HttpClient? client})
    : _client = client ?? HttpClient() {
    _client.connectionTimeout = const Duration(seconds: 15);
  }

  /// Base URL of the backend; HTTPS, or plain HTTP on loopback (tests and
  /// a local backend in development).
  final Uri baseUrl;
  final HttpClient _client;

  static const _timeout = Duration(seconds: 30);

  /// Whether [url] may carry account tokens: HTTPS, or a loopback address.
  static bool isAllowedBase(Uri url) {
    if (url.scheme == 'https' && url.host.isNotEmpty) return true;
    if (url.scheme != 'http') return false;
    return url.host == 'localhost' ||
        url.host == '127.0.0.1' ||
        url.host == '::1' ||
        url.host == '[::1]';
  }

  Uri _url(String path) {
    final base = baseUrl.path.endsWith('/')
        ? baseUrl
        : baseUrl.replace(path: '${baseUrl.path}/');
    return base.resolve(path);
  }

  /// The path with the query as `HttpClient` sends it: what a proof signs.
  static String signedPath(Uri url) =>
      url.hasQuery ? '${url.path}?${url.query}' : url.path;

  Future<(int, Uint8List)> _send(
    String method,
    String path, {
    String? token,
    Map<String, Object?>? body,
    List<int>? rawBody,
    ContentType? contentType,
    int? maxBytes,
    RequestProver? prove,
  }) async {
    final url = _url(path);
    final payload =
        rawBody ?? (body == null ? null : utf8.encode(jsonEncode(body)));
    // Signed before the connection opens: a slow connect must not eat into
    // the proof's time window.
    final proof = prove == null
        ? null
        : await prove(
            method: method,
            path: signedPath(url),
            body: payload ?? const [],
            token: token,
          );
    try {
      final req = await _client.openUrl(method, url).timeout(_timeout);
      req.followRedirects = false;
      req.headers.set(HttpHeaders.acceptHeader, 'application/json');
      if (token != null) {
        req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      }
      if (proof != null) req.headers.set(proofHeader, proof);
      if (payload != null) {
        req.headers.contentType = contentType ?? ContentType.json;
        // Not chunked: some proxies refuse a body of unknown length.
        req.contentLength = payload.length;
        req.add(payload);
      }
      final res = await req.close().timeout(_timeout);
      final bytes = await res
          .fold<BytesBuilder>(BytesBuilder(), (b, chunk) {
            if (maxBytes != null && b.length + chunk.length > maxBytes) {
              throw const AccountException('server', 'answer too large');
            }
            return b..add(chunk);
          })
          .timeout(_timeout);
      return (res.statusCode, bytes.takeBytes());
    } on TimeoutException {
      throw const AccountException('network', 'timeout');
    } on IOException catch (e) {
      throw AccountException('network', '$e');
    }
  }

  static Map<String, Object?> _json(Uint8List body) {
    try {
      final v = jsonDecode(utf8.decode(body));
      if (v is Map<String, Object?>) return v;
    } catch (_) {}
    throw const AccountException('server', 'not a JSON object');
  }

  /// Header of the request proof (`pa-plus-token` `PROOF_HEADER`).
  static const proofHeader = 'kinolune-proof';

  /// Error codes of the backend that the app handles by name.
  static const _namedErrors = {
    'device_revoked',
    'device_unknown',
    'device_key_taken',
    'device_limit',
    'plus_required',
    'read_only',
    'service_not_ready',
    // QA-024: the session already enrolled another device key (409 on
    // `POST v1/devices`, 403 on what that key alone may ask for).
    'session_device_bound',
    // SUB-027/SUB-028.
    'account_banned',
    'gift_code_invalid',
    'gift_code_unknown',
    'gift_code_used',
    'gift_code_expired',
    'push_not_configured',
    // SUB-040: this way to sign in is off on the backend.
    'provider_disabled',
  };

  static Never _fail(int status, [Uint8List? body]) {
    final code = switch (body) {
      final b? when b.isNotEmpty => switch (_tryJson(b)?['error']) {
        final String c => c,
        _ => null,
      },
      _ => null,
    };
    if (code != null) {
      // A refused request proof is not a lost session: never sign out
      // for it (clock skew, a replayed nonce).
      if (code.startsWith('proof_')) {
        throw AccountException('proof_rejected', code);
      }
      if (_namedErrors.contains(code)) throw AccountException(code);
      if (code == 'device_rotation_limit' || code == 'rate_limited') {
        throw AccountException('rate_limited', code);
      }
    }
    switch (status) {
      case 401:
        throw const AccountException('unauthorized');
      case 403:
        throw const AccountException('denied');
      case 410:
        throw const AccountException('expired');
      case 429:
        throw const AccountException('rate_limited');
      case 503:
        throw const AccountException('not_configured');
      default:
        throw AccountException('server', 'HTTP $status');
    }
  }

  static Map<String, Object?>? _tryJson(Uint8List body) {
    try {
      final v = jsonDecode(utf8.decode(body));
      if (v is Map<String, Object?>) return v;
    } catch (_) {}
    return null;
  }

  Future<Map<String, Object?>> _call(
    String method,
    String path, {
    String? token,
    Map<String, Object?>? body,
    RequestProver? prove,
  }) async {
    final (status, bytes) = await _send(
      method,
      path,
      token: token,
      body: body,
      prove: prove,
    );
    if (status < 200 || status > 299) _fail(status, bytes);
    return _json(bytes);
  }

  /// A call whose answer has no body (204).
  Future<void> _callEmpty(
    String method,
    String path,
    String token, {
    Map<String, Object?>? body,
    RequestProver? prove,
  }) async {
    final (status, bytes) = await _send(
      method,
      path,
      token: token,
      body: body,
      prove: prove,
    );
    if (status < 200 || status > 299) _fail(status, bytes);
  }

  /// A sign-in answer: `{account_id, session, session_expires_ms}`. The
  /// e-mail comes with the next `GET v1/account`.
  static AccountSession _session(
    Map<String, Object?> j,
    AccountProvider provider,
  ) {
    final token = j['session'];
    final id = j['account_id'];
    if (token is! String || token.isEmpty || id is! String || id.isEmpty) {
      throw const AccountException('server', 'no session');
    }
    return AccountSession(
      token: token,
      account: CloudAccount(id: id, provider: provider),
      created: j['created'] == true,
    );
  }

  /// What a confirmation code from the backend may look like.
  static final userCodePattern = RegExp(r'^[A-Z0-9]{2,8}(-[A-Z0-9]{2,8})?$');

  @override
  Future<Set<AccountProvider>?> signInProviders() async {
    final (status, bytes) = await _send('GET', 'v1/auth/providers');
    // A backend from before the question.
    if (status == 404 || status == 405) return null;
    if (status != 200) _fail(status, bytes);
    return switch (_json(bytes)['providers']) {
      final List<Object?> names => {
        // A way this app does not know yet is not shown.
        for (final n in names.whereType<String>()) ?AccountProvider.fromWire(n),
      },
      _ => throw const AccountException('server', 'no providers'),
    };
  }

  @override
  Future<BrowserSignIn> startBrowserSignIn(AccountProvider provider) =>
      _startPage(provider, const {});

  @override
  Future<BrowserSignIn> startWindowSignIn(
    AccountProvider provider,
    String challenge, {
    int? port,
  }) => _startPage(provider, {
    'return': 'app',
    'challenge': challenge,
    'port': ?port,
  });

  Future<BrowserSignIn> _startPage(
    AccountProvider provider,
    Map<String, Object?> body,
  ) async {
    final j = await _call(
      'POST',
      'v1/auth/${provider.wire}/browser',
      body: body,
    );
    final url = Uri.tryParse('${j['url']}');
    if (j['request_id'] is! String || url == null || !isAllowedBase(url)) {
      throw const AccountException('server', 'bad sign-in page');
    }
    final code = j['user_code'];
    return BrowserSignIn(
      requestId: j['request_id']! as String,
      provider: provider,
      url: url,
      // Only short plain codes are shown: nothing else of the answer
      // reaches the screen.
      userCode: code is String && userCodePattern.hasMatch(code) ? code : null,
      interval: Duration(seconds: (j['interval_s'] as num?)?.toInt() ?? 2),
      expiresIn: Duration(seconds: (j['expires_in_s'] as num?)?.toInt() ?? 600),
      toApp: j['app_return'] == true,
    );
  }

  @override
  Future<AccountSession?> pollBrowserSignIn(BrowserSignIn request) =>
      _poll(request, const {});

  @override
  Future<AccountSession?> finishWindowSignIn(
    BrowserSignIn request, {
    required String ticket,
    required String verifier,
  }) => _poll(request, {'ticket': ticket, 'verifier': verifier});

  Future<AccountSession?> _poll(
    BrowserSignIn request,
    Map<String, Object?> proof,
  ) async {
    final (status, bytes) = await _send(
      'POST',
      'v1/auth/browser/poll',
      body: {'request_id': request.requestId, ...proof},
    );
    if (status == 202) return null;
    if (status != 200) _fail(status);
    return _session(_json(bytes), request.provider);
  }

  @override
  Future<AccountSession> signInWithIdToken(
    AccountProvider provider,
    String idToken, {
    String? nonce,
  }) async => _session(
    await _call(
      'POST',
      'v1/auth/${provider.wire}',
      body: {'id_token': idToken, 'nonce': ?nonce},
    ),
    provider,
  );

  @override
  Future<CloudAccount> account(String token) async =>
      CloudAccount.fromWire(await _call('GET', 'v1/account', token: token));

  /// The largest photo the app takes from the backend, bytes.
  static const maxAvatarBytes = 256 * 1024;

  @override
  Future<Uint8List?> avatar(String token, String key) async {
    if (!CloudAccount.avatarKeyPattern.hasMatch(key)) return null;
    final (status, bytes) = await _send(
      'GET',
      'v1/account/avatar/$key',
      token: token,
      maxBytes: maxAvatarBytes,
    );
    if (status == 404) return null;
    if (status != 200) _fail(status, bytes);
    if (bytes case [0xFF, 0xD8, 0xFF, ...]) return bytes;
    throw const AccountException('server', 'not a JPEG');
  }

  @override
  Future<String> setAvatar(String token, Uint8List png) async {
    final (status, bytes) = await _send(
      'PUT',
      'v1/account/avatar',
      token: token,
      rawBody: png,
      contentType: ContentType('image', 'png'),
    );
    if (status != 200) _fail(status, bytes);
    return switch (_json(bytes)['avatar']) {
      {'key': final String key}
          when CloudAccount.avatarKeyPattern.hasMatch(key) =>
        key,
      _ => throw const AccountException('server', 'no photo key'),
    };
  }

  @override
  Future<void> removeAvatar(String token) =>
      _callEmpty('DELETE', 'v1/account/avatar', token);

  @override
  Future<void> pushTarget(
    String token, {
    required String platform,
    required String pushToken,
    required RequestProver prove,
    bool remove = false,
  }) async {
    await _callEmpty(
      remove ? 'DELETE' : 'POST',
      'v1/push/targets',
      token,
      body: {'platform': platform, 'token': pushToken},
      prove: prove,
    );
  }

  @override
  Future<int> redeemGift(String token, String code) async {
    final j = await _call(
      'POST',
      'v1/gift/redeem',
      token: token,
      body: {'code': code},
    );
    final until = j['until_ms'];
    if (until is! num) throw const AccountException('server', 'no until_ms');
    return until.toInt();
  }

  @override
  Future<AccountSubscription> subscription(
    String token, {
    RequestProver? prove,
  }) async => AccountSubscription.fromWire(
    await _call('GET', 'v1/entitlement', token: token, prove: prove),
  );

  @override
  Future<RegisteredDevice> registerDevice(
    String token, {
    required String publicKey,
    String? platform,
    required RequestProver prove,
  }) async {
    final j = await _call(
      'POST',
      'v1/devices',
      token: token,
      body: {'public_key': publicKey, 'platform': ?platform},
      prove: prove,
    );
    final id = j['device_id'];
    if (id is! String || id.isEmpty) {
      throw const AccountException('server', 'no device id');
    }
    return RegisteredDevice(
      id: id,
      thumbprint: j['thumbprint'] as String? ?? '',
    );
  }

  @override
  Future<PurchaseClaim> claimPurchase(
    String token, {
    required String source,
    required String id,
  }) async {
    final j = await _call(
      'POST',
      'v1/purchases/claim',
      token: token,
      body: {'source': source, 'id': id},
    );
    final status = j['status'];
    if (status is! String) {
      throw const AccountException('server', 'no claim status');
    }
    return PurchaseClaim(status: status, reason: j['reason'] as String?);
  }

  @override
  Future<ServiceToken> serviceToken(
    String token, {
    required String audience,
    required RequestProver prove,
  }) async {
    final j = await _call(
      'POST',
      'v1/service-token',
      token: token,
      body: {'aud': audience},
      prove: prove,
    );
    final t = j['token'];
    final exp = j['exp_ms'];
    if (t is! String || t.isEmpty || exp is! num) {
      throw const AccountException('server', 'no service token');
    }
    return ServiceToken(
      token: t,
      audience: j['aud'] as String? ?? audience,
      expiresAtMs: exp.toInt(),
      readOnly: j['read_only'] == true,
    );
  }

  @override
  Future<PaidResponse> paidRequest(
    String serviceToken, {
    required String method,
    required String path,
    List<int> body = const [],
    required RequestProver prove,
  }) async {
    final (status, bytes) = await _send(
      method,
      path,
      token: serviceToken,
      rawBody: body.isEmpty ? null : body,
      prove: prove,
    );
    // Refusals of the gate throw; the service's own answers come back.
    if (status == 401 || status == 403 || status == 429) _fail(status, bytes);
    return PaidResponse(status, bytes);
  }

  /// The backend says something at least every 20 s.
  static const _silence = Duration(seconds: 50);

  @override
  Stream<CloudEvent> syncEvents(
    String serviceToken, {
    String? peer,
    required RequestProver prove,
  }) {
    // Not `async*`: a cancel must close the connection at once, not when
    // the next number comes.
    late final StreamController<CloudEvent> out;
    StreamSubscription<String>? lines;
    var cancelled = false;
    Future<void> fail(Object e) async {
      if (cancelled) return;
      out.addError(switch (e) {
        AccountException() => e,
        TimeoutException() => const AccountException('network', 'timeout'),
        _ => AccountException('network', '$e'),
      });
      await out.close();
    }

    Future<void> open() async {
      try {
        final url = _url('v1/sync/events')
            .replace(queryParameters: peer == null ? null : {'peer': peer});
        final proof = await prove(
          method: 'GET',
          path: signedPath(url),
          body: const [],
          token: serviceToken,
        );
        final req = await _client.openUrl('GET', url).timeout(_timeout);
        req.followRedirects = false;
        req.headers
          ..set(HttpHeaders.acceptHeader, 'text/event-stream')
          ..set(HttpHeaders.authorizationHeader, 'Bearer $serviceToken')
          ..set(proofHeader, proof);
        final res = await req.close().timeout(_timeout);
        if (res.statusCode != 200) {
          final bytes = await res
              .fold<BytesBuilder>(BytesBuilder(), (b, chunk) => b..add(chunk))
              .timeout(_timeout);
          if (res.statusCode == HttpStatus.tooManyRequests) {
            final s = int.tryParse(
              res.headers.value(HttpHeaders.retryAfterHeader) ?? '',
            );
            throw AccountException(
              'rate_limited',
              null,
              s == null ? null : Duration(seconds: s),
            );
          }
          _fail(res.statusCode, bytes.takeBytes());
        }
        final events = SyncEventLines();
        lines = res
            .timeout(_silence)
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .listen(
              (line) {
                final event = events.take(line);
                if (event != null) out.add(event);
              },
              onError: (Object e) => unawaited(fail(e)),
              onDone: () => unawaited(out.close()),
              cancelOnError: true,
            );
        if (cancelled) await lines?.cancel();
      } catch (e) {
        await fail(e);
      }
    }

    out = StreamController<CloudEvent>(
      onListen: () => unawaited(open()),
      onCancel: () {
        cancelled = true;
        return lines?.cancel();
      },
    );
    return out.stream;
  }

  @override
  Future<List<String>> devices(String token) async => [
    for (final d in await accountDevices(token)) d.id,
  ];

  @override
  Future<List<AccountDevice>> accountDevices(String token) async {
    final j = await _call('GET', 'v1/devices', token: token);
    final out = [
      if (j['devices'] case final List<Object?> list)
        for (final d in list)
          if (d case {'id': final String id} && final Map<Object?, Object?> m
              when m['revoked'] != true)
            AccountDevice(
              id: id,
              platform: m['platform'] as String?,
              lastSeen: switch (m['last_seen_ms']) {
                final int ms => DateTime.fromMillisecondsSinceEpoch(ms),
                _ => null,
              },
            ),
    ];
    return out..sort(
      (a, b) => (b.lastSeen?.millisecondsSinceEpoch ?? 0).compareTo(
        a.lastSeen?.millisecondsSinceEpoch ?? 0,
      ),
    );
  }

  @override
  Future<void> signOutEverywhere(String token) =>
      _callEmpty('POST', 'v1/auth/logout-all', token);

  @override
  Future<void> removeDevice(String token, String id) async {
    final (status, bytes) = await _send(
      'DELETE',
      'v1/devices/${Uri.encodeComponent(id)}',
      token: token,
    );
    // 404: gone meanwhile.
    if (status != 404 && (status < 200 || status > 299)) _fail(status, bytes);
  }

  @override
  Future<void> signOut(String token) =>
      _callEmpty('POST', 'v1/auth/logout', token);

  @override
  Future<bool> deleteAccount(String token) async {
    final (status, bytes) = await _send('DELETE', 'v1/account', token: token);
    if (status == 204) return false;
    if (status < 200 || status > 299) _fail(status);
    return _json(bytes)['store_subscription_may_continue'] == true;
  }

  @override
  Future<Uint8List> exportData(String token) async {
    final (status, bytes) = await _send(
      'GET',
      'v1/account/export',
      token: token,
    );
    if (status != 200) _fail(status);
    return bytes;
  }
}
