// SPDX-License-Identifier: MPL-2.0
//
// BUG-066: a text field beside the player (the Twitch chat input next to a
// live stream) keeps keyboard focus while the OSD shows and auto-hides and
// while the screen rebuilds; the player's keys stay out of the field; a
// click on the video takes focus back to the player.
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/testing.dart';

const _live = PlayRequest(uri: 'https://example.test/live.m3u8', title: 'Live');
const _field = ValueKey('side-field');

class _Harness {
  final engine = FakePlayerEngine(loadedDuration: const Duration(minutes: 30));
  final field = TextEditingController();
  final fieldFocus = FocusNode(debugLabel: 'side-field');

  /// Rebuilds the whole screen, as the Twitch player does on new chat
  /// lines, viewer counts and latency updates.
  late StateSetter rebuild;
  int builds = 0;

  Widget app() => MaterialApp(
    home: StatefulBuilder(
      builder: (context, setState) {
        rebuild = setState;
        builds++;
        return Row(
          children: [
            Expanded(
              child: PlayerScreen(
                request: _live,
                onProgress: (_, _) {},
                engineFactory: ({bool video = true}) => engine,
              ),
            ),
            SizedBox(
              width: 280,
              child: Material(
                child: Align(
                  alignment: Alignment.bottomCenter,
                  child: TextField(
                    key: _field,
                    controller: field,
                    focusNode: fieldFocus,
                  ),
                ),
              ),
            ),
          ],
        );
      },
    ),
  );

  PlayerScreenState state(WidgetTester t) =>
      t.state<PlayerScreenState>(find.byType(PlayerScreen));

  void dispose() {
    field.dispose();
    fieldFocus.dispose();
  }
}

Future<_Harness> _open(WidgetTester t) async {
  t.view.physicalSize = const Size(1600, 900);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final h = _Harness();
  addTearDown(h.dispose);
  await t.pumpWidget(h.app());
  await t.pump(const Duration(milliseconds: 300));
  return h;
}

Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await t.pump(const Duration(seconds: 1));
}

/// Types [text] into the focused field the way a desktop keyboard does: a
/// key event per character (which the player must not take) and the text.
Future<void> _type(WidgetTester t, String text) async {
  for (final ch in text.split('')) {
    final key = ch == ' '
        ? LogicalKeyboardKey.space
        : LogicalKeyboardKey(ch.toLowerCase().codeUnitAt(0));
    await t.sendKeyDownEvent(key, character: ch);
    await t.sendKeyUpEvent(key);
  }
  final f = t.widget<TextField>(find.byKey(_field)).controller!;
  await t.enterText(find.byKey(_field), f.text + text);
}

void main() {
  testWidgets('the OSD auto-hiding does not take focus from the field', (
    t,
  ) async {
    final h = await _open(t);
    expect(h.state(t).osd.visible, isTrue);
    await t.tap(find.byKey(_field));
    await t.pump();
    expect(h.fieldFocus.hasFocus, isTrue);

    // The OSD hides after 4 s of no input while playing.
    await t.pump(const Duration(seconds: 5));
    expect(h.state(t).osd.visible, isFalse);
    expect(h.fieldFocus.hasFocus, isTrue);

    // The mouse over the video shows it again; it hides again.
    final gesture = await t.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(gesture.removePointer);
    await gesture.addPointer(location: Offset.zero);
    await gesture.moveTo(t.getCenter(find.byKey(const ValueKey('osd-video'))));
    await t.pump();
    expect(h.state(t).osd.visible, isTrue);
    expect(h.fieldFocus.hasFocus, isTrue);
    await gesture.moveTo(t.getCenter(find.byKey(_field)));
    await t.pump(const Duration(seconds: 5));
    expect(h.state(t).osd.visible, isFalse);
    expect(h.fieldFocus.hasFocus, isTrue);
    await _close(t);
  });

  testWidgets('typing with OSD timers and rebuilds keeps the field focused', (
    t,
  ) async {
    final h = await _open(t);
    await t.tap(find.byKey(_field));
    await t.pump();
    for (var i = 0; i < 6; i++) {
      await _type(t, 'gg $i ');
      // A chat line or a viewer count rebuilds the screen.
      h.rebuild(() {});
      await t.pump(const Duration(milliseconds: 900));
      // The OSD shows and auto-hides (4 s) between the words.
      h.state(t).osd.show();
      await t.pump(const Duration(seconds: 5));
      expect(h.state(t).osd.visible, isFalse);
      expect(h.fieldFocus.hasFocus, isTrue, reason: 'round $i');
    }
    expect(h.builds, greaterThan(6));
    expect(h.field.text, 'gg 0 gg 1 gg 2 gg 3 gg 4 gg 5 ');
    await _close(t);
  });

  testWidgets('player keys do not fire while the field has focus', (t) async {
    final h = await _open(t);
    expect(h.engine.state.value.playing, isTrue);
    await t.tap(find.byKey(_field));
    await t.pump();
    final before = h.engine.calls.length;

    // Space, K (pause), M (mute), F (fullscreen), ] (speed), arrows.
    await _type(t, ' km f');
    await t.sendKeyEvent(LogicalKeyboardKey.bracketRight);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await t.pump();
    final s = h.engine.state.value;
    expect(s.playing, isTrue);
    expect(s.rate, 1.0);
    // No pause, seek, rate or volume call reached the engine.
    expect(
      h.engine.calls.skip(before).where((c) => !c.startsWith('stats:')),
      isEmpty,
    );
    expect(h.fieldFocus.hasFocus, isTrue);
    await _close(t);
  });

  testWidgets('a click on the video gives the keys back to the player', (
    t,
  ) async {
    final h = await _open(t);
    await t.tap(find.byKey(_field));
    await t.pump();
    expect(h.fieldFocus.hasFocus, isTrue);

    await t.tap(find.byKey(const ValueKey('osd-video')));
    await t.pump(const Duration(milliseconds: 400));
    expect(h.fieldFocus.hasFocus, isFalse);

    await t.sendKeyEvent(LogicalKeyboardKey.space);
    await t.pump();
    expect(h.engine.state.value.playing, isFalse);
    await _close(t);
  });
}
