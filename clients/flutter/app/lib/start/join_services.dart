// SPDX-License-Identifier: MPL-2.0
//
// UI-076: the services, opened after the first screen. A new service goes
// here: open it in a step of its own, give it to [AppServices] in the
// `join` of its group. The order that matters:
//
//  1. the secret store, before everything that has passwords or tokens;
//  2. the library's network sources, with those passwords;
//  3. device sync before the availability monitor and the Twitch sign-in;
//  4. [AppServices.initRest]: it starts the scan and the sync, when every
//     listener is there;
//  5. follow_services.dart: what only reacts (notices, pushes, updates).
//
// A service that fails to open costs only itself; one that does not answer
// costs the others [stepWaitsAtMost] once. Until it answers it is «none»; if
// it does after all, it takes its place then (`late` of [openStep]).

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:pa_core/pa_core.dart' as core;
import 'package:pa_platform_secrets/pa_platform_secrets.dart';
import 'package:path_provider/path_provider.dart';

import '../build_info.dart' show kBuildVersion;
import '../config.dart';
import '../features/updates/update_setup.dart';
import '../flavor.dart';
import '../integration/library.dart';
import '../offline/network_watch.dart';
import '../offline/offline_downloads.dart';
import '../platform/folder_access.dart';
import '../platform/form_factor.dart';
import '../platform/notice_agent.dart';
import '../plus/provider_proxy.dart';
import '../screens/twitch/channel/channel_links.dart' show channelPanelsLoader;
import '../screens/twitch/twitch_player_screen.dart' show TwitchReplayFactory;
import '../services/secret_storage.dart';
import '../services/secure_store.dart';
import '../sources/availability.dart';
import '../sources/cloud_link.dart';
import '../sources/core_discovery.dart';
import '../sources/core_server_admin.dart';
import '../sources/core_server_family.dart';
import '../sources/core_source_manager.dart';
import '../sources/jellyfin_link.dart';
import '../sources/kinolune_link.dart';
import '../sources/library_source_manager.dart';
import '../sources/nextcloud_link.dart';
import '../sources/plex_link.dart';
import '../sources/remote_access.dart';
import '../sources/server_notice.dart' show ServerNoticeSeen;
import '../sources/source_manager.dart';
import '../sources/subsonic_link.dart';
import '../sync/device_info.dart';
import '../sync/device_sync.dart';
import '../trakt/trakt_link.dart';
import '../twitch/core_channel_panels.dart';
import '../twitch/core_chat_replay.dart';
import '../twitch/core_twitch_backend.dart';
import '../twitch/core_twitch_native.dart';
import '../twitch/twitch_archive.dart';
import '../twitch/twitch_auth_sync.dart';
import '../twitch/twitch_downloads.dart';
import '../twitch/twitch_native.dart';
import 'app_start.dart';
import 'film_first.dart';
import 'follow_services.dart' show followOffline, followOwnServer;
import 'running_time.dart';
import 'start_trace.dart';

/// What the Twitch part of [joinServices] leaves for follow_services.dart.
class TwitchStart {
  TwitchNativeSource? native;

  /// TWI-016: the VOD chat replay of the native player (full builds).
  TwitchReplayFactory? replay;

  /// BUG-030: the remote config the Twitch route reads, refreshed after
  /// start.
  core.CoreRemoteConfig? config;
}

