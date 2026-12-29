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
import 'package:kinolune/shell/app_shell.dart';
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
}
