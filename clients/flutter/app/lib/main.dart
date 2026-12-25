// SPDX-License-Identifier: MPL-2.0

import 'dart:async';
import 'dart:io' show Platform;
import 'dart:ui' show AppExitResponse;

import 'package:material_ui/material_ui.dart';
import 'package:pa_core/pa_core.dart' as core;
import 'package:pa_design/pa_design.dart'
    show
        PaCrescentShader,
        PaLiquidGlass,
        PaPerformanceProfile,
        PaRoomShader,
        PaSpectral;
import 'package:pa_haptics/pa_haptics.dart';
import 'package:pa_platform_secrets/pa_platform_secrets.dart';
import 'package:pa_ui_sounds/pa_ui_sounds.dart';
import 'package:path_provider/path_provider.dart';

import 'app.dart';
import 'branding.dart';
import 'build_info.dart';
import 'config.dart';
import 'diagnostics/core_diagnostics.dart';
import 'diagnostics/diagnostics.dart';
import 'diagnostics/install_count.dart';
import 'features/music/scrobbling.dart';
import 'features/updates/update_setup.dart';
import 'fakes/fake_device_sync.dart';
import 'fakes/fake_library.dart';
import 'fakes/fake_offline.dart';
import 'fakes/fake_personal_media.dart';
import 'fakes/fake_review_inbox.dart';
import 'fakes/fake_source_manager.dart';
import 'fakes/fake_twitch.dart';
import 'fakes/fake_twitch_history.dart';
import 'flavor.dart';
import 'integration/library.dart';
import 'integration/player.dart';
import 'l10n/l10n.dart';
import 'licenses.dart';
import 'network/network_setup.dart';
import 'offline/background_downloads.dart';
import 'offline/network_watch.dart';
import 'offline/offline_downloads.dart';
import 'os_update/os_update_controller.dart';
import 'platform/mac_accessibility.dart';
import 'platform/mac_field_names.dart';
import 'platform/app_links.dart';
import 'platform/carplay.dart';
import 'platform/notice_agent.dart';
import 'platform/form_factor.dart';
import 'platform/libmpv_check.dart';
import 'platform/linux_file_dialogs.dart';
import 'platform/performance_profile.dart';
import 'platform/reduce_motion.dart';
import 'plus/plus_availability.dart';
import 'plus/plus_store.dart';
import 'screens/library_open_error.dart';
import 'screens/twitch/twitch_embed_screen.dart';
import 'screens/twitch/twitch_multiview_screen.dart';
import 'screens/twitch/twitch_player_screen.dart';
import 'services/app_services.dart';
import 'services/image_cache_control.dart';
import 'services/library_auto_check.dart';
import 'services/preferences.dart';
import 'services/secret_storage.dart';
import 'services/secure_store.dart';
import 'services/startup_probe.dart';
import 'start/start_screen.dart';
import 'sources/availability.dart';
import 'sources/core_discovery.dart';
import 'sources/server_notice.dart' show ServerNoticeSeen;
import 'sources/core_source_manager.dart';
import 'sources/discovery.dart';
import 'sources/jellyfin_link.dart';
import 'sources/core_server_admin.dart';
import 'sources/core_server_family.dart';
import 'sources/server_family.dart';
import 'sources/kinolune_link.dart';
import 'sources/remote_access.dart';
import 'sources/server_admin.dart';
import 'sources/cloud_link.dart';
import 'sources/nextcloud_link.dart';
import 'sources/plex_link.dart';
import 'sources/subsonic_link.dart';
import 'sources/source_manager.dart';
import 'sync/device_info.dart';
import 'sync/device_sync.dart';
import 'sync/family_notice.dart';
import 'sync/remote_input_platform.dart';
import 'sync/sync_pace.dart';
import 'trakt/trakt_link.dart';
import 'screens/twitch/channel/channel_links.dart' show channelPanelsLoader;
import 'trailers/trailer_platform.dart' show registerDesktopTrailerEmbed;
import 'trailers/trailer_preparer.dart';
import 'twitch/core_channel_panels.dart';
import 'twitch/core_chat_replay.dart';
import 'twitch/core_live_source.dart';
import 'twitch/core_twitch_backend.dart';
import 'twitch/core_twitch_native.dart';
import 'twitch/live_notifications.dart';
import 'twitch/live_notifications_platform.dart';
import 'twitch/remote_config_refresh.dart';
import 'twitch/twitch_archive.dart';
import 'twitch/twitch_auth_sync.dart';
import 'twitch/twitch_backend.dart';
import 'twitch/twitch_clip_native.dart';
import 'twitch/twitch_downloads.dart';
import 'twitch/twitch_history.dart';
import 'twitch/twitch_native.dart';
import 'twitch/twitch_service.dart';
import 'twitch/webkit_codecs.dart';
import 'widgets/artwork_image.dart';
import 'widgets/error_boundary.dart';
import 'widgets/kinolune_plus.dart';
import 'account/account_controller.dart' show sharedAccountController;
import 'sync/cloud_sync_controller.dart' show watchCloudSync;
import 'notices/platform_push.dart';
import 'notices/push_relay.dart';
import 'sources/plus_relay.dart';
import 'platform/folder_access.dart';

