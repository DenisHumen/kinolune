// SPDX-License-Identifier: MPL-2.0
//
// «Просто посмотреть» (DSN-073, docs/design/tv-mode.md 10.9): whoever takes
// the last circle watches without leaving a trace, and cannot get past a PIN
// or out of the limits of a child that way.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_library.dart';
import 'package:kinolune/fakes/fake_profiles.dart';
import 'package:kinolune/integration/android_player.dart';
import 'package:kinolune/integration/library.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/profiles/profile_controller.dart';
import 'package:kinolune/screens/playback.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart' show PlayerScreen;
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

const _guest = ValueKey('profile-guest');
const _picker = ValueKey('profile-picker-start');

Future<(AppServices, FakeLibrary, FakePlayerEngine)> _services({
  required bool kid,
}) async {
  final engine = FakePlayerEngine(loadedDuration: const Duration(minutes: 40));
  final library = FakeLibrary.demo(scanStepDelay: Duration.zero);
  final s = await demoServices(
    library: library,
    preferences: MemoryPreferences(),
    profiles: FakeProfiles.demo(kidActive: kid),
    engineFactory: ({bool video = true}) => engine,
  );
  return (s, library, engine);
}

Future<void> _open(WidgetTester t, AppServices s, [FormFactor? ff]) async {
  setSurface(t, const Size(960, 540), dpr: 2);
  await t.pumpWidget(testApp(s, formFactor: ff ?? FormFactor.tv));
  await settle(t);
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('the last circle opens the app, a film leaves no trace', (
    t,
  ) async {
    final (s, library, engine) = await _services(kid: true);
    await _open(t, s);
    expect(find.byKey(_picker), findsOneWidget);
    await capture(t, 'dsn-073-guest');
    // Last: right of, or below, everybody.
    final people = [
      for (final p in s.profileControl.all)
        t.getRect(find.byKey(ValueKey('profile-pick-${p.id}'))),
    ];
    final circle = t.getRect(find.byKey(_guest));
    expect(
      people.every((r) => r.left < circle.left || r.top < circle.top - 1),
      isTrue,
    );
    await t.tap(find.byKey(_guest));
    await settle(t, 10);
    expect(find.byKey(_picker), findsNothing);
    expect(find.byType(AppShell), findsOneWidget);
    expect(s.profileControl.guest, isTrue);
    // Still the child, and the limits of the child.
    expect(s.profileControl.restricted, isTrue);

    const id = 'show-moonlit-bureau-s2e4';
    final item = (await library.item(id))!;
    final before = await library.progress(id);
    playVideo(
      t.element(find.byType(Scaffold).first),
      item,
      startPositionMs: 1000000,
    );
    await settle(t);
    expect(find.byType(PlayerScreen), findsOneWidget);
    for (var i = 0; i < 6; i++) {
      engine.advance(const Duration(seconds: 1));
      await t.pump(const Duration(seconds: 1));
    }
    engine.finish();
    await t.pump();
    final after = await library.progress(id);
    expect(
      (after?.positionMs, after?.updatedAt),
      (before?.positionMs, before?.updatedAt),
    );
    expect(s.handoff.playingItemId, isNull);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('a profile with a PIN has no such circle, nor has a phone', (
    t,
  ) async {
    final (s, _, _) = await _services(kid: false);
    expect(s.profileControl.active!.hasPin, isTrue);
    expect(s.profileControl.canBeGuest, isFalse);
    await _open(t, s);
    expect(find.byKey(_picker), findsOneWidget);
    expect(find.byKey(_guest), findsNothing);
    s.profileControl.watchAsGuest();
    expect(s.profileControl.guest, isFalse);
    expect(s.profileControl.pickerPending, isTrue);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);

    final (k, _, _) = await _services(kid: true);
    await _open(t, k, FormFactor.desktop);
    expect(find.byKey(_picker), findsOneWidget);
    expect(find.byKey(_guest), findsNothing);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('it ends when somebody is chosen, the same person too', (
    t,
  ) async {
    final (s, _, _) = await _services(kid: true);
    final ctl = s.profileControl..watchAsGuest();
    expect(ctl.guest, isTrue);
    expect(await ctl.switchTo(ctl.active!), PinCheck.ok);
    expect(ctl.guest, isFalse);

    ctl.watchAsGuest();
    // The limits of the child hold: the way to a grown-up asks for the PIN.
    final sam = ctl.all.firstWhere((p) => p.name == 'Sam');
    expect(ctl.needsFor(sam).parentPin, isTrue);
    expect(await ctl.switchTo(sam), PinCheck.wrong);
    expect(ctl.guest, isTrue);
    expect(await ctl.verifyParent('1234'), PinCheck.ok);
    expect(await ctl.switchTo(sam), PinCheck.ok);
    expect(ctl.guest, isFalse);
  });

  test('Media3 lost with the app says nothing about a guest', () async {
    final library = FakeLibrary.demo(scanStepDelay: Duration.zero);
    await restoreMedia3Progress(
      library,
      take: () async => (
        tag: '',
        state: <String, Object?>{'position_ms': 90000, 'duration_ms': 6000000},
      ),
    );
    expect(await library.progress(''), isNull);
  });
}
