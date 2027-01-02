// SPDX-License-Identifier: MPL-2.0
//
// LAN discovery of sources on the Rust core (NET-020, ADR-0019):
// `CoreDiscovery` of pa_core browses SMB, WebDAV and our server over mDNS
// while the add-source flow listens; UPnP/DLNA media servers (NET-018) are
// searched over SSDP (`dlnaSearch`) every few seconds at the same time,
// and Windows shares, Plex, Jellyfin and Emby servers (NET-010,
// ADR-0126) over WS-Discovery, NetBIOS, GDM and UDP auto-discovery
// (`lanSearch`) in the same round.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:pa_core/pa_core.dart';

import '../sync/device_info.dart';
import 'discovery.dart';
import 'source_manager.dart';

/// What [CoreSourceDiscovery] needs from the core; tests fake it.
abstract class DiscoveryCore {
  /// The visible services: the current list at once, then after every
  /// change.
  Stream<List<CoreDiscoveredService>> watch();
  Future<void> browse(List<CoreServiceKind> kinds);
  Future<void> stop(List<CoreServiceKind> kinds);
  Future<void> close();
}

class _PaCoreDiscovery implements DiscoveryCore {
  _PaCoreDiscovery(this._core);

  final CoreDiscovery _core;

  @override
  Stream<List<CoreDiscoveredService>> watch() => _core.watch();

  @override
  Future<void> browse(List<CoreServiceKind> kinds) =>
      _core.browse(kinds: kinds);

  @override
  Future<void> stop(List<CoreServiceKind> kinds) => _core.stop(kinds: kinds);

  @override
  Future<void> close() => _core.close();
}

/// The share a discovered service offers to the add flow; null for kinds
/// that are not sources (our server, sync peers).
DiscoveredSource? discoveredSourceFromCore(CoreDiscoveredService s) {
  final (type, secure) = switch (s.kind) {
    CoreServiceKind.smb => (SourceType.smb, false),
    CoreServiceKind.webDav => (SourceType.webdav, false),
    CoreServiceKind.webDavs => (SourceType.webdav, true),
    CoreServiceKind.nfs => (SourceType.nfs, false),
    _ => (null, false),
  };
  if (type == null) return null;
  final host = s.host.isNotEmpty
      ? s.host
      : (s.addresses.isEmpty ? '' : s.addresses.first);
  return DiscoveredSource(
    type: type,
    name: s.instance,
    host: host,
    port: s.port == 0 ? null : s.port,
    path: s.path,
    url: s.url,
    secure: secure,
    // BUG-004: the mDNS host stays when DHCP changes the IP.
    stableName: s.host.isNotEmpty && !isIpAddress(s.host) ? s.host : null,
  );
}

/// Our server (`_projectalpha._tcp`) for the first-run setup (UI-004) and
/// the server setup (SRV-021); null for every other kind. The address is
/// the best IP the core found (a `.local` name needs mDNS name resolution,
/// which not every system has), else the host name.
DiscoveredServer? discoveredServerFromCore(CoreDiscoveredService s) {
  if (s.kind != CoreServiceKind.server) return null;
  final host = s.addresses.isNotEmpty ? s.addresses.first : s.host;
  return DiscoveredServer(
    // The instance keeps the old name of a renamed server (BUG-889).
    name: s.name,
    host: host,
    port: s.port == 0 ? null : s.port,
    id: s.id,
    fingerprint: s.fingerprint,
    needsSetup: s.needsSetup,
  );
}

/// UPnP/DLNA media servers on the LAN (NET-018): an SSDP search of the
/// core, as add-flow entries.
Future<List<DiscoveredSource>> coreDlnaSearch() async => [
  for (final s in await dlnaSearch(waitMs: 2500))
    DiscoveredSource(
      type: SourceType.dlna,
      name: s.name,
      host: s.host,
      url: s.location,
      secure: false,
      stableName: s.udn.isEmpty ? null : s.udn,
    ),
];

/// What the add flow offers for a LAN service of the core (NET-010):
/// Windows shares open the SMB flow, Jellyfin, Emby and Plex (NET-012)
/// their sign-in.
DiscoveredSource discoveredSourceFromLan(CoreLanService s) => DiscoveredSource(
  type: switch (s.kind) {
    CoreLanKind.smb => SourceType.smb,
    CoreLanKind.jellyfin => SourceType.jellyfin,
    CoreLanKind.emby => SourceType.emby,
    CoreLanKind.plex => SourceType.plex,
  },
  name: s.name,
  host: s.host,
  url: s.url,
  secure: s.url.startsWith('https:'), // l10n-ignore
  // BUG-004: the computer name of a Windows share (the IP when it gave
  // none); media servers keep their server id from the sign-in.
  stableName: s.kind == CoreLanKind.smb && !isIpAddress(s.name) ? s.name : null,
);

/// Windows shares, Plex, Jellyfin and Emby on the LAN (NET-010), as
/// add-flow entries.
Future<List<DiscoveredSource>> coreLanSearch() async => [
  for (final s in await lanSearch(waitMs: 2500)) discoveredSourceFromLan(s),
];