/// Opens every service of [start] and sets them up. [folders]: the folders
/// outside the app that iOS opens again ([FolderAccess.restore]).
Future<TwitchStart> joinServices(
  AppStart start, {
  required Future<Map<String, String>> folders,
}) async {
  final services = start.services;
  final twitch = TwitchStart();
  // BUG-259: started in the background on a locked iPhone, the app has no
  // secrets until it comes to the front. Before the first of them is read.
  AppLifecycleListener(onResume: () => unawaited(services.readMissedSecrets()));
  // Late ones wait for the next start: the scan has begun without them.
  services.movedFolders = await openStep('folders', () => folders) ?? const {};
  if (start.library case final RustLibrary library when start.onRustCore) {
    // BUG-750: before the first source is read and the downloads go on.
    watchFilmFirst(
      free: () => unawaited(services.checkLibraryNow(minAge: Duration.zero)),
    );
    await _group('sources', _sources(start, library));
    await _group('servers', _servers(start, library));
    await _group('family', _family(start, library));
    await _group('twitch', _twitch(start, library, twitch));
    await _group('device', _device(start, library));
    // SUB-014: before the scan of [AppServices.initRest], which asks for the
    // metadata of new titles.
    if (AppConfig.accountBackendUrl.isNotEmpty) {
      await openStep('metadata.plus', () => startProviderProxy(services));
    }
  }
  // Without the Rust core there is no store to wait for.
  if (services.secureStore case final PlatformSecureStore store) {
    store.coreOpened(null);
  }
  start.settle();
  // It has a deadline of its own, and starts the scan whatever happens.
  try {
    await StartTrace.instance.step('services.rest', services.initRest);
  } catch (e) {
    debugPrint('Services not set up: $e');
  }
  return twitch;
}

/// Longer than the deadlines of the core's secret store on a desktop (5 s to
/// open it, 10 s for a call). On a phone a call may take 30 s
/// (`PLATFORM_CALL_TIMEOUT` in the core): such a service comes late.
const stepWaitsAtMost = Duration(seconds: 20);

/// Runs [open] as the step [name]; null (and a line in the log) when it
/// fails or does not answer in [stepWaitsAtMost] of the app's running time:
/// the next steps go on. What answers later goes to [late], which gives it
/// the place it would have had: opened, it works in the core already.
@visibleForTesting
Future<T?> openStep<T extends Object>(
  String name,
  Future<T?> Function() open, {
  void Function(T service)? late,
  Duration Function()? clock,
}) async {
  Future<T?>? opening;
  try {
    return await StartTrace.instance.step(
      name,
      () => withinRunningTime(opening = open(), stepWaitsAtMost, clock: clock),
    );
  } catch (e) {
    debugPrint('$name unavailable: $e');
    // Nothing comes from one that has failed.
    if (late != null && e is TimeoutException) {
      unawaited(
        opening
            ?.then((service) {
              if (service == null) return;
              debugPrint('$name is there after all');
              late(service);
            })
            .catchError((Object e) => debugPrint('$name not taken: $e')),
      );
    }
    return null;
  }
}

/// A group that fails halfway keeps what it has opened; the next ones go on.
Future<void> _group(String name, Future<void> opened) async {
  try {
    await opened;
  } catch (e) {
    debugPrint('Start group $name failed: $e');
  }
}

/// The secret store, and with it the sources of the library.
Future<void> _sources(AppStart start, RustLibrary library) async {
  final dir = start.device.dataDir;
  // CORE-015: on Android the core keeps passwords and tokens in the
  // Keystore through this callback; desktop uses the OS keychain or, when
  // it does not work, an encrypted file (CORE-007). Before everything that
  // takes the store opened here.
  void secretsThere(SecretStorageInfo info) =>
      start.services.join((s) => s.secretStorage = info);
  final secrets = await openStep(
    'secrets',
    () => _openSecrets(dir),
    late: secretsThere,
  );
  // BUG-677: the app's own secrets go there when Linux has no open keyring.
  if (start.services.secureStore case final PlatformSecureStore store) {
    store.coreOpened(
      secrets == null || secrets.backend.isEmpty ? null : const _CoreSecrets(),
    );
  }
  // LIB-018: the core scans and streams SMB and WebDAV sources itself,
  // with the passwords of the store opened above.
  await openStep('library.sources', () => library.connectSources(dir));
  start.sourcesReached.complete();
  // UI-005: the Rust source manager over the same database. Without it
  // (the secret store cannot open) the Sources screen runs reduced: local
  // folders only.
  Future<void> managerThere(SourceManager manager) async {
    start.sources.attach(manager);
    // NET-020: shares and servers on the LAN for the add-source flow (mDNS
    // through the core; browses only while that flow is open).
    final discovery = await openStep(
      'discovery',
      CoreSourceDiscovery.open,
      late: start.discovery.attach,
    );
    if (discovery != null) start.discovery.attach(discovery);
  }

  final manager = await openStep(
    'source_manager',
    () => CoreSourceManager.open(dbPath: '$dir/$coreDbFileName', dataDir: dir),
    late: (manager) {
      unawaited(managerThere(manager));
      unawaited(start.services.refreshSources());
    },
  );
  if (manager != null) {
    await managerThere(manager);
  } else {
    start.sources.giveUp(LibrarySourceManager(library));
  }
  start.discovery.giveUp();
  if (secrets != null) secretsThere(secrets);
}

