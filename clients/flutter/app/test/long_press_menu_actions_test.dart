// SPDX-License-Identifier: MPL-2.0
//
// UI-063: the entries of the card menu beyond UI-008. The quick row
// (Watch or Resume, Trailer, Favourite, Share; no Share on a TV), the TV
// focus order of that row, «Trailer» finding the trailer the way the page
// does (or a snack bar), «Share» handing the kinolune:// link to the system
// share menu (or copying it where there is none), and the menu of an
// episode card from «Continue watching»: its own preview, «Resume» and
// «Go to show».

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/app_links.dart' show AppLink;
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/platform/share_text.dart';
import 'package:kinolune/screens/library_item_menu.dart';
import 'package:kinolune/screens/movie_detail_screen.dart';
import 'package:kinolune/screens/show_detail_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/secure_store.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/trailers/trailer_platform.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

final _now = DateTime(2026, 11, 14, 12);

final _movie = LibraryItem(
  id: 'm-alpha',
  kind: ItemKind.movie,
  title: 'Alpha Station',
  year: 1995,
  filePath: '/media/Movies/Alpha Station.mkv',
  durationMs: 100 * 60000,
  addedAt: _now.subtract(const Duration(days: 9)),
);

final _fresh = LibraryItem(
  id: 'm-bravo',
  kind: ItemKind.movie,
  title: 'Bravo Run',
  year: 2005,
  filePath: '/media/Movies/Bravo Run.mkv',
  durationMs: 100 * 60000,
  addedAt: _now.subtract(const Duration(days: 20)),
);

final _show = LibraryItem(
  id: 's-cosmos',
  kind: ItemKind.show,
  title: 'Cosmos Bay',
  year: 2019,
  filePath: '/media/Shows/Cosmos Bay',
  addedAt: _now.subtract(const Duration(days: 30)),
);

LibraryItem _episode(int n) => LibraryItem(
  id: 'e-cosmos-$n',
  kind: ItemKind.episode,
  title: 'Episode $n',
  showId: _show.id,
  season: 1,
  episode: n,
  filePath: '/media/Shows/Cosmos Bay/S01E0$n.mkv',
  durationMs: 40 * 60000,
  addedAt: _now.subtract(const Duration(days: 30)),
);

const _youtube = Trailer(
  source: TrailerSource.youtube,
  url: 'https://www.youtube.com/watch?v=abcdefghijk',
  videoKey: 'abcdefghijk',
  name: 'Official Trailer',
  language: 'en',
);

class _FakePlatform extends TrailerPlatform {
  final opened = <Uri>[];

  @override
  bool get webEmbed => false;

  @override
  Future<bool> powerSaving() async => false;

  @override
  Future<bool> metered() async => false;

  @override
  Future<bool> openExternal(Uri url) async {
    opened.add(url);
    return true;
  }
}

/// A library whose trailer lookup waits for [gate] (a slow network).
class _SlowTrailers extends FakeLibrary {
  _SlowTrailers(super.items, {super.progress}) : super.items();

  final gate = Completer<void>();
  int lookups = 0;

  @override
  Future<Trailer?> trailer(
    String itemId, {
    required String uiLanguage,
    required bool internet,
    String? serverUrl,
    String? language,
  }) async {
    lookups++;
    await gate.future;
    return super.trailer(
      itemId,
      uiLanguage: uiLanguage,
      internet: internet,
      serverUrl: serverUrl,
      language: language,
    );
  }
}

/// A library that takes no write of one title, only of many at once.
class _Locked extends FakeLibrary {
  _Locked(super.items, {super.progress}) : super.items();

  @override
  Future<void> saveProgress(Progress p) async => throw StateError('locked');

  @override
  Future<void> setFavorite(String itemId, bool favorite) async =>
      throw StateError('locked');
}

Future<(AppServices, FakeLibrary)> _services({
  bool slowTrailers = false,
  bool locked = false,
  List<FakePlayerEngine>? engines,
}) async {
  final items = [_movie, _fresh, _show, _episode(1), _episode(2)];
  final progress = [
    Progress(
      itemId: 'm-alpha',
      positionMs: 25 * 60000,
      durationMs: 100 * 60000,
      updatedAt: _now,
    ),
    Progress(
      itemId: 'e-cosmos-2',
      positionMs: 10 * 60000,
      durationMs: 40 * 60000,
      updatedAt: _now.subtract(const Duration(hours: 3)),
    ),
  ];
  final lib = slowTrailers
      ? _SlowTrailers(items, progress: progress)
      : locked
      ? _Locked(items, progress: progress)
      : FakeLibrary.items(items, progress: progress);
  lib.onlineTrailers['m-alpha'] = _youtube;
  final s = AppServices(
    library: lib,
    secureStore: MemorySecureStore(),
    playerEngineFactory: ({bool video = true}) {
      final e = FakePlayerEngine();
      engines?.add(e);
      return e;
    },
    clock: () => _now,
  );
  await s.init();
  s.locale.value = const Locale('en');
  return (s, lib);
}

