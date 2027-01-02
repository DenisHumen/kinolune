// SPDX-License-Identifier: MPL-2.0

import 'dart:async' show unawaited;
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show BindingBase;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/diagnostics/install_count.dart';
import 'package:kinolune/app.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/features/music/scrobbling.dart';
import 'package:kinolune/fakes/fake_source_manager.dart';
import 'package:kinolune/fakes/fake_twitch.dart';
import 'package:kinolune/features/updates/update_controller.dart';
import 'package:kinolune/integration/library.dart'
    show Library, LibraryProfiles, PersonalMedia, ReviewInbox, SourceFiles;
import 'package:kinolune/library/live_uploads.dart' show LiveUploadLink;
import 'package:kinolune/network/network_controller.dart';
import 'package:kinolune/os_update/os_update_controller.dart';
import 'package:kinolune/notices/notifier.dart';
import 'package:kinolune/offline/offline_downloads.dart' show OfflineController;
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/platform/system_transparency.dart';
import 'package:kinolune/screens/add_source_dialog.dart' show SourcePlace;
import 'package:kinolune/screens/home_screen.dart';
import 'package:kinolune/screens/settings_screen.dart' show SettingsGroup;
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/image_cache_control.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/secret_storage.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/availability.dart';
import 'package:kinolune/sources/discovery.dart';
import 'package:kinolune/sources/jellyfin_link.dart';
import 'package:kinolune/sources/kinolune_link.dart';
import 'package:kinolune/sources/server_admin.dart';
import 'package:kinolune/sources/cloud_link.dart';
import 'package:kinolune/sources/nextcloud_link.dart';
import 'package:kinolune/sources/plex_link.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:kinolune/sources/subsonic_link.dart';
import 'package:kinolune/sync/device_sync.dart';
import 'package:kinolune/trakt/trakt_link.dart';
import 'package:kinolune/tv_mode/tv_mode.dart' show TvMode;
import 'package:kinolune/twitch/live_notifications.dart'
    show LiveNotifier, NoLiveNotifier;
import 'package:kinolune/twitch/twitch_archive.dart';
import 'package:kinolune/twitch/twitch_backend.dart';
import 'package:kinolune/twitch/twitch_downloads.dart';
import 'package:kinolune/twitch/twitch_history.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaPerformanceProfile;
import 'package:pa_player/pa_player.dart'
    show AudioPassthrough, PlayerEngineFactory;
import 'package:pa_player/testing.dart';

bool _fontsLoaded = false;

/// Loads Roboto and Material Icons from the Flutter SDK cache so screenshots
/// show real text instead of the test font boxes.
Future<void> loadAppFonts() async {
  if (_fontsLoaded) return;
  _fontsLoaded = true;
  // Inter from pa_design (fetched by `node design/scripts/fonts-fetch.mjs`).
  final inter = File(
    '../../../design/flutter/pa_design/fonts/InterVariable.ttf',
  );
  if (inter.existsSync()) {
    final loader = FontLoader('packages/pa_design/Inter')
      ..addFont(Future.value(ByteData.sublistView(inter.readAsBytesSync())));
    await loader.load();
  }
  final dir = _materialFontsDir();
  if (dir == null) return;
  Future<void> load(String family, List<String> files) async {
    final loader = FontLoader(family);
    for (final f in files) {
      final file = File('${dir.path}/$f');
      if (file.existsSync()) {
        loader.addFont(
          Future.value(ByteData.sublistView(file.readAsBytesSync())),
        );
      }
    }
    await loader.load();
  }

  await load('Roboto', [
    'Roboto-Regular.ttf',
    'Roboto-Medium.ttf',
    'Roboto-Bold.ttf',
    'Roboto-Black.ttf',
    'Roboto-Light.ttf',
  ]);
  await load('MaterialIcons', ['MaterialIcons-Regular.otf']);
  // DSN-046: the glyphs of the touch layout, from the package's own folder.
  final config = File('.dart_tool/package_config.json');
  if (!config.existsSync()) return;
  final packages =
      (jsonDecode(config.readAsStringSync()) as Map)['packages'] as List;
  final root = packages
      .cast<Map<dynamic, dynamic>>()
      .where((p) => p['name'] == 'cupertino_icons')
      .map((p) => config.absolute.uri.resolve('${p['rootUri']}/'))
      .firstOrNull;
  if (root == null) return;
  final glyphs = File.fromUri(root.resolve('assets/CupertinoIcons.ttf'));
  if (!glyphs.existsSync()) return;
  await (FontLoader('packages/cupertino_icons/CupertinoIcons')
        ..addFont(Future.value(ByteData.sublistView(glyphs.readAsBytesSync()))))
      .load();
}

