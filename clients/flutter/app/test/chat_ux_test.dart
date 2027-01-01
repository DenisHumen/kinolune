// SPDX-License-Identifier: MPL-2.0
//
// TWI-049: the chat upgrade on a scripted feed (no core, no network; all
// names are made up). Lines come through `coreChatLine` from messages
// shaped like the core's IRC/EventSub output: reply quotes, sending a
// reply (the parent id reaches the feed, which hands it to Helix as
// `reply_parent_message_id`), mention highlight and the "Mentions" tab,
// the viewer card with the viewer's lines, "N new messages" after a
// scroll and while the mouse is over the list, the "First message" mark
// and the time before lines.

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/features/twitch/chat/chat_controller.dart';
import 'package:kinolune/features/twitch/chat/chat_input.dart';
import 'package:kinolune/features/twitch/chat/chat_model.dart';
import 'package:kinolune/features/twitch/chat/chat_panel.dart';
import 'package:kinolune/features/twitch/chat/chat_settings.dart';
import 'package:kinolune/features/twitch/chat/chat_view.dart';
import 'package:kinolune/features/twitch/chat/chat_viewer_card.dart';
import 'package:kinolune/features/twitch/chat/core_chat_feed.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_core/pa_core.dart';

final en = lookupAppLocalizations(const Locale('en'));
final ru = lookupAppLocalizations(const Locale('ru'));

var _seq = 0;

/// A line as the core renders an IRC `PRIVMSG` / EventSub
/// `channel.chat.message`: reply-parent tags, `first-msg`, a mention.
ChatLine line(
  String text, {
  String user = 'lunafox',
  String? id,
  String? parentId,
  String? parentUser,
  String? parentBody,
  bool first = false,
  bool mention = false,
  int ts = 0,
}) => coreChatLine(
  CoreChatMessage(
    id: id ?? 'm${_seq++}',
    tsMs: ts,
    userId: 'u-$user',
    login: user,
    displayName: user,
    badges: user == 'river_stream'
        ? const [
            CoreChatBadge(
              setId: 'broadcaster',
              version: '1',
              key: '',
              title: '',
            ),
          ]
        : const [],
    fragments: [CoreChatFragment(text: text, overlay: false)],
    isAction: false,
    replyTo: parentUser,
    replyParentId: parentId,
    replyParentLogin: parentUser,
    replyParentBody: parentBody,
    highlighted: false,
    firstMessage: first,
    mention: mention,
  ),
);

Widget app(Widget child, {Locale locale = const Locale('en')}) =>
    FormFactorScope(
      formFactor: FormFactor.phone,
      child: MaterialApp(
        locale: locale,
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: kLocalizationsDelegates,
        theme: buildKinoluneTheme(FormFactor.phone),
        home: Scaffold(body: child),
      ),
    );

ManualChatFeed signedIn() => ManualChatFeed(
  channel: 'river_stream',
  canSend: true,
  ownLogin: 'moon_watcher',
);

Future<ChatController> pumpPanel(
  WidgetTester tester,
  ManualChatFeed feed, {
  ChatSettings settings = const ChatSettings(),
  List<ChatSettings>? saved,
  ChatAvatarLookup? avatar,
  Locale locale = const Locale('en'),
}) async {
  await tester.pumpWidget(
    app(
      TwitchChatPanel(
        feed: feed,
        settings: settings,
        onSettingsChanged: saved?.add,
        avatarLookup: avatar,
      ),
      locale: locale,
    ),
  );
  return tester
      .widget<TwitchChatInput>(find.byType(TwitchChatInput))
      .controller;
}

/// [child] in the top 400 px of the screen (room below for the mouse).
Widget top(Widget child) => Column(
  children: [
    SizedBox(height: 400, child: child),
    const Expanded(child: SizedBox.expand()),
  ],
);

final input = find.byKey(const ValueKey('twitch-chat-input'));

/// Text of every rich text on screen.
List<String> shownTexts(WidgetTester tester) => tester
    .widgetList<RichText>(find.byType(RichText))
    .map((r) => r.text.toPlainText())
    .toList();

