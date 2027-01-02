// SPDX-License-Identifier: MPL-2.0
//
// [ServerSetupLink] and [ServerSession] on the Rust core (SRV-021):
// `CoreServerAdmin` of pa_core over `pa-remote`, with the server's
// certificate pinned.

import 'dart:async';

import '../build_info.dart';
import '../integration/server_admin.dart';
import '../twitch/twitch_archive.dart' show TwitchRecordRule;
import 'server_admin.dart';

Future<T> _guard<T>(Future<T> Function() call) async {
  try {
    return await call();
  } on CoreServerAdminError catch (e) {
    throw ServerAdminException(ServerErrorCode.fromCore(e.code), e.message);
  }
}

class CoreServerSetupLink implements ServerSetupLink {
  const CoreServerSetupLink(this._sources);

  final CoreSources _sources;

  @override
  Future<ServerCompat> compat(String address, {String? fingerprint}) =>
      _guard(() async {
        final c = await serverCompat(
          address: address,
          expectedFingerprint: fingerprint,
          // The built-in release key of the core.
          releaseKey: null,
          // A pre-release build follows the beta channel.
          beta: kBuildVersion.contains('-'),
        );
        return ServerCompat(
          serverMajor: c.serverMajor,
          app: ServerCompatAdvice.fromCore(c.appAdvice),
          appVersion: c.appVersion,
          server: c.serverAdvice == null
              ? null
              : ServerCompatAdvice.fromCore(c.serverAdvice),
          serverAppVersion: c.serverAppVersion,
        );
      });

  @override
  Future<ServerProbe> probe(String address, {String? fingerprint}) =>
      _guard(() async {
        final p = await serverProbe(
          address: address,
          expectedFingerprint: fingerprint,
        );
        return ServerProbe(
          address: p.address,
          version: p.version,
          fingerprint: p.fingerprint,
          setupRequired: p.setupRequired,
        );
      });

  @override
  Future<ServerSession> setup({
    required String address,
    String? fingerprint,
    required String name,
    required String password,
    String? setupCode,
  }) => _guard(
    () async => _CoreSession(
      await CoreServerAdmin.setup(
        address: address,
        fingerprint: fingerprint,
        name: name,
        password: password,
        setupCode: setupCode,
      ),
    ),
  );

  @override
  Future<ServerSession> signIn({
    required String address,
    String? fingerprint,
    required String name,
    required String password,
  }) => _guard(
    () async => _CoreSession(
      await CoreServerAdmin.signIn(
        address: address,
        fingerprint: fingerprint,
        name: name,
        password: password,
      ),
    ),
  );

  @override
  Future<ServerSession> signInToSource({
    required String sourceId,
    required String name,
    required String password,
  }) => _guard(
    () async => _CoreSession(
      await serverOwnerSignIn(
        sources: _sources,
        sourceId: int.parse(sourceId),
        name: name,
        password: password,
      ),
    ),
  );
}

class _CoreSession implements ServerSession {
  _CoreSession(this._core);

  final CoreServerAdmin _core;

  @override
  String get address => _core.address();

  @override
  String get user => _core.user();

  @override
  Future<String> serverId() => _guard(() => _core.serverId());

  @override
  Future<String> syncInvite() => _guard(() => _core.deviceInvite());

  static ServerFolder _folder(CoreServerFolder f) => ServerFolder(
    name: f.name,
    path: f.path,
    closed: f.closed,
    openCommand: f.openCommand,
    closedDisk: f.closedDisk,
  );

  static ServerLibrary _library(CoreServerLibrary l) => ServerLibrary(
    id: l.id,
    name: l.name,
    path: l.path,
    content: l.content,
    editable: l.editable,
    files: l.files.toInt(),
    lastScanMs: l.lastScanFinishedMs,
    lastError: l.lastError,
    closedFolders: l.closedFolders.toInt(),
    closedFolder: l.closedFolder,
    openCommand: l.openCommand,
    closedDisk: l.closedDisk,
  );

  @override
  Future<ServerFolderRoots> roots() => _guard(() async {
    final r = await _core.roots();
    return ServerFolderRoots(
      [for (final f in r.roots) _folder(f)],
      limited: r.limited,
      installCommand: r.installCommand,
    );
  });

  @override
  Future<ServerFolderListing> folders(String path) => _guard(() async {
    final l = await _core.folders(path: path);
    return ServerFolderListing(
      path: l.path,
      parent: l.parent,
      folders: [for (final f in l.folders) _folder(f)],
      truncated: l.truncated,
    );
  });

