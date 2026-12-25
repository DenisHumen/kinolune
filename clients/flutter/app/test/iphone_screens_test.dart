// SPDX-License-Identifier: MPL-2.0
//
// What a run on an iPhone found (QA-019): the largest text in the library
// (BUG-218) and the keyboard of Search (BUG-219).
//
//     flutter test test/iphone_screens_test.dart

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/alphabet_scrubber.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

const _iPhone17 = Size(402, 874);

void main() {
  for (final scale in [2.35, 3.1]) {
    testWidgets('the library fits with text at $scale', (t) async {
      setSurface(t, _iPhone17);
      t.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      await t.pumpWidget(
        testApp(
          await demoServices(),
          formFactor: FormFactor.phone,
          section: Section.movies,
        ),
      );
      await settle(t, 6);
      // An overflow fails the test by itself.
      final kinds = t.getRect(find.byKey(const ValueKey('library-kind')));
      expect(kinds.right, lessThanOrEqualTo(_iPhone17.width));
      // Two posters in a row leave room for the names.
      expect(
        t.getSize(find.byType(PosterCard).first).width,
        greaterThanOrEqualTo(140),
      );
      final index = find.byType(AlphabetScrubber);
      if (index.evaluate().isNotEmpty) {
        final letter = find.descendant(of: index, matching: find.byType(Text));
        expect(t.getSize(letter.first).height, lessThan(24));
      }
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }

  testWidgets('Search: the keyboard goes with a result and with scrolling', (
    t,
  ) async {
    setSurface(t, _iPhone17);
    await t.pumpWidget(
      testApp(
        await demoServices(),
        formFactor: FormFactor.phone,
        section: Section.search,
      ),
    );
    await settle(t);
    final field = find.byType(TextField);
    bool typing() => t.testTextInput.isVisible;

    await t.tap(field);
    await t.enterText(field, 'orbit');
    await settle(t, 4);
    expect(typing(), isTrue);
    await t.drag(find.byType(ListView).first, const Offset(0, -60));
    await settle(t, 4);
    expect(typing(), isFalse);

    await t.tap(field);
    await settle(t, 2);
    expect(typing(), isTrue);
    // One film answers: it is the banner (DSN-054).
    await t.tap(find.byKey(const ValueKey('search-best-open')));
    await settle(t, 6);
    t.state<NavigatorState>(find.byType(Navigator).last).pop();
    await settle(t, 6);
    expect(field, findsOneWidget);
    expect(typing(), isFalse);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
}