/// The engine of every player instead of libmpv, for the end-to-end test
/// (integration_test/journey_test.dart, QA-004); set before [main].
@visibleForTesting
PlayerEngineFactory? debugPlayerEngineFactory;

Future<void> main(List<String> args) async {
  KinoluneBinding.ensureInitialized();
  // BUG-294: a file window on a Linux without a desktop portal.
  LinuxFileDialogs.install();
  StartScreen.arm(); // DSN-058: the mark, only if the start takes long.
  // BUG-211: VoiceOver and «Reduce motion» of a Mac.
  unawaited(MacAccessibility.startOnMac());
  // BUG-210: names and errors of text fields for VoiceOver.
  MacFieldNames.startOnMac();
  // UI-022: `kinolune://` links and files of the command line (desktop).
  LaunchLinks.initial = args;
  try {
    ensurePaPlayerInitialized();
  } on Exception catch (e) {
    // BUG-094: a build without libmpv (iOS without Mpv.framework) still
    // opens the library; PlayerScreen says playback is unavailable and
    // goes back (paPlayerAvailable) instead of the red error screen.
    debugPrint('Player unavailable: $e');
  }
  // PLAY-APL-014: whether this build has our own Apple engine.
  unawaited(AppleEngine.probe());
  registerAppLicenses();
  // BUG-026: a screen that fails to build inside an ErrorBoundary shows an
  // error with «Повторить» / «Назад», not a gray window.
  installErrorBoundaries();

  final formFactor = await detectFormFactor();
  // DSN-012: Fire TV and weak TV boxes get the liquid glass without blur.
  final performance = await detectPerformanceProfile();
  // DSN-050: the liquid glass lens; without it (Skia, an old GPU) PaGlass
  // keeps the frosted recipe. Loaded before the first frame so the glass
  // does not change under the eye.
  if (performance == PaPerformanceProfile.full) await PaLiquidGlass.preload();
  // DSN-053: the ring of light is a small picture without blur, for all.
  await PaSpectral.preload();
  await PaRoomShader.preload();
  // DSN-054: the glass moon of the first run. Nothing waits for it: the
  // light comes up on the moon after the first frame.
  unawaited(PaCrescentShader.preload());
  // UI-062: haptic feedback only on phones; TVs and desktops play nothing.
  Haptics.instance.supported = formFactor == FormFactor.phone;
  // PLAY-023: a film's bass in the hand; on by itself on the iPhone only.
  FilmHaptics.instance.onByDefault = Platform.isIOS;
  unawaited(FilmHaptics.instance.detect());
  // UI-065: soft interface sounds, on by default on TV only (Android plays
  // them; elsewhere the backend is silent); never over a video.
  UiSounds.instance
    ..onByDefault = formFactor == FormFactor.tv
    ..quiet = (() => PlayerScreen.anyOpen.value)
    ..supported = true;
  final dir = await getApplicationSupportDirectory();
  // CORE-008: opt-in logs and crash reports (nothing is written without it).
  if (!AppConfig.demo) await startDiagnostics(dir.path);
  final Library library;
  SourceManager? sourceManager;
  JellyfinLink? jellyfin;
  PlexLink? plex;
  NextcloudLink? nextcloud;
  SubsonicLink? subsonic;
  KinoluneLink? kinolune;
  RemoteAccessLink? remoteAccess;
  ServerSetupLink? serverSetup;
  ServerFamily? serverFamily;
  TraktLink? trakt;
  CloudLink? cloud;
  DeviceSync sync = const NoDeviceSync();
  AvailabilityService? availability;
  SourceDiscovery discovery = const NoSourceDiscovery();
  var rescan = false;
  var v0SourceIds = const <String, String>{};
  var movedFolders = const <String, String>{};
  var buildInfo = const BuildInfo();
  ImageCacheControl? imageCache;
  TwitchBackend? twitchBackend;
  var twitchNative = false;
  var twitchNativeKilled = false;
  TwitchDownloads? twitchDownloads;
  CoreTwitchArchive? twitchArchive;
  OfflineController? offline;
  var secretStorage = const SecretStorageInfo.unknown();
  TwitchNativeSource? twitchNativeSource;
  // TWI-016: the VOD chat replay of the native player (full builds).
  TwitchReplayFactory? twitchReplay;
  // BUG-030: the remote config the Twitch route reads, refreshed after start.
  core.CoreRemoteConfig? twitchConfig;
  if (AppConfig.demo) {
    library = FakeLibrary.demo(openFilms: true);
    sourceManager = FakeSourceManager(library);
    sync = FakeDeviceSync.demo();
    imageCache = demoImageCache();
    twitchBackend = FakeTwitchBackend.demo(now: DateTime.now());
    offline = OfflineController(FakeOfflineBackend.demo());
  } else {
    // Rust core by default (UI-024); the v0 database is imported on the first
    // start and kept as kinolune.db.v0.bak. v0 is the fallback.
    // BUG-078: never an empty library in place of the user's one.
    // BUG-216: before anything reads the folders outside the app.
    movedFolders = await FolderAccess.instance.restore();
    final opened = await _openLibrary(dir.path, formFactor);
    library = opened.library;
    rescan = opened.importedV0;
    v0SourceIds = opened.v0SourceIds;
    if (opened.fallbackReason != null) {
      debugPrint('Library on the v0 fallback: ${opened.fallbackReason}');
    }
    if (opened.onRustCore) {
      _checkCoreFlavor();
      buildInfo = _coreBuildInfo();
    }
    // CORE-015: on Android the core keeps passwords and tokens in the
    // Keystore through this callback; desktop uses the OS keychain or, when
    // it does not work, an encrypted file (CORE-007). Before
    // CoreSources.open, which takes the store opened here.
    if (opened.onRustCore) secretStorage = await _openCoreSecrets(dir.path);
    // LIB-018: the core scans and streams SMB and WebDAV sources itself,
    // with the passwords of the store opened above.
    final lib = library;
    if (lib is RustLibrary) await lib.connectSources(dir.path);
    if (lib is RustLibrary) _checkpointOnLeave(lib);
    // Posters and backdrops through the core's disk cache (LIB-013); without
    // the core they load straight from the network.
    try {
      final cache = await getApplicationCacheDirectory();
      final artwork = await RustArtworkCache.open('${cache.path}/artwork');
      appArtworkCache = artwork;
      imageCache = RustImageCacheControl(artwork);
    } catch (e) {
      debugPrint('Artwork cache unavailable: $e');
    }
    // UI-005: the Rust source manager over the same database. Without it
    // (v0 fallback, or the secret store cannot open) the Sources screen
    // runs reduced: local folders only.
    if (opened.onRustCore) {
      try {
        sourceManager = await CoreSourceManager.open(
          dbPath: '${dir.path}/$coreDbFileName',
          dataDir: dir.path,
        );
      } catch (e) {
        debugPrint('Source manager unavailable: $e');
      }
      // NET-014: Jellyfin sign-in, playback method and reports.
      try {
        jellyfin = await CoreJellyfinLink.open(
          library: (library as RustLibrary).core,
          dataDir: dir.path,
        );
      } catch (e) {
        debugPrint('Jellyfin unavailable: $e');
      }
      // NET-012: Plex sign-in with a code at plex.tv/link.
      try {
        plex = await CorePlexLink.open(
          library: (library as RustLibrary).core,
          dataDir: dir.path,
        );
      } catch (e) {
        debugPrint('Plex unavailable: $e');
      }
      // NET-025: Nextcloud sign-in in the browser.
      try {
        nextcloud = await CoreNextcloudLink.open(
          library: (library as RustLibrary).core,
          dataDir: dir.path,
        );
      } catch (e) {
        debugPrint('Nextcloud unavailable: $e');
      }
      // SRV-006: the own Kinolune server.
      try {
        final own = await CoreKinoluneLink.open(
          dbPath: '${dir.path}/$coreDbFileName',
          dataDir: dir.path,
        );
        kinolune = own;
        // SRV-013: the own server outside the home; the way is chosen
        // again when the device changes networks.
        remoteAccess = CoreRemoteAccessLink(own.core);
        if (library case final LibraryRemoteAccess remote) {
          listenConnectivity(
            (_) => unawaited(
              remote.networkChanged().catchError(
                (Object e) => debugPrint('Network change not handled: $e'),
              ),
            ),
            what: 'remote access',
          );
        }
        // SRV-021: setting the own server up from the app.
        serverSetup = const CoreServerSetupLink();
        // SRV-025: one library of all the user's servers, read again
        // every minute (a server that comes back shows up by itself).
        final cache = await getApplicationCacheDirectory();
        serverFamily = ServerFamily(
          CoreServerFamilyLink(
            own.core,
            library as RustLibrary,
            posterDir: '${cache.path}/server-posters',
          ),
        )..startAutoRefresh();
      } catch (e) {
        debugPrint('Kinolune server client unavailable: $e');
      }
      // NET-016: Subsonic server checks and scrobbles.
      try {
        subsonic = await CoreSubsonicLink.open(
          library: (library as RustLibrary).core,
          dataDir: dir.path,
        );
      } catch (e) {
        debugPrint('Subsonic unavailable: $e');
      }
      // SYNC-011: Trakt sign-in, scrobbles, history, watchlist, ratings.
      try {
        trakt = await CoreTraktLink.open(
          library: (library as RustLibrary).core,
          dataDir: dir.path,
        );
      } catch (e) {
        debugPrint('Trakt unavailable: $e');
      }
      // NET-017: cloud storages (MEGA, Google Drive, OneDrive, Dropbox).
      try {
        cloud = await CoreCloudLink.open(
          library: (library as RustLibrary).core,
          dataDir: dir.path,
        );
      } catch (e) {
        debugPrint('Cloud storages unavailable: $e');
      }
      // UI-019: pairing and LAN sync over the same database.
      try {
        sync = await CoreDeviceSync.open(
          library: (library as RustLibrary).core,
          dataDir: '${dir.path}/sync',
          deviceName: await syncDeviceName(formFactor),
          deviceClass: switch (formFactor) {
            FormFactor.tv => CoreDeviceClass.tv,
            FormFactor.phone => CoreDeviceClass.mobile,
            FormFactor.desktop => CoreDeviceClass.desktop,
          },
        );
        await holdMulticastLock(true);
      } catch (e) {
        debugPrint('Device sync unavailable: $e');
      }
      // NET-024: one availability monitor for every source, the devices
      // of the family and the sync folder (the indicator is UI-053).
      try {
        final monitor = await CoreAvailabilityService.open(
          dbPath: '${dir.path}/$coreDbFileName',
          dataDir: dir.path,
          mobile: formFactor == FormFactor.phone,
        );
        if (sync case final CoreDeviceSync core) monitor.attachSync(core.core);
        availability = monitor;
      } catch (e) {
        debugPrint('Availability monitor unavailable: $e');
      }
      // TWI-013: the Streams section over the same database (favourites,
      // cache, progress); Helix only with a client id.
      try {
        twitchBackend = await CoreTwitchBackend.open(
          dbPath: '${dir.path}/$coreDbFileName',
          dataDir: dir.path,
          clientId: AppConfig.twitchClientId.isEmpty
              ? null
              : AppConfig.twitchClientId,
        );
      } catch (e) {
        debugPrint('Twitch section on local favourites only: $e');
      }
      // TWI-045: the Twitch sign-in on all of the family's devices.
      if ((twitchBackend, sync, library) case (
        final CoreTwitchBackend backend,
        final CoreDeviceSync family,
        final RustLibrary rust,
      )) {
        try {
          twitchAuthSync.value = await CoreTwitchAuthSyncService.open(
            library: rust.core,
            twitch: backend.coreTwitch,
            events: family.events,
          );
        } catch (e) {
          debugPrint('Twitch sign-in stays on this device: $e');
        }
      }
      // TWI-004: native Twitch playback only in full builds and only while
      // the signed remote config allows it (the player: TWI-014).
      if (AppFlavor.twitchNative &&
          twitchLabOrigin(AppConfig.twitchLab) == null) {
        final (source, killed, config) = _twitchNativeSource(
          dir.path,
          (await runningVersion()).text,
        );
        twitchNativeSource = source;
        if (config != null) twitchReplay = coreTwitchReplay(config);
        // TWI-037: «О канале» panels from GQL when the config allows.
        if (config != null) {
          channelPanelsLoader = coreChannelPanelsLoader(config);
        }
        twitchConfig = config;
        // TWI-042: VOD chapters from GQL when the config allows.
        if (twitchBackend case final CoreTwitchBackend backend) {
          backend.chaptersConfig = config;
        }
        twitchNative = source != null;
        twitchNativeKilled = killed;
      }
      // TWI-017: VOD downloads, full builds only, while the signed remote
      // config allows them (`twitch.archive`) and someone is signed in.
      if (AppFlavor.twitchArchive) {
        if ((twitchBackend, library) case (
          final CoreTwitchBackend backend,
          final RustLibrary rust,
        )) {
          final queue = await _twitchDownloads(backend, rust, dir.path);
          twitchDownloads = queue;
          // TWI-019: recordings, rules, saved files on the same queue; rule
          // changes carry the library's parent token (ADR-0097).
          if (queue != null) {
            twitchArchive = CoreTwitchArchive(
              queue.coreQueue,
              parentToken: () => rust.parentToken,
            );
          }
        }
      }
      // NET-019: offline copies of network items, on the job queue of
      // the library database.
      if (library case final RustLibrary rust) {
        final backend = await CoreOfflineBackend.open(
          library: rust.core,
          folder: await offlineFolder(dir.path),
        );
        if (backend != null) {
          offline = OfflineController(backend);
          watchNetwork(offline);
        }
      }
      // NET-020: shares and servers on the LAN for the add-source flow
      // (mDNS through the core; browses only while that flow is open).
      if (sourceManager != null) {
        try {
          discovery = await CoreSourceDiscovery.open();
        } catch (e) {
          debugPrint('LAN discovery unavailable: $e');
        }
      }
    }
  }
  // TWI-014: the player lab (manual checks) stands in for usher; full
  // builds with the dart-define only.
  // Debug and profile builds only, loopback only (`twitchLabOrigin`).
  final lab = twitchLabOrigin(AppConfig.twitchLab);
  if (AppFlavor.twitchNative && lab != null) {
    try {
      await RustLibrary.ensureInitialized();
      twitchNativeSource = LabTwitchNativeSource(lab);
      twitchNative = true;
    } catch (e) {
      debugPrint('Twitch player lab unavailable: $e');
    }
  }
  // TWI-009: "X is live" — the core's watcher for the signed-in account
  // (EventSub + polling), or its made-up Twitch in demo mode.
  late final AppServices services;
  final pluginNotifier = PluginLiveNotifier(
    l10n: () => lookupAppLocalizations(
      services.locale.value ?? services.systemLocale(),
    ),
  );
  final preferences = FilePreferences('${dir.path}/preferences.json');
  LiveEventSource? Function(TwitchService)? liveSources;
  if (AppConfig.demo) {
    try {
      await RustLibrary.ensureInitialized();
      liveSources = (_) => CoreLiveSource.demo();
    } catch (e) {
      debugPrint('Demo live notifications unavailable: $e');
    }
  } else {
    liveSources = (twitch) => switch (twitch.backend) {
      // TWI-019: AutoRecord follows the monitor's `stream.online` in the
      // core (full builds with the archive queue open).
      final CoreTwitchBackend b => b.liveSource(
        onMonitor: twitchArchive?.followLive,
      ),
      _ => null,
    };
  }
  services = AppServices(
    library: library,
    playerEngineFactory: debugPlayerEngineFactory,
    secureStore: platformSecureStore(),
    v0SourceIds: v0SourceIds,
    movedFolders: movedFolders,
    preferences: preferences,
    sourceManager: sourceManager,
    jellyfin: jellyfin,
    plex: plex,
    nextcloud: nextcloud,
    subsonic: subsonic,
    kinolune: kinolune,
    remoteAccess: remoteAccess,
    serverSetup: serverSetup,
    serverFamily: serverFamily,
    // SRV-023: «Найден новый сервер» with the app closed (desktop agent on
    // Linux, LAN check on Android); not for demo data.
    serverNotices: serverSetup == null || AppConfig.demo
        ? null
        : ServerNotices(
            seen: ServerNoticeSeen.inDir(dir.path),
            preferences: preferences,
            background: noticeBackgroundFor(dir.path),
            askPermission:
                Platform.isAndroid &&
                    formFactor != FormFactor.tv &&
                    AppConfig.askNotifications
                ? requestNotificationPermission
                : null,
          ),
    trakt: trakt,
    cloud: cloud,
    discovery: discovery,
    sync: sync,
    availability: availability,
    buildInfo: buildInfo,
    imageCache: imageCache,
    twitchBackend: twitchBackend,
    twitchNativeAllowed: twitchNative,
    twitchNativeKilled: twitchNativeKilled,
    twitchDownloads: twitchDownloads,
    twitchArchive: twitchArchive,
    // TWI-053: the history of the chat, over the same library.
    twitchHistory: AppConfig.demo
        ? FakeTwitchHistory.demo(now: DateTime.now())
        : library is RustLibrary
        ? CoreTwitchHistory(
            library.core,
            smallDevice: formFactor != FormFactor.desktop,
          )
        : null,
    offline: offline,
    secretStorage: secretStorage,
    // PKG-018: full builds only; the daily check starts in the background.
    updates: AppConfig.demo
        ? null
        : await openUpdates(
            dataDir: dir.path,
            cacheDir: (await getApplicationCacheDirectory()).path,
            preferences: preferences,
            onRustCore: buildInfo.coreVersion != null,
            // PKG-024: a TV never restarts by itself.
            tv: formFactor == FormFactor.tv,
          ),
    // SUB-030: only in builds with our backend.
    installCount: AppConfig.demo
        ? null
        : InstallCount.open(
            backendUrl: AppConfig.accountBackendUrl,
            preferences: preferences,
            formFactor: formFactor,
            version: kBuildVersion,
            tablet: _isTablet(),
          ),
    // UI-025: the demo's personal libraries (PIN 2468).
    personal: AppConfig.demo ? FakePersonalMedia.demo() : null,
    // META-016: the demo's review inbox.
    reviewInbox: AppConfig.demo ? FakeReviewInbox.demo() : null,
    liveSources: liveSources,
    // MUS-015: Last.fm / ListenBrainz scrobbling, queues in the data folder.
    scrobbleBackend: AppConfig.demo || buildInfo.coreVersion == null
        ? null
        : CoreScrobbleBackend.open('${dir.path}/scrobble'),
    // DIST-032: Wi-Fi and network from Home, Linux with NetworkManager only.
    network: openNetwork(demo: AppConfig.demo),
    // DIST-036: Kinolune OS updates from the device's own screen.
    osUpdates: openOsUpdates(demo: AppConfig.demo),
    liveNotifier: pluginNotifier,
    // UI-027: "Type from your phone" while a phone app is in the background.
    remoteInputNotifier: platformRemoteInputNotifier(
      () => lookupAppLocalizations(
        services.locale.value ?? services.systemLocale(),
      ),
    ),
  );
  // Phones poll at the battery interval; desktops and TVs are on mains.
  services.liveNotifications.setPower(
    formFactor == FormFactor.phone ? LivePower.battery : LivePower.plugged,
  );
  // BUG-259: started in the background on a locked iPhone, the app has no
  // secrets until it comes to the front. Before `init`, which reads them.
  AppLifecycleListener(onResume: () => unawaited(services.readMissedSecrets()));
  await services.init();
  unawaited(
    collectAndroidExitReasons(Diagnostics.instance, services.preferences),
  );
  _watchLiveNotifications(services);
  // EXT-003: the buttons of notifications and the tap that started the app;
  // the permission is not asked for here.
  if (Platform.isIOS) unawaited(pluginNotifier.setUp());
  unawaited(services.serverNotices?.start());
  // BUG-072: «Найдено ваше устройство» while the app runs, not with demo
  // data. A TV only shares the marks of its sources: the banner on Home is
  // enough there.
  if (!AppConfig.demo) {
    FamilyNotices(
      sync: services.sync,
      preferences: services.preferences,
      sourceAddresses: () => networkSourceAddresses(services.sourceManager),
      shown: services.serverNotices?.seen,
      inFront: () =>
          formFactor == FormFactor.tv ||
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed,
      show: (notice) {
        final l = lookupAppLocalizations(
          services.locale.value ?? services.systemLocale(),
        );
        return pluginNotifier.showAppNotice(
          id: kFamilyNoticeId,
          title: l.familyNoticeTitle(notice.device),
          body: notice.sameSource
              ? l.familyNoticeBodySameSource
              : l.familyNoticeBody,
          payload: kFamilyNoticeLink,
          channelId: kFamilyNoticeChannelId,
          channelName: l.familyNoticeChannel,
        );
      },
    ).start();
  }
  // LIB-024: sources are checked when the app comes back and when the
  // network returns; no manual rescan.
  if (!AppConfig.demo) LibraryAutoCheck.attach(services.checkLibraryNow);
  // SUB-030: one anonymous count a day, after the notice on Home.
  unawaited(services.installCount?.start() ?? Future.value());
  // SYNC-014: folder sync looks often in front, rarely in the background.
  if (!AppConfig.demo) watchSyncPace(services.sync);
  // SUB-012: cloud sync rounds (only with an account backend).
  if (!AppConfig.demo && AppConfig.accountBackendUrl.isNotEmpty) {
    final account = sharedAccountController(services.secureStore);
    watchCloudSync(services.sync, account);
    // SUB-011: our relay lets in this device and the own servers on it.
    if (remoteAccess case final CoreRemoteAccessLink link) {
      watchPlusRelay(link, account, availability: services.availability);
    }
    // SUB-013: this device's push address goes to the backend; pushes
    // received while closed are opened and shown here (never re-pushed).
    if (PlatformPushTokens.supported) {
      final tokens = PlatformPushTokens();
      final registrar = PushRegistrar(
        tokens,
        inbox: PushInbox(services.localNotifier, open: services.sync.openPush),
        register: (a) async {
          await account.restored();
          if (account.account == null) return;
          await account.pushTarget(a.platform, a.token);
        },
      )..start();
      final watch = PushAccountWatch(
        account,
        accountId: () => account.account?.id,
        deviceId: () => account.deviceId,
        start: () => unawaited(tokens.start()),
      );
      unawaited(account.restored().then((_) => watch.check()));
      account.beforeSignOut = () async {
        for (final a in [...registrar.known]) {
          // One the backend refuses does not keep the others there.
          try {
            await account.pushTarget(a.platform, a.token, remove: true);
          } catch (e) {
            debugPrint('Push address not taken back: $e');
          }
        }
      };
      AppLifecycleListener(onResume: () => unawaited(tokens.takePending()));
    }
  }
  // NET-019 (ADR-0072): downloads go on in the background on Android (a
  // dataSync foreground service, WorkManager kicks) and, NET-022 (ADR-0261),
  // on iOS (background tasks of the system); not for demo data.
  if ((Platform.isAndroid || Platform.isIOS) &&
      !AppConfig.demo &&
      offline != null) {
    unawaited(
      BackgroundDownloads(offline, preferences: services.preferences).start(),
    );
  }
  // MUS-014: music in the car; iOS may have started the app for it alone.
  if (Platform.isIOS) {
    unawaited((CarPlay.current = CarPlay(services)).start());
  }
  // TWI-014: the native player; `decideTwitchRoute` still picks it only in
  // a full build whose config allows it.
  if (twitchNativeSource != null) {
    registerTwitchNativePlayer(
      services.twitch,
      twitchNativeSource,
      replay: twitchReplay,
    );
    // TWI-022: the multiview's native tiles use the same source.
    registerTwitchMultiview(services.twitch, twitchNativeSource);
    // BUG-065: clips play natively too (the core source resolves them).
    final Object clips = twitchNativeSource;
    if (clips is TwitchClipSource) services.twitch.clipSource = clips;
  }
  // BUG-030: the signed config is checked soon after start (not on the
  // first-frame path) and then periodically; a newer one changes the
  // Twitch route without a restart.
  // SUB-035: Kinolune+ is on sale only while the signed config's
  // `plus.enabled` is on; builds without a backend never read it.
  core.CoreRemoteConfig? plusConfig;
  if (plusAvailability.active && !AppConfig.demo) {
    plusConfig = twitchConfig ?? await _openRemoteConfig(dir.path);
    if (plusConfig != null) _applyPlusConfig(plusConfig);
  }
  if (twitchConfig != null) {
    _refreshRemoteConfig(
      twitchConfig,
      services.twitch,
      twitchReplay,
      plus: plusConfig != null,
    );
  } else if (plusConfig != null) {
    final config = plusConfig;
    RemoteConfigRefresher(
      check: () async =>
          await config.refreshIfDue() == core.RemoteConfigRefresh.updated,
      onUpdated: () => _applyPlusConfig(config),
    ).start();
  }
  if (AppConfig.demo) {
    await seedDemoTwitchFavorites(services.twitch);
  } else {
    // TWI-005, TWI-029: the official embed where a web view exists (the
    // demo's channels are made up: it keeps "Open on Twitch"). Windows and
    // Linux check their runtime first; startup does not wait for it.
    unawaited(registerTwitchEmbed(services.twitch));
    // UI-054: online trailers play in the same web view on Windows and
    // Linux once its runtime is found.
    unawaited(registerDesktopTrailerEmbed());
    // UI-074: pages find their trailer already picked.
    TrailerPreparer(services).start();
    // BUG-065: whether WebKitGTK can decode H.264 (a directory listing,
    // looked up once) is known before the first clip.
    warmUpWebKitCodecs();
  }
  // Music tags and network-share items of an imported v0 library come with
  // a scan.
  if (rescan) unawaited(services.scan());
  // SUB-016: Kinolune+ status from the store's billing (store builds with
  // a backend only; the SDK is not touched otherwise). SUB-035: not tied to
  // the remote flag `plus.enabled`, so stopping sales never ends a
  // subscription that was paid for.
  if (kinolunePlusActive && !AppConfig.demo) {
    unawaited(startPlusStoreSync());
  }
  // TV-005: «Режим ТВ» by the setting or `--tv`.
  await services.tvMode.load(arguments: args);
  // QA-006: cold-start timing, only with KINOLUNE_STARTUP_PROBE set.
  armStartupProbe();
  runApp(
    StartScreen.over(
      KinoluneApp(
        services: services,
        formFactor: formFactor,
        performance: performance,
        libmpvMissing: libmpvMissing(),
      ),
    ),
  );
}