/// Media servers, the own server, clouds.
Future<void> _servers(AppStart start, RustLibrary library) async {
  final dir = start.device.dataDir;
  final lib = library.core;
  final join = start.services.join;
  // NET-014: Jellyfin sign-in, playback method and reports.
  final jellyfin = await openStep(
    'jellyfin',
    () => CoreJellyfinLink.open(library: lib, dataDir: dir),
    late: (link) => join((s) => s.jellyfin = link),
  );
  // NET-012: Plex sign-in with a code at plex.tv/link.
  final plex = await openStep(
    'plex',
    () => CorePlexLink.open(library: lib, dataDir: dir),
    late: (link) => join((s) => s.plex = link),
  );
  // NET-025: Nextcloud sign-in in the browser.
  final nextcloud = await openStep(
    'nextcloud',
    () => CoreNextcloudLink.open(library: lib, dataDir: dir),
    late: (link) => join((s) => s.nextcloud = link),
  );
  // SRV-006: the own Kinolune server.
  final own = await openStep(
    'own_server',
    () => CoreKinoluneLink.open(dbPath: '$dir/$coreDbFileName', dataDir: dir),
    late: (own) => unawaited(_ownServerLate(start, library, own)),
  );
  // NET-016: Subsonic server checks and scrobbles.
  final subsonic = await openStep(
    'subsonic',
    () => CoreSubsonicLink.open(library: lib, dataDir: dir),
    late: (link) => join((s) => s.subsonic = link),
  );
  // SYNC-011: Trakt sign-in, scrobbles, history, watchlist, ratings.
  final trakt = await openStep(
    'trakt',
    () => CoreTraktLink.open(library: lib, dataDir: dir),
    late: (link) => join((s) => s.trakt = link),
  );
  // NET-017: cloud storages (MEGA, Google Drive, OneDrive, Dropbox).
  final cloud = await openStep(
    'cloud',
    () => CoreCloudLink.open(library: lib, dataDir: dir),
    late: (link) => join((s) => s.cloud = link),
  );
  if (own != null) {
    await _ownServer(start, library, own);
  } else {
    start.servers.giveUp();
  }
  // Those that came late meanwhile stay.
  join(
    (s) => s
      ..jellyfin ??= jellyfin
      ..plex ??= plex
      ..nextcloud ??= nextcloud
      ..subsonic ??= subsonic
      ..trakt ??= trakt
      ..cloud ??= cloud,
  );
}

/// What stands on the own Kinolune server (SRV-006).
Future<void> _ownServer(
  AppStart start,
  RustLibrary library,
  CoreKinoluneLink own,
) async {
  final dir = start.device.dataDir;
  final cache = await openStep('cache_dir', getApplicationCacheDirectory);
  // SRV-025: one library of all the user's servers, read again every minute
  // (a server that comes back shows up by itself).
  start.servers.attach(
    CoreServerFamilyLink(
      own.core,
      library,
      posterDir: '${cache?.path ?? dir}/server-posters',
    ),
  );
  start.services.serverFamily?.startAutoRefresh();
  // BUG-901: a film that is a series now has its own card; the server's goes
  // at once, not with the next minute.
  if (start.services.reviewInbox case final RustReviewInbox inbox) {
    inbox.decisions.listen(
      (_) => unawaited(start.services.serverFamily?.refreshAll()),
    );
  }
  // SRV-013: the way to the server is chosen again when the device changes
  // networks.
  final LibraryRemoteAccess remote = library;
  listenConnectivity(
    (_) => unawaited(
      remote.networkChanged().catchError(
        (Object e) => debugPrint('Network change not handled: $e'),
      ),
    ),
    what: 'remote access',
  );
  start.services.join(
    (s) => s
      ..kinolune = own
      ..remoteAccess = CoreRemoteAccessLink(own.core)
      // SRV-021: setting the own server up from the app.
      ..serverSetup = CoreServerSetupLink(own.core)
      // SRV-023: «Найден новый сервер» with the app closed (desktop agent on
      // Linux, LAN check on Android).
      ..serverNotices = ServerNotices(
        seen: ServerNoticeSeen.inDir(dir),
        preferences: start.preferences,
        background: noticeBackgroundFor(dir),
        askPermission: notificationRequestFor(start.device.formFactor),
      ),
  );
}

