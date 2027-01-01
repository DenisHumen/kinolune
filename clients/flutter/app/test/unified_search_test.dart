// SPDX-License-Identifier: MPL-2.0
//
// One search for everything (UI-045): groups from every source, «Все»,
// locked personal media never in the results, recent queries per profile,
// the TV row (voice, phone input) and its focus, Ctrl+K and «/».

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_personal_media.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/platform/voice_input.dart';
import 'package:kinolune/screens/music/music_pages.dart' show AlbumScreen;
import 'package:kinolune/screens/music/music_widgets.dart' show TrackTile;
import 'package:kinolune/screens/search_model.dart';
import 'package:kinolune/screens/search_screen.dart';
import 'package:kinolune/screens/search_sources.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/screens/media_delete_ui.dart'
    show mediaDeletePermanentKey;
import 'package:kinolune/widgets/artwork.dart' show kDemoArtScheme;
import 'package:kinolune/widgets/cards.dart' show AlbumCard, PosterCard;
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

LibraryItem _item(String id) =>
    LibraryItem(id: id, kind: ItemKind.movie, title: id, filePath: '/m/$id');

/// A notice about a new title without a picture would wait for one.
const _pictured = LibraryItem(
  id: 'new',
  kind: ItemKind.movie,
  title: 'new',
  filePath: '/m/new',
  posterUrl: '${kDemoArtScheme}poster/new',
);

SearchSource _source(
  SearchSection section,
  FutureOr<List<Object>> Function(String q) found, {
  Duration delay = Duration.zero,
}) => SearchSource(
  sections: {section},
  delay: delay,
  search: (q, limit) async => [cutHits(section, await found(q), limit)],
);

class _CountingLibrary extends FakeLibrary {
  _CountingLibrary() : super.items(const [_pictured]);

  int searches = 0;

  @override
  Future<List<SearchGroup>> searchGrouped(String query, {int perGroup = 20}) {
    searches++;
    return super.searchGrouped(query, perGroup: perGroup);
  }
}

class _FakeVoice extends VoiceInput {
  _FakeVoice(this.text);

  final String? text;
  VoiceFailure? failure;
  final asked = <String?>[];

  @override
  Future<bool> available() async => true;

  @override
  Future<String?> listen({String? language, String? prompt}) async {
    asked.add(language);
    if (failure case final failure?) throw failure;
    return text;
  }
}

TextField _field(WidgetTester t) => t.widget<TextField>(
  find
      .descendant(
        of: find.byType(SearchScreen),
        matching: find.byType(TextField),
      )
      .first,
);

/// Whether the primary focus is inside the widget [f] finds.
bool _focusIn(Finder f) {
  final ctx = FocusManager.instance.primaryFocus?.context;
  if (ctx == null) return false;
  final elements = f.evaluate();
  if (elements.isEmpty) return false;
  final target = elements.single;
  var found = identical(ctx, target);
  ctx.visitAncestorElements((e) {
    if (identical(e, target)) found = true;
    return !found;
  });
  return found;
}

