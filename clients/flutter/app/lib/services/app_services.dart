// SPDX-License-Identifier: MPL-2.0

import 'dart:async';
import 'dart:convert';
import 'dart:io' show Directory, Platform;

import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:pa_haptics/pa_haptics.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart'
    show getApplicationCacheDirectory, getApplicationDocumentsDirectory;
import 'package:pa_player/pa_player.dart'
    show
        AppleEngine,
        AudioProfile,
        Equalizer,
        AndroidExclusiveDevice,
        LinuxExclusiveDevice,
        ReplayGainMode,
        SleepTimerController,
        SleepTimerHost,
        kSkipStepsSeconds;
import 'package:pa_ui_sounds/pa_ui_sounds.dart';

import 'package:pa_player/pa_player.dart' show PlayerLoudness;

import '../diagnostics/install_count.dart';
import '../tv_mode/entry/tv_displays.dart';
import '../tv_mode/tv_mode.dart';
import '../build_info.dart';
import '../errors/friendly_errors.dart' show errorDetailOf;
import '../features/audiobooks/audiobook_service.dart';
import '../features/music/lyrics_service.dart';
import '../features/music/music_handoff.dart';
import '../features/music/music_queue_store.dart';
import '../features/music/scrobbling.dart';
import '../features/music/smart_playlists.dart';
import '../features/twitch/chat/chat_settings.dart';
import '../features/updates/update_controller.dart';
import '../files/files_controller.dart';
import '../flavor.dart';
import '../integration/library.dart';
import '../integration/android_player.dart';
import '../integration/player.dart';
import '../l10n/l10n.dart';
import '../library/continue_hidden.dart';
import '../library/disc_film.dart';
import '../library/drive_discs.dart';
import '../library/for_you.dart';
import '../library/library_queries.dart';
import '../library/watched_episodes.dart';
import '../library/watched_titles.dart';
import '../library/live_uploads.dart';
import '../network/network_controller.dart';
import '../achievements/achievements_controller.dart';
import '../notices/in_app_notices.dart';
import '../notices/notifier.dart';
import '../offline/offline_downloads.dart';
import '../os_update/os_update_controller.dart';
import '../profiles/profile_avatar.dart' show AvatarRef, isStandardAvatar;
import '../profiles/profile_controller.dart';
import '../sources/home_memory.dart';
import '../library/out_of_reach.dart';
import '../sources/availability.dart';
import '../sources/cloud_link.dart';
import '../sources/discovery.dart';
import '../sources/jellyfin_link.dart';
import '../sources/kinolune_link.dart';
import '../sources/remote_access.dart';
import '../sources/server_family.dart';
import '../sources/server_admin.dart';
import '../sources/nextcloud_link.dart';
import '../sources/plex_link.dart';
import '../sources/subsonic_link.dart';
import '../sources/library_source_manager.dart';
import '../platform/picked_playlist.dart';
import '../sources/source_address.dart';
import '../sources/source_manager.dart';
import '../sources/source_overlap.dart';
import '../start/late_sources.dart';
import '../start/running_time.dart';
import '../start/start_trace.dart';
import '../sync/device_sync.dart';
import '../remote/remote_controller.dart';
import '../remote/remote_island.dart';
import '../remote/watch_library.dart';
import '../remote/watch_remote.dart';
import '../sync/handoff.dart';
import '../sync/ui_settings_sync.dart';
import '../trakt/trakt_link.dart';
import '../sync/remote_input.dart' show RemoteInputNotifier;
import '../twitch/history_pending.dart';
import '../twitch/live_notifications.dart';
import '../twitch/twitch_archive.dart';
import '../twitch/twitch_backend.dart';
import '../twitch/twitch_downloads.dart';
import '../twitch/twitch_history.dart';
import '../twitch/twitch_models.dart' show TwitchAccountProfile;
import '../twitch/twitch_service.dart';
import '../twitch/twitch_watch_remote.dart';
import '../platform/folder_access.dart';
import '../platform/local_path.dart' show displayLocalPath;
import '../platform/notice_agent.dart';
import '../platform/system_transparency.dart';
import '../widgets/artwork_image.dart' show mayDownloadFullSize;
import 'settings_group.dart';
import 'anime_db_asset.dart';
import 'image_cache_control.dart';
import 'local_profile.dart';
import 'own_music_engine.dart';
import 'preferences.dart';
import 'secret_storage.dart';
import 'secure_store.dart';
import '../account/account_controller.dart'
    show currentAccountController, sharedAccountController;
import '../config.dart';
import '../notices/push_relay.dart';

/// App-wide services, provided to the tree by [Services].
class AppServices extends ChangeNotifier {
  AppServices({
    required this.library,
    required this.secureStore,
    this.v0SourceIds = const {},
    Preferences? preferences,
    MusicPlayerController? music,
    this.playerEngineFactory,
    Locale Function()? systemLocale,
    SourceManager? sourceManager,
    this.jellyfin,
    this.plex,
    this.nextcloud,
    this.subsonic,
    this.kinolune,
    this.remoteAccess,
    this.serverSetup,
    this.serverNotices,
    this.serverFamily,
    this.trakt,
    this.cloud,
    this.discovery = const NoSourceDiscovery(),
    this.sync = const NoDeviceSync(),
    AvailabilityService? availability,
    this.onRemoteLibraryChange,
    LibraryQueries? queries,
    DateTime Function()? clock,
    this.buildInfo = const BuildInfo(),
    this.imageCache,
    TwitchBackend? twitchBackend,
    bool twitchNativeAllowed = false,
    bool twitchNativeKilled = false,
    this.twitchDownloads,
    this.twitchArchive,
    this.twitchHistory,
    this.offline,
    this.secretStorage = const SecretStorageInfo.unknown(),
    bool? twitchFullBuild,
    this.profileStore,
    LiveEventSource? Function(TwitchService twitch)? liveSources,
    LiveNotifier liveNotifier = const NoLiveNotifier(),
    this.remoteInputNotifier,
    this.updates,
    this.installCount,
    PersonalMedia? personal,
    ReviewInbox? reviewInbox,
    SourceFiles? files,
    this.deviceFolder,
    this.movedFolders = const {},
    bool? filesAppFolder,
    this.scrobbleBackend,
    this.network,
    this.osUpdates,
    this.liveUploadLink,
    Haptics? haptics,
    FilmHaptics? filmHaptics,
    UiSounds? uiSounds,
    Notifier? notifier,
    SystemTransparency? systemTransparency,
    UiSettingsReplica? uiSettings,
    TvMode? tvMode,
  }) : _tvModeOverride = tvMode,
       haptics = haptics ?? Haptics.instance,
       filmHaptics = filmHaptics ?? FilmHaptics.instance,
       // SYNC-021: interface settings on the profile's other devices.
       uiSettings =
           uiSettings ??
           (library is RustLibrary
               ? CoreUiSettingsReplica(library.core, sync.events)
               : const NoUiSettingsReplica()),
       systemTransparency = systemTransparency ?? SystemTransparency(),
       uiSounds = uiSounds ?? UiSounds.instance,
       _notifierOverride = notifier,
       _filesAppFolderOverride = filesAppFolder,
       personal =
           personal ??
           (library is RustLibrary ? RustPersonalMedia(library) : null),
       files =
           files ?? (library is RustLibrary ? RustSourceFiles(library) : null),
       reviewInbox =
           reviewInbox ??
           (library is RustLibrary ? RustReviewInbox(library) : null),
       preferences = preferences ?? MemoryPreferences(),
       // SRV-025: the united catalog of the user's servers joins the
       // library screens.
       queries = switch (serverFamily) {
         final family? => FamilyLibraryQueries(
           queries ?? LibraryQueries.forLibrary(library),
           family,
         ),
         null => queries ?? LibraryQueries.forLibrary(library),
       },
       clock = clock ?? DateTime.now,
       sourceManager = sourceManager ?? LibrarySourceManager(library),
       availability = availability ?? NoAvailability(),
       systemLocale = systemLocale ?? _platformLocale {
    ownMusicEngine = OwnMusicEngine(this.preferences);
    this.music =
        music ??
        MusicPlayerController(
          engineFactory: ownMusicEngine.engineFactory(playerEngineFactory),
          loudness: loudness,
        );
    loudness.addListener(_keepLoudness);
    // DSN-031: the choice or the system flag reaches the glass at once.
    reduceTransparencyMode.addListener(_applyReduceTransparency);
    this.systemTransparency.reduce.addListener(_applyReduceTransparency);
    twitch = TwitchService(
      backend: twitchBackend ?? const LocalTwitchBackend(),
      preferences: this.preferences,
      clock: this.clock,
      fullBuild: twitchFullBuild ?? AppFlavor.twitchNative,
      nativeAllowedByConfig: twitchNativeAllowed,
      nativeKilledByConfig: twitchNativeKilled,
    );
    // TWI-032: the Twitch avatar on the profile.
    twitch
      ..onSignedIn = _twitchAvatarOnSignIn
      ..onProfileFetched = _twitchAvatarFetched
      ..onSignedOut = _twitchAvatarRestore;
    liveNotifications = LiveNotificationController(
      twitch: twitch,
      preferences: this.preferences,
      notifier: liveNotifier,
      // SUB-005: the notices go through the app's notifier.
      appNotifier: () => this.notifier,
      // ADR-0097: the watcher also feeds the household's record rules, so
      // it is not tied to the profile; only its alerts are.
      sourceFor: () => liveSources?.call(twitch),
      notifyAllowed: () => _liveAllowed,
      texts: (a) => liveTexts(
        lookupAppLocalizations(locale.value ?? this.systemLocale()),
        a,
      ),
      // TWI-050: grouped notifications in the UI language.
      l10n: () => lookupAppLocalizations(locale.value ?? this.systemLocale()),
    );
    _followLinks();
  }

  /// Starts what lives on the server links, once each is there.
  void _followLinks() {
    // NET-016: what the music player plays reaches Subsonic servers.
    if (subsonic case final link?) {
      scrobbler ??= MusicScrobbler(
        player: music,
        link: link,
        quiet: () => watchesAsGuest,
      )..start();
    }
    // SYNC-011: watched marks and ratings with Trakt, now and every 6 h.
    if (trakt case final link?) traktSync ??= TraktAutoSync(link)..start();
  }

  /// UI-076: [put] sets the services that opened after the first screen
  /// (`lib/start/join_services.dart`), before [initRest].
  /// One that comes after [initRest] (`late` in join_services.dart) is set
  /// up here.
  void join(void Function(AppServices services) put) {
    put(this);
    _followLinks();
    if (joined) unawaited(_initOffline());
    notifyListeners();
  }

  /// Not null from [initFirst] on.
  Completer<void>? _joining;

  /// UI-076: every service is in its place and set up. False only between
  /// [loaded] and the end of [initRest], while the first screen shows the
  /// library on this device.
  bool get joined => _joining?.isCompleted ?? true;

  /// Waits for [joined], [atMost] this long: for an action of the user that
  /// needs a service (playing reports to a server, a downloaded copy).
  Future<void> waitJoined({Duration atMost = const Duration(seconds: 5)}) =>
      _joining?.future.timeout(atMost, onTimeout: () {}) ?? Future.value();

  /// What the servers have not been told yet, in the order it was done.
  Future<void>? _telling;

  /// UI-076: tells the servers (Jellyfin, Plex, Trakt) of something the user
  /// did and the library has kept. Before [joined] there is nobody to tell:
  /// [send] runs then and is not waited for. It must read the links itself.
  Future<void> tellServers(Future<void> Function() send) {
    if (_telling == null && joined) return send();
    final before = _telling ?? _joining!.future;
    late final Future<void> mine;
    mine = _telling = before
        .then((_) => send())
        .catchError((Object e) {
          debugPrint('Servers not told: $e');
        })
        .whenComplete(() {
          if (identical(_telling, mine)) _telling = null;
        });
    return Future.value();
  }

  /// Trakt (SYNC-011): sign-in, scrobbles, sync, watchlist; null without
  /// the Rust core.
  TraktLink? trakt;

  /// Wi-Fi and network from Home (DIST-032): NetworkManager on Linux;
  /// null elsewhere (the system settings handle it).
  final NetworkController? network;

  /// Updates of Kinolune OS from the device's own screen (DIST-036): the
  /// update agent's session socket; null off Kinolune OS.
  final OsUpdateController? osUpdates;

  /// The periodic Trakt sync; null without [trakt].
  TraktAutoSync? traktSync;

  /// Scrobbles of the music player to Subsonic servers (NET-016); null
  /// without [subsonic].
  MusicScrobbler? scrobbler;

  /// "X is live" notifications of favourites (TWI-009).
  late final LiveNotificationController liveNotifications;

  /// Twitch VOD downloads (TWI-017): full builds while the signed remote
  /// config allows them and someone is signed in; else null.
  TwitchDownloads? twitchDownloads;

  /// TWI-019 (full builds): recordings, record rules, saved files, import
  /// and storage settings; null when the queue is not open.
  TwitchArchive? twitchArchive;

  /// [twitchArchive] for the UI: recordings, saved files and record rules
  /// are never shown to a restricted (kid) profile, nor to a profile that
  /// hides the Streams section (ADR-0097). The rules keep recording in the
  /// background whatever profile is active.
  TwitchArchive? get visibleArchive =>
      profileControl.restricted || profileControl.twitchHidden
      ? null
      : twitchArchive;

  /// TWI-053: the history of the Twitch chat; null without the Rust core.
  final TwitchHistory? twitchHistory;

  /// [twitchHistory] for the UI and for recording: it belongs to the
  /// active profile, one that hides the Streams section has none.
  TwitchHistory? get visibleHistory =>
      profileControl.twitchHidden ? null : twitchHistory;

  /// Offline copies of network items (NET-019) on the Rust core; null
  /// without it.
  OfflineController? offline;

  /// In-app updates (PKG-018): full builds that install themselves; null
  /// in store builds, demo mode and Flatpak/Snap.
  UpdateController? updates;

  /// The anonymous count of installs (SUB-030); null in builds without our
  /// backend and in the demo.
  InstallCount? installCount;

  /// Personal media (UI-025): libraries of the user's own videos with
  /// locks, outside the main library; null where the library cannot keep
  /// them.
  final PersonalMedia? personal;

  /// The review inbox «На проверку» (META-016): recognitions to check or
  /// make; null where the library has none.
  final ReviewInbox? reviewInbox;

  /// Files of writable sources (UI-035): the file view, uploads, the
  /// trash; null where the library cannot write.
  final SourceFiles? files;

  /// The app's own folder on this device for «Личное» when no source can
  /// be written (UI-035); null: the app documents folder.
  final Future<String> Function()? deviceFolder;

  /// Folders iOS found at another path on this start or when the app came
  /// back ([reopenFolders]), old to new ([FolderAccess.restore]).
  Map<String, String> movedFolders;

  /// BUG-096: the app's folder in «Files» (iOS: `Documents`, with
  /// `UIFileSharingEnabled`) is the device folder, and «Личное» gets its
  /// folder there at start, so the folder shows in «Files» and what is put
  /// into it shows up in «Личное». Elsewhere the device folder is made only
  /// for an upload, as before.
  bool get filesAppFolder => _filesAppFolderOverride ?? Platform.isIOS;
  final bool? _filesAppFolderOverride;

  /// The file view's state (UI-035): uploads, personal storage, trash
  /// purge; null without [files].
  late final FilesController? filesControl = switch (files) {
    final f? => FilesController(
      files: f,
      preferences: preferences,
      sources: () => managedSources,
      personal: personal,
      createDeviceSource: _createDeviceSource,
    ),
    null => null,
  };

  /// Where live cards come from (tests and the demo pass one; the Rust
  /// core otherwise).
  final LiveUploadLink? liveUploadLink;

  /// PLAY-020: the discs in the drives of this computer and of the servers.
  late final DriveDiscs driveDiscs = DriveDiscs(
    library: library,
    preferences: preferences,
    hasDrives:
        defaultTargetPlatform == TargetPlatform.windows ||
        defaultTargetPlatform == TargetPlatform.linux ||
        defaultTargetPlatform == TargetPlatform.macOS,
    lookup: (title, year) async => [
      for (final c in await liveUploads.link.search(
        LiveUploadKind.movie,
        title,
        year,
      ))
        DiscFilm(title: c.title, year: c.year, posterUrl: c.posterUrl),
    ],
  );

  /// LIB-028: the grey cards of files on their way into the library, on
  /// every device of the family.
  late final LiveUploads liveUploads = LiveUploads(
    link:
        liveUploadLink ??
        switch (library) {
          final RustLibrary lib => CoreLiveUploadLink(lib, sync),
          _ => MemoryLiveUploadLink(),
        },
    files: filesControl,
    library: library,
    deviceName: _thisDeviceName,
    clock: clock,
  );

  String _thisDeviceName() {
    try {
      final me = sync.devices().firstOrNull?.name;
      if (me != null && me.isNotEmpty) return me;
    } catch (_) {}
    try {
      return Platform.localHostname;
    } catch (_) {
      return '';
    }
  }

  Future<int> _createDeviceSource() async {
    final dir =
        await (deviceFolder?.call() ??
            getApplicationDocumentsDirectory().then(
              // iOS: «Files» shows `Documents` as the app's folder, already
              // called Kinolune.
              (d) => filesAppFolder
                  ? d.path
                  : '${d.path}${Platform.pathSeparator}Kinolune',
            ));
    await Directory(dir).create(recursive: true);
    final draft = SourceDraft(
      type: SourceType.local,
      name: lookupAppLocalizations(locale.value ?? systemLocale())
          .filesStorageDevice,
      address: dir,
    );
    // BUG-217: the user may have added this very folder before.
    final (holder, :same) = _sourceHolding(draft);
    return int.parse((same ? holder! : await _addSource(draft)).id);
  }

  /// BUG-096: «Личное» of the active profile (made if there is none) gets
  /// its folder in the app's folder in «Files»; when another profile's
  /// «Личное» has that folder, it is `Личное (<profile>)`. Skipped when
  /// every personal library is locked.
  Future<void> linkFilesAppFolder() async {
    final files = filesControl;
    if (files == null || personal == null) return;
    try {
      final l = lookupAppLocalizations(locale.value ?? systemLocale());
      final lib = await files.defaultLibrary(l.filesPersonalName);
      if (lib == null) return;
      final owner = profile.value?.name;
      await files.linkDeviceFolder(lib, owner: owner);
      await refreshSources();
    } catch (e) {
      debugPrint('The folder in «Files» is not set up: $e');
    }
  }