Future<void> _ownServerLate(
  AppStart start,
  RustLibrary library,
  CoreKinoluneLink own,
) async {
  await _ownServer(start, library, own);
  unawaited(start.services.serverFamily?.refreshAll());
  // Else followServices does.
  if (start.services.joined) followOwnServer(start.services);
}

/// The family of devices and what is reachable now.
Future<void> _family(AppStart start, RustLibrary library) async {
  final dir = start.device.dataDir;
  final formFactor = start.device.formFactor;
  CoreAvailabilityService? monitor;
  CoreDeviceSync? sync;
  Future<void> syncThere(CoreDeviceSync opened) async {
    sync = opened;
    monitor?.attachSync(opened.core);
    await deviceSyncThere(start, library, opened);
  }

  // UI-019: pairing and LAN sync over the same database. A late one is taken
  // too: the core syncs through a folder from the moment it is open.
  final opened = await openStep(
    'device_sync',
    () async => CoreDeviceSync.open(
      library: library.core,
      dataDir: '$dir/sync',
      deviceName: await syncDeviceName(formFactor),
      deviceClass: switch (formFactor) {
        FormFactor.tv => CoreDeviceClass.tv,
        FormFactor.phone => CoreDeviceClass.mobile,
        FormFactor.desktop => CoreDeviceClass.desktop,
      },
    ),
    late: (sync) => unawaited(syncThere(sync)),
  );
  if (opened != null) {
    await syncThere(opened);
  } else {
    start.sync.giveUp();
  }
  // NET-024: one availability monitor for every source, the devices of the
  // family and the sync folder (the indicator is UI-053).
  void monitorThere(CoreAvailabilityService opened) {
    monitor = opened;
    if (sync case final sync?) opened.attachSync(sync.core);
    start.availability.attach(opened);
  }

  final availability = await openStep(
    'availability',
    () => CoreAvailabilityService.open(
      dbPath: '$dir/$coreDbFileName',
      dataDir: dir,
      mobile: formFactor == FormFactor.phone,
    ),
    late: monitorThere,
  );
  if (availability != null) monitorThere(availability);
}

/// Device sync takes its place; what else needs it and was there first
/// (Twitch, when the sync is late) gets it now.
@visibleForTesting
Future<void> deviceSyncThere(
  AppStart start,
  RustLibrary library,
  CoreDeviceSync opened,
) async {
  start.sync.attach(opened);
  await openStep('multicast', () => holdMulticastLock(true));
  if (start.twitch.opened case final CoreTwitchBackend backend) {
    await twitchFamilySignIn(start, library, backend);
  }
}

