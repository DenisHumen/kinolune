// SPDX-License-Identifier: MPL-2.0
//
// The start of the app (UI-076): the first screen is Home over the library
// on this device, everything else joins after it. Nothing before `runApp`
// may wait for the network, the keychain or a service. The order and the
// rule for new services: docs/dev/app-start.md.

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import 'app.dart';
import 'build_info.dart';
import 'config.dart';
import 'diagnostics/core_diagnostics.dart';
import 'diagnostics/diagnostics.dart';
import 'integration/library.dart';
import 'integration/player.dart';
import 'platform/app_links.dart';
import 'platform/folder_access.dart';
import 'platform/libmpv_check.dart';
import 'platform/linux_file_dialogs.dart';
import 'platform/mac_accessibility.dart';
import 'platform/mac_field_names.dart';
import 'platform/reduce_motion.dart';
import 'platform/store_package.dart';
import 'services/app_services.dart';
import 'services/image_cache_control.dart';
import 'services/preferences.dart';
import 'services/startup_probe.dart';
import 'start/app_start.dart';
import 'start/demo_start.dart';
import 'start/first_frame.dart';
import 'start/follow_services.dart';
import 'start/join_services.dart';
import 'start/late_lens.dart';
import 'start/open_library.dart';
import 'start/start_device.dart';
import 'start/start_screen.dart';
import 'start/start_trace.dart';
import 'start/warm_text.dart';
import 'widgets/artwork_image.dart';
import 'widgets/error_boundary.dart';

/// The engine of every player instead of libmpv, for the end-to-end test
/// (integration_test/journey_test.dart, QA-004); set before [main].
@visibleForTesting
PlayerEngineFactory? debugPlayerEngineFactory;

Future<void> main(List<String> args) async {
  final (services, device, start, folders) = await startUp(args);
  // The services take the main thread too: they come after Home.
  await _show(services, device);
  if (start == null) return;
  followSystem(start);
  final twitch = await joinServices(start, folders: folders);
  await followServices(start, twitch);
  StartTrace.instance
    ..mark('joined')
    ..reportTo((line) => Diagnostics.instance.log('info', 'start', line));
}

/// Everything before the first screen. The [AppStart] is null in the demo:
/// it has no services to open. [system]: see [AppStart].
@visibleForTesting
Future<(AppServices, StartDevice, AppStart?, Future<Map<String, String>>)>
startUp(List<String> args, {bool system = true}) async {
  final trace = StartTrace.instance
    ..startUs
    ..mark('main');
  trace.sync('binding', KinoluneBinding.ensureInitialized);
  // BUG-294: a file window on a Linux without a desktop portal.
  LinuxFileDialogs.install();
  // PKG-007: before anything asks where the data is.
  StorePackagePaths.install();
  StartScreen.arm(); // DSN-058: the mark, only if the start takes long.
  // BUG-211: VoiceOver and «Reduce motion» of a Mac.
  unawaited(MacAccessibility.startOnMac());
  // BUG-210: names and errors of text fields for VoiceOver.
  MacFieldNames.startOnMac();
  // UI-022: `kinolune://` links and files of the command line (desktop).
  LaunchLinks.initial = args;
  trace.sync('player', _initPlayer);
  // PLAY-APL-014: whether this build has our own Apple engine.
  unawaited(AppleEngine.probe());
  // BUG-026: a screen that fails to build inside an ErrorBoundary shows an
  // error with «Повторить» / «Назад», not a gray window.
  installErrorBoundaries();

  final device = await readStartDevice();
  if (AppConfig.demo) {
    final services = await openDemo(device, args);
    return (services, device, null, Future.value(const <String, String>{}));
  }
  // BUG-216: before anything reads the folders outside the app.
  final folders = FolderAccess.instance.restore();
  final start = await _openApp(device, system: system);
  await start.first(args);
  await FolderAccess.soon(folders);
  return (start.services, device, start, folders);
}

/// The library and what is drawn with it, all from this device.
Future<AppStart> _openApp(StartDevice device, {required bool system}) async {
  final trace = StartTrace.instance;
  final dir = device.dataDir;
  // CORE-008: opt-in logs and crash reports (nothing is written without it).
  await trace.step('diagnostics', () => startDiagnostics(dir));
  // Rust core by default (UI-024); the v0 database is imported on the first
  // start and kept as kinolune.db.v0.bak. v0 is the fallback.
  // BUG-078: never an empty library in place of the user's one.
  warmTextSoon(device.formFactor); // Runs while the library opens.
  final opened = await openLibraryOrAsk(dir, device.formFactor);
  if (opened.fallbackReason != null) {
    debugPrint('Library on the v0 fallback: ${opened.fallbackReason}');
  }
  if (opened.onRustCore) checkBuildFlavor();
  final library = opened.library;
  if (library is RustLibrary) checkpointOnLeave(library);
  final images = await trace.step('artwork', _openArtwork);
  return trace.sync(
    'services.make',
    () => AppStart(
      device: device,
      library: library,
      onRustCore: opened.onRustCore,
      importedV0: opened.importedV0,
      v0SourceIds: opened.v0SourceIds,
      preferences: FilePreferences('$dir/preferences.json'),
      buildInfo: opened.onRustCore ? coreBuildInfo() : const BuildInfo(),
      imageCache: images,
      playerEngineFactory: debugPlayerEngineFactory,
      system: system,
    ),
  );
}

Future<void> _show(AppServices services, StartDevice device) {
  // QA-006: cold-start timing, only with KINOLUNE_STARTUP_PROBE set.
  armStartupProbe();
  unawaited(lensAfterFirstScreen());
  StartTrace.instance.mark('run_app');
  // After a slow start the mark stays until Home has its content.
  final ready = Completer<void>();
  return drawFirstScreen(
    () => runApp(
      StartScreen.over(
        KinoluneApp(
          services: services,
          formFactor: device.formFactor,
          performance: device.performance,
          libmpvMissing: libmpvMissing(),
        ),
        ready: ready.future,
      ),
    ),
  ).whenComplete(ready.complete);
}

void _initPlayer() {
  try {
    ensurePaPlayerInitialized();
  } on Exception catch (e) {
    // BUG-094: a build without libmpv (iOS without Mpv.framework) still
    // opens the library; PlayerScreen says playback is unavailable and goes
    // back (paPlayerAvailable) instead of the red error screen.
    debugPrint('Player unavailable: $e');
  }
}

/// Posters and backdrops through the core's disk cache (LIB-013); without
/// the core they load straight from the network.
Future<ImageCacheControl?> _openArtwork() async {
  try {
    final cache = await getApplicationCacheDirectory();
    final artwork = await RustArtworkCache.open('${cache.path}/artwork');
    appArtworkCache = artwork;
    return RustImageCacheControl(artwork);
  } catch (e) {
    debugPrint('Artwork cache unavailable: $e');
    return null;
  }
}

/// The controls over a film that Media3 draws on Android (ADR-0008): a second
/// engine starts here, over a transparent window. Empty until DSN-069 puts
/// the layers of the TV player in; the app asks Media3 for its own controls
/// till then and never comes here.
@pragma('vm:entry-point')
void osdMain() => runApp(const SizedBox.shrink());