  @override
  Future<ServerStatus> status() => _guard(() async {
    final s = await _core.status();
    return ServerStatus(
      libraries: [for (final l in s.libraries) _library(l)],
      scanRunning: s.scanRunning,
      scanningLibrary: s.scanning,
      filesFound: s.filesFound.toInt(),
      queuedScans: s.queuedScans.toInt(),
      mayChangeFiles: s.mayChangeFiles,
    );
  });

  @override
  Future<ServerLibrary> addLibrary({
    required String name,
    required String path,
    required ServerFolderKind kind,
  }) => _guard(
    () async => _library(
      await _core.addLibrary(name: name, path: path, contentKind: kind.content),
    ),
  );

  @override
  Future<void> removeLibrary(int id) =>
      _guard(() => _core.removeLibrary(id: id));

  @override
  Future<void> rescan([int? id]) => _guard(() => _core.rescan(id: id));

  static ServerOsUpdate _os(CoreOsUpdate u) => ServerOsUpdate(
    state: ServerOsState.parse(u.state),
    version: u.version,
    availableVersion: u.availableVersion,
    previousVersion: u.previousVersion,
    operation: u.operation,
    error: u.error,
    installLater: u.installLater,
    lastCheck: DateTime.tryParse(u.lastCheck ?? ''),
    channel: u.channel,
    auto: u.auto,
    window: u.window,
    watching: u.watching,
    disksBusy: u.disksBusy,
  );

  @override
  Future<ServerOsUpdate?> osUpdate() => _guard(() async {
    final u = await _core.osUpdate();
    return u == null ? null : _os(u);
  });

  @override
  Future<ServerOsUpdate> osUpdateDo(ServerOsAction action) => _guard(
    () async => _os(
      await _core.osUpdateDo(
        action: switch (action) {
          ServerOsAction.check => CoreOsUpdateAction.check,
          ServerOsAction.download => CoreOsUpdateAction.download,
          ServerOsAction.install => CoreOsUpdateAction.install,
          ServerOsAction.installLater => CoreOsUpdateAction.installLater,
          ServerOsAction.cancel => CoreOsUpdateAction.cancel,
          ServerOsAction.rollback => CoreOsUpdateAction.rollback,
        },
      ),
    ),
  );

  @override
  Future<ServerOsUpdate> setOsUpdate({
    String? channel,
    String? auto,
    String? window,
  }) => _guard(
    () async => _os(
      await _core.setOsUpdate(channel: channel, auto: auto, window: window),
    ),
  );

  static ServerAnidb _anidb(CoreServerAnidb a) => ServerAnidb(
    enabled: a.enabled,
    username: a.username,
    unseenNotices: a.unseenNotices.toInt(),
    lastRun: switch (a.lastRun) {
      final r? => ServerAnidbRun(
        files: r.files.toInt(),
        asked: r.asked.toInt(),
        confirmed: r.confirmed.toInt(),
        corrected: r.corrected.toInt(),
        unknown: r.unknown.toInt(),
        pausedUntil: switch (r.pausedUntil) {
          final s? => DateTime.fromMillisecondsSinceEpoch(s.toInt() * 1000),
          null => null,
        },
        error: r.error,
        finishedAt: r.finishedAtMs > 0
            ? DateTime.fromMillisecondsSinceEpoch(r.finishedAtMs)
            : null,
      ),
      null => null,
    },
  );

  @override
  Future<ServerAnidb?> anidb() => _guard(() async {
    final a = await _core.anidbStatus();
    return a == null ? null : _anidb(a);
  });

  @override
  Future<ServerAnidb> setAnidb({
    required String username,
    required String password,
  }) => _guard(
    () async =>
        _anidb(await _core.setAnidb(username: username, password: password)),
  );

  @override
  Future<void> removeAnidb() => _guard(() => _core.removeAnidb());

  @override
  Future<List<ServerTrashed>?> trash() => _guard(() async {
    final all = await _core.trash();
    return all == null
        ? null
        : [
            for (final t in all)
              ServerTrashed(
                library: t.library_,
                ids: t.ids,
                path: t.path,
                isFolder: t.isFolder,
                expiresAt: DateTime.fromMillisecondsSinceEpoch(t.expiresMs),
              ),
          ];
  });

  @override
  Future<void> restoreTrashed(ServerTrashed item) =>
      _guard(() => _core.restoreTrashed(library_: item.library, ids: item.ids));

  @override
  Future<void> purgeTrashed(ServerTrashed item) =>
      _guard(() => _core.purgeTrashed(library_: item.library, ids: item.ids));