/// The Streams section, its native player and recordings.
Future<void> _twitch(
  AppStart start,
  RustLibrary library,
  TwitchStart out,
) async {
  final dir = start.device.dataDir;
  final services = start.services;
  // TWI-013: the Streams section over the same database (favourites, cache,
  // progress); Helix only with a client id.
  core.CoreRemoteConfig? chapters;
  final backend = await openStep(
    'twitch',
    () => CoreTwitchBackend.open(
      dbPath: '$dir/$coreDbFileName',
      dataDir: dir,
      clientId: AppConfig.twitchClientId.isEmpty
          ? null
          : AppConfig.twitchClientId,
    ),
    late: (backend) => unawaited(() async {
      backend.chaptersConfig = chapters;
      start.twitch.attach(backend);
      await services.twitch.initAccount();
      await twitchFamilySignIn(start, library, backend);
      await _twitchArchive(start, library, backend);
      if (services.joined) await services.initArchive();
    }()),
  );
  if (backend != null) {
    start.twitch.attach(backend);
    await twitchFamilySignIn(start, library, backend);
  } else {
    start.twitch.giveUp();
  }
  // TWI-004: native Twitch playback only in full builds and only while the
  // signed remote config allows it (the player: TWI-014).
  final lab = twitchLabOrigin(AppConfig.twitchLab);
  if (AppFlavor.twitchNative && lab == null) {
    final version =
        (await openStep('version', runningVersion))?.text ?? kBuildVersion;
    final (source, killed, config) = StartTrace.instance.sync(
      'twitch.native',
      () => _twitchNativeSource(dir, version),
    );
    out
      ..native = source
      ..config = config;
    if (config != null) {
      out.replay = coreTwitchReplay(config);
      // TWI-037: «О канале» panels from GQL when the config allows.
      channelPanelsLoader = coreChannelPanelsLoader(config);
    }
    // TWI-042: VOD chapters from GQL when the config allows.
    chapters = config;
    if (start.twitch.opened case final CoreTwitchBackend backend) {
      backend.chaptersConfig = config;
    }
    services.twitch.applyNativeConfig(allowed: source != null, killed: killed);
  }
  // TWI-014: the player lab (manual checks) stands in for usher; full
  // builds with the dart-define only. Debug and profile builds only,
  // loopback only (`twitchLabOrigin`).
  if (AppFlavor.twitchNative && lab != null) {
    out.native = LabTwitchNativeSource(lab);
    services.twitch.applyNativeConfig(allowed: true, killed: false);
  }
  if (backend != null) await _twitchArchive(start, library, backend);
}

/// TWI-045: the Twitch sign-in on all of the family's devices. Called when
/// Twitch is there and when device sync is; the later one opens it, once.
@visibleForTesting
Future<void> twitchFamilySignIn(
  AppStart start,
  RustLibrary library,
  CoreTwitchBackend backend,
) async {
  final family = start.sync.opened;
  if (family is! CoreDeviceSync || start.twitchFamily) return;
  start.twitchFamily = true;
  void there(CoreTwitchAuthSyncService service) =>
      twitchAuthSync.value = service;
  final service = await openStep(
    'twitch.family',
    () => CoreTwitchAuthSyncService.open(
      library: library.core,
      twitch: backend.coreTwitch,
      events: family.events,
    ),
    late: there,
  );
  if (service != null) there(service);
}

/// TWI-017: VOD downloads, full builds only, while the signed remote config
/// allows them (`twitch.archive`) and someone is signed in.
Future<void> _twitchArchive(
  AppStart start,
  RustLibrary library,
  CoreTwitchBackend backend,
) async {
  if (!AppFlavor.twitchArchive) return;
  void there(CoreTwitchDownloadsSource queue) =>
      _archiveOn(start, library, queue);
  final queue = await openStep(
    'twitch.downloads',
    () => _twitchDownloads(backend, library, start.device.dataDir),
    late: (queue) {
      there(queue);
      if (start.services.joined) unawaited(start.services.initArchive());
    },
  );
  if (queue != null) there(queue);
}

void _archiveOn(
  AppStart start,
  RustLibrary library,
  CoreTwitchDownloadsSource queue,
) {
  // TWI-019: recordings, rules, saved files on the same queue; rule changes
  // carry the library's parent token (ADR-0097).
  final archive = CoreTwitchArchive(
    queue.coreQueue,
    parentToken: () => library.parentToken,
  );
  start.followLive = archive.followLive;
  start.services.join(
    (s) => s
      ..twitchDownloads = queue
      ..twitchArchive = archive,
  );
}

/// Copies on this device, updates of the app.
Future<void> _device(AppStart start, RustLibrary library) async {
  final dir = start.device.dataDir;
  // NET-019: offline copies of network items, on the job queue of the
  // library database.
  void offlineThere(CoreOfflineBackend backend) {
    final offline = OfflineController(backend);
    watchNetwork(offline);
    start.services.join((s) => s.offline = offline);
  }

  final backend = await openStep(
    'offline',
    () async => CoreOfflineBackend.open(
      library: library.core,
      folder: await offlineFolder(dir),
    ),
    late: (backend) {
      offlineThere(backend);
      if (start.services.joined) {
        followOffline(start.services, start.device.formFactor);
      }
    },
  );
  if (backend != null) offlineThere(backend);
  // PKG-018: full builds only; the daily check starts in the background.
  final updates = await openStep(
    'updates',
    () async => openUpdates(
      dataDir: dir,
      cacheDir: (await getApplicationCacheDirectory()).path,
      preferences: start.preferences,
      // PKG-024: a TV never restarts by itself.
      tv: start.device.formFactor == FormFactor.tv,
    ),
    late: (updates) => start.services.join((s) => s.updates = updates),
  );
  if (updates != null) start.services.join((s) => s.updates = updates);
}

