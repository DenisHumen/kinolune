// SPDX-License-Identifier: MPL-2.0
//
// BUG-322: an open title page follows the recognition of its title: a fix
// made on the page, a metadata run in the background, a film that joined
// another one or turned out to be a series.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_review_inbox.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/screens/movie_detail_screen.dart';
import 'package:kinolune/screens/show_detail_screen.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

LibraryItem _title(
  String id,
  String title,
  int year, {
  ItemKind kind = ItemKind.movie,
  String? overview,
}) => LibraryItem(
  id: id,
  kind: kind,
  title: title,
  year: year,
  overview: overview,
  filePath: kind == ItemKind.movie ? '/media/$id.mkv' : '',
);

/// The library whose items a metadata run rewrites.
class _Library extends FakeLibrary {
  final Map<String, LibraryItem> now = {};

  @override
  Future<LibraryItem?> item(String id) async => now[id] ?? await super.item(id);

  List<MediaVersion> found = const [];

  @override
  Future<List<MediaVersion>> versions(String itemId) async => found;
}

ReviewEntry _doubt(String itemId, String kind) => ReviewEntry(
  workId: 7,
  itemId: itemId,
  kind: kind,
  state: ReviewState.check,
  title: 'Dragnet',
  candidates: const [
    MatchCandidate(extKind: 'movie', extId: '2', title: 'Other', year: 1967),
    MatchCandidate(extKind: 'tv', extId: '3', title: 'Series', year: 1967),
  ],
);

Future<(_Library, FakeReviewInbox)> _open(
  WidgetTester t,
  LibraryItem item, {
  List<ReviewEntry> doubts = const [],
}) async {
  setSurface(t, const Size(1280, 900));
  final library = _Library()..now[item.id] = item;
  final inbox = FakeReviewInbox(entries: doubts);
  final s = await demoServices(library: library, reviewInbox: inbox);
  s.locale.value = const Locale('en');
  await t.pumpWidget(testApp(s, section: Section.settings));
  await settle(t);
  final context = t.element(find.byType(Scaffold).first);
  unawaited(
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => item.kind == ItemKind.show
            ? ShowDetailScreen(show: item)
            : MovieDetailScreen(item: item),
      ),
    ),
  );
  await settle(t, 6);
  return (library, inbox);
}

Future<void> _pick(WidgetTester t, String id) async {
  final card = find.byKey(ValueKey('review-strip-candidate-$id'));
  await t.ensureVisible(card);
  await settle(t);
  await t.tap(card);
  await settle(t, 6);
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('a second version that came is asked about on the open page '
      '(BUG-758)', (t) async {
    final film = _title('m7', 'Dragnet', 1951);
    final (library, inbox) = await _open(t, film);
    library.now['m7'] = film.withFile(film.filePath, versionCount: 2);
    library.found = [
      MediaVersion(
        id: '/media/m7.mkv',
        label: 'SD',
        filePath: '/media/m7.mkv',
        resolution: 'SD',
        isDefault: true,
      ),
      MediaVersion(
        id: '/media/m7-4k.mkv',
        label: '4K',
        filePath: '/media/m7-4k.mkv',
        resolution: '4K',
      ),
    ];
    inbox.addFromMetadataRun(const []);
    await settle(t, 6);
    await t.tap(find.byKey(detailPlayKey));
    await settle(t, 6);
    expect(find.text('4K'), findsWidgets);
    expect(find.text('SD'), findsWidgets);
  });

  testWidgets('a show recognised anew changes on its open page', (t) async {
    final show = _title('s7', 'Dragnet', 1951, kind: ItemKind.show);
    final (library, inbox) = await _open(t, show);
    expect(find.text('Dragnet'), findsWidgets);

    library.now['s7'] = _title(
      's7',
      'Dragnet 1967',
      1967,
      kind: ItemKind.show,
      overview: 'The detective is back.',
    );
    inbox.addFromMetadataRun(const []);
    await settle(t, 6);
    expect(find.text('Dragnet 1967'), findsWidgets);
    expect(find.text('Dragnet'), findsNothing);
    expect(find.textContaining('The detective is back.'), findsWidgets);
  });

  testWidgets('a change of the library that is not of the title keeps the '
      'page as it is', (t) async {
    final film = _title('m7', 'Dragnet', 1954);
    final (_, inbox) = await _open(t, film);
    final before = t.state(
      find
          .descendant(
            of: find.byType(MovieDetailScreen),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    inbox.addFromMetadataRun(const []);
    await settle(t, 6);
    expect(before.mounted, isTrue);
  });

  testWidgets('a film that joined another one opens as that one', (t) async {
    final film = _title('m99', 'Dragnet', 1954);
    final (library, _) = await _open(t, film, doubts: [_doubt('m99', 'movie')]);
    // The fake answers with the entry's work, 7: the one it joined.
    library.now['m7'] = _title('m7', 'Other', 1967);
    await _pick(t, '2');
    expect(find.text('Other'), findsWidgets);
    expect(find.text('Dragnet'), findsNothing);
  });

  testWidgets('a film that is a series opens as a series', (t) async {
    final film = _title('m7', 'Dragnet', 1954);
    final (library, _) = await _open(t, film, doubts: [_doubt('m7', 'movie')]);
    library.now['s7'] = _title('s7', 'Series', 1967, kind: ItemKind.show);
    await _pick(t, '3');
    expect(find.byType(ShowDetailScreen), findsOneWidget);
    expect(find.text('Series'), findsWidgets);
  });
}
