// SPDX-License-Identifier: MPL-2.0
//
// Remote access to the user's own Kinolune server (SRV-013, ADR-0225):
// the switch and the relay of «Настройки → Сервер → Удалённый доступ», and
// what stands in the way. Off by default. The free ways — the home
// network, the server's direct address, the relay built into the server
// and the user's own relay — never depend on a subscription; our relay
// (Kinolune+) is a choice only while Kinolune+ is shown, and the core
// asks the subscription for it.

import 'package:pa_core/pa_core.dart';

import 'plus_relay.dart';
import 'relay_refusal.dart';
import 'source_manager.dart';

export 'relay_refusal.dart';

/// Which relay the app uses outside the home.
enum RemoteRelay {
  /// No relay: the home network and the direct address only.
  none('none'),

  /// The relay built into the server.
  builtin('builtin'),

  /// The user's own relay.
  custom('custom'),

  /// Our relay (Kinolune+).
  plus('plus');

  const RemoteRelay(this.wire);

  /// The core's name.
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
  );

  final bool enabled;
  final RemoteRelay relay;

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

/// The settings the user changes.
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

/// Remote access of the user's own servers.
abstract class RemoteAccessLink {
  /// The state of source [sourceId] now (no network).
  Future<RemoteAccessState> state(String sourceId);

  /// Saves the settings; the next connection chooses its way again.
  Future<RemoteAccessState> save(String sourceId, RemoteAccessSettings s);

  /// Asks the server at home (remembering its node id and relay), then
  /// tries the ways. Takes a few seconds per way that does not answer.
  Future<RemoteAccessState> check(String sourceId);
}

/// [RemoteAccessLink] on the core source manager.
class CoreRemoteAccessLink implements RemoteAccessLink {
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
              automatic: false,
              enabled: s.enabled,
              relay: s.relay.wire,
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
}
