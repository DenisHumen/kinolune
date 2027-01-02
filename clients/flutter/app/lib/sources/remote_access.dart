// SPDX-License-Identifier: MPL-2.0
//
// Remote access to the user's own Kinolune server (SRV-013, ADR-0225):
// the switch and the relay under «Дополнительно» of the server, and what
// stands in the way. On by default since SRV-029 (ADR-0262): nobody has to
// choose anything, and without Kinolune+ nothing goes to us. The free ways — the home
// network, the server's direct address, the relay built into the server
// and the user's own relay — never depend on a subscription; our relay
// (Kinolune+) is a choice only while Kinolune+ is shown, and the core
// asks the subscription for it.

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:pa_core/pa_core.dart';

import 'plus_relay.dart';
import 'relay_refusal.dart';
import 'source_manager.dart';

export 'relay_refusal.dart';

/// Which relay the app uses outside the home.
enum RemoteRelay {
  /// Nobody chose: the relay the server runs, else ours (SRV-029).
  automatic('auto'),

  /// No relay: the home network and the direct address only.
  none('none'),

  /// The relay built into the server.
  builtin('builtin'),

  /// The user's own relay.
  custom('custom'),

  /// Our relay (Kinolune+).
  plus('plus');

  const RemoteRelay(this.wire);

  /// The core's name; [automatic] is a choice of the app only.
  final String wire;

  static RemoteRelay parse(String s) =>
      values.firstWhere((r) => r.wire == s, orElse: () => none);
}

/// How the app reached the server last.
enum RemoteRoute {
  /// The home network.
  lan,

  /// The server's address for outside the home.
  direct,

  /// A tunnel through the server's or the user's own relay.
  relay,

  /// A tunnel through our relay (Kinolune+).
  ourRelay;

  static RemoteRoute? parse(String? s) => switch (s) {
    'lan' => lan,
    'direct' => direct,
    'relay' => relay,
    'our_relay' => ourRelay,
    _ => null,
  };
}

/// What stands in the way of reaching the server from outside the home.
enum RemoteProblem {
  off,
  notLearned,
  serverOff,
  noPath,
  noServerRelay,
  plusInactive,
  noTunnel,

  /// Our relay is used up for now (BUG-349, `relayRefusal`).
  relayLimitReached,
  relayFull,

  /// This account has Kinolune+, the server does not know it yet: the app
  /// must be opened at home once (SRV-029).
  waiting,
  unreachable;

  static RemoteProblem? parse(String? s) => switch (s) {
    null => null,
    'off' => off,
    'not_learned' => notLearned,
    'server_off' => serverOff,
    'no_path' => noPath,
    'no_server_relay' => noServerRelay,
    'plus_inactive' => plusInactive,
    'no_tunnel' => noTunnel,
    'relay_limit_reached' => relayLimitReached,
    'relay_full' => relayFull,
    'waiting' => waiting,
    _ => unreachable,
  };
}

/// Remote access of one server.
class RemoteAccessState {
  const RemoteAccessState({
    this.enabled = false,
    this.relay = RemoteRelay.none,
    this.relayUrl,
    this.direct,
    this.nodeId,
    this.serverRelayMode,
    this.serverOff = false,
    this.route,
    this.relayed = false,
    this.maxBitrateKbps,
    this.problem,
    this.detail,
    this.automatic = false,
    this.tellDefault = false,
    this.serverWaiting = false,
  });

  factory RemoteAccessState.fromCore(CoreKinoluneRemote r) => RemoteAccessState(
    enabled: r.enabled,
    relay: RemoteRelay.parse(r.relay),
    relayUrl: r.relayUrl,
    direct: r.direct,
    nodeId: r.nodeId,
    serverRelayMode: r.serverRelayMode,
    serverOff: r.serverOff,
    route: RemoteRoute.parse(r.transport),
    relayed: r.relayed,
    maxBitrateKbps: r.maxBitrateKbps,
    problem: RemoteProblem.parse(r.problem),
    detail: r.problemDetail,
    automatic: r.automatic,
    tellDefault: r.tellDefault,
    serverWaiting: r.serverWaiting,
  );

  final bool enabled;

  /// The way in force, never [RemoteRelay.automatic].
  final RemoteRelay relay;

  /// Nobody chose the switch or the way (SRV-029).
  final bool automatic;

  /// The person has to hear once that this server is reachable away from
  /// home by default now ([RemoteAccessLink.told]).
  final bool tellDefault;

  /// The server waits for an app with Kinolune+ and contacts nobody.
  final bool serverWaiting;

  /// What the choice of the way shows.
  RemoteRelay get choice => automatic ? RemoteRelay.automatic : relay;

  /// The user's own relay.
  final String? relayUrl;

  /// The server's address for outside the home.
  final String? direct;

  /// The server's node id, once seen at home.
  final String? nodeId;

  /// The relay the server runs: `none`, `builtin`, `custom`,
  /// `kinolune-plus`.
  final String? serverRelayMode;