/// TWI-009: polls when the app comes back; restarts the watcher after a
/// sign-in change; schedules the Android background check while
/// notifications are on and someone is signed in.
void _watchLiveNotifications(AppServices services) {
  final live = services.liveNotifications;
  AppLifecycleListener(onResume: live.resumed);
  var account = services.twitch.account?.userId;
  bool? scheduled;
  void sync() {
    final now = services.twitch.account?.userId;
    if (now != account) {
      account = now;
      unawaited(live.restart());
    }
    final on = !AppConfig.demo && live.enabled && now != null;
    if (on != scheduled) {
      scheduled = on;
      unawaited(scheduleBackgroundLiveChecks(on: on));
    }
  }

  services.twitch.addListener(sync);
  live.addListener(sync);
  sync();
}

/// CORE-013: the Dart and Rust halves must be the same flavor. A mismatch
/// is a packaging error: fatal in debug builds, logged in release builds.
/// Opens the library; while the core database is there but cannot be
/// opened ([LibraryOpenFailure], BUG-078), shows «Не удалось открыть
/// медиатеку» and tries again on «Повторить».
Future<OpenedLibrary> _openLibrary(String dir, FormFactor formFactor) async {
  for (var attempt = 1; ; attempt++) {
    try {
      return await openAppLibrary(dir, rustCore: AppConfig.rustCore);
    } on LibraryOpenFailure catch (e) {
      // Goes to the diagnostics log (CORE-008) with the cause.
      debugPrint('Library not opened: $e');
      final retry = Completer<void>();
      final rollback =
          AppConfig.rustCore && await canRestorePreMigrationCopy(dir);
      StartScreen.dismiss();
      runApp(
        LibraryOpenErrorApp(
          // A new screen each time: «Повторить» is pressable again.
          key: ValueKey(attempt),
          formFactor: formFactor,
          reason: e.cause,
          onRetry: retry.complete,
          // BUG-078 «Восстановить»: the self-healing of BUG-076 on demand.
          onRepair: AppConfig.rustCore
              ? (mode) async {
                  try {
                    final kept = await repairAppLibrary(dir, mode);
                    // The file name only: no user folders in the log.
                    final name = kept.split(RegExp(r'[/\\]')).last;
                    debugPrint(
                      'Library repaired (${mode.name}); old file kept: $name',
                    );
                  } catch (err) {
                    debugPrint('Library repair (${mode.name}) failed: $err');
                    rethrow;
                  }
                }
              : null,
          canRestorePreMigrationCopy: rollback,
        ),
      );
      await retry.future;
    }
  }
}