Directory? _materialFontsDir() {
  final candidates = <String>[
    if (Platform.environment['FLUTTER_ROOT'] != null)
      '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts',
  ];
  // flutter_tester lives in <flutter>/bin/cache/artifacts/engine/<platform>/.
  var d = File(Platform.resolvedExecutable).parent;
  for (var i = 0; i < 4; i++) {
    candidates.add('${d.path}/material_fonts');
    candidates.add('${d.path}/artifacts/material_fonts');
    d = d.parent;
  }
  for (final c in candidates) {
    final dir = Directory(c);
    if (dir.existsSync()) return dir;
  }
  return null;
}

/// Windows asks its runner what sound the receiver takes before a film opens
/// (PLAY-DSK-004). There is none under a test, and the answer never comes on
/// its clock: the player would not open.
void _answerPassthrough() {
  if (!Platform.isWindows || BindingBase.debugBindingType() == null) return;
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
        const MethodChannel(AudioPassthrough.channelName),
        (_) async => null,
      );
}

/// Demo services. Sources go through [FakeSourceManager] (like the Rust
/// source manager); with [reducedSources] through the v0 fallback
/// (`LibrarySourceManager`). [discovery] feeds the add flow.
Future<AppServices> demoServices({
  bool empty = false,
  bool reducedSources = false,
  // BUG-259: the keychain, when a test locks it.
  SecureStore? secureStore,
  SourceDiscovery discovery = const NoSourceDiscovery(),
  DeviceSync? sync,
  TwitchBackend? twitch,
  Preferences? preferences,
  TvMode? tvMode,
  SecretStorageInfo secretStorage = const SecretStorageInfo.unknown(),
  SourceManager Function(Library library)? sourceManager,
  PlayerEngineFactory? engineFactory,
  bool twitchNative = false,
  LibraryProfiles? profiles,
  TwitchDownloads? twitchDownloads,
  TwitchArchive? twitchArchive,
  // TWI-053: the history of the chat, when a test gives one.
  TwitchHistory? twitchHistory,
  JellyfinLink? jellyfin,
  PlexLink? plex,
  // NET-025: a Nextcloud client, when a test gives one.
  NextcloudLink? nextcloud,
  SubsonicLink? subsonic,
  TraktLink? trakt,
  CloudLink? cloud,
  // SRV-006: the own Kinolune server, when a test gives one.
  KinoluneLink? kinolune,
  // SRV-021: setting the own server up, when a test gives it.
  ServerSetupLink? serverSetup,
  UpdateController? updates,
  FakeLibrary? library,
  PersonalMedia? personal,
  ReviewInbox? reviewInbox,
  SourceFiles? files,
  // UI-041: Settings with the advanced sections (off on a fresh install).
  bool advancedSettings = false,
  // NET-024: the availability monitor, when a test gives one.
  AvailabilityService? availability,
  // DIST-032: Wi-Fi and network from Home, when a test gives it.
  NetworkController? network,
  // DIST-036: Kinolune OS updates on this device, when a test gives them.
  OsUpdateController? osUpdates,
  // TWI-035: system notifications, when a test records them.
  LiveNotifier? liveNotifier,
  // LIB-028: live cards of uploads, when a test plays the other devices.
  LiveUploadLink? liveUploadLink,
  // UI-061: offline copies (Downloads), when a test gives them.
  OfflineController? offline,
  // SUB-005: every notification, when a test records them.
  Notifier? notifier,
  // BUG-096: the device folder and the app's folder in «Files» (iOS).
  Future<String> Function()? deviceFolder,
  bool filesAppFolder = false,
  // BUG-216: folders iOS found at another path on this start.
  Map<String, String> movedFolders = const {},
  // DSN-031: the system «reduce transparency» flag, when a test fakes it.
  SystemTransparency? systemTransparency,
  // SUB-030: the anonymous count of installs, when a test gives one.
  InstallCount? installCount,
  // DSN-018: Last.fm and ListenBrainz, when a test looks at them.
  ScrobbleBackend? scrobbleBackend,
}) async {
  _answerPassthrough();
  library ??= empty
      ? FakeLibrary(scanStepDelay: Duration.zero)
      : FakeLibrary.demo(scanStepDelay: Duration.zero);
  final s = AppServices(
    library: library,
    secureStore: secureStore ?? MemorySecureStore(),
    playerEngineFactory:
        engineFactory ?? ({bool video = true}) => FakePlayerEngine(),
    sourceManager: reducedSources
        ? null
        : (sourceManager ?? FakeSourceManager.new)(library),
    // NET-014: a Jellyfin client, when a test gives one.
    jellyfin: jellyfin,
    // NET-012: a Plex client, when a test gives one.
    plex: plex,
    nextcloud: nextcloud,
    // NET-016: a Subsonic client, when a test gives one.
    subsonic: subsonic,
    // SYNC-011: a Trakt link, when a test gives one.
    trakt: trakt,
    // NET-017: cloud storages, when a test gives them.
    cloud: cloud,
    kinolune: kinolune,
    serverSetup: serverSetup,
    discovery: discovery,
    // A family of three (UI-019) for the Devices screen.
    sync: sync ?? FakeDeviceSync.demo(),
    availability: availability,
    clock: () => demoNow,
    imageCache: demoImageCache(),
    tvMode: tvMode,
    preferences: preferences,
    // TWI-013: the fake Helix with made-up channels, signed in.
    twitchBackend: twitch ?? FakeTwitchBackend.demo(now: demoNow),
    secretStorage: secretStorage,
    // TWI-014: a full build whose signed config allows native playback.
    twitchFullBuild: twitchNative,
    twitchNativeAllowed: twitchNative,
    // TWI-017: the download queue, when a test gives one.
    twitchDownloads: twitchDownloads,
    // TWI-019: recordings, rules, saved files, when a test gives them.
    twitchArchive: twitchArchive,
    twitchHistory: twitchHistory,
    // UI-015: in-memory profiles (FakeProfiles) when given.
    profileStore: profiles,
    // PKG-018: in-app updates, when a test gives them.
    updates: updates,
    installCount: installCount,
    // UI-025: personal media, when a test gives it.
    personal: personal,
    // META-016: the review inbox, when a test gives one.
    reviewInbox: reviewInbox,
    // UI-035: files of writable sources, when a test gives them.
    files: files,
    deviceFolder: deviceFolder,
    filesAppFolder: filesAppFolder,
    movedFolders: movedFolders,
    network: network,
    osUpdates: osUpdates,
    liveNotifier: liveNotifier ?? const NoLiveNotifier(),
    liveUploadLink: liveUploadLink,
    offline: offline,
    notifier: notifier,
    systemTransparency: systemTransparency,
    scrobbleBackend: scrobbleBackend,
  );
  await s.init();
  if (advancedSettings) await s.setShowAdvancedSettings(true);
  return s;
}

