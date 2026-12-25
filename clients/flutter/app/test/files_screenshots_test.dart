// SPDX-License-Identifier: MPL-2.0
//
// Glass and light on the pages of files (DSN-054): adding a source and all
// its forms, sources, the files, downloads and uploads, recognition. On a
// phone (390×844), a tablet, a computer (1440×900) and a TV (1920×1080
// pixels). The images go to $KINOLUNE_SCREENSHOTS_DIR when it is set;
// without it only the walk through the pages is checked. Refraction needs
// Impeller:
//   KINOLUNE_SCREENSHOTS_DIR=/tmp/shots \
//     flutter test --enable-impeller test/files_screenshots_test.dart

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_offline.dart';
import 'package:kinolune/fakes/fake_review_inbox.dart';
import 'package:kinolune/fakes/fake_source_files.dart';
import 'package:kinolune/fakes/fake_source_manager.dart';
import 'package:kinolune/fakes/open_films.dart';
import 'package:kinolune/files/files_controller.dart';
import 'package:kinolune/files/files_dialogs.dart';
import 'package:kinolune/files/files_screen.dart';
import 'package:kinolune/files/library_upload.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/library/live_uploads.dart';
import 'package:kinolune/offline/offline_downloads.dart';
import 'package:kinolune/offline/offline_ui.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/platform/system_transparency.dart';
import 'package:kinolune/review/frame_search_notice.dart';
import 'package:kinolune/review/hash_notices.dart';
import 'package:kinolune/review/review_inbox_screen.dart';
import 'package:kinolune/screens/add_source_dialog.dart';
import 'package:kinolune/screens/downloads_screen.dart';
import 'package:kinolune/screens/file_browser_screen.dart';
import 'package:kinolune/screens/home_screen.dart';
import 'package:kinolune/screens/library_open_error.dart';
import 'package:kinolune/screens/sources_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/availability.dart';
import 'package:kinolune/sources/discovery.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:kinolune/widgets/form_window.dart';
import 'package:kinolune/widgets/work_page.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_core/pa_core.dart' show CoreMatchNotice;
import 'package:pa_design/pa_design.dart'
    show
        PaAmbientLight,
        PaAmbientMode,
        PaLiquidGlass,
        PaPerformanceProfile,
        PaRoomField,
        PaRoomShader,
        PaSpectral;

import 'support/fake_cloud.dart';
import 'support/fake_jellyfin.dart';
import 'support/fake_nextcloud.dart';
import 'support/fake_plex.dart';
import 'support/test_app.dart';

typedef _Target = ({String name, FormFactor ff, Size size, double dpr});

const _phone = (
  name: 'phone',
  ff: FormFactor.phone,
  size: Size(390, 844),
  dpr: 2.0,
);
const _tablet = (
  name: 'tablet',
  ff: FormFactor.phone,
  size: Size(834, 1112),
  dpr: 1.5,
);
const _desktop = (
  name: 'desktop',
  ff: FormFactor.desktop,
  size: Size(1440, 900),
  dpr: 1.0,
);
const _tv = (name: 'tv', ff: FormFactor.tv, size: Size(960, 540), dpr: 2.0);
const _all = [_phone, _tablet, _desktop, _tv];
const _three = [_phone, _desktop, _tv];

/// Large text on the narrowest phone.
const _small = (
  name: 'phone-200',
  ff: FormFactor.phone,
  size: Size(360, 740),
  dpr: 2.0,
);

final ru = lookupAppLocalizations(const Locale('ru'));

Future<void> _frame(WidgetTester t, String name) async {
  final dir = Platform.environment['KINOLUNE_SCREENSHOTS_DIR'] ?? '';
  if (dir.isEmpty) return;
  final boundary =
      screenshotKey.currentContext!.findRenderObject()!
          as RenderRepaintBoundary;
  final bytes = await t.runAsync(() async {
    final ui.Image image = await boundary.toImage(
      pixelRatio: t.view.devicePixelRatio,
    );
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return data!.buffer.asUint8List();
  });
  final file = File('$dir/$name.png');
  file.parent.createSync(recursive: true);
  file.writeAsBytesSync(bytes!);
}

/// Real time for decoders and colour measures, a few rounds.
Future<void> _load(WidgetTester t) async {
  await precacheScreen(t);
  for (var i = 0; i < 4; i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 90)),
    );
    await settle(t, 3);
  }
}

/// Scenes a pointer has just touched: the remote did not come there.
const _byPointer = {
  'files-uploading',
  'files-uploading-open',
  'live-card',
  'library-repair',
};

