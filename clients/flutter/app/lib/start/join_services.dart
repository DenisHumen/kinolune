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
// costs the others [stepWaitsAtMost] once, and is «none» for this session.

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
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
import '../screens/twitch/channel/channel_links.dart' show channelPanelsLoader;
import '../screens/twitch/twitch_player_screen.dart' show TwitchReplayFactory;
import '../services/secret_storage.dart';
import '../sources/availability.dart';
import '../sources/cloud_link.dart';
import '../sources/core_discovery.dart';
import '../sources/core_server_admin.dart';
import '../sources/core_server_family.dart';
import '../sources/core_source_manager.dart';
import '../sources/discovery.dart';
import '../sources/jellyfin_link.dart';
import '../sources/kinolune_link.dart';
import '../sources/library_source_manager.dart';
import '../sources/nextcloud_link.dart';
import '../sources/plex_link.dart';
import '../sources/remote_access.dart';
import '../sources/server_notice.dart' show ServerNoticeSeen;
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
import '../twitch/twitch_backend.dart';
import '../twitch/twitch_downloads.dart';
import '../twitch/twitch_native.dart';
import 'app_start.dart';
import 'late_sources.dart';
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
  services.movedFolders = await openStep('folders', () => folders) ?? const {};
  if (start.library case final RustLibrary library when start.onRustCore) {
    await _group('sources', _sources(start, library));
    await _group('servers', _servers(start, library));
    await _group('family', _family(start, library));
    await _group('twitch', _twitch(start, library, twitch));
    await _group('device', _device(start, library));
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

/// Longer than the deadlines of the core's secret store (5 s to open it,
/// 10 s for a call), which the first steps may meet.
const stepWaitsAtMost = Duration(seconds: 20);

/// Runs [open] as the step [name]; null (and a line in the log) when it
/// fails or does not answer: the next steps go on.
@visibleForTesting
Future<T?> openStep<T>(String name, Future<T> Function() open) async {
  try {
    return await StartTrace.instance.step(
      name,
      () => open().timeout(stepWaitsAtMost),
    );
  } catch (e) {
    debugPrint('$name unavailable: $e');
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
  final secrets =
      await openStep('secrets', () => _openSecrets(dir)) ??
      const SecretStorageInfo.unknown();
  // LIB-018: the core scans and streams SMB and WebDAV sources itself,
  // with the passwords of the store opened above.
  await openStep('library.sources', () => library.connectSources(dir));
  start.sourcesReached.complete();
  // UI-005: the Rust source manager over the same database. Without it
  // (the secret store cannot open) the Sources screen runs reduced: local
  // folders only.
  final manager = await openStep(
    'source_manager',
    () => CoreSourceManager.open(dbPath: '$dir/$coreDbFileName', dataDir: dir),
  );
  start.sources.attach(manager ?? LibrarySourceManager(library));
  // NET-020: shares and servers on the LAN for the add-source flow (mDNS
  // through the core; browses only while that flow is open).
  start.discovery.attach(
    (manager == null
            ? null
            : await openStep('discovery', CoreSourceDiscovery.open)) ??
        const NoSourceDiscovery(),
  );
  start.services.join((s) => s.secretStorage = secrets);
}

/// Media servers, the own server, clouds.
Future<void> _servers(AppStart start, RustLibrary library) async {
  final dir = start.device.dataDir;
  final lib = library.core;
  // NET-014: Jellyfin sign-in, playback method and reports.
  final jellyfin = await openStep(
    'jellyfin',
    () => CoreJellyfinLink.open(library: lib, dataDir: dir),
  );
  // NET-012: Plex sign-in with a code at plex.tv/link.
  final plex = await openStep(
    'plex',
    () => CorePlexLink.open(library: lib, dataDir: dir),
  );
  // NET-025: Nextcloud sign-in in the browser.
  final nextcloud = await openStep(
    'nextcloud',
    () => CoreNextcloudLink.open(library: lib, dataDir: dir),
  );
  // SRV-006: the own Kinolune server.
  final own = await openStep(
    'own_server',
    () => CoreKinoluneLink.open(dbPath: '$dir/$coreDbFileName', dataDir: dir),
  );
  // NET-016: Subsonic server checks and scrobbles.
  final subsonic = await openStep(
    'subsonic',
    () => CoreSubsonicLink.open(library: lib, dataDir: dir),
  );
  // SYNC-011: Trakt sign-in, scrobbles, history, watchlist, ratings.
  final trakt = await openStep(
    'trakt',
    () => CoreTraktLink.open(library: lib, dataDir: dir),
  );
  // NET-017: cloud storages (MEGA, Google Drive, OneDrive, Dropbox).
  final cloud = await openStep(
    'cloud',
    () => CoreCloudLink.open(library: lib, dataDir: dir),
  );
  final cache = await openStep('cache_dir', getApplicationCacheDirectory);
  // SRV-025: one library of all the user's servers, read again every minute
  // (a server that comes back shows up by itself).
  start.servers.attach(
    own == null
        ? const NoServerFamilyLink()
        : CoreServerFamilyLink(
            own.core,
            library,
            posterDir: '${cache?.path ?? dir}/server-posters',
          ),
  );
  start.services.serverFamily?.startAutoRefresh();
  if (own != null) {
    // SRV-013: the way to the server is chosen again when the device
    // changes networks.
    final LibraryRemoteAccess remote = library;
    listenConnectivity(
      (_) => unawaited(
        remote.networkChanged().catchError(
          (Object e) => debugPrint('Network change not handled: $e'),
        ),
      ),
      what: 'remote access',
    );
  }
  start.services.join((s) {
    s
      ..jellyfin = jellyfin
      ..plex = plex
      ..nextcloud = nextcloud
      ..subsonic = subsonic
      ..trakt = trakt
      ..cloud = cloud
      ..kinolune = own;
    if (own == null) return;
    s
      ..remoteAccess = CoreRemoteAccessLink(own.core)
      // SRV-021: setting the own server up from the app.
      ..serverSetup = const CoreServerSetupLink()
      // SRV-023: «Найден новый сервер» with the app closed (desktop agent on
      // Linux, LAN check on Android).
      ..serverNotices = ServerNotices(
        seen: ServerNoticeSeen.inDir(dir),
        preferences: start.preferences,
        background: noticeBackgroundFor(dir),
        askPermission:
            Platform.isAndroid &&
                start.device.formFactor != FormFactor.tv &&
                AppConfig.askNotifications
            ? requestNotificationPermission
            : null,
      );
  });
}

/// The family of devices and what is reachable now.
Future<void> _family(AppStart start, RustLibrary library) async {
  final dir = start.device.dataDir;
  final formFactor = start.device.formFactor;
  // UI-019: pairing and LAN sync over the same database.
  final sync = await openStep(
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
  );
  start.sync.attach(sync ?? const NoDeviceSync());
  if (sync != null) {
    await openStep('multicast', () => holdMulticastLock(true));
  }
  // NET-024: one availability monitor for every source, the devices of the
  // family and the sync folder (the indicator is UI-053).
  final monitor = await openStep(
    'availability',
    () => CoreAvailabilityService.open(
      dbPath: '$dir/$coreDbFileName',
      dataDir: dir,
      mobile: formFactor == FormFactor.phone,
    ),
  );
  if (monitor == null) return;
  if (sync != null) monitor.attachSync(sync.core);
  start.availability.attach(monitor);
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
  final backend = await openStep(
    'twitch',
    () => CoreTwitchBackend.open(
      dbPath: '$dir/$coreDbFileName',
      dataDir: dir,
      clientId: AppConfig.twitchClientId.isEmpty
          ? null
          : AppConfig.twitchClientId,
    ),
  );
  start.twitch.attach(backend ?? const LocalTwitchBackend());
  // TWI-045: the Twitch sign-in on all of the family's devices.
  if (start.sync.opened case final CoreDeviceSync family when backend != null) {
    twitchAuthSync.value = await openStep(
      'twitch.family',
      () => CoreTwitchAuthSyncService.open(
        library: library.core,
        twitch: backend.coreTwitch,
        events: family.events,
      ),
    );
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
    backend?.chaptersConfig = config;
    services.twitch.applyNativeConfig(allowed: source != null, killed: killed);
  }
  // TWI-014: the player lab (manual checks) stands in for usher; full
  // builds with the dart-define only. Debug and profile builds only,
  // loopback only (`twitchLabOrigin`).
  if (AppFlavor.twitchNative && lab != null) {
    out.native = LabTwitchNativeSource(lab);
    services.twitch.applyNativeConfig(allowed: true, killed: false);
  }
  // TWI-017: VOD downloads, full builds only, while the signed remote
  // config allows them (`twitch.archive`) and someone is signed in.
  if (!AppFlavor.twitchArchive || backend == null) return;
  final queue = await openStep(
    'twitch.downloads',
    () => _twitchDownloads(backend, library, dir),
  );
  if (queue == null) return;
  // TWI-019: recordings, rules, saved files on the same queue; rule changes
  // carry the library's parent token (ADR-0097).
  final archive = CoreTwitchArchive(
    queue.coreQueue,
    parentToken: () => library.parentToken,
  );
  start.followLive = archive.followLive;
  services.join(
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
  final backend = await openStep(
    'offline',
    () async => CoreOfflineBackend.open(
      library: library.core,
      folder: await offlineFolder(dir),
    ),
  );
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
  );
  OfflineController? offline;
  if (backend != null) {
    offline = OfflineController(backend);
    watchNetwork(offline);
  }
  start.services.join(
    (s) => s
      ..offline = offline
      ..updates = updates,
  );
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
