// SPDX-License-Identifier: MPL-2.0
//
// DSN-067: the page of a film on a TV. A round button in the focus says in a
// word what it does; without the focus it is a sign. With
// KINOLUNE_SCREENSHOTS_DIR set the frames go there.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/detail_actions.dart';
import 'package:kinolune/screens/detail_sections.dart';
import 'package:kinolune/screens/movie_detail_screen.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/tv_mode/title/tv_raise.dart';
import 'package:kinolune/tv_mode/tv_mode.dart';
import 'package:kinolune/widgets/hero_art.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart' hide pressKey;

void main() {
  setUpAll(loadAppFonts);

  testWidgets('a round button opens into a capsule with its word', (t) async {
    setSurface(t, const Size(960, 540), dpr: 2);
    final s = await demoServices();
    await s.setLocale(const Locale('ru'));
    final film = (await s.library.movies().first).firstWhere(
      (m) => m.title == 'The Quiet Orbit',
    );
    await t.pumpWidget(
      testApp(s, formFactor: FormFactor.tv, section: Section.movies),
    );
    await settle(t);
    Navigator.of(t.element(find.byType(AppShell)), rootNavigator: true)
        .push(
          MaterialPageRoute<void>(
            builder: (_) => MovieDetailScreen(item: film),
          ),
        )
        .ignore();
    await settle(t, 20);
    final word = find.byKey(const ValueKey('detail-round-word'));
    expect(word, findsNothing, reason: 'the focus is on the main button');
    final row = t.getRect(find.byKey(const ValueKey('detail-actions')));

    // The facts are words, not capsules.
    final facts = find.byKey(const ValueKey('detail-meta'));
    expect(
      find.descendant(of: facts, matching: find.byType(TechBadge)),
      findsNothing,
    );
    final line = t.widget<Text>(
      find.descendant(of: facts, matching: find.byType(Text)),
    );
    expect(line.data, allOf(startsWith('2024 · '), contains('4K')));
    expect(line.data, endsWith('★\u00a0TMDB\u00a08,5'));

    final said = <String>[];
    for (var i = 0; i < 8; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await settle(t, 6);
      if (word.evaluate().isEmpty) continue;
      expect(word, findsOneWidget, reason: 'one at a time');
      final text = t.widget<Text>(word).data!;
      if (said.isEmpty || said.last != text) said.add(text);
      final button = t.getRect(
        find.ancestor(of: word, matching: find.byType(DetailRoundButton)),
      );
      expect(button.width, greaterThan(button.height * 1.5));
      expect(button.right, lessThan(960));
      // One line, whatever has opened.
      expect(
        t.getRect(find.byKey(const ValueKey('detail-actions'))).height,
        closeTo(row.height, 1),
      );
      expect(row.height, lessThan(60));
      if (said.length == 1) await capture(t, 'dsn-067-word');
    }
    expect(said, containsAll(['Трейлер', 'В избранное', 'Ещё действия']));
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('the picture is raised from «…», stays so and comes back', (
    t,
  ) async {
    setSurface(t, const Size(960, 540), dpr: 2);
    final prefs = MemoryPreferences();
    final s = await demoServices(preferences: prefs);
    final film = (await s.library.movies().first).firstWhere(
      (m) => m.title == 'The Quiet Orbit',
    );
    await t.pumpWidget(
      testApp(s, formFactor: FormFactor.tv, section: Section.movies),
    );
    await settle(t);
    Navigator.of(t.element(find.byType(AppShell)), rootNavigator: true)
        .push(
          MaterialPageRoute<void>(
            builder: (_) => MovieDetailScreen(item: film),
          ),
        )
        .ignore();
    await settle(t, 20);
    final art = find.descendant(
      of: find.byType(MovieDetailScreen),
      matching: find.byType(HeroArt),
    );
    final drawn = t.element(art.first);
    final top = t.getTopLeft(art.first).dy;
    Future<void> pick(String key) async {
      await t.tap(find.byKey(detailMoreKey));
      await settle(t, 8);
      await t.ensureVisible(find.byKey(ValueKey(key)));
      await t.tap(find.byKey(ValueKey(key)));
      await settle(t, 20);
    }

    await t.tap(find.byKey(detailMoreKey));
    await settle(t, 8);
    expect(find.byKey(const ValueKey('detail-lower-picture')), findsNothing);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(t, 8);

    for (final (i, share) in tvRaiseSteps.skip(1).indexed) {
      await pick('detail-raise-picture');
      expect(s.tvMode.raised.value, {film.id: i + 1});
      expect(t.getTopLeft(art.first).dy, closeTo(top - share * 540, 1));
    }
    expect(drawn.mounted, isTrue, reason: 'the picture is the same one');
    await capture(t, 'dsn-067-raised');

    // As high after a restart.
    final again = TvMode(preferences: prefs, supported: false);
    await again.load();
    expect(again.raised.value, {film.id: TvMode.highest});
    again.dispose();

    // No higher than that: only back.
    await t.tap(find.byKey(detailMoreKey));
    await settle(t, 8);
    expect(find.byKey(const ValueKey('detail-raise-picture')), findsNothing);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(t, 8);
    await pick('detail-lower-picture');
    expect(t.getTopLeft(art.first).dy, closeTo(top, 1));
    expect(await prefs.read(Preferences.tvRaisedPictures), isNull);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });
}