void main() {
  group('controller', () {
    test('mentions are kept, counted and read', () {
      final c = ChatController(ManualChatFeed());
      c.apply([
        LineAdded(line('hi @moon_watcher', mention: true)),
        LineAdded(line('plain')),
        LineAdded(line('moon_watcher look', user: 'pixel_owl', mention: true)),
      ]);
      expect(c.mentions.map((l) => l.plainText), [
        'hi @moon_watcher',
        'moon_watcher look',
      ]);
      expect(c.unreadMentions, 2);
      c.markMentionsRead();
      expect(c.unreadMentions, 0);
      c.dispose();
    });

    test('a mention survives TV thinning', () {
      final now = DateTime(2026, 12, 2, 20);
      final c = ChatController(
        ManualChatFeed(),
        maxLinesPerSecond: 2,
        clock: () => now,
      );
      c.apply([
        for (var i = 0; i < 5; i++) LineAdded(line('spam $i')),
        LineAdded(line('@moon_watcher hi', mention: true)),
      ]);
      expect(c.length, 2);
      expect(c.mentions.single.plainText, '@moon_watcher hi');
      c.dispose();
    });

    test("a viewer's lines of the session, capped", () {
      final c = ChatController(ManualChatFeed(), capacity: 5);
      c.apply([
        for (var i = 0; i < kViewerLines + 5; i++)
          LineAdded(line('own $i', user: 'pixel_owl')),
        LineAdded(line('other', user: 'lunafox')),
      ]);
      final own = c.messagesOf('Pixel_Owl');
      expect(own.length, kViewerLines);
      expect(own.last.plainText, 'own ${kViewerLines + 4}');
      // More than the ring buffer on screen.
      expect(c.length, 5);
      c.dispose();
    });

    test('hide for this session drops lines, mentions and the reply', () {
      final c = ChatController(ManualChatFeed());
      final noisy = line(
        '@moon_watcher buy',
        user: 'noisy_otter',
        mention: true,
      );
      c.apply([LineAdded(noisy), LineAdded(line('hello'))]);
      c.replyTo(noisy);
      c.hideUser('Noisy_Otter');
      expect(c.lines.map((l) => l.login), ['lunafox']);
      expect(c.mentions, isEmpty);
      expect(c.unreadMentions, 0);
      expect(c.replyTarget, isNull);
      c.apply([LineAdded(line('again', user: 'noisy_otter'))]);
      expect(c.lines.map((l) => l.login), ['lunafox']);
      c.dispose();
    });

    test('settings keep the new switches', () {
      const s = ChatSettings(showTimestamps: true, pauseOnHover: false);
      expect(ChatSettings.fromJson(s.toJson()), s);
      expect(const ChatSettings().pauseOnHover, isTrue);
      expect(const ChatSettings().showTimestamps, isFalse);
    });
  });

  group('view', () {
    testWidgets('a reply quotes its parent from the screen', (tester) async {
      final feed = signedIn();
      final c = await pumpPanel(tester, feed);
      c.apply([
        LineAdded(
          line('anyone watching the speedrun?', user: 'pixel_owl', id: 'p1'),
        ),
        LineAdded(
          line(
            'yes!',
            parentId: 'p1',
            parentUser: 'pixel_owl',
            parentBody: 'anyone watching the speedrun?',
          ),
        ),
      ]);
      await tester.pump();
      final quote = find.byKey(const ValueKey('twitch-chat-reply-quote'));
      expect(quote, findsOne);
      expect(
        find.descendant(
          of: quote,
          matching: find.textContaining('@pixel_owl: anyone watching'),
        ),
        findsOne,
      );
    });

    testWidgets("a reply whose parent is gone uses Twitch's quote", (
      tester,
    ) async {
      final c = await pumpPanel(tester, signedIn());
      c.apply([
        LineAdded(
          line(
            'agreed',
            parentId: 'gone',
            parentUser: 'old_timer',
            parentBody: 'this level is the best',
          ),
        ),
      ]);
      await tester.pump();
      expect(
        find.textContaining('@old_timer: this level is the best'),
        findsOne,
      );
    });

    testWidgets('first message mark and the time before lines', (tester) async {
      final ts = DateTime(2026, 12, 2, 21, 7).millisecondsSinceEpoch;
      final c = await pumpPanel(
        tester,
        signedIn(),
        settings: const ChatSettings(showTimestamps: true),
      );
      c.apply([LineAdded(line('hello all', first: true, ts: ts))]);
      await tester.pump();
      expect(find.byKey(const ValueKey('twitch-chat-first-message')), findsOne);
      expect(find.text(en.twitchChatUxFirstMessage), findsOne);
      expect(shownTexts(tester).any((t) => t.startsWith('21:07 ')), isTrue);
    });

    testWidgets('the time before lines follows a clock of twelve hours', (
      tester,
    ) async {
      tester.platformDispatcher.alwaysUse24HourFormatTestValue = false;
      final ts = DateTime(2026, 12, 2, 21, 7).millisecondsSinceEpoch;
      final c = await pumpPanel(
        tester,
        signedIn(),
        settings: const ChatSettings(showTimestamps: true),
      );
      c.apply([LineAdded(line('hello all', ts: ts))]);
      await tester.pump();
      expect(shownTexts(tester).any((t) => t.startsWith('9:07')), isTrue);
    });
  });

  group('replies', () {
    testWidgets('reply from the viewer card goes out with the parent id', (
      tester,
    ) async {
      final feed = signedIn();
      final c = await pumpPanel(tester, feed);
      c.apply([
        LineAdded(line('who is speedrunning?', user: 'pixel_owl', id: 'p7')),
      ]);
      await tester.pump();

      await tester.tap(find.textContaining('who is speedrunning?'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('twitch-viewer-card')), findsOne);
      await tester.tap(find.byKey(const ValueKey('twitch-viewer-reply')));
      await tester.pumpAndSettle();

      final bar = find.byKey(const ValueKey('twitch-chat-reply-bar'));
      expect(bar, findsOne);
      expect(
        find.descendant(of: bar, matching: find.textContaining('@pixel_owl')),
        findsOne,
      );
      await tester.enterText(input, 'the streamer is');
      await tester.tap(find.byKey(const ValueKey('twitch-chat-send')));
      await tester.pumpAndSettle();
      expect(feed.sent, ['the streamer is']);
      expect(feed.sentReplyTo, ['p7']);
      // After a sent reply the next message is plain again.
      expect(bar, findsNothing);
      expect(c.replyTarget, isNull);
      await tester.enterText(input, 'gg');
      await tester.tap(find.byKey(const ValueKey('twitch-chat-send')));
      await tester.pumpAndSettle();
      expect(feed.sentReplyTo, ['p7', null]);
    });

    testWidgets('reply from the line actions; Esc and × cancel', (
      tester,
    ) async {
      final feed = signedIn();
      final c = await pumpPanel(tester, feed);
      c.apply([LineAdded(line('hello', id: 'p2'))]);
      await tester.pump();
      await tester.longPress(find.textContaining('hello'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('twitch-chat-action-reply')));
      await tester.pumpAndSettle();
      expect(c.replyTarget?.id, 'p2');

      await tester.tap(find.byKey(const ValueKey('twitch-chat-reply-cancel')));
      await tester.pump();
      expect(c.replyTarget, isNull);

      c.replyTo(c.lineById('p2')!);
      await tester.pump();
      await tester.showKeyboard(input);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(c.replyTarget, isNull);
    });

    testWidgets('a dropped reply keeps the reply bar', (tester) async {
      final feed = signedIn()
        ..sendResult = const ChatDropped(code: 'msg_slowmode', message: '');
      final c = await pumpPanel(tester, feed);
      c.apply([LineAdded(line('hi', id: 'p3'))]);
      await tester.pump();
      c.replyTo(c.lineById('p3')!);
      await tester.pump();
      await tester.enterText(input, 'hello back');
      await tester.tap(find.byKey(const ValueKey('twitch-chat-send')));
      await tester.pumpAndSettle();
      expect(feed.sentReplyTo, ['p3']);
      expect(c.replyTarget?.id, 'p3');
    });
  });

  group('mentions', () {
    testWidgets('highlight and the Mentions tab', (tester) async {
      final c = await pumpPanel(tester, signedIn());
      c.apply([
        LineAdded(
          line('@moon_watcher hi there', user: 'pixel_owl', mention: true),
        ),
        LineAdded(line('just chatting')),
        LineAdded(line('moon_watcher gg', user: 'lunafox', mention: true)),
      ]);
      await tester.pump();
      expect(
        find.byKey(const ValueKey('twitch-chat-mention')),
        findsNWidgets(2),
      );
      expect(find.text(en.twitchChatUxTabMentionsUnread(2)), findsOne);

      await tester.tap(find.byKey(const ValueKey('twitch-chat-tab-mentions')));
      await tester.pumpAndSettle();
      final tab = find.byKey(const ValueKey('twitch-chat-mentions'));
      expect(
        find.descendant(of: tab, matching: find.textContaining('hi there')),
        findsOne,
      );
      expect(
        find.descendant(of: tab, matching: find.textContaining('gg')),
        findsOne,
      );
      expect(
        find.descendant(
          of: tab,
          matching: find.textContaining('just chatting'),
        ),
        findsNothing,
      );
      expect(c.unreadMentions, 0);
      expect(find.text(en.twitchChatUxTabMentions), findsOne);

      // A mention while the tab is open is read at once.
      c.apply([
        LineAdded(
          line('@moon_watcher again', user: 'pixel_owl', mention: true),
        ),
      ]);
      await tester.pumpAndSettle();
      expect(c.unreadMentions, 0);
      expect(
        find.descendant(of: tab, matching: find.textContaining('again')),
        findsOne,
      );

      await tester.tap(find.byKey(const ValueKey('twitch-chat-tab-all')));
      await tester.pumpAndSettle();
      expect(find.textContaining('just chatting'), findsOne);
    });

    testWidgets('empty Mentions tab explains itself', (tester) async {
      await pumpPanel(tester, signedIn());
      await tester.tap(find.byKey(const ValueKey('twitch-chat-tab-mentions')));
      await tester.pumpAndSettle();
      expect(find.text(en.twitchChatUxNoMentions), findsOne);
    });

    testWidgets('anonymous chat without mentions has no tabs', (tester) async {
      await pumpPanel(tester, ManualChatFeed());
      expect(
        find.byKey(const ValueKey('twitch-chat-tab-mentions')),
        findsNothing,
      );
    });
  });

  group('viewer card', () {
    testWidgets("shows the viewer's lines, badges and avatar; mention", (
      tester,
    ) async {
      final asked = <String>[];
      final c = await pumpPanel(
        tester,
        signedIn(),
        avatar: (id) async {
          asked.add(id);
          return null;
        },
      );
      c.apply([
        LineAdded(line('welcome everyone', user: 'river_stream')),
        LineAdded(line('first', user: 'pixel_owl')),
        LineAdded(line('second', user: 'pixel_owl')),
        LineAdded(line('third', user: 'river_stream')),
      ]);
      await tester.pump();
      await tester.tap(find.textContaining('third'));
      await tester.pumpAndSettle();
      final card = find.byKey(const ValueKey('twitch-viewer-card'));
      expect(card, findsOne);
      expect(asked, ['u-river_stream']);
      expect(find.text(en.twitchChatUxViewerLines(2)), findsOne);
      final lines = find.byKey(const ValueKey('twitch-viewer-lines'));
      expect(
        find.descendant(
          of: lines,
          matching: find.textContaining('welcome everyone'),
        ),
        findsOne,
      );
      expect(
        find.descendant(of: lines, matching: find.textContaining('third')),
        findsOne,
      );
      expect(
        find.descendant(of: lines, matching: find.textContaining('first')),
        findsNothing,
      );
      expect(find.text(en.twitchChatUxBadgeBroadcaster), findsOne);

      await tester.tap(find.byKey(const ValueKey('twitch-viewer-mention')));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(input).controller!.text,
        '@river_stream ',
      );
    });

    testWidgets('"Hide for me" saves the block and hides the lines', (
      tester,
    ) async {
      final saved = <ChatSettings>[];
      final c = await pumpPanel(tester, signedIn(), saved: saved);
      c.apply([
        LineAdded(line('buy followers', user: 'noisy_otter')),
        LineAdded(line('hello', user: 'lunafox')),
      ]);
      await tester.pump();
      await tester.tap(find.textContaining('buy followers'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('twitch-viewer-hide')));
      await tester.pumpAndSettle();
      expect(saved.single.blocked, ['noisy_otter']);
      expect(find.textContaining('buy followers'), findsNothing);
      expect(find.textContaining('hello'), findsOne);
    });

    testWidgets('read-only chat: no reply or mention, hide for the session', (
      tester,
    ) async {
      final c = await pumpPanel(tester, ManualChatFeed());
      c.apply([
        const ConnectionChanged(ChatConnection.connected),
        LineAdded(line('spam', user: 'noisy_otter')),
      ]);
      await tester.pump();
      await tester.tap(find.textContaining('spam'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('twitch-viewer-reply')), findsNothing);
      expect(find.byKey(const ValueKey('twitch-viewer-mention')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('twitch-viewer-hide')));
      await tester.pumpAndSettle();
      expect(c.isHidden('noisy_otter'), isTrue);
      expect(find.textContaining('spam'), findsNothing);
    });

    testWidgets('Russian plural of the viewer lines', (tester) async {
      expect(ru.twitchChatUxViewerLines(3), '3 сообщения за сессию');
      expect(ru.twitchChatUxViewerLines(5), '5 сообщений за сессию');
    });
  });

  group('scroll pause', () {
    Future<ChatController> pumpView(WidgetTester tester) async {
      final c = ChatController(ManualChatFeed());
      addTearDown(c.dispose);
      c.apply([for (var i = 0; i < 80; i++) LineAdded(line('line $i'))]);
      await tester.pumpWidget(app(top(TwitchChatView(controller: c))));
      return c;
    }

    testWidgets('scroll up: "N new" counts, a tap returns to the newest', (
      tester,
    ) async {
      final c = await pumpView(tester);
      await tester.drag(find.byType(ListView), const Offset(0, 400));
      await tester.pump();
      expect(c.following, isFalse);
      expect(find.text(en.twitchChatUxPaused), findsOne);
      c.apply([for (var i = 80; i < 87; i++) LineAdded(line('line $i'))]);
      await tester.pump();
      expect(find.text(en.twitchChatNewMessages(7)), findsOne);
      expect(shownTexts(tester).any((t) => t.contains('line 86')), isFalse);
      await tester.tap(find.byKey(const ValueKey('twitch-chat-new-messages')));
      await tester.pump();
      expect(c.following, isTrue);
      expect(shownTexts(tester).any((t) => t.contains('line 86')), isTrue);
    });

    testWidgets('mouse over the list pauses; leaving resumes', (tester) async {
      final c = await pumpView(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(find.byType(ListView)));
      await tester.pump();
      expect(c.following, isFalse);
      c.apply([for (var i = 80; i < 83; i++) LineAdded(line('line $i'))]);
      await tester.pump();
      expect(find.text(en.twitchChatNewMessages(3)), findsOne);

      await mouse.moveTo(const Offset(10, 550));
      await tester.pump();
      expect(c.following, isTrue);
      expect(shownTexts(tester).any((t) => t.contains('line 82')), isTrue);
    });

    testWidgets('pause on hover can be switched off', (tester) async {
      final c = ChatController(ManualChatFeed());
      addTearDown(c.dispose);
      c.applySettings(const ChatSettings(pauseOnHover: false));
      c.apply([for (var i = 0; i < 20; i++) LineAdded(line('line $i'))]);
      await tester.pumpWidget(app(top(TwitchChatView(controller: c))));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(find.byType(ListView)));
      await tester.pump();
      expect(c.following, isTrue);
    });
  });
}