  /// In-app notice banners (UI-026): the queue; lib/notices/ feeds it
  /// through [notifier].
  final InAppNotices notices = InAppNotices();

  final Notifier? _notifierOverride;

  /// The phone's "type on the TV" platform notifier (UI-027); null where
  /// phones do not run the app. Only [notifier] calls it.
  final RemoteInputNotifier? remoteInputNotifier;

  /// Every notification of the app goes through here (SUB-005): banners
  /// into [notices], system notifications through the platform notifier of
  /// [liveNotifications] and [remoteInputNotifier]. Tests pass their own.
  ///
  /// SUB-013: with an account backend in the build, a ready download also
  /// goes (sealed with the family key) to the account's other devices while
  /// Kinolune+ includes push.
  late final Notifier notifier = _notifierOverride ?? _withPush(localNotifier);

  /// The notifier of this device only: received pushes are shown through
  /// it, so they never go out again as pushes (SUB-013).
  late final Notifier localNotifier =
      _notifierOverride ??
      LocalNotifier(
        banners: notices,
        system: () => liveNotifications.notifier,
        remoteInput: () => remoteInputNotifier,
      );

  Notifier _withPush(Notifier local) {
    if (AppConfig.accountBackendUrl.isEmpty || AppConfig.demo) return local;
    final account = sharedAccountController(secureStore);
    return PushRelay(
      local,
      seal: sync.sealPush,
      allowed: () =>
          account.account != null && account.allowedFeatures.contains('push'),
      send: (sealed, collapse) async {
        await account.paidRequest(
          'push',
          method: 'POST',
          path: 'v1/push/send',
          body: utf8.encode(
            jsonEncode({'sealed': sealed, 'collapse': ?collapse}),
          ),
        );
      },
    );
  }

  /// "Wi-Fi only" of offline downloads, kept in [preferences].
  Future<void> setOfflineWifiOnly(bool on) async {
    await preferences.write(Preferences.offlineWifiOnly, on ? null : 'false');
    await offline?.setWifiOnly(on);
  }

  OfflineController? _offlineOn;

  Future<void> _initOffline() async {
    final off = offline;
    if (off == null || identical(off, _offlineOn)) return;
    _offlineOn = off;
    try {
      await off.backend.setWifiOnly(
        await preferences.read(Preferences.offlineWifiOnly) != 'false',
      );
      off.maySee = (id) async =>
          !profileControl.restricted || await library.item(id) != null;
      var seen = profileControl.active?.id;
      profileControl.addListener(() {
        final now = profileControl.active;
        // The same profile may have other limits now.
        if (now?.id == seen && !profileControl.restricted) return;
        seen = now?.id;
        unawaited(off.refresh());
      });
      await off.start();
      // UI-018: auto-cleanup is on by default (watched copies go a week
      // after watching); applied once, the user's choice stays. Only on
      // installs without downloads yet: the core does not tell "unset"
      // from an explicit "never", so existing copies keep their rule.
      if (await preferences.read(Preferences.offlineCleanupDefault) == null) {
        if (off.settings.deleteWatchedAfterDays == null &&
            off.downloads.isEmpty) {
          await off.backend.setDeleteWatched(offlineDefaultCleanupDays);
          await off.refresh();
        }
        await preferences.write(Preferences.offlineCleanupDefault, '1');
      }
      // Watched copies with "delete watched" on.
      unawaited(off.cleanup());
    } catch (e) {
      debugPrint('Offline downloads not started: $e');
    }
  }

  /// The active profile may get "X is live" notifications: not a kid
  /// profile and without parental filters (UI-015 hides Twitch for them).
  bool _liveAllowed = true;

  /// The profile record rules belong to (TWI-019): the active one, else
  /// the library's first profile.
  int get archiveProfileId => profileControl.active?.id ?? 1;

  /// Tells the live watcher which channels have an enabled record rule
  /// (TWI-019), so it runs for them even with notifications off.
  /// Applies the saved file name templates to the core (TWI-019).
  Future<void> _applyNameTemplates() async {
    final archive = twitchArchive;
    final raw = await preferences.read(Preferences.twitchNameTemplates);
    if (archive == null || raw == null) return;
    try {
      final t = jsonDecode(raw) as Map<String, dynamic>;
      final s = await archive.settings();
      await archive.setSettings(
        s.copyWith(
          folderTemplate: t['folder'] as String?,
          vodTemplate: t['vod'] as String?,
          liveTemplate: t['live'] as String?,
        ),
      );
    } catch (e) {
      debugPrint('Twitch name templates not applied: $e');
    }
  }

  /// Saves folders, quotas and templates (TWI-019); throws
  /// `TwitchTemplateError` for a bad template.
  Future<void> saveArchiveSettings(TwitchArchiveSettings s) async {
    final archive = twitchArchive;
    if (archive == null) return;
    await archive.setSettings(s);
    await preferences.write(
      Preferences.twitchNameTemplates,
      jsonEncode({
        'folder': s.folderTemplate,
        'vod': s.vodTemplate,
        'live': s.liveTemplate,
      }),
    );
  }

  Future<void> refreshRecordingChannels() async {
    final archive = twitchArchive;
    if (archive == null) return;
    try {
      // ADR-0097: every profile's rules, not the active profile's alone.
      await liveNotifications.setRecordingChannels(
        await archive.recordedChannels(),
      );
    } catch (e) {
      debugPrint('Record rules not read: $e');
    }
  }

  /// Re-reads [_liveAllowed] for the active profile (a profile switch,
  /// LIB-012). The watcher keeps running for the record rules (ADR-0097):
  /// only the alerts follow the profile.
  Future<void> refreshLiveProfile() async {
    final core = profiles;
    if (core != null) {
      try {
        final active = await core.activeProfile();
        // UI-015: no alerts where the Streams section is hidden (by
        // default every restricted profile; a parent may change it).
        _liveAllowed = profileControl.active?.id == active.id
            ? !profileControl.hidesTwitch(active)
            : !active.isKid && !active.isRestricted;
      } catch (e) {
        debugPrint('Active profile not read: $e');
      }
    }
    await liveNotifications.profileChanged();
  }

  /// The "Streams" section (Twitch, TWI-013): favourites without a login,
  /// Helix data when signed in, the Continue hook of Home.
  late final TwitchService twitch;

  final Library library;

  /// Version, flavor and capabilities for About (UI-016).
  final BuildInfo buildInfo;

  /// Where the core keeps passwords and tokens (CORE-007), for Settings →
  /// Privacy and the one-time fallback notice.
  SecretStorageInfo secretStorage;

  /// Last.fm and ListenBrainz in the core (MUS-015); null without it.
  ScrobbleBackend? scrobbleBackend;

  /// Scrobbling of the active profile's music (MUS-015), off until an
  /// account is connected.
  late final MusicScrobbleController scrobbling = MusicScrobbleController(
    backend: scrobbleBackend,
    player: music,
    secureStore: secureStore,
    profileId: _activeSyncId,
    quiet: () => watchesAsGuest,
  );

  /// The poster and backdrop cache (LIB-013) for Settings → Storage; null
  /// without the core.
  final ImageCacheControl? imageCache;

  /// Queries of the library grid (UI-008): LIB-009 on the Rust core, in
  /// memory without filters on the v0 fallback.
  final LibraryQueries queries;

  /// Current time ("new" badges); tests pin it.
  final DateTime Function() clock;

  final SecureStore secureStore;

  /// Core source id → id of the v0 source it was imported from in this
  /// start (LIB-015): the app kept SMB passwords under the v0 id.
  final Map<String, String> v0SourceIds;

  /// How loud the music and every film play (DSN-064).
  final PlayerLoudness loudness = PlayerLoudness();
  Timer? _loudnessKept;

  /// «Mute» is for now: silence is not kept for the next start.
  void _keepLoudness() {
    _loudnessKept?.cancel();
    _loudnessKept = Timer(const Duration(milliseconds: 600), () {
      final to = loudness.heard.round();
      unawaited(
        preferences.write(Preferences.loudness, to == 100 ? null : '$to'),
      );
    });
  }

  final Preferences preferences;

  /// Opens the built-in sample library (PKG-013), set by the app; null: there
  /// is none to open, or this is it.
  Future<void> Function()? openDemo;

  /// Back to the user's own library; null: this is no demo. A demo has no
  /// sources of its own to show or add to (BUG-603).
  VoidCallback? leaveDemo;
  late final MusicPlayerController music;

  /// Audiobooks and their player (MUS-018), made on first use.
  AudiobookService get audiobooks => _audiobooks ??= AudiobookService(
    library: library,
    music: music,
    preferences: preferences,
    engineFactory: playerEngineFactory,
    quiet: () => watchesAsGuest,
  );
  AudiobookService? _audiobooks;

  /// Settings and status of sources (UI-005): the Rust source manager, or
  /// the reduced v0 one ([LibrarySourceManager]).
  final SourceManager sourceManager;

  /// Jellyfin servers (NET-014): sign-in, playback method, reports,
  /// favorites and Continue Watching at the server; null without the Rust
  /// core.
  JellyfinLink? jellyfin;

  /// Plex Media Servers (NET-012): the sign-in with a code at
  /// plex.tv/link; null without the Rust core.
  PlexLink? plex;

  /// Nextcloud (NET-025): the sign-in in the browser; null without the
  /// Rust core.
  NextcloudLink? nextcloud;

  /// Subsonic music servers (NET-016): the server check of the add form
  /// and scrobbles; null without the Rust core.
  SubsonicLink? subsonic;

  /// The own Kinolune server (SRV-006): checking it and signing in; null
  /// without the Rust core.
  KinoluneLink? kinolune;

  /// Reaching the own servers outside the home (SRV-013): the switch and
  /// relay of each; null without the Rust core.
  RemoteAccessLink? remoteAccess;

  /// Where the own servers were seen at home (SRV-029).
  late final homeMemory = HomeMemory(preferences);

  /// Setting up the own server from the app (SRV-021): owner, folders,
  /// scans; null without the Rust core.
  ServerSetupLink? serverSetup;

  /// One library of all the user's own servers (SRV-025); null without
  /// the Rust core.
  final ServerFamily? serverFamily;

  /// Owner sessions of this run (SRV-021), in memory only.
  final serverSessions = ServerSessions();

  /// Servers whose «set up?» notice the user closed in this run (SRV-021).
  final dismissedServerNotices = <String>{};

  /// «Найден новый сервер» while the app is closed (SRV-023): the switch,
  /// the servers already shown, the desktop agent or the Android check;
  /// null without the Rust core.
  ServerNotices? serverNotices;

  /// Cloud storages (NET-017): MEGA and the browser sign-in of Google
  /// Drive, OneDrive and Dropbox; null without the Rust core.
  CloudLink? cloud;

  /// LAN discovery for the add flow: `CoreSourceDiscovery` on the Rust
  /// core (NET-020), off on the v0 fallback.
  final SourceDiscovery discovery;

  /// Pairing and LAN sync with the user's other devices (UI-019).
  final DeviceSync sync;

  /// Availability of every server and source (NET-024); nothing is
  /// watched without the Rust core.
  final AvailabilityService availability;

  /// Refreshes the library views when another device changed progress;
  /// default: [RustLibrary.notifyExternalChange].
  final void Function()? onRemoteLibraryChange;
  StreamSubscription<SyncEvent>? _syncSub;

  /// The playback session between devices (SYNC-003): heartbeats,
  /// takeover, "Jump to …?" and the Home banner.
  late final HandoffController handoff = HandoffController(sync);

  /// TWI-038: the Twitch stream this device plays, told to the family, and
  /// the streams other devices play (the phone's chat).
  late final TwitchWatchController twitchWatch = TwitchWatchController(
    sync,
    clock: clock,
  );

  /// UI-050: what plays on the other devices of this profile and the
  /// commands to them (the phone as a remote).
  late final RemoteController remote = RemoteController(sync, clock: clock);

  /// The same remote in the Dynamic Island and on the Lock Screen.
  late final RemoteIsland remoteIsland = RemoteIsland(
    remote,
    // The panel of a Mac is on the user's own desktop, not a lock screen.
    mayShowTitle: () =>
        defaultTargetPlatform != TargetPlatform.iOS ||
        profileControl.mayLeaveApp,
    privacy: profileControl,
  );

  /// EXT-002: the same remote on an Apple Watch.
  late final WatchRemote watchRemote = WatchRemote(
    remote,
    mayShowTitle: () => profileControl.mayLeaveApp,
    privacy: profileControl,
  );

  /// UI-051: the remote outside the window of a Mac.
  final ValueNotifier<bool> remotePanel = ValueNotifier(true);

  Future<void> setRemotePanel(bool value) async {
    remoteIsland.enabled = remotePanel.value = value;
    await preferences.write(Preferences.remotePanel, value ? null : 'false');
  }

  /// DSN-078: unfinished films on the panel of Kinolune OS Desktop.
  final ValueNotifier<bool> desktopPanel = ValueNotifier(true);

  Future<void> setDesktopPanel(bool value) async {
    desktopPanel.value = value;
    await preferences.write(Preferences.desktopPanel, value ? null : 'false');
  }

  /// UI-050: other devices may control the player here.
  final ValueNotifier<bool> remoteAllowed = ValueNotifier(true);

  Future<void> setRemoteAllowed(bool value) async {
    remoteAllowed.value = value;
    // This device's own choice: not a setting of the profile.
    await preferences.write(Preferences.remoteAllowed, value ? null : 'false');
  }

  /// What other devices play now (`pb.update` / `pb.takeover`) as raw
  /// events; [handoff] keeps the state.
  Stream<SyncEvent> get playbackElsewhere => sync.events.where(
    (e) => e.kind == SyncEventKind.playback || e.kind == SyncEventKind.takeover,
  );

  /// UI language chosen in Settings; null = follow the system locale.
  final ValueNotifier<Locale?> locale = ValueNotifier(null);

  /// The system UI language, for [locale] == null (tests override it).
  final Locale Function() systemLocale;

  /// The first preferred system language the app has strings for (as the
  /// framework resolves it), else English.
  static Locale _platformLocale() {
    final supported = {
      for (final l in AppLocalizations.supportedLocales) l.languageCode,
    };
    for (final l in WidgetsBinding.instance.platformDispatcher.locales) {
      if (supported.contains(l.languageCode)) return l;
    }
    return const Locale('en');
  }

  /// Subtitle style (PLAY-007): the system caption style by default.
  final ValueNotifier<SubtitleSettings> subtitleSettings = ValueNotifier(
    const SubtitleSettings(),
  );

  /// Languages the user reads subtitles in, best first: the UI language.
  /// The player puts the system caption language before them. Also the
  /// "Auto" audio language (PLAY-004).
  List<String> get subtitleLanguages => [
    (locale.value ?? systemLocale()).languageCode,
  ];

  /// What the player picks by itself for the active profile (PLAY-004):
  /// audio and subtitle languages (Auto, Original, a list), when subtitles
  /// come on, SDH. Auto everywhere by default.
  final ValueNotifier<TrackPolicy> trackPolicy = ValueNotifier(TrackPolicy());

  /// Sound processing of the active profile (PLAY-004): stereo downmix,
  /// normalization, LFE, Volume Boost. Nothing by default.
  final ValueNotifier<AudioProcessing> audioProcessing = ValueNotifier(
    const AudioProcessing(),
  );

  /// The profile [trackPolicy], [audioProcessing] and the series memories
  /// belong to (`syncId`).
  String _playbackProfile = 'default';

  /// Reads the track policy and sound processing of the active profile.
  Future<void> _loadPlaybackSettings() async {
    String id;
    try {
      id = await _activeSyncId() ?? 'default';
    } catch (e) {
      debugPrint('Active profile not read: $e');
      id = 'default';
    }
    _playbackProfile = id;
    trackPolicy.value = TrackPolicy.fromJson(
      _json(await preferences.read(Preferences.trackPolicy(id))),
    );
    audioProcessing.value = AudioProcessing.fromJson(
      _json(await preferences.read(Preferences.audioProcessing(id))),
    );
    // MUS-015: the profile's equalizer of the music player.
    await music.setAudioProfile(
      music.audioProfile.copyWith(
        equalizer: Equalizer.fromJson(
          _json(await preferences.read(Preferences.musicEqualizer(id))),
        ),
      ),
    );
  }

  /// The music equalizer of the active profile (MUS-015).
  Future<void> setMusicEqualizer(Equalizer value) async {
    await music.setAudioProfile(music.audioProfile.copyWith(equalizer: value));
    notifyListeners();
    await preferences.write(
      Preferences.musicEqualizer(_playbackProfile),
      jsonEncode(value.toJson()),
    );
  }

  Future<void> setTrackPolicy(TrackPolicy value) async {
    trackPolicy.value = value;
    await preferences.write(
      Preferences.trackPolicy(_playbackProfile),
      jsonEncode(value.toJson()),
    );
  }

  Future<void> setAudioProcessing(AudioProcessing value) async {
    audioProcessing.value = value;
    await preferences.write(
      Preferences.audioProcessing(_playbackProfile),
      jsonEncode(value.toJson()),
    );
  }

  /// Whether the Twitch section is in the navigation. Off by default until
  /// the Twitch feature ships (after release 0.1); toggled in Settings.
  final ValueNotifier<bool> showTwitch = ValueNotifier(false);

  /// Twitch chat (TWI-012): animated emotes stand still. Off by default;
  /// the system's reduce-motion setting stops them too.
  final ValueNotifier<bool> twitchChatPauseAnimations = ValueNotifier(false);

  /// Twitch chat filters and highlights of the active profile (TWI-024);
  /// a chat loads them when it opens.
  late final ChatSettingsStore twitchChatSettings = ChatSettingsStore(
    preferences,
    () async => (await profiles?.activeProfile())?.syncId,
  );

  /// The music queue of the active profile, kept across restarts
  /// (MUS-003).
  late final MusicQueueStore musicQueue = MusicQueueStore(
    player: music,
    preferences: preferences,
    profileId: _activeSyncId,
    libraryTracks: () => libraryTrackRequests(library),
    trackNow: (id) async => (await library.item(id))?.id,
  );

  /// Music continues on another device of the family (MUS-015).
  late final MusicHandoffController musicHandoff = MusicHandoffController(
    sync: sync,
    player: music,
    libraryTracks: () async => (await libraryTrackRequests(library))?.values,
    notifier: notifier,
  );

