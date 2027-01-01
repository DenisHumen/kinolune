// SPDX-License-Identifier: MPL-2.0
//
// UI-076: what only reacts to the services (notices, pushes, the remote
// config, web players): started last, when they are all there
// (join_services.dart).

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/widgets.dart';
import 'package:pa_core/pa_core.dart' as core;

import '../account/account_controller.dart' show sharedAccountController;
import '../config.dart';
import '../diagnostics/diagnostics.dart';
import '../features/updates/update_setup.dart' show runningVersion;
import '../notices/account_push.dart';
import '../notices/platform_push.dart';
import '../notices/push_relay.dart';
import '../notices/push_text_key.dart';
import '../offline/background_downloads.dart';
import '../platform/carplay.dart';
import '../platform/form_factor.dart';
import '../platform/notice_agent.dart' show notificationRequestFor;
import '../plus/plus_availability.dart';
import '../plus/plus_store.dart';
import '../screens/twitch/twitch_embed_screen.dart';
import '../screens/twitch/twitch_multiview_screen.dart';
import '../screens/twitch/twitch_player_screen.dart';
import '../services/app_services.dart';
import '../services/library_auto_check.dart';
import '../sources/plus_relay.dart';
import '../sources/remote_access.dart';
import '../sources/server_names.dart';
import '../sync/cloud_sync_controller.dart' show watchCloudSync;
import '../sync/family_notice.dart';
import '../sync/join_notices.dart';
import '../sync/sync_pace.dart';
import '../trailers/trailer_platform.dart' show registerDesktopTrailerEmbed;
import '../trailers/trailer_preparer.dart';
import '../twitch/core_twitch_native.dart';
import '../twitch/live_notifications_platform.dart';
import '../twitch/remote_config_refresh.dart';
import '../twitch/twitch_clip_native.dart';
import '../twitch/twitch_service.dart';
import '../twitch/webkit_codecs.dart';
import '../widgets/kinolune_plus.dart';
import 'app_start.dart';
import 'join_services.dart';

/// What the system may have started the app for: right after the first
/// screen, it does not wait for the services.
void followSystem(AppStart start) {
  if (!Platform.isIOS) return;
  // EXT-003: the buttons of notifications and the tap that started the app;
  // the permission is not asked for here.
  unawaited(start.liveNotifier.setUp());
  // MUS-014: music in the car; iOS may have started the app for it alone.
  unawaited((CarPlay.current = CarPlay(start.services)).start());
}

/// Follows the services of [start]; [twitch] is what the Twitch part of
/// the start found.
Future<void> followServices(AppStart start, TwitchStart twitch) async {
  final services = start.services;
  _registerTwitchPlayers(start, twitch);
  unawaited(
    collectAndroidExitReasons(Diagnostics.instance, services.preferences),
  );
  _startLive(services);
  followOwnServer(services);
  _familyNotices(start);
  _joinNotices(start);
  // LIB-024: sources are checked when the app comes back and when the
  // network returns; no manual rescan.
  LibraryAutoCheck.attach(services.checkLibraryNow);
  // SYNC-014: folder sync looks often in front, rarely in the background.
  watchSyncPace(services.sync);
  // SUB-012: cloud sync rounds (only with an account backend).
  if (AppConfig.accountBackendUrl.isNotEmpty) _followAccount(services);
  followOffline(services, start.device.formFactor);
  await _followRemoteConfig(start, twitch);
  // UI-054: online trailers play in the same web view on Windows and Linux
  // once its runtime is found.
  unawaited(registerDesktopTrailerEmbed());
  // UI-074: pages find their trailer already picked.
  TrailerPreparer(services).start();
  // BUG-065: whether WebKitGTK can decode H.264 (a directory listing, looked
  // up once) is known before the first clip.
  warmUpWebKitCodecs();
  // Music tags and network-share items of an imported v0 library come with
  // a scan.
  if (start.importedV0) unawaited(services.scan());
  // SUB-016: Kinolune+ status from the store's billing (store builds with a
  // backend only; the SDK is not touched otherwise). SUB-035: not tied to
  // the remote flag `plus.enabled`, so stopping sales never ends a
  // subscription that was paid for.
  if (kinolunePlusPayments) {
    unawaited(
      startPlusStoreSync(
        account: sharedAccountController(services.secureStore),
      ),
    );
  }
}

