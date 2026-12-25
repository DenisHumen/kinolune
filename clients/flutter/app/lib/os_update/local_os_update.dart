// SPDX-License-Identifier: MPL-2.0
//
// Updates of Kinolune OS from the device's own screen (DIST-036): the app in
// the Kinolune session talks to the update agent `alpha-updated` over its
// session socket, /run/alpha-updated/session.sock. The socket lets in only
// the group of the Kinolune session user, and the agent asks polkit about
// every change: only an active local session may update, nothing asks a
// password. Remote administration stays with the admin backend (DIST-035).

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../sources/server_admin.dart';

/// The session socket of the update agent.
const kOsUpdateSessionSocket = '/run/alpha-updated/session.sock';

/// Why the agent did not do what was asked.
class OsUpdateRefused implements Exception {
  const OsUpdateRefused(this.status, this.code, this.message);

  /// HTTP status: 403 (not this session), 409 (busy, nothing to install,
  /// stopped rollout), …
  final int status;

  /// The agent's code: `forbidden`, `busy`, `conflict`, `halted`, …
  final String code;
  final String message;

  @override
  String toString() => 'alpha-updated $status $code: $message';
}

/// What the update menu needs from the agent; a fake stands in for it in
/// tests and demo mode.
abstract class OsUpdateAgent {
  Future<ServerOsUpdate> status();

  /// Starts [action]; [ServerOsAction.install] and [ServerOsAction.rollback]
  /// restart the device.
  Future<void> act(ServerOsAction action);
}

/// The agent over its session socket.
class LocalOsUpdateAgent implements OsUpdateAgent {
  LocalOsUpdateAgent({
    this.socket = kOsUpdateSessionSocket,
    this.timeout = const Duration(seconds: 20),
  });

  /// The agent on this device; null off Kinolune OS (no socket).
  static LocalOsUpdateAgent? open({bool? linux}) {
    if (!(linux ?? Platform.isLinux)) return null;
    if (FileSystemEntity.typeSync(kOsUpdateSessionSocket) ==
        FileSystemEntityType.notFound) {
      return null;
    }
    return LocalOsUpdateAgent();
  }

  final String socket;
  final Duration timeout;

  @override
  Future<ServerOsUpdate> status() async {
    final body = await _call('GET', '/v1/status');
    return parseAgentStatus(jsonDecode(body) as Map<String, dynamic>);
  }

  @override
  Future<void> act(ServerOsAction action) async {
    final (method, path, body) = switch (action) {
      ServerOsAction.check => ('POST', '/v1/update/check', null),
      ServerOsAction.download => ('POST', '/v1/update/download', null),
      ServerOsAction.install => ('POST', '/v1/update/apply', '{"when":"now"}'),
      ServerOsAction.installLater => (
        'POST',
        '/v1/update/apply',
        '{"when":"maintenance"}',
      ),
      ServerOsAction.cancel => ('DELETE', '/v1/update/apply', null),
      ServerOsAction.rollback => ('POST', '/v1/rollback', '{"reboot":true}'),
    };
    await _call(method, path, body);
  }

  /// One HTTP/1.0 request: the agent answers and closes the connection, so
  /// there is no chunked body to undo.
  Future<String> _call(String method, String path, [String? body]) async {
    final s = await Socket.connect(
      InternetAddress(socket, type: InternetAddressType.unix),
      0,
      timeout: timeout,
    );
    try {
      final payload = body == null ? const <int>[] : utf8.encode(body);
      s.add(
        utf8.encode(
          '$method $path HTTP/1.0\r\n'
          'Host: alpha-updated\r\n'
          '${payload.isEmpty ? '' : 'Content-Type: application/json\r\n'}'
          'Content-Length: ${payload.length}\r\n\r\n',
        ),
      );
      s.add(payload);
      await s.flush();
      final bytes = await s
          .fold<List<int>>(<int>[], (a, b) => a..addAll(b))
          .timeout(timeout);
      return _body(utf8.decode(bytes, allowMalformed: true));
    } finally {
      s.destroy();
    }
  }
}

/// The body of an HTTP response [raw]; a status other than 2xx throws.
String _body(String raw) {
  final split = raw.indexOf('\r\n\r\n');
  if (split < 0) throw const OsUpdateRefused(0, 'bad_response', 'no headers');
  final head = raw.substring(0, split);
  final body = raw.substring(split + 4);
  final status = int.tryParse(head.split(' ').elementAtOrNull(1) ?? '') ?? 0;
  if (status >= 200 && status < 300) return body;
  var code = 'error';
  var message = body.trim();
  try {
    final m = jsonDecode(body) as Map<String, dynamic>;
    code = m['code'] as String? ?? code;
    message = m['error'] as String? ?? message;
  } catch (_) {}
  throw OsUpdateRefused(status, code, message);
}

/// `GET /v1/status` of the agent as the app shows it; the same reading as
/// the media server's (server/src/os_update.rs), plus the release notes.
ServerOsUpdate parseAgentStatus(Map<String, dynamic> m) {
  String? str(Object? v) => v is String && v.isNotEmpty ? v : null;
  String? versionOf(Object? d) {
    if (d is! Map) return null;
    final ts = str(d['timestamp']);
    return str(d['version']) ?? ts?.substring(0, ts.length.clamp(0, 10));
  }

  final u = (m['update'] as Map?) ?? const {};
  final settings = (m['settings'] as Map?) ?? const {};
  final rollout = u['rollout'] as Map?;
  final notes = <String, String>{
    if (rollout?['notes'] case final Map n)
      for (final e in n.entries)
        if (e.key is String &&
            e.value is String &&
            (e.value as String).isNotEmpty)
          e.key as String: (e.value as String).trim(),
  };
  final size = rollout?['size'];
  return ServerOsUpdate(
    state: ServerOsState.parse(u['state'] as String? ?? ''),
    version: str(u['current_version']) ?? str(m['os_version']),
    availableVersion: versionOf(u['available']) ?? versionOf(m['staged']),
    previousVersion: versionOf(m['rollback']),
    operation: str((u['operation'] as Map?)?['kind']),
    error: str((u['last_error'] as Map?)?['message']),
    errorCode: str((u['last_error'] as Map?)?['code']),
    errorVersion: str((u['last_error'] as Map?)?['version']),
    installLater: u['pending_apply'] == true,
    lastCheck: DateTime.tryParse(u['last_check'] as String? ?? ''),
    channel: str(settings['channel']) ?? 'stable',
    auto: str(settings['auto']) ?? 'off',
    window: settings['window'] as String? ?? '',
    notes: notes,
    downloadSize: size is int && size > 0 ? size : null,
  );
}