  /// The server answered at home with remote access off.
  final bool serverOff;

  /// The way used last in this run.
  final RemoteRoute? route;

  /// The traffic went through a relay.
  final bool relayed;

  /// The playback cap of that way, kbit/s.
  final int? maxBitrateKbps;
  final RemoteProblem? problem;

  /// Details of [RemoteProblem.unreachable], for the log.
  final String? detail;
}

/// The settings the user changes; [RemoteRelay.automatic] while [enabled]
/// goes back to the default.
class RemoteAccessSettings {
  const RemoteAccessSettings({
    required this.enabled,
    required this.relay,
    this.relayUrl,
    this.direct,
  });

  final bool enabled;
  final RemoteRelay relay;
  final String? relayUrl;
  final String? direct;
}

/// Access from outside the home as the server itself has it (SRV-029), for
/// its owner.
class ServerRemote {
  const ServerRemote({
    required this.enabled,
    this.enabledInConfig = false,
    this.relayInConfig = false,
    this.builtinAvailable = false,
    this.internetClients = false,
    this.plusUsers = const [],
  });

  factory ServerRemote.fromCore(CoreServerRemote r) => ServerRemote(
    enabled: r.enabled,
    enabledInConfig: r.enabledFrom == 'config',
    relayInConfig: r.relayFrom == 'config',
    builtinAvailable: r.builtinAvailable,
    internetClients: r.internetClients,
    plusUsers: r.plusUsers,
  );

  final bool enabled;

  /// The config file of the server says it: the app cannot change it.
  final bool enabledInConfig;
  final bool relayInConfig;

  /// The server has a relay of its own to choose.
  final bool builtinAvailable;

  /// The server's own address answers the internet.
  final bool internetClients;

  /// Names of the accounts whose Kinolune+ keeps the server on our relay.
  final List<String> plusUsers;
}

/// Whether the other devices of the family use the server without the
/// password.
typedef FamilyAccess = ({bool allowed, bool canChange});

/// Remote access of the user's own servers.
/// Something Kinolune OS wants its owner to know (DIST-073), in the language
/// that was asked for.
class ServerSystemNotice {
  const ServerSystemNotice({
    required this.id,
    required this.atMs,
    required this.title,
    this.body = '',
    this.grave = false,
  });

  /// The same problem keeps its id.
  final String id;

  /// Grows when it got worse.
  final int atMs;
  final String title;
  final String body;

  /// The files are in danger.
  final bool grave;
}

abstract class RemoteAccessLink {
  /// The state of source [sourceId] now (no network).
  Future<RemoteAccessState> state(String sourceId);

  /// Saves the settings; the next connection chooses its way again.
  Future<RemoteAccessState> save(String sourceId, RemoteAccessSettings s);

  /// Asks the server at home (remembering its node id and relay), then
  /// tries the ways. Takes a few seconds per way that does not answer.
  Future<RemoteAccessState> check(String sourceId);

  /// The person saw the line of [RemoteAccessState.tellDefault].
  Future<void> told(String sourceId) async {}

  /// Switches access on at a server where nobody ever chose; at home, by
  /// the owner's app only. True if it did now.
  Future<bool> follow(String sourceId) async => false;

  /// Lets the other devices of the family in without the password. False:
  /// the server is not in the family yet, or too old.
  Future<bool> letFamilyIn(String sourceId) async => false;

  /// Whether they may; null: the server is not in the family, too old or out
  /// of reach.
  Future<FamilyAccess?> family(String sourceId) async => null;

  /// Takes it back: the other devices are signed out of the server.
  Future<void> keepFamilyOut(String sourceId) async {}

  /// What the server itself has; null when this person does not own it, it
  /// is out of reach or too old.
  Future<ServerRemote?> server(String sourceId) async => null;

  /// What the system of the server wants its owner to know, the newest first.
  /// Empty for somebody else's server, one on another system and an old one.
  Future<List<ServerSystemNotice>> systemNotices(
    String sourceId, {
    required String language,
  }) async => const [];

  /// Changes it there, for everybody who uses the server; null as [server].
  /// [relayUrl] goes with [RemoteRelay.custom].
  Future<ServerRemote?> saveServer(
    String sourceId, {
    bool? enabled,
    RemoteRelay? relay,
    String? relayUrl,
  }) async => null;
}

/// [RemoteAccessLink] on the core source manager.
class CoreRemoteAccessLink extends RemoteAccessLink {
  CoreRemoteAccessLink(this._core);

  final CoreSources _core;

  /// Called when a check finds a server on our relay (SUB-011): it needs a
  /// grant to get online there.
  void Function()? onPlusServer;

