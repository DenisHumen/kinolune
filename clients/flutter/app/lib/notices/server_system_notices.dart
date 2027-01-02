// SPDX-License-Identifier: MPL-2.0
//
// DIST-073: what Kinolune OS wants its owner to know — a disk fails, a copy
// was not made, the space runs out — said in the app too. The app asks its
// servers when it starts, when it comes to the front and every few minutes
// while it is there. The words come from the server, so that a notice newer
// than the app is told as well. Each is said once on this device, and again
// when it got worse; never in a restricted profile. A server that is away,
// runs on another system or is somebody else's says nothing.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../screens/server_manage_screen.dart';
import '../services/app_services.dart';
import '../sources/remote_access.dart';
import '../sources/source_manager.dart';
import 'in_app_notices.dart';

/// Where this device keeps what source [sourceId] told.
String systemNoticesToldKey(String sourceId) => 'server_notices_$sourceId';

class ServerSystemNotices {
  ServerSystemNotices(
    this.services, {
    required this.post,
    this.every = const Duration(minutes: 5),
  });

  /// At once from one server; the others follow the next time.
  static const _atOnce = 3;

  /// How many ids are remembered for a server.
  static const _remembered = 100;

  final AppServices services;
  final void Function(InAppNotice notice) post;
  final Duration every;

  AppLifecycleListener? _lifecycle;
  Timer? _timer;
  bool _busy = false;
  bool _disposed = false;

  /// On their way to the screen, by the id of the card.
  final _telling = <String, (String, ServerSystemNotice)>{};

  void start() {
    if (services.remoteAccess == null) return;
    _lifecycle = AppLifecycleListener(
      onShow: _inFront,
      onHide: () => _timer?.cancel(),
    );
    services.notices.addListener(_shown);
    _inFront();
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _lifecycle?.dispose();
    services.notices.removeListener(_shown);
  }

  void _inFront() {
    _timer?.cancel();
    _timer = Timer.periodic(every, (_) => unawaited(run()));
    unawaited(run());
  }

  Future<void> run() async {
    final link = services.remoteAccess;
    if (link == null || _busy || _disposed) return;
    if (services.profileControl.restricted) return;
    _busy = true;
    try {
      for (final m in services.managedSources) {
        if (m.type != SourceType.kinolune) continue;
        await _ask(link, m);
        if (_disposed) return;
      }
    } finally {
      _busy = false;
    }
  }

  Future<void> _ask(RemoteAccessLink link, ManagedSource m) async {
    try {
      final list = await link.systemNotices(
        m.id,
        language:
            (services.locale.value ?? services.systemLocale()).languageCode,
      );
      if (list.isEmpty) return;
      final told = await _told(m.id);
      if (_disposed || services.profileControl.restricted) return;
      final fresh = [
        for (final n in list)
          if (n.atMs > (told[n.id] ?? -1)) n,
      ]..sort((a, b) => b.grave == a.grave ? 0 : (b.grave ? 1 : -1));
      for (final n in fresh.take(_atOnce)) {
        final id = 'server-system-${m.id}-${n.id}';
        if (services.notices.contains(id)) continue;
        _telling[id] = (m.id, n);
        post(_card(id, m, n));
      }
    } catch (e) {
      debugPrint('No notices of the system from ${m.id}: $e');
    }
  }

  static InAppNotice _card(String id, ManagedSource m, ServerSystemNotice n) =>
      InAppNotice(
        id: id,
        kind: InAppNoticeKind.serverSystem,
        title: (_) => '${m.name}: ${n.title}',
        body: n.body.isEmpty ? null : (_) => n.body,
        actionLabel: (l) => l.noticeOpen,
        onAction: (context) => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => ServerManageScreen(source: m),
          ),
        ),
        duration: Duration(seconds: n.grave ? 60 : 20),
      );

  Future<Map<String, int>> _told(String source) async {
    final kept = await services.preferences.read(systemNoticesToldKey(source));
    if (kept == null) return {};
    try {
      return (jsonDecode(kept) as Map<String, Object?>).cast<String, int>();
    } catch (_) {
      return {};
    }
  }

  /// On the screen: said.
  void _shown() {
    final done = _telling.remove(services.notices.current?.id);
    if (done != null) unawaited(_keep(done.$1, done.$2));
  }

  /// One after another: two cards may follow each other at once.
  Future<void> _keeping = Future.value();

  Future<void> _keep(String source, ServerSystemNotice n) => _keeping = _keeping
      .then((_) async {
        final told = await _told(source);
        told
          ..remove(n.id)
          ..[n.id] = n.atMs;
        while (told.length > _remembered) {
          told.remove(told.keys.first);
        }
        await services.preferences.write(
          systemNoticesToldKey(source),
          jsonEncode(told),
        );
      })
      .catchError((Object e) => debugPrint('Not kept as told: $e'));
}