  @override
  Future<ServerMachine?> machine() => _guard(() async {
    final m = await _core.machine();
    if (m == null) return null;
    return ServerMachine(
      name: m.name,
      version: m.version,
      kind: ServerMachineKind.parse(m.kind),
      system: m.system,
      memoryTotal: m.memoryTotal?.toInt(),
      memoryAvailable: m.memoryAvailable?.toInt(),
      watching: m.watching ?? 0,
      disks: [
        for (final d in m.disks)
          ServerDisk(
            path: d.path,
            total: d.total.toInt(),
            available: d.available.toInt(),
          ),
      ],
    );
  });

  static ServerNightUpdate? _night(CoreNightUpdate? n) =>
      n == null || !n.installed
      ? null
      : ServerNightUpdate(
          enabled: n.enabled,
          result:
              ServerNightResult.values.asNameMap()[n.result] ??
              ServerNightResult.waiting,
          version: n.to,
          at: n.atMs == 0 ? null : DateTime.fromMillisecondsSinceEpoch(n.atMs),
        );

  @override
  Future<ServerNightUpdate?> nightUpdate() =>
      _guard(() async => _night(await _core.nightUpdate()));

  @override
  Future<ServerNightUpdate?> setNightUpdate({required bool enabled}) =>
      _guard(() async => _night(await _core.setNightUpdate(enabled: enabled)));

  @override
  Future<String> renameServer(String name) =>
      _guard(() => _core.renameServer(name: name));

  static ServerTwitchLogin _twitchLogin(CoreServerTwitchLogin l) =>
      ServerTwitchLogin(
        userCode: l.userCode,
        verificationUri: l.verificationUri,
        expiresAt: DateTime.fromMillisecondsSinceEpoch(l.expiresAtMs),
      );

  static ServerTwitchRule _twitchRule(CoreServerTwitchRule r) =>
      ServerTwitchRule(
        login: r.login,
        displayName: r.displayName,
        rule: TwitchRecordRule(
          userId: r.userId,
          enabled: r.enabled,
          quality: r.quality,
          withChat: r.withChat,
          keepDays: r.keepDays,
          keepLast: r.keepLast,
          categories: r.categories?.toSet(),
        ),
      );

  @override
  Future<ServerTwitch?> twitch() => _guard(() async {
    final t = await _core.twitchStatus();
    if (t == null) return null;
    return ServerTwitch(
      available: t.available,
      unavailableReason: t.unavailableReason,
      signedIn: t.signedIn,
      login: t.login,
      pending: switch (t.pending) {
        final p? => _twitchLogin(p),
        null => null,
      },
      loginError: t.loginError,
      recordingAllowed: t.recordingAllowed,
      recordingBlocked: t.recordingBlocked,
    );
  });

  @override
  Future<ServerTwitchLogin> startTwitchLogin() =>
      _guard(() async => _twitchLogin(await _core.twitchLogin()));

  @override
  Future<void> twitchSignOut() => _guard(() => _core.twitchSignOut());

  @override
  Future<List<ServerTwitchRule>> twitchRules() => _guard(
    () async => [for (final r in await _core.twitchRules()) _twitchRule(r)],
  );

  @override
  Future<ServerTwitchRule> setTwitchRule(
    String login, {
    TwitchRecordRule? rule,
  }) => _guard(
    () async => _twitchRule(
      await _core.setTwitchRule(
        login: login,
        quality: rule?.quality,
        withChat: rule?.withChat,
        // 0 keeps all; null would be the server's default.
        keepDays: rule == null ? null : rule.keepDays ?? 0,
        keepLast: rule == null ? null : rule.keepLast ?? 0,
        categories: rule?.categories?.toList(),
      ),
    ),
  );

  @override
  Future<void> removeTwitchRule(String userId) =>
      _guard(() => _core.deleteTwitchRule(userId: userId));

  @override
  Stream<ServerEvent> events() => _core.events().map(
    (e) => ServerEvent(
      switch (e.kind) {
        'connected' => ServerEventKind.connected,
        'scan' => ServerEventKind.scan,
        'updated' => ServerEventKind.updated,
        'lagged' => ServerEventKind.lagged,
        'disconnected' => ServerEventKind.disconnected,
        'server_found' => ServerEventKind.serverFound,
        _ => ServerEventKind.other,
      },
      libraryId: e.libraryId,
      step: e.step,
      filesFound: e.filesFound.toInt(),
      processed: e.processed.toInt(),
      total: e.total?.toInt(),
      progress: e.progress,
      error: e.error,
      serverId: e.serverId,
      serverName: e.serverName,
    ),
  );

  @override
  Future<void> signOut() => _guard(() => _core.signOut());
}
