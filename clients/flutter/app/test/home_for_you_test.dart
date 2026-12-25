// SPDX-License-Identifier: MPL-2.0
//
// DSN-018: the row «Для вас сейчас» of Home. Its reason and that of a card,
// «Не интересно» with «Отменить» by a finger, a mouse and a remote, nothing
// on Home moves when the row comes late, the switch, the profiles, and what
// the player tells the journal.

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/integration/android_player.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/integration/player.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/profiles/profile_controller.dart';
import 'package:kinolune/screens/home_screen.dart';
import 'package:kinolune/screens/playback.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/undo_snack.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/testing.dart';

import 'support/fake_for_you.dart';
import 'support/test_app.dart';

Finder _key(String k) => find.byKey(ValueKey(k));
final _row = _key('home-for-you');

/// Home itself, also under another page.
final _home = find.byType(HomeScreen, skipOffstage: false);
Finder _in(Finder f) => find.descendant(of: _row, matching: f);
Finder _text(String s) => _in(find.text(s));

Finder _card(String id) => _key('for-you-$id');
List<String> _shown(AppServices s) => [
  for (final i in s.forYou.row.items) i.item.id,
];

const _common = 'По вечерам вы часто смотрите комедии';
const _director = 'Вы досмотрели 3 фильма, где режиссёр — Agnes Varda';

Future<(AppServices, ForYouLibrary)> _pump(
  WidgetTester t, {
  FormFactor ff = FormFactor.desktop,
  Size size = const Size(1280, 800),
  LibraryProfiles? profiles,
  void Function(ForYouLibrary)? prepare,
}) async {
  setSurface(t, size);
  final library = ForYouLibrary();
  prepare?.call(library);
  final s = await demoServices(library: library, profiles: profiles);
  await s.setLocale(const Locale('ru'));
  await t.pumpWidget(testApp(s, formFactor: ff));
  await settle(t, 8);
  return (s, library);
}

Future<void> _show(WidgetTester t) async {
  await scrollHomeTo(t, _row);
  await Scrollable.ensureVisible(t.element(_row), alignment: .5);
  await settle(t, 4);
}

