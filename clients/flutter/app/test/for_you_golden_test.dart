// SPDX-License-Identifier: MPL-2.0
//
// DSN-018: the row «Для вас сейчас» on a phone, a computer and a TV, with
// the reason of the row and, beside a pointer or a remote, that of a card;
// the menu of a card on a phone; «Отменить» on a TV. Refresh deliberately:
//   tools/qa/goldens/run.sh test/for_you_golden_test.dart

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/library_item_menu.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_for_you.dart';
import 'support/test_app.dart';

final _row = find.byKey(const ValueKey('home-for-you'));

Future<ForYouLibrary> _home(WidgetTester t, FormFactor ff, Size size) async {
  resetImageCache();
  setSurface(t, size);
  final library = ForYouLibrary();
  final s = await demoServices(library: library);
  await s.setLocale(const Locale('ru'));
  await t.pumpWidget(testApp(s, formFactor: ff));
  await settle(t, 8);
  await scrollHomeTo(
    t,
    find.descendant(of: _row, matching: find.byType(PosterCard)).first,
  );
  await Scrollable.ensureVisible(t.element(_row), alignment: .4);
  await settle(t, 4);
  await loadImages(t);
  return library;
}

Future<void> _picture(WidgetTester t, String name) async {
  await settle(t, 4);
  await expectLater(
    find.byKey(screenshotKey),
    matchesGoldenFile('goldens/for_you_$name.png'),
  );
}

Future<void> _end(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

FocusNode _card(WidgetTester t, int i) => t
    .widgetList<Focus>(
      find.descendant(
        of: _row,
        matching: find.byWidgetPredicate(
          (w) =>
              w is Focus &&
              w.key is ValueKey<String> &&
              (w.key! as ValueKey<String>).value.startsWith('for-you-'),
        ),
      ),
    )
    .elementAt(i)
    .focusNode!
    .traversalDescendants
    .first;

void main() {
  setUpAll(loadAppFonts);

  testWidgets('phone', (t) async {
    await _home(t, FormFactor.phone, const Size(390, 844));
    await _picture(t, 'phone');
    await t.longPress(
      find.descendant(of: _row, matching: find.byType(PosterCard)).first,
    );
    await settle(t, 8);
    await _picture(t, 'phone_menu');
    await _end(t);
  });

  testWidgets('desktop', (t) async {
    await _home(t, FormFactor.desktop, const Size(1280, 800));
    await _picture(t, 'desktop');
    await _end(t);
  });

  testWidgets('tv', (t) async {
    await _home(t, FormFactor.tv, const Size(960, 540));
    _card(t, 0).requestFocus();
    await settle(t, 6);
    await _picture(t, 'tv');
    await t.sendKeyEvent(LogicalKeyboardKey.contextMenu);
    await settle(t, 6);
    await t.tap(
      find.byKey(ValueKey('item-menu-${LibraryItemAction.notInterested.name}')),
    );
    await settle(t, 8);
    await _picture(t, 'tv_undo');
    await _end(t);
  });
}
