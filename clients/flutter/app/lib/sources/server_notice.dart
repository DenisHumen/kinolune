// SPDX-License-Identifier: MPL-2.0
//
// «Найден новый сервер Kinolune — нажмите, чтобы настроить» (SRV-023,
// ADR-NNNN). Every path — the desktop agent, the Android LAN check, a push
// (Kinolune+, later), the event of an already set-up server, the banner of
// the open app — ends in one link, `kinolune://setup?server=<id>`. It
// carries only the server's TXT `id`: the app looks the server up on its
// own LAN and opens the setup (SRV-021) with what the announcement says,
// or does nothing when the server is not there (CGNAT neighbours of a
// push, a server set up meanwhile).
//
// `server-notices.json` in the app's data directory lists the servers
// already shown, shared with the desktop agent (pa-server-notice) and the
// Android check (ServerNoticeWorker): one server, one notification.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'discovery.dart';

/// File of the shown servers in the app's data directory.
const kServerNoticesFile = 'server-notices.json';

/// How long a shown server stays shown.
const kServerNoticeKeep = Duration(days: 30);

/// How long the app looks for the server of a link on the LAN.
const kServerLookup = Duration(seconds: 15);

/// The `kind` of the push "a new server appeared" (no server data in it).
const kPushNewServer = 'server.new';

final _serverId = RegExp(r'^[A-Za-z0-9_-]{1,64}$');

/// The link that opens the setup of server [id].
String serverSetupLink(String id) => Uri(
  scheme: 'kinolune', // l10n-ignore
  host: 'setup',
  queryParameters: {'server': id},
).toString();

/// The server id of a setup link (`kinolune://setup?server=<id>`); null for
/// anything else, including the device-setup QR `kinolune://setup?v=1&c=…`.
String? serverIdOfSetupLink(String link) {
  final u = Uri.tryParse(link.trim());
  if (u == null || u.scheme != 'kinolune' || u.host != 'setup') return null;
  final id = u.queryParameters['server'];
  return id != null && _serverId.hasMatch(id) ? id : null;
}

/// The servers already shown on this device.
class ServerNoticeSeen {
  ServerNoticeSeen(this.file, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  /// In the app's data directory [dir].
  factory ServerNoticeSeen.inDir(String dir) =>
      ServerNoticeSeen(File('$dir/$kServerNoticesFile'));

  final File file;
  final DateTime Function() _clock;

  int get _now => _clock().millisecondsSinceEpoch ~/ 1000;

  Future<Map<String, int>> _load() async {
    try {
      final data = jsonDecode(await file.readAsString());
      final seen = data is Map ? data['seen'] : null;
      if (seen is! Map) return {};
      return {
        for (final e in seen.entries)
          if (e.value is int) '${e.key}': e.value as int,
      };
    } catch (_) {
      return {};
    }
  }

  /// True if server [id] was shown within [kServerNoticeKeep].
  Future<bool> isSeen(String id) async {
    final at = (await _load())[id];
    return at != null && _now - at < kServerNoticeKeep.inSeconds;
  }

  /// Records that server [id] was shown now; drops old entries.
  Future<void> mark(String id) async {
    final now = _now;
    final seen = await _load()
      ..removeWhere((_, at) => now - at >= kServerNoticeKeep.inSeconds)
      ..[id] = now;
    try {
      await file.parent.create(recursive: true);
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(jsonEncode({'v': 1, 'seen': seen}));
      await tmp.rename(file.path);
    } catch (e) {
      debugPrint('Server notices: cannot save: $e');
    }
  }
}

/// Server [id], still waiting to be set up, as the LAN announces it;
/// null when it does not show within [timeout].
Future<DiscoveredServer?> findNewServerOnLan(
  SourceDiscovery discovery,
  String id, {
  Duration timeout = kServerLookup,
}) async {
  if (!discovery.supported) return null;
  final found = Completer<DiscoveredServer?>();
  late final StreamSubscription<List<DiscoveredServer>> sub;
  sub = discovery.watchServers().listen(
    (list) {
      for (final s in list) {
        if (s.id == id && s.needsSetup && !found.isCompleted) {
          found.complete(s);
        }
      }
    },
    onError: (Object _) {
      if (!found.isCompleted) found.complete(null);
    },
  );
  final timer = Timer(timeout, () {
    if (!found.isCompleted) found.complete(null);
  });
  final server = await found.future;
  timer.cancel();
  // Not awaited: stopping the browse may take a while.
  unawaited(sub.cancel());
  return server;
}

/// The new servers (TXT `setup=1`, not shown yet) seen on the LAN within
/// [window].
Future<List<DiscoveredServer>> newServersOnLan(
  SourceDiscovery discovery,
  ServerNoticeSeen seen, {
  Duration window = const Duration(seconds: 20),
}) async {
  if (!discovery.supported) return const [];
  final found = <String, DiscoveredServer>{};
  final done = Completer<void>();
  final sub = discovery.watchServers().listen(
    (list) {
      for (final s in list) {
        final id = s.id;
        if (s.needsSetup && id != null && _serverId.hasMatch(id)) found[id] = s;
      }
    },
    onError: (Object _) {
      if (!done.isCompleted) done.complete();
    },
  );
  final timer = Timer(window, () {
    if (!done.isCompleted) done.complete();
  });
  await done.future;
  timer.cancel();
  // Not awaited: stopping the browse may take a while.
  unawaited(sub.cancel());
  return [
    for (final s in found.values)
      if (!await seen.isSeen(s.id!)) s,
  ];
}

/// One check: a notification ([show]) for each new server on the LAN, each
/// marked as shown when [show] succeeds. Returns how many were shown.
Future<int> runServerNoticeCheck({
  required SourceDiscovery discovery,
  required ServerNoticeSeen seen,
  required Future<bool> Function(DiscoveredServer server) show,
  Duration window = const Duration(seconds: 20),
}) async {
  var shown = 0;
  for (final s in await newServersOnLan(discovery, seen, window: window)) {
    if (await show(s)) {
      await seen.mark(s.id!);
      shown++;
    }
  }
  return shown;
}

/// A push arrived (Kinolune+, SUB-013 later). "A new server" carries no
/// server data and may reach CGNAT neighbours, so nothing is shown unless
/// a new server is found on this device's own LAN. Returns how many
/// notifications were shown.
Future<int> handleServerPush(
  Map<String, Object?> data, {
  required SourceDiscovery discovery,
  required ServerNoticeSeen seen,
  required Future<bool> Function(DiscoveredServer server) show,
  Duration window = const Duration(seconds: 20),
}) async {
  if (data['kind'] != kPushNewServer) return 0;
  return runServerNoticeCheck(
    discovery: discovery,
    seen: seen,
    show: show,
    window: window,
  );
}