class _CoreSecrets implements CoreSecrets {
  const _CoreSecrets();

  @override
  Future<String?> get(String key) => core.secretGet(key: key);

  @override
  Future<void> set(String key, String value) =>
      core.secretSet(key: key, value: value);

  @override
  Future<void> delete(String key) => core.secretDelete(key: key);
}

/// Opens the core's secret store: the platform store on Android and iOS
/// (UI-038), else the OS keychain with the encrypted-file fallback
/// (CORE-007). The core bounds
/// the keychain with deadlines, so a locked or silent keyring costs a few
/// seconds at most and never hangs the start.
Future<SecretStorageInfo> _openSecrets(String dataDir) async {
  try {
    final info =
        await openPlatformSecrets(dataDir: dataDir) ??
        await core.secretsOpenDefault(dataDir: dataDir);
    debugPrint('Core secrets: ${info.backend}');
    if (info.fallbackReason case final reason?) {
      debugPrint('Core secrets in the encrypted file: $reason');
    }
    return SecretStorageInfo(
      backend: info.backend,
      fallbackKind: info.fallbackKind == null
          ? null
          : SecretFallbackKind.fromName(info.fallbackKind),
      fallbackReason: info.fallbackReason,
      fallbackFile: info.fallbackFile,
    );
  } catch (e) {
    // Sources with passwords fail with a `secrets` error until the next start.
    debugPrint('Core secret store unavailable: $e');
    return const SecretStorageInfo.unknown();
  }
}

/// TWI-017/TWI-019: the download and recording queue of the core into
/// `<data>/downloads/twitch` and `<data>/recordings/twitch` (storage
/// targets: quotas, the free-space reserve and retention apply; the user
/// may choose other folders in Settings).
Future<CoreTwitchDownloadsSource?> _twitchDownloads(
  CoreTwitchBackend backend,
  RustLibrary library,
  String dataDir,
) async {
  try {
    final config = core.CoreRemoteConfig.open(
      cacheDir: '$dataDir/remote-config',
      appVersion: (await runningVersion()).text,
      platform: Platform.operatingSystem,
    );
    return await CoreTwitchDownloadsSource.open(
      twitch: backend.coreTwitch,
      library: library.core,
      config: config,
      downloadsDir: '$dataDir/downloads/twitch',
      recordingsDir: '$dataDir/recordings/twitch',
    );
  } catch (e) {
    debugPrint('Twitch downloads unavailable: $e');
    return null;
  }
}

/// TWI-004/TWI-014: the native playback path when the signed remote
/// config allows it (`twitch.gql_playback`, `player = native`, a GQL client
/// id and query hash, no kill-switch); else null. Reads the cached or
/// built-in copy; no network. TWI-030: also whether a kill-switch (by
/// [appVersion] — the real build version, not [kAppVersion] — and
/// platform) sends this app back to the embed.
(TwitchNativeSource?, bool, core.CoreRemoteConfig?) _twitchNativeSource(
  String dataDir,
  String appVersion,
) {
  try {
    final config = core.CoreRemoteConfig.open(
      cacheDir: '$dataDir/remote-config',
      appVersion: appVersion,
      platform: Platform.operatingSystem,
    );
    final killed =
        config.isKilled(feature: 'twitch.gql_playback') ||
        config.isKilled(feature: 'twitch.native_player');
    final status = config.status();
    debugPrint(
      'Remote config: serial ${status.serial} (${status.source.name})',
    );
    return (CoreTwitchNativeSource.open(config), killed, config);
  } catch (e) {
    debugPrint('Remote config unavailable: $e');
    return (null, false, null);
  }
}