  /// Smart playlists of the active profile (MUS-003): rules in
  /// Preferences, evaluated over the music tracks.
  late final SmartPlaylistStore smartPlaylists = SmartPlaylistStore(
    preferences,
    _activeSyncId,
  );

  Future<String?> _activeSyncId() async =>
      (await profiles?.activeProfile())?.syncId;

  /// The family's values of the interface settings of the active profile
  /// (SYNC-021): a change here goes to the profile's other devices, theirs
  /// are applied here without a restart.
  final UiSettingsReplica uiSettings;
  StreamSubscription<void>? _uiSettingsSub;

  /// Profile whose interface settings sync (`profiles.sync_id`).
  Future<String> _uiSettingsProfile() async =>
      await _activeSyncId() ?? 'default';

  /// Sends a change of an interface setting ([uiSyncedSettingKeys]) to the
  /// profile's other devices; [value] is the stored preference text.
  void _recordUiSetting(String key, String? value) {
    unawaited(() async {
      try {
        await uiSettings.record(await _uiSettingsProfile(), key, value);
      } catch (e) {
        debugPrint('Interface setting not synced: $e');
      }
    }());
  }

  /// Applies the family's values of the active profile's interface
  /// settings that differ from this device's (SYNC-021): after a sync
  /// round, on a profile switch. The views follow the notifiers at once.
  Future<void> applySyncedSettings() async {
    final Map<String, String?> values;
    try {
      values = await uiSettings.read(await _uiSettingsProfile());
    } catch (e) {
      debugPrint('Interface settings of the family not read: $e');
      return;
    }
    for (final MapEntry(:key, :value) in values.entries) {
      if (!uiSyncedSettingKeys.contains(key)) continue;
      if (await preferences.read(key) == value) continue;
      await preferences.write(key, value);
      await _applyUiSetting(key, value);
    }
  }

  Future<void> _applyUiSetting(String key, String? value) async {
    switch (key) {
      case Preferences.locale:
        locale.value = parseLocaleTag(value);
        await _syncMetadataLanguage();
      case Preferences.metadataLanguage:
        metadataLanguage.value = _metadataLanguage(value);
        await _syncMetadataLanguage();
      case Preferences.hideSpoilers:
        hideSpoilers.value = value == 'true';
      case Preferences.dimWatched:
        dimWatched.value = value != 'false';
      case Preferences.watchedLast:
        watchedLast.value = value == 'true';
      case Preferences.showTwitch:
        showTwitch.value = value == 'true';
      case Preferences.twitchChatPauseAnimations:
        twitchChatPauseAnimations.value = value == 'true';
      case Preferences.continuousPlayback:
        continuousPlayback.value = value != 'false';
      case Preferences.takeoverPause:
        handoff.pauseOnTakeover.value = value != 'false';
    }
  }

  /// Hide Spoilers (UI-010): the Show page blurs overviews and stills of
  /// episodes not started yet. Off by default; toggled in Settings.
  final ValueNotifier<bool> hideSpoilers = ValueNotifier(false);

  /// The desktop and tablet sidebar shrunk to icons (DSN-035); remembered
  /// on this device.
  final ValueNotifier<bool> sidebarCollapsed = ValueNotifier(false);

  /// The sections of a wide window stand in a sidebar instead of the bar at
  /// the top (DSN-053, DSN-035): Settings → Interface → «Оформление».
  final ValueNotifier<bool> navSidebar = ValueNotifier(false);

  /// «Приглушать просмотренное» (UI-068): cards of watched movies, shows
  /// and episodes are a little greyer until focused or hovered. On by
  /// default; toggled in Settings → Interface → «Оформление».
  final ValueNotifier<bool> dimWatched = ValueNotifier(true);

  /// «Просмотренное в конце списка» (UI-069): the sections and smart
  /// shelves list fully watched movies and shows last, each group in its
  /// sort order (the core sorts: `LibraryQuery.watchedLast`). Off by
  /// default; toggled in Settings → Interface → «Оформление».
  final ValueNotifier<bool> watchedLast = ValueNotifier(false);

  /// Items hidden from «Продолжить просмотр» on Home (UI-063), per
  /// profile; they come back when played again.
  late final ContinueHidden continueHidden = ContinueHidden(
    preferences,
    profile: () => profileControl.active?.syncId ?? 'default', // l10n-ignore
  );

  /// Ids of the fully watched movies and shows (UI-068), for the cards of
  /// every grid and row; the queries start with the first card.
  /// UI-085: titles whose only server or disk is off now.
  late final OutOfReach outOfReach = OutOfReach(
    availability: availability,
    unreachable: _unreachable,
    changes: () => Stream.multi((c) {
      final Stream<void> own = switch (library) {
        final RustLibrary lib => lib.dataChanges,
        final lib => lib.continueWatching().skip(1),
      };
      final subs = [
        own.listen((_) => c.add(null), onError: c.addError),
        ?serverFamily?.changes().listen(c.add),
      ];
      c.onCancel = () => Future.wait([for (final s in subs) s.cancel()]);
    }),
    downloaded: offline,
    isDownloaded: (id) => offline?.stateOf(id)?.state == OfflineState.done,
    downloads: _downloadedIds,
  );

  Set<String> _downloadedIds() => {
    for (final d in offline?.downloads ?? const <OfflineDownload>[])
      if (d.state == OfflineState.done) d.itemId,
  };

  /// The titles that only the sources [down] have; not a show with an episode
  /// on this device.
  Future<Set<String>> _unreachable(Set<String> down) async {
    final off = {
      ...?await libraryReachOf(library)?.unreachable(down),
      ...?serverFamily?.onlyOn(down),
    };
    if (off.isEmpty) return off;
    for (final id in _downloadedIds()) {
      final show = (await library.item(id))?.showId;
      if (show != null) off.remove(show);
    }
    return off;
  }

  late final WatchedTitles watchedTitles = WatchedTitles(queries.watchedIds);

  /// Watched state of the episode cards outside the Show page (search,
  /// UI-068): one shared lookup, read again after every library change.
  late final WatchedEpisodes watchedEpisodes = WatchedEpisodes(
    library.progress,
    libraryChanges,
  );

  /// Something in the library changed.
  Stream<void> libraryChanges() => switch (library) {
    final RustLibrary lib => lib.dataChanges,
    // Other libraries: "Continue watching" is read again on every
    // change; its first value is the current state, not a change.
    final lib => lib.continueWatching().skip(1),
  };

  /// Settings groups whose «Дополнительно» is open (DSN-029, ADR-0232):
  /// a group shows only its simple sections until its own switch is on;
  /// switching it in one group does not open the others; remembered.
  final ValueNotifier<Set<SettingsGroup>> advancedSettingsGroups =
      ValueNotifier(const {});

  /// Continuous playback (UI-016): Up Next offers the next episode at the
  /// end of one. On by default.
  final ValueNotifier<bool> continuousPlayback = ValueNotifier(true);

  /// SFTP sources accept RSA host and user keys (NET-006). On by default;
  /// the `rsa` library has an unfixed weakness (RUSTSEC-2023-0071), so it
  /// can be turned off in Settings.
  final ValueNotifier<bool> sshRsaKeys = ValueNotifier(true);

  /// «Уменьшить прозрачность» in effect (DSN-030, DSN-031): the choice
  /// ([reduceTransparencyMode]) or, «as in the system», the system flag.
  /// Read by `PaGlassSettings` over every screen in `app.dart`; set it
  /// through [setReduceTransparencyMode].
  final ValueNotifier<bool> reduceTransparency = ValueNotifier(false);

  /// Palette picked to compare palettes (DSN-036): a file name of
  /// `design/tokens/palettes`, null = the app's default palette. `app.dart`
  /// applies it to every screen at once; the default is not changed by it.
  final ValueNotifier<String?> designPalette = ValueNotifier(null);

  /// The «Уменьшить прозрачность» choice (DSN-031): as in the system by
  /// default.
  final ValueNotifier<ReduceTransparencyMode> reduceTransparencyMode =
      ValueNotifier(ReduceTransparencyMode.system);

  /// The system «reduce transparency» flag (iOS, iPadOS, macOS, Windows).
  final SystemTransparency systemTransparency;

  void _applyReduceTransparency() => reduceTransparency.value =
      reduceTransparencyMode.value.effective(systemTransparency.reduce.value);

  /// Lyrics not found with the track are looked up on LRCLIB (MUS-006).
  /// On by default; off keeps lyrics lookups on the device (privacy).
  final ValueNotifier<bool> lyricsOnline = ValueNotifier(true);

  /// «Для вас сейчас» (DSN-018, ADR-0241): the journal of what is watched
  /// here and the row made from it, of the active profile. Everything stays
  /// on the device.
  late final ForYouController forYou = ForYouController(
    switch (library) {
      final LibraryForYou l => l,
      _ => null,
    },
    preferences: preferences,
    profile: () => profileControl.active?.syncId ?? 'default', // l10n-ignore
    language: () => (locale.value ?? systemLocale()).toLanguageTag(),
    clock: clock,
  );

  /// «Учитывать мои просмотры» (LIB-032): on by default.
  ValueNotifier<bool> get recommendationsEnabled => forYou.enabled;

  /// Lyrics for Now Playing (MUS-006): the file's tags and `.lrc` through
  /// the core, then LRCLIB while [lyricsOnline] is on, cached on disk.
  late final LyricsService lyrics = LyricsService(
    files: switch (library) {
      final LibraryLyrics l => l,
      _ => null,
    },
    online: lyricsOnline,
    lrclib: LrclibClient(cacheDir: _lyricsCacheDir),
  );

  static Future<String?> _lyricsCacheDir() async {
    try {
      final cache = await getApplicationCacheDirectory();
      return '${cache.path}${Platform.pathSeparator}lyrics';
    } catch (e) {
      // No path_provider (tests): memory only.
      return null;
    }
  }

  /// Haptic feedback on phones (UI-062): «Тактильная отдача» and «Сила
  /// отдачи» are [Haptics.enabled] and [Haptics.intensity].
  final Haptics haptics;

  /// The phone vibrates with the sound of a film (PLAY-023).
  final FilmHaptics filmHaptics;

  /// Interface sounds (UI-065): «Звуки интерфейса» is [UiSounds.enabled].
  final UiSounds uiSounds;

  /// Skip interval of the player (UI-013), seconds; one of
  /// [kSkipStepsSeconds]. 10 by default.
  final ValueNotifier<int> skipSeconds = ValueNotifier(10);

  /// Skip intro and credits (PLAY-011): a button, automatic after 3 s, at
  /// once, or off. A button by default.
  final ValueNotifier<SkipMode> skipMode = ValueNotifier(SkipMode.button);

  /// PLAY-018: a Blu-ray from its beginning opens the menu of the disc;
  /// false: its film plays at once.
  final ValueNotifier<bool> discMenus = ValueNotifier(true);

  /// The sleep timer and «Вы ещё смотрите?» (PLAY-022): one for the app,
  /// shared by the video player and both Twitch players. The number of
  /// episodes before the question is stored.
  late final SleepTimerController sleepTimer = SleepTimerController(
    clock: clock,
    onStillWatchingAfterChanged: (n) => unawaited(
      preferences.write(
        Preferences.stillWatchingAfter,
        n == SleepTimerController.kDefaultStillWatchingAfter ? null : '$n',
      ),
    ),
  )..background = _MusicSleep(this);

  /// Seek previews (PLAY-009): videos without previews of their own get
  /// them generated while they play. On by default.
  final ValueNotifier<bool> trickplayGenerate = ValueNotifier(true);

  /// TV display (PLAY-AND-005): frame rate on, resolution kept, Dolby
  /// Vision native by default.
  final ValueNotifier<DisplayMatchSettings> displayMatch = ValueNotifier(
    const DisplayMatchSettings(),
  );

  /// «Частота монитора как у видео» (PLAY-DSK-008, Windows): off by default,
  /// the screen goes dark for a second when the rate changes.
  final ValueNotifier<bool> monitorFrameRate = ValueNotifier(false);

  /// «Новый движок плеера» (PLAY-APL-014): films on our own Apple engine.
  /// Off until the user turns it on; only where the build has the engine
  /// ([AppleEngine.available]).
  final ValueNotifier<bool> appleEngine = ValueNotifier(false);

  /// «Звук» (PLAY-AND-004): passthrough to a receiver that takes the
  /// format, or always PCM. By default as [AudioOutputMode.standard].
  final ValueNotifier<AudioOutputMode> audioOutputMode = ValueNotifier(
    AudioOutputMode.standard,
  );

  /// Player of videos on Android (PLAY-AND-003): the standard one
  /// (media_kit) by default, Media3 as a beta.
  final ValueNotifier<AndroidPlayer> androidPlayer = ValueNotifier(
    AndroidPlayer.standard,
  );

  /// Daily update of the anime databases from GitHub (META-030): the
  /// anime-offline-database release and the Anime-Lists list. On by default.
  final ValueNotifier<bool> animeDataUpdates = ValueNotifier(true);

  /// Titles nobody knows are translated on the device for the search
  /// (META-041). On by default.
  final ValueNotifier<bool> titleTranslation = ValueNotifier(true);

  /// Anime recognised by its frames through trace.moe (META-031): the
  /// switch in Settings. On by default since META-042 (ADR-0105); frames
  /// leave the device only once [frameSearchNoticeSeen] is true as well.
  final ValueNotifier<bool> animeFrameSearch = ValueNotifier(true);

  /// The user was told once that frames go to trace.moe (META-042): the
  /// home notice was answered, or the switch was changed. Until then no
  /// frame is sent.
  final ValueNotifier<bool> frameSearchNoticeSeen = ValueNotifier(false);

  /// The opt-in LLM fallback of recognition (META-020): the user's own
  /// model picks among the candidates of works nothing recognised. Off by
  /// default; file names leave the device only with consent.
  final ValueNotifier<AiFallbackSettings> aiFallback = ValueNotifier(
    AiFallbackSettings.off,
  );

  /// UI-076: [aiFallback] is what the user saved, not the value before it
  /// was read. After a refusal of the keychain (BUG-259) the form opens too:
  /// [setAiFallback] keeps the key it could not show.
  bool get aiFallbackKnown =>
      _aiRead ||
      _joining == null ||
      (joined && _secretLoads.isMissed(_aiHelper));
  bool _aiRead = false;

  /// The anime database in use (META-030); null before it is known or
  /// without one.
  final ValueNotifier<AnimeDbStatus?> animeDbStatus = ValueNotifier(null);

  /// A manual check for a newer anime database is running.
  final ValueNotifier<bool> animeDbChecking = ValueNotifier(false);

  /// Episode order of shows without one set on their page (UI-016).
  final ValueNotifier<EpisodeOrder> defaultEpisodeOrder = ValueNotifier(
    EpisodeOrder.tmdb,
  );

  /// Metadata language chosen in Settings (`en-US`, `ru-RU`); null = the
  /// UI language.
  final ValueNotifier<String?> metadataLanguage = ValueNotifier(null);

  /// MUS-011: the choice of the engine that plays music.
  late final OwnMusicEngine ownMusicEngine;

  /// Overrides the media_kit engine (tests use pa_player's FakePlayerEngine).
  final PlayerEngineFactory? playerEngineFactory;

  /// Our own Apple engine is in the build and turned on.
  bool get filmsOnAppleEngine =>
      appleEngine.value && AppleEngine.available.value;

  /// The engine of films and episodes: with [appleEngine] our own, which
  /// hands over to the usual one by itself. Music, trailers and Twitch stay
  /// with [playerEngineFactory].
  PlayerEngineFactory? get filmEngineFactory => filmsOnAppleEngine
      ? AppleEngine.wrap(playerEngineFactory)
      : playerEngineFactory;

  /// Name and avatar of the active profile (UI-004); null until it is
  /// named. On the Rust core it is the core's active profile (LIB-012).
  final ValueNotifier<LocalProfile?> profile = ValueNotifier(null);

  /// The core's profiles (LIB-012); null for a library without them (the
  /// v0 and demo libraries). Tests and the demo may pass their own.
  LibraryProfiles? get profiles =>
      profileStore ??
      (library is LibraryProfiles ? library as LibraryProfiles : null);

  /// Profiles other than the library's own (the demo, tests).
  final LibraryProfiles? profileStore;

  /// Nothing that is played is written down ([ProfileController.guest]).
  bool get watchesAsGuest => profileControl.guest;

  /// Where a player that opens now keeps the place of what it plays: nowhere
  /// for a guest, to its end.
  Future<void> Function(Progress) get keepsPlace =>
      watchesAsGuest ? (_) async {} : library.saveProgress;

  /// Profiles and parental control in the app (UI-015): the picker, PINs,
  /// App Lock, Search Lock, sections hidden for restricted profiles.
  late final ProfileController profileControl = ProfileController(
    store: profiles,
    preferences: preferences,
    hasMusic: () async => (await library.tracks().first).isNotEmpty,
  );

  final TvMode? _tvModeOverride;

  /// «Режим ТВ» of a computer (TV-005).
  late final TvMode tvMode =
      _tvModeOverride ??
      TvMode(
        preferences: preferences,
        fullscreen: setWindowFullscreen,
        displays: SystemTvDisplays.orNull(),
      );

  /// Achievements (SUB-023): the unlock window and the page.
  late final AchievementsController achievements = AchievementsController(
    library: library,
    preferences: preferences,
    language: () => (locale.value ?? systemLocale()).toLanguageTag(),
    kid: () => profileControl.active?.isKid ?? false,
    sound: _achievementSound,
  );

  /// Android has its sound pool. Elsewhere a small player of its own; on
  /// iOS only over our video: alone it would stop the music of another app.
  void _achievementSound() {
    const sound = UiSound.unlock;
    if (defaultTargetPlatform == TargetPlatform.android) {
      uiSounds.playOver(sound);
    } else if (defaultTargetPlatform != TargetPlatform.iOS ||
        PlayerScreen.anyOpen.value) {
      unawaited(
        playShortSound(
          'packages/pa_ui_sounds/${UiSound.asset(sound.files.first)}',
        ),
      );
    }
  }

  // ----- Twitch avatar of profiles (TWI-032) -----------------------------

