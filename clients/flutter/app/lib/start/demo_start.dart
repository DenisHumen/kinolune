// SPDX-License-Identifier: MPL-2.0
//
// The demo (`--dart-define=KINOLUNE_DEMO=true`): made-up data, no services
// to open, so nothing joins later (UI-076).

import 'package:flutter/foundation.dart';

import '../fakes/fake_device_sync.dart';
import '../fakes/fake_library.dart';
import '../fakes/fake_offline.dart';
import '../fakes/fake_personal_media.dart';
import '../fakes/fake_review_inbox.dart';
import '../fakes/fake_source_manager.dart';
import '../fakes/fake_twitch.dart';
import '../fakes/fake_twitch_history.dart';
import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../network/network_setup.dart';
import '../offline/offline_downloads.dart';
import '../services/app_services.dart';
import '../services/image_cache_control.dart';
import '../services/preferences.dart';
import '../services/secure_store.dart';
import '../sync/remote_input_platform.dart';
import '../twitch/core_live_source.dart';
import '../twitch/live_notifications.dart';
import '../twitch/live_notifications_platform.dart';
import 'start_device.dart';

/// The services of the demo, ready for the first screen.
Future<AppServices> openDemo(StartDevice device, List<String> arguments) async {
  LiveEventSource? Function()? live;
  try {
    // TWI-009: the core's made-up Twitch.
    await RustLibrary.ensureInitialized();
    live = CoreLiveSource.demo;
  } catch (e) {
    debugPrint('Demo live notifications unavailable: $e');
  }
  final library = FakeLibrary.demo(openFilms: true);
  late final AppServices services;
  AppLocalizations l10n() =>
      lookupAppLocalizations(services.locale.value ?? services.systemLocale());
  services = AppServices(
    library: library,
    secureStore: platformSecureStore(),
    preferences: FilePreferences('${device.dataDir}/preferences.json'),
    sourceManager: FakeSourceManager(library),
    sync: FakeDeviceSync.demo(),
    imageCache: demoImageCache(),
    twitchBackend: FakeTwitchBackend.demo(now: DateTime.now()),
    twitchHistory: FakeTwitchHistory.demo(now: DateTime.now()),
    offline: OfflineController(FakeOfflineBackend.demo()),
    // UI-025: the demo's personal libraries (PIN 2468).
    personal: FakePersonalMedia.demo(),
    // META-016: the demo's review inbox.
    reviewInbox: FakeReviewInbox.demo(),
    liveSources: live == null ? null : (_) => live!(),
    network: openNetwork(demo: true),
    liveNotifier: PluginLiveNotifier(l10n: l10n),
    remoteInputNotifier: platformRemoteInputNotifier(l10n),
  );
  await services.init();
  await seedDemoTwitchFavorites(services.twitch);
  await services.tvMode.load(arguments: arguments);
  return services;
}
