// SPDX-License-Identifier: MPL-2.0
//
// SUB-010, SUB-033: a fake account backend (the calls of ADR-0222) on
// loopback HTTP,
// so tests drive the real HttpAccountBackend without a network. The real
// backend lives in a private repository; this fake only answers in its
// shapes. Test mode only: fake tokens, fake accounts, no provider is
// contacted, the entitlement token is an opaque fake string.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;

class FakeAccountServer {
  FakeAccountServer._(this._server) {
    _server.listen(_handle);
  }

  static Future<FakeAccountServer> start() async => FakeAccountServer._(
    await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
  );

  final HttpServer _server;

  Uri get baseUrl => Uri.parse('http://127.0.0.1:${_server.port}/api/');

  /// Polls answered "pending" before the browser sign-in completes.
  int pendingPolls = 1;

  /// The user cancels in the browser.
  bool deny = false;

  /// Answer of `GET v1/entitlement` (`plan`, `until_ms`); the fake adds
  /// `token` and `exp_ms`.
  Map<String, Object?> entitlement = {'plan': 'free'};

  /// What the backend's services give a subscriber (`services`).
  List<String> services = const [
    'remote_relay',
    'cloud_sync',
    'push',
    'provider_quota',
    'ai',
  ];

  List<String> get _services =>
      entitlement['plan'] == 'plus' ? services : const [];

  /// `DELETE v1/account` reports a store subscription that keeps running.
  bool storeSubscriptionContinues = false;

  /// Every request as "METHOD /path".
  final requests = <String>[];
  final tokens = <String>{};
  bool deleted = false;

  static const token = 'fake-session-token'; // gitleaks:allow

  /// Sessions issued so far: the first is [token], later ones differ (a
  /// new sign-in is a new session at the real backend).
  int _issued = 0;
  String _issue() {
    final t = _issued++ == 0 ? token : '$token-$_issued';
    tokens.add(t);
    return t;
  }

  /// The device key each session enrolled (QA-024: one session, one key).
  final sessionKeys = <String, String>{};

  /// ID tokens received by `POST v1/auth/{provider}`; a repeated one is
  /// refused like the real backend does (`invalid_id_token`).
  final idTokens = <String>[];

  /// The confirmation code a browser sign-in start answers with (`user_code`,
  /// any JSON value; null: the backend sends none).
  Object? userCode = 'BCDF-GHJK';

  /// SUB-050: the page can end in the window of the app.
  bool appReturn = false;

  /// The challenge of the last window; its ticket is `ticket-1`.
  String? challenge;

  /// The port of this computer the page ends at (SUB-052).
  int? returnPort;

  /// SUB-040: `GET v1/auth/providers`; null: a backend that does not know
  /// the question.
  List<String>? offered = ['apple', 'google'];

  /// Polls that fail first: an HTTP status, or 0 for a cut connection.
  final failedPolls = <int>[];

  /// Answers with the session that are lost on the way. The next poll of the
  /// same sign-in gets that session again, as at the real backend.
  int lostAnswers = 0;
  String? _picked;

  /// Requests ("METHOD path") that are lost on the way, and how often.
  final lost = <String, int>{};

  /// How long a sign-in waits for the person.
  int expiresInS = 60;

  // --- SUB-033: devices, request proofs, claims, paid services ---------------

  /// `purchase_ref` of the account (null: the backend sends none).
  String? purchaseRef = '6f1c2b9e-0d4a-4c1e-9b7a-1f2e3d4c5b6a';

  /// Registered device keys (public key → device id).
  final devices = <String, String>{};

  /// Keys removed from the account or used by another one: refused
  /// with `device_key_taken`.
  final takenKeys = <String>{};

  /// Devices removed from another device: their proofs get
  /// `device_revoked`.
  final revokedKeys = <String>{};

  /// How many devices the account may have.
  int deviceLimit = 5;

  /// Every proof is refused as stale (a wrong clock).
  bool rejectProofs = false;

  /// `POST v1/purchases/claim` bodies, and the status the fake answers.
  final claims = <Map<String, Object?>>[];
  String claimStatus = 'applied';
  String? claimReason;

  /// Service tokens issued (token → audience).
  final serviceTokens = <String, String>{};

  /// A ban in force (`GET v1/account` `ban`): everything else is refused
  /// with `account_banned`, as the real backend does.
  Map<String, Object?>? ban;

  /// SUB-042: whether the backend knows photos of accounts (an older one
  /// does not), the photo of the account and its key.
  bool avatars = false;
  List<int>? avatar;
  int avatarVersion = 0;
  String get avatarKey => 'photo-key-$avatarVersion'.padRight(43, 'x');