/// Every active search of one round, at once: DLNA over SSDP and the
/// NET-010 probes. A search that fails (no network) leaves its part empty;
/// the round fails only when all do.
Future<List<DiscoveredSource>> coreNetworkSearch({
  List<Future<List<DiscoveredSource>> Function()> searches = const [
    coreDlnaSearch,
    coreLanSearch,
  ],
}) async {
  Object? error;
  var failed = 0;
  final parts = await Future.wait([
    for (final search in searches)
      search().catchError((Object e) {
        error = e;
        failed++;
        return const <DiscoveredSource>[];
      }),
  ]);
  if (searches.isNotEmpty && failed == searches.length) throw error!;
  return [for (final p in parts) ...p];
}

/// [list] without a second entry of the same kind and address (a Samba
/// server announced over mDNS and found over WS-Discovery): the first one
/// stays.
List<DiscoveredSource> withoutDuplicates(List<DiscoveredSource> list) {
  final seen = <String>{};
  return [
    for (final d in list)
      if (seen.add('${d.type.name} ${d.url ?? d.host}')) d,
  ];
}

/// Browses while someone listens to [watch]: the first listener starts the
/// browse (and, on Android, takes the multicast lock through the core), the
/// last one to cancel stops it. With [lanSearch], DLNA servers, Windows
/// shares and media servers are searched at once and then every
/// [searchInterval] while [watch] is listened to.
class CoreSourceDiscovery implements SourceDiscovery {
  CoreSourceDiscovery(
    this._core, {
    List<CoreServiceKind>? kinds,
    this.lanSearch,
    this.searchInterval = const Duration(seconds: 15),
  }) : _kinds = kinds ?? discoverySourceKinds();

  /// The active searches beyond mDNS (SSDP, NET-010 probes); null: none
  /// (tests of mDNS only).
  final Future<List<DiscoveredSource>> Function()? lanSearch;

  /// Time between two active searches.
  final Duration searchInterval;

  /// Opens mDNS discovery on every interface (5353). [loopbackPort] keeps
  /// it on loopback and a private port (tests).
  static Future<CoreSourceDiscovery> open({
    List<String> ownIds = const [],
    int? loopbackPort,
  }) async {
    final core = await CoreDiscovery.open(
      config: CoreDiscoveryConfig(ownIds: ownIds, loopbackPort: loopbackPort),
      multicastLock: (hold) => holdMulticastLock(hold, holder: 'discovery'),
    );
    return CoreSourceDiscovery(
      _PaCoreDiscovery(core),
      lanSearch: loopbackPort == null ? coreNetworkSearch : null,
    );
  }

  final DiscoveryCore _core;
  final List<CoreServiceKind> _kinds;
  int _listeners = 0;

  /// Browse and stop calls in order (a dialog closed and opened again must
  /// not stop the new browse).
  Future<void> _ops = Future.value();

  Future<void> _serial(Future<void> Function() op) {
    final next = _ops.then((_) => op());
    _ops = next.catchError((Object _) {});
    return next;
  }

  @override
  bool get supported => true;

  @override
  Stream<List<DiscoveredSource>> watch() {
    final shares = _watch(
      (list) => [for (final s in list) ?discoveredSourceFromCore(s)],
    );
    final search = lanSearch;
    if (search == null) return shares;
    StreamSubscription<List<DiscoveredSource>>? sub;
    Timer? timer;
    var mdns = const <DiscoveredSource>[];
    var active = const <DiscoveredSource>[];
    var searching = false;
    var closed = false;
    late final StreamController<List<DiscoveredSource>> out;
    void emit() {
      if (!closed) out.add(withoutDuplicates([...mdns, ...active]));
    }

    Future<void> poll() async {
      if (searching || closed) return;
      searching = true;
      try {
        active = await search();
        emit();
      } catch (e) {
        // No network: the active part stays empty.
        debugPrint('LAN search unavailable: $e');
      } finally {
        searching = false;
      }
    }

    out = StreamController<List<DiscoveredSource>>(
      onListen: () {
        sub = shares.listen((list) {
          mdns = list;
          emit();
        }, onError: out.addError);
        unawaited(poll());
        timer = Timer.periodic(searchInterval, (_) => poll());
      },
      onCancel: () async {
        closed = true;
        timer?.cancel();
        await sub?.cancel();
      },
    );
    return out.stream;
  }

  @override
  Stream<List<DiscoveredServer>> watchServers() =>
      _watch((list) => [for (final s in list) ?discoveredServerFromCore(s)]);

  /// The core's list through [map]; shares one browse with every other
  /// listener.
  Stream<List<T>> _watch<T>(List<T> Function(List<CoreDiscoveredService>) map) {
    StreamSubscription<List<CoreDiscoveredService>>? sub;
    late final StreamController<List<T>> out;
    out = StreamController<List<T>>(
      onListen: () {
        sub = _core.watch().listen(
          (list) => out.add(map(list)),
          onError: out.addError,
        );
        if (_listeners++ == 0) {
          _serial(() => _core.browse(_kinds)).catchError((Object e) {
            // Sockets refused (no network): the list stays empty.
            debugPrint('LAN discovery unavailable: $e');
            out.addError(e);
          });
        }
      },
      onCancel: () async {
        // Count first: a listener that comes while this one is cancelled
        // must see the right number.
        final last = --_listeners == 0;
        final stopping = last ? _serial(() => _core.stop(_kinds)) : null;
        await sub?.cancel();
        await stopping;
      },
    );
    return out.stream;
  }

  /// Stops browsing and releases the multicast lock. Not queued behind
  /// pending browse or stop calls: after it they do nothing.
  Future<void> close() => _core.close();
}
