// SPDX-License-Identifier: MPL-2.0
//
// TWI-052: replies in the chat — the quote above a reply (emotes, a deleted
// parent, an answer to the user), the thread behind it by tap, keyboard and
// remote, and what a hidden chat counts. Lines are shaped like the core's
// output for IRC and EventSub; all names are made up.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/features/twitch/chat/chat_controller.dart';
import 'package:kinolune/features/twitch/chat/chat_input.dart';
import 'package:kinolune/features/twitch/chat/chat_model.dart';
import 'package:kinolune/features/twitch/chat/chat_panel.dart';
import 'package:kinolune/features/twitch/chat/chat_view.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart' show setSurface, settle;

final en = lookupAppLocalizations(const Locale('en'));

var _clock = 0;

ChatLine _line(
  String id,
  String text, {
  String user = 'lunafox',
  ChatLine? to,
  String? parentId,
  String? parentUser,
  String? parentBody,
  String? thread,
  bool mention = false,
  List<ChatFragment>? fragments,
}) => ChatLine(
  id: id,
  userId: 'u-$user',
  login: user,
  displayName: user,
  fragments: fragments ?? [ChatFragment.text(text)],
  replyTo: to?.login ?? parentUser,
  replyParentId: to?.id ?? parentId,
  replyParentLogin: to?.login ?? parentUser,
  replyParentBody: to?.plainText ?? parentBody,
  replyThreadId: thread,
  mention: mention,
  timeMs: _clock += 1000,
);

List<String> _ids(List<ChatLine> lines) => [for (final l in lines) l.id];

final _quote = find.byKey(const ValueKey('twitch-chat-reply-quote'));
final _thread = find.byKey(const ValueKey('twitch-chat-thread'));

Finder _in(Finder of, String text) => find.descendant(
  of: of,
  matching: find.textContaining(text, findRichText: true),
);

Future<ChatController> _pump(
  WidgetTester t, {
  ManualChatFeed? feed,
  FormFactor formFactor = FormFactor.phone,
  Locale locale = const Locale('en'),
  bool hidden = false,
  ValueNotifier<int>? missed,
  ValueChanged<ChatLine>? onAddressed,
}) async {
  await t.pumpWidget(
    FormFactorScope(
      formFactor: formFactor,
      child: MaterialApp(
        locale: locale,
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: kLocalizationsDelegates,
        theme: buildKinoluneTheme(formFactor),
        home: Scaffold(
          body: TickerMode(
            enabled: !hidden,
            child: TwitchChatPanel(
              feed: feed!,
              showInput: formFactor != FormFactor.tv,
              missedMentions: missed,
              onAddressed: onAddressed,
            ),
          ),
        ),
      ),
    ),
  );
  await t.pump();
  return t.widget<TwitchChatView>(find.byType(TwitchChatView).first).controller;
}

ManualChatFeed _feed({List<ChatEmote> emotes = const []}) => ManualChatFeed(
  channel: 'river_stream',
  canSend: true,
  ownLogin: 'moon_watcher',
  emotes: emotes,
);

