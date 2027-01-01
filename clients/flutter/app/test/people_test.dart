// SPDX-License-Identifier: MPL-2.0
//
// UI-087: a person of the library: found by name in the search, opened from
// the cast of a film, and the page with everything the library has of them.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/media_delete_ui.dart'
    show mediaDeletePermanentKey;
import 'package:kinolune/screens/search_screen.dart';
import 'package:kinolune/screens/search_start.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

/// Somebody of the demo and the titles with them.
Future<(LibraryPerson, Set<String>)> _somebody(AppServices s) async {
  final person = (await (s.library as LibraryPeople).people('vey')).single;
  final titles = <String>{};
  for (final kind in [ItemKind.movie, ItemKind.show]) {
    final page = await s.queries.query(
      LibraryQuery(kind, filter: LibraryFilter(people: [person.name])),
      limit: 500,
    );
    titles.addAll(page.items.map((i) => i.id));
  }
  return (person, titles);
}

Set<String> _posters(WidgetTester t) => {
  for (final c in t.widgetList<PosterCard>(
    find.descendant(
      of: find.byType(PersonScreen),
      matching: find.byType(PosterCard),
    ),
  ))
    c.item.id,
};

void main() {
  for (final (form, size) in [
    (FormFactor.phone, const Size(390, 844)),
    (FormFactor.desktop, const Size(1280, 800)),
    (FormFactor.tv, const Size(960, 540)),
  ]) {
    testWidgets('${form.name}: found by the last name', (t) async {
      setSurface(t, size, dpr: form == FormFactor.tv ? 2 : 1);
      final s = await demoServices();
      final (person, titles) = await _somebody(s);
      expect(person.name, 'Clara Vey');
      expect(titles, hasLength(person.titles));
      await t.pumpWidget(testApp(s, formFactor: form, section: Section.search));
      await settle(t, 8);
      await t.enterText(find.byType(EditableText).first, 'vey');
      await settle(t, 12);
      final card = find.byKey(const ValueKey('search-people-0'));
      expect(card, findsOneWidget);
      expect(
        find.descendant(of: card, matching: find.text('Clara Vey')),
        findsOneWidget,
      );
      await t.ensureVisible(card);
      await settle(t, 4);
      t.widget<PersonCard>(card).onTap();
      await settle(t, 12);
      expect(find.byKey(const ValueKey('person-page')), findsOneWidget);
      expect(_posters(t), isNotEmpty);
      expect(titles.containsAll(_posters(t)), isTrue);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('a long press on a title of a person opens its menu; a deleted '
      'one leaves the page', (t) async {
    setSurface(t, const Size(402, 1600));
    final s = await demoServices();
    await t.pumpWidget(
      testApp(s, formFactor: FormFactor.phone, section: Section.search),
    );
    await settle(t, 8);
    await t.enterText(find.byType(EditableText).first, 'vey');
    await settle(t, 12);
    final person = find.byKey(const ValueKey('search-people-0'));
    await t.ensureVisible(person);
    await settle(t, 4);
    t.widget<PersonCard>(person).onTap();
    await settle(t, 12);
    final card = find
        .descendant(
          of: find.byType(PersonScreen),
          matching: find.byType(PosterCard),
        )
        .first;
    final id = t.widget<PosterCard>(card).item.id;
    await t.longPress(card);
    await settle(t, 6);
    await t.tap(find.byKey(const ValueKey('item-menu-deleteMedia')));
    await settle(t, 6);
    await t.tap(find.byKey(mediaDeletePermanentKey));
    await settle(t, 10);
    expect(find.byType(PersonScreen), findsOneWidget);
    expect(_posters(t), isNot(contains(id)));
    await settle(t, 60);
  });

  test('one letter asks for nobody', () async {
    final s = await demoServices();
    expect(await (s.library as LibraryPeople).people('v'), isEmpty);
  });
}
