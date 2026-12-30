// SPDX-License-Identifier: MPL-2.0
//
// Large text (QA-009, UI-061): the screens with the system text size at
// 200 % (WCAG 1.4.4, Android «Font size» at the maximum, iOS Larger Text) in
// Russian — the longest of the interface languages — and in English, on a
// phone, a tablet and the desktop; Android TV at its largest font size
// (130 %). Players and Now Playing also on a phone and a tablet held
// sideways. A RenderFlex overflow or any other framework error fails the
// test. With KINOLUNE_SCREENSHOTS_DIR set the frames are written as PNGs too.
//
// The checks live here; the text_scale_<locale>_<shard>_test.dart files run
// one locale on one group of surfaces each, so the test runner spreads the
// ~340 checks over several workers instead of one isolate (about 4 minutes
// in a row before the split).

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_offline.dart';
import 'package:kinolune/fakes/fake_personal_media.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/features/twitch/chat/chat_model.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/offline/offline_downloads.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/profiles/just_watch_pick_screen.dart';
import 'package:kinolune/profiles/just_watch_screen.dart';
import 'package:kinolune/screens/twitch/twitch_player_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/discovery.dart' show NoSourceDiscovery;
import 'package:kinolune/sources/source_manager.dart';
import 'package:kinolune/tv_mode/tv_mode.dart' show TvModeScale;
import 'package:kinolune/twitch/twitch_service.dart' show TwitchPlayTarget;
import 'package:kinolune/twitch/twitch_native.dart';
import 'package:kinolune/widgets/artwork.dart' show kDemoArtScheme;
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/testing.dart';

import 'test_app.dart';

typedef _Step = Future<void> Function(
  WidgetTester t,
  AppLocalizations l,
  AppServices s,
);

/// A screen: the section the app starts in, the services it needs (the demo
/// library by default), how to reach it, and whether it is also checked
/// with the device held sideways.
class _Screen {
  const _Screen(
    this.section, {
    this.step,
    this.services,
    this.landscape = false,
  });

  final Section section;
  final _Step? step;
  final Future<AppServices> Function()? services;
  final bool landscape;
}

