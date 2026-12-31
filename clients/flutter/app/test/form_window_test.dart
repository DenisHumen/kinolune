// SPDX-License-Identifier: MPL-2.0
//
// DSN-054: the windows of one question. «Back» of the device goes one
// question back and closes only the first; while an answer is saved it does
// nothing. On a TV something is lit in every window: the first answer, or
// the button that closes it; an answer that comes later takes the focus.
// What takes something away for good is as red under the remote as before.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_offline.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/library/library_queries.dart';
import 'package:kinolune/offline/offline_downloads.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/add_source_dialog.dart';
import 'package:kinolune/screens/downloads_screen.dart';
import 'package:kinolune/screens/settings_screen.dart';
import 'package:kinolune/screens/sources_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:kinolune/widgets/form_window.dart';
import 'package:kinolune/widgets/long_press_menu.dart';
import 'package:kinolune/widgets/thing_row.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_jellyfin.dart';
import 'support/fake_plex.dart';
import 'support/test_app.dart';

final en = lookupAppLocalizations(const Locale('en'));

Finder _key(String k) => find.byKey(ValueKey(k));

/// Whether the remote stands on [finder] or in it.
bool _lit(Finder finder) {
  final ctx = FocusManager.instance.primaryFocus?.context;
  if (ctx == null) return false;
  final target = finder.evaluate().single;
  var found = ctx == target;
  ctx.visitAncestorElements((e) {
    found = found || e == target;
    return !found;
  });
  return found;
}

Future<BuildContext> _app(
  WidgetTester t,
  AppServices s, {
  FormFactor ff = FormFactor.tv,
}) async {
  setSurface(t, const Size(960, 540), dpr: 2);
  await s.setLocale(const Locale('en'));
  await t.pumpWidget(testApp(s, formFactor: ff, section: Section.settings));
  await settle(t, 10);
  return t.element(find.byType(SettingsScreen));
}

Future<void> _back(WidgetTester t) async {
  await t.binding.handlePopRoute();
  await settle(t, 8);
}

