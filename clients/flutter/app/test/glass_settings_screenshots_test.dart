// SPDX-License-Identifier: MPL-2.0
//
// Settings and everything under them in glass and light (DSN-054): the
// groups, the search, the pages of the subtitles, sound, keys, About,
// licences, health, status, the log and the connections, on a phone, a
// tablet, a computer and a TV, in Russian; a few with Ukrainian and large
// text. The images go to $KINOLUNE_SCREENSHOTS_DIR when it is set, without
// it only the walk through the pages is checked:
//   KINOLUNE_SCREENSHOTS_DIR=/tmp/shots flutter test --enable-impeller \
//     test/glass_settings_screenshots_test.dart

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show LicenseEntryWithLineBreaks;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/diagnostics/diagnostics.dart';
import 'package:kinolune/diagnostics/health_screen.dart';
import 'package:kinolune/diagnostics/status_screen.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_offline.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/integration/library.dart' show LibraryProfile;
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/offline/offline_downloads.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/platform/system_transparency.dart';
import 'package:kinolune/screens/about_screen.dart';
import 'package:kinolune/screens/connection_status_screen.dart';
import 'package:kinolune/screens/licences_screen.dart';
import 'package:kinolune/screens/settings_keys_screen.dart';
import 'package:kinolune/screens/subtitle_settings_screen.dart';
import 'package:kinolune/screens/track_settings_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/sources/availability.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart'
    show
        PaAmbientLight,
        PaAmbientMode,
        PaGlassSettings,
        PaLiquidGlass,
        PaPerformanceProfile,
        PaRoomField,
        PaRoomShader,
        PaSpectral;

import 'package:pa_player/pa_player.dart' hide SubtitleSettings;
import 'package:pa_player/testing.dart';

import 'support/fake_trakt.dart';
import 'support/test_app.dart';

const _targets = <(String, FormFactor, Size, double)>[
  ('phone', FormFactor.phone, Size(390, 844), 2),
  ('desktop', FormFactor.desktop, Size(1440, 900), 1),
  ('tablet', FormFactor.phone, Size(834, 1112), 1.5),
  ('tablet-wide', FormFactor.phone, Size(1194, 834), 1.5),
  ('tv', FormFactor.tv, Size(960, 540), 2),
];

class _Diag implements DiagnosticsBackend {
  @override
  DiagnosticsState status() =>
      const DiagnosticsState(enabled: true, logBytes: 320000, crashReports: 1);
  @override
  DiagnosticsState setEnabled(bool on) => DiagnosticsState(enabled: on);
  @override
  DiagnosticsState clear() => const DiagnosticsState();
  @override
  void log(String level, String target, String message) {}
  @override
  bool recordCrash(String kind, String message, String stack) => false;
  @override
  Future<String> export(
    String outPath,
    Map<String, String> versions,
    Map<String, String> config, {
    Map<String, String> attachments = const {},
  }) async => outPath;
  @override
  String issueUrl(String repoUrl, Map<String, String> versions, String name) =>
      repoUrl;
  @override
  Future<List<String>> recentLog(int maxLines) async => [
    for (var i = 0; i < 9; i++) ...[
      '2026-11-18T19:5$i:02Z  INFO app: Kinolune 0.1.0 started',
      '2026-11-18T19:5$i:03Z  INFO pa_sources: source 2 online (smb)',
      '2026-11-18T19:5$i:09Z  WARN pa_vfs: slow read from '
          'smb://<redacted>@nas/media',
      '2026-11-18T19:5$i:41Z ERROR pa_metadata: TMDB: 429 Too Many Requests',
      '2026-11-18T19:5$i:52Z  INFO pa_library: scan finished: 1 204 files',
    ],
  ];
  @override
  List<CrashInfo> crashes() => [
    CrashInfo(
      name: 'crash-1.txt',
      kind: 'dart',
      headline: 'Null check operator used on a null value',
      time: DateTime.utc(2026, 11, 18, 19, 55, 12),
    ),
  ];
  @override
  String crashText(String name) => 'Kinolune crash report\nkind: dart\n';
  @override
  Map<String, String> engineVersions() => const {
    'mpv': '0.40.0',
    'ffmpeg': 'n8.0',
    'sqlite': '3.50.4',
  };
}

