// SPDX-License-Identifier: MPL-2.0
//
// [ServerFamilyLink] on the Rust core (SRV-025): `pa_remote::Family` over
// the app's Kinolune sources, posters in the app's cache folder, files
// played through the core's stream proxy, the owner's sessions over the
// pinned TLS connection of each server.

import 'dart:async';

import '../integration/library.dart';
import '../integration/server_family.dart';
import 'server_family.dart';

Future<T> _guard<T>(Future<T> Function() call) async {
  try {
    return await call();
  } on CoreServerAdminError catch (e) {
    throw FamilyException(e.code, e.message);
  }
}

ItemKind? _kind(String kind) => switch (kind) {
  'movie' => ItemKind.movie,
  'show' => ItemKind.show,
  'episode' => ItemKind.episode,
  'track' => ItemKind.track,
  _ => null,
};

FamilyServerState _state(String state) => switch (state) {
  'online' => FamilyServerState.online,
  'sign_in' => FamilyServerState.signIn,
  _ => FamilyServerState.offline,
};

FamilyCatalogSnapshot _snapshot(CoreFamilyCatalog c) => FamilyCatalogSnapshot(
  titles: [
    for (final i in c.items)
      if (_kind(i.kind) case final kind?)
        FamilyTitle(
          key: i.key,
          kind: kind,
          title: i.title,
          originalTitle: i.originalTitle,
          year: i.year?.toInt(),
          overview: i.overview,
          tmdbId: i.tmdbId?.toInt(),
          durationMs: i.durationMs?.toInt(),
          addedAt: i.addedMs == null
              ? null
              : DateTime.fromMillisecondsSinceEpoch(i.addedMs!.toInt()),
          posterPath: i.posterPath,
          sources: [
            for (final s in i.sources)
              FamilySource(
                serverId: s.serverId,
                sourceId: s.sourceId?.toString(),
                serverName: s.serverName,
                libraryId: s.libraryId.toInt(),
                path: s.path,
                contentId: s.contentId,
              ),
          ],
        ),
  ],
  morePosters: c.morePosters,
  servers: [
    for (final s in c.servers)
      FamilyServer(
        sourceId: s.sourceId.toString(),
        name: s.name,
        address: s.address,
        serverId: s.serverId,
        ownName: s.ownName,
        state: _state(s.state),
      ),
  ],
);

class CoreServerFamilyLink implements ServerFamilyLink {
  CoreServerFamilyLink(this._core, this._library, {this.posterDir});

  final CoreSources _core;
  final RustLibrary _library;

  /// Where posters of the servers are kept.
  final String? posterDir;

  @override
  Future<FamilyCatalogSnapshot> catalog(
    ItemKind kind, {
    Duration posterWait = const Duration(seconds: 2),
  }) => _guard(
    () async => _snapshot(
      await serverFamilyCatalog(
        library_: _library.core,
        sources: _core,
        kind: kind == ItemKind.show ? 'shows' : 'movies',
        posterDir: posterDir,
        posterWaitMs: posterWait.inMilliseconds,
      ),
    ),
  );

  @override
  Future<FamilyCatalogSnapshot> search(String text, {int limit = 40}) => _guard(
    () async => _snapshot(
      await serverFamilySearch(
        library_: _library.core,
        sources: _core,
        text: text,
        limit: limit,
        posterDir: posterDir,
        // A search answers now; its pictures are mostly here already.
        posterWaitMs: 1000,
      ),
    ),
  );

  @override
  Future<String?> itemOf(FamilyTitle title, FamilySource source) =>
      _guard(() async {
        final id = source.sourceId;
        if (id == null) return null;
        return serverFamilyTitle(
          library_: _library.core,
          sources: _core,
          sourceId: int.parse(id),
          libraryId: source.libraryId,
          path: source.path,
          series: title.kind == ItemKind.show,
          tmdbId: title.tmdbId,
        );
      });

  @override
  Future<void> recheck(String sourceId) =>
      _library.core.checkSource(sourceId: int.parse(sourceId));

  @override
  Future<String?> streamUri(FamilySource source) => _guard(() async {
    final id = source.sourceId;
    if (id == null) return null;
    final rel = await serverFamilyFile(
      sources: _core,
      sourceId: int.parse(id),
      libraryId: source.libraryId,
      path: source.path,
    );
    return rel == null ? null : _library.fileStreamUri(id, rel);
  });

  @override
  Future<FamilyAdmin> admin(String sourceId) => _guard(
    () async => _CoreAdmin(
      await serverFamilyAdmin(sources: _core, sourceId: int.parse(sourceId)),
    ),
  );

  @override
  Future<FamilyAdmin> signIn(
    FamilyServer server, {
    required String user,
    required String password,
  }) => _guard(() async {
    // The certificate the source pinned (SRV-006, `tls_pin`).
    final source = await _core.get_(id: int.parse(server.sourceId));
    return _CoreAdmin(
      await CoreServerAdmin.signIn(
        address: server.address,
        fingerprint: source.options.tlsPin,
        name: user,
        password: password,
      ),
    );
  });

  @override
  String newKey() => serverFamilyNewKey();
}

class _CoreAdmin implements FamilyAdmin {
  _CoreAdmin(this._admin);

  final CoreServerAdmin _admin;

  @override
  Future<FamilyStatus> status() => _guard(() async {
    final s = await _admin.familyStatus();
    return FamilyStatus(
      serverId: s.serverId,
      familyId: s.familyId,
      managed: switch (s.managed) {
        'none' => FamilyManaged.none,
        'api' => FamilyManaged.api,
        'config' => FamilyManaged.config,
        _ => FamilyManaged.other,
      },
      members: [
        for (final m in s.members)
          FamilyMemberState(
            serverId: m.serverId,
            address: m.address,
            connected: m.connected,
            lastSeen: _time(m.lastSeenMs),
            name: m.name,
            silentSince: _time(m.silentSinceMs),
            lagOps: m.lagOps,
            clockDiverged: m.clockDiverged,
            needsUpdate: switch (m.needsUpdate) {
              'this' => FamilyNeedsUpdate.asked,
              'member' => FamilyNeedsUpdate.member,
              _ => null,
            },
          ),
      ],
    );
  });

  static DateTime? _time(int? ms) =>
      ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);

  @override
  Future<void> removeMember(String serverId) =>
      _guard(() => _admin.familyRemoveMember(serverId: serverId));

  @override
  Future<void> join(String key, List<String> peers) =>
      _guard(() => _admin.familyJoin(key: key, peers: peers));

  @override
  Future<String?> key() => _guard(_admin.familyKey);

  @override
  Future<void> leave() => _guard(_admin.familyLeave);

  @override
  void close() => unawaited(_admin.signOut());
}