Future<void> _shot(WidgetTester t, String page, _Target at) async {
  await _load(t);
  expect(t.takeException(), isNull);
  // On a TV something is always lit, or nobody knows where the remote is.
  if (at.ff == FormFactor.tv && !_byPointer.contains(page)) {
    final lit = FocusManager.instance.primaryFocus;
    final box = lit?.context?.findRenderObject();
    final route = lit?.context == null ? null : ModalRoute.of(lit!.context!);
    expect(
      lit != null &&
          lit is! FocusScopeNode &&
          box is RenderBox &&
          (route?.isCurrent ?? true),
      isTrue,
      reason: '$page: nothing is lit, the focus is $lit',
    );
  }
  await _frame(t, '$page-${at.name}');
}

Future<void> _done(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

FakeLibrary _library() =>
    FakeLibrary.demo(scanStepDelay: Duration.zero, openFilms: true);

/// The app on Home; the context is of its page, inside the section.
Future<BuildContext> _start(
  WidgetTester t,
  _Target at,
  AppServices services, {
  String locale = 'ru',
  PaPerformanceProfile performance = PaPerformanceProfile.full,
}) async {
  setSurface(t, at.size, dpr: at.dpr);
  if (at.name.endsWith('200')) {
    t.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
  }
  services.locale.value = Locale(locale);
  await t.pumpWidget(
    testApp(services, formFactor: at.ff, performance: performance),
  );
  await settle(t, 14);
  // The keys of a remote: the focus is drawn.
  if (at.ff == FormFactor.tv) {
    await pressKey(t, LogicalKeyboardKey.arrowDown);
  }
  return t.element(
    find.byType(HomeScreen).evaluate().isEmpty
        ? find.byType(Scaffold).first
        : find.byType(HomeScreen).first,
  );
}

Future<void> _tap(WidgetTester t, String key) async {
  final f = find.byKey(ValueKey(key));
  await t.ensureVisible(f.first);
  await settle(t, 3);
  await t.tap(f.first);
  await settle(t, 8);
}

Future<void> _type(WidgetTester t, String key, String text) async {
  final f = find.byKey(ValueKey(key));
  await t.ensureVisible(f);
  await t.enterText(f, text);
  await settle(t, 3);
}

const _found = StaticSourceDiscovery([
  DiscoveredSource(
    type: SourceType.smb,
    name: 'Home NAS',
    host: 'nas.local',
    url: 'smb://192.168.1.10/',
  ),
  DiscoveredSource(
    type: SourceType.dlna,
    name: 'Living Room',
    host: '192.168.1.24',
    url: 'http://192.168.1.24:8200/rootDesc.xml',
  ),
]);

/// Nothing answers, the search goes on.
class _Searching implements SourceDiscovery {
  const _Searching();

  @override
  bool get supported => true;

  @override
  Stream<List<DiscoveredSource>> watch() =>
      StreamController<List<DiscoveredSource>>().stream;

  @override
  Stream<List<DiscoveredServer>> watchServers() => const Stream.empty();
}

void main() {
  setUpAll(() async {
    await loadAppFonts();
    await PaLiquidGlass.preload();
    await PaSpectral.preload();
    await PaRoomShader.preload();
    PaRoomField.synchronous = true;
  });
  setUp(() {
    PaAmbientLight.forceMode = PaAmbientMode.still;
    resetImageCache();
  });
  tearDown(() => PaAmbientLight.forceMode = PaAmbientMode.off);

  /// Real soft shadows: the test renderer draws them as hard shapes.
  void film(String name, Future<void> Function(WidgetTester t) body) =>
      testWidgets(name, (t) async {
        debugDisableShadows = false;
        try {
          await body(t);
        } finally {
          debugDisableShadows = true;
        }
      });

  group('add a source', () {
    for (final at in [..._all, _small]) {
      film('places, ${at.name}', (t) async {
        final s = await demoServices(library: _library(), discovery: _found);
        final c = await _start(t, at, s);
        unawaited(showAddSourceDialog(c));
        await settle(t, 10);
        expect(find.byKey(const ValueKey('source-place-network')), findsOne);
        await _shot(t, 'add-places', at);
        await _tap(t, 'source-place-network');
        await _shot(t, 'add-kinds', at);
        await _done(t);
      });
    }

    for (final at in _three) {
      film('smb, step by step, ${at.name}', (t) async {
        final s = await demoServices(
          library: _library(),
          discovery: const _Searching(),
        );
        final c = await _start(t, at, s);
        unawaited(showAddSourceDialog(c));
        await settle(t, 10);
        await _shot(t, 'add-searching', at);
        await _tap(t, 'source-place-network');
        await _tap(t, 'source-kind-smb');
        await _shot(t, 'smb-1-server', at);
        await t.pump(kSearchPatience);
        await settle(t, 6);
        await _shot(t, 'smb-1-nobody', at);
        await _type(t, 'smb-server', '192.168.1.10');
        await _tap(t, 'smb-next');
        await _type(t, 'smb-user', 'alex');
        await _type(t, 'smb-password', 'nope');
        await _tap(t, 'smb-connect');
        await _shot(t, 'smb-2-wrong-password', at);
        await _type(t, 'smb-password', 'secret');
        await _tap(t, 'smb-connect');
        await _shot(t, 'smb-3-folders', at);
        await _done(t);
      });

      film('forms, ${at.name}', (t) async {
        final s = await demoServices(library: _library());
        final c = await _start(t, at, s);
        unawaited(showAddSourceDialog(c, type: SourceType.sftp));
        await settle(t, 10);
        await _type(t, 'source-url', 'sftp://alex:secret@nas.local');
        await _tap(t, 'source-submit');
        await _shot(t, 'form-sftp', at);
        await _tap(t, 'source-options');
        await _shot(t, 'form-sftp-options', at);
        await _done(t);

        final p = await demoServices(
          library: _library(),
          plex: FakePlexLink(pollsUntilLinked: 2),
        );
        final c2 = await _start(t, at, p);
        unawaited(showAddSourceDialog(c2, type: SourceType.plex));
        await settle(t, 10);
        await _shot(t, 'form-plex-code', at);
        await settle(t, 45);
        await _tap(t, 'plex-user-kid');
        await _shot(t, 'form-plex-who', at);
        await _done(t);

        final l = await demoServices(library: _library());
        final c3 = await _start(t, at, l);
        unawaited(showAddSourceDialog(c3, type: SourceType.local));
        await settle(t, 10);
        await _tap(t, 'source-submit');
        await _shot(t, 'form-local', at);
        await _done(t);
      });
    }
  });

  /// The rest of the forms, on a computer: the same window everywhere.
  group('more forms', () {
    for (final at in [_desktop, _tv]) {
      film('media servers and clouds, ${at.name}', (t) async {
        Future<void> open(AppServices s, SourceType type) async {
          final c = await _start(t, at, s);
          unawaited(showAddSourceDialog(c, type: type));
          await settle(t, 10);
        }

        await open(
          await demoServices(library: _library(), jellyfin: FakeJellyfinLink()),
          SourceType.jellyfin,
        );
        await _type(t, 'jellyfin-address', 'http://192.168.1.20:8096');
        await _shot(t, 'form-jellyfin', at);
        await t.tap(find.text(ru.sourcesJellyfinModeQuickConnect));
        await settle(t, 6);
        await _tap(t, 'jellyfin-submit');
        await _shot(t, 'form-jellyfin-code', at);
        await _done(t);

        await open(
          await demoServices(
            library: _library(),
            nextcloud: FakeNextcloudLink(),
          ),
          SourceType.nextcloud,
        );
        await _type(t, 'nextcloud-address', 'cloud.example.org');
        await _shot(t, 'form-nextcloud', at);
        await _done(t);

        await open(
          await demoServices(library: _library(), cloud: FakeCloudLink()),
          SourceType.gdrive,
        );
        await _shot(t, 'form-cloud', at);
        await _done(t);
        await open(
          await demoServices(library: _library(), cloud: FakeCloudLink()),
          SourceType.mega,
        );
        await _shot(t, 'form-mega', at);
        await _done(t);
      });
    }
  });

  /// The same pages for the ones who set them otherwise.
  group('quieter and larger', () {
    Future<AppServices> two({ReduceTransparencyMode? quiet}) async {
      final s = await demoServices(library: _library(), discovery: _found);
      if (quiet != null) s.reduceTransparencyMode.value = quiet;
      await s.createSource(
        const SourceDraft(
          type: SourceType.smb,
          name: 'Домашний NAS',
          address: 'smb://192.168.1.10/home',
        ),
      );
      return s;
    }

    for (final (name, quiet, weak) in [
      ('opaque', true, false),
      ('weak', false, true),
    ]) {
      for (final at in _three) {
        film('$name, ${at.name}', (t) async {
          final s = await two(quiet: quiet ? ReduceTransparencyMode.on : null);
          final c = await _start(
            t,
            at,
            s,
            performance: weak
                ? PaPerformanceProfile.reduced
                : PaPerformanceProfile.full,
          );
          _push(c, const SourcesScreen(checkOnOpen: false));
          await settle(t, 10);
          await _tap(t, 'source-more-src-demo');
          await _shot(t, 'sources-menu-$name', at);
          await _pop(t);
          unawaited(showAddSourceDialog(t.element(find.byType(SourcesScreen))));
          await settle(t, 10);
          await _shot(t, 'add-places-$name', at);
          await _done(t);
        });
      }
    }

    for (final locale in ['en', 'uk']) {
      for (final at in _three) {
        film('in $locale, ${at.name}', (t) async {
          final c = await _start(t, at, await two(), locale: locale);
          _push(c, const SourcesScreen(checkOnOpen: false));
          await settle(t, 10);
          await _shot(t, 'sources-$locale', at);
          final page = t.element(find.byType(SourcesScreen));
          unawaited(showAddSourceDialog(page));
          await settle(t, 10);
          await _shot(t, 'add-places-$locale', at);
          await _pop(t);
          unawaited(showAddSourceDialog(page, type: SourceType.sftp));
          await settle(t, 10);
          await _tap(t, 'source-submit');
          await _shot(t, 'form-sftp-$locale', at);
          await _done(t);
        });
      }
    }

    // Text at 200 % in the forms, on a TV too; a narrow window of a computer.
    for (final at in [
      _small,
      (name: 'tv-200', ff: FormFactor.tv, size: Size(960, 540), dpr: 2.0),
      (name: 'narrow', ff: FormFactor.desktop, size: Size(560, 700), dpr: 1.0),
    ]) {
      film('forms, ${at.name}', (t) async {
        final c = await _start(t, at, await two());
        unawaited(showAddSourceDialog(c, type: SourceType.smb));
        await settle(t, 10);
        await _shot(t, 'smb-1-server', at);
        await _pop(t);
        unawaited(showAddSourceDialog(c, type: SourceType.sftp));
        await settle(t, 10);
        await _type(t, 'source-url', 'sftp://alex:secret@nas.local');
        await _tap(t, 'source-submit');
        await _shot(t, 'form-sftp', at);
        await _pop(t);
        if (at == _small) return _done(t);
        _push(c, const SourcesScreen(checkOnOpen: false));
        await settle(t, 10);
        await _shot(t, 'sources', at);
        await _done(t);
      });
    }
  });

  group('sources', () {
    for (final at in [..._all, _small]) {
      film('sources, ${at.name}', (t) async {
        final s = await demoServices(library: _library());
        final fake = s.sourceManager as FakeSourceManager;
        final nas = await s.createSource(
          const SourceDraft(
            type: SourceType.smb,
            name: 'Домашний NAS',
            address: 'smb://192.168.1.10/home',
            username: 'alex',
            password: 'secret',
            sync: SourceSyncMode.password,
          ),
        );
        final c = await _start(t, at, s);
        _push(c, const SourcesScreen(checkOnOpen: false));
        await settle(t, 10);
        await s.checkSource('src-demo');
        fake.nextError = const SourceException(
          SourceErrorCode.shareNotFound,
          'source 1: not found: smb://192.168.1.10/home: share not found: '
          'Connect failed: Tree Connect failed (NT status 0xC00000CC)',
        );
        await s.checkSource(nas.id);
        await settle(t, 4);
        await _shot(t, 'sources', at);
        if (at == _small) return _done(t);
        await _tap(t, 'source-more-src-demo');
        await _shot(t, 'sources-menu', at);
        await _tap(t, 'source-menu-details');
        await _shot(t, 'sources-details', at);
        await _done(t);
      });
    }

    for (final at in _three) {
      film('sources that are down, ${at.name}', (t) async {
        final monitor = FakeAvailability();
        final s = await demoServices(
          library: _library(),
          availability: monitor,
          sync: FakeDeviceSync.demo()..outbox = 12,
        );
        final nas = await s.createSource(
          const SourceDraft(
            type: SourceType.smb,
            name: 'Домашний NAS',
            address: 'smb://192.168.1.10/home',
            username: 'alex',
          ),
        );
        final c = await _start(t, at, s);
        monitor.targets = [
          TargetAvailability(
            id: 'source:${nas.id}',
            kind: 'smb',
            name: nas.name,
            status: Availability.unavailable,
            since: demoNow.subtract(const Duration(minutes: 55)),
            lastOk: demoNow.subtract(const Duration(minutes: 55)),
            reason: 'connection timed out',
            syncChannel: true,
          ),
          TargetAvailability(
            id: 'source:src-demo',
            kind: 'local',
            name: 'Demo',
            status: Availability.noAccess,
            since: demoNow.subtract(const Duration(minutes: 20)),
            reason: 'authentication failed: bad password',
          ),
        ];
        _push(c, const SourcesScreen(checkOnOpen: false));
        await settle(t, 10);
        await _shot(t, 'sources-down', at);
        await _done(t);
      });

      film('what the app tells once, ${at.name}', (t) async {
        final s = await demoServices(library: _library());
        final c = await _start(t, at, s);
        _push(
          c,
          WorkPage(
            title: 'Уведомления',
            slivers: [
              SliverList.list(
                children: [
                  const SizedBox(height: 4),
                  FrameSearchNoticeCard(onOk: () {}, onTurnOff: () {}),
                  const SizedBox(height: 16),
                  WorkNotice(
                    icon: Icons.system_update_outlined,
                    tone: KColors.statusWarning,
                    margin: const EdgeInsets.only(bottom: 12),
                    text: ru.serverCompatUpdateServer,
                  ),
                ],
              ),
            ],
          ),
        );
        await settle(t, 10);
        if (at.ff == FormFactor.tv) {
          await pressKey(t, LogicalKeyboardKey.arrowDown);
        }
        await _shot(t, 'notices', at);
        final c2 = t.element(find.byType(FrameSearchNoticeCard));
        unawaited(
          showKForm<bool>(
            context: c2,
            builder: (_) => HashNoticesDialog(
              notices: [
                for (final (i, (was, now)) in const [
                  ('Big Buck Bunny', 'Caminandes'),
                  ('Spring', 'Coffee Run'),
                  (null, 'Sintel'),
                ].indexed)
                  CoreMatchNotice(
                    id: i,
                    path: 'Movies/video_${i + 1}.mkv',
                    provider: 'anidb',
                    extId: '$i',
                    oldTitle: was,
                    newTitle: now,
                    createdAtMs: 0,
                  ),
              ],
            ),
          ),
        );
        await settle(t, 8);
        await _shot(t, 'hash-notices', at);
        await _done(t);
      });
    }

    for (final at in _three) {
      film('no sources and a scan, ${at.name}', (t) async {
        final e = await demoServices(empty: true);
        await e.completeOnboarding();
        final c = await _start(t, at, e);
        _push(c, const SourcesScreen(checkOnOpen: false));
        await settle(t, 10);
        await _shot(t, 'sources-empty', at);
        await _done(t);

        final s = await demoServices(
          library: FakeLibrary.demo(
            scanStepDelay: const Duration(milliseconds: 900),
            openFilms: true,
          ),
        );
        final c2 = await _start(t, at, s);
        _push(c2, const SourcesScreen(checkOnOpen: false));
        await settle(t, 6);
        unawaited(s.scan(sourceId: 'src-demo'));
        await settle(t, 12);
        await _load(t);
        await _frame(t, 'sources-scan-${at.name}');
        await settle(t, 260);
        await _done(t);
      });

      film('the library does not open, ${at.name}', (t) async {
        setSurface(t, at.size, dpr: at.dpr);
        t.platformDispatcher.localesTestValue = [const Locale('ru')];
        addTearDown(t.platformDispatcher.clearLocalesTestValue);
        await t.pumpWidget(
          RepaintBoundary(
            key: screenshotKey,
            child: LibraryOpenErrorApp(
              formFactor: at.ff,
              reason: StateError('database disk image is malformed'),
              onRetry: () {},
              onRepair: (_) async {},
              canRestorePreMigrationCopy: true,
            ),
          ),
        );
        await settle(t, 8);
        await _shot(t, 'library-error', at);
        await _tap(t, 'library-open-repair');
        await _shot(t, 'library-repair', at);
        await _done(t);
      });
    }
  });

  group('files', () {
    for (final at in [..._all, _small]) {
      film('browser, ${at.name}', (t) async {
        final s = await demoServices(library: _library());
        final c = await _start(t, at, s);
        final source = s.managedSources.first;
        _push(c, FileBrowserScreen(source: source, dir: 'Movies'));
        await settle(t, 10);
        await _shot(t, 'browser-folders', at);
        await _done(t);
        final c2 = await _start(t, at, s);
        _push(
          c2,
          FileBrowserScreen(source: source, dir: 'Shows/Caminandes/Season 01'),
        );
        await settle(t, 10);
        await _shot(t, 'browser', at);
        await _tap(t, 'browser-sort');
        await _shot(t, 'browser-view', at);
        await _done(t);
      });
    }

    for (final at in _all) {
      film('own files, ${at.name}', (t) async {
        final files = FakeSourceFiles(
          now: () => DateTime(2026, 11, 17, 12),
          sizeOf: (_) => 48 * 1000 * 1000,
        );
        final s = await demoServices(
          library: _library(),
          files: files,
          sourceManager: (l) => FakeSourceManager(l, numericIds: true),
        );
        final nas = await s.createSource(
          const SourceDraft(
            type: SourceType.smb,
            name: 'Домашний NAS',
            address: 'smb://nas.local/media',
          ),
        );
        final id = int.parse(nas.id);
        files
          ..addFolder(id, 'Фильмы')
          ..addFolder(id, 'Фильмы/Короткие')
          ..addFolder(id, 'Отпуск 2025')
          ..addFolder(id, 'Старые записи с камеры')
          ..addFile(id, 'Отпуск 2025/море.mp4', 820 * 1000 * 1000)
          ..addFile(id, 'Закат на озере.mp4', 1240 * 1000 * 1000)
          ..addFile(id, 'clip.mp4', 120 * 1000 * 1000)
          ..addFile(id, 'Песня для дороги.flac', 34 * 1000 * 1000)
          ..addFile(id, 'Заметки.txt', 2048);
        final c = await _start(t, at, s);
        unawaited(openFiles(c, sourceId: id, sourceName: nas.name));
        await settle(t, 10);
        await _shot(t, 'files', at);
        await _tap(t, 'files-menu-clip.mp4');
        await _shot(t, 'files-menu', at);
        await _tap(t, 'files-action-move');
        await _shot(t, 'files-move', at);
        await _pop(t);
        final hold = Completer<void>();
        files.holdUploads = hold;
        final upload = s.filesControl!.enqueue(
          const [
            UploadRequest('/pick/IMG_0001.mp4'),
            UploadRequest('/pick/IMG_0002.mp4'),
            UploadRequest('/pick/IMG_0003.mp4'),
          ],
          sourceId: id,
          dir: '',
        );
        await settle(t, 6);
        await upload;
        await _shot(t, 'files-uploading', at);
        await _tap(t, 'files-uploads');
        await _shot(t, 'files-uploading-open', at);
        await _tap(t, 'files-uploads');
        unawaited(askNameConflict(c, ['clip.mp4']));
        await settle(t, 8);
        await _shot(t, 'files-conflict', at);
        await _pop(t);
        hold.complete();
        files.holdUploads = null;
        await settle(t, 10);
        await files.trash(id, 'clip.mp4');
        await files.trash(id, 'Отпуск 2025');
        // Back to the start of the page: the header may have gone.
        await t.drag(pageScrollables().first, const Offset(0, 900));
        await settle(t, 6);
        await _tap(t, 'files-open-trash');
        await _shot(t, 'files-trash', at);
        final item = (await files.trashList(id)).first;
        if (at.ff == FormFactor.tv) {
          await _tap(t, 'files-trash-${item.id}');
          await pressKey(t, LogicalKeyboardKey.arrowDown);
          await _shot(t, 'files-trash-menu', at);
        }
        await _tap(t, 'files-forever-${item.id}');
        await _shot(t, 'files-delete-forever', at);
        if (at.ff == FormFactor.tv) {
          await pressKey(t, LogicalKeyboardKey.arrowRight);
          await _shot(t, 'files-delete-forever-lit', at);
        }
        await _done(t);
      });
    }
  });

  group('files, nothing and trouble', () {
    for (final at in _three) {
      film('empty and failed, ${at.name}', (t) async {
        final files = FakeSourceFiles(now: () => DateTime(2026, 11, 17, 12));
        final s = await demoServices(
          library: _library(),
          files: files,
          sourceManager: (l) => FakeSourceManager(l, numericIds: true),
        );
        final nas = await s.createSource(
          const SourceDraft(
            type: SourceType.smb,
            name: 'Домашний NAS',
            address: 'smb://nas.local/media',
          ),
        );
        final id = int.parse(nas.id);
        final c = await _start(t, at, s);
        unawaited(openFiles(c, sourceId: id, sourceName: nas.name));
        await settle(t, 10);
        await _shot(t, 'files-empty', at);
        await _tap(t, 'files-open-trash');
        await _shot(t, 'files-trash-empty', at);
        await _done(t);
        final c2 = await _start(t, at, s);
        unawaited(
          openFiles(c2, sourceId: id, sourceName: nas.name, dir: 'Нет её'),
        );
        await settle(t, 10);
        await _shot(t, 'files-failed', at);
        await _done(t);
      });
    }
  });

  group('downloads', () {
    for (final at in [..._all, _small]) {
      film('downloads, ${at.name}', (t) async {
        final backend = FakeOfflineBackend(
          titles: const {
            'open-tears-of-steel': 'Tears of Steel',
            '$openShowId-s1e2': 'Caminandes · S1 · E2',
            '$openShowId-s1e3': 'Caminandes · S1 · E3',
          },
        )..size = 3 << 30;
        final films = {
          for (final f in openFilmItems(demoNow).movies) f.title: f,
        };
        String of(String title) => films[title]!.id;
        backend.titles[of('Tears of Steel')] = 'Tears of Steel';
        backend.titles[of('Spring')] = 'Spring';
        final s = await demoServices(
          library: _library(),
          offline: OfflineController(backend),
          files: FakeSourceFiles(sizeOf: (_) => 1000),
        );
        backend
          ..addCopy(of('Sintel'), 'Sintel', 7 << 30)
          ..addCopy(
            '$openShowId-s1e1',
            'Caminandes · S1 · E1',
            1288490188,
            watched: true,
          );
        for (final id in [
          of('Tears of Steel'),
          '$openShowId-s1e2',
          of('Spring'),
        ]) {
          await s.offline!.download(OfflineTarget.item(id));
        }
        backend.advance(.62);
        await s.offline!.refresh();
        await backend.control(s.offline!.queue.last, OfflineAction.pause);
        await s.offline!.refresh();
        final c = await _start(t, at, s);
        _push(c, const DownloadsScreen());
        await settle(t, 10);
        await _shot(t, 'downloads', at);
        if (at == _small) return _done(t);
        final more = find.byWidgetPredicate(
          (w) => switch (w.key) {
            ValueKey<String>(:final value) =>
              value.startsWith('download-') && value.endsWith('-more'),
            _ => false,
          },
        );
        await t.tap(more.first);
        await settle(t, 8);
        await _shot(t, 'downloads-menu', at);
        await _pop(t);
        await _tap(t, 'downloads-settings');
        await _shot(t, 'downloads-settings', at);
        await _pop(t);
        unawaited(
          chooseOfflineQuality(c, durationMs: 734000, originalBytes: 3 << 30),
        );
        await settle(t, 8);
        await _shot(t, 'offline-quality', at);
        await _done(t);
      });
    }

    for (final at in _three) {
      film('no downloads yet, ${at.name}', (t) async {
        final s = await demoServices(
          library: _library(),
          offline: OfflineController(FakeOfflineBackend()),
        );
        final c = await _start(t, at, s);
        _push(c, const DownloadsScreen());
        await settle(t, 10);
        await _shot(t, 'downloads-empty', at);
        await _done(t);
      });

      film('a film on its way in, ${at.name}', (t) async {
        final link = MemoryLiveUploadLink(deviceId: 'here');
        final s = await demoServices(library: _library(), liveUploadLink: link);
        final film = openFilmItems(demoNow).movies
            .firstWhere((f) => f.title == 'Cosmos Laundromat');
        link.remoteRecord(
          LiveUploadRecord(
            id: 'u1',
            phase: LiveUploadPhase.recognized,
            deviceId: 'pc',
            info: LiveUploadInfo(
              name: 'Cosmos.Laundromat.2015.mkv',
              kind: LiveUploadKind.movie,
              size: 2900 * 1000 * 1000,
              dir: 'Movies',
              deviceName: 'Desktop',
              guess: LiveUploadGuess(
                title: film.title,
                year: film.year,
                posterUrl: film.posterUrl,
              ),
            ).toJson(),
          ),
        );
        setSurface(t, at.size, dpr: at.dpr);
        s.locale.value = const Locale('ru');
        await t.pumpWidget(
          testApp(s, formFactor: at.ff, section: Section.movies),
        );
        await settle(t, 14);
        link.remoteTick(
          LiveUploadTick(
            id: 'u1',
            deviceId: 'pc',
            progress: const LiveUploadProgress(
              state: LiveUploadState.copying,
              done: 1740 * 1000 * 1000,
              size: 2900 * 1000 * 1000,
              rate: 85 * 1000 * 1000,
            ),
          ),
        );
        await settle(t, 6);
        await _shot(t, 'live-card', at);
        await _done(t);
      });
    }

    film('files held over the window', (t) async {
      final s = await demoServices(library: _library());
      await _start(t, _desktop, s);
      final zone = t.state<LibraryDropZoneState>(find.byType(LibraryDropZone));
      zone.hover(true, const Offset(1050, 520));
      await settle(t, 10);
      await _shot(t, 'drop', _desktop);
      await _done(t);
    });
  });

  group('recognition', () {
    /// Known films only: the open ones of the demo library.
    ReviewInbox inbox() {
      final films = {for (final f in openFilmItems(demoNow).movies) f.title: f};
      MatchCandidate of(String title, double score, {bool current = false}) =>
          MatchCandidate(
            extKind: 'movie',
            extId: title,
            title: title,
            year: films[title]!.year,
            posterUrl: films[title]!.posterUrl,
            overview: films[title]!.overview,
            score: score,
            current: current,
            signals: MatchSignals(
              title: score,
              tier: 'fuzzy',
              fileYear: films[title]!.year,
              year: films[title]!.year,
              fileKind: 'movie',
              kind: 'movie',
              episodesBad: score < .5 ? 2 : 0,
              language: true,
            ),
          );
      return FakeReviewInbox(
        entries: [
          ReviewEntry(
            workId: 1,
            itemId: 'm1',
            state: ReviewState.check,
            title: 'Cosmos Laundromat',
            localTitle: 'cosmos laundry',
            confidence: .81,
            files: 24,
            posterUrl: films['Cosmos Laundromat']!.posterUrl,
            samplePath: 'Movies/cosmos_laundry_first_cycle_2015_1080p.mkv',
            candidates: [
              of('Cosmos Laundromat', .81, current: true),
              of('Tears of Steel', .52),
              of('Spring', .47),
              of('Coffee Run', .31),
            ],
          ),
          ReviewEntry(
            workId: 2,
            itemId: 'm2',
            state: ReviewState.check,
            title: 'Big Buck Bunny',
            confidence: .58,
            posterUrl: films['Big Buck Bunny']!.posterUrl,
            samplePath: 'Movies/bbb_sunflower.mp4',
            candidates: [of('Big Buck Bunny', .58, current: true)],
          ),
          const ReviewEntry(
            workId: 3,
            itemId: 'm3',
            state: ReviewState.manual,
            title: 'VID 20240612',
            samplePath: 'Movies/VID_20240612_181455.mp4',
          ),
        ],
        folderRules: const {
          'm1': FolderRules(
            kind: 'anime',
            rules: [FolderRule(id: 1, folder: 'Movies/Cosmos')],
          ),
        },
        knowledge: const {
          'm1': KnowledgePlan(
            ids: ['tmdb 1'],
            nfoPaths: ['/Movies/cosmos.nfo'],
            renames: [('/Movies/Cosmos', 'Cosmos [tmdbid-1]')],
          ),
        },
      );
    }

    for (final at in [..._all, _small]) {
      film('review, ${at.name}', (t) async {
        final box = inbox();
        final s = await demoServices(library: _library(), reviewInbox: box);
        final c = await _start(t, at, s);
        _push(c, ReviewInboxScreen(inbox: box));
        await settle(t, 10);
        await _shot(t, 'review-list', at);
        await _tap(t, 'review-run');
        await _shot(t, 'review-question', at);
        if (at == _small) return _done(t);
        await _tap(t, 'review-choose-Tears of Steel');
        await _shot(t, 'review-other', at);
        await _tap(t, 'review-not-found');
        await _tap(t, 'folder-rules-open');
        await _tap(t, 'folder-numbering-edit');
        await _shot(t, 'review-more', at);
        await _tap(t, 'review-confirm');
        await _shot(t, 'review-answered', at);
        await _tap(t, 'review-skip');
        await _shot(t, 'review-nothing', at);
        await settle(t, 90);
        await _done(t);
      });
    }
  });
}

void _push(BuildContext c, Widget page) => unawaited(
  Navigator.of(c).push(MaterialPageRoute<void>(builder: (_) => page)),
);

/// Closes the window on top.
Future<void> _pop(WidgetTester t) async {
  t.state<NavigatorState>(find.byType(Navigator).first).pop();
  await settle(t, 8);
}