/// A bright frame that "plays".
class _FilmEngine extends FakePlayerEngine {
  _FilmEngine({this.white = false})
    : super(loadedDuration: const Duration(minutes: 12));

  /// Snow from edge to edge: the worst frame for words on glass.
  final bool white;

  @override
  Widget buildVideo(BuildContext context, {BoxFit fit = BoxFit.contain}) =>
      SizedBox.expand(
        child: white
            ? const ColoredBox(color: Color(0xFFFFFFFF))
            : Image.asset(
                'assets/demo-films/sintel-backdrop.jpg',
                fit: BoxFit.cover,
              ),
      );
}

/// A server that sleeps, a hub that answers and a TV of the family.
FakeAvailability _monitor() {
  TargetAvailability target(
    String id,
    String name,
    String kind,
    Availability status, {
    String? reason,
    bool channel = false,
  }) => TargetAvailability(
    id: id,
    name: name,
    kind: kind,
    status: status,
    origin: 'auto',
    reason: reason,
    syncChannel: channel,
    rttMs: status == Availability.available ? 4 : null,
    since: demoNow.subtract(const Duration(minutes: 20)),
    lastOk: demoNow.subtract(const Duration(minutes: 20)),
  );
  AvailabilityTransition change(
    String name,
    Availability from,
    Availability to,
    int minutes,
  ) => AvailabilityTransition(
    targetId: name,
    name: name,
    from: from,
    to: to,
    at: demoNow.subtract(Duration(minutes: minutes)),
  );
  return FakeAvailability()
    ..transitions = [
      change('Attic NAS', Availability.unknown, Availability.available, 95),
      change('Hub', Availability.slow, Availability.available, 48),
      change('Attic NAS', Availability.available, Availability.unavailable, 20),
    ]
    ..targets = [
      target(
        'endpoint:server',
        'Attic NAS',
        'kinolune',
        Availability.unavailable,
        reason: 'connection timed out',
      ),
      target(
        'endpoint:hub',
        'Hub',
        'sync-hub',
        Availability.available,
        channel: true,
      ),
      target(
        'peer:tv',
        'Living room TV',
        'sync-peer',
        Availability.available,
        channel: true,
      ),
    ];
}

/// The offline folder with 3 GB left.
class _Space extends FakeOfflineBackend {
  @override
  Future<OfflineSettings> settings() async => const OfflineSettings(
    availableBytes: 3 * 1000 * 1000 * 1000,
    totalBytes: 128 * 1000 * 1000 * 1000,
  );
}

Future<AppServices> _services({
  bool advanced = false,
  bool empty = false,
  String locale = 'ru',
  OfflineController? offline,
  AvailabilityService? availability,
}) async {
  final s = await demoServices(
    library: empty
        ? null
        : FakeLibrary.demo(scanStepDelay: Duration.zero, openFilms: true),
    empty: empty,
    profiles: FakeProfiles(
      profiles: const [
        LibraryProfile(
          id: 1,
          syncId: 'default',
          name: 'Alex',
          avatar: 'color:0',
        ),
      ],
    ),
    trakt: FakeTrakt(),
    advancedSettings: advanced,
    offline: offline,
    availability: availability,
  );
  // Skipped the first-run setup without a source.
  if (empty) await s.completeOnboarding();
  s.locale.value = Locale(locale);
  return s;
}

Future<void> _frame(WidgetTester t, String name) async {
  final dir = Platform.environment['KINOLUNE_SCREENSHOTS_DIR'] ?? '';
  expect(t.takeException(), isNull, reason: name);
  if (dir.isEmpty) return;
  // The clock of a test runs fast: the screen is not left alone (TV-003).
  if (name.contains('tv') && find.byType(PlayerScreen).evaluate().isEmpty) {
    await t.sendKeyEvent(LogicalKeyboardKey.f12);
  }
  await settle(t, 4);
  await precacheScreen(t);
  for (var i = 0; i < 4; i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await settle(t, 3);
  }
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
  File('$dir/$name.png')
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(bytes!);
}

