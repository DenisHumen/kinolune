// SPDX-License-Identifier: MPL-2.0
//
// Large text (QA-009): the key screens with the system text size at 200 %
// (WCAG 1.4.4, Android «Font size» at the maximum, iOS Larger Text) in
// Russian — the longest of the interface languages — and in English, on a
// phone, a tablet and the desktop; Android TV at its largest font size
// (130 %). A RenderFlex overflow or any other
// framework error fails the test. With KINOLUNE_SCREENSHOTS_DIR set the
// frames are written as PNGs too.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/discovery.dart' show NoSourceDiscovery;
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart' show NowPlayingBar;

import 'support/test_app.dart';

typedef _Step = Future<void> Function(WidgetTester t, AppLocalizations l);

Future<void> _tap(WidgetTester t, Finder f) async {
  await t.ensureVisible(f.first);
  await settle(t, 4);
  await t.tap(f.first);
  await settle(t, 10);
}

/// The key screens and how to reach them from a section.
final _screens = <String, (Section, _Step?)>{
  'home': (Section.home, null),
  'movies': (Section.movies, null),
  'movie-detail': (
    Section.movies,
    (t, _) => _tap(t, find.text('The Quiet Orbit')),
  ),
  'shows': (Section.shows, null),
  'show-detail': (
    Section.shows,
    (t, _) => _tap(t, find.text('Moonlit Bureau')),
  ),
  'player': (
    Section.movies,
    (t, _) async {
      await _tap(t, find.text('The Quiet Orbit'));
      await _tap(t, find.byIcon(Icons.play_arrow_rounded));
    },
  ),
  'music': (Section.music, null),
  'album': (Section.music, (t, _) => _tap(t, find.text('Nocturne Avenue'))),
  'music-player': (
    Section.music,
    (t, l) async {
      await _tap(t, find.text('Nocturne Avenue'));
      await _tap(t, find.text(l.musicPlay));
      await _tap(
        t,
        find.descendant(
          of: find.byType(NowPlayingBar),
          matching: find.byKey(const ValueKey('bar-title')),
        ),
      );
    },
  ),
  'search': (
    Section.search,
    (t, _) async {
      await t.enterText(find.byType(TextField), 'o');
      await settle(t, 6);
    },
  ),
  'settings': (Section.settings, null),
  'add-source': (
    Section.settings,
    (t, l) => _tap(t, find.text(l.addSourceTitle)),
  ),
  'sources': (Section.settings, (t, l) => _tap(t, find.text(l.sourcesManage))),
  'about': (
    Section.settings,
    (t, l) => _tap(t, find.text(l.settingsAboutApp('Kinolune'))),
  ),
  'twitch': (Section.twitch, null),
  'twitch-channel': (
    Section.twitch,
    (t, _) => _tap(t, find.byKey(const ValueKey('twitch-favorite-pixelheron'))),
  ),
};

/// Surface, window, pixel ratio and the largest system text size there.
const _surfaces = <String, (FormFactor, Size, double, double)>{
  'phone': (FormFactor.phone, Size(390, 844), 2, 2),
  'tablet': (FormFactor.phone, Size(820, 1180), 2, 2),
  'desktop': (FormFactor.desktop, Size(1280, 800), 1, 2),
  'tv': (FormFactor.tv, Size(960, 540), 2, 1.3),
};

Future<AppServices> _services(
  Locale locale,
  Section section, {
  bool empty = false,
}) async {
  final s = section == Section.twitch
      ? await twitchServices()
      : await demoServices(
          empty: empty,
          discovery: empty ? demoDiscovery : const NoSourceDiscovery(),
        );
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

void main() {
  setUpAll(loadAppFonts);

  for (final locale in const [Locale('ru'), Locale('en')]) {
    final tag = localeTag(locale);
    final l = lookupAppLocalizations(locale);
    for (final MapEntry(key: surface, value: (ff, size, dpr, scale))
        in _surfaces.entries) {
      group('${(scale * 100).round()}% $tag $surface', () {
        for (final MapEntry(key: name, value: (section, step))
            in _screens.entries) {
          testWidgets(name, (t) async {
            setSurface(t, size, dpr: dpr);
            t.platformDispatcher.textScaleFactorTestValue = scale;
            addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
            final services = await _services(locale, section);
            await _expectNoErrors(t, () async {
              await t.pumpWidget(
                testApp(services, formFactor: ff, section: section),
              );
              await settle(t, 10);
              // The system text size reaches the app's widgets.
              expect(
                MediaQuery.textScalerOf(t.element(find.byType(Scaffold).first))
                    .scale(10),
                10 * scale,
              );
              await step?.call(t, l);
              await settle(t, 6);
              await capture(t, 'text200-$tag-$surface-$name');
            });
            services.music.pause();
            await t.pumpWidget(const SizedBox());
            await settle(t, 2);
          });
        }

        testWidgets('onboarding', (t) async {
          setSurface(t, size, dpr: dpr);
          t.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
          final services = await _services(locale, Section.home, empty: true);
          await _expectNoErrors(t, () async {
            await t.pumpWidget(testApp(services, formFactor: ff));
            await settle(t, 10);
            await capture(t, 'text200-$tag-$surface-onboarding');
            for (var i = 0; i < 2; i++) {
              final next = find.byKey(const ValueKey('onboarding-next'));
              await t.ensureVisible(next);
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
}
