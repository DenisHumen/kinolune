// SPDX-License-Identifier: MPL-2.0
//
// Screenshots of the main screens (demo library, art drawn in code) for
// docs/screenshots/0.1. Run from clients/flutter/app:
//   KINOLUNE_SCREENSHOTS_DIR=../../../docs/screenshots/0.1 \
//     flutter test test/tool/screenshots_test.dart
// Without the variable the test only exercises the flows (no files).

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_twitch.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/devices_screen.dart';
import 'package:kinolune/screens/movie_detail_screen.dart';
import 'package:kinolune/screens/show_detail_screen.dart';
import 'package:kinolune/screens/twitch/twitch_channel_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/discovery.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:material_ui/material_ui.dart';

import '../support/test_app.dart';

typedef _Setup = Future<void> Function(
  WidgetTester tester,
  AppServices services,
);

class _Shot {
  const _Shot(
    this.name,
    this.section, [
    this.setup,
    this.empty = false,
    this.openFilms = true,
  ]);
  final String name;
  final Section section;
  final _Setup? setup;
  final bool empty;

  /// DOC-015: the demo library with the open films (their real posters).
  final bool openFilms;
}

Future<void> _tapText(WidgetTester tester, String text) async {
  await tester.tap(find.text(text).first);
  await settle(tester, 10);
}

/// Settings → Devices. On a phone and a TV the group with nothing but the
/// devices opens them at once (DSN-054); elsewhere the tile does, the last
/// "Devices" once scrolled into view.
Future<void> _openDevices(WidgetTester tester) async {
  // DSN-029: in the «devices» group of Settings.
  await openSettingsGroup(tester, 'devices');
  if (find.byType(DevicesScreen).evaluate().isEmpty) {
    for (var i = 0; i < 2; i++) {
      await tester.ensureVisible(find.text('Devices').last);
      await settle(tester, 4);
    }
    await tester.tap(find.text('Devices').last);
    await settle(tester, 10);
  }
  expect(find.byType(DevicesScreen), findsOneWidget);
}

/// Settings → About, the last section.
Future<void> _openAbout(WidgetTester tester, [AppServices? _]) async {
  // DSN-029: in the «about» group of Settings.
  await openSettingsGroup(tester, 'about');
  await tester.ensureVisible(find.text('About Kinolune'));
  await settle(tester, 4);
  await _tapText(tester, 'About Kinolune');
}

/// First-run setup (UI-042): [steps] times Next.
_Setup _onboarding(int steps) => (t, _) async {
  for (var i = 0; i < steps; i++) {
    await t.tap(find.byKey(const ValueKey('onboarding-next')));
    await settle(t, 6);
  }
};

/// TWI-013: shows the Streams section with five demo favourites and opens it.
Future<void> _openStreams(WidgetTester tester, AppServices services) async {
  await services.setShowTwitch(true);
  await seedDemoTwitchFavorites(services.twitch);
  await settle(tester, 4);
  await tester.tap(find.text('Streams').last);
  await settle(tester, 12);
}

/// UI-006: Settings → Manage sources → Browse files, then into [dirs].
_Setup _fileBrowser(List<String> dirs) => (t, _) async {
  // DSN-029: in the «library» group of Settings.
  await openSettingsGroup(t, 'library');
  await t.ensureVisible(find.text('Manage sources'));
  await settle(t, 4);
  await _tapText(t, 'Manage sources');
  final browse = find.byKey(const ValueKey('source-browse-src-demo'));
  await t.ensureVisible(browse);
  await settle(t, 4);
  await t.tap(browse);
  await settle(t, 10);
  for (final dir in dirs) {
    await t.tap(find.byKey(ValueKey('browser-entry-$dir')));
    await settle(t, 6);
  }
};

final _twitchShots = <_Shot>[
  _Shot('twitch', Section.home, _openStreams),
  _Shot('twitch-channels', Section.home, (t, s) async {
    await _openStreams(t, s);
    await t.tap(find.byKey(const ValueKey('twitch-tab-channels')));
    await settle(t, 6);
  }),
  _Shot('twitch-channel', Section.home, (t, s) async {
    await _openStreams(t, s);
    final channel = find.byKey(const ValueKey('twitch-favorite-pixelheron'));
    await bringIntoView(t, channel);
    await settle(t, 3);
    await t.tap(channel);
    await settle(t, 10);
    expect(find.byType(TwitchChannelScreen), findsOneWidget);
  }),
];