/// NET-019 (ADR-0072): downloads go on in the background on Android (a
/// dataSync foreground service, WorkManager kicks) and, NET-022 (ADR-0261),
/// on iOS (background tasks of the system).
void followOffline(AppServices services, FormFactor form) {
  final offline = services.offline;
  if (offline == null || !(Platform.isAndroid || Platform.isIOS)) return;
  unawaited(
    BackgroundDownloads(
      offline,
      preferences: services.preferences,
      profiles: services.profileControl,
      askPermission: notificationRequestFor(form),
    ).start(),
  );
}

/// What follows the own Kinolune server (SRV-006): from [followServices], or
/// when a late one is there. [account]: this build has our backend.
void _followServerNames(AppServices services) {
  final family = services.serverFamily;
  if (family == null || _named[services] != null) return;
  _named[services] = true;
  Future<void> last = Future<void>.value();
  void take() {
    final servers = family.servers;
    // One after another: two would write the same source at once.
    last = last
        .then((_) => takeServerNames(services, servers))
        .catchError((Object e) => debugPrint('Server names not taken: $e'));
  }

  family.addListener(take);
  take();
}

final _named = Expando<bool>('server names');

void followOwnServer(AppServices services, {bool? account}) {
  unawaited(services.serverNotices?.start());
  _followServerNames(services);
  if (services.remoteAccess case final link?) {
    services.homeMemory.watch(
      services.availability,
      link,
      () => services.managedSources,
    );
  }
  if (!(account ?? AppConfig.accountBackendUrl.isNotEmpty)) return;
  // SUB-011: our relay lets in this device and the own servers on it; once
  // for a link.
  if (services.remoteAccess case final CoreRemoteAccessLink link
      when link.onPlusServer == null) {
    watchPlusRelay(
      link,
      sharedAccountController(services.secureStore),
      availability: services.availability,
      preferences: services.preferences,
      sources: () => services.managedSources,
      sourcesChanged: services,
    );
  }
}

/// The system may ask about notifications here: nothing waits for it, and
/// the account is followed from before the question.
void _startLive(AppServices services) {
  final started = services.initLive().catchError(
    (Object e) => debugPrint('Live notifications not started: $e'),
  );
  _watchLiveNotifications(services, started);
}

void _registerTwitchPlayers(AppStart start, TwitchStart found) {
  final twitch = start.services.twitch;
  // TWI-014: the native player; `decideTwitchRoute` still picks it only in
  // a full build whose config allows it.
  if (found.native case final source?) {
    registerTwitchNativePlayer(twitch, source, replay: found.replay);
    // TWI-022: the multiview's native tiles use the same source.
    registerTwitchMultiview(twitch, source);
    // BUG-065: clips play natively too (the core source resolves them).
    final Object clips = source;
    if (clips is TwitchClipSource) twitch.clipSource = clips;
  }
  // TWI-005, TWI-029: the official embed where a web view exists. Windows
  // and Linux check their runtime first. It counts as a registration of its
  // own, so a waiting stream goes on when both are known (BUG-061).
  unawaited(registerTwitchEmbed(twitch));
  start.twitchPlayers.complete();
}