Future<void> _end(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

/// The node of a card the remote stops at.
FocusNode _node(WidgetTester t, String id) =>
    t.widget<Focus>(_card(id)).focusNode!.traversalDescendants.first;

void main() {
  setUpAll(loadAppFonts);

  testWidgets('the row says why, and why each card', (t) async {
    final (s, _) = await _pump(t);
    await _show(t);
    expect(_text('Для вас сейчас'), findsOneWidget);
    expect(_text(_common), findsOneWidget);
    final height = t.getSize(_row).height;

    final ids = _shown(s);
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    Future<void> over(String id) async {
      await mouse.moveTo(t.getTopLeft(_card(id)) + const Offset(40, 60));
      await settle(t, 5);
    }

    await over(ids[0]);
    expect(_text(_director), findsOneWidget);
    expect(_text(_common), findsNothing);
    // Nothing is proven about this one: nothing is said.
    await over(ids[1]);
    expect(_text(_director), findsNothing);
    expect(_text(_common), findsNothing);
    expect(t.getSize(_row).height, height);
    await mouse.moveTo(Offset.zero);
    await settle(t, 5);
    expect(_text(_common), findsOneWidget);
    await _end(t);
  });

  testWidgets('a screen reader hears the reason with the title', (t) async {
    final handle = t.ensureSemantics();
    final (s, _) = await _pump(t);
    await _show(t);
    final first = s.forYou.row.items.first.item.title;
    expect(
      _in(find.bySemanticsLabel(RegExp('^$first, $_director'))),
      findsOneWidget,
    );
    await _end(t);
    handle.dispose();
  });

  testWidgets('a row that comes late moves nothing in sight', (t) async {
    final slow = Completer<void>();
    // Tall: the place of the row is on the first screen.
    final (s, _) = await _pump(
      t,
      size: const Size(1280, 1600),
      prepare: (l) => l.slow = slow,
    );
    expect(t.getSize(_row).height, 0);
    final below = t.getTopLeft(_key('home-shelves-recent'));
    slow.complete();
    await settle(t, 6);
    expect(t.getSize(_row).height, 0);
    expect(t.getTopLeft(_key('home-shelves-recent')), below);

    // Another section and back: it is there.
    final shell = t.state<AppShellState>(find.byType(AppShell));
    shell.select(Section.movies);
    await settle(t, 4);
    shell.select(Section.home);
    await settle(t, 4);
    expect(t.getSize(_row).height, greaterThan(0));
    expect(_shown(s), isNotEmpty);
    await _end(t);
  });

  testWidgets('below the screen it takes its place at once', (t) async {
    final slow = Completer<void>();
    await _pump(t, size: const Size(1280, 700), prepare: (l) => l.slow = slow);
    slow.complete();
    await settle(t, 6);
    await _show(t);
    expect(_text('Для вас сейчас'), findsOneWidget);
    await _end(t);
  });

  testWidgets('mouse: «Не интересно» and «Отменить»', (t) async {
    final (s, library) = await _pump(t);
    await _show(t);
    final before = _shown(s);
    await t.tap(_card(before[0]), buttons: kSecondaryMouseButton);
    await settle(t, 6);
    // The reason stands over what sends the title away.
    expect(find.text(_director), findsWidgets);
    await t.tap(_key('item-menu-notInterested'));
    await settle(t, 8);
    expect(library.calls, contains('hide ${before[0]}'));
    expect(_card(before[0]), findsNothing);
    expect(find.text('Больше не предложим'), findsOneWidget);
    await t.tap(_key('snack-undo'));
    await settle(t, 8);
    expect(_shown(s), before);
    expect(library.hidden, isEmpty);
    await _end(t);
  });

  testWidgets('finger: a long press, «Меньше похожего»', (t) async {
    final (s, library) = await _pump(
      t,
      ff: FormFactor.phone,
      size: const Size(390, 844),
    );
    await _show(t);
    expect(_text(_common), findsOneWidget);
    final id = _shown(s).first;
    await t.longPress(_card(id));
    await settle(t, 6);
    expect(find.text(_director), findsOneWidget);
    await t.tap(_key('item-menu-lessLikeThis'));
    await settle(t, 8);
    expect(library.calls, contains('less like $id'));
    expect(_shown(s), isNot(contains(id)));
    await _end(t);
  });

  testWidgets('remote: «Отменить» stands where the card was', (t) async {
    final (s, library) = await _pump(
      t,
      ff: FormFactor.tv,
      size: const Size(960, 540),
    );
    await _show(t);
    final before = _shown(s);
    Future<void> away(String id) async {
      _node(t, id).requestFocus();
      await settle(t, 3);
      await t.sendKeyEvent(LogicalKeyboardKey.contextMenu);
      await settle(t, 6);
      final entry = t.element(
        find
            .descendant(
              of: _key('item-menu-notInterested'),
              matching: find.byType(Text),
            )
            .first,
      );
      Focus.of(entry).requestFocus();
      await settle(t, 2);
      await pressKey(t, LogicalKeyboardKey.select);
      await settle(t, 8);
    }

    await away(before[1]);
    expect(library.hidden, {before[1]});
    expect(_key('for-you-undo'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
    // It has the focus: OK takes the title back.
    await pressKey(t, LogicalKeyboardKey.select);
    await settle(t, 6);
    expect(_shown(s), before);
    expect(_key('for-you-undo'), findsNothing);
    expect(_node(t, before[1]).hasFocus, isTrue);

    // Left alone it goes, and the next card has the focus.
    await away(before[1]);
    await t.pump(kUndoSnackDuration);
    await settle(t, 4);
    expect(_key('for-you-undo'), findsNothing);
    expect(_shown(s)[1], before[2]);
    expect(_node(t, before[2]).hasFocus, isTrue);
    await _end(t);
  });

  for (final (ff, size) in [
    (FormFactor.phone, const Size(360, 740)),
    (FormFactor.tv, const Size(960, 540)),
  ]) {
    testWidgets('${ff.name}: the largest text fits', (t) async {
      t.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      await _pump(
        t,
        ff: ff,
        size: size,
        prepare: (l) => l.common = const ForYouReason(
          ForYouReasonKind.time,
          genre: 'documentary',
          dayPart: ForYouDayPart.evening,
          days: ForYouDays.weekends,
        ),
      );
      await _show(t);
      expect(_in(find.textContaining('документалистику')), findsOneWidget);
      expect(t.takeException(), isNull);
      await _end(t);
    });
  }

  testWidgets('what was on the screen for a second is counted once', (t) async {
    final (_, library) = await _pump(t);
    await _show(t);
    await t.pump(const Duration(seconds: 2));
    final seen = library.calls.where((c) => c.startsWith('shown')).toList();
    expect(seen, hasLength(1));
    await t.pump(const Duration(seconds: 3));
    expect(library.calls.where((c) => c.startsWith('shown')), hasLength(1));
    await _end(t);
  });

  testWidgets('a title watched meanwhile leaves the row', (t) async {
    final (s, library) = await _pump(t);
    await _show(t);
    final id = _shown(s)[1];
    await library.saveProgress(
      Progress(
        itemId: id,
        positionMs: 600000,
        durationMs: 6000000,
        updatedAt: DateTime(2031),
      ),
    );
    await settle(t, 6);
    expect(_shown(s), isNot(contains(id)));
    await _end(t);
  });

  testWidgets('what became personal is not named any more', (t) async {
    final (s, library) = await _pump(
      t,
      prepare: (l) => l.common = const ForYouReason(
        ForYouReasonKind.becauseOf,
        name: 'Tin Moon',
        about: ['gone-to-personal'],
      ),
    );
    await _show(t);
    expect(_text('Вы досмотрели «Tin Moon»'), findsOneWidget);
    final before = _shown(s);
    // The library says that something changed; the row stays in sight.
    await library.saveProgress(
      Progress(
        itemId: 'movie-the-quiet-orbit',
        positionMs: 700000,
        durationMs: 6000000,
        updatedAt: DateTime(2031),
      ),
    );
    await settle(t, 6);
    expect(_text('Вы досмотрели «Tin Moon»'), findsNothing);
    expect(_shown(s), before);
    await _end(t);
  });

  for (final only in [false, true]) {
    testWidgets('remote: back from a watched card '
        '${only ? 'that was the last' : 'to its place'}', (t) async {
      final (s, library) = await _pump(
        t,
        ff: FormFactor.tv,
        size: const Size(960, 540),
      );
      await _show(t);
      if (only) {
        library.offered = [s.forYou.row.items[1].item];
        s.forYou
          ..changed()
          ..mayChange = null
          ..opened();
        await settle(t, 6);
        await _show(t);
      }
      final before = _shown(s);
      final id = before[only ? 0 : 1];
      _node(t, id).requestFocus();
      await settle(t, 3);
      await pressKey(t, LogicalKeyboardKey.select);
      await settle(t, 8);
      expect(ModalRoute.of(t.element(_home))!.isCurrent, isFalse);
      library.offered = [
        for (final i in s.forYou.row.items)
          if (i.item.id != id) i.item,
      ];
      await library.saveProgress(
        Progress(
          itemId: id,
          positionMs: 600000,
          durationMs: 6000000,
          updatedAt: DateTime(2031),
        ),
      );
      await settle(t, 6);
      Navigator.of(t.element(_home)).pop();
      await settle(t, 10);
      expect(_shown(s), isNot(contains(id)));
      final focus = FocusManager.instance.primaryFocus!;
      expect(focus, isNot(isA<FocusScopeNode>()));
      if (only) {
        // The row is gone; its neighbour, not the top of Home or the menu.
        expect(focus.rect.top, inInclusiveRange(0, 540));
        expect(Scrollable.of(focus.context!).axisDirection, isNotNull);
      } else {
        expect(_node(t, before[2]).hasFocus, isTrue);
        await pressKey(t, LogicalKeyboardKey.arrowRight);
        await settle(t, 3);
        expect(_node(t, before[3]).hasFocus, isTrue);
      }
      await _end(t);
    });
  }

  testWidgets('a wrong PIN changes nothing', (t) async {
    final (s, _) = await _pump(t, profiles: FakeProfiles.demo());
    final sam = s.profileControl.all.firstWhere((p) => p.name == 'Sam');
    expect(await s.profileControl.switchTo(sam), PinCheck.ok);
    s.forYou.closed();
    await settle(t, 6);
    final before = _shown(s);
    expect(before, isNotEmpty);
    final alex = s.profileControl.all.firstWhere((p) => p.name == 'Alex');
    expect(await s.profileControl.switchTo(alex, pin: '9999'), PinCheck.wrong);
    await settle(t, 6);
    expect(_shown(s), before);
    await _end(t);
  });

  testWidgets('Media3 tells the journal where it began and ended', (t) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const media3 = MethodChannel('pa_player_android');
    messenger.setMockMethodCallHandler(
      media3,
      (call) async => switch (call.method) {
        'chooseEngine' => '{"engine":"media3"}',
        'open' => '{"loaded":true,"position_ms":1500000,"duration_ms":6000000}',
        _ => null,
      },
    );
    addTearDown(() => messenger.setMockMethodCallHandler(media3, null));
    final (s, library) = await _pump(
      t,
      ff: FormFactor.phone,
      size: const Size(390, 844),
    );
    s.androidPlayer.value = AndroidPlayer.media3;
    final item = s.forYou.row.items.first.item;
    library.calls.clear();
    await playVideo(t.element(_home), item, startPositionMs: 300000);
    await settle(t, 6);
    expect(find.byType(PlayerScreen), findsNothing);
    expect(library.calls.where((c) => c.contains(' ')).take(3), [
      'begin ${item.id} 300',
      'report 1 1500',
      'end 1 1500',
    ]);
    await _end(t);
  });

  for (final knownFirst in [true, false]) {
    testWidgets(
      'files opened together: only the ${knownFirst ? 'first' : 'last'} '
      'is a title',
      (t) async {
        final engines = <FakePlayerEngine>[];
        setSurface(t, const Size(1280, 800));
        final library = ForYouLibrary();
        final s = await demoServices(
          library: library,
          engineFactory: ({bool video = true}) {
            final e = FakePlayerEngine(
              loadedDuration: const Duration(minutes: 100),
            );
            if (video) engines.add(e);
            return e;
          },
        );
        await t.pumpWidget(testApp(s));
        await settle(t, 8);
        final item = (await library.movies().first).first;
        final known = OpenedFile(item.filePath, item: item);
        const other = OpenedFile('/elsewhere/holiday.mkv');
        library.calls.clear();
        List<String> told() => [
          for (final c in library.calls)
            if (c.startsWith('begin') || c.startsWith('end'))
              c.split(' ').first,
        ];
        void plays(int minute) => t
            .widget<PlayerScreen>(find.byType(PlayerScreen))
            .onProgress(minute * 60000, 6000000);
        unawaited(
          playOpenedFiles(
            t.element(_home),
            knownFirst ? [known, other] : [other, known],
          ),
        );
        await settle(t, 6);
        plays(20);
        await settle(t, 2);
        expect(told(), knownFirst ? ['begin'] : isEmpty);
        engines.last.finish();
        await settle(t, 3);
        await t.tap(_key('up-next-play'));
        await settle(t, 4);
        // The title ends when the other file starts.
        if (knownFirst) expect(told(), ['begin', 'end']);
        engines.last.emit(
          (e) => e.copyWith(position: const Duration(minutes: 3)),
        );
        // The player tells every second.
        await t.pump(const Duration(seconds: 2));
        await settle(t, 4);
        Navigator.of(t.element(find.byType(PlayerScreen))).pop();
        await settle(t, 6);
        expect(told(), ['begin', 'end']);
        await _end(t);
      },
    );
  }

  testWidgets('switched off there is no row', (t) async {
    final (s, library) = await _pump(t);
    await s.setRecommendationsEnabled(false);
    expect(library.on, isFalse);
    expect(_shown(s), isEmpty);
    await scrollHomeTo(t, _key('home-shelves-recent'));
    expect(find.text('Для вас сейчас'), findsNothing);
    await _end(t);
  });

  for (final on in [true, false]) {
    testWidgets('the player ${on ? 'tells' : 'tells nothing to'} the journal', (
      t,
    ) async {
      final (s, library) = await _pump(t);
      if (!on) await s.setRecommendationsEnabled(false);
      library.calls.clear();
      await t.tap(_key('home-hero-play'));
      await settle(t, 6);
      final player = t.widget<PlayerScreen>(find.byType(PlayerScreen));
      player.onProgress(1200000, 6000000);
      player.onProgress(1201000, 6000000);
      await settle(t, 2);
      Navigator.of(t.element(find.byType(PlayerScreen))).pop();
      await settle(t, 8);
      final plays = library.calls.where((c) => !c.startsWith('shown'));
      if (on) {
        expect(plays.first, startsWith('begin movie-the-quiet-orbit'));
        expect(plays.last, startsWith('end 1'));
      } else {
        expect(plays, isEmpty);
      }
      await _end(t);
    });
  }

  testWidgets('a child never sees the row of a parent', (t) async {
    final profiles = FakeProfiles.demo();
    final (s, library) = await _pump(t, profiles: profiles);
    s.profileControl.dismissPicker();
    await settle(t, 4);
    final adult = _shown(s);
    expect(adult, isNotEmpty);

    // What the core would offer a child: something else, and late.
    final kids = (await library.shows().first).take(4).toList();
    final slow = library.slow = Completer();
    library.offered = kids;
    final mia = s.profileControl.all.firstWhere((p) => p.isKid);
    final switched = s.profileControl.switchTo(mia);
    await settle(t, 4);
    await switched;
    expect(_shown(s), isEmpty);
    slow.complete();
    await settle(t, 6);
    // The new row waits until Home is opened again, or is in place: in any
    // case it holds only what the child may see.
    expect(adult.toSet().intersection(_shown(s).toSet()), isEmpty);
    s.forYou.closed();
    // Its own switch does not touch the parent's.
    await s.setRecommendationsEnabled(false);
    expect(library.on, isFalse);
    expect(await s.preferences.read('recommendations_enabled_default'), isNull);
    await _end(t);
  });
}