Future<void> _done(WidgetTester t, AppServices s) async {
  s.traktSync?.dispose();
  await t.pumpWidget(const SizedBox());
  await settle(t, 3);
}

/// [page] over Settings, in the navigator of the section: the bar stays.
Future<void> _push(WidgetTester t, Widget page) async {
  final nav = t.state<NavigatorState>(find.byType(Navigator).last);
  // ignore: unawaited_futures
  nav.push(MaterialPageRoute<void>(builder: (_) => page));
  await settle(t, 12);
}

/// The last page is scrolled down by [by] points.
Future<void> _scroll(WidgetTester t, double by) async {
  final p = t
      .stateList<ScrollableState>(find.byType(Scrollable).hitTestable())
      .where((s) => s.position.axis == Axis.vertical)
      .where((s) => s.position.maxScrollExtent > 0)
      .map((s) => s.position)
      .toList();
  if (p.isEmpty) return;
  final last = p.last;
  last.jumpTo(
    (last.pixels + by).clamp(last.minScrollExtent, last.maxScrollExtent),
  );
  await settle(t, 6);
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
    Diagnostics.instance = Diagnostics(_Diag());
  });
  tearDown(() {
    PaAmbientLight.forceMode = PaAmbientMode.off;
    Diagnostics.instance = Diagnostics.unavailable();
  });

  void film(String name, Future<void> Function(WidgetTester t) body) =>
      testWidgets(name, (t) async {
        debugDisableShadows = false;
        try {
          await body(t);
        } finally {
          debugDisableShadows = true;
        }
      });

  for (final (name, ff, size, dpr) in _targets) {
    final tv = ff == FormFactor.tv;
    final panes = name == 'desktop' || name == 'tablet-wide';

    Future<AppServices> open(
      WidgetTester t, {
      bool advanced = false,
      bool empty = false,
      String locale = 'ru',
      OfflineController? offline,
      AvailabilityService? availability,
    }) async {
      setSurface(t, size, dpr: dpr);
      final s = await _services(
        availability: availability,
        advanced: advanced,
        empty: empty,
        locale: locale,
        offline: offline,
      );
      await t.pumpWidget(testApp(s, formFactor: ff, section: Section.settings));
      await settle(t, 16);
      return s;
    }

    film('groups, $name', (t) async {
      final s = await open(t);
      if (tv) await pressKey(t, LogicalKeyboardKey.arrowDown, times: 2);
      await _frame(t, 'settings-$name');
      for (final g in ['playback', 'interface', 'profile', 'about']) {
        if (!panes && g != 'playback' && g != 'interface') continue;
        await openSettingsGroup(t, g);
        await _frame(t, 'group-$g-$name');
        if (g == 'playback' && panes) {
          await _scroll(t, 420);
          await _frame(t, 'group-$g-scrolled-$name');
        }
        if (!panes) {
          t.state<NavigatorState>(find.byType(Navigator).last).pop();
          await settle(t, 8);
        }
      }
      await _done(t, s);
    });

    film('advanced groups, $name', (t) async {
      final s = await open(t, advanced: true);
      for (final g in ['library', 'devices', 'twitch', 'about', 'profile']) {
        await openSettingsGroup(t, g);
        await _frame(t, 'more-$g-$name');
        await _scroll(t, size.height * .7);
        await _frame(t, 'more-$g-2-$name');
        if (!panes) {
          t.state<NavigatorState>(find.byType(Navigator).last).pop();
          await settle(t, 8);
        }
      }
      await _done(t, s);
    });

    film('empty, search, $name', (t) async {
      final e = await open(t, empty: true);
      await _frame(t, 'settings-empty-$name');
      await _done(t, e);
      final s = await open(t);
      final field = find.byKey(const ValueKey('settings-search'));
      await t.enterText(field, 'суб');
      await settle(t, 8);
      await _frame(t, 'search-$name');
      await t.enterText(field, 'квантовый');
      await settle(t, 8);
      await _frame(t, 'search-none-$name');
      await _done(t, s);
    });

    film('a choice, $name', (t) async {
      final s = await open(t);
      await openSettingsGroup(t, 'playback');
      final row = find.byKey(const ValueKey('settings-skip-mode'));
      await t.ensureVisible(row);
      await settle(t, 4);
      await t.tap(row);
      await settle(t, 10);
      await _frame(t, 'choice-$name');
      await _done(t, s);
    });

    film('subtitles and sound, $name', (t) async {
      final s = await open(t);
      await _push(t, const SubtitleSettingsScreen());
      await _frame(t, 'subtitles-$name');
      await t.tap(find.byKey(const ValueKey('subtitles-look-2')));
      await settle(t, 6);
      await _scroll(t, 260);
      await _frame(t, 'subtitles-own-$name');
      await _push(t, const TrackSettingsScreen());
      await _frame(t, 'tracks-$name');
      // ignore: unawaited_futures
      pickLanguages(t.element(find.byType(TrackSettingsScreen)), [
        'rus',
        'eng',
      ]);
      await settle(t, 10);
      await _frame(t, 'tracks-languages-$name');
      await _done(t, s);
    });

    film('keys, Trakt, $name', (t) async {
      final s = await open(t);
      await _push(t, const SettingsKeysScreen());
      await _frame(t, 'keys-$name');
      await _scroll(t, size.height);
      await _frame(t, 'keys-2-$name');
      t.state<NavigatorState>(find.byType(Navigator).last).pop();
      await settle(t, 8);
      await openSettingsGroup(t, 'devices');
      final signIn = find.byKey(const ValueKey('settings-trakt-sign-in'));
      await t.ensureVisible(signIn);
      await settle(t, 4);
      await t.tap(signIn);
      await settle(t, 10);
      await _frame(t, 'trakt-code-$name');
      await _done(t, s);
    });

    film('about, $name', (t) async {
      final s = await open(t);
      await _push(t, const AboutScreen());
      await _frame(t, 'about-$name');
      await _push(t, const AttributionsScreen());
      await _frame(t, 'attributions-$name');
      await _push(t, const LicencesScreen());
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 500)),
      );
      await settle(t, 8);
      await _frame(t, 'licences-$name');
      await _scroll(t, size.height * .8);
      await _frame(t, 'licences-2-$name');
      await _push(
        t,
        const LicenceTextScreen(
          name: 'libsmb2',
          entries: [
            LicenseEntryWithLineBreaks(
              ['libsmb2'],
              'Kinolune reads SMB network shares with libsmb2, a separate '
              'shared library under the GNU Lesser General Public License '
              'v2.1 or later, loaded at run time.\n\nYou may replace it with '
              'your own build.',
            ),
          ],
        ),
      );
      await _frame(t, 'licence-text-$name');
      await _push(t, const AboutBuildScreen());
      await _frame(t, 'about-build-$name');
      await _done(t, s);
    });

    film('health and status, $name', (t) async {
      final offline = OfflineController(_Space());
      await offline.refresh();
      final s = await open(t, offline: offline);
      await _push(t, const HealthScreen());
      await settle(t, 14);
      await _frame(t, 'health-$name');
      await _push(t, StatusScreen(diagnostics: Diagnostics.instance));
      await _frame(t, 'status-$name');
      await _scroll(t, size.height * .7);
      await _frame(t, 'status-2-$name');
      await _push(t, LogScreen(diagnostics: Diagnostics.instance));
      await _frame(t, 'log-$name');
      await _push(t, const ConnectionStatusScreen());
      await _frame(t, 'connections-empty-$name');
      await _done(t, s);

      final busy = await open(t, availability: _monitor());
      await _push(t, const ConnectionStatusScreen());
      await _frame(t, 'connections-$name');
      await _scroll(t, size.height);
      await _frame(t, 'connections-2-$name');
      await _done(t, busy);
    });
  }

  // Long words, large text, a narrow window, a weak device.
  for (final (name, ff, size, dpr, scale, locale) in [
    ('phone-uk-200', FormFactor.phone, const Size(360, 780), 2.0, 2.0, 'uk'),
    ('narrow-ru', FormFactor.desktop, const Size(760, 800), 1.0, 1.0, 'ru'),
    ('tv-uk-130', FormFactor.tv, const Size(960, 540), 2.0, 1.3, 'uk'),
    (
      'desktop-ru-200',
      FormFactor.desktop,
      const Size(1280, 800),
      1.0,
      2.0,
      'ru',
    ),
    ('weak-desktop', FormFactor.desktop, const Size(1280, 800), 1.0, 1.0, 'ru'),
    // «Reduce Motion» and «Reduce Transparency» together.
    ('quiet-phone', FormFactor.phone, const Size(390, 844), 2.0, 1.0, 'ru'),
    (
      'quiet-desktop',
      FormFactor.desktop,
      const Size(1280, 800),
      1.0,
      1.0,
      'ru',
    ),
    ('quiet-tv', FormFactor.tv, const Size(960, 540), 2.0, 1.0, 'ru'),
  ]) {
    film('words, $name', (t) async {
      setSurface(t, size, dpr: dpr);
      final quiet = name.startsWith('quiet');
      if (quiet) {
        t.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: true);
        addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
      }
      t.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      final s = await _services(advanced: true, locale: locale);
      if (quiet) await s.setReduceTransparencyMode(ReduceTransparencyMode.on);
      await t.pumpWidget(
        testApp(
          s,
          formFactor: ff,
          section: Section.settings,
          performance: name.startsWith('weak')
              ? PaPerformanceProfile.reduced
              : PaPerformanceProfile.full,
        ),
      );
      await settle(t, 16);
      await _frame(t, 'words-settings-$name');
      await openSettingsGroup(t, 'playback');
      await _frame(t, 'words-playback-$name');
      await _push(t, const SubtitleSettingsScreen());
      await t.tap(find.byKey(const ValueKey('subtitles-look-1')));
      await settle(t, 6);
      await _frame(t, 'words-subtitles-$name');
      await _push(t, const AboutScreen());
      await _frame(t, 'words-about-$name');
      await _push(t, const HealthScreen());
      await settle(t, 12);
      await _frame(t, 'words-health-$name');
      await _push(t, const SettingsKeysScreen());
      await _frame(t, 'words-keys-$name');
      if (quiet) {
        await _push(t, const TrackSettingsScreen());
        // ignore: unawaited_futures
        pickLanguages(t.element(find.byType(TrackSettingsScreen)), ['rus']);
        await settle(t, 10);
        await _frame(t, 'words-languages-$name');
      }
      await _done(t, s);
    });
  }

  film('subtitles on a phone on its side', (t) async {
    setSurface(t, const Size(844, 390), dpr: 2);
    final s = await _services();
    await t.pumpWidget(
      testApp(s, formFactor: FormFactor.phone, section: Section.settings),
    );
    await settle(t, 16);
    await _push(t, const SubtitleSettingsScreen());
    await t.tap(find.byKey(const ValueKey('subtitles-look-2')));
    await settle(t, 6);
    await _frame(t, 'subtitles-phone-side');
    await _scroll(t, 200);
    await _frame(t, 'subtitles-own-phone-side');
    await _done(t, s);
  });

  // What the player asks and says over a bright film.
  for (final (name, ff, size, dpr) in [
    ..._targets,
    ('phone-side', FormFactor.phone, const Size(844, 390), 2.0),
    ('phone-uk-200', FormFactor.phone, const Size(360, 780), 2.0),
    ('white', FormFactor.desktop, const Size(1280, 800), 1.0),
    ('white-tv', FormFactor.tv, const Size(960, 540), 2.0),
    ('white-quiet', FormFactor.desktop, const Size(1280, 800), 1.0),
  ]) {
    final tv = ff == FormFactor.tv;
    final large = name.endsWith('200');
    final white = name.startsWith('white');

    Future<(_FilmEngine, PlayerScreenState)> play(
      WidgetTester t, {
      SkipMode mode = SkipMode.auto,
      int at = 31000,
      bool next = false,
    }) async {
      setSurface(t, size, dpr: dpr);
      if (large) {
        t.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      }
      final engine = _FilmEngine(white: white);
      PaTokens.fontFamily = kFontFamily;
      await t.pumpWidget(
        RepaintBoundary(
          key: screenshotKey,
          child: WidgetsApp(
            color: const Color(0xFF000000),
            debugShowCheckedModeBanner: false,
            locale: Locale(large ? 'uk' : 'ru'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            builder: !name.endsWith('quiet')
                ? null
                : (_, child) => PaGlassSettings(
                    scheme: PaTokens.glassScheme,
                    performance: PaPerformanceProfile.full,
                    reduceTransparency: true,
                    child: child!,
                  ),
            onGenerateRoute: (_) => PageRouteBuilder<void>(
              pageBuilder: (_, _, _) => PlayerScreen(
                tvLayout: tv,
                skipMode: mode,
                upNextCountdown: const Duration(seconds: 10),
                request: PlayRequest(
                  uri: '/m/1.mkv',
                  title: 'Caminandes',
                  startPositionMs: at,
                  skipSegments: const [
                    SkipSegment(
                      kind: SkipKind.intro,
                      start: Duration(seconds: 30),
                      end: Duration(seconds: 90),
                    ),
                  ],
                ),
                onProgress: (_, _) {},
                engineFactory: ({bool video = true}) => engine,
                loadNext: !next
                    ? null
                    : () async => UpNextItem(
                        request: const PlayRequest(
                          uri: '/m/2.mkv',
                          title: 'Caminandes · S1 E2 · Gran Dillama',
                        ),
                        onProgress: (_, _) {},
                        picture: (_) => Image.asset(
                          'assets/demo-films/caminandes-s1e2.jpg',
                          fit: BoxFit.cover,
                        ),
                      ),
              ),
            ),
          ),
        ),
      );
      await settle(t, 8);
      return (engine, t.state<PlayerScreenState>(find.byType(PlayerScreen)));
    }

    film('player prompts, $name', (t) async {
      final (engine, state) = await play(t);
      engine.advance(const Duration(seconds: 2));
      state.osd.show();
      await settle(t, 12);
      await _frame(t, 'player-skip-$name');
      state.osd.hide();
      await settle(t, 6);
      await _frame(t, 'player-skip-alone-$name');
      await t.pumpWidget(const SizedBox());
      await settle(t, 3);

      final (_, ending) = await play(t, next: true, at: 60000);
      ending.upNext.show(
        UpNextItem(
          request: const PlayRequest(
            uri: '/m/2.mkv',
            title: 'Caminandes · S1 E2 · Gran Dillama',
          ),
          onProgress: (_, _) {},
          picture: (_) => Image.asset(
            'assets/demo-films/caminandes-s1e2.jpg',
            fit: BoxFit.cover,
          ),
        ),
      );
      ending.osd.show();
      await settle(t, 40);
      await _frame(t, 'player-next-$name');
      ending.upNext.hide();
      ending.sleepTimer.stillWatchingAfter = 1;
      ending.sleepTimer.autoAdvanced();
      await settle(t, 6);
      await _frame(t, 'player-still-$name');
      await t.pumpWidget(const SizedBox());
      await settle(t, 3);

      final (failing, _) = await play(t);
      failing.emit(
        (s) => s.copyWith(
          error: const PlaybackError(PlaybackErrorCode.openFailed, 'no file'),
        ),
      );
      // Longer than the controls stay: the button is still lit.
      await settle(t, 60);
      await _frame(t, 'player-error-$name');
      await t.pumpWidget(const SizedBox());
      await settle(t, 3);
    });

    if (large || white) continue;
    film('no player engine, $name', (t) async {
      setSurface(t, size, dpr: dpr);
      PaTokens.fontFamily = kFontFamily;
      await t.pumpWidget(
        RepaintBoundary(
          key: screenshotKey,
          child: WidgetsApp(
            color: const Color(0xFF000000),
            debugShowCheckedModeBanner: false,
            locale: const Locale('ru'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            onGenerateRoute: (_) => PageRouteBuilder<void>(
              pageBuilder: (_, _, _) =>
                  PlayerUnavailableView(title: 'Caminandes', onBack: () {}),
            ),
          ),
        ),
      );
      await settle(t, 8);
      await _frame(t, 'player-unavailable-$name');
      await t.pumpWidget(const SizedBox());
    });
  }
}
