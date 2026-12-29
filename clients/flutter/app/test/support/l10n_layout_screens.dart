// SPDX-License-Identifier: MPL-2.0
//
// Russian, Ukrainian (UI-052) and pseudo-locale (en-XA, ~40 % longer) layouts
// of the main screens on desktop, phone and TV (UI-020). A RenderFlex overflow or any other
// framework error fails the test. With KINOLUNE_SCREENSHOTS_DIR set the
// frames are also written as PNGs (see test/tool/screenshots_test.dart).
//
// The checks live here; l10n_layout_<locale>_test.dart run one locale each,
// so the test runner spreads the ~460 checks over several workers instead of
// one isolate. Language choice and fallback: l10n_language_test.dart.

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/movie_detail_screen.dart';
import 'package:kinolune/screens/music/music_pages.dart'
    show AlbumScreen, ArtistScreen;
import 'package:kinolune/screens/onboarding_screen.dart';
import 'package:kinolune/screens/show_detail_screen.dart';
import 'package:kinolune/screens/twitch/twitch_channel_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/discovery.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart' show PlayerScreen;

import 'test_app.dart';

typedef _Step = Future<void> Function(WidgetTester t, AppLocalizations l);

Future<void> _tap(WidgetTester t, String text) async {
  // A title further down a phone grid is built but off screen: bring it in
  // first, or the tap lands outside the view and opens nothing.
  await showClear(t, find.text(text).first);
  await settle(t, 4);
  await t.tap(find.text(text).first);
  await settle(t, 10);
}

/// Settings → Manage sources → Browse files of the demo source (UI-006).
Future<void> _openFileBrowser(WidgetTester t, AppLocalizations l) async {
  await openSettingsGroup(t, 'library');
  await showClear(t, find.text(l.sourcesManage));
  await settle(t, 4);
  await _tap(t, l.sourcesManage);
  final browse = find.byKey(const ValueKey('source-browse-src-demo'));
  await showClear(t, browse);
  await settle(t, 4);
  await t.tap(browse);
  await settle(t, 10);
}

/// DSN-046: on a phone the view and the sorting are in a sheet.
Future<bool> _openOptions(WidgetTester t) async {
  final button = find.byKey(const ValueKey('library-options'));
  if (button.evaluate().isEmpty) return false;
  await t.tap(button);
  await settle(t, 8);
  return true;
}

/// DSN-066: on a TV the order and the filters are in one sheet.
Future<bool> _openTvSheet(WidgetTester t) async {
  final button = find.byKey(const ValueKey('tv-library-choice'));
  if (button.evaluate().isEmpty) return false;
  await t.tap(button);
  await settle(t, 8);
  expect(find.byKey(const ValueKey('tv-sheet')), findsOneWidget);
  return true;
}

/// Taps the control with [key], scrolled into sight first: a tap beside the
/// screen is only a warning, and the page behind it would never be checked.
Future<void> _tapKey(WidgetTester t, String key) async {
  final f = find.byKey(ValueKey(key));
  await bringIntoView(t, f);
  await settle(t, 3);
  await t.tap(f);
  await settle(t, 10);
}

/// The flow has reached the page it is about.
void _on(Type page) => expect(find.byType(page), findsOneWidget);

