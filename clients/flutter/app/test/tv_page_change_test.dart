// SPDX-License-Identifier: MPL-2.0
//
// DSN-061: on a TV the old page goes out before the new one comes up: in no
// frame do two pages of words show through each other. The picture Home had
// stays where it is on the way into the film and back.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/shell/film_route.dart';
import 'package:kinolune/theme/page_change.dart';
import 'package:kinolune/widgets/hero_art.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart' hide pressKey;

const _frame = Duration(milliseconds: 16);

Future<void> _press(WidgetTester t, LogicalKeyboardKey key) async {
  await t.sendKeyEvent(key);
  await settle(t, 8);
}

/// How much of the page over the others there is: its room, its words.
(double room, double words) _top(WidgetTester t) {
  final page = find.byType(KPageChange).last;
  double of(Finder f) => t.widget<FadeTransition>(f).opacity.value;
  final room = of(
    find
        .descendant(
          of: page,
          matching: find.byKey(const ValueKey('page-transition')),
        )
        .first,
  );
  final parts = find.descendant(of: page, matching: find.byType(FilmWords));
  final words = parts.evaluate().isEmpty
      ? t
            .widget<Opacity>(
              find
                  .descendant(
                    of: find.descendant(
                      of: page,
                      matching: find.byType(KPageWords),
                    ),
                    matching: find.byType(Opacity),
                  )
                  .first,
            )
            .opacity
      : of(
          find
              .descendant(
                of: parts.first,
                matching: find.byType(FadeTransition),
              )
              .first,
        );
  return (room, words);
}

void main() {
  setUpAll(loadAppFonts);

  Future<void> open(WidgetTester t, Section section) async {
    setSurface(t, const Size(960, 540));
    final s = await demoServices();
    await t.pumpWidget(testApp(s, formFactor: FormFactor.tv, section: section));
    await settle(t, 20);
    await _press(t, LogicalKeyboardKey.arrowDown);
  }

  /// Until the page over the others is gone or whole; true: it moved.
  Future<bool> change(WidgetTester t, {VoidCallback? each}) async {
    final pages = find.byType(KPageChange);
    final n = pages.evaluate().length;
    var moved = false;
    for (var i = 0; i < 40; i++) {
      await t.pump(_frame);
      if (pages.evaluate().length < n) break;
      final (room, words) = _top(t);
      // What is left of the old page under it, and its own words.
      expect(
        (1 - room) * words,
        lessThan(.01),
        reason: 'frame $i: room $room, words $words',
      );
      if (room > 0 && room < 1) moved = true;
      each?.call();
    }
    return moved;
  }

  testWidgets('a page of settings: the old words go, then the new come', (
    t,
  ) async {
    await open(t, Section.settings);
    await t.sendKeyEvent(LogicalKeyboardKey.select);
    await t.pump();
    expect(await change(t), isTrue);
    expect(_top(t), (1, 1));
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pump();
    expect(await change(t), isTrue);
    expect(t.takeException(), isNull);
  });

  testWidgets('from Home into the film and back the picture stands', (t) async {
    await open(t, Section.home);
    final art = find.byType(HeroArt);
    final home = t.getRect(art.first);
    void stands() {
      for (final e in art.evaluate()) {
        expect(t.getRect(find.byWidget(e.widget)), home);
      }
    }

    await _press(t, LogicalKeyboardKey.arrowUp);
    await t.sendKeyEvent(LogicalKeyboardKey.select);
    await t.pump();
    expect(await change(t, each: stands), isTrue);
    expect(_top(t), (1, 1));
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pump();
    expect(await change(t, each: stands), isTrue);
    expect(t.takeException(), isNull);
  });

  testWidgets('a computer: the page rises as a whole, as before, and keeps '
      'its state into the TV mode', (t) async {
    setSurface(t, const Size(1280, 800));
    final s = await demoServices();
    await t.pumpWidget(testApp(s, formFactor: FormFactor.desktop));
    await settle(t);
    final nav = Navigator.of(
      t.element(find.byType(AppShell)),
      rootNavigator: true,
    );
    final field = GlobalKey();
    nav
        .push(
          MaterialPageRoute<void>(
            builder: (_) => Material(child: TextField(key: field)),
          ),
        )
        .ignore();
    await t.pump();
    await t.pump(const Duration(milliseconds: 60));
    final (room, words) = _top(t);
    expect(room, inExclusiveRange(0, 1));
    expect(words, 1);
    await settle(t, 20);
    final state = field.currentContext! as StatefulElement;
    final before = state.state;
    s.tvMode.set(true);
    await settle(t, 20);
    expect((field.currentContext! as StatefulElement).state, same(before));
    expect(_top(t), (1, 1));
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });
}