/// DSN-029: opens a group of Settings v2 (`library`, `playback`,
/// `interface`, `profile`, `devices`, `twitch`, `about`) — beside the list
/// on a desktop, on its own page on a phone, a TV or in a narrow window.
/// Does nothing while a group page already covers the list (phone, TV).
Future<void> openSettingsGroup(WidgetTester tester, String group) async {
  if (!SettingsGroup.values.any((g) => g.name == group)) {
    fail('no settings group "$group"');
  }
  final tile = find.byKey(ValueKey('settings-group-$group'));
  if (tile.evaluate().isEmpty) {
    // A group page already covers the list (phone, TV); anything else is a
    // missing group, not a page to skip.
    final onPage =
        find.byKey(const ValueKey('settings-content')).evaluate().isNotEmpty &&
        find.byKey(const ValueKey('settings-groups')).evaluate().isEmpty;
    if (onPage) return;
    fail('settings group "$group" not found');
  }
  await tester.ensureVisible(tile);
  await settle(tester, 3);
  await tester.tap(tile);
  await settle(tester, 8);
}

/// DSN-054: the page where the user's own keys and accounts are, opened from
/// the library group of Settings.
Future<void> openSettingsKeys(WidgetTester tester) async {
  await openSettingsGroup(tester, 'library');
  final row = find.byKey(const ValueKey('settings-keys-open'));
  if (row.evaluate().isEmpty) await openAdvancedSettings(tester);
  await tester.ensureVisible(row);
  await settle(tester, 3);
  await tester.tap(row);
  await settle(tester, 8);
}

