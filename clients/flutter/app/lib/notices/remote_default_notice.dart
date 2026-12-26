// SPDX-License-Identifier: MPL-2.0
//
// SRV-029 (ADR-0262): access to the own server away from home is on by
// default. For servers added before that this does two things when the app
// starts and when it comes to the front: the owner's app switches the
// access on at a server where nobody ever chose (at home; the core never
// goes against the owner or the config file), and the person is told once,
// in one line with «Изменить». Not in a restricted profile, and not in a
// build without accounts, where Kinolune+ does not exist.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../screens/server_manage_screen.dart';
import '../screens/server_remote_section.dart' show plusRelayRuns;
import '../services/app_services.dart';
import '../sources/remote_access.dart';
import '../sources/source_manager.dart';
import '../widgets/kinolune_plus.dart' show kinolunePlusActive;
import 'in_app_notices.dart';

/// The line for [name]: only what is true now.
String remoteDefaultText(
  AppLocalizations l,
  String name, {
  required RemoteRelay relay,
  required bool relayRuns,
}) => relay != RemoteRelay.plus
    ? l.serverRemoteTold(name)
    : relayRuns
    ? l.serverRemoteToldPlus(name)
    : l.serverRemoteToldSoon(name);

class RemoteDefaults {
  RemoteDefaults(this.services, {required this.post, this.every = _hour});

  static const _hour = Duration(hours: 1);

  final AppServices services;
  final void Function(InAppNotice notice) post;

  /// A server that could not be asked (away) is asked again after this.
  final Duration every;

  AppLifecycleListener? _lifecycle;
  final _asked = <String, DateTime>{};

  /// Lines on their way, by the id of the notice.
  final _telling = <String, String>{};
  bool _busy = false;
  bool _disposed = false;

  void start() {
    _lifecycle = AppLifecycleListener(onResume: () => unawaited(run()));
    services.notices.addListener(_shown);
    unawaited(run());
  }

  void dispose() {
    _disposed = true;
    _lifecycle?.dispose();
    services.notices.removeListener(_shown);
  }

  Future<void> run() async {
    final link = services.remoteAccess;
    if (link == null || _busy || _disposed) return;
    _busy = true;
    try {
      for (final m in services.managedSources) {
        if (m.type != SourceType.kinolune) continue;
        await _one(link, m);
        if (_disposed) return;
      }
    } finally {
      _busy = false;
    }
  }

  Future<void> _one(RemoteAccessLink link, ManagedSource m) async {
    try {
      final state = await link.state(m.id);
      if (_disposed || !state.automatic || !state.enabled) return;
      if (state.tellDefault) _tell(m, state);
      final now = services.clock();
      final asked = _asked[m.id];
      if (asked != null && now.difference(asked) < every) return;
      _asked[m.id] = now;
      await link.follow(m.id);
    } catch (e) {
      debugPrint('Access to ${m.id} away from home not followed: $e');
    }
  }

  void _tell(ManagedSource m, RemoteAccessState state) {
    if (services.profileControl.restricted) return;
    if (state.relay == RemoteRelay.plus && !kinolunePlusActive) return;
    final id = 'remote-default-${m.id}';
    if (services.notices.contains(id)) return;
    _telling[id] = m.id;
    post(
      InAppNotice(
        id: id,
        kind: InAppNoticeKind.remoteDefault,
        title: (l) => remoteDefaultText(
          l,
          m.name,
          relay: state.relay,
          relayRuns: plusRelayRuns,
        ),
        actionLabel: (l) => l.serverRemoteToldChange,
        onAction: (context) => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => ServerManageScreen(source: m, more: true),
          ),
        ),
        duration: const Duration(seconds: 20),
      ),
    );
  }

  /// On the screen: said, on the other devices too.
  void _shown() {
    final source = _telling.remove(services.notices.current?.id);
    if (source == null) return;
    unawaited(
      services.remoteAccess
          ?.told(source)
          .catchError((Object e) => debugPrint('Not kept as told: $e')),
    );
  }
}