  /// Grants our relay to this device and the own servers on it (SUB-011).
  Future<PlusRelayGrant> grantPlusRelay({
    required Uri baseUrl,
    required String accountId,
    required String serviceToken,
  }) async {
    try {
      final g = await _core.kinolunePlusRelayGrant(
        baseUrl: baseUrl.toString().replaceFirst(RegExp(r'/+$'), ''),
        accountId: accountId,
        serviceToken: serviceToken,
      );
      final refused = g.refused;
      if (RelayRefusalReason.parse(refused?.reason) case final reason?) {
        final resetsMs = refused!.resetsMs;
        throw PlusRelayException.refused(
          RelayRefusal(
            reason,
            usedBytes: refused.usedBytes,
            limitBytes: refused.limitBytes,
            resetsAt: resetsMs == null
                ? null
                : DateTime.fromMillisecondsSinceEpoch(resetsMs),
          ),
        );
      }
      return PlusRelayGrant(
        device: g.device,
        servers: g.servers,
        url: g.url,
        expiresMs: g.expiresMs?.toInt(),
      );
    } on SourcesError catch (e) {
      throw PlusRelayException(e.code, e.message);
    }
  }

  @override
  Future<List<ServerSystemNotice>> systemNotices(
    String sourceId, {
    required String language,
  }) async {
    try {
      final list = await _core.kinoluneSystemNotices(
        id: int.parse(sourceId),
        language: language,
      );
      return [
        for (final n in list)
          ServerSystemNotice(
            id: n.id,
            atMs: n.atMs.toInt(),
            title: n.title,
            body: n.body,
            grave: n.level == 'critical',
          ),
      ];
    } on SourcesError catch (e) {
      // For its administrators only.
      if (e.code == 'forbidden') return const [];
      throw SourceException.fromCore(e.code, e.message);
    }
  }

  static Future<T> _guard<T>(Future<T> Function() call) async {
    try {
      return await call();
    } on SourcesError catch (e) {
      throw SourceException.fromCore(e.code, e.message);
    }
  }

  @override
  Future<RemoteAccessState> state(String sourceId) => _guard(
    () async => RemoteAccessState.fromCore(
      await _core.kinoluneRemote(id: int.parse(sourceId)),
    ),
  );

  @override
  Future<RemoteAccessState> save(String sourceId, RemoteAccessSettings s) =>
      _guard(
        () async => RemoteAccessState.fromCore(
          await _core.kinoluneSetRemote(
            id: int.parse(sourceId),
            settings: CoreKinoluneRemoteSettings(
              automatic: s.enabled && s.relay == RemoteRelay.automatic,
              enabled: s.enabled,
              relay: s.relay == RemoteRelay.automatic
                  ? RemoteRelay.plus.wire
                  : s.relay.wire,
              relayUrl: s.relayUrl,
              direct: s.direct,
            ),
          ),
        ),
      );

  @override
  Future<RemoteAccessState> check(String sourceId) => _guard(() async {
    final state = RemoteAccessState.fromCore(
      await _core.kinoluneCheckRemote(id: int.parse(sourceId)),
    );
    if (state.serverRelayMode == 'kinolune-plus') onPlusServer?.call();
    return state;
  });

  /// This account has no Kinolune+ any more: the servers within reach leave
  /// our relay.
  /// The number of them that could not be told.
  Future<int> endPlusRelay() =>
      _guard(() async => (await _core.kinolunePlusRelayEnd()).missed);

  @override
  Future<void> told(String sourceId) =>
      _guard(() => _core.kinoluneRemoteTold(id: int.parse(sourceId)));

  @override
  Future<bool> follow(String sourceId) =>
      _guard(() => _core.kinoluneRemoteFollow(id: int.parse(sourceId)));

  @override
  Future<bool> letFamilyIn(String sourceId) =>
      _guard(() => _core.kinoluneLetFamilyIn(id: int.parse(sourceId)));

  @override
  Future<FamilyAccess?> family(String sourceId) async {
    try {
      final f = await _core.kinoluneFamilyDevices(id: int.parse(sourceId));
      return f == null ? null : (allowed: f.allowed, canChange: f.canChange);
    } on SourcesError catch (e) {
      debugPrint('Access of the other devices not read: ${e.code}');
      return null;
    }
  }

  @override
  Future<void> keepFamilyOut(String sourceId) =>
      _guard(() async => _core.kinoluneKeepFamilyOut(id: int.parse(sourceId)));

  @override
  Future<ServerRemote?> server(String sourceId) async {
    try {
      final r = await _core.kinoluneServerRemote(id: int.parse(sourceId));
      return r == null ? null : ServerRemote.fromCore(r);
    } on SourcesError catch (e) {
      // Somebody else's server, or away: only this device's settings.
      debugPrint('Remote access of the server not read: ${e.code}');
      return null;
    }
  }

  @override
  Future<ServerRemote?> saveServer(
    String sourceId, {
    bool? enabled,
    RemoteRelay? relay,
    String? relayUrl,
  }) => _guard(() async {
    final r = await _core.kinoluneSetServerRemote(
      id: int.parse(sourceId),
      enabled: enabled,
      relay: switch (relay) {
        null => null,
        RemoteRelay.plus => 'kinolune-plus',
        RemoteRelay.custom => relayUrl,
        final way => way.wire,
      },
    );
    return r == null ? null : ServerRemote.fromCore(r);
  });
}
