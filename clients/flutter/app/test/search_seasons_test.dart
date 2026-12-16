// SPDX-License-Identifier: MPL-2.0
//
// UI-071: a show with several seasons is followed by its seasons in the
// search and in the search of the TV Shows tab; a season opens on its own
// tab. The TV Shows grid without a search keeps one card per show.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/search_seasons.dart';
import 'package:kinolune/screens/show_detail_screen.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

Future<LibraryItem> _show(Library library) async {
  final shows = await library.search('Moonlit', limit: 20);
  return shows.firstWhere((i) => i.kind == ItemKind.show);
}

void main() {
  setUpAll(loadAppFonts);

  test('seasons follow their show, a single season does not', () async {
    final library = FakeLibrary.demo(scanStepDelay: Duration.zero);
    final show = await _show(library);
    final all = await withSeasons(library, [show]);
    expect(all.first, show);
    final seasons = all.skip(1).cast<SeasonHit>().toList();
    expect(seasons.map((s) => s.season), [1, 2, 3]);
    expect(seasons[1].year, seasons.first.year! + 1);

    const one = LibraryItem(
      id: 'show-one',
      kind: ItemKind.show,
      title: 'One',
      filePath: '/media/One',
    );
    expect(await withSeasons(library, [one]), [one]);
  });

  for (final form in [FormFactor.desktop, FormFactor.phone, FormFactor.tv]) {
    testWidgets('search: the seasons, each opens itself (${form.name})', (
      t,
    ) async {
      setSurface(
        t,
        form == FormFactor.phone ? const Size(393, 852) : const Size(1280, 800),
      );
      final s = await demoServices();
      final show = await _show(s.library);
      await t.pumpWidget(testApp(s, formFactor: form, section: Section.search));
      await settle(t);
      await t.enterText(find.byType(TextField).first, 'Moonlit');
      await settle(t);
      expect(find.byKey(ValueKey('search-${show.id}')), findsOneWidget);
      final second = find.byKey(ValueKey('search-${show.id}-s2'));
      expect(second, findsOneWidget);
      expect(
        find.descendant(of: second, matching: find.text('Season 2')),
        findsOneWidget,
      );
      await capture(t, 'search-seasons-${form.name}');
      await t.ensureVisible(second);
      await settle(t, 3);
      await t.tap(second);
      await settle(t);
      final page = t.widget<ShowDetailScreen>(find.byType(ShowDetailScreen));
      expect(page.show.id, show.id);
      expect(page.initialSeason, 2);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('the TV Shows tab: seasons only while it searches', (t) async {
    setSurface(t, const Size(1280, 800));
    final s = await demoServices();
    final show = await _show(s.library);
    await t.pumpWidget(testApp(s, section: Section.shows));
    await settle(t);
    expect(find.byType(SeasonCard), findsNothing);
    final field = find.byKey(const ValueKey('library-tab-search'));
    await t.enterText(field, 'Moonlit');
    await settle(t);
    expect(find.byType(SeasonCard), findsNWidgets(3));
    expect(find.byKey(ValueKey('library-season-${show.id}-2')), findsOneWidget);
    await capture(t, 'shows-tab-seasons');
    await t.enterText(field, '');
    await settle(t);
    expect(find.byType(SeasonCard), findsNothing);
    await t.pumpWidget(const SizedBox());
  });
}
