// SPDX-License-Identifier: MPL-2.0
//
// UI-025: the «Личные медиа» section. A locked library opens only with its
// PIN, its videos filter by stars and tags, a movie of the main library
// moves in and back, every library locks and the screen is covered when
// the app leaves the foreground. With KINOLUNE_SCREENSHOTS_DIR set the
// frames are written (in Russian) to docs/screenshots/progress/ui-025:
//   KINOLUNE_SCREENSHOTS_DIR=$PWD/../../../docs/screenshots/progress/ui-025 \
//     flutter test test/personal_media_test.dart

import 'dart:async';

import 'package:flutter/gestures.dart' show kSecondaryMouseButton;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/branding.dart';
import 'package:kinolune/fakes/fake_personal_media.dart';
import 'package:kinolune/integration/player.dart'
    show PlayRequest, PlayerScreen, SystemMediaSession;
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_library/pa_library.dart' show PersonalLock;

import 'support/test_app.dart';

final ru = lookupAppLocalizations(const Locale('ru'));

Future<void> _typePin(WidgetTester t, String pin) async {
  for (final c in pin.split('')) {
    await t.sendKeyEvent(
      LogicalKeyboardKey.findKeyByKeyId(0x30 + int.parse(c))!,
    );
  }
  await t.sendKeyEvent(LogicalKeyboardKey.enter);
  await settle(t, 4);
}

Finder _key(String k) => find.byKey(ValueKey(k));

/// Picks or drops [n] stars in the one chip of the rating (DSN-054).
Future<void> _stars(WidgetTester t, int n) async {
  await t.tap(_key('personal-stars'));
  await settle(t, 6);
  await t.tap(_key('personal-stars-$n'));
  await settle(t, 4);
  Navigator.of(t.element(_key('personal-stars-$n'))).pop();
  await settle(t, 6);
}

