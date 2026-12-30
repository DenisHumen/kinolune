// SPDX-License-Identifier: MPL-2.0
//
// UI-068 «Приглушать просмотренное»: the card of a fully watched movie,
// show or episode is muted (lower saturation and brightness) in grids and
// rows on phone, desktop and TV, in full colour while focused or under the
// pointer, not muted with the setting off; the screen reader says
// «просмотрено». The setting is on by default, kept, goes to a new device
// with the other settings and lives in Settings → Interface → «Оформление».
// Goldens: a row of cards on the three densities. Refresh deliberately:
//   flutter test --update-goldens test/watched_dim_test.dart

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart' show ColorFilterLayer;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/library/library_queries.dart';
import 'package:kinolune/library/watched_titles.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sync/new_device_setup.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:kinolune/widgets/artwork.dart';
import 'package:kinolune/widgets/cards.dart';
import 'package:kinolune/widgets/watched_art.dart';
import 'package:kinolune/widgets/watched_dim.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

final _now = DateTime(2026, 12, 9, 12);

LibraryItem _movie(String id, String title) => LibraryItem(
  id: id,
  kind: ItemKind.movie,
  title: title,
  year: 2001,
  posterUrl: '$kDemoArtScheme$id',
  filePath: '/media/Movies/$title.mkv',
  durationMs: 100 * 60000,
  addedAt: _now.subtract(const Duration(days: 90)),
);

final _items = [
  _movie('m-alpha', 'Alpha Station'),
  _movie('m-bravo', 'Bravo Run'),
  _movie('m-charlie', 'Charlie Game'),
];

final _progress = [
  Progress(
    itemId: 'm-alpha',
    positionMs: 100 * 60000,
    durationMs: 100 * 60000,
    updatedAt: _now,
    watched: true,
  ),
  Progress(
    itemId: 'm-bravo',
    positionMs: 40 * 60000,
    durationMs: 100 * 60000,
    updatedAt: _now,
  ),
];

Future<AppServices> _services({Preferences? preferences}) async {
  final lib = FakeLibrary.items(_items, progress: _progress);
  final s = AppServices(
    library: lib,
    secureStore: MemorySecureStore(),
    preferences: preferences,
    playerEngineFactory: ({bool video = true}) => FakePlayerEngine(),
    queries: MemoryLibraryQueries(
      lib,
      supportsFilters: true,
      badgeSource: lib.badges,
    ),
    clock: () => _now,
  );
  await s.init();
  await s.setLocale(const Locale('ru'));
  return s;
}

/// How much the artwork of the card [card] is muted: 0 — full colour. In
/// full colour no colour filter layer is painted.
double _dim(WidgetTester t, Finder card) {
  // Not the layer of a title out of reach, which is around it (UI-085).
  final f = find.descendant(
    of: find.descendant(
      of: card,
      matching: find.byType(WatchedDim),
      matchRoot: true,
    ),
    matching: find.byType(WatchedDimLayer),
  );
  final amount = t.widget<WatchedDimLayer>(f.first).amount;
  final r = t.renderObject<RenderWatchedDim>(f.first);
  expect(
    r.debugLayer,
    amount > 0 ? isA<ColorFilterLayer>() : isNull,
    reason: 'a filter layer only while muted',
  );
  return amount;
}

/// Focuses the [KFocusable] of [card] (the remote, the keyboard).
Future<void> _focus(WidgetTester t, Finder card) async {
  final inner = find.descendant(of: card, matching: find.byType(Artwork));
  Focus.of(t.element(inner.first)).requestFocus();
  await settle(t, 4);
}

const _rowKey = ValueKey('watched-dim-row');

