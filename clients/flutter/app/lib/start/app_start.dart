// SPDX-License-Identifier: MPL-2.0
//
// UI-076: the app between its library and its services. [AppStart] makes
// [AppServices] over the open library, with a place kept for every service
// that opens after the first screen (join_services.dart).

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:pa_core/pa_core.dart' show CoreTwitchLive;

import '../build_info.dart';
import '../config.dart';
import '../diagnostics/install_count.dart';
import '../features/music/scrobbling.dart';
import '../integration/library.dart';
import '../integration/player.dart' show PlayerEngineFactory;
import '../l10n/l10n.dart';
import '../network/network_setup.dart';
import '../os_update/os_update_controller.dart';
import '../platform/form_factor.dart';
import '../services/app_services.dart';
import '../services/image_cache_control.dart';
import '../services/preferences.dart';
import '../services/secure_store.dart';
import '../sources/discovery.dart';
import '../sources/library_source_manager.dart';
import '../sources/server_family.dart';
import '../sync/device_sync.dart';
import '../sync/remote_input_platform.dart';
import '../twitch/core_twitch_backend.dart';
import '../twitch/live_notifications.dart' show LivePower;
import '../twitch/live_notifications_platform.dart';
import '../twitch/twitch_history.dart';
import '../widgets/artwork_image.dart' show loopbackArtReady;
import 'late_device_sync.dart';
import 'late_sources.dart';
import 'late_twitch_backend.dart';
import 'start_device.dart';
import 'start_trace.dart';

class AppStart {
  /// [system]: talk to the network and update services of this computer
  /// (Linux); tests do not.
  AppStart({
    required this.device,
    required this.library,
    required this.preferences,
    SecureStore? secureStore,
    this.onRustCore = false,
    this.importedV0 = false,
    Map<String, String> v0SourceIds = const {},
    BuildInfo buildInfo = const BuildInfo(),
    ImageCacheControl? imageCache,
    PlayerEngineFactory? playerEngineFactory,
    bool system = true,
  }) {
    liveNotifier = PluginLiveNotifier(l10n: () => l10n);
    services = AppServices(
      library: library,
      secureStore: secureStore ?? platformSecureStore(),
      v0SourceIds: v0SourceIds,
      preferences: preferences,
      buildInfo: buildInfo,
      imageCache: imageCache,
      playerEngineFactory: playerEngineFactory,
      // The v0 library has none of these: the app runs reduced.
      sourceManager: onRustCore ? sources : null,
      discovery: onRustCore ? discovery : const NoSourceDiscovery(),
      sync: onRustCore ? sync : const NoDeviceSync(),
      availability: onRustCore ? availability : null,
      twitchBackend: onRustCore ? twitch : null,
      // TWI-053: the history of the chat, over the same library; it opens
      // with the first page or line that needs it.
      twitchHistory: switch (library) {
        final RustLibrary l => CoreTwitchHistory(
          l.core,
          smallDevice: device.formFactor != FormFactor.desktop,
        ),
        _ => null,
      },
      serverFamily: onRustCore ? ServerFamily(servers) : null,
      // TWI-009: "X is live": the core's watcher for the signed-in account
      // (EventSub + polling).
      liveSources: (twitch) => switch (twitch.backend) {
        // TWI-019: AutoRecord follows the monitor's `stream.online` in the
        // core (full builds with the archive queue open).
        final CoreTwitchBackend b => b.liveSource(onMonitor: followLive),
        _ => null,
      },
      // SUB-030: only in builds with our backend.
      installCount: InstallCount.open(
        backendUrl: AppConfig.accountBackendUrl,
        preferences: preferences,
        formFactor: device.formFactor,
        version: kBuildVersion,
        tablet: _isTablet(),
      ),
      // MUS-015: Last.fm / ListenBrainz scrobbling, queues in the data
      // folder.
      scrobbleBackend: onRustCore
          ? CoreScrobbleBackend.open('${device.dataDir}/scrobble')
          : null,
      // DIST-032: Wi-Fi and network from Home, Linux with NetworkManager
      // only.
      network: system ? openNetwork(demo: false) : null,
      // DIST-036: Kinolune OS updates from the device's own screen.
      osUpdates: system ? openOsUpdates(demo: false) : null,
      liveNotifier: liveNotifier,
      // UI-027: "Type from your phone" while a phone app is in the
      // background.
      remoteInputNotifier: platformRemoteInputNotifier(() => l10n),
    );
    // Phones poll at the battery interval; desktops and TVs are on mains.
    services.liveNotifications.setPower(
      device.formFactor == FormFactor.phone
          ? LivePower.battery
          : LivePower.plugged,
    );
  }

  final StartDevice device;
  final Library library;
  final Preferences preferences;

  /// The library runs on the Rust core, so the services can.
  final bool onRustCore;

  /// A v0 library was imported in this start: it needs a scan.
  final bool importedV0;

  late final AppServices services;
  late final PluginLiveNotifier liveNotifier;

  /// Places of the services that open later.
  final sources = LateSourceManager();
  final discovery = LateDiscovery();
  final sync = LateDeviceSync();
  final availability = LateAvailability();
  final servers = LateServerFamilyLink();
  final twitch = LateTwitchBackend(
    expectSignIn: AppConfig.twitchClientId.isNotEmpty,
  );

  /// The recording queue's look at the live monitor (TWI-019).
  void Function(CoreTwitchLive live)? followLive;

  /// The family's Twitch sign-in (TWI-045) is being opened, or was.
  bool twitchFamily = false;

  /// The Twitch players are registered (or cannot be): a stream asked for
  /// by then waits for them (BUG-061).
  final twitchPlayers = Completer<void>();

  /// The library's network sources are connected, or will not be: the
  /// pictures that lie next to their films may be asked for.
  final sourcesReached = Completer<void>();

  /// Strings in the current UI language.
  AppLocalizations get l10n =>
      lookupAppLocalizations(services.locale.value ?? services.systemLocale());

  /// Everything the first screen shows, from this device only. The order of
  /// the start and the rule for new services: docs/dev/app-start.md.
  Future<void> first(List<String> arguments) async {
    loopbackArtReady = onRustCore ? sourcesReached.future : null;
    unawaited(services.twitch.settingUpPlayers(() => twitchPlayers.future));
    // TV-005: «Режим ТВ» by the setting or `--tv`. First: it reads only its
    // settings, and the window is over the whole screen before anything slow
    // (DSN-063).
    await StartTrace.instance.step(
      'tv_mode',
      () => services.tvMode.load(arguments: arguments),
    );
    await StartTrace.instance.step('services.first', services.initFirst);
    // SUB-030: one anonymous count a day, after the notice on Home, which
    // is there from the first frame or not at all.
    unawaited(services.installCount?.start() ?? Future.value());
  }

  /// After everything was tried: a place that is still empty gets «there is
  /// none», so nobody waits for a service that may not come.
  void settle() {
    if (!sourcesReached.isCompleted) sourcesReached.complete();
    sources.giveUp(LibrarySourceManager(library));
    discovery.giveUp();
    sync.giveUp();
    servers.giveUp();
    twitch.giveUp();
  }
}

/// An iPad (SUB-030 counts it apart from an iPhone); Android tablets count
/// as Android.
bool _isTablet() {
  final view = WidgetsBinding.instance.platformDispatcher.views.firstOrNull;
  return view != null &&
      view.physicalSize.shortestSide / view.devicePixelRatio >= 600;
}