/// BUG-072: «Найдено ваше устройство» while the app runs. A TV only shares
/// the marks of its sources: the banner on Home is enough there.
void _familyNotices(AppStart start) {
  final services = start.services;
  FamilyNotices(
    sync: services.sync,
    preferences: services.preferences,
    sourceAddresses: () => networkSourceAddresses(services.sourceManager),
    shown: services.serverNotices?.seen,
    inFront: () =>
        start.device.formFactor == FormFactor.tv ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed,
    show: (notice) {
      final l = start.l10n;
      return start.liveNotifier.showAppNotice(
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

/// SUB-043: a new device asks, or was let in on another one, while the app
/// runs in the background.
void _joinNotices(AppStart start) {
  final services = start.services;
  Future<void> show(String title, String body) async {
    final l = start.l10n;
    await start.liveNotifier.showAppNotice(
      id: kJoinNoticeId,
      title: title,
      body: body,
      payload: kFamilyNoticeLink,
      channelId: kFamilyNoticeChannelId,
      channelName: l.familyNoticeChannel,
    );
  }

  JoinNotices(
    sync: services.sync,
    inFront: () =>
        start.device.formFactor == FormFactor.tv ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed,
    mayTell: () => !services.profileControl.restricted,
    showRequest: (r) =>
        show(start.l10n.familyJoinNew(r.name), start.l10n.familyNoticeAsk),
    showNews: (d) =>
        show(start.l10n.familyJoinedNews(d.name), switch (d.letInBy) {
          final by? => start.l10n.familyJoinedNewsBy(by),
          null => '',
        }),
  ).start();
}

/// BUG-718: the system asks about notifications when the addresses are first
/// taken. On the first run not over the first page but after the films.
Future<void> libraryIsThere(AppServices services) async {
  bool there() =>
      !services.onboardingPending &&
      !services.scanning &&
      services.shownSources.any((s) {
        final scan = services.sessionScans[s.id];
        return scan != null && scan.error == null;
      });
  if (!services.firstRun || there()) return;
  final done = Completer<void>();
  void look() {
    if (there() && !done.isCompleted) done.complete();
  }

  services.addListener(look);
  await done.future;
  services.removeListener(look);
}

/// What an account of our backend brings: cloud sync, the relay, pushes.
void _followAccount(AppServices services) {
  final account = sharedAccountController(services.secureStore);
  watchCloudSync(services.sync, account, preferences: services.preferences);
  // SUB-013: this device's push address goes to the backend; pushes received
  // while closed are opened and shown here (never re-pushed).
  if (!PlatformPushTokens.supported) return;
  final tokens = PlatformPushTokens();
  followAccountPushes(
    account,
    tokens,
    inbox: PushInbox(services.localNotifier, open: services.sync.openPush),
    start: () async {
      await libraryIsThere(services);
      await tokens.start();
    },
  );
  AppLifecycleListener(onResume: () => unawaited(tokens.takePending()));
  // SUB-048: the text of a push on the Lock Screen of an iPhone.
  if (Platform.isIOS) followPushText(services, account);
}

/// BUG-030: the signed config is checked soon after start and then
/// periodically; a newer one changes the Twitch route without a restart.
/// SUB-035: Kinolune+ is on sale only while the signed config's
/// `plus.enabled` is on; builds without a backend never read it.
Future<void> _followRemoteConfig(AppStart start, TwitchStart twitch) async {
  core.CoreRemoteConfig? plusConfig;
  if (plusAvailability.active) {
    plusConfig = twitch.config ?? await _openRemoteConfig(start.device.dataDir);
    if (plusConfig != null) _applyPlusConfig(plusConfig);
  }
  if (twitch.config case final config?) {
    _refreshRemoteConfig(
      config,
      start.services.twitch,
      twitch.replay,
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
}

/// TWI-009: polls when the app comes back; restarts the watcher after a
/// sign-in change; schedules the Android background check while
/// notifications are on and someone is signed in ([started]: the settings
/// are read and the system has answered).
void _watchLiveNotifications(AppServices services, Future<void> started) {
  final live = services.liveNotifications;
  AppLifecycleListener(onResume: live.resumed);
  var account = services.twitch.account?.userId;
  bool? scheduled;
  var ready = false;
  void sync() {
    // UI-076: not opened yet: that is no sign-out.
    if (!services.twitch.accountKnown) return;
    final now = services.twitch.account?.userId;
    if (now != account) {
      account = now;
      unawaited(live.restart());
    }
    if (!ready) return;
    final on = !AppConfig.demo && live.enabled && now != null;
    if (on != scheduled) {
      scheduled = on;
      unawaited(scheduleBackgroundLiveChecks(on: on));
    }
  }

  services.twitch.addListener(sync);
  live.addListener(sync);
  unawaited(
    started.then((_) {
      ready = true;
      sync();
    }),
  );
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
  plusAvailability
    ..remoteEnabled = on
    // SRV-029: what the app may promise away from home.
    ..relayOn = config.isEnabled(feature: kPlusRelayFlag);
  debugPrint('Plus ${on ? 'on sale' : 'not on sale'} (remote config)');
}
