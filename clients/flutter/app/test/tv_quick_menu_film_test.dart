// SPDX-License-Identifier: MPL-2.0
//
// DSN-064: the quick menu over a film (docs/design/tv-mode.md 10.10, 12.2).

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/playback.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/tv_mode/pad_actions.dart';
import 'package:kinolune/tv_mode/tv_root.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart'
    show OsdPanel, PlayerScreen, PlayerScreenState;
import 'package:pa_player/testing.dart';

import 'support/test_app.dart' hide pressKey;

final _menu = find.byKey(const ValueKey('tv-quick-menu'));
Finder _key(String k) => find.byKey(ValueKey(k));

PlayerScreenState _player(WidgetTester t) => t.state(find.byType(PlayerScreen));

void main() {
  setUpAll(loadAppFonts);

  /// A film of the demo library plays in the TV mode of a computer.
  Future<(AppServices, FakePlayerEngine)> film(WidgetTester t) async {
    setSurface(t, const Size(1920, 1080), dpr: 1);
    final engine = FakePlayerEngine(
      loadedDuration: const Duration(minutes: 52),
    );
    final s = await demoServices(
      engineFactory: ({bool video = true}) => engine,
    );
    await s.tvMode.load();
    await t.pumpWidget(testApp(s, formFactor: FormFactor.desktop));
    await settle(t);
    s.tvMode.set(true);
    await settle(t);
    final item = (await s.library.item('movie-harbor-lights'))!;
    playVideo(t.element(find.byType(Scaffold).first), item);
    await settle(t, 30);
    expect(find.byType(PlayerScreen), findsOneWidget);
    return (s, engine);
  }

  Future<void> press(WidgetTester t, LogicalKeyboardKey key) async {
    await t.sendKeyEvent(key);
    await settle(t, 8);
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await settle(t, 4);
  }

  testWidgets('from the last tab of the sheet; the film goes on', (t) async {
    final (s, engine) = await film(t);
    _player(t).osd.show();
    _player(t).osd.openPanel(OsdPanel.settings);
    await settle(t, 12);
    for (var i = 0; i < 4; i++) {
      await press(t, LogicalKeyboardKey.arrowRight);
    }
    await press(t, LogicalKeyboardKey.enter);
    await settle(t, 12);
    expect(_menu, findsOneWidget);
    expect(_player(t).osd.panel, OsdPanel.none, reason: 'the sheet closed');
    // What acts on this film stands here, the rest does not.
    for (final k in ['volume', 'size', 'window', 'exit']) {
      expect(_key('tv-quick-$k'), findsOneWidget, reason: k);
    }
    for (final k in ['sound', 'timer', 'notices', 'profile', 'settings']) {
      expect(_key('tv-quick-$k'), findsNothing, reason: k);
    }
    await capture(t, 'dsn-064-over-film');

    for (var i = 0; i < 6; i++) {
      await press(t, LogicalKeyboardKey.arrowUp);
    }
    await press(t, LogicalKeyboardKey.arrowLeft);
    expect(s.loudness.value, 95);
    expect(engine.state.value.volume, 95);
    expect(engine.state.value.playing, isTrue);

    await press(t, LogicalKeyboardKey.escape);
    expect(_menu, findsNothing);
    expect(find.byType(PlayerScreen), findsOneWidget, reason: 'one step');
    // The remote leads the film again.
    await press(t, LogicalKeyboardKey.space);
    expect(engine.state.value.playing, isFalse);
    await close(t);
  });

  testWidgets('the menu button of a gamepad opens and closes it', (t) async {
    final (s, _) = await film(t);
    final pad = ShellPadActions(
      () => s.tvMode,
      tv: () => t.state<TvRootState>(find.byType(TvRoot)),
    )..settings();
    await settle(t, 8);
    expect(_menu, findsOneWidget);
    pad.settings();
    await settle(t, 8);
    expect(_menu, findsNothing);
    expect(find.byType(PlayerScreen), findsOneWidget);
    await close(t);
  });

  testWidgets('it goes with the film, and the page has the remote', (t) async {
    final (s, _) = await film(t);
    ShellPadActions(
      () => s.tvMode,
      tv: () => t.state<TvRootState>(find.byType(TvRoot)),
    ).settings();
    await settle(t, 8);
    expect(_menu, findsOneWidget);
    Navigator.of(t.element(find.byType(PlayerScreen))).pop();
    await settle(t, 30);
    expect(find.byType(PlayerScreen), findsNothing);
    expect(_menu, findsNothing);
    await press(t, LogicalKeyboardKey.arrowDown);
    final at = FocusManager.instance.primaryFocus;
    expect(at, isNot(isA<FocusScopeNode>()), reason: '$at');
    expect(at?.context?.mounted, isTrue);
    await close(t);
  });
}