  void putAvatar(List<int>? jpeg) {
    avatar = jpeg;
    avatarVersion++;
  }

  /// What came with `PUT v1/account/avatar`, and its content type.
  Uint8List? avatarSent;
  String? avatarSentType;

  /// Photo requests answered with this error first: (status, code).
  final avatarErrors = <(int, String)>[];

  /// SUB-013: registered push addresses (`platform token`).
  final pushTargets = <String>{};

  /// SYNC-022: the open `GET v1/sync/events` streams, and the number each
  /// starts with. [wake] sends the next number to all of them.
  final eventStreams = <HttpResponse>[];
  int writes = 0;

  /// The stream is refused with 429 and this `Retry-After`.
  String? eventsBusy;

  /// How often it was.
  int eventsRefused = 0;

  /// [files] (SYNC-025): sizes by path, named in the line before the number.
  Future<void> wake({Map<String, int>? files}) async {
    final since = writes++;
    final changed = files == null
        ? ''
        : 'changed: ${jsonEncode({
            'since': since,
            'files': [
              for (final f in files.entries) {'path': f.key, 'size': f.value, 'updated_ms': 1000 + writes},
            ],
          })}\n';
    for (final s in eventStreams) {
      s.write('${changed}data: $writes\n\n');
      await s.flush();
    }
  }

  /// SUB-039: the `peer` each open stream asked with, the bodies posted to
  /// `v1/sync/remote`, and an [event] sent to every open stream.
  final peers = <String?>[];
  final remotePosts = <Map<String, Object?>>[];

  Future<void> send(String event, Object? data) async {
    for (final s in eventStreams) {
      s.write('event: $event\ndata: ${jsonEncode(data)}\n\n');
      await s.flush();
    }
  }

  /// Closes the open event streams in good order (a deploy).
  Future<void> closeEvents() async {
    for (final s in [...eventStreams]) {
      await s.close();
    }
  }

  /// Proof headers seen, to check that none repeats.
  final proofs = <String>[];

  /// Whether `GET v1/entitlement` came with a valid device proof.
  final boundEntitlements = <bool>[];

  /// The public key that signed [proof] for [method] [path] with
  /// [bearer], or null when the proof does not match the request (the
  /// shape of `FakeDeviceKeys` proofs).
  static String? signer(
    String? proof,
    String method,
    String path,
    String body,
    String? bearer,
  ) {
    final parts = proof?.split('|');
    if (parts == null || parts.length != 7 || parts[0] != 'fake-kp1') {
      return null;
    }
    if (parts[2] != method ||
        parts[3] != path ||
        parts[4] != '${body.length}' ||
        parts[5] != (bearer ?? '-')) {
      return null;
    }
    return parts[1];
  }

  Future<void> close() => _server.close(force: true);

  Map<String, Object?> get _account => {
    'account_id': 'acc-1',
    'created_ms': 1,
    'identities': [
      {'provider': 'google', 'email': 'viewer@example.org'},
    ],
    'purchase_ref': ?purchaseRef,
    'ban': ban,
    if (avatars) 'avatar': avatar == null ? null : {'key': avatarKey},
  };

  Map<String, Object?> _session(String session) => {
    'account_id': 'acc-1',
    'created': false,
    'session': session,
    'session_expires_ms': 4102444800000,
  };

  Future<void> _handle(HttpRequest req) async {
    final path = req.uri.path.replaceFirst('/api/', '');
    requests.add('${req.method} $path');
    final raw = await req.fold(BytesBuilder(), (b, part) => b..add(part));
    final sent = raw.takeBytes();
    final body = utf8.decode(sent, allowMalformed: true);
    final res = req.response;
    if ((lost['${req.method} $path'] ?? 0) > 0) {
      lost.update('${req.method} $path', (n) => n - 1);
      (await res.detachSocket(writeHeaders: false)).destroy();
      return;
    }
    void json(int status, Object? value) {
      res.statusCode = status;
      res.headers.contentType = ContentType.json;
      res.write(jsonEncode(value));
    }

    final bearer = req.headers
        .value(HttpHeaders.authorizationHeader)
        ?.replaceFirst('Bearer ', '');
    final authed = bearer != null && tokens.contains(bearer);
    final proof = req.headers.value('kinolune-proof');
    String? by;
    if (proof != null) {
      if (rejectProofs || proofs.contains(proof)) {
        json(401, {'error': rejectProofs ? 'proof_stale' : 'proof_replay'});
        await res.close();
        return;
      }
      proofs.add(proof);
      final uri = req.uri;
      final signed = uri.hasQuery ? '${uri.path}?${uri.query}' : uri.path;
      by = signer(proof, req.method, signed, body, bearer);
      if (by == null) {
        json(401, {'error': 'proof_bad_signature'});
        await res.close();
        return;
      }
    }

    /// The registered, not removed device that signed this request.
    String? deviceError() {
      if (by == null) return 'proof_required';
      if (revokedKeys.contains(by)) return 'device_revoked';
      if (!devices.containsKey(by)) return 'device_unknown';
      return null;
    }

    if (ban != null &&
        const {
          'v1/devices',
          'v1/entitlement',
          'v1/service-token',
          'v1/push/targets',
          'v1/sync/events',
        }.contains(path)) {
      json(403, {'error': 'account_banned'});
      await res.close();
      return;
    }
    switch ((req.method, path)) {
      case ('POST' || 'DELETE', 'v1/push/targets') when authed:
        if (deviceError() case final error?) {
          json(401, {'error': error});
        } else {
          final t = jsonDecode(body) as Map;
          final target = '${t['platform']} ${t['token']}';
          if (req.method == 'POST') {
            pushTargets.add(target);
          } else {
            pushTargets.remove(target);
          }
          res.statusCode = 204;
        }
      case ('GET', 'v1/sync/events'):
        if (serviceTokens[bearer] != 'sync') {
          json(401, {'error': 'invalid_token'});
        } else if (deviceError() case final error?) {
          json(401, {'error': error});
        } else if (eventsBusy case final after?) {
          eventsRefused++;
          res.headers.set(HttpHeaders.retryAfterHeader, after);
          json(429, {'error': 'rate_limited'});
        } else {
          res.headers.contentType = ContentType('text', 'event-stream');
          res.bufferOutput = false;
          res.write(':\n\ndata: $writes\n\n');
          await res.flush();
          peers.add(req.uri.queryParameters['peer']);
          eventStreams.add(res);
          unawaited(res.done.whenComplete(() => eventStreams.remove(res)));
          return;
        }
      case ('GET', 'v1/auth/providers') when offered != null:
        json(200, {'providers': offered});
      case ('POST', 'v1/auth/apple/browser' || 'v1/auth/google/browser')
          when !(offered ?? ['apple', 'google']).contains(path.split('/')[2]):
        json(503, {'error': 'provider_disabled'});
      case ('POST', 'v1/auth/browser/poll') when failedPolls.isNotEmpty:
        final status = failedPolls.removeAt(0);
        if (status == 0) {
          (await res.detachSocket(writeHeaders: false)).destroy();
          return;
        }
        json(status, {'error': 'unavailable'});
      case ('POST', 'v1/sync/remote'):
        if (serviceTokens[bearer] != 'sync') {
          json(401, {'error': 'invalid_token'});
        } else if (deviceError() case final error?) {
          json(401, {'error': error});
        } else {
          final post = (jsonDecode(body) as Map).cast<String, Object?>();
          remotePosts.add(post);
          json(200, {'delivered': post['to']});
        }
      case ('POST', 'v1/auth/apple/browser' || 'v1/auth/google/browser'):
        _picked = null;
        final asked = (jsonDecode(body) as Map).cast<String, Object?>();
        final window = appReturn && asked['return'] == 'app';
        challenge = window ? asked['challenge'] as String? : null;
        returnPort = window ? asked['port'] as int? : null;
        json(200, {
          'request_id': 'req-1',
          'url': 'https://accounts.example.org/sign-in/req-1',
          if (window) 'app_return': true else 'user_code': ?userCode,
          'interval_s': 0,
          'expires_in_s': expiresInS,
        });
      case ('POST', 'v1/auth/browser/poll'):
        final asked = (jsonDecode(body) as Map).cast<String, Object?>();
        if (asked['request_id'] != 'req-1') {
          json(410, {});
        } else if (challenge case final c?
            when asked['ticket'] != 'ticket-1' ||
                base64Url
                        .encode(
                          sha256
                              .convert(ascii.encode('${asked['verifier']}'))
                              .bytes,
                        )
                        .replaceAll('=', '') !=
                    c) {
          json(202, {'status': 'pending'});
        } else if (deny) {
          json(403, {});
        } else if (pendingPolls > 0) {
          pendingPolls--;
          json(202, {'status': 'pending'});
        } else {
          final session = _picked ??= _issue();
          if (lostAnswers > 0) {
            lostAnswers--;
            (await res.detachSocket(writeHeaders: false)).destroy();
            return;
          }
          json(200, _session(session));
        }
      case ('POST', 'v1/auth/apple' || 'v1/auth/google'):
        final idToken = (jsonDecode(body) as Map)['id_token'] as String?;
        if (idToken == null || idTokens.contains(idToken)) {
          json(401, {'error': 'invalid_id_token'});
        } else {
          idTokens.add(idToken);
          json(201, {..._session(_issue()), 'created': true});
        }
      case (_, final p)
          when authed &&
              p.startsWith('v1/account/avatar') &&
              avatarErrors.isNotEmpty:
        final (status, code) = avatarErrors.removeAt(0);
        json(status, {'error': code});
      case ('GET', final p)
          when authed && avatars && p.startsWith('v1/account/avatar/'):
        if (avatar case final jpeg? when p.endsWith('/$avatarKey')) {
          res.headers.contentType = ContentType('image', 'jpeg');
          res.add(jpeg);
        } else {
          json(404, {'error': 'not_found'});
        }
      case ('PUT', 'v1/account/avatar') when authed && avatars:
        avatarSent = sent;
        avatarSentType = req.headers.contentType?.mimeType;
        // The real one draws it again; the bytes only have to differ.
        putAvatar([0xFF, 0xD8, 0xFF, avatarVersion]);
        json(200, {
          'avatar': {'key': avatarKey},
        });
      case ('DELETE', 'v1/account/avatar') when authed && avatars:
        putAvatar(null);
        res.statusCode = 204;
      case ('GET', 'v1/account') when authed:
        json(200, _account);
      case ('POST', 'v1/devices') when authed:
        final key = (jsonDecode(body) as Map)['public_key'];
        if (by == null) {
          json(401, {'error': 'proof_required'});
        } else if (by != key) {
          json(401, {'error': 'proof_wrong_key'});
        } else if (sessionKeys[bearer] case final bound?
            when bound != key && !revokedKeys.contains(bound)) {
          json(409, {'error': 'session_device_bound'});
        } else if (takenKeys.contains(key) || revokedKeys.contains(key)) {
          json(409, {'error': 'device_key_taken'});
        } else if (!devices.containsKey(key) && devices.length >= deviceLimit) {
          json(409, {'error': 'device_limit'});
        } else {
          sessionKeys[bearer] = key as String;
          final id = devices.putIfAbsent(
            key,
            () => 'dev-${devices.length + 1}',
          );
          json(201, {'device_id': id, 'thumbprint': 'thumb-$key'});
        }
      case ('GET', 'v1/entitlement') when authed && proof != null:
        final error = deviceError();
        if (error != null) {
          json(error.startsWith('proof') ? 401 : 403, {'error': error});
        } else {
          boundEntitlements.add(true);
          json(200, {
            'token': 'kl2.fake-bound-entitlement', // gitleaks:allow
            'until_ms': null,
            'exp_ms': 4102444800000,
            'services': _services,
            ...entitlement,
          });
        }
      case ('POST', 'v1/purchases/claim') when authed:
        claims.add((jsonDecode(body) as Map).cast<String, Object?>());
        json(200, {'status': claimStatus, 'reason': claimReason});
      case ('POST', 'v1/service-token') when authed:
        final error = deviceError();
        if (error != null) {
          json(error.startsWith('proof') ? 401 : 403, {'error': error});
        } else if (entitlement['plan'] != 'plus') {
          json(403, {'error': 'plus_required'});
        } else {
          final aud = (jsonDecode(body) as Map)['aud'] as String;
          final t = 'svc-${serviceTokens.length + 1}';
          serviceTokens[t] = aud;
          json(200, {
            'token': t,
            'aud': aud,
            'read_only': false,
            'exp_ms': 4102444800000,
          });
        }
      case ('POST', 'v1/relay/session'):
        if (serviceTokens[bearer] != 'relay') {
          json(401, {'error': 'unauthorized'});
        } else if (deviceError() case final error?) {
          json(error.startsWith('proof') ? 401 : 403, {'error': error});
        } else {
          json(501, {'error': 'service_not_ready', 'service': 'relay'});
        }
      case ('GET', 'v1/entitlement') when authed:
        boundEntitlements.add(false);
        json(200, {
          'token': 'kl1.fake-entitlement', // gitleaks:allow
          'until_ms': null,
          'exp_ms': 4102444800000,
          'services': _services,
          ...entitlement,
        });
      case ('GET', 'v1/account/export') when authed:
        json(200, {'account': _account, 'entitlement': entitlement});
      case ('POST', 'v1/auth/logout') when authed:
        tokens.remove(bearer);
        res.statusCode = 204;
      case ('DELETE', 'v1/account') when authed:
        tokens.remove(bearer);
        deleted = true;
        json(200, {
          'deleted': true,
          'store_subscription_may_continue': storeSubscriptionContinues,
        });
      default:
        json(authed ? 404 : 401, {});
    }
    await res.close();
  }
}