Future<void> _tap(WidgetTester t, Finder f) async {
  // Lazy lists build what is below the fold only when scrolled to.
  if (f.evaluate().isEmpty) {
    await t.scrollUntilVisible(
      f,
      150,
      scrollable: find
          .byWidgetPredicate(
            (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
          )
          .last,
    );
  }
  await bringIntoView(t, f);
  await settle(t, 4);
  await t.tap(f.first);
  await settle(t, 10);
}

Future<void> _tapKey(WidgetTester t, String key) =>
    _tap(t, find.byKey(ValueKey(key)));

/// Types [pin] on the visible pad.
Future<void> _tapPin(WidgetTester t, String pin) async {
  for (final d in pin.split('')) {
    await t.tap(find.byKey(ValueKey('pin-key-$d')).last);
    await t.pump();
  }
  await t.tap(find.byKey(const ValueKey('pin-key-ok')).last);
  await settle(t, 6);
}

/// Types [pin] and Enter on the keyboard.
Future<void> _typePin(WidgetTester t, String pin) async {
  for (final c in pin.split('')) {
    await t.sendKeyEvent(
      LogicalKeyboardKey.findKeyByKeyId(0x30 + int.parse(c))!,
    );
  }
  await t.sendKeyEvent(LogicalKeyboardKey.enter);
  await settle(t, 6);
}

AppShellState _shell(WidgetTester t) => t.state(find.byType(AppShell));

// --- services of the screens beyond the demo library ---------------------

/// Profiles (a parent with PIN 1234, a second adult, a kid) without the
/// start picker unless [picker].
Future<AppServices> _profiles({
  bool kid = false,
  bool picker = false,
  bool appLock = false,
  bool kidJustWatch = false,
}) {
  final p = MemoryPreferences();
  if (kidJustWatch) p.values[Preferences.profileJustWatch('p-mia')] = 'true';
  if (!picker) p.values[Preferences.profilesPickerOnStart] = 'false';
  if (appLock) p.values[Preferences.profilesAppLock] = 'true';
  return demoServices(
    preferences: p,
    profiles: FakeProfiles.demo(kidActive: kid),
  );
}

/// A finished copy, one downloading and one waiting for Wi-Fi.
Future<AppServices> _downloads() =>
    demoServices(offline: OfflineController(FakeOfflineBackend.demo()));

Future<AppServices> _personal() =>
    demoServices(personal: FakePersonalMedia.demo());

const _min = 60000;

LibraryItem _part(String id, String path, int minutes, String title) =>
    LibraryItem(
      id: id,
      kind: ItemKind.track,
      title: title,
      posterUrl: '${kDemoArtScheme}album',
      filePath: path,
      durationMs: minutes * _min,
    );

/// A book in three parts with long names, half-way through.
Audiobook _book() => Audiobook(
  key: 'file:aaaa',
  title: 'Дом у маяка на краю северного моря',
  author: 'Анна Северова-Константинопольская',
  narrator: 'Илья Громов',
  series: 'Северные истории',
  seriesNumber: 2,
  sourceId: 1,
  relPath: 'Аудиокниги/Анна Северова - Дом у маяка',
  coverUri: '${kDemoArtScheme}album',
  durationMs: 120 * _min,
  parts: [
    for (var n = 1; n <= 3; n++)
      _part('t$n', '/media/Аудиокниги/Дом у маяка/0$n.mp3', 40, 'Часть $n'),
  ],
  chapters: [
    for (var n = 0; n < 3; n++)
      BookChapter(
        title: 'Часть ${n + 1}. Возвращение смотрителя маяка',
        part: n,
        startMs: 0,
        bookStartMs: n * 40 * _min,
        durationMs: 40 * _min,
      ),
  ],
  progress: BookProgress(
    positionMs: 40 * _min,
    durationMs: 120 * _min,
    updatedAt: DateTime(2026, 11, 14, 19),
  ),
);

Future<AppServices> _audiobooks() {
  final library = FakeLibrary.demo(scanStepDelay: Duration.zero);
  library.audiobookList.value = [_book()];
  return demoServices(
    library: library,
    engineFactory: ({bool video = true}) =>
        FakePlayerEngine(loadedDuration: const Duration(minutes: 40)),
  );
}

// --- a native Twitch player with a made-up live proxy and chat ------------

class _Telemetry implements LiveTelemetry {
  @override
  Future<LiveReport?> report({
    required double cacheAhead,
    required double rate,
  }) async => LiveReport.fromJson(const {
    'mode': 'low_latency',
    'latency': 2.5,
    'target': 3.0,
    'rate': 1.0,
    'should_jump': false,
    'ad': null,
    'seek_allowed': true,
    'low_latency': {'prefetch': 2, 'parts': 0},
    'totals': {'segments': 10, 'ad_segments': 0},
  });

  @override
  Future<void> resetPlayhead() async {}

  @override
  Future<void> close() async {}
}

class _Session implements TwitchLiveSession {
  @override
  String get playlistUrl => 'http://127.0.0.1:9/token/live.m3u8';

  @override
  LiveTelemetry telemetry() => _Telemetry();

  @override
  void setMode(LiveLatencyMode mode) {}

  @override
  void setVariant(String url) {}

  @override
  void close() {}
}

class _Source implements TwitchNativeSource {
  @override
  Future<TwitchNativeStream> resolve(TwitchPlayTarget target) async =>
      TwitchNativeStream([
        TwitchQuality(
          id: 'chunked',
          label: '1080p60 (source)',
          url: 'https://usher.test/chunked.m3u8',
          isSource: true,
          height: 1080,
          frameRate: 60,
          bandwidth: 6000000,
        ),
        TwitchQuality(
          id: 'audio_only',
          label: 'audio_only',
          url: 'https://usher.test/audio_only.m3u8',
          audioOnly: true,
          bandwidth: 160000,
        ),
      ]);

  @override
  TwitchLiveSession startLive(String url, LiveLatencyMode mode) => _Session();

  @override
  TwitchLiveSession openVod(String url) => _Session();
}

ChatLine _line(int i, String user, String text) => ChatLine(
  id: 'm$i',
  userId: 'u-$user',
  login: user,
  displayName: user,
  color: '#8A5CF6',
  badges: const [ChatBadge(setId: 'subscriber', title: 'Subscriber')],
  fragments: [ChatFragment.text(text)],
);

/// Opens the live channel in the native player with a few chat lines.
Future<void> _twitchPlayer(
  WidgetTester t,
  AppLocalizations l,
  AppServices s,
) async {
  s.twitch.nativePlayer = (context, target) => openTwitchNative(
    context,
    target,
    source: _Source(),
    engineFactory: (_) =>
        FakePlayerEngine(loadedDuration: const Duration(minutes: 245)),
    chat: (context, login) async => ManualChatFeed(channel: login)
      ..add([
        for (final (i, (user, text)) in const [
          ('lunafox', 'Привет всем! Сегодня рисуем северное сияние'),
          ('averyveryverylongnickname_2026', 'Hello from the other side'),
          ('pixelfan', 'Какой красивый закат получился, 10 из 10'),
        ].indexed)
          LineAdded(_line(i, user, text)),
      ]),
  );
  final context = t.element(find.byType(Scaffold).first);
  // Not awaited: the route stays open.
  // ignore: unawaited_futures
  s.twitch.nativePlayer!(context, const TwitchPlayTarget.live('pixelheron'));
  await settle(t, 14);
}

// --- the screens -----------------------------------------------------------

final _screens = <String, _Screen>{
  // QA-009: the key screens.
  'home': const _Screen(Section.home),
  'movies': const _Screen(Section.movies),
  'movie-detail': _Screen(
    Section.movies,
    step: (t, _, _) => _tap(t, find.text('The Quiet Orbit')),
  ),
  'shows': const _Screen(Section.shows),
  'show-detail': _Screen(
    Section.shows,
    step: (t, _, _) => _tap(t, find.text('Moonlit Bureau')),
  ),
  'player': _Screen(
    Section.movies,
    landscape: true,
    step: (t, _, _) async {
      await _tap(t, find.text('The Quiet Orbit'));
      await _tap(t, find.byIcon(Icons.play_arrow_rounded));
    },
  ),
  'music': const _Screen(Section.music),
  'album': _Screen(
    Section.music,
    step: (t, _, _) => _tap(t, find.text('Nocturne Avenue')),
  ),
  // UI-061: Now Playing also sideways.
  'music-player': _Screen(
    Section.music,
    landscape: true,
    step: (t, l, _) async {
      await _tap(t, find.text('Nocturne Avenue'));
      await _tap(t, find.text(l.musicPlay));
      // DSN-064: on a TV it is the cover in the top bar.
      final cover = find.byKey(const ValueKey('nav-tv-playing'));
      await _tap(
        t,
        cover.evaluate().isNotEmpty
            ? cover
            : find.descendant(
                of: find.byType(NowPlayingBar),
                matching: find.byKey(const ValueKey('bar-title')),
              ),
      );
    },
  ),
  'search': _Screen(
    Section.search,
    step: (t, _, _) async {
      await t.enterText(find.byType(TextField), 'o');
      await settle(t, 6);
    },
  ),
  'settings': const _Screen(Section.settings),
  'add-source': _Screen(
    Section.settings,
    step: (t, l, _) async {
      await openSettingsGroup(t, 'library');
      await _tap(t, find.text(l.addSourceTitle));
    },
  ),
  'sources': _Screen(
    Section.settings,
    step: (t, l, _) async {
      await openSettingsGroup(t, 'library');
      await _tap(t, find.text(l.sourcesManage));
    },
  ),
  'about': _Screen(
    Section.settings,
    step: (t, l, _) async {
      await openSettingsGroup(t, 'about');
      await _tap(t, find.text(l.settingsAboutApp('Kinolune')));
    },
  ),
  'twitch': const _Screen(Section.twitch),
  'twitch-channel': _Screen(
    Section.twitch,
    step: (t, _, _) => _tapKey(t, 'twitch-favorite-pixelheron'),
  ),

  // UI-061: source dialogs and forms.
  'source-webdav': _Screen(
    Section.settings,
    step: (t, l, _) async {
      await openSettingsGroup(t, 'library');
      await _tap(t, find.text(l.addSourceTitle));
      await pickSourceKind(t, SourceType.webdav);
    },
  ),
  'source-smb': _Screen(
    Section.settings,
    step: (t, l, _) async {
      await openSettingsGroup(t, 'library');
      await _tap(t, find.text(l.addSourceTitle));
      await pickSourceKind(t, SourceType.smb);
    },
  ),
  'source-sftp': _Screen(
    Section.settings,
    step: (t, l, _) async {
      await openSettingsGroup(t, 'library');
      await _tap(t, find.text(l.addSourceTitle));
      await pickSourceKind(t, SourceType.sftp);
    },
  ),
  'source-local': _Screen(
    Section.settings,
    step: (t, l, _) async {
      await openSettingsGroup(t, 'library');
      await _tap(t, find.text(l.addSourceTitle));
      await pickSourceKind(t, SourceType.local);
    },
  ),
  'source-edit': _Screen(
    Section.settings,
    services: () async {
      final s = await demoServices();
      await s.createSource(
        const SourceDraft(
          type: SourceType.smb,
          name: 'Сетевое хранилище в гостиной',
          address: 'smb://nas/media',
          username: 'anna',
          password: 'old-pass',
        ),
      );
      return s;
    },
    step: (t, l, _) async {
      await openSettingsGroup(t, 'library');
      await _tap(t, find.text(l.sourcesManage));
      await openSourceMenu(t);
      await _tap(t, find.text(l.sourcesEdit).last);
    },
  ),
  'source-remove': _Screen(
    Section.settings,
    step: (t, l, _) async {
      await openSettingsGroup(t, 'library');
      await _tap(t, find.text(l.sourcesManage));
      await openSourceMenu(t);
      await _tap(t, find.text(l.settingsRemove).last);
    },
  ),
  'source-speed': _Screen(
    Section.settings,
    step: (t, l, _) async {
      await openSettingsGroup(t, 'library');
      await _tap(t, find.text(l.sourcesManage));
      await openSourceMenu(t);
      await _tap(t, find.text(l.sourcesSpeedTest).last);
    },
  ),

  // UI-061: profiles and PIN.
  'profile-picker': _Screen(
    Section.home,
    services: () => _profiles(kid: true, picker: true),
  ),
  'profile-pin': _Screen(
    Section.home,
    services: () => _profiles(kid: true, picker: true),
    step: (t, _, _) => _tapKey(t, 'profile-pick-2'),
  ),
  'app-lock': _Screen(Section.home, services: () => _profiles(appLock: true)),
  // UI-084: the "just watch" mode and choosing its films.
  'just-watch': _Screen(
    Section.home,
    services: () => _profiles(kid: true, kidJustWatch: true),
  ),
  'just-watch-pick': _Screen(
    Section.home,
    services: () => _profiles(kid: true, kidJustWatch: true),
    step: (t, _, _) async {
      await t.scrollUntilVisible(
        find.byKey(justWatchPickKey),
        200,
        scrollable: find
            .descendant(
              of: find.byType(JustWatchScreen),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await _tapKey(t, 'just-watch-pick');
      await _tapPin(t, '1234');
      await settle(t, 10);
      expect(find.byType(JustWatchPickScreen), findsOneWidget);
    },
  ),
  'settings-pin-gate': _Screen(
    Section.settings,
    services: () => _profiles(kid: true),
  ),
  'profiles': _Screen(
    Section.settings,
    services: _profiles,
    step: (t, _, _) async {
      await openSettingsGroup(t, 'profile');
      await _tapKey(t, 'settings-profiles-manage');
      await _tapPin(t, '1234');
    },
  ),
  'profile-editor': _Screen(
    Section.settings,
    services: _profiles,
    step: (t, _, _) async {
      await openSettingsGroup(t, 'profile');
      await _tapKey(t, 'settings-profiles-manage');
      await _tapPin(t, '1234');
      await _tapKey(t, 'profiles-add-kid');
    },
  ),

  // UI-061: downloads.
  'downloads': _Screen(
    Section.home,
    services: _downloads,
    step: (t, _, _) async {
      _shell(t).openDownloads();
      await settle(t, 10);
    },
  ),

  // UI-061: personal media.
  'personal': _Screen(Section.personal, services: _personal),
  'personal-pin': _Screen(
    Section.personal,
    services: _personal,
    step: (t, _, _) => _tapKey(t, 'personal-library-1'),
  ),
  'personal-library': _Screen(
    Section.personal,
    services: _personal,
    step: (t, _, _) async {
      await _tapKey(t, 'personal-library-1');
      await _typePin(t, '2468');
    },
  ),
  'personal-video-actions': _Screen(
    Section.personal,
    services: _personal,
    step: (t, _, s) async {
      await _tapKey(t, 'personal-library-1');
      await _typePin(t, '2468');
      final first = (await s.personal!.videos(1)).first;
      // The «Продолжить» row or the grid, whichever is on screen.
      final tile = find.byWidgetPredicate(
        (w) =>
            w.key == ValueKey('personal-continue-${first.fileId}') ||
            w.key == ValueKey('personal-video-${first.fileId}'),
      );
      // On a low screen with large words the grid is not built yet.
      for (var i = 0; i < 12 && tile.evaluate().isEmpty; i++) {
        await t.drag(find.byType(CustomScrollView).last, const Offset(0, -160));
        await settle(t, 2);
      }
      await t.ensureVisible(tile.first);
      await settle(t, 2);
      await t.longPress(tile.first);
      await settle(t, 6);
    },
  ),

  // UI-061: audiobooks.
  'audiobooks': _Screen(Section.audiobooks, services: _audiobooks),
  'audiobook': _Screen(
    Section.audiobooks,
    services: _audiobooks,
    landscape: true,
    step: (t, _, _) => _tapKey(t, 'audiobook-card-0'),
  ),
  'audiobook-player': _Screen(
    Section.audiobooks,
    services: _audiobooks,
    landscape: true,
    step: (t, _, _) async {
      await _tapKey(t, 'audiobook-card-0');
      await _tapKey(t, 'audiobook-listen');
    },
  ),
  'audiobook-chapters': _Screen(
    Section.audiobooks,
    services: _audiobooks,
    step: (t, _, _) async {
      await _tapKey(t, 'audiobook-card-0');
      await _tapKey(t, 'audiobook-listen');
      await _tapKey(t, 'book-chapters');
    },
  ),

  // UI-061: the Twitch player and its chat.
  'twitch-player': _Screen(
    Section.twitch,
    landscape: true,
    step: _twitchPlayer,
  ),
};

/// Surface, window, pixel ratio and the largest system text size there.
const _surfaces = <String, (FormFactor, Size, double, double)>{
  'phone': (FormFactor.phone, Size(390, 844), 2, 2),
  'tablet': (FormFactor.phone, Size(820, 1180), 2, 2),
  'desktop': (FormFactor.desktop, Size(1280, 800), 1, 2),
  'tv': (FormFactor.tv, Size(960, 540), 2, 1.3),
};

/// Held sideways, for the screens with `landscape`.
const _landscape = <String, (FormFactor, Size, double, double)>{
  'phone-landscape': (FormFactor.phone, Size(844, 390), 2, 2),
  'tablet-landscape': (FormFactor.phone, Size(1180, 820), 2, 2),
};

Future<AppServices> _services(
  Locale locale,
  _Screen screen, {
  bool empty = false,
}) async {
  final make = screen.services;
  final s = make != null
      ? await make()
      : screen.section == Section.twitch
      ? await twitchServices()
      : await demoServices(
          empty: empty,
          discovery: empty ? demoDiscovery : const NoSourceDiscovery(),
        );
  if (screen.section == Section.twitch) await s.setShowTwitch(true);
  await s.setLocale(locale);
  return s;
}

/// Collects framework errors (overflows) while the tree is still mounted, so
/// the report names the widget that overflowed, and fails with all of them.
Future<void> _expectNoErrors(
  WidgetTester t,
  Future<void> Function() body,
) async {
  final errors = <String>[];
  final previous = FlutterError.onError;
  FlutterError.onError = (details) {
    final text = details.toString();
    final widget = RegExp(
      r'error-causing widget was:\s*(\S+?)[:\s]+\S*?/((?:lib|packages)/\S+)',
    ).firstMatch(text);
    errors.add(
      '${details.exceptionAsString().split('\n').first} '
      '(${widget == null ? 'unknown widget' : '${widget[1]} ${widget[2]}'})',
    );
  };
  try {
    await body();
  } finally {
    FlutterError.onError = previous;
  }
  expect(errors.toSet(), isEmpty);
}

/// The locales the large-text checks run in.
const textScaleLocales = [Locale('ru'), Locale('en')];

/// Surface groups, one test file per locale and group. Together they cover
/// every surface (checked by text_scale_shards_test.dart).
const textScaleShards = <String, List<String>>{
  'handheld': ['phone', 'tablet', 'phone-landscape', 'tablet-landscape'],
  'desktop_tv': ['desktop', 'tv'],
};

/// Every surface the checks know, upright and sideways.
Iterable<String> get textScaleSurfaces => [
  ..._surfaces.keys,
  ..._landscape.keys,
];

/// The locales of [tvModeSizeTests], one file each.
const tvModeSizeLocales = [Locale('ru'), Locale('uk')];

/// The screens that ask for a PIN: every key is in view at once.
const _pinScreens = {
  'profile-pin',
  'app-lock',
  'settings-pin-gate',
  'personal-pin',
};

/// BUG-257: the same screens in the TV mode of a computer, on a 1080p
/// television with the interface at 115 %, and at 130 % with the largest
/// system text (together no more than 150 %).
void tvModeSizeTests(Locale locale) {
  final tag = localeTag(locale);
  final l = lookupAppLocalizations(locale);
  for (final (size, text) in const [(1.15, 1.0), (1.3, 2.0)]) {
    final percent = (size * 100).round();
    group('TV mode $percent% $tag', () {
      for (final MapEntry(key: name, value: screen) in _screens.entries) {
        testWidgets(name, (t) async {
          setSurface(t, const Size(1920, 1080), dpr: 1);
          t.platformDispatcher.textScaleFactorTestValue = text;
          addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
          final services = await _services(locale, screen);
          services.tvMode.set(true);
          await services.tvMode.setInterfaceSize(size);
          await _expectNoErrors(t, () async {
            await t.pumpWidget(testApp(services, section: screen.section));
            await settle(t, 10);
            expect(
              MediaQuery.sizeOf(t.element(find.byType(Scaffold).first)).width,
              closeTo(TvModeScale.width / size, .01),
            );
            await screen.step?.call(t, l, services);
            await settle(t, 6);
            if (_pinScreens.contains(name)) {
              for (final key in ['1', 'back', '0', 'ok']) {
                final at = t.getRect(find.byKey(ValueKey('pin-key-$key')).last);
                expect(at.top, greaterThanOrEqualTo(0), reason: key);
                expect(at.bottom, lessThanOrEqualTo(1080), reason: key);
              }
            }
            await capture(t, 'tv-mode-$percent-$tag-$name');
          });
          services.music.pause();
          await t.pumpWidget(const SizedBox());
          await settle(t, 4);
        });
      }
    });
  }
}

/// Registers the large-text checks of [locale] on [surfaces].
void textScaleTests(Locale locale, List<String> surfaces) {
  final tag = localeTag(locale);
  final l = lookupAppLocalizations(locale);
  final all = {..._surfaces, ..._landscape};
  for (final surface in surfaces) {
    final (ff, size, dpr, scale) = all[surface]!;
    final sideways = _landscape.containsKey(surface);
    group('${(scale * 100).round()}% $tag $surface', () {
      for (final MapEntry(key: name, value: screen) in _screens.entries) {
        if (sideways && !screen.landscape) continue;
        testWidgets(name, (t) async {
          setSurface(t, size, dpr: dpr);
          t.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
          final services = await _services(locale, screen);
          await _expectNoErrors(t, () async {
            await t.pumpWidget(
              testApp(services, formFactor: ff, section: screen.section),
            );
            await settle(t, 10);
            // The system text size reaches the app's widgets.
            expect(
              MediaQuery.textScalerOf(t.element(find.byType(Scaffold).first))
                  .scale(10),
              10 * scale,
            );
            await screen.step?.call(t, l, services);
            await settle(t, 6);
            await capture(t, 'text200-$tag-$surface-$name');
          });
          services.music.pause();
          await t.pumpWidget(const SizedBox());
          await settle(t, 4);
        });
      }

      if (sideways) return;
      testWidgets('onboarding', (t) async {
        setSurface(t, size, dpr: dpr);
        t.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
        final services = await _services(
          locale,
          const _Screen(Section.home),
          empty: true,
        );
        await _expectNoErrors(t, () async {
          await t.pumpWidget(testApp(services, formFactor: ff));
          await settle(t, 10);
          await capture(t, 'text200-$tag-$surface-onboarding');
          for (var i = 0; i < 2; i++) {
            final next = find.byKey(const ValueKey('onboarding-next'));
            await showClear(t, next);
            await settle(t, 4);
            await t.tap(next);
            await settle(t, 6);
            await capture(t, 'text200-$tag-$surface-onboarding-$i');
          }
        });
      });
    });
  }
}