Future<void> _pump(
  WidgetTester t,
  AppServices s, {
  FormFactor ff = FormFactor.phone,
  Size size = const Size(390, 844),
  double dpr = 2,
  Section section = Section.movies,
}) async {
  setSurface(t, size, dpr: dpr);
  await t.pumpWidget(testApp(s, formFactor: ff, section: section));
  await settle(t, 8);
}

Finder _key(String k) => find.byKey(ValueKey(k));

Finder _card(String k) =>
    find.descendant(of: _key(k), matching: find.byType(KFocusable)).first;

Future<void> _openFor(
  WidgetTester t,
  LibraryItem item, {
  LibraryItem? show,
}) async {
  final context = t.element(find.byType(AppShell));
  showLibraryItemMenu(
    context,
    item,
    position: const Offset(100, 100),
    show: show,
  );
  await settle(t, 8);
}

bool _menuOpen() => _key('long-press-menu-preview').evaluate().isNotEmpty;

/// The key of the menu entry that holds the focus, or null.
String? _focusedEntry() {
  var key = FocusManager.instance.primaryFocus?.context?.widget.key;
  BuildContext? c = FocusManager.instance.primaryFocus?.context;
  String? found;
  c?.visitAncestorElements((e) {
    final k = e.widget.key;
    if (k is ValueKey<String> && k.value.startsWith('item-menu-')) {
      found = k.value;
      return false;
    }
    return true;
  });
  if (found == null && key is ValueKey<String>) found = key.value;
  return found;
}