/// A row of three posters ([MediaRow], as on Home and in the collection row) and a
/// watched episode card, over [s].
Widget _row(AppServices s, FormFactor ff, {int? autofocus}) => Services(
  services: s,
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    locale: const Locale('ru'),
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: kLocalizationsDelegates,
    theme: buildKinoluneTheme(ff),
    home: FormFactorScope(
      formFactor: ff,
      child: Builder(
        builder: (context) {
          final d = KDensity.of(context);
          return Scaffold(
            backgroundColor: KColors.bgBase,
            body: Align(
              alignment: Alignment.topLeft,
              child: RepaintBoundary(
                key: _rowKey,
                child: ColoredBox(
                  color: KColors.bgBase,
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: d.posterWidth * 4,
                          child: MediaRow(
                            title: 'Фильмы',
                            itemCount: _items.length,
                            height: d.posterWidth * 1.5 + 60,
                            itemBuilder: (context, i) => PosterCard(
                              key: ValueKey('row-${_items[i].id}'),
                              item: _items[i],
                              width: d.posterWidth,
                              autofocus: autofocus == i,
                              preview: false,
                              onTap: () {},
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                        LandscapeCard(
                          key: const ValueKey('row-episode'),
                          seed: 'e-1',
                          imageUrl: '${kDemoArtScheme}e-1',
                          width: d.landscapeWidth,
                          title: 'Пилот',
                          subtitle: 'S1 · E1',
                          watched: true,
                          onTap: () {},
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    ),
  ),
);

final _densities = <(String, FormFactor, Size)>[
  ('phone', FormFactor.phone, const Size(600, 700)),
  ('desktop', FormFactor.desktop, const Size(1100, 800)),
  ('tv', FormFactor.tv, const Size(1100, 800)),
];

void main() {
  test('the mute matrix: identity at 0, greyer and darker at 1', () {
    final id = watchedDimMatrix(0);
    expect(id, [
      1, 0, 0, 0, 0, //
      0, 1, 0, 0, 0,
      0, 0, 1, 0, 0,
      0, 0, 0, 1, 0,
    ]);
    final m = watchedDimMatrix(1);
    // Pure red: darker and towards grey.
    final r = m[0], g = m[5], b = m[10];
    expect(r, lessThan(watchedDimBrightness));
    expect(g, greaterThan(0));
    expect(b, greaterThan(0));
    // White stays neutral grey at the muted brightness.
    final white = m[0] + m[1] + m[2];
    expect(white, closeTo(watchedDimBrightness, 1e-9));
  });

  for (final (name, ff, size) in _densities) {
    testWidgets('row on $name: watched muted, full colour on focus, '
        'off with the setting', (t) async {
      setSurface(t, size);
      final s = await _services();
      expect(s.dimWatched.value, isTrue, reason: 'on by default');
      await t.pumpWidget(_row(s, ff));
      await settle(t, 6);

      final alpha = find.byKey(const ValueKey('row-m-alpha'));
      final bravo = find.byKey(const ValueKey('row-m-bravo'));
      final charlie = find.byKey(const ValueKey('row-m-charlie'));
      final episode = find.byKey(const ValueKey('row-episode'));
      expect(_dim(t, alpha), 1, reason: 'a watched movie is muted');
      expect(_dim(t, bravo), 0, reason: 'a started one is not');
      expect(_dim(t, charlie), 0, reason: 'an unwatched one is not');
      expect(_dim(t, episode), 1, reason: 'a watched episode is muted');

      // Not only colour: the screen reader says «просмотрено».
      final semantics = t.ensureSemantics();
      await t.pump();
      expect(
        find.bySemanticsLabel(
          RegExp(r'^Alpha Station, просмотрено', caseSensitive: false),
        ),
        findsOneWidget,
      );
      expect(
        find.bySemanticsLabel(
          RegExp(r'^Пилот, просмотрено', caseSensitive: false),
        ),
        findsOneWidget,
      );
      expect(find.bySemanticsLabel(RegExp(r'^Charlie Game\n')), findsOneWidget);
      semantics.dispose();

      await _focus(t, alpha);
      expect(_dim(t, alpha), 0, reason: 'focused: full colour');
      await _focus(t, episode);
      expect(_dim(t, episode), 0);
      expect(_dim(t, alpha), 1, reason: 'focus left: muted again');

      await s.setDimWatched(false);
      await settle(t, 4);
      expect(_dim(t, alpha), 0, reason: 'setting off: not muted');
      await s.setDimWatched(true);
      await settle(t, 4);
      expect(_dim(t, alpha), 1);

      // Marked unwatched: the card follows the library.
      await s.library.saveProgress(
        Progress(
          itemId: 'm-alpha',
          positionMs: 0,
          durationMs: 100 * 60000,
          updatedAt: _now,
        ),
      );
      await settle(t, 4);
      expect(_dim(t, alpha), 0);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }

  testWidgets('desktop: full colour under the pointer', (t) async {
    setSurface(t, const Size(1100, 800));
    final s = await _services();
    await t.pumpWidget(_row(s, FormFactor.desktop));
    await settle(t, 6);
    final alpha = find.byKey(const ValueKey('row-m-alpha'));
    expect(_dim(t, alpha), 1);
    // A desktop with a mouse shows hover highlights.
    FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.alwaysTraditional;
    addTearDown(
      () => FocusManager.instance.highlightStrategy =
          FocusHighlightStrategy.automatic,
    );
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(
      t.getCenter(find.descendant(of: alpha, matching: find.byType(Artwork))),
    );
    await settle(t, 4);
    expect(_dim(t, alpha), 0, reason: 'hovered: full colour');
    await mouse.moveTo(const Offset(1090, 790));
    await settle(t, 4);
    expect(_dim(t, alpha), 1);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  for (final (name, ff) in [
    ('phone', FormFactor.phone),
    ('desktop', FormFactor.desktop),
    ('tv', FormFactor.tv),
  ]) {
    testWidgets('grid on $name: watched muted, full colour on focus, '
        'off with the setting', (t) async {
      setSurface(
        t,
        ff == FormFactor.phone ? const Size(390, 844) : const Size(1280, 800),
      );
      final s = await _services();
      await t.pumpWidget(testApp(s, formFactor: ff, section: Section.movies));
      await settle(t, 8);
      final alpha = find.byKey(const ValueKey('m-alpha'));
      final charlie = find.byKey(const ValueKey('m-charlie'));
      expect(alpha, findsOneWidget);
      expect(_dim(t, alpha), 1);
      expect(_dim(t, charlie), 0);
      // The grid's «✓» stays in full colour over the muted poster.
      expect(
        find.byKey(const ValueKey('badge-watched-m-alpha')),
        findsOneWidget,
      );
      final semantics = t.ensureSemantics();
      expect(
        find.bySemanticsLabel(RegExp('просмотрено', caseSensitive: false)),
        findsWidgets,
      );
      semantics.dispose();

      // DSN-053: on a computer the focus shows once a key moved it.
      if (ff != FormFactor.tv) {
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
      }
      await _focus(t, alpha);
      expect(_dim(t, alpha), 0);
      await _focus(t, charlie);
      expect(_dim(t, alpha), 1);

      await s.setDimWatched(false);
      await settle(t, 4);
      expect(_dim(t, alpha), 0);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }

  testWidgets('a watched episode still: muted, full colour when highlighted', (
    t,
  ) async {
    setSurface(t, const Size(800, 600));
    Widget still({required bool highlighted}) => MaterialApp(
      locale: const Locale('ru'),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: kLocalizationsDelegates,
      home: SizedBox(
        width: 320,
        height: 180,
        child: WatchedStill(
          url: '${kDemoArtScheme}e-2',
          seed: 'e-2',
          state: WatchArt.watched,
          highlighted: highlighted,
        ),
      ),
    );
    await t.pumpWidget(still(highlighted: false));
    await settle(t, 4);
    expect(_dim(t, find.byType(WatchedStill)), 1);
    expect(find.byKey(const ValueKey('watched-check')), findsOneWidget);
    await t.pumpWidget(still(highlighted: true));
    await settle(t, 4);
    expect(_dim(t, find.byType(WatchedStill)), 0);
  });

  testWidgets('Settings → Interface: the switch is on, kept and synced', (
    t,
  ) async {
    final prefs = MemoryPreferences();
    final s = await _services(preferences: prefs);
    setSurface(t, const Size(1440, 900));
    await t.pumpWidget(testApp(s, section: Section.settings));
    await settle(t, 8);
    await openSettingsGroup(t, 'interface');
    const tile = ValueKey('settings-dim-watched');
    await t.scrollUntilVisible(
      find.byKey(tile),
      200,
      scrollable: settingsContent(),
      maxScrolls: 60,
    );
    await settle(t, 2);
    expect(find.text('Приглушать просмотренное'), findsWidgets);
    expect(
      t
          .widget<Switch>(
            find.descendant(
              of: find.byKey(tile),
              matching: find.byType(Switch),
            ),
          )
          .value,
      isTrue,
    );
    await t.tap(find.byKey(tile));
    await settle(t, 3);
    expect(s.dimWatched.value, isFalse);
    expect(prefs.values[Preferences.dimWatched], 'false');
    final again = await _services(preferences: prefs);
    expect(again.dimWatched.value, isFalse, reason: 'kept');
    // Goes to the profile's new devices with the other settings.
    expect(setupSettingKeys, contains(Preferences.dimWatched));
    expect(
      await collectSetupSettings(prefs),
      containsPair(Preferences.dimWatched, 'false'),
    );
    await t.tap(find.byKey(tile));
    await settle(t, 3);
    expect(s.dimWatched.value, isTrue);
    expect(prefs.values[Preferences.dimWatched], isNull);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  test('watched titles: one watched-only query per kind while a card '
      'listens, stopped with the last listener', () async {
    final listens = <ItemKind, int>{};
    final active = <ItemKind, int>{};
    final ids = {
      ItemKind.movie: StreamController<Set<String>>.broadcast(),
      ItemKind.show: StreamController<Set<String>>.broadcast(),
    };
    Stream<Set<String>> source(ItemKind kind) => Stream.multi((c) {
      listens[kind] = (listens[kind] ?? 0) + 1;
      active[kind] = (active[kind] ?? 0) + 1;
      final sub = ids[kind]!.stream.listen(c.add);
      c.onCancel = () {
        active[kind] = active[kind]! - 1;
        return sub.cancel();
      };
    });
    final titles = WatchedTitles(source);
    expect(titles.running, isFalse, reason: 'nothing before the first card');
    expect(listens, isEmpty);

    void a() {}
    void b() {}
    titles
      ..addListener(a)
      ..addListener(b);
    await pumpEventQueue();
    expect(listens, {ItemKind.movie: 1, ItemKind.show: 1});
    ids[ItemKind.movie]!.add({'m-1'});
    ids[ItemKind.show]!.add({'s-1'});
    await pumpEventQueue();
    expect(titles.value, {'m-1', 's-1'});

    titles.removeListener(a);
    expect(titles.running, isTrue, reason: 'a card still listens');
    titles.removeListener(b);
    await pumpEventQueue();
    expect(titles.running, isFalse, reason: 'stopped with the last card');
    expect(active, {ItemKind.movie: 0, ItemKind.show: 0});
    expect(titles.contains('m-1'), isTrue, reason: 'the last ids are kept');

    titles.addListener(a);
    await pumpEventQueue();
    expect(listens, {ItemKind.movie: 2, ItemKind.show: 2});
    titles.dispose();
    await pumpEventQueue();
    expect(active, {ItemKind.movie: 0, ItemKind.show: 0});
    for (final c in ids.values) {
      await c.close();
    }
  });

  testWidgets('a card turning watched keeps its artwork mounted', (t) async {
    final key = GlobalKey<_ProbeState>();
    Widget card({required bool watched}) => Directionality(
      textDirection: TextDirection.ltr,
      child: WatchedDim(
        watched: watched,
        highlighted: false,
        child: _Probe(key: key),
      ),
    );
    await t.pumpWidget(card(watched: false));
    final before = key.currentState;
    expect(_dim(t, find.byType(WatchedDim)), 0);
    await t.pumpWidget(card(watched: true));
    await settle(t, 4);
    expect(_dim(t, find.byType(WatchedDim)), 1);
    expect(key.currentState, same(before), reason: 'not mounted again');
    expect(before!.inits, 1);
  });

  testWidgets('a search episode card follows the library while shown', (
    t,
  ) async {
    setSurface(t, const Size(800, 600));
    final s = await _services();
    await s.library.saveProgress(
      Progress(
        itemId: 'e-search',
        positionMs: 10 * 60000,
        durationMs: 40 * 60000,
        updatedAt: _now,
      ),
    );
    Widget card(String id) => Services(
      services: s,
      child: MaterialApp(
        locale: const Locale('ru'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: kLocalizationsDelegates,
        home: Scaffold(
          body: WatchedEpisodeBuilder(
            key: const ValueKey('episode'),
            id: id,
            builder: (context, watched) => LandscapeCard(
              seed: id,
              imageUrl: '$kDemoArtScheme$id',
              width: 320,
              title: 'Пилот',
              watched: watched,
              onTap: () {},
            ),
          ),
        ),
      ),
    );
    await t.pumpWidget(card('e-search'));
    await settle(t, 4);
    final episode = find.byKey(const ValueKey('episode'));
    expect(_dim(t, episode), 0, reason: 'started: not muted');
    expect(s.watchedEpisodes.running, isTrue);

    // Played to the end while the results are on screen.
    await s.library.saveProgress(
      Progress(
        itemId: 'e-search',
        positionMs: 40 * 60000,
        durationMs: 40 * 60000,
        updatedAt: _now,
      ),
    );
    await settle(t, 4);
    expect(_dim(t, episode), 1, reason: 'watched: muted at once');

    await s.library.saveProgress(
      Progress(
        itemId: 'e-search',
        positionMs: 0,
        durationMs: 40 * 60000,
        updatedAt: _now,
      ),
    );
    await settle(t, 4);
    expect(_dim(t, episode), 0, reason: 'unwatched again');

    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
    expect(s.watchedEpisodes.running, isFalse, reason: 'no card, no listener');
  });

  for (final (name, ff, size) in _densities) {
    for (final focused in [null, 0]) {
      final state = focused == null ? 'plain' : 'focused';
      testWidgets('golden: row on $name, $state', (t) async {
        setSurface(t, size);
        final s = await _services();
        await t.pumpWidget(_row(s, ff, autofocus: focused));
        await settle(t, 6);
        await expectLater(
          find.byKey(_rowKey),
          matchesGoldenFile('goldens/watched_dim_${name}_$state.png'),
        );
        await t.pumpWidget(const SizedBox());
        await settle(t, 2);
      });
    }
  }
}

/// Counts how often it is mounted.
class _Probe extends StatefulWidget {
  const _Probe({super.key});

  @override
  State<_Probe> createState() => _ProbeState();
}

class _ProbeState extends State<_Probe> {
  int inits = 0;

  @override
  void initState() {
    super.initState();
    inits++;
  }

  @override
  Widget build(BuildContext context) => const SizedBox(width: 40, height: 60);
}