  /// After signing in: the Twitch avatar goes by itself on the profile that
  /// was active, only over a standard avatar (a colour or a picture) and
  /// never on a restricted (kid) profile.
  Future<void> _twitchAvatarOnSignIn(TwitchAccountProfile me) async {
    final p = profileControl.active;
    if (p == null ||
        ProfileController.isRestricted(p) ||
        !isStandardAvatar(p.avatar)) {
      return;
    }
    await profileControl.setAvatar(
      p.id,
      AvatarRef.parse(p.avatar).withTwitch(me.userId, me.avatarUrl).ref,
    );
  }

  /// A new picture on Twitch reaches the profiles that show it (and other
  /// devices with the profile sync, ADR-0102).
  Future<void> _twitchAvatarFetched(TwitchAccountProfile me) async {
    for (final p in profileControl.all) {
      final a = AvatarRef.parse(p.avatar);
      if (a.twitchUserId == me.userId && a.twitchUrl != me.avatarUrl) {
        await profileControl.setAvatar(
          p.id,
          a.withTwitch(me.userId, me.avatarUrl).ref,
        );
      }
    }
  }

  /// After signing out: the previous colour or picture comes back.
  Future<void> _twitchAvatarRestore(String userId) async {
    for (final p in profileControl.all) {
      final a = AvatarRef.parse(p.avatar);
      if (a.twitchUserId == userId) {
        await profileControl.setAvatar(p.id, a.base.ref);
      }
    }
  }

  /// The Streams section is in the navigation: on in Settings and not
  /// hidden for the active profile (UI-015).
  bool get twitchVisible => twitchShown.value;

  /// [twitchVisible] as a listenable.
  final ValueNotifier<bool> twitchShown = ValueNotifier(false);

  void _updateTwitchShown() =>
      twitchShown.value = showTwitch.value && !profileControl.twitchHidden;

  /// How the user watches, as chosen in the first-run setup; null = not
  /// asked yet.
  final ValueNotifier<AppMode?> appMode = ValueNotifier(null);

  bool _onboardingPending = false;

  /// Whether the app starts in the first-run setup (UI-004): it was never
  /// finished or skipped and there is nothing to show yet (no sources). An
  /// install that already has sources goes straight to the library.
  bool get onboardingPending => _onboardingPending;

  /// The app was opened for the first time on this device: in this run it
  /// still gets its library.
  bool get firstRun => _firstRun;
  bool _firstRun = false;

  /// BUG-718: an iPhone keeps who it is when the app is taken off. Whether
  /// this one is among its own already is known a moment after the start; the
  /// setup is not shown and taken away again meanwhile.
  bool get setupUnsure =>
      _onboardingPending && identityOutlivesApp && !joined && !_setupSure;
  bool _setupSure = false;
  Timer? _setupTimer;

  @visibleForTesting
  static bool identityOutlivesApp = Platform.isIOS;

  /// The setup does not wait longer than this for [setupUnsure].
  static const _setupWaits = Duration(seconds: 4);

  bool _secretNoticePending = false;

  /// Whether to show the one-time notice that passwords are in the
  /// encrypted file because the OS keychain does not work (CORE-007).
  bool get secretNoticePending => _secretNoticePending;

  /// The notice was read; it is not shown again. Settings → Privacy keeps
  /// saying where secrets are.
  Future<void> dismissSecretNotice() async {
    _secretNoticePending = false;
    notifyListeners();
    await preferences.write(Preferences.secretFallbackNoticeShown, 'true');
  }

  List<MediaSource> _sources = const [];
  List<MediaSource> get sources => _sources;

  List<ManagedSource> _managed = const [];

  /// [sources] with settings and status, from [sourceManager].
  List<ManagedSource> get managedSources => _managed;

  /// The folder the app made for itself on this device, while the library
  /// has nothing from it: nobody asked for it, so the lists leave it out.
  String? _emptyOwnFolder;
  int _ownFolderLook = 0;

  /// [sources] for the lists people see, without the empty own folder.
  List<MediaSource> get shownSources => _emptyOwnFolder == null
      ? _sources
      : [
          for (final s in _sources)
            if (s.id != _emptyOwnFolder) s,
        ];

  /// [managedSources], as [shownSources].
  List<ManagedSource> get shownManagedSources => _emptyOwnFolder == null
      ? _managed
      : [
          for (final s in _managed)
            if (s.id != _emptyOwnFolder) s,
        ];

  Future<void> _lookAtOwnFolder() async {
    final look = ++_ownFolderLook;
    String? empty;
    final own = _sources
        .where(
          (s) => s.kind == SourceKind.localFolder && isOwnFolderName(s.name),
        )
        .firstOrNull;
    if (own != null) {
      try {
        final held = await libraryHoldingsOf(library)?.sourceHoldings();
        if (held?[own.id]?.files == 0) empty = own.id;
      } catch (e) {
        debugPrint('The own folder is not looked at: $e');
        return;
      }
    }
    if (look != _ownFolderLook || empty == _emptyOwnFolder) return;
    _emptyOwnFolder = empty;
    notifyListeners();
  }

  bool _managedRead = false;

  /// UI-076: false while an empty [managedSources] only means that the
  /// source manager is still being opened.
  bool get managedSourcesKnown => _managedRead || _joining == null;

  /// Why [managedSources] could not be read, if it failed.
  Object? get managedSourcesError => _managedError;
  Object? _managedError;

  /// End time and error of each source's last scan in this session (the
  /// reduced manager has no stored status).
  final Map<String, ({DateTime at, String? error})> sessionScans = {};

  /// Sources a scan is running for (all of them for a full scan).
  final Set<String> scanningSources = {};
  bool _loaded = false;
  bool get loaded => _loaded;

  ScanProgress? _scan;
  bool _scanRunning = false;
  ScanProgress? get scanProgress => _scan;
  bool get scanning => _scanRunning;

  /// Nothing big is on its way into the library: no scan, no recognition,
  /// no source of another device that was never read here.
  bool get librarySettled =>
      joined &&
      !_scanRunning &&
      !(recognitionStatus.value?.running ?? false) &&
      !_managed.any(
        (s) =>
            s.sync != SourceSyncMode.off &&
            s.enabled &&
            s.scanIntoLibrary &&
            s.type.indexable &&
            s.status.lastScanFinishedAt == null &&
            !sessionScans.containsKey(s.id),
      );

  /// Automatic recognition (LIB-024): last automatic check, what is still
  /// waiting; null for a library that does not recognise on its own. A
  /// notifier of its own: it changes while a run goes, the rest of the app
  /// does not rebuild.
  late final ValueNotifier<RecognitionStatus?> recognitionStatus =
      ValueNotifier(switch (library) {
        final LibraryAutoRecognition auto => auto.recognitionStatus,
        _ => null,
      });
  StreamSubscription<RecognitionStatus>? _recognitionSub;

  /// The app came back to the foreground or the network returned
  /// ([networkBack]): sources not checked for [minAge] are listed again
  /// and unfinished recognition goes on (LIB-024). Errors are logged.
  Future<void> checkLibraryNow({
    Duration minAge = const Duration(minutes: 2),
    bool networkBack = false,
  }) async {
    await reopenFolders();
    final lib = library;
    if (lib is! LibraryAutoRecognition) return;
    try {
      await (lib as LibraryAutoRecognition).checkNow(
        minAge: minAge,
        networkBack: networkBack,
      );
    } catch (e) {
      debugPrint('Library check not started: $e');
    }
  }

  Future<void>? _reopening;

  /// BUG-266: a drive connected while the app runs. iOS lets in only an app
  /// that opens the folder again, and the library watcher does not follow a
  /// folder that was not there when it started. Calls at the same time share
  /// one run.
  Future<void> reopenFolders() =>
      _reopening ??= _reopenFolders().whenComplete(() => _reopening = null);

  Future<void> _reopenFolders() async {
    // The folders of the Twitch archive may be on a drive too (BUG-262).
    if (twitchArchive == null &&
        !_managed.any((m) => m.type == SourceType.local)) {
      return;
    }
    // Before the folders open: the monitor may see them first.
    final down = {
      for (final m in _managed)
        if (m.type == SourceType.local &&
            const {
              Availability.unavailable,
              Availability.noAccess,
            }.contains(availability.ofSource(m.id)?.status))
          m.id,
    };
    try {
      final moved = await FolderAccess.instance.restore(
        wait: const Duration(seconds: 5),
      );
      // A move that nobody could follow yet comes again on every call: only
      // a source at a new address needs a new watcher.
      var followed = false;
      if (moved.isNotEmpty) {
        final before = {for (final m in _managed) m.id: m.address};
        movedFolders = moved;
        await _followMovedFolders();
        followed = _managed.any((m) => before[m.id] != m.address);
        if (followed) await refreshSources();
      }
      final back = <String>[];
      await Future.wait([
        for (final m in List.of(_managed))
          if (down.contains(m.id))
            _readable(displayLocalPath(m.address)).then((ok) {
              if (ok) back.add(m.id);
            }),
      ]);
      if (!followed && back.isEmpty) return;
      await startWatching(scanOnStart: false);
      for (final id in back) {
        availability.retry('source:$id');
      }
    } catch (e) {
      debugPrint('Folders are not opened again: $e');
    }
  }