/// Leaves the field that is typed in: what is in it is kept (DSN-054).
Future<void> leaveField(WidgetTester tester) async {
  FocusManager.instance.primaryFocus?.unfocus();
  await settle(tester, 3);
}

/// DSN-029: the scrolling content of the open Settings group (the right
/// pane, or the group's own page).
Finder settingsContent() => find
    .descendant(
      of: find.byKey(const ValueKey('settings-content')).last,
      matching: find.byType(Scrollable),
    )
    .first;

/// DSN-029: on two panes (desktop), opens group after group of Settings
/// until [f] is built and scrolled into view; false when no group has it.
Future<bool> revealInSettings(WidgetTester tester, Finder f) async {
  if (f.evaluate().isNotEmpty) return true;
  for (final g in SettingsGroup.values.map((g) => g.name)) {
    if (find.byKey(ValueKey('settings-group-$g')).evaluate().isEmpty) {
      continue;
    }
    await openSettingsGroup(tester, g);
    try {
      await tester.scrollUntilVisible(
        f,
        200,
        scrollable: settingsContent(),
        maxScrolls: 60,
      );
    } on StateError {
      // Not in this group.
    }
    if (f.evaluate().isNotEmpty) return true;
  }
  return false;
}

/// UI-041, DSN-029: turns «Дополнительно» on in the open Settings group
/// (remembered for every group).
Future<void> openAdvancedSettings(WidgetTester tester) async {
  // DSN-054: a computer shows the groups one after another; the open one is
  // the first with a switch in sight.
  final toggle = find.byWidgetPredicate((w) {
    final k = w.key;
    return k is ValueKey<String> && k.value.startsWith('settings-advanced-');
  }).first;
  await tester.ensureVisible(toggle);
  await settle(tester, 3);
  await tester.tap(toggle);
  await settle(tester, 6);
}

/// A WebDAV and an SMB share and one of our servers "on the network", for
/// the add flow and the first-run setup (UI-004).
const demoDiscovery = StaticSourceDiscovery(
  [
    DiscoveredSource(
      type: SourceType.webdav,
      name: 'Living-room NAS',
      host: '192.168.1.20',
      port: 8080,
      path: '/dav/',
      url: 'http://192.168.1.20:8080/dav/',
      secure: false,
    ),
    DiscoveredSource(
      type: SourceType.smb,
      name: 'Study PC',
      host: '192.168.1.31',
      url: 'smb://192.168.1.31/',
    ),
  ],
  servers: [
    DiscoveredServer(name: 'Home server', host: 'media.local', port: 8487),
  ],
);