final _flows = <String, (Section, _Step?)>{
  'home': (Section.home, null),
  'movies': (Section.movies, null),
  // UI-008: list mode, the sort menu and the context menu of a poster.
  'movies-list': (
    Section.movies,
    (t, _) async {
      // A TV has the wall of posters only.
      if (await _openTvSheet(t)) return;
      await _openOptions(t);
      await t.tap(find.byKey(const ValueKey('layout-list')));
      await settle(t, 6);
    },
  ),
  'movies-sort': (
    Section.movies,
    (t, _) async {
      if (await _openTvSheet(t)) return;
      if (await _openOptions(t)) return;
      await t.tap(find.byKey(const ValueKey('sort-button')));
      await settle(t, 6);
    },
  ),
  'movies-menu': (
    Section.movies,
    (t, _) async {
      await t.tap(
        find
            .descendant(
              of: find.byType(PosterCard).first,
              matching: find.byType(KFocusable),
            )
            .first,
        buttons: kSecondaryMouseButton,
      );
      await settle(t, 6);
    },
  ),
  'movie-detail': (
    Section.movies,
    (t, _) async {
      await _tap(t, 'The Quiet Orbit');
      _on(MovieDetailScreen);
    },
  ),
  // UI-009: cast, extras, collection and technical info below the hero.
  'movie-detail-sections': (
    Section.movies,
    (t, _) async {
      await _tap(t, 'Harbor Lights');
      await t.scrollUntilVisible(
        find.byKey(const ValueKey('detail-tech')),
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
  ),
  'shows': (Section.shows, null),
  'show-detail': (
    Section.shows,
    (t, _) async {
      await _tap(t, 'Moonlit Bureau');
      _on(ShowDetailScreen);
    },
  ),
  // UI-010: the episode order menu and the AniDB order of a show.
  'show-detail-order': (
    Section.shows,
    (t, _) async {
      await _tap(t, 'The Archive');
      // DSN-038: the order is an entry of the page's «•••» menu.
      await bringIntoView(t, find.byKey(const ValueKey('detail-more')));
      await settle(t, 4);
      await t.tap(find.byKey(const ValueKey('detail-more')));
      await settle(t, 6);
      await t.tap(find.byKey(const ValueKey('show-order')));
      await settle(t, 6);
    },
  ),
  'show-detail-anidb': (
    Section.shows,
    (t, _) async {
      await _tap(t, 'The Archive');
      // DSN-038: the order is an entry of the page's «•••» menu.
      await bringIntoView(t, find.byKey(const ValueKey('detail-more')));
      await settle(t, 4);
      await t.tap(find.byKey(const ValueKey('detail-more')));
      await settle(t, 6);
      await t.tap(find.byKey(const ValueKey('show-order')));
      await settle(t, 6);
      await t.tap(find.byKey(const ValueKey('show-order-anidb')));
      await settle(t, 6);
    },
  ),
  'music': (Section.music, null),
  'album': (
    Section.music,
    (t, _) async {
      await _tap(t, 'Nocturne Avenue');
      _on(AlbumScreen);
    },
  ),
  // MUS-004: the Library with the chips, a track list and an artist page.
  'music-library': (
    Section.music,
    (t, _) async {
      await _tapKey(t, 'music-section-albums');
      await _tapKey(t, 'music-filters');
      await _tapKey(t, 'music-chip-hiRes');
    },
  ),
  'music-tracks': (
    Section.music,
    (t, _) async {
      await _tapKey(t, 'music-section-albums');
      await _tapKey(t, 'music-section-tracks');
    },
  ),
  'music-artist': (
    Section.music,
    (t, _) async {
      await _tapKey(t, 'music-section-albums');
      await _tapKey(t, 'music-section-artists');
      await _tap(t, 'Mara Quill');
      _on(ArtistScreen);
    },
  ),
  'search': (
    Section.search,
    (t, _) async {
      await t.enterText(find.byType(TextField), 'o');
      await settle(t, 6);
    },
  ),
  // UI-011: grouped results with episodes, and the search history.
  'search-groups': (
    Section.search,
    (t, _) async {
      await t.enterText(find.byType(TextField), 'lunar');
      await settle(t, 6);
    },
  ),
  'search-history': (
    Section.search,
    (t, l) async {
      await t.enterText(find.byType(TextField), 'Moonlit Bureau');
      await t.testTextInput.receiveAction(TextInputAction.search);
      await settle(t, 4);
      await t.tap(find.byTooltip(l.commonClear));
      await settle(t, 4);
    },
  ),
  // UI-023: the player's OSD in the app language, without overflow.
  'player': (
    Section.movies,
    (t, _) async {
      await _tap(t, 'The Quiet Orbit');
      await t.tap(find.byIcon(Icons.play_arrow_rounded).first);
      await settle(t, 10);
      _on(PlayerScreen);
    },
  ),
  // TWI-013: the Streams section (fake Helix, made-up channels).
  'twitch': (Section.twitch, null),
  'twitch-channels': (
    Section.twitch,
    (t, _) async {
      await _tapKey(t, 'twitch-tab-channels');
    },
  ),
  'twitch-channel': (
    Section.twitch,
    (t, _) async {
      await _tapKey(t, 'twitch-favorite-pixelheron');
      _on(TwitchChannelScreen);
    },
  ),
  // TWI-034: Browse and a category page.
  'twitch-browse': (
    Section.twitch,
    (t, _) async {
      await _tapKey(t, 'twitch-tab-browse');
    },
  ),
  'twitch-category': (
    Section.twitch,
    (t, _) async {
      await _tapKey(t, 'twitch-tab-browse');
      await _tapKey(t, 'twitch-top-category-501');
      _on(TwitchCategoryScreen);
    },
  ),
  'twitch-search': (
    Section.twitch,
    (t, _) async {
      // The tab pills scroll sideways: longer labels push it off a phone.
      await bringIntoView(t, find.byKey(const ValueKey('twitch-tab-search')));
      await settle(t, 2);
      await _tapKey(t, 'twitch-tab-search');
      await t.enterText(
        find.byKey(const ValueKey('twitch-search-field')),
        'nova',
      );
      await settle(t, 6);
    },
  ),
  'settings': (Section.settings, null),
  'add-source': (
    Section.settings,
    (t, l) async {
      await openSettingsGroup(t, 'library');
      await _tap(t, l.addSourceTitle);
    },
  ),
  // UI-005: the SMB form and the Sources screen.
  'add-source-smb': (
    Section.settings,
    (t, l) async {
      await openSettingsGroup(t, 'library');
      await _tap(t, l.addSourceTitle);
      await pickSourceKind(t, SourceType.smb);
    },
  ),
  'sources': (
    Section.settings,
    (t, l) async {
      await openSettingsGroup(t, 'library');
      await showClear(t, find.text(l.sourcesManage));
      await settle(t, 4);
      await _tap(t, l.sourcesManage);
    },
  ),
  // UI-006: the file browser of the demo source, in a season folder
  // (breadcrumbs, recognized titles) and with file names shown.
  'file-browser': (
    Section.settings,
    (t, l) async {
      await _openFileBrowser(t, l);
      for (final dir in [
        'Shows',
        'Shows/Moonlit Bureau',
        'Shows/Moonlit Bureau/Season 01',
      ]) {
        await t.tap(find.byKey(ValueKey('browser-entry-$dir')));
        await settle(t, 6);
      }
    },
  ),
  'file-browser-names': (
    Section.settings,
    (t, l) async {
      await _openFileBrowser(t, l);
      await t.tap(find.byKey(const ValueKey('browser-entry-Home Videos')));
      await settle(t, 6);
      await t.tap(find.byKey(const ValueKey('browser-sort')));
      await settle(t, 6);
      await t.tap(find.byKey(const ValueKey('browser-file-names')));
      await settle(t, 6);
    },
  ),
  // UI-019: Settings → Devices with an open invitation (QR and code).
  'devices': (
    Section.settings,
    (t, l) async {
      await openSettingsGroup(t, 'devices');
      await showClear(t, find.text(l.devicesTitle).last);
      await settle(t, 4);
      await t.tap(find.text(l.devicesTitle).last);
      await settle(t, 10);
      // DSN-054: one button, its window asks which way.
      await _tap(t, l.devicesAddTitle);
      await _tap(t, l.devicesShowCode);
    },
  ),
  // PLAY-007: Settings → Subtitle style with a look of its own chosen, so
  // every row below the ready looks is there (DSN-054).
  'subtitles': (
    Section.settings,
    (t, l) async {
      await openSettingsGroup(t, 'playback');
      await showClear(t, find.text(l.subtitlesStyleTitle).last);
      await settle(t, 4);
      await t.tap(find.text(l.subtitlesStyleTitle).last);
      await settle(t, 10);
      final look = find.byKey(const ValueKey('subtitles-look-1'));
      await showClear(t, look);
      await settle(t, 4);
      await t.tap(look);
      await settle(t, 6);
    },
  ),
  'about': (
    Section.settings,
    (t, l) async {
      await openSettingsGroup(t, 'about');
      await showClear(t, find.text(l.settingsAboutApp('Kinolune')));
      await settle(t, 4);
      await _tap(t, l.settingsAboutApp('Kinolune'));
    },
  ),
  // UI-016: the lower Settings sections (Storage, Privacy) and the
  // licences page of About with the LGPL libraries (DSN-054).
  'settings-storage': (
    Section.settings,
    (t, l) async {
      await openSettingsGroup(t, 'about');
      await openAdvancedSettings(t);
      await showClear(t, find.text(l.settingsStorageTitle));
      await settle(t, 4);
    },
  ),
  'about-licences': (
    Section.settings,
    (t, l) async {
      await openSettingsGroup(t, 'about');
      await showClear(t, find.text(l.settingsAboutApp('Kinolune')));
      await settle(t, 4);
      await _tap(t, l.settingsAboutApp('Kinolune'));
      final row = find.byKey(const ValueKey('about-licences'));
      await showClear(t, row);
      await settle(t, 4);
      await t.tap(row);
      await settle(t, 10);
      expect(find.text(l.aboutNativeTitle), findsOneWidget);
    },
  ),
};

const _surfaces = <String, (FormFactor, Size, double)>{
  'desktop': (FormFactor.desktop, Size(1280, 800), 1),
  'phone': (FormFactor.phone, Size(390, 844), 2),
  'tablet': (FormFactor.phone, Size(820, 1180), 2), // rail (UI-002)
  'tv': (FormFactor.tv, Size(960, 540), 2),
};

Future<AppServices> _services(
  Locale locale, {
  bool empty = false,
  bool twitch = false,
}) async {
  final s = twitch
      ? await twitchServices()
      : await demoServices(
          empty: empty,
          discovery: empty ? demoDiscovery : const NoSourceDiscovery(),
        );
  await s.setLocale(locale);
  return s;
}

/// The locales of the layout checks, one test file each.
const l10nLayoutLocales = [Locale('ru'), Locale('uk'), kPseudoLocale];

/// Services of the demo library in [locale].
Future<AppServices> l10nServices(Locale locale) => _services(locale);

/// Registers the layout checks of [locale] on every surface.
void l10nLayoutTests(Locale locale) {
  final tag = localeTag(locale);
  final l = lookupAppLocalizations(locale);
  for (final MapEntry(key: surface, value: (ff, size, dpr))
      in _surfaces.entries) {
    for (final MapEntry(key: name, value: (section, step)) in _flows.entries) {
      testWidgets('$tag $surface $name', (tester) async {
        setSurface(tester, size, dpr: dpr);
        final services = await _services(
          locale,
          twitch: section == Section.twitch,
        );
        await tester.pumpWidget(
          testApp(services, formFactor: ff, section: section),
        );
        await settle(tester, 10);
        await step?.call(tester, l);
        await settle(tester, 6);
        await capture(tester, '$tag-$surface-$name');
        services.music.pause();
        await tester.pumpWidget(const SizedBox());
        await settle(tester, 2);
      });
    }
    testWidgets('$tag $surface onboarding', (tester) async {
      setSurface(tester, size, dpr: dpr);
      final services = await _services(locale, empty: true);
      await tester.pumpWidget(testApp(services, formFactor: ff));
      await settle(tester, 10);
      expect(find.text(l.onboardingStart), findsOneWidget);
      await capture(tester, '$tag-$surface-onboarding');
      // UI-042: every step of the setup.
      for (final step in ['sources', 'done']) {
        await tester.tap(find.byKey(const ValueKey('onboarding-next')));
        await settle(tester, 6);
        expect(
          find.text(
            l.onboardingStep(
              OnboardingStep.values.byName(step).index + 1,
              OnboardingStep.values.length,
            ),
          ),
          findsOneWidget,
        );
        await capture(tester, '$tag-$surface-onboarding-$step');
      }
    });
  }
}
