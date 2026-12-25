// SPDX-License-Identifier: MPL-2.0
//
// META-043: a rare film of the open sources. Its page names the author of
// the description and the picture and opens their pages (a TV has nothing
// to open them with); «Исправить распознавание» lists which source gave
// which field; a film without a poster shows a frame of its own file.
// With KINOLUNE_SCREENSHOTS_DIR set the frames are written (in Russian):
//   KINOLUNE_SCREENSHOTS_DIR=$PWD/../../../docs/screenshots/progress/meta-043 \
//     flutter test test/field_sources_test.dart

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_review_inbox.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/review/field_sources.dart';
import 'package:kinolune/screens/fix_match_dialog.dart';
import 'package:kinolune/screens/movie_detail_screen.dart';
import 'package:kinolune/services/external_links.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

final ru = lookupAppLocalizations(const Locale('ru'));

const _article = 'https://en.wikipedia.org/wiki/The_Salt_Road';
const _entity = 'https://www.wikidata.org/wiki/Q900001';

final _movie = LibraryItem(
  id: 'm43',
  kind: ItemKind.movie,
  title: 'Соляной путь',
  originalTitle: 'Yoonu Xorom',
  year: 1974,
  overview:
      'Двое друзей ведут караван с солью через пустыню и спорят, чей дед '
      'проложил эту дорогу. Выдуманный фильм для проверки карточки.',
  filePath: '/media/Movies/The Salt Road (1974).mkv',
  durationMs: 89 * 60000,
  addedAt: DateTime(2026, 12, 1),
);

const _details = ItemDetails(
  genres: ['Драма'],
  runtimeMs: 89 * 60000,
  fieldSources: [
    FieldSource(field: 'title', provider: 'wikidata', url: _entity),
    FieldSource(field: 'year', provider: 'wikidata', url: _entity, agreed: 2),
    FieldSource(field: 'genres', provider: 'wikidata', url: _entity),
    FieldSource(
      field: 'overview',
      provider: 'wikipedia',
      url: _article,
      credit: 'CC BY-SA 4.0',
    ),
    FieldSource(
      field: 'backdrop',
      provider: 'commons',
      // Not an address of the web: never opened.
      url: 'file:///etc/passwd',
      credit: 'Awa Example · CC BY 3.0',
    ),
    // A field a newer core may know.
    FieldSource(field: 'mood', provider: 'tmdb'),
  ],
);

/// A picture as a decoded frame would be.
Future<Uint8List> _frame() async {
  final recorder = ui.PictureRecorder();
  const size = Size(480, 270);
  Canvas(recorder)
    ..drawRect(
      Offset.zero & size,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFFE0B070), Color(0xFF7A4A2A)],
        ).createShader(Offset.zero & size),
    )
    ..drawCircle(
      const Offset(240, 110),
      34,
      Paint()..color = const Color(0xFFFFE9C0),
    );
  final image = await recorder.endRecording().toImage(480, 270);
  final png = await image.toByteData(format: ui.ImageByteFormat.png);
  return png!.buffer.asUint8List();
}