/// Demo services with the Streams section shown and five favourites.
Future<AppServices> twitchServices({
  TwitchBackend? twitch,
  DeviceSync? sync,
  PlayerEngineFactory? engineFactory,
  bool twitchNative = false,
  UpdateController? updates,
  TwitchArchive? twitchArchive,
}) async {
  final s = await demoServices(
    twitch: twitch,
    sync: sync,
    engineFactory: engineFactory,
    twitchNative: twitchNative,
    updates: updates,
    twitchArchive: twitchArchive,
  );
  await s.setShowTwitch(true);
  await seedDemoTwitchFavorites(s.twitch);
  return s;
}

/// "Now" of the demo services: a day after the demo data's reference time,
/// so "new" badges do not depend on the date the tests run.
final demoNow = DateTime(2026, 11, 14, 20);

final screenshotKey = GlobalKey();

Widget testApp(
  AppServices services, {
  FormFactor formFactor = FormFactor.desktop,
  Section section = Section.home,
  PaPerformanceProfile performance = PaPerformanceProfile.full,
}) {
  return RepaintBoundary(
    key: screenshotKey,
    child: KinoluneApp(
      services: services,
      performance: performance,
      formFactor: formFactor,
      initialSection: section,
    ),
  );
}

void setSurface(WidgetTester tester, Size logical, {double dpr = 1}) {
  tester.view.devicePixelRatio = dpr;
  tester.view.physicalSize = logical * dpr;
  addTearDown(tester.view.reset);
}

/// Opens the second level of the menu of a card (DSN-054): «More actions».
Future<void> openMenuMore(WidgetTester tester) async {
  final more = find.byKey(const ValueKey('item-menu-more'));
  await tester.ensureVisible(more);
  await tester.tap(more);
  await settle(tester, 4);
}

/// Pumps a few frames without waiting for repeating animations to settle.
Future<void> settle(WidgetTester tester, [int frames = 12]) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// In or out of the TV mode (DSN-063): a test has no window that answers, so
/// the curtain waits for it as long as it ever does.
Future<void> throughCurtain(WidgetTester tester) => settle(tester, 45);

/// Empties Flutter's image cache, the pictures still loading included.
///
/// The cache lives through every test of a file, and a picture an earlier
/// test started to load stays «loading» for good once that test's fake
/// clock is gone: an image of the same key then never shows. Call it at the
/// start of a golden, before the first pump, then [loadImages].
void resetImageCache() {
  PaintingBinding.instance.imageCache
    ..clear()
    ..clearLiveImages();
}