/// The menu of a video: a long press on it.
Future<void> _more(WidgetTester t, String tile) async {
  await t.ensureVisible(_key(tile));
  await settle(t, 2);
  await t.longPress(_key(tile));
  await settle(t, 6);
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('screenshots are forbidden only while the library is on screen '
      '(BUG-462)', (t) async {
    setSurface(t, const Size(390, 844), dpr: 2);
    const channel = MethodChannel('app.kinolune/device');
    final secure = <Object?>[];
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'secureWindow') secure.add(call.arguments);
      return null;
    });
    addTearDown(
      () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    final personal = FakePersonalMedia.demo();
    final made = await personal.createLibrary('Clips');
    final s = await demoServices(personal: personal);
    await t.pumpWidget(
      testApp(s, formFactor: FormFactor.phone, section: Section.personal),
    );
    await settle(t, 4);
    await t.ensureVisible(_key('personal-library-${made.id}'));
    await settle(t, 4);
    await t.tap(_key('personal-library-${made.id}'));
    await settle(t, 6);
    expect(_key('personal-library-page-${made.id}'), findsOneWidget);
    expect(secure, [true]);
    // Home: the library waits behind it.
    await t.tap(_key('nav-tab-0'));
    await settle(t, 6);
    expect(secure, [true, false]);
    await t.tap(_key('nav-tab-3'));
    await settle(t, 6);
    expect(_key('personal-library-page-${made.id}'), findsOneWidget);
    expect(secure, [true, false, true]);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
    expect(secure.last, isFalse);
  });

  testWidgets('after a wrong password the next one is typed at once '
      '(BUG-201)', (t) async {
    setSurface(t, const Size(1280, 800));
    final personal = FakePersonalMedia.demo();
    final made = await personal.createLibrary(
      'Home',
      lock: PersonalLock.password,
      secret: 'right-one',
    );
    await personal.lockLibrary(made.id);
    final s = await demoServices(personal: personal);
    await t.pumpWidget(testApp(s, section: Section.personal));
    await settle(t);
    await t.tap(_key('personal-library-${made.id}'));
    await settle(t, 4);
    bool typing() => t
        .state<EditableTextState>(
          find.descendant(
            of: _key('personal-password'),
            matching: find.byType(EditableText),
          ),
        )
        .widget
        .focusNode
        .hasFocus;
    expect(typing(), isTrue);
    await t.enterText(_key('personal-password'), 'wrong-one');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await settle(t, 4);
    expect(find.text('Wrong password'), findsOneWidget);
    expect(typing(), isTrue);
    await t.enterText(_key('personal-password'), 'right-one');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await settle(t, 4);
    expect(_key('personal-library-page-${made.id}'), findsOneWidget);
    // BUG-226: nothing to search, sort or filter in an empty library.
    expect(_key('personal-search'), findsNothing);
    expect(_key('personal-sort'), findsNothing);
    expect(_key('personal-filters'), findsNothing);
  });

  testWidgets('a screen reader hears a video as one button (BUG-312)', (
    t,
  ) async {
    final handle = t.ensureSemantics();
    setSurface(t, const Size(1280, 800));
    final personal = FakePersonalMedia.demo();
    final s = await demoServices(personal: personal);
    await t.pumpWidget(testApp(s, section: Section.personal));
    await settle(t);
    await t.tap(_key('personal-library-1'));
    await settle(t, 4);
    await _typePin(t, '2468');
    await settle(t, 4);
    final tiles = [
      for (final k in ['personal-video', 'personal-continue'])
        for (var id = 1; id < 40; id++)
          if (_key('$k-$id').evaluate().isNotEmpty)
            t.getSemantics(_key('$k-$id')),
    ];
    expect(tiles, isNotEmpty);
    for (final n in tiles) {
      expect(
        n,
        isSemantics(isButton: true, isImage: false, hasTapAction: true),
      );
      expect(n.label, isNot(contains('★★')));
    }
    expect(tiles.map((n) => n.label), contains(contains('5 ★')));
    expect(tiles.map((n) => n.label), contains(contains('% watched')));
    handle.dispose();
  });

  testWidgets('a locked library opens only with its PIN', (t) async {
    setSurface(t, const Size(1280, 800));
    final personal = FakePersonalMedia.demo();
    final s = await demoServices(personal: personal);
    await t.pumpWidget(testApp(s, section: Section.personal));
    await settle(t);
    expect(_key('personal-library-1'), findsOneWidget);
    expect(find.text('Locked'), findsOneWidget);

    await t.tap(_key('personal-library-1'));
    await settle(t, 4);
    expect(_key('pin-dialog'), findsOneWidget);
    await _typePin(t, '1111');
    // Wrong: the pad stays, the library stays closed.
    expect(_key('pin-dialog'), findsOneWidget);
    expect(_key('personal-library-page-1'), findsNothing);
    await _typePin(t, '2468');
    expect(_key('pin-dialog'), findsNothing);
    expect(_key('personal-library-page-1'), findsOneWidget);
    expect(find.text('Дача, июль'), findsOneWidget);
    // UI-033: also in the library's «Продолжить» row.
    expect(find.text('Выпускной'), findsWidgets);

    expect(_key('personal-search'), findsOneWidget);
    // Five stars only, then the tag.
    await _stars(t, 5);
    // BUG-460: the chip says what its number means.
    expect(find.bySemanticsLabel('Rating: 5 ★'), findsOneWidget);
    await settle(t, 4);
    expect(find.text('Дача, июль'), findsOneWidget);
    expect(find.text('Аня — 5 лет'), findsOneWidget);
    expect(find.text('Море 2025'), findsNothing);
    await t.tap(_key('personal-tag-аня'));
    await settle(t, 4);
    expect(find.text('Аня — 5 лет'), findsOneWidget);
    expect(find.text('Дача, июль'), findsNothing);

    // "Lock" closes it at once.
    await t.tap(_key('personal-lock-now'));
    await settle(t, 4);
    expect(_key('personal-library-page-1'), findsNothing);
    expect(find.text('Locked'), findsOneWidget);
  });

  testWidgets('too many wrong PINs: the pad says how long to wait '
      '(BUG-331)', (t) async {
    setSurface(t, const Size(1280, 800));
    final personal = FakePersonalMedia.demo();
    final s = await demoServices(personal: personal);
    await t.pumpWidget(testApp(s, section: Section.personal));
    await settle(t);
    await t.tap(_key('personal-library-1'));
    await settle(t, 4);
    await _typePin(t, '1111');
    expect(_key('pin-error'), findsOneWidget);
    for (var i = 0; i < 4; i++) {
      await _typePin(t, '1111');
    }
    expect(_key('pin-locked'), findsOneWidget);
    // The right PIN has to wait too, and closing the pad does not help.
    await _typePin(t, '2468');
    expect(_key('personal-library-page-1'), findsNothing);
    await t.tap(find.text('Cancel'));
    await settle(t, 4);
    await t.tap(_key('personal-library-1'));
    await settle(t, 4);
    expect(_key('pin-locked'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('going to the background locks and covers', (t) async {
    setSurface(t, const Size(1280, 800));
    final personal = FakePersonalMedia.demo();
    final s = await demoServices(personal: personal);
    await t.pumpWidget(testApp(s, section: Section.personal));
    await settle(t);
    await t.tap(_key('personal-library-1'));
    await settle(t, 4);
    await _typePin(t, '2468');
    expect(_key('personal-library-page-1'), findsOneWidget);

    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await settle(t, 2);
    expect(_key('personal-privacy-cover'), findsOneWidget);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await settle(t, 4);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle(t, 4);
    expect(_key('personal-privacy-cover'), findsNothing);
    // Locked again: the library page is gone, the list says so.
    expect(_key('personal-library-page-1'), findsNothing);
    expect((await personal.libraries()).first.locked, isTrue);
  });

  // BUG-267: what a library opened over the app goes with it.
  Future<FakePersonalMedia> openFamily(WidgetTester t) async {
    setSurface(t, const Size(1280, 800));
    final personal = FakePersonalMedia.demo();
    final s = await demoServices(personal: personal);
    await t.pumpWidget(testApp(s, section: Section.personal));
    await settle(t);
    await t.tap(_key('personal-library-1'));
    await settle(t, 4);
    await _typePin(t, '2468');
    return personal;
  }

  testWidgets('a playing video closes when its library locks', (t) async {
    final personal = await openFamily(t);
    final sea = (await personal.videos(1))
        .firstWhere((v) => v.title == 'Море 2025');
    await t.tap(_key('personal-continue-${sea.fileId}'));
    await settle(t, 6);
    expect(find.byType(PlayerScreen), findsOneWidget);

    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await settle(t, 2);
    expect(_key('personal-privacy-cover'), findsOneWidget);
    expect(find.byType(PlayerScreen), findsOneWidget);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await settle(t, 4);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle(t, 6);
    expect(find.byType(PlayerScreen), findsNothing);
    expect(_key('personal-library-page-1'), findsNothing);
    expect(_key('personal-privacy-cover'), findsNothing);
  });

  // PLAY-APL-014: the window of iOS stays over the home screen, so a video
  // behind a PIN gets none.
  testWidgets('a video behind a lock has no window of iOS', (t) async {
    final personal = await openFamily(t);
    final sea = (await personal.videos(1))
        .firstWhere((v) => v.title == 'Море 2025');
    await t.tap(_key('personal-continue-${sea.fileId}'));
    await settle(t, 6);
    final pip = t.widget<PlayerScreen>(find.byType(PlayerScreen)).pip!;
    expect(pip.enabled, isFalse);
    expect(pip.overApp, isFalse);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  // BUG-267: App Lock is off here. The phone locks, the library with it, and
  // no frame comes that would take the player and its card away.
  testWidgets('the system never has the name of a video behind a lock', (
    t,
  ) async {
    final personal = await openFamily(t);
    final sea = (await personal.videos(1))
        .firstWhere((v) => v.title == 'Море 2025');
    await t.tap(_key('personal-continue-${sea.fileId}'));
    await settle(t, 6);
    final playing = SystemMediaSession.instance.active!;
    expect(playing.info!.title, sea.title);
    expect(playing.info!.outsideName, kAppName);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  }, variant: TargetPlatformVariant.all());

  testWidgets('the sheet of a video closes when its library locks', (t) async {
    final personal = await openFamily(t);
    final sea = (await personal.videos(1))
        .firstWhere((v) => v.title == 'Море 2025');
    // DSN-054: its menu opens with a long press.
    await t.longPress(_key('personal-continue-${sea.fileId}'));
    await settle(t, 6);
    expect(_key('personal-video-tags'), findsOneWidget);
    await personal.lockAll();
    await settle(t, 6);
    expect(_key('personal-video-tags'), findsNothing);
    expect(_key('personal-library-page-1'), findsNothing);
  });

  testWidgets('a video of a library without a lock stays', (t) async {
    setSurface(t, const Size(1280, 800));
    final personal = FakePersonalMedia.demo();
    final s = await demoServices(personal: personal);
    await t.pumpWidget(testApp(s, section: Section.personal));
    await settle(t);
    await t.tap(_key('personal-library-2'));
    await settle(t, 4);
    final video = (await personal.videos(2)).first;
    await t.ensureVisible(_key('personal-video-${video.fileId}'));
    await t.tap(_key('personal-video-${video.fileId}'));
    await settle(t, 6);
    await personal.lockAll();
    await settle(t, 6);
    expect(find.byType(PlayerScreen), findsOneWidget);
    final playing = SystemMediaSession.instance.active!.info!;
    expect(playing.title, video.title);
    expect(playing.outsideName, isNull);
  });

  testWidgets('a video that cannot be played says why, then offers the '
      'music a film paused (UI-076)', (t) async {
    setSurface(t, const Size(1280, 800));
    final personal = FakePersonalMedia.demo()..playable = false;
    final s = await demoServices(personal: personal);
    await t.pumpWidget(testApp(s, section: Section.personal));
    await settle(t);
    await t.tap(_key('personal-library-2'));
    await settle(t, 4);
    unawaited(
      s.music.play([
        const PlayRequest(uri: 'file:///a.flac', itemId: 'a', title: 'a'),
      ]),
    );
    await settle(t, 2);
    expect(s.music.pauseForVideo(), isTrue);
    final video = (await personal.videos(2)).first;
    await t.ensureVisible(_key('personal-video-${video.fileId}'));
    await t.tap(_key('personal-video-${video.fileId}'));
    await settle(t, 6);
    final l = AppLocalizations.of(t.element(find.byType(AppShell)));
    expect(find.byType(PlayerScreen), findsNothing);
    expect(find.text(l.personalCannotPlay), findsOneWidget);
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(seconds: 1));
    }
    await settle(t, 4);
    expect(_key('music-resume-offer'), findsOneWidget);
    await t.tap(_key('music-resume'));
    await settle(t, 4);
    expect(s.music.playing, isTrue);
    s.music.pause();
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('a movie moves into personal media and back', (t) async {
    setSurface(t, const Size(1280, 800));
    final moves = <(String, bool)>[];
    final personal = FakePersonalMedia.demo(
      onMove: (id, to) => moves.add((id, to)),
    );
    final s = await demoServices(personal: personal);
    final movie = (await s.library.movies().first).first;
    personal.titleOf = (_) => movie.title;
    await t.pumpWidget(testApp(s, section: Section.movies));
    await settle(t);
    final poster = find.descendant(
      of: find.byKey(ValueKey(movie.id)),
      matching: find.byType(KFocusable),
    );
    await t.tap(poster.first, buttons: kSecondaryMouseButton);
    await settle(t, 4);
    await openMenuMore(t);
    await t.tap(_key('item-menu-personal'));
    await settle(t, 4);
    // Two libraries: choose the one without a lock.
    await t.tap(_key('personal-target-2'));
    await settle(t, 4);
    expect(moves, [(movie.id, true)]);
    expect(find.text('Moved to “Домашнее видео”'), findsOneWidget);
    // Let the snack bar go before the bottom sheet opens over it.
    await settle(t, 60);

    final shell = t.state<AppShellState>(find.byType(AppShell));
    shell.select(Section.personal);
    await settle(t);
    await t.tap(_key('personal-library-2'));
    await settle(t, 4);
    final video = (await personal.videos(2)).firstWhere((v) => v.moved);
    expect(find.text(movie.title), findsWidgets);
    await _more(t, 'personal-video-${video.fileId}');
    await settle(t, 4);
    await t.ensureVisible(_key('personal-video-move-back'));
    await settle(t, 2);
    await t.tap(_key('personal-video-move-back'));
    await settle(t, 4);
    expect(moves, [(movie.id, true), (movie.id, false)]);
    expect((await personal.videos(2)).where((v) => v.moved), isEmpty);
  });

  // UI-034, ADR-0099: no content type to pick when a source is added.
  testWidgets('the add form asks nothing about the content', (t) async {
    setSurface(t, const Size(1280, 800));
    final personal = FakePersonalMedia.demo();
    final s = await demoServices(personal: personal);
    await t.pumpWidget(testApp(s, section: Section.settings));
    await settle(t);
    await t.tap(find.text('Add source').first);
    await settle(t, 6);
    await t.tap(find.text('Folder on this device').first);
    await settle(t, 6);
    expect(_key('source-content'), findsNothing);
    expect(find.text('Personal media'), findsNothing);
  });

  for (final (name, ff, size, dpr) in <(String, FormFactor, Size, double)>[
    ('desktop', FormFactor.desktop, const Size(1280, 800), 1),
    ('phone', FormFactor.phone, const Size(390, 844), 2),
  ]) {
    testWidgets('screenshots on $name', (t) async {
      setSurface(t, size, dpr: dpr);
      final personal = FakePersonalMedia.demo();
      final s = await demoServices(personal: personal);
      s.locale.value = const Locale('ru');
      await t.pumpWidget(testApp(s, formFactor: ff, section: Section.personal));
      await settle(t);
      expect(find.text(ru.personalTitle), findsWidgets);
      await capture(t, '01-libraries-$name');

      await t.tap(_key('personal-library-1'));
      await settle(t, 4);
      await capture(t, '02-pin-$name');
      await _typePin(t, '2468');
      await settle(t, 4);
      await capture(t, '03-library-$name');

      final first = (await personal.videos(1)).first;
      await _more(t, 'personal-video-${first.fileId}');
      await settle(t, 4);
      await capture(t, '04-video-actions-$name');
      await t.tapAt(const Offset(5, 5));
      await settle(t, 10);

      if (name == 'desktop') {
        // The filters go away with the page: back to its top.
        await t.drag(find.byType(CustomScrollView).last, const Offset(0, 900));
        await settle(t, 4);
        await _stars(t, 5);
        await capture(t, '05-filter-stars-$name');
        await t.tap(_key('personal-menu'));
        await settle(t, 4);
        await t.tap(find.text(ru.personalChangeLock));
        await settle(t, 4);
        await t.tap(find.text(ru.personalLockPassword));
        await settle(t, 4);
        await capture(t, '06-lock-password-$name');
      }
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }
}