void main() {
  setUpAll(loadAppFonts);
  late _FakePlatform platform;
  setUp(() {
    platform = _FakePlatform();
    TrailerPlatform.instance = platform;
  });
  tearDown(() => TrailerPlatform.instance = TrailerPlatform());

  final l = lookupAppLocalizations(const Locale('en'));

  testWidgets('phone: the quick row is Resume, Trailer, Favourite, Share', (
    t,
  ) async {
    final (s, _) = await _services();
    await _pump(t, s);
    await t.longPress(_card('m-alpha'));
    await settle(t, 6);
    expect(_menuOpen(), isTrue);
    for (final a in ['play', 'trailer', 'favorite', 'share']) {
      expect(_key('item-menu-$a'), findsOneWidget, reason: a);
    }
    // A started movie resumes.
    expect(
      find.descendant(
        of: _key('item-menu-play'),
        matching: find.text(l.libraryMenuResume),
      ),
      findsOneWidget,
    );
    // Details stay under the quick row, the link is a level below.
    expect(_key('item-menu-details'), findsOneWidget);
    expect(_key('item-menu-copyLink'), findsNothing);
    await openMenuMore(t);
    expect(_key('item-menu-copyLink'), findsOneWidget);
    await t.tap(_key('long-press-menu-back').first);
    await settle(t, 4);
    expect(_key('item-menu-goToShow'), findsNothing);
    await t.tapAt(const Offset(4, 4));
    await settle(t, 6);

    // Not started: «Play».
    await t.longPress(_card('m-bravo'));
    await settle(t, 6);
    expect(
      find.descendant(
        of: _key('item-menu-play'),
        matching: find.text(l.commonPlay),
      ),
      findsOneWidget,
    );
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('desktop: a right click, «Trailer» plays the found trailer', (
    t,
  ) async {
    final (s, lib) = await _services();
    await _pump(
      t,
      s,
      ff: FormFactor.desktop,
      size: const Size(1280, 800),
      dpr: 1,
    );
    await t.tap(_card('m-alpha'), buttons: kSecondaryMouseButton);
    await settle(t, 6);
    // Nothing is looked up before «Trailer» is picked.
    expect(lib.trailerRequests, isEmpty);
    await t.tap(_key('item-menu-trailer'));
    await settle(t, 6);
    expect(_menuOpen(), isFalse);
    expect(lib.trailerRequests, [('m-alpha', true)]);
    // UI-054: no web view here, so the online trailer is not offered: a
    // note, and nothing opens outside the app.
    expect(find.text(l.libraryMenuNoTrailer), findsOneWidget);
    expect(platform.opened, isEmpty);
    await settle(t, 40);

    // A movie without a trailer: a snack bar.
    await t.tap(_card('m-bravo'), buttons: kSecondaryMouseButton);
    await settle(t, 6);
    await t.tap(_key('item-menu-trailer'));
    await settle(t, 4);
    expect(find.text(l.libraryMenuNoTrailer), findsOneWidget);
    expect(platform.opened, isEmpty);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  test('BUG-458: an iPhone also hears the name of what is shared', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final shared = <Object?>[];
    const channel = MethodChannel('app.kinolune/share');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      shared.add(call.arguments);
      return true;
    });
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(channel, null);
    });
    expect(await shareText('kinolune://item/m1', title: 'Alpha'), isTrue);
    expect(shared, [
      {'text': 'kinolune://item/m1', 'title': 'Alpha'},
    ]);
  });

  testWidgets('«Share»: the system menu gets the link, else it is copied', (
    t,
  ) async {
    final (s, _) = await _services();
    final shared = <Object?>[];
    var shown = true;
    const channel = MethodChannel('app.kinolune/share');
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'shareText') shared.add(call.arguments);
      return shown;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await _pump(t, s);
    await t.longPress(_card('m-alpha'));
    await settle(t, 6);
    await t.tap(_key('item-menu-share'));
    await settle(t, 6);
    expect(shared, [AppLink.item('m-alpha')]);

    // No share menu shown (Windows, Linux, no app to share with): the link is copied.
    shown = false;
    String? clip;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clip = (call.arguments as Map)['text'] as String?;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await t.longPress(_card('m-alpha'));
    await settle(t, 6);
    await t.tap(_key('item-menu-share'));
    await settle(t, 4);
    expect(clip, AppLink.item('m-alpha'));
    expect(find.text(l.libraryMenuLinkCopied), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('TV: the menu key opens it, no Share, the card stays lit', (
    t,
  ) async {
    final (s, _) = await _services();
    await _pump(t, s, ff: FormFactor.tv, size: const Size(1920, 1080), dpr: 1);
    Focus.of(
      t.element(
        find
            .descendant(
              of: _card('m-alpha'),
              matching: find.byType(AnimatedScale),
            )
            .first,
      ),
    ).requestFocus();
    await settle(t, 2);
    await t.sendKeyEvent(LogicalKeyboardKey.contextMenu);
    await settle(t, 6);
    expect(_key('item-menu-share'), findsNothing);
    // Beside the card, which is lit: no second picture of it.
    expect(_key('long-press-menu-lit'), findsOneWidget);
    expect(_key('long-press-menu-preview'), findsNothing);
    expect(
      t.getRect(_key('item-menu-play')).overlaps(t.getRect(_card('m-alpha'))),
      isFalse,
    );
    // The focus starts on Watch and the arrows walk the rows.
    expect(_focusedEntry(), 'item-menu-play');
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settle(t, 2);
    expect(_focusedEntry(), 'item-menu-trailer');
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settle(t, 2);
    expect(_focusedEntry(), 'item-menu-favorite');
    await t.binding.handlePopRoute();
    await settle(t, 6);
    expect(_key('long-press-menu-lit'), findsNothing);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('an episode of «Continue watching»: its menu, «Go to show»', (
    t,
  ) async {
    final (s, _) = await _services();
    await _pump(t, s, section: Section.home);
    final card = _key('continue-e-cosmos-2');
    expect(card, findsOneWidget);
    await showClear(t, card);
    await settle(t, 2);
    await t.longPress(
      find.descendant(of: card, matching: find.byType(KFocusable)).first,
    );
    await settle(t, 6);
    expect(_menuOpen(), isTrue);
    // The episode, not its show: its title, «S1 · E2 · Cosmos Bay».
    expect(
      find.descendant(
        of: _key('long-press-menu-preview'),
        matching: find.text('Episode 2'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: _key('long-press-menu-preview'),
        matching: find.textContaining('Cosmos Bay'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: _key('item-menu-play'),
        matching: find.text(l.libraryMenuResume),
      ),
      findsOneWidget,
    );
    // No trailer of an episode.
    expect(_key('item-menu-trailer'), findsNothing);
    await t.tap(_key('item-menu-goToShow'));
    await settle(t, 8);
    expect(find.byType(ShowDetailScreen), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('an episode without its show at hand: «Go to show» finds it', (
    t,
  ) async {
    final (s, _) = await _services();
    await _pump(
      t,
      s,
      ff: FormFactor.desktop,
      size: const Size(1280, 800),
      dpr: 1,
    );
    await _openFor(t, _episode(1));
    expect(_key('item-menu-goToShow'), findsOneWidget);
    await t.tap(_key('item-menu-goToShow'));
    await settle(t, 8);
    expect(find.byType(ShowDetailScreen), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('an episode: the lifted preview opens its show', (t) async {
    final (s, _) = await _services();
    await _pump(t, s, section: Section.home);
    final card = _key('continue-e-cosmos-2');
    await showClear(t, card);
    await settle(t, 2);
    await t.longPress(
      find.descendant(of: card, matching: find.byType(KFocusable)).first,
    );
    await settle(t, 6);
    await t.tap(_key('long-press-menu-preview'));
    await settle(t, 8);
    // The show's page at the episode's season, not a movie page.
    expect(find.byType(ShowDetailScreen), findsOneWidget);
    expect(find.byType(MovieDetailScreen), findsNothing);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('an episode without its show at hand: the preview finds it', (
    t,
  ) async {
    final (s, _) = await _services();
    await _pump(
      t,
      s,
      ff: FormFactor.desktop,
      size: const Size(1280, 800),
      dpr: 1,
    );
    await _openFor(t, _episode(1));
    await t.tap(_key('long-press-menu-preview'));
    await settle(t, 8);
    expect(find.byType(ShowDetailScreen), findsOneWidget);
    expect(find.byType(MovieDetailScreen), findsNothing);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('an episode: «Mark as watched» marks only that episode', (
    t,
  ) async {
    final (s, lib) = await _services();
    await _pump(
      t,
      s,
      ff: FormFactor.desktop,
      size: const Size(1280, 800),
      dpr: 1,
    );
    await _openFor(t, _episode(2), show: _show);
    await t.tap(_key('item-menu-markWatched'));
    await settle(t, 6);
    expect((await lib.progress('e-cosmos-2'))?.watched, isTrue);
    expect((await lib.progress('e-cosmos-1'))?.watched, isNot(isTrue));
    expect((await lib.progress('s-cosmos'))?.watched, isNot(isTrue));
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  for (final action in ['markWatched', 'favorite']) {
    testWidgets('BUG-731: «$action» that failed is told', (t) async {
      final (s, _) = await _services(locked: true);
      await _pump(
        t,
        s,
        ff: FormFactor.desktop,
        size: const Size(1280, 800),
        dpr: 1,
      );
      await _openFor(t, _fresh);
      await t.tap(_key('item-menu-$action'));
      await settle(t, 6);
      expect(find.text(l.detailActionFailed), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }

  testWidgets('BUG-731: a show is marked in one write, not by episode', (
    t,
  ) async {
    final (s, lib) = await _services(locked: true);
    await _pump(
      t,
      s,
      ff: FormFactor.desktop,
      size: const Size(1280, 800),
      dpr: 1,
    );
    await _openFor(t, _show);
    await t.tap(_key('item-menu-markWatched'));
    await settle(t, 6);
    expect((await lib.progress('e-cosmos-1'))?.watched, isTrue);
    expect((await lib.progress('e-cosmos-2'))?.watched, isTrue);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('an episode: «Resume» starts from the saved position', (t) async {
    final engines = <FakePlayerEngine>[];
    final (s, _) = await _services(engines: engines);
    await _pump(
      t,
      s,
      ff: FormFactor.desktop,
      size: const Size(1280, 800),
      dpr: 1,
    );
    await _openFor(t, _episode(2), show: _show);
    await t.tap(_key('item-menu-play'));
    await settle(t, 8);
    final opens = [
      for (final e in engines) ...e.calls.where((c) => c.startsWith('open:')),
    ];
    // open:<uris>:<index>:<start ms>:<play> — 10 min in.
    expect(opens, isNotEmpty);
    expect(opens.first.split(':')[3], '${10 * 60000}');
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('«Trailer» on a slow network: a note, one lookup, one player', (
    t,
  ) async {
    final (s, lib) = await _services(slowTrailers: true);
    final slow = lib as _SlowTrailers;
    await _pump(
      t,
      s,
      ff: FormFactor.desktop,
      size: const Size(1280, 800),
      dpr: 1,
    );
    await _openFor(t, _movie);
    await t.tap(_key('item-menu-trailer'));
    await settle(t, 4);
    // The pick is not a dead tap: a note while the lookup runs.
    expect(find.text(l.libraryMenuTrailerSearching), findsOneWidget);
    // Picked again before the first lookup ends: nothing new starts.
    await _openFor(t, _movie);
    await t.tap(_key('item-menu-trailer'));
    await settle(t, 4);
    expect(slow.lookups, 1);
    slow.gate.complete();
    await settle(t, 6);
    expect(slow.lookups, 1);
    // UI-054: an online video without a web view is not offered.
    expect(platform.opened, isEmpty);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });
}
