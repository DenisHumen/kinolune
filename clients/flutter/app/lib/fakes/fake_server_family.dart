// SPDX-License-Identifier: MPL-2.0
//
// The united catalog of the user's servers without the core (SRV-025):
// servers with their titles in memory, switched on and off by tests, and
// owner sessions that remember the family key and peers of each server.

import '../integration/library.dart';
import '../sources/server_family.dart';

/// One server of the fake family.
class FakeFamilyServer {
  FakeFamilyServer({
    required this.sourceId,
    required this.serverId,
    required this.name,
    required this.address,
    this.titles = const [],
    this.owner = 'Owner',
    this.password = 'owner password',
    this.sourceIsOwner = true,
    this.configFamily = false,
  });

  final String sourceId;
  final String serverId;
  final String name;
  final String address;

  /// Its own titles; sources are filled in by [FakeServerFamilyLink].
  final List<FakeFamilyTitle> titles;

  final String owner;
  final String password;

  /// The source signed in as the owner (no password asked).
  final bool sourceIsOwner;

  /// Its family is in its config file (read-only).
  final bool configFamily;

  bool online = true;
  String? key;
  List<String> peers = const [];

  String get peerAddress => address.replaceFirst(RegExp('^https?://'), '');
}

/// A title of one fake server.
class FakeFamilyTitle {
  const FakeFamilyTitle(
    this.title, {
    this.kind = ItemKind.movie,
    this.year,
    this.tmdbId,
    required this.path,
    this.addedAt,
    this.contentId,
  });

  final String title;
  final ItemKind kind;
  final int? year;
  final int? tmdbId;
  final String path;
  final DateTime? addedAt;
  final String? contentId;
}

class FakeServerFamilyLink implements ServerFamilyLink {
  FakeServerFamilyLink(this.servers);

  final List<FakeFamilyServer> servers;
  final calls = <String>[];
  var _keys = 0;

  /// Family id of a key (as the server derives it).
  static String familyIdOf(String key) =>
      'fam-${key.hashCode.toUnsigned(32).toRadixString(16)}';

  FakeFamilyServer _bySource(String sourceId) =>
      servers.firstWhere((s) => s.sourceId == sourceId);

  List<FamilyServer> _states() => [
    for (final s in servers)
      FamilyServer(
        sourceId: s.sourceId,
        name: s.name,
        address: s.address,
        serverId: s.online ? s.serverId : null,
        state: s.online ? FamilyServerState.online : FamilyServerState.offline,
      ),
  ];

  /// Members of the family that are not among the app's servers.
  final extraMembers = <FamilyMemberState>[];

  FamilyCatalogSnapshot _unite(bool Function(FakeFamilyTitle t) keep) {
    final out = <String, FamilyTitle>{};
    for (final s in servers) {
      if (!s.online) continue;
      for (final t in s.titles) {
        if (!keep(t)) continue;
        final key = t.tmdbId != null
            ? 'tmdb:${t.kind == ItemKind.show ? 'tv' : 'movie'}:${t.tmdbId}'
            : '${s.serverId}:${t.path}';
        final source = FamilySource(
          serverId: s.serverId,
          sourceId: s.sourceId,
          serverName: s.name,
          libraryId: 1,
          path: t.path,
          contentId: t.contentId,
        );
        final had = out[key];
        out[key] = FamilyTitle(
          key: key,
          kind: t.kind,
          title: had?.title ?? t.title,
          year: had?.year ?? t.year,
          tmdbId: t.tmdbId,
          addedAt: had?.addedAt ?? t.addedAt,
          sources: [...?had?.sources, source],
        );
      }
    }
    return FamilyCatalogSnapshot(
      titles: out.values.toList(),
      servers: _states(),
    );
  }

  @override
  Future<FamilyCatalogSnapshot> catalog(
    ItemKind kind, {
    Duration posterWait = const Duration(seconds: 2),
  }) async {
    calls.add('catalog ${kind.name}');
    return _unite((t) => t.kind == kind);
  }

