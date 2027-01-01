// SPDX-License-Identifier: MPL-2.0
//
// The TV focus engine (TV-002): Up and Down by rows with each row's last
// element remembered, a short row is never skipped, Back goes to the start
// of the row first. On the app's TV screens a walk with the D-pad (the
// remote, a keyboard's arrows, a gamepad's cross) never gets stuck: Back
// (Esc, gamepad B) always leads to the top menu, detail screens start on
// Play.

import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/integration/player.dart' show PlayerScreen;
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/movie_detail_screen.dart' show detailPlayKey;
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/screens/show_detail_screen.dart' show showPlayKey;
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:kinolune/widgets/tv_focus.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

/// Rows of 100-wide elements: A (20), B (8), C (2), D (8).
const _rowLengths = [20, 8, 2, 8];

class _Rows {
  final nodes = [
    for (var r = 0; r < _rowLengths.length; r++)
      [
        for (var i = 0; i < _rowLengths[r]; i++)
          FocusNode(debugLabel: '${'ABCD'[r]}$i'),
      ],
  ];

  Widget build() => MaterialApp(
    home: TvFocusEngine(
      child: Scaffold(
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final row in nodes)
              Padding(
                padding: const EdgeInsets.only(bottom: 20),
                child: SizedBox(
                  height: 60,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    children: [
                      for (final n in row)
                        Focus(
                          focusNode: n,
                          child: const SizedBox(width: 100, height: 60),
                        ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    ),
  );

  void dispose() {
    for (final row in nodes) {
      for (final n in row) {
        n.dispose();
      }
    }
  }
}

String? _focused() => FocusManager.instance.primaryFocus?.debugLabel;

Future<void> _key(WidgetTester t, LogicalKeyboardKey key, {int times = 1}) =>
    pressKey(t, key, times: times);

bool _inMenu() => _focused()?.startsWith('menu-') ?? false;

/// Presses Back (Esc on a keyboard or B on a gamepad) until focus is in
/// the top menu; false when it never gets there (a trap).
Future<bool> _backToMenu(WidgetTester t, {required bool gamepad}) async {
  for (var i = 0; i < 10 && !_inMenu(); i++) {
    await _key(
      t,
      gamepad ? LogicalKeyboardKey.gameButtonB : LogicalKeyboardKey.escape,
    );
  }
  return _inMenu();
}

/// A seeded walk with the arrows; after each press something on screen
/// still has focus. Returns the distinct stops.
Future<Set<FocusNode>> _walk(WidgetTester t, int seed, Rect screen) async {
  final random = Random(seed);
  const arrows = [
    LogicalKeyboardKey.arrowDown,
    LogicalKeyboardKey.arrowRight,
    LogicalKeyboardKey.arrowDown,
    LogicalKeyboardKey.arrowLeft,
    LogicalKeyboardKey.arrowUp,
    LogicalKeyboardKey.arrowRight,
  ];
  final stops = <FocusNode>{};
  for (var i = 0; i < 30; i++) {
    final key = arrows[random.nextInt(arrows.length)];
    final before = FocusManager.instance.primaryFocus;
    final seen = <String>[];
    void log() {
      final n = FocusManager.instance.primaryFocus;
      seen.add(
        '${n?.context?.findAncestorWidgetOfExactType<KFocusable>()?.semanticLabel} ${n?.rect}',
      );
    }

    FocusManager.instance.addListener(log);
    await t.sendKeyEvent(key);
    await t.pump(const Duration(milliseconds: 80));
    // Long enough for the debounced changes a focus move starts (Home's
    // banner) to settle.
    await settle(t, 6);
    FocusManager.instance.removeListener(log);
    final node = FocusManager.instance.primaryFocus;
    expect(node, isNotNull, reason: 'focus lost after $key (step $i)');
    expect(node!.context?.mounted, isTrue, reason: 'focus on a gone element');
    if (_inMenu()) {
      // Up from the top row goes to the menu: back into the page.
      await _key(t, LogicalKeyboardKey.arrowDown);
      continue;
    }
    expect(
      screen.inflate(1).overlaps(node.rect),
      isTrue,
      reason:
          'focus off screen after ${key.debugName} (step $i) from '
          '$before ${before?.rect}: $node ${node.rect} changes: $seen',
    );
    stops.add(node);
  }
  return stops;
}

Future<AppServices> _services({bool twitch = false}) async {
  final s = twitch ? await twitchServices() : await demoServices();
  await s.setLocale(const Locale('en'));
  return s;
}

void main() {
  group('rows', () {
    late _Rows rows;
    setUp(() => rows = _Rows());
    tearDown(() => rows.dispose());

    testWidgets('Right at the end of a line takes what is beside it, never '
        'over a row (BUG-763)', (t) async {
      setSurface(t, const Size(1280, 800));
      final tab = FocusNode(debugLabel: 'tab');
      final play = FocusNode(debugLabel: 'play');
      final song = FocusNode(debugLabel: 'song');
      final near = FocusNode(debugLabel: 'near');
      addTearDown(() {
        for (final n in [tab, play, song, near]) {
          n.dispose();
        }
      });
      Widget at(FocusNode n, double x, double y, double w, double h) =>
          Positioned(
            left: x,
            top: y,
            width: w,
            height: h,
            child: Focus(focusNode: n, child: const SizedBox.expand()),
          );
      Future<void> page({required bool aside}) => t.pumpWidget(
        MaterialApp(
          home: TvFocusEngine(
            child: Scaffold(
              body: Stack(
                children: [
                  at(tab, 600, 100, 80, 36),
                  at(play, 300, 320, 160, 54),
                  at(song, 50, 500, 480, 76),
                  if (aside) at(near, 600, 600, 160, 54),
                ],
              ),
            ),
          ),
        ),
      );
      await page(aside: false);
      song.requestFocus();
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await t.pumpAndSettle();
      expect(song.hasPrimaryFocus, isTrue);
      await page(aside: true);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await t.pumpAndSettle();
      expect(near.hasPrimaryFocus, isTrue);
    });

    testWidgets('Down never skips a short row', (t) async {
      setSurface(t, const Size(800, 600));
      await t.pumpWidget(rows.build());
      rows.nodes[1][5].requestFocus();
      await t.pump();
      await _key(t, LogicalKeyboardKey.arrowDown);
      expect(_focused(), 'C1');
      await _key(t, LogicalKeyboardKey.arrowDown);
      expect(_focused(), 'D1');
      // Up: C, then B's remembered B5, then A above it.
      await _key(t, LogicalKeyboardKey.arrowUp);
      expect(_focused(), 'C1');
      await _key(t, LogicalKeyboardKey.arrowUp);
      expect(_focused(), 'B5');
      await _key(t, LogicalKeyboardKey.arrowUp);
      expect(_focused(), 'A5');
    });

    testWidgets('Left and Right stay on the line', (t) async {
      setSurface(t, const Size(800, 600));
      await t.pumpWidget(rows.build());
      rows.nodes[2][1].requestFocus();
      await t.pump();
      // The end of row C: no diagonal jump to the rows above or below.
      await _key(t, LogicalKeyboardKey.arrowRight);
      expect(_focused(), 'C1');
      await _key(t, LogicalKeyboardKey.arrowLeft, times: 2);
      expect(_focused(), 'C0');
      // A long row scrolls on to elements not built yet.
      rows.nodes[0][0].requestFocus();
      await t.pump();
      await _key(t, LogicalKeyboardKey.arrowRight, times: 19);
      expect(_focused(), 'A19');
      await _key(t, LogicalKeyboardKey.arrowRight);
      expect(_focused(), 'A19');
    });

    testWidgets('a row gives focus back to its last element', (t) async {
      setSurface(t, const Size(800, 600));
      await t.pumpWidget(rows.build());
      rows.nodes[0][2].requestFocus();
      await t.pump();
      await _key(t, LogicalKeyboardKey.arrowDown);
      expect(_focused(), 'B2');
      await _key(t, LogicalKeyboardKey.arrowRight, times: 3);
      expect(_focused(), 'B5');
      await _key(t, LogicalKeyboardKey.arrowUp);
      expect(_focused(), 'A2', reason: 'row A remembers A2');
      await _key(t, LogicalKeyboardKey.arrowDown);
      expect(_focused(), 'B5', reason: 'row B remembers B5');
    });

    testWidgets('Back goes to the start of the row first', (t) async {
      setSurface(t, const Size(800, 600));
      await t.pumpWidget(rows.build());
      // Row B is all in view: Back goes on (a page back, the menu).
      rows.nodes[1][5].requestFocus();
      await t.pump();
      expect(TvFocus.backToRowStart(), isFalse);
      expect(_focused(), 'B5');

      // A row scrolled far: it scrolls back to its start.
      rows.nodes[0][0].requestFocus();
      await t.pump();
      await _key(t, LogicalKeyboardKey.arrowRight, times: 14);
      expect(_focused(), 'A14');
      final list = Scrollable.of(rows.nodes[0][14].context!);
      expect(list.position.pixels, greaterThan(0));
      expect(TvFocus.backToRowStart(), isTrue);
      await settle(t, 2);
      expect(list.position.pixels, 0);
      expect(_focused(), 'A0');
      expect(TvFocus.backToRowStart(), isFalse);
    });

    testWidgets('pages without rows keep Flutter\'s own traversal', (t) async {
      final a = FocusNode(debugLabel: 'a');
      final b = FocusNode(debugLabel: 'b');
      addTearDown(a.dispose);
      addTearDown(b.dispose);
      await t.pumpWidget(
        MaterialApp(
          home: TvFocusEngine(
            child: Column(
              children: [
                Focus(
                  focusNode: a,
                  child: const SizedBox(width: 100, height: 50),
                ),
                Focus(
                  focusNode: b,
                  child: const SizedBox(width: 100, height: 50),
                ),
              ],
            ),
          ),
        ),
      );
      a.requestFocus();
      await t.pump();
      expect(TvFocus.verticalTarget(a, TraversalDirection.down), isNull);
      expect(TvFocus.backToRowStart(), isFalse);
      await _key(t, LogicalKeyboardKey.arrowDown);
      expect(_focused(), 'b');
    });
  });

  group('no focus traps on TV', () {
    const size = Size(960, 540);
    final screen = Offset.zero & size;
    final sections = <(Section, bool)>[
      (Section.home, false),
      (Section.movies, false),
      (Section.shows, false),
      (Section.twitch, true),
      (Section.search, false),
      (Section.settings, false),
    ];
    for (final (i, (section, twitch)) in sections.indexed) {
      for (final gamepad in [false, true]) {
        testWidgets(
          '${section.name}: ${gamepad ? 'gamepad' : 'remote and keyboard'}',
          (t) async {
            setSurface(t, size, dpr: 2);
            final services = await _services(twitch: twitch);
            await t.pumpWidget(
              testApp(services, formFactor: FormFactor.tv, section: section),
            );
            await settle(t, 10);
            expect(_inMenu(), isTrue, reason: 'TV starts in the menu');
            await _key(t, LogicalKeyboardKey.arrowDown);
            expect(_inMenu(), isFalse, reason: 'Down enters the page');
            final stops = await _walk(t, i * 2 + (gamepad ? 1 : 0), screen);
            expect(stops, isNotEmpty);
            expect(
              await _backToMenu(t, gamepad: gamepad),
              isTrue,
              reason: 'Back never reached the menu from ${_focused()}',
            );
            services.music.pause();
            await t.pumpWidget(const SizedBox());
            await settle(t, 2);
          },
        );
      }
    }

    for (final (section, title) in [
      (Section.movies, 'The Quiet Orbit'),
      (Section.shows, 'Moonlit Bureau'),
    ]) {
      testWidgets('${section.name} detail starts on Play, Back leaves it', (
        t,
      ) async {
        setSurface(t, size, dpr: 2);
        final services = await _services();
        await t.pumpWidget(
          testApp(services, formFactor: FormFactor.tv, section: section),
        );
        await settle(t, 10);
        await t.tap(find.text(title).first);
        await settle(t, 12);
        final focused = FocusManager.instance.primaryFocus;
        expect(
          focused?.context?.findAncestorWidgetOfExactType<KButton>()?.key,
          section == Section.movies ? detailPlayKey : showPlayKey,
          reason: 'focus on $focused',
        );
        final stops = await _walk(t, section.index, screen);
        expect(stops.length, greaterThan(1));
        expect(
          await _backToMenu(t, gamepad: true),
          isTrue,
          reason: 'Back never reached the menu from ${_focused()}',
        );
        expect(find.byKey(detailPlayKey), findsNothing);
        expect(find.byKey(showPlayKey), findsNothing);
        services.music.pause();
        await t.pumpWidget(const SizedBox());
        await settle(t, 2);
      });
    }

    testWidgets('the player: arrows and gamepad B lead back to the menu', (
      t,
    ) async {
      setSurface(t, size, dpr: 2);
      final services = await _services();
      await t.pumpWidget(
        testApp(services, formFactor: FormFactor.tv, section: Section.movies),
      );
      await settle(t, 10);
      await t.tap(find.text('The Quiet Orbit').first);
      await settle(t, 12);
      // Gamepad A on «Play».
      await _key(t, LogicalKeyboardKey.gameButtonA);
      await settle(t, 10);
      expect(find.byType(PlayerScreen), findsOneWidget);
      await _walk(t, 7, screen);
      expect(
        await _backToMenu(t, gamepad: true),
        isTrue,
        reason: 'Back never reached the menu from ${_focused()}',
      );
      expect(find.byType(PlayerScreen), findsNothing);
      services.music.pause();
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });

    testWidgets('Home: Back returns to the start of a row, then the menu', (
      t,
    ) async {
      setSurface(t, size, dpr: 2);
      final services = await _services();
      await t.pumpWidget(testApp(services, formFactor: FormFactor.tv));
      await settle(t, 10);
      // DSN-065: the first screen, then the shelf under it.
      await _key(t, LogicalKeyboardKey.arrowDown);
      expect(_focused(), startsWith('tv-first-'));
      await _key(t, LogicalKeyboardKey.arrowDown);
      final first = FocusManager.instance.primaryFocus!;
      final start = first.rect.left;
      final row = TvFocus.rowOf(first.context!);
      expect(row, isNotNull, reason: 'a row under the hero');
      // Far enough for the row to scroll.
      await _key(t, LogicalKeyboardKey.arrowRight, times: 8);
      final moved = FocusManager.instance.primaryFocus!;
      expect(moved, isNot(same(first)));
      expect(row!.position.pixels, greaterThan(0));
      await _key(t, LogicalKeyboardKey.gameButtonB);
      expect(row.position.pixels, 0);
      // The card may have been built anew: the row is lazy.
      expect(FocusManager.instance.primaryFocus!.rect.left, closeTo(start, 1));
      await _key(t, LogicalKeyboardKey.gameButtonB);
      expect(_focused(), 'menu-home');
      services.music.pause();
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  });
}