/// Waits until every [Image] on screen has its picture, then pumps.
///
/// Pictures (the brand placeholder assets, the blurred copies of
/// `BlurredArtImage`) are read and decoded for real, outside the fake clock
/// of a widget test, and Flutter's image cache lives through every test of
/// a file. Without this a golden shows them or not depending on the tests
/// that ran before it in the same file and on how busy the machine is
/// (DSN-038: `detail_actions_test` failed in a CI shard and with `--name`).
/// Call it before a golden of a screen with art, after [resetImageCache].
Future<void> loadImages(
  WidgetTester tester, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  // Not the render object of [Image]: one with a semantic label puts its
  // picture under it, one that failed shows its error builder.
  final pictures = find.descendant(
    of: find.byType(Image),
    matching: find.byType(RawImage),
  );
  bool pending() =>
      tester.widgetList<RawImage>(pictures).any((w) => w.image == null);
  final clock = Stopwatch()..start();
  while (pending() && clock.elapsed < timeout) {
    // Real time for the file reads and decoders; the pump then runs what
    // they finished in the test's fake zone (a loaded picture may also lay
    // out new images: an error builder, a second layer).
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
  if (pending()) fail('images still loading after $timeout');
  await settle(tester, 4);
}

/// Unfolds the search field of a library page (DSN-053) and gives it back.
Future<Finder> openLibrarySearch(WidgetTester tester) async {
  final sign = find.byKey(const ValueKey('library-open-search'));
  await tester.ensureVisible(sign);
  await settle(tester, 2);
  await tester.tap(sign);
  await settle(tester, 4);
  return find.byKey(const ValueKey('library-tab-search'));
}

Future<void> pressKey(
  WidgetTester tester,
  LogicalKeyboardKey key, {
  int times = 1,
}) async {
  for (var i = 0; i < times; i++) {
    await tester.sendKeyEvent(key);
    await tester.pump(const Duration(milliseconds: 80));
  }
  await settle(tester, 4);
}

/// [WidgetTester.ensureVisible], and clear of the bar that floats over the
/// top of a page (DSN-053): what is scrolled to the very edge is under it.
Future<void> showClearOfBar(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await settle(tester, 2);
  final page = Scrollable.maybeOf(tester.element(finder), axis: Axis.vertical);
  final under = 76 - tester.getTopLeft(finder).dy;
  if (page == null || under <= 0) return;
  final p = page.position;
  p.jumpTo((p.pixels - under).clamp(p.minScrollExtent, p.maxScrollExtent));
  await settle(tester, 2);
}

/// Writes the current frame to `$KINOLUNE_SCREENSHOTS_DIR/<name>.png`.
Future<void> capture(WidgetTester tester, String name) async {
  final dir = Platform.environment['KINOLUNE_SCREENSHOTS_DIR'];
  if (dir == null || dir.isEmpty) return;
  await precacheScreen(tester);
  final boundary =
      screenshotKey.currentContext!.findRenderObject()!
          as RenderRepaintBoundary;
  final dpr = tester.view.devicePixelRatio;
  final bytes = await tester.runAsync(() async {
    final ui.Image image = await boundary.toImage(pixelRatio: dpr);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return data!.buffer.asUint8List();
  });
  final file = File('$dir/$name.png');
  file.parent.createSync(recursive: true);
  file.writeAsBytesSync(bytes!);
}

/// Loads every image on screen (DOC-015: bundled posters decode off the
/// fake clock), twice for images that appear once others have loaded.
Future<void> precacheScreen(WidgetTester tester) async {
  for (var round = 0; round < 2; round++) {
    final pending = <(ImageProvider, Element)>[
      for (final e in find.byType(Image).evaluate())
        ((e.widget as Image).image, e),
      for (final e in find.byType(DecoratedBox).evaluate())
        if ((e.widget as DecoratedBox).decoration case BoxDecoration(
          image: DecorationImage(:final image),
        ))
          (image, e),
    ];
    if (pending.isEmpty) return;
    var left = pending.length;
    for (final (image, e) in pending) {
      unawaited(
        precacheImage(image, e, onError: (_, _) {}).whenComplete(() => left--),
      );
    }
    // The disk and the decoder answer in real time, what waits for them goes
    // on with a pump: a picture read from a file takes a few turns. One that
    // never loads (a network URL) must not hang the shot: 3 s for all.
    for (var i = 0; i < 100 && left > 0; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump();
    }
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }
}

/// The scroll views of the page, without the one of the desktop sidebar
/// (DSN-035: its sections scroll in short windows): `.first` is the page's
/// own list where `find.byType(Scrollable).first` would be the sidebar.
Finder pageScrollables() => find.byElementPredicate((e) {
  if (e.widget is! Scrollable) return false;
  var inSidebar = false;
  e.visitAncestorElements((a) {
    if (a.widget.key == const ValueKey('nav-sidebar-panel')) {
      inSidebar = true;
      return false;
    }
    return true;
  });
  return !inSidebar;
}, description: 'Scrollable of the page');

/// Scrolls Home down until [finder] is on screen (UI-007: rows below the
/// Continue and Up Next rows start below the fold).
Future<void> scrollHomeTo(WidgetTester tester, Finder finder) async {
  await tester.scrollUntilVisible(
    finder,
    300,
    scrollable: find
        .descendant(
          of: find.byType(HomeScreen),
          matching: find.byType(Scrollable),
        )
        .first,
  );
  await settle(tester, 2);
}

/// Scrolls [finder] into view clear of the bar that floats over the top of
/// the page (DSN-053): what stands at the very edge is under it.
Future<void> showClear(WidgetTester tester, Finder finder) =>
    Scrollable.ensureVisible(tester.element(finder), alignment: .4);

/// Scrolls Home from its top until [finder] is on the screen; to the end
/// when it is not there.
Future<void> lookOnHomeFor(WidgetTester tester, Finder finder) async {
  final page = find
      .descendant(
        of: find.byKey(const ValueKey('home-list')),
        matching: find.byType(Scrollable),
      )
      .first;
  final p = tester.state<ScrollableState>(page).position;
  p.jumpTo(0);
  await settle(tester, 2);
  while (finder.evaluate().isEmpty && p.pixels < p.maxScrollExtent) {
    p.jumpTo((p.pixels + 300).clamp(0, p.maxScrollExtent));
    await settle(tester, 2);
  }
  if (finder.evaluate().isEmpty) return;
  await showClear(tester, finder);
  await settle(tester, 2);
}

/// Opens the UI-063 menu of a source card («Ещё»): of source [id], or of
/// the first card.
Future<void> openSourceMenu(WidgetTester tester, [String? id]) async {
  final more = id != null
      ? find.byKey(ValueKey('source-more-$id'))
      : find
            .byWidgetPredicate(
              (w) =>
                  w.key is ValueKey<String> &&
                  (w.key! as ValueKey<String>).value.startsWith('source-more-'),
            )
            .first;
  await tester.ensureVisible(more);
  await settle(tester, 2);
  await tester.tap(more);
  await settle(tester, 8);
}

/// Picks a kind in the open «Add a source» window (DSN-054): first the place
/// it lies in (a computer, a media server, a cloud), then the kind.
Future<void> pickSourceKind(WidgetTester tester, SourceType type) async {
  Future<void> press(String key) async {
    final f = find.byKey(ValueKey(key));
    await tester.ensureVisible(f);
    await settle(tester, 3);
    await tester.tap(f);
    await settle(tester, 6);
  }

  final place = SourcePlace.values
      .where((p) => p.types.contains(type))
      .firstOrNull;
  if (place == null) return press('source-place-${type.name}');
  await press('source-place-${place.name}');
  await press('source-kind-${type.name}');
}

/// Opens the closed «Name and options» of a source's form.
Future<void> openSourceOptions(WidgetTester tester) async {
  final f = find.byKey(const ValueKey('source-options'));
  await tester.ensureVisible(f);
  await settle(tester, 3);
  await tester.tap(f);
  await settle(tester, 6);
}

/// Scrolls [f] to the middle of the page: at its very top it would lie
/// under the tab bar of a tablet, which the page runs under (DSN-046).
Future<void> bringIntoView(WidgetTester t, Finder f) =>
    Scrollable.ensureVisible(t.element(f.first), alignment: .5);

/// The poster card of a title; its name may also stand on the banner of the
/// page (BUG-203).
Finder posterOf(String title) => find.byWidgetPredicate(
  (w) => w is PosterCard && (w.title ?? w.item.title) == title,
  description: 'poster "$title"',
);

/// Opens a title from its poster, brought into view first: on a TV the
/// posters start below the banner and the filters.
Future<void> tapPoster(WidgetTester t, String title) async {
  if (posterOf(title).evaluate().isEmpty) {
    await t.scrollUntilVisible(
      posterOf(title),
      200,
      scrollable: find
          .ancestor(
            of: find.byType(PosterCard).first,
            matching: find.byType(Scrollable),
          )
          .first,
    );
  }
  await t.ensureVisible(posterOf(title).first);
  await settle(t, 2);
  await t.tap(posterOf(title).first);
}
