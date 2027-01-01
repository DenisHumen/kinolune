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
import '../screens/server_remote_section.dart'
    show askFamilyIn, familyAskedKey, otherDeviceNames, plusRelayRuns;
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
      if (_disposed) return;
      await _askFamily(link, m);
      if (_disposed) return;
      if (!state.enabled) return await _offThere(link, m.id, state);
      if (await services.preferences.read(_offKey(m.id)) != null) {
        await services.preferences.write(_offKey(m.id), null);
      }
      if (_disposed || !state.automatic) return;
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

  /// BUG-717: who signed in before the server could let the other devices in
  /// was never asked, and every new device asked for the password.
  final _familyAsked = <String>{};
  Future<void> _askFamily(RemoteAccessLink link, ManagedSource m) async {
    if (services.profileControl.restricted ||
        otherDeviceNames(services.sync).isEmpty ||
        _familyAsked.contains(m.id) ||
        await services.preferences.read(familyAskedKey(m.id)) != null) {
      return;
    }
    final family = await link.family(m.id);
    if (_disposed || family == null || family.allowed || !family.canChange) {
      return;
    }
    _familyAsked.add(m.id);
    post(
      InAppNotice(
        id: 'server-family-${m.id}',
        kind: InAppNoticeKind.remoteDefault,
        title: (l) => l.serverFamilyAsk,
        actionLabel: (l) => l.serverFamilyAskYes,
        onAction: (context) => askFamilyIn(context, m.id),
        duration: const Duration(seconds: 20),
      ),
    );
  }

  static String _offKey(String id) => 'server_remote_off_$id';

  /// The person switched access off, maybe on a device that may not change
  /// the server or away from it: the owner's app does it at the server, once
  /// for every «off», when it is in reach.
  Future<void> _offThere(
    RemoteAccessLink link,
    String id,
    RemoteAccessState state,
  ) async {
    if (state.serverOff) return;
    final prefs = services.preferences;
    if (await prefs.read(_offKey(id)) != null) return;
    final server = await link.server(id);
    if (server == null) return;
    if (server.enabled && !server.enabledInConfig) {
      await link.saveServer(id, enabled: false);
    }
    await prefs.write(_offKey(id), 'sent');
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