void main() {
  setUpAll(loadAppFonts);

  late List<Uri> opened;
  setUp(() {
    opened = [];
    final before = openExternalLink;
    openExternalLink = (url) async {
      opened.add(url);
      return true;
    };
    addTearDown(() => openExternalLink = before);
  });

  Future<void> openPage(
    WidgetTester t,
    FormFactor ff,
    Size size, {
    bool frame = true,
    ItemDetails details = _details,
  }) async {
    setSurface(t, size);
    final lib = FakeLibrary.items([_movie], details: {_movie.id: details});
    if (frame) {
      lib.titleFrames[_movie.id] = (await t.runAsync(_frame))!;
    }
    final s = await demoServices(
      library: lib,
      reviewInbox: FakeReviewInbox(
        entries: [
          ReviewEntry(
            workId: 43,
            itemId: _movie.id,
            state: ReviewState.check,
            title: _movie.title,
            localTitle: 'The Salt Road',
            year: 1974,
          ),
        ],
      ),
    );
    s.locale.value = const Locale('ru');
    await t.pumpWidget(testApp(s, formFactor: ff, section: Section.movies));
    await settle(t, 8);
  }

  Future<void> decode(WidgetTester t) async {
    await t.runAsync(() => Future<void>.delayed(const Duration(seconds: 1)));
    await settle(t, 4);
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  }

  for (final (name, ff, size) in <(String, FormFactor, Size)>[
    ('desktop', FormFactor.desktop, const Size(1280, 800)),
    ('phone', FormFactor.phone, const Size(390, 844)),
    ('tv', FormFactor.tv, const Size(1280, 720)),
  ]) {
    testWidgets('the page credits the free text and picture ($name)', (
      t,
    ) async {
      await openPage(t, ff, size);
      Navigator.of(t.element(find.byType(AppShell))).push(
        MaterialPageRoute<void>(
          builder: (_) => MovieDetailScreen(item: _movie),
        ),
      );
      await settle(t, 12);
      await decode(t);
      final text = find.text(
        ru.sourceCredit(
          ru.sourceFieldOverview,
          ru.sourceWikipedia,
          'CC BY-SA 4.0',
        ),
      );
      final picture = find.text(
        ru.sourceCredit(
          ru.sourceFieldBackdrop,
          'Wikimedia Commons',
          'Awa Example · CC BY 3.0',
        ),
      );
      expect(text, findsOneWidget);
      expect(picture, findsOneWidget);
      // What needs no credit is not listed here.
      expect(
        find.descendant(
          of: find.byType(SourceCredits),
          matching: find.byType(Text),
        ),
        findsNWidgets(2),
      );
      await capture(t, '01-detail-$name');
      await t.ensureVisible(text);
      await t.pump();
      await t.tap(text, warnIfMissed: false);
      await t.tap(picture, warnIfMissed: false);
      await t.pump();
      expect(opened, ff == FormFactor.tv ? isEmpty : [Uri.parse(_article)]);
      await close(t);
    });
  }

  testWidgets('a film without a poster shows a frame of its file', (t) async {
    await openPage(t, FormFactor.desktop, const Size(1280, 800));
    await decode(t);
    expect(find.byKey(const ValueKey('title-frame-m43')), findsWidgets);
    await capture(t, '02-grid-desktop');
    await close(t);
  });

  testWidgets('without a frame the drawn tile stays', (t) async {
    await openPage(t, FormFactor.desktop, const Size(1280, 800), frame: false);
    await decode(t);
    expect(find.byKey(const ValueKey('title-frame-box-m43')), findsWidgets);
    expect(find.byKey(const ValueKey('title-frame-m43')), findsNothing);
    await close(t);
  });

  testWidgets('two pictures of one source are two rows', (t) async {
    await openPage(
      t,
      FormFactor.desktop,
      const Size(1280, 900),
      details: const ItemDetails(
        fieldSources: [
          FieldSource(
            field: 'poster',
            provider: 'commons',
            url: 'https://commons.wikimedia.org/wiki/File:A.jpg',
            credit: 'Awa Example · CC BY 3.0',
          ),
          FieldSource(
            field: 'backdrop',
            provider: 'commons',
            url: 'https://commons.wikimedia.org/wiki/File:B.jpg',
            credit: 'Bo Example · CC0',
          ),
        ],
      ),
    );
    showFixMatchDialog(t.element(find.byType(AppShell)), _movie);
    await settle(t, 12);
    expect(t.takeException(), isNull);
    expect(
      find.byTooltip(ru.sourceOpen('Wikimedia Commons')),
      findsNWidgets(2),
    );
    await close(t);
  });

  testWidgets('«Исправить распознавание» says where the data comes from', (
    t,
  ) async {
    await openPage(t, FormFactor.desktop, const Size(1280, 900));
    final context = t.element(find.byType(AppShell));
    showFixMatchDialog(context, _movie);
    await settle(t, 12);
    expect(find.text(ru.fieldSourcesTitle), findsOneWidget);
    final wikidata = find.byKey(const ValueKey('field-source-0-wikidata'));
    expect(
      find.descendant(
        of: wikidata,
        matching: find.textContaining(
          '${ru.sourceFieldTitle}, '
          '${ru.sourceFieldAgreed(ru.sourceFieldYear, 2)}, '
          '${ru.sourceFieldGenres}',
          findRichText: true,
        ),
      ),
      findsOneWidget,
    );
    // An unknown field makes no empty row.
    expect(find.text('TMDB'), findsNothing);
    await capture(t, '03-sources-desktop');
    await t.tap(find.byTooltip(ru.sourceOpen('Wikidata')));
    await t.pump();
    expect(opened, [Uri.parse(_entity)]);
    // The address that is no web page has no button.
    expect(find.byTooltip(ru.sourceOpen('Wikimedia Commons')), findsNothing);
    await close(t);
  });
}
