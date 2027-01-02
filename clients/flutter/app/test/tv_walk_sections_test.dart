// SPDX-License-Identifier: MPL-2.0
//
// BUG-831: every section of the TV mode and the pages behind them, walked
// with the arrows: no lost focus, nothing off the screen, nothing in sight
// that cannot be reached. The settings, forms, dialogs and the pages of a
// film and a show are in tv_focus_screens_test.dart.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_personal_media.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/downloads_screen.dart';
import 'package:kinolune/screens/file_browser_screen.dart';
import 'package:kinolune/screens/search_start.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';
import 'support/tv_walk.dart';

void main() {
  setUpAll(loadAppFonts);

  Future<AppServices> open(WidgetTester t, Section section) async {
    setSurface(t, tvWalkSize, dpr: 2);
    final s = await demoServices(personal: FakePersonalMedia.demo());
    await s.setLocale(const Locale('en'));
    await s.setShowTwitch(true);
    await t.pumpWidget(testApp(s, formFactor: FormFactor.tv, section: section));
    await settle(t, 12);
    // From the menu into the page.
    for (var i = 0; i < 2; i++) {
      final on = FocusManager.instance.primaryFocus;
      if (on != null && !(on.debugLabel?.startsWith('menu-') ?? false)) break;
      await pressKey(t, LogicalKeyboardKey.arrowDown);
      await settle(t, 4);
    }
    return s;
  }

  Future<void> done(WidgetTester t, AppServices s) async {
    s.music.pause();
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  }

  for (final section in [
    Section.home,
    Section.movies,
    Section.shows,
    Section.twitch,
    Section.music,
    Section.audiobooks,
    Section.personal,
    Section.search,
  ]) {
    testWidgets('the section ${section.name}', (t) async {
      final s = await open(t, section);
      await expectNoTraps(
        t,
        section.name,
        menu: 'menu-${section.name}',
        most: 70,
      );
      await done(t, s);
    });
  }

  final pages = <(String, Future<Widget> Function(AppServices))>[
    ('a person', (_) async => const PersonScreen(name: 'Yui Hoshino')),
    ('downloads', (_) async => const DownloadsScreen()),
    ('files', (s) async => FileBrowserScreen(source: s.managedSources.first)),
  ];
  for (final (name, page) in pages) {
    testWidgets('the page: $name', (t) async {
      final s = await open(t, Section.movies);
      final shell = t.state<AppShellState>(find.byType(AppShell));
      final widget = await page(s);
      shell
          .navigatorOf(shell.section)!
          .push(MaterialPageRoute<void>(builder: (_) => widget))
          .ignore();
      await settle(t, 14);
      await expectNoTraps(t, name, menu: 'menu-movies', most: 70);
      expect(
        await backLeaves(t, topRoute(), gamepad: false),
        isTrue,
        reason: 'Back stays on $name',
      );
      await done(t, s);
    });
  }
}