void main() {
  group('thread', () {
    test('the first line and every reply, also to a reply', () {
      final c = ChatController(ManualChatFeed());
      final root = _line('root', 'what song is it?');
      final a = _line('a', 'the second one', user: 'pixel_owl', to: root);
      final b = _line('b', 'thanks', to: a, thread: 'root');
      final other = _line('x', 'hello');
      c.apply([
        for (final l in [root, a, other, b]) LineAdded(l),
      ]);
      for (final l in [root, a, b]) {
        expect(_ids(c.threadOf(l)), ['root', 'a', 'b'], reason: l.id);
      }
      expect(_ids(c.threadOf(other)), ['x']);
      c.dispose();
    });

    test('a first line that is gone comes from its quote', () {
      final c = ChatController(ManualChatFeed(), capacity: 2);
      final a = _line(
        'a',
        'yes',
        parentId: 'gone',
        parentUser: 'pixel_owl',
        parentBody: 'anyone here?',
      );
      c.apply([LineAdded(a)]);
      final thread = c.threadOf(a);
      expect(_ids(thread), ['gone', 'a']);
      expect(thread.first.login, 'pixel_owl');
      expect(thread.first.plainText, 'anyone here?');
      expect(thread.first.isReply, isFalse);

      // Out of the list, but still in the viewer's history.
      c.apply([
        for (var i = 0; i < 5; i++) LineAdded(_line('n$i', '$i', user: 'u$i')),
      ]);
      expect(c.lineById('a'), isNull);
      expect(_ids(c.threadOf(a)), ['gone', 'a']);
      c.dispose();
    });

    test('who a line speaks to', () {
      final reply = _line(
        'r',
        'yes',
        parentId: 'p',
        parentUser: 'Moon_Watcher',
      );
      expect(reply.repliesTo('moon_watcher'), isTrue);
      expect(reply.addresses('moon_watcher'), isTrue);
      expect(reply.addresses(null), isFalse);
      expect(_line('1', 'hi @MOON_watcher!').addresses('moon_watcher'), isTrue);
      expect(
        _line('2', 'hi @moon_watcher2').addresses('moon_watcher'),
        isFalse,
      );
      expect(_line('3', 'moon_watcher').addresses('moon_watcher'), isFalse);
    });
  });

  group('quote', () {
    testWidgets('names the author; the user\'s own line is "you"', (t) async {
      final c = await _pump(t, feed: _feed());
      final mine = _line('mine', 'which map?', user: 'moon_watcher');
      final theirs = _line('theirs', 'good game', user: 'pixel_owl');
      c.apply([
        LineAdded(mine),
        LineAdded(theirs),
        LineAdded(_line('a', 'agreed', to: theirs)),
        LineAdded(_line('b', 'the old one', to: mine, mention: true)),
      ]);
      await t.pump();
      expect(_quote, findsNWidgets(2));
      expect(
        _in(_quote, '${en.twitchChatReplyingTo('pixel_owl')}: good game'),
        findsOne,
      );
      expect(_in(_quote, '${en.twitchChatReplyToYou}: which map?'), findsOne);
      // The answer to the user stands out, the other does not.
      final marked = find.byKey(const ValueKey('twitch-chat-mention'));
      expect(_in(marked, 'the old one'), findsOne);
      expect(_in(marked, 'agreed'), findsNothing);
    });

    testWidgets('a deleted parent is not quoted, also afterwards', (t) async {
      final c = await _pump(t, feed: _feed());
      final parent = _line('p', 'something rude', user: 'pixel_owl');
      c.apply([LineAdded(parent), LineAdded(_line('a', 'wow', to: parent))]);
      await t.pump();
      expect(_in(_quote, 'something rude'), findsOne);
      c.apply([const LineDeleted('p')]);
      await t.pump();
      expect(_in(_quote, 'something rude'), findsNothing);
      expect(_in(_quote, en.twitchChatMessageDeleted), findsOne);
    });

    testWidgets('emotes: of the parent, or found in the plain quote', (
      t,
    ) async {
      final c = await _pump(
        t,
        feed: _feed(
          emotes: const [ChatEmote(code: 'owlHype', key: 'k')],
        ),
      );
      final parent = _line(
        'p',
        '',
        user: 'pixel_owl',
        fragments: const [
          ChatFragment.text('go '),
          ChatFragment.emote('owlHype', 'k'),
        ],
      );
      c.apply([
        LineAdded(parent),
        LineAdded(_line('a', 'yes', to: parent)),
        LineAdded(
          _line(
            'b',
            'no',
            parentId: 'gone',
            parentUser: 'pixel_owl',
            parentBody: 'stop owlHype now',
          ),
        ),
      ]);
      await t.pump();
      // No image yet: the code.
      expect(_in(_quote, 'go owlHype'), findsOne);
      c.apply([
        const ImageReady(
          ChatImage(key: 'k', path: '/nonexistent/hype.gif', animated: false),
        ),
      ]);
      await t.pump();
      expect(
        find.descendant(of: _quote, matching: find.byType(Image)),
        findsNWidgets(2),
      );
      expect(_in(_quote, 'owlHype'), findsNothing);
    });
  });

  group('opening the thread', () {
    late ChatLine root, first, second;
    Future<ChatController> filled(
      WidgetTester t,
      ManualChatFeed feed, {
      FormFactor formFactor = FormFactor.phone,
    }) async {
      final c = await _pump(t, feed: feed, formFactor: formFactor);
      root = _line('root', 'what song is it?', user: 'pixel_owl');
      first = _line('a', 'the second one', to: root);
      second = _line('b', 'no, the third', user: 'river_stream', to: root);
      c.apply([
        LineAdded(root),
        LineAdded(_line('x', 'unrelated')),
        LineAdded(first),
        LineAdded(second),
      ]);
      await t.pumpAndSettle();
      return c;
    }

    testWidgets('a tap; new replies join; "Reply" answers the first line', (
      t,
    ) async {
      final feed = _feed();
      final c = await filled(t, feed);
      await t.tap(_quote.first);
      await t.pumpAndSettle();
      expect(_thread, findsOne);
      expect(find.text(en.twitchChatThreadTitle(2)), findsOne);
      for (final text in ['what song', 'the second one', 'the third']) {
        expect(_in(_thread, text), findsOne, reason: text);
      }
      expect(_in(_thread, 'unrelated'), findsNothing);
      // The first line is on top.
      expect(
        t.getTopLeft(_in(_thread, 'what song')).dy,
        lessThan(t.getTopLeft(_in(_thread, 'the third')).dy),
      );

      c.apply([LineAdded(_line('c', 'found it', to: root))]);
      await t.pumpAndSettle();
      expect(_in(_thread, 'found it'), findsOne);
      expect(find.text(en.twitchChatThreadTitle(3)), findsOne);

      await t.tap(find.byKey(const ValueKey('twitch-chat-thread-reply')));
      await t.pumpAndSettle();
      expect(_thread, findsNothing);
      expect(c.replyTarget?.id, 'root');
      await t.enterText(
        find.descendant(
          of: find.byType(TwitchChatInput),
          matching: find.byType(EditableText),
        ),
        'thank you',
      );
      await t.testTextInput.receiveAction(TextInputAction.send);
      await t.pumpAndSettle();
      expect(feed.sentReplyTo, ['root']);
      await t.pump(const Duration(seconds: 10));
    });

    testWidgets('the keyboard: Enter opens, Esc closes', (t) async {
      setSurface(t, const Size(420, 700));
      await filled(t, _feed(), formFactor: FormFactor.desktop);
      await _focusQuote(t, LogicalKeyboardKey.tab);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(_thread, findsOne);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(_thread, findsNothing);
    });

    testWidgets('the remote: OK opens, arrows scroll, Back closes', (t) async {
      setSurface(t, const Size(960, 540));
      final c = await filled(t, _feed(), formFactor: FormFactor.tv);
      c.apply([
        for (var i = 0; i < 30; i++)
          LineAdded(_line('long$i', 'answer number $i', to: root)),
      ]);
      await settle(t, 4);
      await _focusQuote(t, LogicalKeyboardKey.arrowDown);
      await t.sendKeyEvent(LogicalKeyboardKey.select);
      await settle(t, 4);
      expect(_thread, findsOne);
      expect(_in(_thread, 'what song'), findsOne);
      // A TV has no keyboard to answer with.
      expect(
        find.byKey(const ValueKey('twitch-chat-thread-reply')),
        findsNothing,
      );
      for (var i = 0; i < 40; i++) {
        await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await settle(t, 4);
      }
      expect(_in(_thread, 'answer number 29'), findsOne);
      expect(_in(_thread, 'what song'), findsNothing);
      await t.binding.handlePopRoute();
      await settle(t, 4);
      expect(_thread, findsNothing);
    });
  });

  testWidgets('a hidden chat counts what the user misses', (t) async {
    final missed = ValueNotifier(0);
    addTearDown(missed.dispose);
    final spoken = <String>[];
    final feed = _feed();
    Future<ChatController> show(bool shown) => _pump(
      t,
      feed: feed,
      hidden: !shown,
      missed: missed,
      onAddressed: (l) => spoken.add(l.id),
    );
    final c = await show(true);
    ChatLine toMe(String id) => _line(
      id,
      'yes',
      parentId: 'p',
      parentUser: 'moon_watcher',
      mention: true,
    );
    c.apply([LineAdded(toMe('seen'))]);
    await t.pump();
    expect(missed.value, 0);

    await show(false);
    c.apply([
      LineAdded(toMe('one')),
      LineAdded(_line('plain', 'hello')),
      // A highlighted word of the settings: counted, not spoken to.
      LineAdded(_line('word', 'kinolune', mention: true)),
    ]);
    await t.pump();
    expect(missed.value, 2);
    c.apply([LineAdded(toMe('two'))]);
    await t.pump();
    expect(missed.value, 3);
    expect(spoken, ['two']);

    await show(true);
    expect(missed.value, 0);
  });
}

/// Moves the focus with [key] until a quote has it.
Future<void> _focusQuote(WidgetTester t, LogicalKeyboardKey key) async {
  for (var i = 0; i < 25; i++) {
    final at = FocusManager.instance.primaryFocus?.context;
    if (at != null) {
      var found = false;
      at.visitAncestorElements((e) {
        found = e.widget.key == const ValueKey('twitch-chat-reply-quote');
        return !found;
      });
      if (found) return;
    }
    await t.sendKeyEvent(key);
    await settle(t, 4);
  }
  fail('no quote took the focus');
}
