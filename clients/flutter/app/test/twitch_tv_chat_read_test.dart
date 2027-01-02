// SPDX-License-Identifier: MPL-2.0
//
// BUG-823: the page of a chat with a remote. It opened with nothing
// highlighted, and what was said before could not be read at all.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/features/twitch/chat/chat_model.dart';
import 'package:kinolune/features/twitch/chat/chat_panel.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

ChatLine _line(int i) => ChatLine(
  id: 'l$i',
  login: 'viewer',
  userId: 'u-viewer',
  displayName: 'viewer',
  fragments: [ChatFragment.text('line $i ${'and so on ' * 120}')],
);

void main() {
  setUpAll(loadAppFonts);

  bool on(String key) {
    var found = false;
    FocusManager.instance.primaryFocus?.context?.visitAncestorElements((e) {
      found = found || e.widget.key == ValueKey(key);
      return !found;
    });
    return found;
  }

  testWidgets('arrows read the chat, OK and Back come to the newest', (
    t,
  ) async {
    setSurface(t, const Size(960, 540), dpr: 2);
    final s = await demoServices();
    await t.pumpWidget(testApp(s, formFactor: FormFactor.tv));
    await settle(t);
    final feed = ManualChatFeed();
    final shell = t.state<AppShellState>(find.byType(AppShell));
    unawaited(
      shell
          .navigatorOf(shell.section)!
          .push(
            MaterialPageRoute<void>(
              builder: (_) => Scaffold(
                body: TwitchChatPanel(
                  feed: feed,
                  showInput: false,
                  remote: true,
                  pauseAnimations: false,
                  onPauseAnimationsChanged: (_) {},
                ),
              ),
            ),
          ),
    );
    await settle(t, 8);
    Future<void> press(LogicalKeyboardKey key, [int frames = 4]) async {
      await t.sendKeyEvent(key);
      await settle(t, frames);
    }

    expect(on('twitch-chat-read'), isTrue, reason: 'before the first line');
    // Nothing to read yet: Up is the way to the buttons.
    await press(LogicalKeyboardKey.arrowUp);
    expect(on('twitch-chat-pause'), isTrue);
    await press(LogicalKeyboardKey.arrowDown);
    expect(on('twitch-chat-read'), isTrue);

    // A TV shows eight lines a second at most: long ones.
    feed.add([for (var i = 0; i < 8; i++) LineAdded(_line(i))]);
    await settle(t, 6);
    final position = t
        .state<ScrollableState>(
          find.descendant(
            of: find.byKey(const ValueKey('twitch-chat-read')),
            matching: find.byType(Scrollable),
          ),
        )
        .position;
    final paused = find.byKey(const ValueKey('twitch-chat-new-messages'));
    expect(position.pixels, 0);
    await press(LogicalKeyboardKey.arrowUp, 8);
    final once = position.pixels;
    expect(once, greaterThan(0));
    expect(paused, findsOneWidget);
    await press(LogicalKeyboardKey.arrowUp, 8);
    expect(position.pixels, greaterThan(once));
    await press(LogicalKeyboardKey.arrowDown, 8);
    expect(position.pixels, closeTo(once, 1));
    expect(on('twitch-chat-read'), isTrue);

    await press(LogicalKeyboardKey.select, 8);
    expect(position.pixels, 0);
    expect(paused, findsNothing);

    await press(LogicalKeyboardKey.arrowUp, 8);
    await press(LogicalKeyboardKey.escape, 8);
    expect(position.pixels, 0, reason: 'Back: first to the newest');
    expect(find.byType(TwitchChatPanel), findsOneWidget);

    // From the middle of it the buttons are one press away.
    await press(LogicalKeyboardKey.arrowUp, 8);
    await press(LogicalKeyboardKey.arrowRight);
    expect(on('twitch-chat-pause'), isTrue);

    await press(LogicalKeyboardKey.arrowDown);
    // Held, Up stops at the oldest line.
    await t.sendKeyDownEvent(LogicalKeyboardKey.arrowUp);
    for (var i = 0; i < 60; i++) {
      await t.sendKeyRepeatEvent(LogicalKeyboardKey.arrowUp);
      await t.pump(const Duration(milliseconds: 60));
    }
    await t.sendKeyUpEvent(LogicalKeyboardKey.arrowUp);
    await settle(t, 6);
    expect(position.pixels, closeTo(position.maxScrollExtent, 2));
    expect(on('twitch-chat-read'), isTrue);
    await press(LogicalKeyboardKey.select, 8);
    await press(LogicalKeyboardKey.escape, 10);
    expect(find.byType(TwitchChatPanel), findsNothing);
  });
}