Future<void> _done(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

/// Two questions; the second can be locked, its answers come later.
class _Two extends StatefulWidget {
  const _Two({this.locked = false, this.late});

  final bool locked;
  final Future<void>? late;

  @override
  State<_Two> createState() => _TwoState();
}

class _TwoState extends State<_Two> {
  bool _second = false;
  bool _here = false;

  @override
  void initState() {
    super.initState();
    widget.late?.then((_) => setState(() => _here = true));
  }

  @override
  Widget build(BuildContext context) => FormWindow(
    title: _second ? 'Two' : 'One',
    padded: false,
    place: _second,
    locked: _second && widget.locked,
    onBack: _second ? () => setState(() => _second = false) : null,
    children: [
      if (!_second)
        ThingRow(
          key: const ValueKey('next'),
          title: 'Next',
          onTap: () => setState(() => _second = true),
        )
      else if (widget.late == null || _here)
        ThingRow(key: const ValueKey('answer'), title: 'Answer', onTap: () {}),
    ],
  );
}

void main() {
  setUpAll(loadAppFonts);

  group('«Back» of the device', () {
    for (final ff in [FormFactor.tv, FormFactor.phone]) {
      testWidgets('one question back, then out (${ff.name})', (t) async {
        final c = await _app(t, await demoServices(), ff: ff);
        unawaited(showKForm<void>(context: c, builder: (_) => const _Two()));
        await settle(t, 8);
        await t.tap(_key('next'));
        await settle(t, 8);
        expect(find.text('Two'), findsOneWidget);
        await _back(t);
        expect(find.text('One'), findsOneWidget);
        await _back(t);
        expect(find.text('One'), findsNothing);
        await _done(t);
      });
    }

    testWidgets('nothing while an answer is saved', (t) async {
      final c = await _app(t, await demoServices());
      unawaited(
        showKForm<void>(context: c, builder: (_) => const _Two(locked: true)),
      );
      await settle(t, 8);
      await t.tap(_key('next'));
      await settle(t, 8);
      await _back(t);
      expect(find.text('Two'), findsOneWidget);
      await _done(t);
    });

    testWidgets('Quick Connect: from the code to what was typed', (t) async {
      final link = FakeJellyfinLink();
      final c = await _app(t, await demoServices(jellyfin: link));
      unawaited(showAddSourceDialog(c, type: SourceType.jellyfin));
      await settle(t, 8);
      await t.enterText(_key('jellyfin-address'), 'http://192.168.1.20:8096');
      await t.tap(find.text(en.sourcesJellyfinModeQuickConnect));
      await settle(t, 4);
      await t.tap(_key('jellyfin-submit'));
      await settle(t, 4);
      expect(_key('jellyfin-code'), findsOneWidget);
      expect(FocusManager.instance.primaryFocus?.context, isNotNull);
      await _back(t);
      expect(_key('jellyfin-code'), findsNothing);
      expect(find.text('http://192.168.1.20:8096'), findsOneWidget);
      await _back(t);
      expect(_key('jellyfin-address'), findsNothing);
      await _done(t);
    });
  });

  group('TV: something is lit', () {
    testWidgets('a window that only waits lights its way out', (t) async {
      final c = await _app(
        t,
        await demoServices(plex: FakePlexLink(pollsUntilLinked: 1000)),
      );
      unawaited(showAddSourceDialog(c, type: SourceType.plex));
      await settle(t, 10);
      expect(_key('plex-code'), findsOneWidget);
      expect(_lit(_key('plex-cancel')), isTrue);
      await pressKey(t, LogicalKeyboardKey.select);
      expect(_key('plex-code'), findsNothing);
      await _done(t);
    });

    testWidgets('an answer that comes later takes the focus', (t) async {
      final here = Completer<void>();
      final c = await _app(t, await demoServices());
      unawaited(
        showKForm<void>(
          context: c,
          builder: (_) => _Two(late: here.future),
        ),
      );
      await settle(t, 8);
      expect(_lit(_key('next')), isTrue);
      await pressKey(t, LogicalKeyboardKey.select);
      await settle(t, 6);
      here.complete();
      await settle(t, 6);
      expect(_lit(_key('answer')), isTrue);
      await _done(t);
    });

    testWidgets('empty Downloads and the window of its settings', (t) async {
      final c = await _app(
        t,
        await demoServices(offline: OfflineController(FakeOfflineBackend())),
      );
      unawaited(
        Navigator.of(c).push(
          MaterialPageRoute<void>(builder: (_) => const DownloadsScreen()),
        ),
      );
      await settle(t, 10);
      expect(_key('downloads-empty'), findsOneWidget);
      expect(_lit(_key('downloads-settings')), isTrue);
      await pressKey(t, LogicalKeyboardKey.select);
      await settle(t, 8);
      final window = find.byType(FormWindow);
      expect(window, findsOneWidget);
      expect(_lit(window), isTrue);
      await _done(t);
    });
  });

  group('what takes away for good', () {
    double contrast(Color a, Color b) {
      final (x, y) = (a.computeLuminance(), b.computeLuminance());
      return x > y ? (x + .05) / (y + .05) : (y + .05) / (x + .05);
    }

    testWidgets('stays red on the white plate, at 4.5:1', (t) async {
      final c = await _app(t, await demoServices());
      final red = KColors.focusProblem;
      expect(contrast(red, KColors.focusFill), greaterThanOrEqualTo(4.5));
      expect(red.r, greaterThan(red.g * 2));
      expect(red.r, greaterThan(red.b * 2));

      unawaited(
        confirmDestructive(c, title: 'Delete?', confirmLabel: 'Delete now'),
      );
      await settle(t, 8);
      Color? ink(String text) => t.widget<Text>(find.text(text)).style?.color;
      expect(ink('Delete now'), KColors.statusProblem);
      // The remote starts at the way out.
      expect(ink(en.commonCancel), KColors.focusLabel);
      await pressKey(t, LogicalKeyboardKey.arrowRight);
      expect(ink('Delete now'), red);
      await _done(t);
    });

    testWidgets('a round button and the entry of a menu too', (t) async {
      final c = await _app(t, await demoServices());
      unawaited(
        Navigator.of(c).push(
          MaterialPageRoute<void>(
            builder: (_) => Scaffold(
              body: Center(
                child: RowButton(
                  icon: Icons.delete_outline_rounded,
                  label: 'Away',
                  destructive: true,
                  autofocus: true,
                  onPressed: () {},
                ),
              ),
            ),
          ),
        ),
      );
      await settle(t, 8);
      expect(
        t.widget<Icon>(find.byIcon(Icons.delete_outline_rounded)).color,
        KColors.focusProblem,
      );
      unawaited(
        showLongPressMenu<int>(
          t.element(find.byType(RowButton)),
          label: 'Menu',
          sections: const [
            [
              LongPressMenuAction(
                value: 1,
                key: ValueKey('gone'),
                icon: Icons.close,
                label: 'Gone',
                destructive: true,
              ),
            ],
          ],
        ),
      );
      await settle(t, 8);
      expect(
        t.widget<Text>(find.text('Gone')).style?.color,
        KColors.focusProblem,
      );
      await _done(t);
    });
  });

  group('the library sorted into its sources', () {
    LibraryItem item(int i, String path, {bool poster = true}) => LibraryItem(
      id: '$i',
      kind: ItemKind.movie,
      title: 'Film $i',
      filePath: path,
      posterUrl: poster ? 'asset:$i' : null,
      addedAt: DateTime(2026).add(Duration(minutes: i)),
    );

    test('by whole folders, the newest posters first', () {
      final s = SourceShare(
        [
          item(1, '/media/films/a.mkv'),
          item(2, '/media/films2/b.mkv'),
          item(3, r'D:\Video\c.mkv'),
          for (var i = 10; i < 30; i++)
            item(i, '/media/films/$i.mkv', poster: i.isEven),
        ],
        {'1': '/media/films/', '2': r'D:\Video', '3': '', '4': '/media'},
      );
      expect(s.count('1'), 21);
      expect(s.count('2'), 1);
      expect(s.count('3'), 0);
      expect(s.count('4'), 22);
      expect(
        [for (final i in s.newest('1')) i.id],
        ['28', '26', '24', '22', '20', '18'],
      );
    });

    testWidgets('a film that two sources have is counted in both', (t) async {
      final library = _InTwoSources();
      final s = await demoServices(library: library);
      library.ids = [for (final m in s.managedSources) m.id];
      SourceHolds? last;
      setSurface(t, const Size(800, 600));
      await t.pumpWidget(
        Services(
          services: s,
          child: SourceHoldings(
            sources: s.managedSources,
            builder: (context, holds) {
              last = holds(s.managedSources.last);
              return const SizedBox();
            },
          ),
        ),
      );
      await settle(t, 4);
      expect(last!.films, _InTwoSources.films);
      expect(last!.shows, 0);
      await _done(t);
    });

    testWidgets('once per change of the library, not per rebuild', (t) async {
      final s = await demoServices();
      var asked = 0;
      late StateSetter again;
      SourceHolds? one, two;
      setSurface(t, const Size(800, 600));
      await t.pumpWidget(
        Services(
          services: s,
          child: StatefulBuilder(
            builder: (context, set) {
              again = set;
              return SourceHoldings(
                sources: s.managedSources,
                builder: (context, holds) {
                  asked++;
                  two = one;
                  one = holds(s.managedSources.first);
                  return const SizedBox();
                },
              );
            },
          ),
        ),
      );
      await settle(t, 4);
      final before = asked;
      again(() {});
      await t.pump();
      expect(asked, before + 1);
      expect(one!.films, greaterThan(0));
      expect(one!.posters, isNotEmpty);
      expect(two!.posters, one!.posters);
      await _done(t);
    });
  });
}

/// The library says that every source holds [films] films, whatever file the
/// list shows for each.
class _InTwoSources extends FakeLibrary {
  _InTwoSources() : super.items(const []);

  static const films = 1234;
  List<String> ids = const [];

  @override
  // ignore: overridden_fields
  late final LibraryQueries queries = _CountedQueries(this);
}

class _CountedQueries extends MemoryLibraryQueries {
  _CountedQueries(_InTwoSources super.library);

  @override
  Future<LibraryFacets?> facets(ItemKind kind) async => LibraryFacets(
    genres: const [],
    yearMin: null,
    yearMax: null,
    resolutions: const [],
    hdr: const [],
    audioFormats: const [],
    audioLanguages: const [],
    sources: [
      if (kind == ItemKind.movie)
        for (final id in (library as _InTwoSources).ids)
          FacetCount(id, _InTwoSources.films),
    ],
  );
}
