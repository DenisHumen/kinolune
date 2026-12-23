// SPDX-License-Identifier: MPL-2.0
//
// Golden images of replies in the chat (TWI-052): the line above a reply,
// an answer to the user and a thread, on a phone, a computer and a TV in the
// three languages. Drawn on Linux only: tools/qa/goldens/run.sh.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/features/twitch/chat/chat_model.dart';
import 'package:kinolune/features/twitch/chat/chat_panel.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

ChatLine _line(
  String id,
  String user,
  String text, {
  String? color,
  ChatLine? to,
  bool mention = false,
}) => ChatLine(
  id: id,
  userId: 'u-$user',
  login: user,
  displayName: user,
  color: color,
  fragments: [ChatFragment.text(text)],
  replyTo: to?.login,
  replyParentId: to?.id,
  replyParentLogin: to?.login,
  replyParentBody: to?.plainText,
  mention: mention,
  timeMs: 1,
);

void main() {
  for (final (name, ff, size, lang) in [
    ('phone', FormFactor.phone, const Size(390, 640), 'ru'),
    ('desktop', FormFactor.desktop, const Size(420, 640), 'en'),
    ('tv', FormFactor.tv, const Size(960, 540), 'uk'),
  ]) {
    testWidgets('replies on $name in $lang', (t) async {
      setSurface(t, size);
      final feed = ManualChatFeed(
        channel: 'river_stream',
        canSend: true,
        ownLogin: 'moon_watcher',
      );
      await t.pumpWidget(
        RepaintBoundary(
          key: screenshotKey,
          child: FormFactorScope(
            formFactor: ff,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              locale: Locale(lang),
              supportedLocales: AppLocalizations.supportedLocales,
              localizationsDelegates: kLocalizationsDelegates,
              theme: buildKinoluneTheme(ff),
              home: Scaffold(
                body: TwitchChatPanel(
                  feed: feed,
                  showInput: ff != FormFactor.tv,
                ),
              ),
            ),
          ),
        ),
      );
      final mine = _line(
        'mine',
        'moon_watcher',
        'Which map?',
        color: '#1E90FF',
      );
      final song = _line(
        'song',
        'pixel_owl',
        'What song was it before the break, does anybody remember?',
        color: '#FF7F50',
      );
      feed.add([
        for (final l in [
          mine,
          song,
          _line('a', 'lunafox', 'The second one', color: '#9ACD32', to: song),
          _line(
            'b',
            'river_stream',
            'The old harbour',
            color: '#DAA520',
            to: mine,
            mention: true,
          ),
        ])
          LineAdded(l),
      ]);
      await settle(t, 6);
      await expectLater(
        find.byKey(screenshotKey),
        matchesGoldenFile('goldens/chat_replies_$name.png'),
      );

      await t.tap(find.byKey(const ValueKey('twitch-chat-reply-quote')).first);
      await settle(t, 10);
      await expectLater(
        find.byKey(screenshotKey),
        matchesGoldenFile('goldens/chat_thread_$name.png'),
      );
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }
}