final _desktopShots = <_Shot>[
  const _Shot('home', Section.home),
  _Shot('movies', Section.movies),
  // UI-008: filters, list mode and the context menu.
  _Shot('movies-filtered', Section.movies, (t, _) async {
    await t.tap(find.byKey(const ValueKey('filter-watch-inProgress')));
    await settle(t, 6);
  }),
  _Shot('movies-list', Section.movies, (t, _) async {
    await t.tap(find.byKey(const ValueKey('layout-list')));
    await settle(t, 6);
  }),
  _Shot('movies-menu', Section.movies, (t, _) async {
    await t.tap(
      find
          .descendant(
            of: find.byType(PosterCard).at(1),
            matching: find.byType(KFocusable),
          )
          .first,
      buttons: kSecondaryMouseButton,
    );
    await settle(t, 6);
  }),
  _Shot('movie-detail', Section.movies, (t, _) => _tapText(t, 'Sintel')),
  // UI-009: the sections below the hero of the Detail screen.
  _Shot(
    'movie-detail-sections',
    Section.movies,
    (t, _) async {
      await _tapText(t, 'Harbor Lights');
      await t.scrollUntilVisible(
        find.byKey(const ValueKey('detail-collection')),
        300,
        scrollable: find
            .descendant(
              of: find.byType(MovieDetailScreen),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await settle(t, 4);
    },
    false,
    false,
  ),
  _Shot('shows', Section.shows),
  _Shot('show-detail', Section.shows, (t, _) => _tapText(t, 'Caminandes')),
  // UI-010: AniDB episode order and Hide Spoilers on an anime-like show.
  _Shot('show-detail-anidb', Section.shows, (t, s) async {
    await s.setHideSpoilers(true);
    await _tapText(t, 'The Archive');
    // DSN-038: the order is an entry of the page's «•••» menu.
    // Clear of the bar over the top of the page (DSN-053).
    await Scrollable.ensureVisible(
      t.element(find.byKey(const ValueKey('detail-more'))),
      alignment: .5,
    );
    await settle(t, 4);
    await t.tap(find.byKey(const ValueKey('detail-more')));
    await settle(t, 6);
    await t.tap(find.byKey(const ValueKey('show-order')));
    await settle(t, 6);
    await t.tap(find.byKey(const ValueKey('show-order-anidb')));
    await settle(t, 6);
    await t.tap(find.byKey(const ValueKey('show-season-2')));
    await settle(t, 6);
  }),
  _Shot('music', Section.music, (t, s) async {
    await _tapText(t, 'Nocturne Avenue');
    await _tapText(t, 'Play');
    s.music.pause();
    s.music.seek(const Duration(seconds: 74));
    await t.tap(find.byTooltip('Back').first);
    await settle(t, 10);
  }),
  _Shot('album', Section.music, (t, s) async {
    await _tapText(t, 'Analog Dawn');
    await _tapText(t, 'Play');
    s.music.pause();
    s.music.seek(const Duration(seconds: 41));
    await settle(t, 3);
  }),
  // MUS-004: the music Library, an artist page.
  _Shot('music-library', Section.music, (t, _) async {
    await t.tap(find.byKey(const ValueKey('music-section-albums')));
    await settle(t, 6);
  }),
  _Shot('music-artist', Section.music, (t, _) async {
    await t.tap(find.byKey(const ValueKey('music-section-albums')));
    await settle(t, 6);
    await t.tap(find.byKey(const ValueKey('music-section-artists')));
    await settle(t, 6);
    await _tapText(t, 'Velvet Static');
  }),
  _Shot('search', Section.search, (t, _) async {
    await t.enterText(find.byType(TextField), 'the');
    await settle(t, 6);
  }),
  _Shot('search-history', Section.search, (t, _) async {
    for (final q in ['Moonlit Bureau', 'velvet', 'orbit']) {
      await t.enterText(find.byType(TextField), q);
      await t.testTextInput.receiveAction(TextInputAction.search);
      await settle(t, 2);
    }
    await t.tap(find.byTooltip('Clear'));
    await settle(t, 4);
  }),
  const _Shot('settings', Section.settings),
  _Shot('add-source', Section.settings, (t, _) async {
    await openSettingsGroup(t, 'library');
    await _tapText(t, 'Add source');
    // DSN-054: the place first, then what stands there.
    await t.tap(find.byKey(const ValueKey('source-place-network')));
    await settle(t, 6);
    await t.tap(find.byKey(const ValueKey('source-kind-smb')));
    await settle(t, 6);
    // UI-028: server first, then sign in, then pick the folder.
    await t.enterText(find.byKey(const ValueKey('smb-server')), 'nas.local');
    await t.tap(find.byKey(const ValueKey('smb-next')));
    await settle(t, 4);
    await t.enterText(find.byKey(const ValueKey('smb-user')), 'viewer');
    await settle(t, 4);
  }),
  _Shot('about', Section.settings, _openAbout),
  // UI-016: the lower Settings sections and About's licences.
  _Shot('settings-storage', Section.settings, (t, _) async {
    await openSettingsGroup(t, 'about');
    await openAdvancedSettings(t);
    await t.ensureVisible(find.text('Storage'));
    await settle(t, 4);
  }),
  _Shot('about-licences', Section.settings, (t, _) async {
    await _openAbout(t);
    // DSN-054: on a page of their own.
    final licences = find.byKey(const ValueKey('about-licences'));
    await t.ensureVisible(licences);
    await settle(t, 4);
    await t.tap(licences);
    await settle(t, 8);
    await t.ensureVisible(find.text('Libraries under the LGPL'));
    await settle(t, 4);
  }),
  _Shot(
    'file-browser',
    Section.settings,
    _fileBrowser([
      'Shows',
      'Shows/Moonlit Bureau',
      'Shows/Moonlit Bureau/Season 01',
    ]),
  ),
  _Shot('devices', Section.settings, (t, _) async {
    await _openDevices(t);
    // DSN-054: one button, then the ways in its window.
    await t.tap(find.byKey(const ValueKey('devices-add')));
    await settle(t, 8);
    await t.tap(find.byKey(const ValueKey('devices-show-code')));
    await settle(t, 8);
  }),
  const _Shot('onboarding', Section.home, null, true),
  _Shot('onboarding-sources', Section.home, _onboarding(1), true),
  _Shot('onboarding-done', Section.home, _onboarding(2), true),
  ..._twitchShots,
];

final _tvShots = <_Shot>[
  _Shot('home', Section.home, (t, _) async {
    await pressKey(t, LogicalKeyboardKey.arrowDown);
    await pressKey(t, LogicalKeyboardKey.arrowRight);
    await settle(t, 8);
  }),
  _Shot('movies', Section.movies, (t, _) async {
    await pressKey(t, LogicalKeyboardKey.arrowDown, times: 2);
    await pressKey(t, LogicalKeyboardKey.arrowRight, times: 2);
  }),
  _Shot('movie-detail', Section.movies, (t, _) => _tapText(t, 'Spring')),
  _Shot('show-detail', Section.shows, (t, _) async {
    await _tapText(t, 'The Archive');
  }),
  _Shot('music', Section.music, (t, _) async {
    await pressKey(t, LogicalKeyboardKey.arrowDown, times: 2);
  }),
  _Shot('search', Section.search, (t, _) async {
    await t.enterText(find.byType(TextField), 'o');
    await settle(t, 6);
  }),
  const _Shot('settings', Section.settings),
  _Shot('file-browser', Section.settings, _fileBrowser(['Movies'])),
  const _Shot('onboarding', Section.home, null, true),
  _Shot('onboarding-sources', Section.home, _onboarding(1), true),
  ..._twitchShots,
];

final _phoneShots = <_Shot>[
  const _Shot('home', Section.home),
  const _Shot('movies', Section.movies),
  _Shot('movies-menu', Section.movies, (t, _) async {
    await t.longPress(
      find
          .descendant(
            of: find.byType(PosterCard).at(1),
            matching: find.byType(KFocusable),
          )
          .first,
    );
    await settle(t, 6);
  }),
  _Shot('movie-detail', Section.movies, (t, _) => _tapText(t, 'Spring')),
  _Shot('show-detail', Section.shows, (t, s) async {
    await s.setHideSpoilers(true);
    await _tapText(t, 'Moonlit Bureau');
    await t.drag(
      find
          .descendant(
            of: find.byType(ShowDetailScreen),
            matching: find.byType(CustomScrollView),
          )
          .first,
      const Offset(0, -500),
    );
    await settle(t, 6);
  }),
  const _Shot('music', Section.music),
  _Shot('album', Section.music, (t, _) => _tapText(t, 'Nocturne Avenue')),
  _Shot('devices', Section.settings, (t, _) async {
    await _openDevices(t);
  }),
  const _Shot('settings', Section.settings),
  _Shot('file-browser', Section.settings, _fileBrowser(['Home Videos'])),
  _Shot('about', Section.settings, _openAbout),
  const _Shot('onboarding', Section.home, null, true),
  _Shot('onboarding-sources', Section.home, _onboarding(1), true),
  ..._twitchShots,
];

void main() {
  setUpAll(loadAppFonts);

  void group0(
    String prefix,
    FormFactor ff,
    Size size,
    double dpr,
    List<_Shot> shots,
  ) {
    for (final shot in shots) {
      testWidgets('$prefix-${shot.name}', (tester) async {
        setSurface(tester, size, dpr: dpr);
        final services = await demoServices(
          empty: shot.empty,
          // DOC-015: the open films with real posters.
          library: shot.empty || !shot.openFilms
              ? null
              : FakeLibrary.demo(scanStepDelay: Duration.zero, openFilms: true),
          discovery: shot.empty ? demoDiscovery : const NoSourceDiscovery(),
        );
        await tester.pumpWidget(
          testApp(services, formFactor: ff, section: shot.section),
        );
        await settle(tester, 10);
        await shot.setup?.call(tester, services);
        await settle(tester, 8);
        await capture(tester, '$prefix-${shot.name}');
        services.music.pause();
        await tester.pumpWidget(const SizedBox());
        await settle(tester, 2);
      });
    }
  }

  group0(
    'desktop',
    FormFactor.desktop,
    const Size(1280, 800),
    1,
    _desktopShots,
  );
  group0('tv', FormFactor.tv, const Size(960, 540), 2, _tvShots);
  group0('phone', FormFactor.phone, const Size(390, 844), 2, _phoneShots);
}