  /// Ids in the app's own library by the path on the server (BUG-415); a
  /// title that is not here is not scanned yet.
  final items = <String, String>{};

  /// The scan takes its time: [itemOf] waits for it.
  Future<void>? scanning;

  @override
  Future<String?> itemOf(FamilyTitle title, FamilySource source) async {
    calls.add('item ${source.serverId} ${source.path}');
    await scanning;
    final s = servers.firstWhere((x) => x.serverId == source.serverId);
    if (!s.online) throw const FamilyException('network', 'offline');
    return items[source.path];
  }

  @override
  Future<void> recheck(String sourceId) async => calls.add('check $sourceId');

  @override
  Future<FamilyCatalogSnapshot> search(String text, {int limit = 40}) async {
    calls.add('search $text');
    final q = text.trim().toLowerCase();
    return _unite((t) => q.isNotEmpty && t.title.toLowerCase().contains(q));
  }

  @override
  Future<String?> streamUri(FamilySource source) async {
    calls.add('play ${source.serverId} ${source.path}');
    final s = servers.firstWhere((x) => x.serverId == source.serverId);
    return s.online ? '${s.address}/stream/${source.path}' : null;
  }

  @override
  Future<FamilyAdmin> admin(String sourceId) async {
    final s = _bySource(sourceId);
    return FakeFamilyAdmin(this, s, owner: s.sourceIsOwner);
  }

  @override
  Future<FamilyAdmin> signIn(
    FamilyServer server, {
    required String user,
    required String password,
  }) async {
    final s = _bySource(server.sourceId);
    if (user != s.owner || password != s.password) {
      throw const FamilyException('unauthorized', 'wrong name or password');
    }
    calls.add('sign in ${s.name}');
    return FakeFamilyAdmin(this, s, owner: true);
  }

  @override
  String newKey() => 'fake family key number ${++_keys}';
}

class FakeFamilyAdmin implements FamilyAdmin {
  FakeFamilyAdmin(this.link, this.server, {required this.owner});

  final FakeServerFamilyLink link;
  final FakeFamilyServer server;
  final bool owner;
  bool closed = false;

  void _check() {
    if (!server.online) throw const FamilyException('network', 'offline');
    if (!owner) throw const FamilyException('forbidden', 'not the owner');
  }

  @override
  Future<FamilyStatus> status() async {
    _check();
    final key = server.configFamily ? 'config key' : server.key;
    return FamilyStatus(
      serverId: server.serverId,
      familyId: key == null ? null : FakeServerFamilyLink.familyIdOf(key),
      managed: server.configFamily
          ? FamilyManaged.config
          : (key == null ? FamilyManaged.none : FamilyManaged.api),
      members: [
        for (final o in link.servers)
          if (o != server &&
              key != null &&
              o.key == key &&
              (server.peers.contains(o.peerAddress) ||
                  o.peers.contains(server.peerAddress)))
            FamilyMemberState(
              serverId: o.serverId,
              address: o.peerAddress,
              connected: o.online,
              name: o.name,
              lagOps: 0,
            ),
        if (key != null) ...link.extraMembers,
      ],
    );
  }

  @override
  Future<void> join(String key, List<String> peers) async {
    _check();
    if (server.configFamily) {
      throw const FamilyException('conflict', 'config');
    }
    link.calls.add('join ${server.name} ${peers.join(',')}');
    server
      ..key = key
      ..peers = peers;
  }

  @override
  Future<void> removeMember(String serverId) async {
    _check();
    link.calls.add('remove $serverId on ${server.name}');
    link.extraMembers.removeWhere((m) => m.serverId == serverId);
  }

  @override
  Future<String?> key() async {
    _check();
    return server.key;
  }

  @override
  Future<void> leave() async {
    _check();
    link.calls.add('leave ${server.name}');
    server
      ..key = null
      ..peers = const [];
  }

  @override
  void close() => closed = true;
}