void main() {
  group('UnifiedSearch', () {
    testWidgets('groups of every source in screen order; a slow source '
        'joins later', (t) async {
      final search = UnifiedSearch([
        _source(
          SearchSection.channels,
          (q) => ['channel-$q'],
          delay: const Duration(milliseconds: 300),
        ),
        _source(SearchSection.personal, (q) => ['video-$q']),
        _source(SearchSection.movies, (q) => [_item('m-$q')]),
      ]);
      addTearDown(search.dispose);

      search.update('dar');
      await t.pump(searchDebounce);
      await t.pump();
      expect(search.groups.map((g) => g.section), [
        SearchSection.movies,
        SearchSection.personal,
      ]);
      expect(search.busy, isTrue);
      await t.pump(const Duration(milliseconds: 300));
      expect(search.groups.map((g) => g.section), [
        SearchSection.movies,
        SearchSection.personal,
        SearchSection.channels,
      ]);
      expect(search.busy, isFalse);
    });

    testWidgets('a new query drops the results and slow answers of the old '
        'one', (t) async {
      final search = UnifiedSearch([
        _source(
          SearchSection.channels,
          (q) => ['channel-$q'],
          delay: const Duration(milliseconds: 300),
        ),
        _source(SearchSection.movies, (q) => [_item('m-$q')]),
      ]);
      addTearDown(search.dispose);
      search.update('ab');
      await t.pump(searchDebounce);
      search.update('xyz');
      await t.pump(searchDebounce);
      await t.pump(const Duration(milliseconds: 400));
      expect(search.query, 'xyz');
      for (final g in search.groups) {
        expect(g.items.toString(), contains('xyz'));
      }
    });

    test('a change of the library is found again, the network is not asked '
        'twice', () async {
      var titles = ['a'];
      var asked = 0;
      final search = UnifiedSearch([
        _source(
          SearchSection.movies,
          (q) => [for (final t in titles) _item(t)],
        ),
        _source(SearchSection.channels, (q) {
          asked++;
          return ['channel'];
        }, delay: const Duration(milliseconds: 1)),
      ]);
      addTearDown(search.dispose);
      await search.submit('x');
      titles = ['a', 'b'];
      await search.refresh();
      expect(search.groups.first.items, hasLength(2));
      titles = [];
      await search.refresh();
      expect(search.groups.map((g) => g.section), [SearchSection.channels]);
      expect(asked, 1);
    });

    testWidgets('an error only when the library failed and nothing was '
        'found', (t) async {
      final ok = UnifiedSearch([
        _source(SearchSection.movies, (q) => const []),
        _source(SearchSection.personal, (q) => throw StateError('disk')),
      ]);
      addTearDown(ok.dispose);
      await ok.submit('zzz');
      expect(ok.error, isNull);
      expect(ok.isEmptyResult, isTrue);

      final failed = UnifiedSearch([
        _source(SearchSection.movies, (q) => throw StateError('core')),
        _source(SearchSection.personal, (q) => const []),
      ]);
      addTearDown(failed.dispose);
      await failed.submit('zzz');
      expect(failed.error, isA<StateError>());
    });

    testWidgets('a full group says it has more; «Все» asks for the rest', (
      t,
    ) async {
      final search = UnifiedSearch([
        _source(
          SearchSection.movies,
          (q) => [for (var i = 0; i < 30; i++) _item('m$i')],
        ),
      ], perGroup: 5);
      addTearDown(search.dispose);
      await search.submit('m');
      final movies = search.groups.single;
      expect(movies.items, hasLength(5));
      expect(movies.more, isTrue);
      final all = await search.all(SearchSection.movies, 'm');
      expect(all!.items, hasLength(30));
      expect(all.more, isFalse);
    });
  });

  group('sources', () {
    test('personal media: a locked library is never asked', () async {
      final personal = FakePersonalMedia.demo();
      final source = personalSearchSource(personal);
      // «Семья» is locked (PIN), «Домашнее видео» is open.
      expect((await source.search('Дача', 20)).single.items, isEmpty);
      final open = (await source.search('аквариум', 20)).single;
      expect(open.items.cast<PersonalHit>().map((h) => h.video.title), [
        'Аквариум',
      ]);

      final family = (await personal.libraries()).firstWhere(
        (l) => l.name == 'Семья',
      );
      await personal.unlock(family.id, '2468');
      final found = (await source.search('Дача', 20)).single;
      expect(found.items.cast<PersonalHit>().single.library.name, 'Семья');

      await personal.lockAll();
      expect((await source.search('Дача', 20)).single.items, isEmpty);
    });

    test('words match in any order, starts-with first', () {
      final words = searchWords('  Static  velvet ');
      expect(words, ['static', 'velvet']);
      expect(matchesWords(words, ['Velvet Static']), isTrue);
      expect(matchesWords(words, ['Velvet', null, 'Static Noise']), isTrue);
      expect(matchesWords(words, ['Velvet Underground']), isFalse);
      expect(
        startsFirst(['Old Moon', 'Moonlight', 'A moon'], 'moon', (s) => s),
        ['Moonlight', 'Old Moon', 'A moon'],
      );
    });

    test('recent queries are kept per profile', () async {
      final prefs = MemoryPreferences();
      final a = SearchHistory(
        prefs,
        key: Preferences.profileSearchHistory('a'),
      );
      final b = SearchHistory(
        prefs,
        key: Preferences.profileSearchHistory('b'),
      );
      await a.add('Dune');
      await b.load();
      expect(b.value, isEmpty);
      await b.add('Bluey');
      final again = SearchHistory(
        prefs,
        key: Preferences.profileSearchHistory('a'),
      );
      await again.load();
      expect(again.value, ['Dune']);
      await again.clear();
      await b.load();
      expect(b.value, ['Bluey']);
    });
  });

  group('screen', () {
    setUpAll(loadAppFonts);
    tearDown(() => VoiceInput.instance = const ChannelVoiceInput());

    testWidgets('BUG-649: a long press opens the menu of the library; the '
        'results follow what was done there', (t) async {
      setSurface(t, const Size(402, 900));
      final personal = FakePersonalMedia.demo();
      final services = await demoServices(personal: personal);
      await t.pumpWidget(
        testApp(
          services,
          formFactor: FormFactor.phone,
          section: Section.search,
        ),
      );
      await settle(t);
      // One film alone would be the large one on top, without a card.
      await t.enterText(find.byType(TextField), 'the');
      await settle(t, 6);
      final card = find.byType(PosterCard).first;
      final movie = t.widget<PosterCard>(card).item;
      personal.titleOf = (_) => movie.title;
      await t.ensureVisible(card);
      await settle(t, 2);
      await t.longPress(card);
      await settle(t, 6);
      expect(
        find.byKey(const ValueKey('item-menu-markWatched')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('search-personal')), findsNothing);
      await openMenuMore(t);
      await t.tap(find.byKey(const ValueKey('item-menu-personal')));
      await settle(t, 4);
      await t.tap(find.byKey(const ValueKey('personal-target-2')));
      await settle(t, 6);
      // The results are read again without a new query.
      expect(find.byKey(const ValueKey('search-personal')), findsOneWidget);
      await settle(t, 60);
    });

    testWidgets('BUG-739: a long press on a found song opens its menu and '
        'does not play it', (t) async {
      setSurface(t, const Size(402, 1600));
      final services = await demoServices();
      await t.pumpWidget(
        testApp(
          services,
          formFactor: FormFactor.phone,
          section: Section.search,
        ),
      );
      await settle(t);
      await t.enterText(find.byType(TextField), 'Neon Rain');
      await settle(t, 6);
      final song = find.byType(TrackTile).first;
      await t.ensureVisible(song);
      await settle(t, 2);
      await t.longPress(song);
      await settle(t, 6);
      expect(find.byKey(const ValueKey('track-menu-next')), findsOneWidget);
      expect(services.music.current, isNull);
      await settle(t, 60);
    });

    testWidgets('a long press on a found album, its cover or its name, opens '
        'the album menu and not the album', (t) async {
      setSurface(t, const Size(402, 1600));
      await t.pumpWidget(
        testApp(
          await demoServices(),
          formFactor: FormFactor.phone,
          section: Section.search,
        ),
      );
      await settle(t);
      await t.enterText(find.byType(TextField), 'velvet');
      await settle(t, 6);
      final card = find
          .descendant(
            of: find.byKey(const ValueKey('search-albums')),
            matching: find.byType(AlbumCard),
          )
          .first;
      await t.ensureVisible(card);
      await settle(t, 2);
      final name = find.descendant(
        of: card,
        matching: find.text(t.widget<AlbumCard>(card).title),
      );
      for (final at in [
        t.getTopLeft(card) + const Offset(40, 40),
        t.getCenter(name),
      ]) {
        await t.longPressAt(at);
        await settle(t, 6);
        expect(find.byKey(const ValueKey('album-menu-play')), findsOneWidget);
        expect(find.byType(AlbumScreen), findsNothing);
        await t.binding.handlePopRoute();
        await settle(t, 6);
        expect(find.byKey(const ValueKey('album-menu-play')), findsNothing);
      }
      await settle(t, 60);
    });

    testWidgets('BUG-486: a title added lately has the menu too, and leaves '
        'the row with it', (t) async {
      setSurface(t, const Size(402, 1600));
      final services = await demoServices();
      await t.pumpWidget(
        testApp(
          services,
          formFactor: FormFactor.phone,
          section: Section.search,
        ),
      );
      await settle(t, 6);
      final card = find.byType(PosterCard).first;
      await t.ensureVisible(card);
      await settle(t, 2);
      final id = t.widget<PosterCard>(card).item.id;
      await t.longPress(card);
      await settle(t, 6);
      await t.tap(find.byKey(const ValueKey('item-menu-deleteMedia')));
      await settle(t, 6);
      await t.tap(find.byKey(mediaDeletePermanentKey));
      await settle(t, 10);
      expect(find.byKey(ValueKey('search-offer-$id')), findsNothing);
      await settle(t, 60);
    });

    testWidgets('BUG-731: the start page follows the library', (t) async {
      setSurface(t, const Size(402, 1600));
      final library = FakeLibrary.items(const []);
      await t.pumpWidget(
        testApp(
          await demoServices(library: library),
          formFactor: FormFactor.phone,
          section: Section.search,
        ),
      );
      await settle(t, 6);
      final card = find.byKey(const ValueKey('search-offer-new'));
      expect(card, findsNothing);
      library.addItems([_pictured]);
      // At most one read a second while a scan runs.
      await settle(t, 20);
      expect(card, findsOneWidget);
    });

    testWidgets('BUG-731: the start page under a player waits with reading', (
      t,
    ) async {
      setSurface(t, const Size(402, 1600));
      final library = FakeLibrary.items(const []);
      await t.pumpWidget(
        testApp(
          await demoServices(library: library),
          formFactor: FormFactor.phone,
          section: Section.search,
        ),
      );
      await settle(t, 6);
      // The player opens over the whole shell, not inside the section.
      final root = Navigator.of(
        t.element(find.byType(SearchScreen)),
        rootNavigator: true,
      );
      unawaited(
        root.push(MaterialPageRoute<void>(builder: (_) => const Scaffold())),
      );
      await settle(t, 8);
      library.addItems([_pictured]);
      await settle(t, 20);
      const key = ValueKey('search-offer-new');
      expect(find.byKey(key, skipOffstage: false), findsNothing);
      root.pop();
      await settle(t, 8);
      expect(find.byKey(key), findsOneWidget);
    });

    testWidgets('found titles under a player are not searched again', (
      t,
    ) async {
      setSurface(t, const Size(402, 1600));
      final library = _CountingLibrary();
      await t.pumpWidget(
        testApp(
          await demoServices(library: library),
          formFactor: FormFactor.phone,
          section: Section.search,
        ),
      );
      await settle(t, 6);
      await t.enterText(
        find.descendant(
          of: find.byType(SearchScreen),
          matching: find.byType(TextField),
        ),
        'new',
      );
      await settle(t, 6);
      final root = Navigator.of(
        t.element(find.byType(SearchScreen)),
        rootNavigator: true,
      );
      unawaited(
        root.push(MaterialPageRoute<void>(builder: (_) => const Scaffold())),
      );
      await settle(t, 8);
      final before = library.searches;
      for (var i = 0; i < 3; i++) {
        // With a picture: the notice of a new title waits for one.
        library.addItems([
          LibraryItem(
            id: 'new $i',
            kind: ItemKind.movie,
            title: 'new $i',
            filePath: '/m/new $i',
            posterUrl: '${kDemoArtScheme}poster/new',
          ),
        ]);
        await settle(t, 15);
      }
      expect(library.searches, before);
      root.pop();
      await settle(t, 20);
      expect(library.searches, before + 1);
    });

    testWidgets('BUG-731: «Все» that was not read says so and can be read '
        'again', (t) async {
      setSurface(t, const Size(402, 900));
      await t.pumpWidget(
        testApp(
          await demoServices(),
          formFactor: FormFactor.phone,
          section: Section.search,
        ),
      );
      await settle(t, 6);
      var reads = 0;
      unawaited(
        Navigator.of(t.element(find.byType(SearchScreen))).push(
          MaterialPageRoute<void>(
            builder: (_) => SearchAllScreen(
              section: SearchSection.movies,
              query: 'x',
              load: () async {
                if (reads++ == 0) throw StateError('offline');
                return SearchHits(SearchSection.movies, [_item('Found one')]);
              },
            ),
          ),
        ),
      );
      await settle(t, 8);
      expect(find.text('Search failed'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('search-all-retry')));
      await settle(t, 6);
      expect(find.text('Search failed'), findsNothing);
      expect(find.text('Found one'), findsWidgets);
    });

    testWidgets('music artists and albums are groups of their own', (t) async {
      setSurface(t, const Size(1280, 800));
      await t.pumpWidget(
        testApp(await demoServices(), section: Section.search),
      );
      await settle(t);
      await t.enterText(find.byType(TextField), 'velvet');
      await settle(t, 3);
      expect(find.byKey(const ValueKey('search-artists')), findsOneWidget);
      expect(find.byKey(const ValueKey('search-albums')), findsOneWidget);
      expect(find.text('Velvet Static'), findsWidgets);
    });

    testWidgets('locked personal media never shows up; open media does', (
      t,
    ) async {
      setSurface(t, const Size(1280, 800));
      final personal = FakePersonalMedia.demo();
      await t.pumpWidget(
        testApp(
          await demoServices(personal: personal),
          section: Section.search,
        ),
      );
      await settle(t);
      await t.enterText(find.byType(TextField), 'Дача');
      await settle(t, 3);
      expect(find.text('Дача, июль'), findsNothing);
      expect(find.byKey(const ValueKey('search-personal')), findsNothing);
      expect(find.text('No results for “Дача”'), findsOneWidget);

      await t.enterText(find.byType(TextField), 'Камин');
      await settle(t, 3);
      expect(find.byKey(const ValueKey('search-personal')), findsOneWidget);
      expect(find.text('Personal media'), findsOneWidget);
      expect(find.text('Камин, 1 час'), findsOneWidget);
    });

    testWidgets('«Все» opens every result of a group', (t) async {
      setSurface(t, const Size(1280, 800));
      await t.pumpWidget(
        testApp(await demoServices(), section: Section.search),
      );
      await settle(t);
      // "e" is in more episode titles than a group shows.
      await t.enterText(find.byType(TextField), 'e');
      await settle(t, 3);
      final seeAll = find.descendant(
        of: find.byKey(const ValueKey('search-episodes')),
        matching: find.text('See all'),
      );
      expect(seeAll, findsOneWidget);
      // Other groups come first: the episodes may be below the fold.
      await t.ensureVisible(seeAll);
      await settle(t, 2);
      await t.tap(seeAll);
      await settle(t, 6);
      expect(find.byKey(const ValueKey('search-all-episodes')), findsOneWidget);
      expect(find.byType(SearchAllScreen), findsOneWidget);
    });

    testWidgets('TV: one kind of what is found, computers show all of it '
        '(DSN-070)', (t) async {
      setSurface(t, const Size(960, 540));
      Finder kind(String k) => find.byKey(ValueKey('search-kind-$k'));
      Finder group(String s) => find.byKey(ValueKey('search-$s'));
      await t.pumpWidget(
        testApp(
          await demoServices(),
          formFactor: FormFactor.tv,
          section: Section.search,
        ),
      );
      await settle(t);
      await t.enterText(find.byType(TextField).first, 'the');
      await settle(t, 20);
      final there = [
        for (final k in SearchKind.values)
          if (kind(k.name).evaluate().isNotEmpty) k,
      ];
      expect(there.length, greaterThan(1));
      expect(kind('all'), findsOneWidget);
      for (final k in there) {
        await t.ensureVisible(kind(k.name));
        await t.tap(kind(k.name));
        await settle(t, 8);
        for (final s in SearchSection.values) {
          if (!k.sections.contains(s)) {
            expect(group(s.name), findsNothing, reason: '${k.name}: ${s.name}');
          }
        }
        expect(
          k.sections.where((s) => group(s.name).evaluate().isNotEmpty),
          isNotEmpty,
        );
        // The choice keeps its place for the remote.
        expect(kind(k.name), findsOneWidget);
      }
      await capture(t, 'dsn-070-kinds');
      // Words of one kind: nothing to choose from, all of it is shown.
      await t.drag(kind('all'), const Offset(0, 2000));
      await settle(t, 6);
      await t.enterText(find.byType(TextField).first, 'copper sky');
      await settle(t, 20);
      expect(kind('all'), findsNothing);
      await t.pumpWidget(const SizedBox());
      await settle(t, 3);
    });

    testWidgets('TV: voice and phone buttons beside the field, → reaches '
        'them, ↓ goes to the results, voice fills the field', (t) async {
      setSurface(t, const Size(1920, 1080));
      final voice = _FakeVoice('moonlit');
      VoiceInput.instance = voice;
      final prefs = MemoryPreferences();
      final s = await demoServices(preferences: prefs);
      await t.pumpWidget(
        testApp(s, formFactor: FormFactor.tv, section: Section.search),
      );
      await settle(t);
      final mic = find.byKey(const ValueKey('search-voice'));
      final phone = find.byKey(const ValueKey('search-phone'));
      expect(mic, findsOneWidget);
      expect(phone, findsOneWidget);

      // «Ввести с телефона» puts the focus in the field (UI-027 asks the
      // phones for it).
      await t.tap(phone);
      await settle(t, 2);
      expect(_field(t).focusNode!.hasFocus, isTrue);

      // At the end of the text → moves to the buttons.
      await pressKey(t, LogicalKeyboardKey.arrowRight);
      expect(_focusIn(mic), isTrue);

      // Voice: the recognized text is searched and remembered.
      await t.tap(mic);
      await settle(t, 3);
      expect(voice.asked.single, isNotNull);
      expect(_field(t).controller!.text, 'moonlit');
      expect(find.text('Moonlit Bureau'), findsWidgets);
      expect(prefs.values.values.any((v) => v.contains('moonlit')), isTrue);

      // ↓ from the field goes to the results, not to the buttons.
      _field(t).focusNode!.requestFocus();
      await settle(t, 2);
      await pressKey(t, LogicalKeyboardKey.arrowDown);
      expect(_field(t).focusNode!.hasFocus, isFalse);
      expect(_focusIn(mic), isFalse);
      expect(_focusIn(phone), isFalse);
      expect(_focusIn(find.byKey(const ValueKey('search-best-play'))), isTrue);
    });

    testWidgets('TV: a voice that was not heard says why, and the button is '
        'ready again (DSN-070)', (t) async {
      setSurface(t, const Size(1920, 1080));
      final voice = _FakeVoice(null);
      VoiceInput.instance = voice;
      await t.pumpWidget(
        testApp(
          await demoServices(),
          formFactor: FormFactor.tv,
          section: Section.search,
        ),
      );
      await settle(t);
      final mic = find.byKey(const ValueKey('search-voice'));
      final l = t.element(mic).l10n;
      for (final (failure, words) in [
        (VoiceFailure.notHeard, l.tvNotHeard),
        (VoiceFailure.microphone, l.tvMicDenied),
        (VoiceFailure.failed, l.searchVoiceFailed),
      ]) {
        voice.failure = failure;
        _field(t).focusNode!.requestFocus();
        await settle(t, 2);
        // With the remote: a list that is still on its way to the field takes
        // no touches.
        await pressKey(t, LogicalKeyboardKey.arrowRight);
        expect(_focusIn(mic), isTrue);
        await pressKey(t, LogicalKeyboardKey.select);
        await settle(t, 8);
        expect(find.text(words), findsOneWidget, reason: failure.name);
        expect(_focusIn(mic), isTrue);
        expect(_field(t).controller!.text, isEmpty);
      }
      // «Back» on the listening screen: nothing to say.
      voice.failure = null;
      await t.pump(const Duration(seconds: 12));
      await settle(t, 8);
      await t.tap(mic);
      await settle(t, 8);
      expect(find.text(l.searchVoiceFailed), findsNothing);
    });

    testWidgets('no voice button off the TV', (t) async {
      setSurface(t, const Size(1280, 800));
      VoiceInput.instance = _FakeVoice('x');
      await t.pumpWidget(
        testApp(await demoServices(), section: Section.search),
      );
      await settle(t);
      expect(find.byKey(const ValueKey('search-voice')), findsNothing);
      expect(find.byKey(const ValueKey('search-phone')), findsNothing);
    });

    testWidgets('Ctrl+K and «/» open Search with the focus in the field', (
      t,
    ) async {
      setSurface(t, const Size(1280, 800));
      await t.pumpWidget(testApp(await demoServices()));
      await settle(t);
      final shell = t.state<AppShellState>(find.byType(AppShell));
      expect(shell.section, Section.home);

      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.keyK);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await settle(t, 4);
      expect(shell.section, Section.search);
      expect(_field(t).focusNode!.hasFocus, isTrue);

      // In the field «/» is just a character.
      await t.enterText(find.byType(TextField), 'a/b');
      await t.sendKeyEvent(LogicalKeyboardKey.slash, character: '/');
      await settle(t, 2);
      expect(_field(t).focusNode!.hasFocus, isTrue);

      // From another section «/» opens Search.
      shell.select(Section.home);
      await settle(t, 4);
      FocusManager.instance.primaryFocus?.unfocus();
      await settle(t, 2);
      await t.sendKeyEvent(LogicalKeyboardKey.slash, character: '/');
      await settle(t, 4);
      expect(shell.section, Section.search);
      expect(_field(t).focusNode!.hasFocus, isTrue);
    });
  });
}