  /// A folder of a dead network mount may never answer: it must not hold the
  /// checks and scans that wait for [reopenFolders].
  static Future<bool> _readable(String folder) async {
    try {
      await Directory(folder)
          .list()
          .isEmpty
          .timeout(const Duration(seconds: 5));
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Everything at once: tests and the demo. The app itself shows its first
  /// screen between the two.
  Future<void> init() async {
    await initFirst();
    await initRest();
    await initLive();
  }

  /// UI-076: what the first screen shows, from this device only: settings,
  /// the profile with its locks, the list of sources. Nothing here may wait
  /// for the network, the keychain or a service that opens later.
  Future<void> initFirst() async {
    _joining ??= Completer();
    locale.value = parseLocaleTag(await preferences.read(Preferences.locale));
    metadataLanguage.value = _metadataLanguage(
      await preferences.read(Preferences.metadataLanguage),
    );
    await _syncMetadataLanguage();
    await twitch.initLocal();
    showTwitch.value = await preferences.read(Preferences.showTwitch) == 'true';
    twitchChatPauseAnimations.value =
        await preferences.read(Preferences.twitchChatPauseAnimations) == 'true';
    hideSpoilers.value =
        await preferences.read(Preferences.hideSpoilers) == 'true';
    sidebarCollapsed.value =
        await preferences.read(Preferences.sidebarCollapsed) == 'true';
    navSidebar.value = await preferences.read(Preferences.navSidebar) == 'true';
    dimWatched.value =
        await preferences.read(Preferences.dimWatched) != 'false';
    watchedLast.value =
        await preferences.read(Preferences.watchedLast) == 'true';
    await continueHidden.load();
    await _loadAdvancedSettingsGroups();
    remoteIsland.enabled = remotePanel.value =
        await preferences.read(Preferences.remotePanel) != 'false';
    desktopPanel.value =
        await preferences.read(Preferences.desktopPanel) != 'false';
    remoteAllowed.value =
        await preferences.read(Preferences.remoteAllowed) != 'false';
    handoff.pauseOnTakeover.value =
        await preferences.read(Preferences.takeoverPause) != 'false';
    continuousPlayback.value =
        await preferences.read(Preferences.continuousPlayback) != 'false';
    sshRsaKeys.value =
        await preferences.read(Preferences.sshRsaKeys) != 'false';
    sourceManager.setSshRsaAllowed(sshRsaKeys.value);
    lyricsOnline.value =
        await preferences.read(Preferences.lyricsOnline) != 'false';
    reduceTransparencyMode.value = ReduceTransparencyMode.fromPreference(
      await preferences.read(Preferences.reduceTransparency),
    );
    // The flag may come a moment later: the glass follows it.
    await systemTransparency.start().timeout(
      const Duration(milliseconds: 250),
      onTimeout: () {},
    );
    designPalette.value = await preferences.read(Preferences.designPalette);
    haptics.enabled.value =
        await preferences.read(Preferences.hapticsEnabled) != 'false';
    haptics.intensity.value = HapticIntensity.fromName(
      await preferences.read(Preferences.hapticsIntensity),
    );
    final film = await preferences.read(Preferences.filmHaptics);
    filmHaptics.enabled.value = film == null
        ? filmHaptics.onByDefault
        : film == 'true';
    final percent = int.tryParse(
      await preferences.read(Preferences.filmHapticsStrength) ?? '',
    );
    filmHaptics.strength.value = percent == null
        ? FilmHaptics.defaultStrength
        : percent.clamp(10, 100) / 100;
    filmHaptics.loudOnly.value =
        await preferences.read(Preferences.filmHapticsLoudOnly) == 'true';
    _followSounds();
    final sounds = await preferences.read(Preferences.uiSounds);
    uiSounds.enabled.value = sounds == null
        ? uiSounds.onByDefault
        : sounds == 'true';
    final loud = int.tryParse(
      await preferences.read(Preferences.loudness) ?? '',
    );
    if (loud != null) loudness.value = loud.toDouble();
    final skip = int.tryParse(
      await preferences.read(Preferences.skipSeconds) ?? '',
    );
    skipSeconds.value = kSkipStepsSeconds.contains(skip) ? skip! : 10;
    SystemPip.instance.dimOthers.value =
        await preferences.read(Preferences.dimOtherDisplays) == 'true';
    final after = int.tryParse(
      await preferences.read(Preferences.stillWatchingAfter) ?? '',
    );
    if (after != null) sleepTimer.restoreStillWatchingAfter(after);
    discMenus.value = await preferences.read(Preferences.discMenus) != 'false';
    final mode = await preferences.read(Preferences.skipMode);
    skipMode.value = SkipMode.values.firstWhere(
      (m) => m.name == mode,
      orElse: () => SkipMode.button,
    );
    _applyTrickplay(
      await preferences.read(Preferences.trickplayGenerate) != 'false',
    );
    monitorFrameRate.value =
        await preferences.read(Preferences.monitorFrameRate) == 'true';
    appleEngine.value =
        await preferences.read(Preferences.appleEngine) == 'true';
    displayMatch.value = _displayMatchOf(
      await preferences.read(Preferences.displayMatch),
    );
    audioOutputMode.value = AudioOutputMode.fromName(
      await preferences.read(Preferences.audioOutputMode),
    );
    androidPlayer.value = AndroidPlayer.fromName(
      await preferences.read(Preferences.androidPlayer),
    );
    final order = await preferences.read(Preferences.defaultEpisodeOrder);
    defaultEpisodeOrder.value = EpisodeOrder.values.firstWhere(
      (o) => o.name == order,
      orElse: () => EpisodeOrder.tmdb,
    );
    await ownMusicEngine.load();
    if (!kIsWeb && Platform.isAndroid) await AndroidExclusiveDevice.probe();
    await music.setAudioProfile(
      music.audioProfile.copyWith(
        gapless: await preferences.read(Preferences.musicGapless) != 'false',
        replayGain: _replayGain(
          await preferences.read(Preferences.musicReplayGain),
        ),
        exclusive:
            musicExclusiveAvailable &&
            await preferences.read(Preferences.musicExclusive) == 'true',
        dsdToDac:
            musicDsdToDacAvailable &&
            await preferences.read(Preferences.musicDsdToDac) == 'true',
      ),
    );
    subtitleSettings.value = SubtitleSettings.fromJson(
      _json(await preferences.read(Preferences.subtitleSettings)),
    );
    // META-042: on unless the user turned it off; an old explicit 'true'
    // already saw what the switch does. Before Home, which has the notice.
    final frames = await preferences.read(Preferences.animeFrameSearch);
    frameSearchNoticeSeen.value =
        frames == 'true' ||
        await preferences.read(Preferences.animeFrameSearchNotice) == 'seen';
    animeFrameSearch.value = frames != 'false';
    profile.value = await _loadProfile(
      LocalProfile.fromJson(
        _json(await preferences.read(Preferences.localProfile)),
      ),
    );
    appMode.value = AppMode.fromName(
      await preferences.read(Preferences.appMode),
    );
    try {
      await profileControl.init();
      if (profileControl.active != null) {
        _liveAllowed = !profileControl.twitchHidden;
      }
    } catch (e) {
      debugPrint('Profiles not loaded: $e');
    }
    // PLAY-AND-003: a Media3 playback cut off with the app keeps its place,
    // with the profile that watched: before another one can be picked.
    final watched = profileControl.active?.id;
    // DSN-018: the core records nothing until it is told so, and the end of
    // that playback may belong to the journal. The screen waits for neither.
    final since = clock();
    final cutOff = forYou.load().then(
      (_) => restoreMedia3Progress(
        library,
        since: since,
        stillWanted: () => profileControl.active?.id == watched,
      ),
    );
    // Folder sync may change the library before [startSync].
    _syncSub ??= sync.events.listen(_onSyncEvent);
    profileControl
      ..beforeSwitch = (() => cutOff)
      ..onLeft = forYou.leave
      ..onSwitched = _onProfileSwitched
      ..addListener(notifyListeners)
      ..addListener(_updateTwitchShown);
    // BUG-487: titles only a server names are not for a limited profile.
    if (serverFamily case final family?) {
      family
        ..limited = (() => profileControl.restricted)
        ..profileChanged();
      profileControl.addListener(family.profileChanged);
    }
    showTwitch.addListener(_updateTwitchShown);
    _updateTwitchShown();
    // BUG-260: the full size of a backdrop is megabytes: not over mobile data,
    // and not while the services open (UI-076): the network is not known yet,
    // and a download holds a thread of the core they need.
    mayDownloadFullSize = () =>
        joined && offline?.network != OfflineNetwork.metered;
    // PLAY-004: languages and sound of the profile.
    await _loadPlaybackSettings();
    _sources = await library.sources();
    _onboardingPending =
        await preferences.read(Preferences.onboardingDone) != 'true' &&
        _sources.isEmpty;
    _firstRun = _onboardingPending;
    _loaded = true;
    notifyListeners();
  }

  /// Longer than the keychain's own deadlines; the scan and the sync start
  /// then, whatever is still silent.
  @visibleForTesting
  static Duration setUpWaitsAtMost = const Duration(seconds: 30);

  /// UI-076: the rest, after the first screen and after [join].
  Future<void> initRest() async {
    if (setupUnsure) {
      _setupTimer = Timer(_setupWaits, () {
        _setupSure = true;
        if (_onboardingPending) notifyListeners();
      });
    }
    // EXT-005: the watch reads the library without waiting for the family.
    watchRemote
      ..library = WatchLibrary(this)
      ..start();
    final setUp = _setUpServices();
    try {
      await withinRunningTime(setUp, setUpWaitsAtMost);
    } on TimeoutException {
      debugPrint('Services are still being set up: the scan does not wait');
      unawaited(
        setUp
            .then((_) => notifyListeners())
            .catchError((Object e) => debugPrint('Services not set up: $e')),
      );
    } finally {
      // Nobody waits for what failed.
      if (!joined) _joining!.complete();
      // BUG-718: signed in and among its own since before the app was taken
      // off: there is nothing to set up.
      if (_onboardingPending && identityOutlivesApp && sync.paired) {
        await completeOnboarding();
      }
      // TWI-053: what was being deleted when the app was closed.
      unawaited(_finishForgets());
      notifyListeners();
      _startWork();
      if (_changedWhileJoining) unawaited(_refreshSourcesOnce());
    }
  }

  /// Scans, sync and uploads go on, whatever of the services failed.
  void _startWork() {
    // One opened after its step in [_setUpServices].
    unawaited(_initOffline());
    driveDiscs.start();
    unawaited(startWatching());
    unawaited(startSync());
    // UI-035: unfinished uploads go on; old trash is purged.
    unawaited(filesControl?.start());
    // BUG-096: after the first-run setup (a source made now would skip it
    // on the next start).
    if (filesAppFolder && !_onboardingPending) {
      unawaited(linkFilesAppFolder());
    }
    // LIB-028: cards of uploads of this and the other devices.
    unawaited(liveUploads.start());
  }

  /// The Twitch watcher and what it records. The system may ask the user
  /// about notifications here, and the answer may take minutes: last, and
  /// nothing of the start waits for it.
  Future<void> initLive() async {
    // TWI-009: after the profile is known (no notifications for kids).
    await liveNotifications.init();
    await initArchive();
  }

  /// TWI-019: name templates, and channels with a record rule keep the
  /// watcher running.
  Future<void> initArchive() async {
    await _applyNameTemplates();
    await refreshRecordingChannels();
  }

  Future<void> _setUpServices() async {
    // Named in the trace one by one: this is the longest part of the join.
    final step = StartTrace.instance.step;
    // MUS-003: the queue of the profile, paused where it stopped.
    unawaited(step('rest.music', musicQueue.load));
    unawaited(
      step(
        'rest.scrobbling',
        () => _secretLoads.run('scrobbling', scrobbling.load),
      ).catchError((Object e) {
        debugPrint('Scrobbling not loaded: $e');
      }),
    );
    unawaited(step('rest.playlists', smartPlaylists.load));
    await step('rest.twitch', twitch.initAccount);
    await step(
      'rest.anime',
      () async => _initAnimeDb(
        await preferences.read(Preferences.animeDataUpdates) != 'false',
      ),
    );
    titleTranslation.value =
        await preferences.read(Preferences.titleTranslation) != 'false';
    if (library case final LibraryTitleTranslation t) {
      t.titleTranslation = titleTranslation.value;
      // A model is 13 MB: not over mobile data.
      t.mayDownloadTitleModels = () =>
          (offline?.network ?? OfflineNetwork.unmetered) ==
          OfflineNetwork.unmetered;
    }
    _applyAnimeFrameSearch(animeFrameSearch.value);
    await step(
      'rest.ai',
      () => _secretLoads.run(
        _aiHelper,
        () async => _applyAiFallback(await _loadAiFallback()),
      ),
    );
    final limit = int.tryParse(
      await preferences.read(Preferences.imageCacheMaxBytes) ?? '',
    );
    final cache = imageCache;
    if (limit != null && limit > 0 && cache != null) {
      try {
        await cache.setMaxBytes(limit);
      } catch (e) {
        debugPrint('Image cache limit not applied: $e');
      }
    }
    // SYNC-021: the profile's interface settings changed on another device.
    _uiSettingsSub ??= uiSettings.changes.listen(
      (_) => unawaited(applySyncedSettings()),
    );
    _secretNoticePending =
        secretStorage.isFallback &&
        await preferences.read(Preferences.secretFallbackNoticeShown) != 'true';
    await step('rest.sources', () async {
      await _loadManaged();
      await _followMovedFolders();
    });
    await step('rest.offline', _initOffline);
    try {
      await step('rest.keys', _applySavedKeys);
    } catch (e) {
      // The keychain does not answer: the library works without them.
      debugPrint('Saved keys not read: $e');
    }
  }

  /// Passwords and keys the user saved, before the first scan.
  Future<void> _applySavedKeys() async {
    await migrateLegacySmbPasswords();
    await _secretLoads.run(_tmdb, () async {
      await _useTmdbKey(await secureStore.read(SecureStore.tmdbKey));
    });
    // META-012: the optional TheTVDB and Fanart.tv keys.
    final lib = library;
    if (lib is RustLibrary) {
      await _secretLoads.run(_tvdbAndFanart, () async {
        await _useExtraKeys(await extraProviderKeys());
      });
      // META-011: the AniDB account (desktops only).
      if (anidbAvailable) {
        await _secretLoads.run(_anidb, () async {
          await _useAnidbAccount(await anidbAccount());
        });
      }
    }
  }

  Future<void> _useTmdbKey(String? key) async {
    if (key != null && key.isNotEmpty) await library.setTmdbApiKey(key);
  }

  Future<void> _useExtraKeys(
    ({String? tvdb, String? tvdbPin, String? fanart}) extra,
  ) async {
    final lib = library;
    if (lib is RustLibrary && (extra.tvdb != null || extra.fanart != null)) {
      await lib.setExtraProviderKeys(
        tvdb: extra.tvdb,
        tvdbPin: extra.tvdbPin,
        fanart: extra.fanart,
      );
    }
  }

  Future<void> _useAnidbAccount(({String? user, String? password}) a) async {
    final lib = library;
    if (lib is RustLibrary && a.user != null && a.password != null) {
      await lib.setAnidbAccount(user: a.user, password: a.password);
    }
  }

  /// BUG-494: the keys page has read what the load [name] could not, such as
  /// after a Deny: [use] gives it to the library without another question.
  Future<void> _useMissed(String name, Future<void> Function() use) async {
    if (!_secretLoads.isMissed(name)) return;
    _secretLoads.settle(name);
    try {
      await use();
    } catch (e) {
      debugPrint('Secrets for $name not used: $e');
    }
    notifyListeners();
  }

  /// BUG-259: secrets a locked keychain refused, read at every coming of
  /// the app to the front until it gives them.
  final _secretLoads = SecretLoads();
  static const _aiHelper = 'the AI helper';
  static const _tmdb = 'TMDB';
  static const _tvdbAndFanart = 'TheTVDB and Fanart.tv';
  static const _anidb = 'AniDB';

  /// The app came to the front: whatever could not read its secrets (the
  /// app was started on a locked iPhone) reads them now.
  Future<void> readMissedSecrets() async {
    await Future.wait([
      _secretLoads.again().then((any) {
        if (any) notifyListeners();
      }),
      currentAccountController?.cameToFront() ?? Future.value(),
      _readTraktAgain(),
    ]);
  }

  /// The same for Trakt, whose sign-in the core keeps: what was watched
  /// since goes there at once, not with the sync hours later.
  Future<void> _readTraktAgain() async {
    try {
      if (!(await trakt?.readAgain() ?? false)) return;
    } catch (e) {
      debugPrint('Trakt sign-in not read again: $e');
      return;
    }
    notifyListeners();
    unawaited(traktSync?.run() ?? Future.value());
  }

  /// Starts the sync service if devices are paired; [initFirst] listens to
  /// it already.
  Future<void> startSync() async {
    handoff.start();
    musicHandoff.start();
    twitchWatch.start();
    remote.start();
    remoteIsland.start();
    try {
      await sync.start();
      remote.connected();
    } catch (e) {
      // Pairing still works from the Devices screen; sync retries there.
      debugPrint('Sync not started: $e');
    }
    // The family is known now: a key of the watch that started the app can
    // find its device.
    watchRemote.familyStarted();
  }

  /// Progress or lists changed behind the library's back (another device,
  /// a media server): the views read them again.
  void _libraryChangedElsewhere() {
    final refresh = onRemoteLibraryChange;
    if (refresh != null) {
      refresh();
    } else if (library is RustLibrary) {
      (library as RustLibrary).notifyExternalChange();
    }
  }

  /// Another device's change came before the services joined: sources are
  /// read and scanned only after that.
  bool _changedWhileJoining = false;

  bool _sourcesBusy = false;
  bool _sourcesDirty = false;

  /// [refreshSources] and the profiles for changes of other devices: one at
  /// a time, those that come meanwhile coalesce into one more (BUG-115: a
  /// sync sends an event per change, hundreds in a row).
  Future<void> _refreshSourcesOnce() async {
    if (_sourcesBusy) {
      _sourcesDirty = true;
      return;
    }
    _sourcesBusy = true;
    do {
      _sourcesDirty = false;
      try {
        await refreshSources();
        await _dropLeftDownloads();
        _scanArrived();
      } catch (_) {
        // The next change or the Sources screen reads them again.
      }
      try {
        // A profile made, renamed or deleted on another device (SYNC-009).
        await profileControl.refresh();
      } catch (_) {
        // The next change reads them again.
      }
    } while (_sourcesDirty);
    _sourcesBusy = false;
  }

  /// Sources read so far whose downloads were not dropped yet. Kept apart
  /// from [_managed]: any read may be the first without a removed source.
  final Set<String> _withDownloads = {};

  /// BUG-234: a source removed on another device leaves its downloads here
  /// as one removed by [deleteSource] does.
  Future<void> _dropLeftDownloads() async {
    final gone = _withDownloads.difference({for (final m in _managed) m.id});
    if (gone.isEmpty) return;
    try {
      await offline?.sourceRemoved();
      _withDownloads.removeAll(gone);
    } catch (e) {
      // The next change or the next start deletes them.
      debugPrint('Downloads of removed sources not deleted: $e');
    }
  }

  /// Sources scanned here because they came with sync, and whether they had
  /// a password then: one that came first without it is tried again.
  final Map<String, bool> _arrived = {};

  /// Scans and watches the sources another device handed over (BUG-155), so
  /// their media show up without a restart: those that sync and were never
  /// scanned here. Told by their state, not by a difference of two lists: a
  /// source may come between two reads.
  void _scanArrived() {
    if (_scanRunning) return; // Called again when it ends.
    final next = _managed
        .where(
          (s) =>
              s.sync != SourceSyncMode.off &&
              s.enabled &&
              s.status.lastScanFinishedAt == null &&
              (!sessionScans.containsKey(s.id) ||
                  (s.hasPassword && _arrived[s.id] == false)) &&
              _sources.any(
                (m) => m.id == s.id && _scannable(m, explicit: false),
              ),
        )
        .firstOrNull;
    if (next == null) return;
    if (!_arrived.containsKey(next.id)) {
      unawaited(startWatching(scanOnStart: false));
    }
    _arrived[next.id] = next.hasPassword;
    if (next.type == SourceType.kinolune) _strangers.add(next.id);
    unawaited(
      _scanAsArrived(next.id).then((_) {
        if (next.type == SourceType.kinolune) _lookAgain(next.id);
      }),
    );
  }

  /// First scans of sources of the other devices that run now, and when the
  /// last one ended.
  int _arriving = 0;
  DateTime? _arrivedUntil;

  Future<void> _scanAsArrived(String id) async {
    _arriving++;
    try {
      await scan(sourceId: id);
    } finally {
      _arriving--;
      _arrivedUntil = DateTime.now();
    }
  }

  /// BUG-654: a title [addedAt] then came with a source the person has had
  /// on another device: it is not new to them.
  bool cameWithSource(DateTime? addedAt) {
    final until = _arrivedUntil;
    return _arriving > 0 ||
        addedAt != null && until != null && !addedAt.isAfter(until);
  }

  /// Waits before the next look at an own server that came with sync.
  final Map<String, Timer> _looks = {};

  /// SRV-029: an own server reaches the other devices while the person still
  /// chooses its folders, and this device may not be let in yet (it asks
  /// again a minute after a refusal). So it is looked at a few times more,
  /// until the films are there and no more come; then the usual rounds do.
  void _lookAgain(String id, [int round = 0]) {
    if (round >= arrivedLooks.length || _looks.containsKey(id)) return;
    // Refused twice more: now it is an error like any other.
    if (round >= 2 && _strangers.remove(id)) notifyListeners();
    final before = _filesOf(id);
    _looks[id] = Timer(arrivedLooks[round], () async {
      final m = managedSource(id);
      if (m != null && m.enabled) await _scanAsArrived(id);
      _looks.remove(id);
      final now = _filesOf(id);
      if (m != null && (now == 0 || now != before)) _lookAgain(id, round + 1);
    });
  }

  /// As after a sync event.
  @visibleForTesting
  Future<void> arrivedForTest() => _refreshSourcesOnce();

  /// Files the last scan of a source found.
  final Map<String, int> _filesFound = {};
  int _filesOf(String id) => _filesFound[id] ?? 0;

  @visibleForTesting
  static List<Duration> arrivedLooks = const [
    Duration(seconds: 65),
    Duration(minutes: 2),
    Duration(minutes: 3),
    Duration(minutes: 5),
    Duration(minutes: 5),
  ];

  void _onSyncEvent(SyncEvent e) {
    switch (e.kind) {
      case SyncEventKind.libraryChanged:
        _libraryChangedElsewhere();
        // A source (SYNC-010) or profile (SYNC-009) added, edited or
        // removed on another device.
        if (joined) {
          unawaited(_refreshSourcesOnce());
        } else {
          _changedWhileJoining = true;
        }
      case SyncEventKind.devicesChanged ||
          SyncEventKind.paired ||
          SyncEventKind.inviteClosed:
        _setupNotAgain();
        notifyListeners();
      case SyncEventKind.cloudPending ||
          SyncEventKind.pairingFailed ||
          SyncEventKind.playback ||
          SyncEventKind.takeover ||
          SyncEventKind.input ||
          SyncEventKind.music ||
          SyncEventKind.joinRequests ||
          SyncEventKind.uploads ||
          SyncEventKind.uploadCancel ||
          SyncEventKind.twitchWatch ||
          SyncEventKind.remote ||
          SyncEventKind.remoteAway ||
          SyncEventKind.joinAway ||
          SyncEventKind.newDevices ||
          SyncEventKind.reconnecting:
        break;
    }
  }

  /// Follows the auto-scan sources (LIB-005): new and removed files show up
  /// in the library on their own, network shares are rescanned on a timer.
  /// With [scanOnStart] every source is scanned once now (changes made
  /// while the app was closed). Restarted when the sources change.
  Future<void> startWatching({bool scanOnStart = true}) async {
    final lib = library;
    if (_recognitionSub == null && lib is LibraryAutoRecognition) {
      _recognitionSub = (lib as LibraryAutoRecognition).recognitionStatusChanges
          .listen((s) {
            final checked = s.lastCheck != recognitionStatus.value?.lastCheck;
            recognitionStatus.value = s;
            // The first file put into the own folder brings it into the lists.
            if (checked) unawaited(_lookAtOwnFolder());
          });
    }
    try {
      await library.startWatching(scanOnStart: scanOnStart);
    } catch (e) {
      // The library still works; manual scans stay available.
      debugPrint('Library watcher not started: $e');
    }
  }

  Future<void> refreshSources() async {
    _sources = await library.sources();
    // UI-076: before the manager is open there is nothing to ask;
    // [initRest] reads it then.
    if (sourceManager case LateSourceManager(opened: false)) {
      notifyListeners();
      return;
    }
    await _loadManaged();
    notifyListeners();
  }

  Future<void> _loadManaged() async {
    await _lookAtOwnFolder();
    try {
      _managed = await sourceManager.list();
      _withDownloads.addAll(_managed.map((m) => m.id));
      _managedError = null;
    } catch (e) {
      _managedError = e;
    }
    _managedRead = true;
    driveDiscs.keepSources(_managed.map((m) => m.id));
  }

  ManagedSource? managedSource(String id) =>
      _managed.where((s) => s.id == id).firstOrNull;

  /// Adds a source through [sourceManager]. Its password stays in the
  /// core's secret store only (LIB-018): the core reads the share itself.
  /// With [check] one that cannot be opened is not added, the reason is
  /// thrown.
  Future<ManagedSource> createSource(
    SourceDraft draft, {
    bool check = false,
  }) async {
    if (draft.scanIntoLibrary) _refuseOverlap(draft);
    if (!check) return _addSource(draft);
    final known = {for (final s in await sourceManager.list()) s.id};
    // BUG-793: one that fails must leave no removal behind, which would
    // take the same share from the person's other devices.
    var added = await sourceManager.create(draft.withSync(SourceSyncMode.off));
    if (await sourceTrouble(added.id) case final trouble?) {
      if (!known.contains(added.id)) {
        await sourceManager.delete(added.id);
        await removeSource(added.id);
      }
      throw trouble;
    }
    if (draft.sync != SourceSyncMode.off) {
      // As the check left it: it may have learnt the key of the server.
      final now = (await sourceManager.list()).firstWhere(
        (m) => m.id == added.id,
        orElse: () => added,
      );
      added = await sourceManager.update(
        added.id,
        draftOf(now).withSync(draft.sync),
      );
    }
    return _added(added);
  }

  /// Why the source cannot be opened now, or null.
  Future<SourceException?> sourceTrouble(String id) async {
    try {
      final status = await sourceManager
          .check(id)
          .timeout(const Duration(seconds: 12));
      if (status.online != false) return null;
      final why = status.currentError;
      return why == null
          ? const SourceException(SourceErrorCode.unreachable)
          : SourceException(classifySourceMessage(why), why);
    } on TimeoutException {
      return const SourceException(SourceErrorCode.timedOut);
    } on SourceException catch (e) {
      return e;
    }
  }

  /// Throws when a library source other than [except] (the one being
  /// edited) holds the folder of [draft] or lies in it, or is the very
  /// server of it (BUG-510).
  void _refuseOverlap(SourceDraft draft, {String? except}) {
    for (final m in _managed) {
      if (m.id == except || !m.scanIntoLibrary) continue;
      final how = networkOverlap(
        m,
        type: draft.type,
        address: draft.address,
        username: draft.username,
        lanName: draft.lanName,
        altAddresses: draft.altAddresses,
      );
      if (how == null) continue;
      throw SourceException(
        how == SourceOverlap.within
            ? SourceErrorCode.alreadyAdded
            : SourceErrorCode.holdsAdded,
        m.name,
      );
    }
    if (_sourceHolding(draft, except: except).$1 != null) {
      throw SourceException(SourceErrorCode.alreadyAdded, draft.address);
    }
    if (_sourceInside(draft, except: except) case final inner?) {
      throw SourceException(
        SourceErrorCode.holdsAdded,
        displayLocalPath(inner.address),
      );
    }
  }

  Future<ManagedSource> _addSource(SourceDraft draft) async =>
      _added(await sourceManager.create(draft));

  Future<ManagedSource> _added(ManagedSource added) async {
    await refreshSources();
    // The add dialog scans the new source itself.
    unawaited(startWatching(scanOnStart: false));
    return added;
  }

  /// The library source whose folder is the local folder of [draft] or
  /// holds it: added once more, every file would be there twice (BUG-217).
  /// `same`: it is that very folder.
  (ManagedSource?, {bool same}) _sourceHolding(
    SourceDraft draft, {
    String? except,
  }) {
    if (draft.type != SourceType.local) return (null, same: false);
    final folder = _plainFolder(draft.address);
    for (final m in _libraryFolders) {
      if (m.id == except) continue;
      final root = _plainFolder(m.address);
      if (p.equals(root, folder)) return (m, same: true);
      if (p.isWithin(root, folder)) return (m, same: false);
    }
    return (null, same: false);
  }

  /// The library source whose folder lies in the local folder of [draft]:
  /// with both, every file of the inner one would be there twice
  /// (BUG-234).
  ManagedSource? _sourceInside(SourceDraft draft, {String? except}) {
    if (draft.type != SourceType.local) return null;
    final folder = _plainFolder(draft.address);
    return _libraryFolders
        .where(
          (m) => m.id != except && p.isWithin(folder, _plainFolder(m.address)),
        )
        .firstOrNull;
  }

  Iterable<ManagedSource> get _libraryFolders =>
      _managed.where((m) => m.type == SourceType.local && m.scanIntoLibrary);

  /// iOS calls one folder both `/var/…` and `/private/var/…`.
  static String _plainFolder(String address) =>
      displayLocalPath(address).replaceFirst(RegExp('^/private/var/'), '/var/');

  /// BUG-216: sources whose folder iOS keeps at another path now, and the
  /// folders of the Twitch archive (BUG-262). The runner is told of a folder
  /// only when all that is known to use it has the new path: until then
  /// every start brings the move again.
  Future<void> _followMovedFolders() async {
    if (movedFolders.isEmpty) return;
    final done = Map.of(movedFolders);
    final sources = <String>{};
    for (final m in List.of(_managed)) {
      if (m.type != SourceType.local) continue;
      final was = displayLocalPath(m.address);
      final now = movedFolders[was];
      if (now == null) continue;
      sources.add(was);
      try {
        await sourceManager.update(m.id, draftOf(m, address: now));
      } catch (e) {
        done.remove(was);
        debugPrint('Source ${m.id} is not at its new folder: $e');
      }
    }
    if (!await _followArchiveFolders(done)) {
      // The archive may keep files in the folders no source has.
      done.removeWhere((was, _) => !sources.contains(was));
    }
    if (done.isNotEmpty) await FolderAccess.instance.followed(done);
    await _loadManaged();
  }

  /// Moves the folders of Twitch downloads and recordings along; one that
  /// could not be saved leaves [done]. False when the archive cannot say
  /// where they are (a full build signed out of Twitch).
  Future<bool> _followArchiveFolders(Map<String, String> done) async {
    final archive = twitchArchive;
    if (archive == null) return !AppFlavor.twitchArchive;
    final TwitchArchiveSettings s;
    try {
      s = await archive.settings();
    } catch (e) {
      debugPrint('Twitch folders not read: $e');
      return false;
    }
    final downloads = displayLocalPath(s.downloadsDir);
    final recordings = displayLocalPath(s.recordingsDir);
    final next = s.copyWith(
      downloadsDir: movedFolders[downloads],
      recordingsDir: movedFolders[recordings],
    );
    if (next.downloadsDir == s.downloadsDir &&
        next.recordingsDir == s.recordingsDir) {
      return true;
    }
    try {
      await archive.setSettings(next);
    } catch (e) {
      done
        ..remove(downloads)
        ..remove(recordings);
      debugPrint('Twitch folders are not at their new place: $e');
    }
    return true;
  }

  /// Whether another source or the Twitch archive uses the folder [path] of
  /// the removed source [gone]: then the app still needs access to it.
  Future<bool> _folderInUse(String path, {required String gone}) async {
    if (_managed.any(
      (m) =>
          m.id != gone &&
          m.type == SourceType.local &&
          displayLocalPath(m.address) == path,
    )) {
      return true;
    }
    try {
      final s = await twitchArchive?.settings();
      return s != null &&
          [
            s.downloadsDir,
            s.recordingsDir,
          ].map(displayLocalPath).contains(path);
    } catch (e) {
      debugPrint('Twitch folders not read: $e');
      return true;
    }
  }

  /// A Jellyfin or Emby server was signed in to and added by [jellyfin]
  /// (NET-014, NET-015), a Plex server by [plex] (NET-012) or a Nextcloud
  /// by [nextcloud] (NET-025):
  /// shows it like [createSource] does. One that is there already, with the
  /// same account, is not kept twice (BUG-510).
  Future<ManagedSource> addedMediaServer(ManagedSource added) async {
    final isNew = managedSource(added.id) == null;
    final twin = isNew && added.scanIntoLibrary
        ? _managed
              .where(
                (m) =>
                    m.scanIntoLibrary &&
                    networkOverlap(
                          m,
                          type: added.type,
                          address: added.address,
                          username: added.username,
                          altAddresses: added.altAddresses,
                        ) ==
                        SourceOverlap.within,
              )
              .firstOrNull
        : null;
    if (twin != null) {
      await deleteSource(added.id);
      throw SourceException(SourceErrorCode.alreadyAdded, twin.name);
    }
    await refreshSources();
    unawaited(startWatching(scanOnStart: false));
    // BUG-640: signed in again, and the old error goes at once. BUG-717: and
    // the films come without another press.
    if (!isNew) {
      _forgetOldWayIn(added.id);
      unawaited(
        _checkAgain(added.id).then((_) {
          if (added.scanIntoLibrary) return scan(sourceId: added.id);
        }),
      );
    }
    return added;
  }

  Future<void> _checkAgain(String id) async {
    try {
      await checkSource(id);
    } on SourceException {
      // The result is in the source status.
    }
  }

  /// After a scan of Jellyfin, Emby or Plex (NET-013) source [id]: the
  /// server's resume positions, watched marks and favorites go into the
  /// library. Failures are logged: the next scan tries again.
  Future<void> _importServerState(String id) async {
    final link = jellyfin;
    final type = managedSource(id)?.type;
    if (link == null || type == null) return;
    if (!type.mediaServer && !type.plexServer) return;
    try {
      if (await link.importUserData(id) > 0) _libraryChangedElsewhere();
    } catch (e) {
      debugPrint('Jellyfin state of source $id not imported: $e');
    }
  }

  /// Saves edited settings; [SourceDraft.password] null keeps the password,
  /// empty removes it. The watcher follows the new auto-scan setting.
  /// A new folder, or one that goes into the library now, must not overlap
  /// another source (BUG-234); sources that overlap since before can still
  /// be edited.
  ///
  /// [check]: another password or address is tried first. One that does not
  /// open is thrown and what was there stays: a mistyped password used to
  /// replace the good one, here and on the other devices (BUG-480).
  Future<ManagedSource> updateSource(
    String id,
    SourceDraft draft, {
    bool check = false,
  }) async {
    final before = managedSource(id);
    if (draft.scanIntoLibrary &&
        (before == null ||
            !before.scanIntoLibrary ||
            !p.equals(
              _plainFolder(before.address),
              _plainFolder(draft.address),
            ))) {
      _refuseOverlap(draft, except: id);
    }
    final otherWayIn = before != null && _otherWayIn(before, draft);
    if (check && otherWayIn) {
      try {
        await sourceManager
            .tryUpdate(id, draft)
            .timeout(const Duration(seconds: 12));
      } on TimeoutException {
        throw const SourceException(SourceErrorCode.timedOut);
      }
    }
    final saved = await sourceManager.update(id, draft);
    final corrected = otherWayIn && saved.scanIntoLibrary;
    // Before anything is awaited: a scan of it may end meanwhile.
    if (corrected) _forgetOldWayIn(id);
    await refreshSources();
    unawaited(startWatching(scanOnStart: false));
    // BUG-474: a source that is not in the library is not read into it, and
    // one that comes back brings its titles at once.
    if (corrected ||
        (saved.scanIntoLibrary && before?.scanIntoLibrary == false)) {
      unawaited(scan(sourceId: id));
    }
    return saved;
  }

  /// Whether [draft] reaches the source differently than [m] did.
  static bool _otherWayIn(ManagedSource m, SourceDraft draft) =>
      draft.password != null ||
      draft.sshPrivateKey != null ||
      _plainFolder(draft.address) != _plainFolder(m.address) ||
      (draft.username ?? '') != (m.username ?? '') ||
      draft.tlsPin != m.tlsPin ||
      draft.sshHostKey != m.sshHostKey ||
      draft.smb.domain != m.smb.domain ||
      draft.smb.version != m.smb.version ||
      draft.smb.encryption != m.smb.encryption ||
      draft.smb.signingRequired != m.smb.signingRequired;

  /// Sources corrected while a scan of them ran: what that scan says about
  /// the old way in is not kept, and they are scanned once more (BUG-422).
  final _correctedInScan = <String>{};

  /// Sources removed while a scan runs: its end says nothing about them
  /// (BUG-732).
  final _removedInScan = <String>{};

  void _forgetOldWayIn(String id) {
    forgetScanResult(id);
    if (scanningSources.contains(id)) {
      _correctedInScan.add(id);
      _scanQueue.add(id);
    }
  }

  /// Moves SMB passwords that app versions before LIB-018 kept in
  /// [secureStore] (`smb_password_<id>`) into the core's secret store, once,
  /// then deletes the old copy. A source that already has a password in
  /// the core keeps it; the old copy is only deleted. On the reduced
  /// manager (no core secret store) nothing is moved or deleted.
  Future<void> migrateLegacySmbPasswords() async {
    if (sourceManager.reduced || !sourceManager.canEdit) return;
    for (final m in _managed) {
      if (m.type != SourceType.smb) continue;
      // LIB-015: a source imported from the v0 library in this start had
      // its password under the v0 id; the core id comes second.
      final keys = [
        if (v0SourceIds[m.id] case final v0?) SecureStore.smbPassword(v0),
        SecureStore.smbPassword(m.id),
      ];
      final found = <String>[];
      String? old;
      try {
        for (final key in keys) {
          final value = await secureStore.read(key);
          if (value == null) continue;
          found.add(key);
          if (old == null || old.isEmpty) old = value;
        }
      } catch (e) {
        debugPrint('Old SMB password of source ${m.id} not readable: $e');
        continue;
      }
      if (old == null) continue;
      try {
        if (!m.hasPassword && old.isNotEmpty) {
          await sourceManager.update(m.id, draftOf(m, password: old));
        }
        for (final key in found) {
          await secureStore.write(key, null);
        }
      } catch (e) {
        // Kept for the next start.
        debugPrint('SMB password of source ${m.id} not migrated: $e');
      }
    }
    await _loadManaged();
  }

  /// Removes a source: its settings and password, then its library items
  /// and the copies downloaded from it.
  Future<void> deleteSource(String id) async {
    final gone = managedSource(id);
    if (_scanRunning) _removedInScan.add(id);
    try {
      await sourceManager.delete(id);
    } catch (_) {
      _removedInScan.remove(id);
      rethrow;
    }
    if (gone != null && gone.type == SourceType.local) {
      final path = displayLocalPath(gone.address);
      if (!await _folderInUse(path, gone: id)) {
        await FolderAccess.instance.forget(path);
      }
    }
    if (gone != null && gone.type == SourceType.playlist) {
      await PickedPlaylists.instance.forget(playlistDisplay(gone.address));
    }
    await removeSource(id);
    try {
      await offline?.sourceRemoved();
      _withDownloads.remove(id);
    } catch (e) {
      // The next start deletes them.
      debugPrint('Downloads of source $id not deleted: $e');
    }
  }

  /// Checks a source; the new status is in [managedSources].
  Future<SourceStatusInfo> checkSource(String id) async {
    if (managedSource(id)?.type == SourceType.local) await reopenFolders();
    try {
      return await sourceManager.check(id);
    } finally {
      await refreshSources();
    }
  }

  Future<SpeedResult> speedTest(String id, {int maxSeconds = 10}) async {
    try {
      return await sourceManager.speedTest(id, maxSeconds: maxSeconds);
    } finally {
      await refreshSources();
    }
  }

  /// Whether a full scan includes [s]: not for browse-only sources nor for
  /// kinds the scan cannot read yet (WebDAV).
  bool _scannable(MediaSource s, {required bool explicit}) {
    final m = managedSource(s.id);
    if (m == null) return true;
    if (!m.type.indexable) return false;
    return explicit || m.scanIntoLibrary;
  }

  Future<MediaSource> addSource(MediaSource s) async {
    final added = await library.addSource(s);
    await refreshSources();
    // The add dialog scans the new source itself.
    unawaited(startWatching(scanOnStart: false));
    return added;
  }

  Future<void> removeSource(String id) async {
    await library.removeSource(id);
    await refreshSources();
    unawaited(startWatching(scanOnStart: false));
  }

  /// Sources asked for while another scan ran (BUG-228).
  final _scanQueue = <String>{};

  /// Why the last scan of source [id] here failed, as long as it is so. A
  /// server that was not there may be back: a check that went well after the
  /// scan says so, or the monitor, which saw it come back. The monitor alone
  /// is not enough: it asks for the port only (BUG-454).
  String? scanErrorOf(String id) {
    final scan = sessionScans[id];
    final error = scan?.error;
    if (scan == null || error == null || waitsToBeLetIn(id)) return null;
    if (!const {
      SourceErrorCode.unreachable,
      SourceErrorCode.timedOut,
    }.contains(classifySourceMessage(error))) {
      return error;
    }
    final seen = availability.ofSource(id);
    final status = managedSource(id)?.status;
    final back = [
      if (seen?.status.isUp ?? false) seen?.since,
      if (status?.online ?? false) status?.checkedAt,
    ].any((at) => at != null && at.isAfter(scan.at));
    return back ? null : error;
  }

  /// BUG-700: the own server [id] came from another device and has not let
  /// this one in yet. It refuses as if the password were wrong, and asks to be
  /// asked again in a minute, which happens by itself: nothing is to be done.
  bool waitsToBeLetIn(String id) {
    final error = sessionScans[id]?.error;
    return error != null &&
        _strangers.contains(id) &&
        classifySourceMessage(error) == SourceErrorCode.authFailed;
  }

  /// Own servers that have just come and may not know this device; until it
  /// was asked twice again.
  final _strangers = <String>{};

  /// Whether every source scanned in this run was read without an error after
  /// [at], and there is one.
  bool scannedWellSince(DateTime? at) =>
      at != null &&
      sessionScans.isNotEmpty &&
      sessionScans.values.every((s) => s.error == null && s.at.isAfter(at));

  /// Forgets how the last scan of source [id] ended: it was corrected, and
  /// the old failure says nothing about it any more (BUG-405).
  void forgetScanResult(String id) {
    if (sessionScans.remove(id) == null) return;
    // Its error is not left in the line of the scan either.
    if (!_scanRunning &&
        _scan?.error != null &&
        sessionScans.values.every((s) => s.error == null)) {
      _scan = null;
    }
    notifyListeners();
  }

  /// Scans one source or all of them; progress is published via [scanProgress].
  /// One scan at a time: a source asked for during another waits its turn.
  Future<void> scan({String? sourceId}) async {
    if (_scanRunning) {
      if (sourceId != null && !scanningSources.contains(sourceId)) {
        _scanQueue.add(sourceId);
      }
      return;
    }
    final targets = sourceId == null
        ? _sources.where((s) => _scannable(s, explicit: false)).toList()
        : _sources
              .where((s) => s.id == sourceId && _scannable(s, explicit: true))
              .toList();
    if (sourceId != null && targets.isEmpty) return;
    _scanRunning = true;
    scanningSources.addAll(targets.map((s) => s.id));
    _scan = const ScanProgress(phase: ScanPhase.connecting);
    notifyListeners();
    final errors = <String>[];
    var found = 0;
    try {
      if (targets.any((s) => managedSource(s.id)?.type == SourceType.local)) {
        await reopenFolders();
      }
      for (final s in targets) {
        if (_removedInScan.contains(s.id)) {
          scanningSources.remove(s.id);
          continue;
        }
        String? sourceError;
        // The source that did not let in or answer (BUG-230): told before the
        // last update, which has no error of its own then.
        String? refused;
        String? failed;
        try {
          await for (final p in library.scan(sourceId: s.id)) {
            _scan = p;
            sourceError ??= p.error;
            if (p.phase == ScanPhase.connecting) refused ??= p.error;
            if (p.isDone) {
              found += p.filesFound;
              _filesFound[s.id] = p.filesFound;
              if (p.error != null) {
                failed = '${s.name}: ${p.error}';
              } else {
                // The core has put the source's name in front.
                failed = refused;
              }
            }
            notifyListeners();
          }
        } catch (e) {
          // One that cannot be opened does not stop the others (BUG-454).
          sourceError ??= '$e';
          failed = '${s.name}: $e';
        }
        scanningSources.remove(s.id);
        if (_removedInScan.contains(s.id)) {
          _correctedInScan.remove(s.id);
          continue;
        }
        // Corrected meanwhile: its turn comes again, with the new way in.
        if (_correctedInScan.remove(s.id)) continue;
        if (failed != null) errors.add(failed);
        sessionScans[s.id] = (at: DateTime.now(), error: sourceError);
        // The monitor's last look may be older than this scan: it looks again
        // when the two say different things (BUG-454).
        final seen = availability.ofSource(s.id)?.status;
        if (seen != null && seen.isUp != (sourceError == null)) {
          availability.retry('source:${s.id}');
        }
        if (sourceError == null) await _importServerState(s.id);
      }
    } catch (e) {
      errors.add('$e');
    }
    _scanRunning = false;
    scanningSources.clear();
    _correctedInScan.clear();
    _removedInScan.clear();
    await _loadManaged();
    _scan = ScanProgress(
      phase: ScanPhase.done,
      filesFound: found,
      processed: found,
      total: found,
      error: errors.isEmpty ? null : errors.join('\n'),
    );
    notifyListeners();
    // One removed meanwhile starts nothing: on to the next.
    while (!_scanRunning && _scanQueue.isNotEmpty) {
      final next = _scanQueue.first;
      _scanQueue.remove(next);
      unawaited(scan(sourceId: next));
    }
    _scanArrived();
  }

  Future<String?> tmdbKey() async {
    final key = await secureStore.read(SecureStore.tmdbKey);
    await _useMissed(_tmdb, () => _useTmdbKey(key));
    return key;
  }

  Future<void> setTmdbKey(String? key) async {
    final k = (key == null || key.trim().isEmpty) ? null : key.trim();
    await secureStore.write(SecureStore.tmdbKey, k);
    await library.setTmdbApiKey(k);
    notifyListeners();
  }

  /// The user's own TheTVDB key (and subscriber PIN) and personal
  /// Fanart.tv key (META-012).
  Future<({String? tvdb, String? tvdbPin, String? fanart})>
  extraProviderKeys() async {
    final keys = (
      tvdb: await secureStore.read(SecureStore.tvdbKey),
      tvdbPin: await secureStore.read(SecureStore.tvdbPin),
      fanart: await secureStore.read(SecureStore.fanartKey),
    );
    await _useMissed(_tvdbAndFanart, () => _useExtraKeys(keys));
    return keys;
  }

  Future<void> setExtraProviderKeys({
    String? tvdb,
    String? tvdbPin,
    String? fanart,
  }) async {
    String? clean(String? k) =>
        (k == null || k.trim().isEmpty) ? null : k.trim();
    final (t, p, f) = (clean(tvdb), clean(tvdbPin), clean(fanart));
    await secureStore.write(SecureStore.tvdbKey, t);
    await secureStore.write(SecureStore.tvdbPin, p);
    await secureStore.write(SecureStore.fanartKey, f);
    final lib = library;
    if (lib is RustLibrary) {
      await lib.setExtraProviderKeys(tvdb: t, tvdbPin: p, fanart: f);
    }
    notifyListeners();
  }

  /// AniDB is asked only from desktops (META-011): it counts limits per
  /// device and account, and ed2k hashing is a desktop job.
  static bool get anidbAvailable =>
      Platform.isLinux || Platform.isMacOS || Platform.isWindows;

  /// The user's AniDB account from the secure store (META-011).
  Future<({String? user, String? password})> anidbAccount() async {
    final account = (
      user: await secureStore.read(SecureStore.anidbUser),
      password: await secureStore.read(SecureStore.anidbPassword),
    );
    await _useMissed(_anidb, () => _useAnidbAccount(account));
    return account;
  }

  /// Saves (or, empty, removes) the AniDB account; the password goes only
  /// to the secure store and the core, never to logs.
  Future<void> setAnidbAccount({String? user, String? password}) async {
    final u = user?.trim();
    final name = (u == null || u.isEmpty) ? null : u;
    final pass = (name == null || password == null || password.isEmpty)
        ? null
        : password;
    await secureStore.write(SecureStore.anidbUser, pass == null ? null : name);
    await secureStore.write(SecureStore.anidbPassword, pass);
    final lib = library;
    if (lib is RustLibrary) {
      await lib.setAnidbAccount(user: name, password: pass);
    }
    notifyListeners();
  }

  /// Metadata languages offered in Settings (UI-016).
  static const metadataLanguages = ['en-US', 'ru-RU', 'uk-UA'];

  static String? _metadataLanguage(String? tag) =>
      metadataLanguages.contains(tag) ? tag : null;

  /// The language provider metadata is fetched in: the one chosen in
  /// Settings, else the UI language (UI-024).
  String get effectiveMetadataLanguage =>
      metadataLanguage.value ??
      metadataLanguageFor(locale.value ?? systemLocale());

  /// Stored metadata in another language is fetched again on the next scan.
  Future<void> _syncMetadataLanguage() =>
      library.setMetadataLanguage(effectiveMetadataLanguage);

  /// Sets the metadata language; null follows the UI language.
  Future<void> setMetadataLanguage(String? tag) async {
    metadataLanguage.value = _metadataLanguage(tag);
    await _syncMetadataLanguage();
    await preferences.write(
      Preferences.metadataLanguage,
      metadataLanguage.value,
    );
    _recordUiSetting(Preferences.metadataLanguage, metadataLanguage.value);
  }

  Future<void> setLocale(Locale? value) async {
    locale.value = value;
    await _syncMetadataLanguage();
    final tag = value == null ? null : localeTag(value);
    await preferences.write(Preferences.locale, tag);
    _recordUiSetting(Preferences.locale, tag);
  }

  Future<void> setSubtitleSettings(SubtitleSettings value) async {
    subtitleSettings.value = value;
    await preferences.write(
      Preferences.subtitleSettings,
      jsonEncode(value.toJson()),
    );
  }

  /// Subtitle and audio tracks and delays remembered for a series (the
  /// show id) in the active profile (PLAY-007, PLAY-004).
  Future<TrackMemory?> subtitleMemory(String series) async {
    final raw = await preferences.read(
      Preferences.subtitleSeries(series, profile: _playbackProfile),
    );
    return raw == null ? null : TrackMemory.fromJson(_json(raw));
  }

  Future<void> saveSubtitleMemory(String series, TrackMemory memory) =>
      preferences.write(
        Preferences.subtitleSeries(series, profile: _playbackProfile),
        jsonEncode(memory.toJson()),
      );

  static Object? _json(String? raw) {
    if (raw == null) return null;
    try {
      return jsonDecode(raw);
    } on FormatException {
      return null;
    }
  }

  /// Whether a takeover by another device pauses playback here (SYNC-003).
  Future<void> setPauseOnTakeover(bool value) async {
    handoff.pauseOnTakeover.value = value;
    await preferences.write(Preferences.takeoverPause, value ? null : 'false');
    _recordUiSetting(Preferences.takeoverPause, value ? null : 'false');
  }

  Future<void> setShowTwitch(bool value) async {
    showTwitch.value = value;
    await preferences.write(Preferences.showTwitch, value ? 'true' : null);
    _recordUiSetting(Preferences.showTwitch, value ? 'true' : null);
  }

  Future<void> setTwitchChatPauseAnimations(bool value) async {
    twitchChatPauseAnimations.value = value;
    await preferences.write(
      Preferences.twitchChatPauseAnimations,
      value ? 'true' : null,
    );
    _recordUiSetting(
      Preferences.twitchChatPauseAnimations,
      value ? 'true' : null,
    );
  }

  /// Reads the open «Дополнительно» groups. The old single switch
  /// (UI-041) moves over once: 'true' opens every group, so nothing the
  /// user saw disappears; 'false' or absent opens none (ADR-0232). Runs on
  /// every start, so a value a phone of an older build hands over with the
  /// new-device setup is moved too.
  Future<void> _loadAdvancedSettingsGroups() async {
    final names = SettingsGroup.values.asNameMap();
    final stored = await preferences.read(Preferences.settingsAdvancedGroups);
    var open = {for (final n in (stored ?? '').split(',')) ?names[n.trim()]};
    final legacy = await preferences.read(Preferences.settingsAdvanced);
    if (legacy != null) {
      if (legacy == 'true') open = SettingsGroup.values.toSet();
      await preferences.write(Preferences.settingsAdvanced, null);
      await _writeAdvancedSettingsGroups(open);
    }
    advancedSettingsGroups.value = Set.unmodifiable(open);
  }

  Future<void> _writeAdvancedSettingsGroups(Set<SettingsGroup> open) =>
      preferences.write(
        Preferences.settingsAdvancedGroups,
        open.isEmpty
            ? null
            : [
                for (final g in SettingsGroup.values)
                  if (open.contains(g)) g.name,
              ].join(','),
      );

  /// Opens or closes «Дополнительно» of one Settings group; the others
  /// stay as they are (ADR-0232).
  Future<void> setAdvancedSettings(SettingsGroup group, bool open) async {
    final next = {...advancedSettingsGroups.value};
    open ? next.add(group) : next.remove(group);
    advancedSettingsGroups.value = Set.unmodifiable(next);
    await _writeAdvancedSettingsGroups(next);
  }

  /// Opens or closes «Дополнительно» in every group at once (what the old
  /// single switch did): for tests and the developer paths that need every
  /// rare section on screen.
  Future<void> setShowAdvancedSettings(bool value) async {
    final next = value ? SettingsGroup.values.toSet() : <SettingsGroup>{};
    advancedSettingsGroups.value = Set.unmodifiable(next);
    await _writeAdvancedSettingsGroups(next);
  }

  Future<void> setSidebarCollapsed(bool value) async {
    sidebarCollapsed.value = value;
    await preferences.write(
      Preferences.sidebarCollapsed,
      value ? 'true' : null,
    );
  }

  Future<void> setNavSidebar(bool value) async {
    navSidebar.value = value;
    await preferences.write(Preferences.navSidebar, value ? 'true' : null);
  }

  Future<void> setHideSpoilers(bool value) async {
    hideSpoilers.value = value;
    await preferences.write(Preferences.hideSpoilers, value ? 'true' : null);
    _recordUiSetting(Preferences.hideSpoilers, value ? 'true' : null);
  }

  /// «Приглушать просмотренное» (UI-068); the cards change at once.
  Future<void> setDimWatched(bool value) async {
    dimWatched.value = value;
    await preferences.write(Preferences.dimWatched, value ? null : 'false');
    _recordUiSetting(Preferences.dimWatched, value ? null : 'false');
  }

  /// «Просмотренное в конце списка» (UI-069); open lists re-sort at once.
  Future<void> setWatchedLast(bool value) async {
    watchedLast.value = value;
    await preferences.write(Preferences.watchedLast, value ? 'true' : null);
    _recordUiSetting(Preferences.watchedLast, value ? 'true' : null);
  }

  Future<void> setSshRsaKeys(bool value) async {
    sshRsaKeys.value = value;
    sourceManager.setSshRsaAllowed(value);
    await preferences.write(Preferences.sshRsaKeys, value ? null : 'false');
  }

  Future<void> setLyricsOnline(bool value) async {
    lyricsOnline.value = value;
    await preferences.write(Preferences.lyricsOnline, value ? null : 'false');
  }

  /// «Учитывать мои просмотры» of the active profile (LIB-032, DSN-018).
  Future<void> setRecommendationsEnabled(bool value) =>
      forYou.setEnabled(value);

  /// Palette for comparison (DSN-036); null = the default palette. Every
  /// screen is redrawn with it at once.
  Future<void> setDesignPalette(String? name) async {
    designPalette.value = name;
    await preferences.write(Preferences.designPalette, name);
  }

  /// «Уменьшить прозрачность» (DSN-030, DSN-031); the glass changes at
  /// once.
  Future<void> setReduceTransparencyMode(ReduceTransparencyMode mode) async {
    reduceTransparencyMode.value = mode;
    // What was measured before this choice does not stand against it.
    await tvMode.quality.forget();
    await preferences.write(Preferences.reduceTransparency, mode.preference);
  }

  Future<void> setContinuousPlayback(bool value) async {
    continuousPlayback.value = value;
    await preferences.write(
      Preferences.continuousPlayback,
      value ? null : 'false',
    );
    _recordUiSetting(Preferences.continuousPlayback, value ? null : 'false');
  }

  /// «Тактильная отдача» (UI-062). The switch row plays its own click
  /// before the change; turning haptics on plays the «on» click after it,
  /// when it can be felt.
  Future<void> setHapticsEnabled(bool value) async {
    haptics.enabled.value = value;
    if (value) haptics.fire(HapticEvent.toggleOn);
    await preferences.write(Preferences.hapticsEnabled, value ? null : 'false');
  }

  bool _soundsFollowed = false;

  /// The interface sounds are a part of the TV mode here: a computer, not a
  /// phone or a TV, which have them at any time.
  bool get soundsOfTvMode => tvMode.supported && !_soundsAlways;
  bool _soundsAlways = false;

  /// DSN-073: a computer has the interface sounds in its TV mode only. Where
  /// they are on by themselves, on a TV, they are not heard over music.
  void _followSounds() {
    if (_soundsFollowed) return;
    _soundsFollowed = true;
    uiSounds.music = () => uiSounds.onByDefault && music.playing;
    _soundsAlways = uiSounds.supported;
    if (!soundsOfTvMode) return;
    final tv = tvMode;
    void follow() => uiSounds.supported = tv.on;
    tv
      ..addListener(follow)
      ..onChange = (entering) =>
          uiSounds.change(entering ? UiSound.lightsDown : UiSound.lightsUp);
    follow();
  }

  /// «Звуки интерфейса» (UI-065). Turning them on plays the «on» sound, so
  /// the user hears what they turned on; a choice equal to the default of
  /// the device is not stored.
  Future<void> setUiSoundsEnabled(bool value) async {
    uiSounds.enabled.value = value;
    if (value) uiSounds.preview(UiSound.toggleOn);
    await preferences.write(
      Preferences.uiSounds,
      value == uiSounds.onByDefault ? null : '$value',
    );
  }

  /// «Сила отдачи» (UI-062); the new strength is felt at once.
  Future<void> setHapticsIntensity(HapticIntensity value) async {
    haptics.intensity.value = value;
    if (haptics.enabled.value) haptics.preview(HapticEvent.toggleOn, value);
    await preferences.write(
      Preferences.hapticsIntensity,
      value == HapticIntensity.medium ? null : value.name,
    );
  }

  /// «Вибрация в такт звуку» (PLAY-023); a choice equal to the default of
  /// the device is not stored.
  Future<void> setFilmHaptics(bool value) async {
    filmHaptics.enabled.value = value;
    await preferences.write(
      Preferences.filmHaptics,
      value == filmHaptics.onByDefault ? null : '$value',
    );
  }

  /// Its strength, 0.1–1, once the slider is let go; it is felt at once.
  Future<void> setFilmHapticsStrength(double value) async {
    final percent = (value * 100).round();
    filmHaptics.strength.value = percent / 100;
    unawaited(filmHaptics.preview());
    await preferences.write(
      Preferences.filmHapticsStrength,
      percent == (FilmHaptics.defaultStrength * 100).round()
          ? null
          : '$percent',
    );
  }

  /// «Только громкие сцены».
  Future<void> setFilmHapticsLoudOnly(bool value) async {
    filmHaptics.loudOnly.value = value;
    await preferences.write(
      Preferences.filmHapticsLoudOnly,
      value ? 'true' : null,
    );
  }

  /// «Затемнять другие мониторы» (PLAY-DSK-005).
  Future<void> setDimOtherDisplays(bool value) async {
    SystemPip.instance.dimOthers.value = value;
    await preferences.write(
      Preferences.dimOtherDisplays,
      value ? 'true' : null,
    );
  }

  Future<void> setMonitorFrameRate(bool value) async {
    monitorFrameRate.value = value;
    await preferences.write(
      Preferences.monitorFrameRate,
      value ? 'true' : null,
    );
  }

  Future<void> setAppleEngine(bool value) async {
    appleEngine.value = value;
    await preferences.write(Preferences.appleEngine, value ? 'true' : null);
  }

  Future<void> setSkipSeconds(int value) async {
    skipSeconds.value = value;
    await preferences.write(
      Preferences.skipSeconds,
      value == 10 ? null : '$value',
    );
  }

  Future<void> setDiscMenus(bool value) async {
    discMenus.value = value;
    await preferences.write(Preferences.discMenus, value ? null : 'false');
  }

  Future<void> setSkipMode(SkipMode value) async {
    skipMode.value = value;
    await preferences.write(
      Preferences.skipMode,
      value == SkipMode.button ? null : value.name,
    );
  }

  static DisplayMatchSettings _displayMatchOf(String? json) {
    if (json == null) return const DisplayMatchSettings();
    try {
      final map = jsonDecode(json);
      return DisplayMatchSettings.fromJson(
        map is Map ? map.cast<String, Object?>() : null,
      );
    } on FormatException {
      return const DisplayMatchSettings();
    }
  }

  Future<void> setDisplayMatch(DisplayMatchSettings value) async {
    displayMatch.value = value;
    await preferences.write(
      Preferences.displayMatch,
      value == const DisplayMatchSettings() ? null : jsonEncode(value.toJson()),
    );
  }

  Future<void> setAudioOutputMode(AudioOutputMode value) async {
    audioOutputMode.value = value;
    await preferences.write(
      Preferences.audioOutputMode,
      value == AudioOutputMode.standard ? null : value.name,
    );
  }

  Future<void> setAndroidPlayer(AndroidPlayer value) async {
    androidPlayer.value = value;
    await preferences.write(
      Preferences.androidPlayer,
      value == AndroidPlayer.standard ? null : value.name,
    );
  }

  Future<void> setTrickplayGenerate(bool value) async {
    _applyTrickplay(value);
    await preferences.write(
      Preferences.trickplayGenerate,
      value ? null : 'false',
    );
  }

  // ------------------------------------------------------- anime database

  /// META-030: the bundled database to the core, then (if the user allows
  /// it) the daily check in the background — the core asks GitHub at most
  /// once a day, so every start may call it.
  Future<void> _initAnimeDb(bool updates) async {
    animeDataUpdates.value = updates;
    final lib = library;
    if (lib is! LibraryAnimeDb) return;
    final db = lib as LibraryAnimeDb;
    db.animeDataUpdates = updates;
    db.animeDbBundledPath = await installBundledAnimeDb();
    await _readAnimeDbStatus();
    if (updates) unawaited(_refreshAnimeDb(force: false));
  }

  Future<void> _readAnimeDbStatus() async {
    final lib = library;
    if (lib is! LibraryAnimeDb) return;
    try {
      animeDbStatus.value = await (lib as LibraryAnimeDb).animeDbStatus();
    } catch (e) {
      debugPrint('Anime database status unavailable: ${errorDetailOf(e)}');
    }
  }

  /// Asks for a newer database; the result of a manual check ([force]) or
  /// null if this library has no anime database. Failures keep the
  /// database in use.
  Future<AnimeDbRefresh?> _refreshAnimeDb({required bool force}) async {
    final lib = library;
    if (lib is! LibraryAnimeDb) return null;
    try {
      return await (lib as LibraryAnimeDb).refreshAnimeDb(force: force);
    } catch (e) {
      // The code and the core's message (BUG-010), not "Instance of
      // 'LibraryError'".
      debugPrint('Anime database update failed: ${errorDetailOf(e)}');
      if (force) rethrow;
      return null;
    } finally {
      await _readAnimeDbStatus();
    }
  }

  /// "Check now" in Settings: asks GitHub at once; throws if the check or
  /// the download failed.
  Future<AnimeDbRefresh?> checkAnimeDbNow() async {
    animeDbChecking.value = true;
    try {
      return await _refreshAnimeDb(force: true);
    } finally {
      animeDbChecking.value = false;
    }
  }

  Future<void> setTitleTranslation(bool value) async {
    titleTranslation.value = value;
    if (library case final LibraryTitleTranslation t) {
      t.titleTranslation = value;
    }
    await preferences.write(
      Preferences.titleTranslation,
      value ? null : 'false',
    );
  }

  Future<void> setAnimeDataUpdates(bool value) async {
    animeDataUpdates.value = value;
    final lib = library;
    if (lib is LibraryAnimeDb) (lib as LibraryAnimeDb).animeDataUpdates = value;
    await preferences.write(
      Preferences.animeDataUpdates,
      value ? null : 'false',
    );
    if (value) unawaited(_refreshAnimeDb(force: false));
  }

  /// «Распознавать аниме по кадрам» (META-031): the next metadata runs
  /// send frames of unrecognised anime to trace.moe only while it is on.
  /// Changing it counts as having seen the notice (META-042): the switch
  /// says the same.
  Future<void> setAnimeFrameSearch(bool value) async {
    await _markFrameSearchNoticeSeen();
    _applyAnimeFrameSearch(value);
    await preferences.write(
      Preferences.animeFrameSearch,
      value ? 'true' : 'false',
    );
  }

  Future<AiFallbackSettings> _loadAiFallback() async {
    final mode = AiFallbackMode.fromName(
      await preferences.read(Preferences.aiMode),
    );
    if (mode == AiFallbackMode.off) return AiFallbackSettings.off;
    return AiFallbackSettings(
      mode: mode,
      endpoint: await preferences.read(Preferences.aiEndpoint) ?? '',
      model: await preferences.read(Preferences.aiModel) ?? '',
      apiKey: await secureStore.read(SecureStore.aiKey),
      shareNames: await preferences.read(Preferences.aiShareNames) == 'true',
    );
  }

  /// «ИИ-помощник распознавания» (META-020): stores the choice (the key in
  /// the secure store) and hands it to the library; off clears everything.
  Future<void> setAiFallback(AiFallbackSettings settings) async {
    final off = settings.mode == AiFallbackMode.off;
    String? clean(String? v) {
      final t = v?.trim();
      return (off || t == null || t.isEmpty) ? null : t;
    }

    var key = clean(settings.apiKey);
    // BUG-259: the form could not show the kept key, so no key there does not
    // mean "remove it". It is kept only for the address it was made for.
    if (!off &&
        key == null &&
        _secretLoads.isMissed(_aiHelper) &&
        clean(settings.endpoint) ==
            await preferences.read(Preferences.aiEndpoint)) {
      key = await secureStore.read(SecureStore.aiKey);
    }
    final stored = off
        ? AiFallbackSettings.off
        : AiFallbackSettings(
            mode: settings.mode,
            endpoint: clean(settings.endpoint) ?? '',
            model: clean(settings.model) ?? '',
            apiKey: key,
            shareNames: settings.shareNames,
          );
    // First: a key the keychain does not take leaves the old choice whole.
    await secureStore.write(SecureStore.aiKey, stored.apiKey);
    await preferences.write(Preferences.aiMode, off ? null : stored.mode.name);
    await preferences.write(Preferences.aiEndpoint, clean(stored.endpoint));
    await preferences.write(Preferences.aiModel, clean(stored.model));
    await preferences.write(
      Preferences.aiShareNames,
      stored.shareNames ? 'true' : null,
    );
    _secretLoads.settle(_aiHelper);
    await _applyAiFallback(stored);
  }

  Future<void> _applyAiFallback(AiFallbackSettings settings) async {
    _aiRead = true;
    aiFallback.value = settings;
    notifyListeners();
    final lib = library;
    if (lib is LibraryAiFallback) {
      await (lib as LibraryAiFallback).setAiFallback(settings);
    }
  }

  /// «Понятно» in the one-time notice (META-042): frames may go now, and
  /// the run starts at once instead of waiting for the next scan.
  Future<void> acknowledgeFrameSearchNotice() async {
    await _markFrameSearchNoticeSeen();
    _applyAnimeFrameSearch(animeFrameSearch.value);
    final lib = library;
    if (animeFrameSearch.value && lib is RustLibrary) {
      lib.fetchPendingMetadata();
    }
  }

  /// Works whose frames would go to trace.moe now and the user has not
  /// been told yet (META-042): the home notice shows while it is above 0.
  Future<int> framesAwaitingNotice() async {
    if (!animeFrameSearch.value || frameSearchNoticeSeen.value) return 0;
    final lib = library;
    if (lib is! LibraryAnimeDb) return 0;
    try {
      return await (lib as LibraryAnimeDb).framesToSend();
    } catch (_) {
      return 0;
    }
  }

  Future<void> _markFrameSearchNoticeSeen() async {
    if (frameSearchNoticeSeen.value) return;
    frameSearchNoticeSeen.value = true;
    await preferences.write(Preferences.animeFrameSearchNotice, 'seen');
  }

  void _applyAnimeFrameSearch(bool value) {
    animeFrameSearch.value = value;
    final lib = library;
    if (lib is LibraryAnimeDb) {
      (lib as LibraryAnimeDb).animeFrameSearch =
          value && frameSearchNoticeSeen.value;
    }
  }

  void _applyTrickplay(bool value) {
    trickplayGenerate.value = value;
    final lib = library;
    if (lib is LibraryTrickplay) {
      (lib as LibraryTrickplay).trickplayGenerate = value;
    }
  }

  Future<void> setDefaultEpisodeOrder(EpisodeOrder value) async {
    defaultEpisodeOrder.value = value;
    await preferences.write(
      Preferences.defaultEpisodeOrder,
      value == EpisodeOrder.tmdb ? null : value.name,
    );
  }

  /// The order to open [showId] in: null when the user picked one on the
  /// show's page (the library keeps it) or the default is TMDB.
  Future<EpisodeOrder?> initialEpisodeOrder(String showId) async {
    final order = defaultEpisodeOrder.value;
    if (order == EpisodeOrder.tmdb) return null;
    final set = await preferences.read(Preferences.showEpisodeOrderSet(showId));
    return set == 'true' ? null : order;
  }

  /// Notes that the user picked the episode order of [showId] on its page.
  Future<void> episodeOrderPicked(String showId) =>
      preferences.write(Preferences.showEpisodeOrderSet(showId), 'true');

  static ReplayGainMode _replayGain(String? name) => ReplayGainMode.values
      .firstWhere((m) => m.name == name, orElse: () => ReplayGainMode.auto);

  /// MUS-009: an audio device for the player alone, on Windows, on a Mac, on
  /// Linux with a sound server that can hand it over and on Android 14, where
  /// it is a USB DAC.
  static bool get musicExclusiveAvailable =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.windows ||
          defaultTargetPlatform == TargetPlatform.macOS ||
          defaultTargetPlatform == TargetPlatform.android &&
              AndroidExclusiveDevice.available ||
          defaultTargetPlatform == TargetPlatform.linux &&
              LinuxExclusiveDevice.available);

  /// MUS-010: DSD as it is needs the exclusive output of a desktop.
  static bool get musicDsdToDacAvailable =>
      musicExclusiveAvailable &&
      defaultTargetPlatform != TargetPlatform.android;

  /// Music: gapless playback and ReplayGain (MUS-002), the exclusive output
  /// (MUS-009) and DSD for the DAC (MUS-010), kept in Preferences.
  Future<void> setMusicAudio({
    bool? gapless,
    ReplayGainMode? replayGain,
    bool? exclusive,
    bool? dsdToDac,
  }) async {
    final AudioProfile p = music.audioProfile.copyWith(
      gapless: gapless,
      replayGain: replayGain,
      exclusive: exclusive,
      dsdToDac: dsdToDac,
    );
    await music.setAudioProfile(p);
    notifyListeners();
    await preferences.write(
      Preferences.musicGapless,
      p.gapless ? null : 'false',
    );
    await preferences.write(
      Preferences.musicReplayGain,
      p.replayGain == ReplayGainMode.auto ? null : p.replayGain.name,
    );
    await preferences.write(
      Preferences.musicExclusive,
      p.exclusive ? 'true' : null,
    );
    await preferences.write(
      Preferences.musicDsdToDac,
      p.dsdToDac ? 'true' : null,
    );
  }

  /// Changes the image cache limit and keeps it for the next start.
  Future<void> setImageCacheLimit(int maxBytes) async {
    final cache = imageCache;
    if (cache == null) return;
    await cache.setMaxBytes(maxBytes);
    await preferences.write(Preferences.imageCacheMaxBytes, '$maxBytes');
    notifyListeners();
  }

  /// Deletes the cached posters and backdrops on disk and the decoded
  /// images in memory.
  Future<void> clearImageCache() async {
    await imageCache?.clear();
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
    notifyListeners();
  }

  /// BUG-715: this device is with the person's others: the setup on screen
  /// says so, and the next start has nothing left to ask.
  void _setupNotAgain() {
    if (!_onboardingPending || _setupKept || !sync.paired) return;
    _setupKept = true;
    unawaited(preferences.write(Preferences.onboardingDone, 'true'));
  }

  bool _setupKept = false;

  /// Ends the first-run setup (finished or skipped); it is not shown on
  /// start again. Settings can open it again.
  Future<void> completeOnboarding() async {
    await preferences.write(Preferences.onboardingDone, 'true');
    if (!_onboardingPending) return;
    _onboardingPending = false;
    notifyListeners();
    if (filesAppFolder) unawaited(linkFilesAppFolder());
  }

  /// TWI-053: what was being deleted from the chat history when the app was
  /// closed.
  Future<void> _finishForgets() async {
    final history = twitchHistory;
    if (history == null) return;
    try {
      await PendingForgets(preferences).finish(history);
    } catch (e) {
      debugPrint('Chat history: pending deletions: $e');
    }
  }

  /// The active profile's name and avatar. A profile the UI-004 setup kept
  /// in Preferences ([stored]) names the default core profile once, if it
  /// has no name yet, and leaves Preferences.
  Future<LocalProfile?> _loadProfile(LocalProfile? stored) async {
    final core = profiles;
    if (core == null) return stored;
    try {
      var active = await core.activeProfile();
      if (stored != null) {
        final first = (await core.profiles())
            .where((p) => p.syncId == 'default')
            .firstOrNull;
        if (first != null && first.name.trim().isEmpty) {
          final named = await core.updateProfile(
            first.id,
            first.settings.copyWith(
              name: stored.name,
              avatar: stored.avatarRef,
            ),
          );
          if (named.id == active.id) active = named;
        }
        await preferences.write(Preferences.localProfile, null);
      }
      _liveAllowed = !active.isKid && !active.isRestricted;
      return LocalProfile.fromCore(active) ?? stored;
    } catch (e) {
      debugPrint('Profiles not read from the library: $e');
      return stored;
    }
  }

  /// Saves the name and avatar of the active profile; null clears them.
  Future<void> setProfile(LocalProfile? value) async {
    profile.value = value;
    final core = profiles;
    if (core != null) {
      try {
        final active = await core.activeProfile();
        await core.updateProfile(
          active.id,
          active.settings.copyWith(
            name: value?.name ?? '',
            avatar: value?.avatarRef,
          ),
        );
        return;
      } catch (e) {
        debugPrint('Profile not saved in the library: $e');
      }
    }
    await preferences.write(
      Preferences.localProfile,
      value == null ? null : jsonEncode(value.toJson()),
    );
  }

  /// Another profile is active (or the active one changed): its name and
  /// avatar, and the sources it sees (a folder white list hides others).
  Future<void> _onProfileSwitched(LibraryProfile active) async {
    profile.value = LocalProfile.fromCore(active);
    serverFamily?.profileChanged();
    // UI-076: first what is going on for the old profile ends, then the new
    // one's things are read, which may take long: nothing the new person
    // plays goes to the old one's accounts or queue.
    scrobbling.detach();
    final music = musicQueue.switchProfile().catchError((Object e) {
      debugPrint('Music queue not switched for the profile: $e');
    });
    // DSN-018: the core stopped recording with the old profile. Nothing else
    // waits for it: it may be busy with a scan.
    final picks = forYou.load();
    // SYNC-021: the interface settings the new profile has in the family.
    await applySyncedSettings();
    // TWI-009: a kid profile stops "X is live" alerts at once; recordings
    // by the household's rules go on (ADR-0097). Not waited for: the system
    // may be asking the user about notifications.
    unawaited(
      refreshLiveProfile().catchError((Object e) {
        debugPrint('Live notifications not refreshed for the profile: $e');
      }),
    );
    try {
      await refreshSources();
    } catch (e) {
      debugPrint('Sources not reloaded for the profile: $e');
    }
    // PLAY-004: the languages and sound of the new profile.
    try {
      await _loadPlaybackSettings();
    } catch (e) {
      debugPrint('Playback settings not switched for the profile: $e');
    }
    // MUS-018: the open book belongs to the old profile.
    try {
      await _audiobooks?.close();
    } catch (e) {
      debugPrint('Audiobook not closed for the profile: $e');
    }
    // MUS-003: the music queue and smart playlists are per profile.
    await music;
    await picks;
    try {
      await _secretLoads.run('scrobbling', scrobbling.load);
      await smartPlaylists.load();
    } catch (e) {
      debugPrint('Music accounts not switched for the profile: $e');
    }
    // TWI-024: the chat filters of the new profile.
    try {
      await twitchChatSettings.load();
    } catch (e) {
      debugPrint('Chat settings not reloaded for the profile: $e');
    }
    // BUG-096: the new profile's «Личное» gets its folder in «Files».
    if (filesAppFolder && !_onboardingPending) {
      unawaited(linkFilesAppFolder());
    }
  }

  Future<void> setAppMode(AppMode value) async {
    appMode.value = value;
    await preferences.write(Preferences.appMode, value.name);
  }

  /// Forgets the recent search queries (UI-011).
  Future<void> clearSearchHistory() =>
      preferences.write(profileControl.searchHistoryKey, null);

  @override
  void dispose() {
    tvMode.dispose();
    _setupTimer?.cancel();
    for (final look in _looks.values) {
      look.cancel();
    }
    achievements.dispose();
    serverFamily?.dispose();
    unawaited(_syncSub?.cancel());
    unawaited(_uiSettingsSub?.cancel());
    unawaited(_recognitionSub?.cancel());
    recognitionStatus.dispose();
    handoff.dispose();
    musicHandoff.dispose();
    twitchWatch.dispose();
    remoteIsland.dispose();
    watchRemote.dispose();
    remote.dispose();
    remoteAllowed.dispose();
    remotePanel.dispose();
    desktopPanel.dispose();
    network?.dispose();
    osUpdates?.dispose();
    unawaited(library.stopWatching());
    locale.dispose();
    reduceTransparencyMode.removeListener(_applyReduceTransparency);
    systemTransparency.reduce.removeListener(_applyReduceTransparency);
    systemTransparency.dispose();
    reduceTransparencyMode.dispose();
    reduceTransparency.dispose();
    showTwitch.dispose();
    liveNotifications.dispose();
    twitch.dispose();
    twitchChatPauseAnimations.dispose();
    twitchChatSettings.dispose();
    twitchHistory?.dispose();
    musicQueue.dispose();
    scrobbling.dispose();
    smartPlaylists.dispose();
    hideSpoilers.dispose();
    sidebarCollapsed.dispose();
    navSidebar.dispose();
    dimWatched.dispose();
    watchedLast.dispose();
    continueHidden.dispose();
    watchedTitles.dispose();
    outOfReach.dispose();
    driveDiscs.dispose();
    watchedEpisodes.dispose();
    advancedSettingsGroups.dispose();
    designPalette.dispose();
    continuousPlayback.dispose();
    sshRsaKeys.dispose();
    lyricsOnline.dispose();
    forYou.dispose();
    skipSeconds.dispose();
    skipMode.dispose();
    discMenus.dispose();
    sleepTimer.dispose();
    trackPolicy.dispose();
    audioProcessing.dispose();
    trickplayGenerate.dispose();
    displayMatch.dispose();
    monitorFrameRate.dispose();
    appleEngine.dispose();
    audioOutputMode.dispose();
    androidPlayer.dispose();
    animeDataUpdates.dispose();
    titleTranslation.dispose();
    animeFrameSearch.dispose();
    aiFallback.dispose();
    frameSearchNoticeSeen.dispose();
    installCount?.dispose();
    animeDbStatus.dispose();
    animeDbChecking.dispose();
    defaultEpisodeOrder.dispose();
    metadataLanguage.dispose();
    subtitleSettings.dispose();
    profile.dispose();
    profileControl
      ..removeListener(notifyListeners)
      ..removeListener(_updateTwitchShown)
      ..dispose();
    twitchShown.dispose();
    appMode.dispose();
    scrobbler?.dispose();
    traktSync?.dispose();
    _audiobooks?.dispose();
    music.dispose();
    _loudnessKept?.cancel();
    loudness.dispose();
    ownMusicEngine.dispose();
    super.dispose();
  }
}

class Services extends InheritedNotifier<AppServices> {
  const Services({
    super.key,
    required AppServices services,
    required super.child,
  }) : super(notifier: services);

  static AppServices of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<Services>()!.notifier!;

  /// [of] where a page may stand without the app around it.
  static AppServices? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<Services>()?.notifier;

  /// Read without subscribing to rebuilds.
  static AppServices read(BuildContext context) =>
      context.getInheritedWidgetOfExactType<Services>()!.notifier!;
}

/// The sleep timer acts on the music or the book while no film is open.
class _MusicSleep implements SleepTimerHost {
  _MusicSleep(this._services);

  final AppServices _services;

  @override
  void sleepPause() {
    _services.music.pause();
    final book = _services.audiobooks.player;
    if (book.playing) book.pause();
  }

  @override
  void sleepFade(double factor) => unawaited(_services.music.setFade(factor));
}
