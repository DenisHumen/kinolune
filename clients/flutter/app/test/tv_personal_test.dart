// SPDX-License-Identifier: MPL-2.0
//
// DSN-072 (docs/design/tv-mode.md 10.8): what is in «Personal» stays there.
// Its frames light no page, are not on the idle screen and not on Home, and
// a library that locks takes them off the screen.

import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_personal_media.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/library/library_queries.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/theme/room.dart';
import 'package:kinolune/tv_mode/ambient/tv_ambient.dart';
import 'package:kinolune/tv_mode/tv_root.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

Finder _key(String k) => find.byKey(ValueKey(k));

void main() {
  testWidgets('nothing of it lights a page, idles or is on Home', (t) async {
    setSurface(t, const Size(960, 540));
    final personal = FakePersonalMedia.demo();
    final s = await demoServices(personal: personal);
    await t.pumpWidget(testApp(s, formFactor: FormFactor.tv));
    await settle(t);
    AppShellState shell() => t.state(find.byType(AppShell));
    final light = t.state<TvRootState>(find.byType(TvRoot)).light!;

    // What gives a page the light of a picture.
    final lamp = find.byType(KRoomSource);

    /// Frame by frame: the page asks for no picture.
    Future<void> dark() async {
      for (var i = 0; i < 20; i++) {
        await t.pump(const Duration(milliseconds: 16));
        expect(light.ask.art, isNull, reason: 'frame $i');
        expect(light.flight, isNull, reason: 'frame $i');
        expect(lamp, findsNothing, reason: 'frame $i');
      }
    }

    // Home is lit by a picture, so what follows says something.
    expect(lamp, findsWidgets);
    shell().select(Section.personal);
    await settle(t, 10);
    expect(shell().section, Section.personal);
    await dark();
    await t.tap(_key('personal-library-1'));
    await settle(t, 4);
    for (final c in '2468'.split('')) {
      await t.sendKeyEvent(
        LogicalKeyboardKey.findKeyByKeyId(0x30 + int.parse(c))!,
      );
    }
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await dark();
    expect(_key('personal-library-page-1'), findsOneWidget);

    final videos = [
      for (final l in await personal.libraries())
        if (!l.locked) ...await personal.videos(l.id),
    ];
    final names = {for (final v in videos) v.title};
    expect(names, contains('Дача, июль'));

    // The idle screen, even while the library is open.
    final idle = await tvAmbientTitles(
      LibraryQueries.forLibrary(s.library),
      math.Random(1),
      most: 1000,
    );
    expect(idle, isNotEmpty);
    expect({for (final i in idle) i.title}.intersection(names), isEmpty);

    // It locks: the page is gone in the same moment, and Home knows nothing.
    await personal.lockLibrary(1);
    await settle(t, 6);
    expect(_key('personal-library-page-1'), findsNothing);
    await dark();
    shell().select(Section.home);
    await settle(t, 10);
    expect(shell().section, Section.home);
    expect(lamp, findsWidgets);
    for (final n in names) {
      expect(find.text(n), findsNothing);
    }
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('DSN-073: no tab of the bar until the person wants one', (
    t,
  ) async {
    setSurface(t, const Size(960, 540), dpr: 2);
    final s = await demoServices(
      personal: FakePersonalMedia.demo(),
      preferences: MemoryPreferences()
        ..values[Preferences.profilesPickerOnStart] = 'false',
      profiles: FakeProfiles.demo(),
    );
    await t.pumpWidget(testApp(s, formFactor: FormFactor.tv));
    await settle(t);
    AppShellState shell() => t.state(find.byType(AppShell));
    expect(_key('tv-tab-personal'), findsNothing);

    // From the screen of the profiles, with the remote.
    await t.tap(_key('nav-tv-profile'));
    await settle(t, 10);
    await capture(t, 'dsn-073-profile-personal');
    for (var i = 0; i < 4 && !_onPersonal; i++) {
      await pressKey(t, LogicalKeyboardKey.arrowDown);
    }
    expect(_onPersonal, isTrue);
    await pressKey(t, LogicalKeyboardKey.select);
    await settle(t, 12);
    expect(_key('profile-picker'), findsNothing);
    expect(shell().section, Section.personal);
    // Open, it has its place in the bar; left, it is gone from there.
    expect(_key('tv-tab-personal'), findsOneWidget);
    shell().select(Section.home);
    await settle(t, 6);
    expect(_key('tv-tab-personal'), findsNothing);

    await s.tvMode.setPersonalTab(true);
    await settle(t, 4);
    expect(_key('tv-tab-personal'), findsOneWidget);
    await t.tap(_key('nav-tv-profile'));
    await settle(t, 10);
    expect(_key('profile-personal'), findsNothing);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });
}

bool get _onPersonal =>
    FocusManager.instance.primaryFocus?.context
        ?.findAncestorWidgetOfExactType<KFocusable>()
        ?.key ==
    const ValueKey('profile-personal');
