// SPDX-License-Identifier: MPL-2.0
//
// SUB-010 (ADR-NNNN, docs/adr/NNNN-cloud-account-client.md): the client of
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
// The native Apple and Google sheets plug in through [signInWithIdToken].

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Identity providers of a cloud account.
enum AccountProvider {
  apple,
  google;

  /// Name in the backend API.
  String get wire => name;

  static AccountProvider? fromWire(String? v) =>
      values.where((p) => p.wire == v).firstOrNull;
}

/// The signed-in cloud account.
class CloudAccount {
  const CloudAccount({
    required this.id,
    required this.provider,
    this.email,
    this.name,
  });

  /// Opaque account id of the backend.
  final String id;
  final AccountProvider provider;

  /// For service mail only (may be Apple's private relay address).
  final String? email;
  final String? name;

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
  );

  /// The backend's `GET v1/account`: `{account_id, identities: [{provider,
  /// email?}]}`. The first identity names the provider; [fallback] is the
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
    );
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'provider': provider.wire,
    'email': ?email,
    'name': ?name,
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

  /// The backend's `GET v1/entitlement`: `{token, plan: free|plus,
  /// until_ms?, exp_ms}`. `plus` is the whole plan until `until_ms`.
  factory AccountSubscription.fromWire(Map<String, Object?> j) {
    final plus = j['plan'] == 'plus';
    return AccountSubscription(
      status: plus ? SubscriptionStatus.active : SubscriptionStatus.none,
      plan: plus ? 'plus' : null,
      expiresAtMs: plus ? (j['until_ms'] as num?)?.toInt() : null,
      token: j['token'] as String?,
      tokenExpiresAtMs: (j['exp_ms'] as num?)?.toInt(),
    );
  }

  factory AccountSubscription.fromJson(Map<String, Object?> j) =>
      AccountSubscription(
        status: SubscriptionStatus.fromWire(j['status'] as String?),
        plan: j['plan'] as String?,
        features: [
          for (final f in (j['features'] as List<Object?>? ?? const []))
            if (f is String) f,
        ],
        expiresAtMs: (j['expires_at_ms'] as num?)?.toInt(),
        willRenew: j['will_renew'] == true,
        store: j['store'] as String?,
        token: j['token'] as String?,
        tokenExpiresAtMs: (j['token_expires_at_ms'] as num?)?.toInt(),
      );

  Map<String, Object?> toJson() => {
    'status': status.name,
    'plan': ?plan,
    'features': features,
    'expires_at_ms': ?expiresAtMs,
    'will_renew': willRenew,
    'store': ?store,
    'token': ?token,
    'token_expires_at_ms': ?tokenExpiresAtMs,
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
  });

  final String requestId;
  final AccountProvider provider;

  /// The page to open (our backend, which redirects to Apple or Google).
  final Uri url;
  final Duration interval;
  final Duration expiresIn;
}

/// A signed-in session: the bearer token and the account.
class AccountSession {
  const AccountSession({required this.token, required this.account});

  final String token;
  final CloudAccount account;
}

/// Why an account call failed. [code]: `not_configured`, `network`,
/// `unauthorized` (the session is gone), `denied` (the user cancelled in
/// the browser), `expired` (the sign-in page timed out), `server`.
class AccountException implements Exception {
  const AccountException(this.code, [this.message]);

  final String code;
  final String? message;

  @override
  String toString() =>
      'AccountException($code${message == null ? '' : ': $message'})';
}

/// Our account backend (SUB-024, private repository). The calls the app
/// makes are described in ADR-NNNN.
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
  Future<AccountSubscription> subscription(String token);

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
class HttpAccountBackend implements AccountBackend {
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

  Future<(int, Uint8List)> _send(
    String method,
    String path, {
    String? token,
    Map<String, Object?>? body,
  }) async {
    try {
      final req = await _client.openUrl(method, _url(path)).timeout(_timeout);
      req.followRedirects = false;
      req.headers.set(HttpHeaders.acceptHeader, 'application/json');
      if (token != null) {
        req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      }
      if (body != null) {
        req.headers.contentType = ContentType.json;
        req.add(utf8.encode(jsonEncode(body)));
      }
      final res = await req.close().timeout(_timeout);
      final bytes = await res
          .fold<BytesBuilder>(BytesBuilder(), (b, chunk) => b..add(chunk))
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

  static Never _fail(int status) => switch (status) {
    401 => throw const AccountException('unauthorized'),
    403 => throw const AccountException('denied'),
    410 => throw const AccountException('expired'),
    // `provider_disabled`: this sign-in is not configured on the backend.
    503 => throw const AccountException('not_configured'),
    _ => throw AccountException('server', 'HTTP $status'),
  };

  Future<Map<String, Object?>> _call(
    String method,
    String path, {
    String? token,
    Map<String, Object?>? body,
  }) async {
    final (status, bytes) = await _send(method, path, token: token, body: body);
    if (status < 200 || status > 299) _fail(status);
    return _json(bytes);
  }

  Future<void> _callEmpty(String method, String path, String token) async {
    final (status, _) = await _send(method, path, token: token);
    if (status < 200 || status > 299) _fail(status);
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
    );
  }

  @override
  Future<BrowserSignIn> startBrowserSignIn(AccountProvider provider) async {
    final j = await _call('POST', 'v1/auth/${provider.wire}/browser', body: {});
    final url = Uri.tryParse('${j['url']}');
    if (j['request_id'] is! String || url == null || !isAllowedBase(url)) {
      throw const AccountException('server', 'bad sign-in page');
    }
    return BrowserSignIn(
      requestId: j['request_id']! as String,
      provider: provider,
      url: url,
      interval: Duration(seconds: (j['interval_s'] as num?)?.toInt() ?? 2),
      expiresIn: Duration(seconds: (j['expires_in_s'] as num?)?.toInt() ?? 600),
    );
  }

  @override
  Future<AccountSession?> pollBrowserSignIn(BrowserSignIn request) async {
    final (status, bytes) = await _send(
      'POST',
      'v1/auth/browser/poll',
      body: {'request_id': request.requestId},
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

  @override
  Future<AccountSubscription> subscription(String token) async =>
      AccountSubscription.fromWire(
        await _call('GET', 'v1/entitlement', token: token),
      );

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