/// LIB-030 (1): the database's log goes into its file when the app quits
/// (desktop asks first) or leaves the screen (a phone or a TV box may end a
/// background app without a word), so an ended process leaves a whole file.
/// The listener lives as long as the app.
void _checkpointOnLeave(RustLibrary library) {
  AppLifecycleListener(
    onHide: () => unawaited(library.checkpoint()),
    onExitRequested: () async {
      await library.checkpoint();
      return AppExitResponse.exit;
    },
  );
}

void _checkCoreFlavor() {
  final problem = checkCoreFlavor(core.buildFlavor());
  if (problem == null) return;
  debugPrint('Build flavor mismatch: $problem');
  assert(false, 'Build flavor mismatch: $problem');
}

/// About (UI-016): the core's own version, flavor and capabilities.
BuildInfo _coreBuildInfo() {
  try {
    return BuildInfo(
      coreVersion: core.coreVersion(),
      coreFlavor: core.buildFlavor(),
      coreCapabilities: core.buildCapabilities(),
    );
  } catch (e) {
    debugPrint('Core build info not read: $e');
    return const BuildInfo();
  }
}

/// Opens the core's secret store: the platform store on Android and iOS
/// (UI-038), else the OS keychain with the encrypted-file fallback
/// (CORE-007). The core bounds
/// the keychain with deadlines, so a locked or silent keyring costs a few
/// seconds at most and never hangs the start.
Future<SecretStorageInfo> _openCoreSecrets(String dataDir) async {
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

/// BUG-030: checks [config] after start, on a timer and on resume; a newer
/// document re-decides the native Twitch route for the next player opened.
void _refreshRemoteConfig(
  core.CoreRemoteConfig config,
  TwitchService twitch,
  TwitchReplayFactory? replay, {
  bool plus = false,
}) {
  RemoteConfigRefresher(
    check: () async {
      final result = await config.refreshIfDue();
      if (result != core.RemoteConfigRefresh.notDue) {
        final s = config.status();
        debugPrint(
          'Remote config: ${result.name}, serial ${s.serial} '
          '(${s.source.name})',
        );
      }
      return result == core.RemoteConfigRefresh.updated;
    },
    onUpdated: () {
      if (plus) _applyPlusConfig(config);
      final killed =
          config.isKilled(feature: 'twitch.gql_playback') ||
          config.isKilled(feature: 'twitch.native_player');
      final source = CoreTwitchNativeSource.open(config);
      if (source != null) {
        registerTwitchNativePlayer(twitch, source, replay: replay);
        registerTwitchMultiview(twitch, source);
        twitch.clipSource = source;
      }
      twitch.applyNativeConfig(allowed: source != null, killed: killed);
      debugPrint('Remote config: native Twitch ${source != null}');
    },
  ).start();
}

/// SUB-035: the signed remote config for Kinolune+ alone (store builds and
/// full builds without the native Twitch route); cached or built-in copy, no
/// network. Null when it cannot be opened: Kinolune+ then stays off sale.
Future<core.CoreRemoteConfig?> _openRemoteConfig(String dataDir) async {
  try {
    return core.CoreRemoteConfig.open(
      cacheDir: '$dataDir/remote-config',
      appVersion: (await runningVersion()).text,
      platform: Platform.operatingSystem,
    );
  } catch (e) {
    debugPrint('Remote config unavailable: $e');
    return null;
  }
}

/// SUB-035: `plus.enabled` (minus kill-switches) decides whether Kinolune+
/// is on sale. Turning it off hides purchases only; entitlements stay.
void _applyPlusConfig(core.CoreRemoteConfig config) {
  final on = config.isEnabled(feature: kPlusEnabledFlag);
  plusAvailability.remoteEnabled = on;
  debugPrint('Plus ${on ? 'on sale' : 'not on sale'} (remote config)');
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

/// An iPad (SUB-030 counts it apart from an iPhone); Android tablets count
/// as Android.
bool _isTablet() {
  final view = WidgetsBinding.instance.platformDispatcher.views.firstOrNull;
  return view != null &&
      view.physicalSize.shortestSide / view.devicePixelRatio >= 600;
}
