// SPDX-License-Identifier: MPL-2.0
//
// DSN-063: which monitor the TV mode is shown on (docs/design/tv-mode.md
// 7.4). With KINOLUNE_SCREENSHOTS_DIR set the question goes there.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/preferences.dart';
import 'package:kinolune/tv_mode/entry/tv_displays.dart';
import 'package:kinolune/tv_mode/tv_mode.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

const _desk = TvDisplay(
  id: 'desk',
  name: 'DELL U2723QE',
  width: 3840,
  height: 2160,
  primary: true,
  current: true,
);
const _tele = TvDisplay(id: 'tv', name: 'LG TV', width: 1920, height: 1080);

class _Desk implements TvDisplays {
  _Desk(this.all);

  List<TvDisplay> all;
  final calls = <String>[];
  VoidCallback? changed;

  @override
  set onChanged(VoidCallback? changed) => this.changed = changed;

  @override
  Future<List<TvDisplay>> list() async => all;

  @override
  Future<bool> moveTo(String id) async {
    calls.add('move $id');
    return all.any((d) => d.id == id);
  }

  @override
  Future<void> back() async => calls.add('back');

  /// What the next start was told to be.
  final starts = <(bool, String?)>[];

  @override
  Future<void> startsIn({required bool on, String? display}) async =>
      starts.add((on, display));
}

void main() {
  setUpAll(loadAppFonts);
  final first = find.byKey(const ValueKey('tv-display-0'));
  final second = find.byKey(const ValueKey('tv-display-1'));

  test('the system is told how the app will start (UI-088)', () async {
    final desk = _Desk(const []);
    final preferences = MemoryPreferences();
    await preferences.write(Preferences.tvDisplay, 'tv');
    final mode = TvMode(
      preferences: preferences,
      supported: true,
      displays: desk,
    );
    await mode.load();
    await mode.setOnStart(true);
    await mode.setDisplay('desk');
    await mode.setOnStart(false);
    expect(desk.starts, [
      (false, 'tv'),
      (true, 'tv'),
      (true, 'desk'),
      (false, 'desk'),
    ]);
    mode.dispose();
  });

  Future<(TvMode, _Desk, MemoryPreferences)> open(
    WidgetTester t,
    List<TvDisplay> all, {
    String? chosen,
  }) async {
    setSurface(t, const Size(1440, 900));
    final desk = _Desk(all);
    final preferences = MemoryPreferences();
    if (chosen != null) preferences.values[Preferences.tvDisplay] = chosen;
    final mode = TvMode(
      preferences: preferences,
      supported: true,
      displays: desk,
      fullscreen: (on) async => desk.calls.add('full $on'),
    );
    await mode.load();
    final s = await demoServices(tvMode: mode);
    await t.pumpWidget(testApp(s, formFactor: FormFactor.desktop));
    await settle(t);
    return (mode, desk, preferences);
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await settle(t, 4);
  }

  testWidgets('several: asked once, then the window goes there and back', (
    t,
  ) async {
    final (mode, desk, preferences) = await open(t, [_desk, _tele]);
    mode.toggle();
    await settle(t, 20);
    expect(first, findsOneWidget);
    expect(second, findsOneWidget);
    expect(find.text('LG TV'), findsOneWidget);
    expect(find.text('1920 × 1080'), findsOneWidget);
    await capture(t, 'dsn-063-display');
    // Closed without an answer: nothing happens, and it asks again.
    await t.tapAt(const Offset(4, 4));
    await settle(t, 20);
    expect(first, findsNothing);
    expect(mode.on, isFalse);
    expect(desk.calls, isEmpty);

    mode.toggle();
    await settle(t, 20);
    await t.tap(second);
    await settle(t, 60);
    expect(mode.on, isTrue);
    expect(preferences.values[Preferences.tvDisplay], 'tv');
    // On the television first, then over all of it.
    expect(desk.calls, ['move tv', 'full true']);

    mode.toggle();
    await settle(t, 60);
    expect(desk.calls.skip(2), ['full false', 'back']);
    mode.toggle();
    await settle(t, 60);
    expect(first, findsNothing);
    expect(mode.on, isTrue);
    await close(t);
  });

  testWidgets('one monitor: no question', (t) async {
    final (mode, desk, _) = await open(t, [_desk]);
    mode.toggle();
    await settle(t, 60);
    expect(mode.on, isTrue);
    expect(desk.calls, ['full true']);
    await close(t);
  });

  testWidgets('switched off: the mode ends, the window is back', (t) async {
    final (mode, desk, _) = await open(t, [_desk, _tele], chosen: 'tv');
    mode.toggle();
    await settle(t, 60);
    expect(desk.calls, ['move tv', 'full true']);
    // Another monitor comes and goes: nothing.
    desk.changed!();
    await settle(t, 10);
    expect(mode.on, isTrue);
    desk.all = [_desk];
    desk.changed!();
    final word = find.text('The television is off: the TV mode is closed');
    for (var i = 0; i < 80 && word.evaluate().isEmpty; i++) {
      await settle(t, 1);
    }
    expect(word, findsOneWidget);
    await settle(t, 20);
    expect(mode.on, isFalse);
    expect(desk.calls.skip(2), ['full false', 'back']);
    await close(t);
  });

  testWidgets('DSN-073: a television that is switched on opens the mode', (
    t,
  ) async {
    final (mode, desk, _) = await open(t, [_desk], chosen: 'tv');
    desk.all = [_desk, _tele];
    desk.changed!();
    await settle(t, 60);
    expect(mode.on, isFalse, reason: 'nobody asked for it');
    desk.all = [_desk];
    await mode.setOpenOnDevice(true);
    await settle(t, 4);
    // The computer slept: every monitor was away for a moment.
    desk.all = [];
    desk.changed!();
    await settle(t, 4);
    desk.all = [_desk, _tele];
    desk.changed!();
    await settle(t, 60);
    expect(mode.on, isFalse, reason: 'it only woke up');
    // Another monitor is no television of the mode.
    desk.all = [_desk];
    desk.changed!();
    await settle(t, 4);
    desk.all = [_desk, const TvDisplay(id: 'second', width: 1, height: 1)];
    desk.changed!();
    await settle(t, 60);
    expect(mode.on, isFalse, reason: 'another monitor');
    desk.all = [...desk.all, _tele];
    desk.changed!();
    await settle(t, 60);
    expect(mode.on, isTrue);
    expect(desk.calls, ['move tv', 'full true']);
    await close(t);
  });

  testWidgets('not there today: the mode opens where the window is', (t) async {
    final (mode, desk, preferences) = await open(t, [_desk], chosen: 'tv');
    mode.toggle();
    await settle(t, 60);
    expect(mode.on, isTrue);
    expect(desk.calls, ['move tv', 'full true']);
    // Its own monitors change: the mode was never on the television.
    desk.changed!();
    await settle(t, 10);
    expect(mode.on, isTrue);
    // And the choice is kept for tomorrow.
    expect(preferences.values[Preferences.tvDisplay], 'tv');
    await close(t);
  });
}
