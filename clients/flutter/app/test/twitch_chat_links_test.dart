// SPDX-License-Identifier: MPL-2.0
//
// TWI-037: «Чат | Ссылки канала» beside the stream on a computer, and the
// core's panels turned into the app's model (links checked again).

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/features/twitch/chat/chat_model.dart';
import 'package:kinolune/features/twitch/chat/chat_panel.dart';
import 'package:kinolune/features/twitch/chat/chat_view.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/twitch/channel/channel_links.dart';
import 'package:kinolune/screens/twitch/twitch_chat_links.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:kinolune/twitch/core_channel_panels.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_core/pa_core.dart' as core;

Widget _harness(Widget child) => FormFactorScope(
  formFactor: FormFactor.desktop,
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    locale: const Locale('en'),
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: kLocalizationsDelegates,
    theme: buildKinoluneTheme(FormFactor.desktop),
    home: Scaffold(body: SizedBox(width: 360, height: 600, child: child)),
  ),
);

core.CoreTwitchPanelRun _text(String t, {bool bold = false}) =>
    core.CoreTwitchPanelRun(text: t, bold: bold, linkUrl: null, isBreak: false);

final _panels = core.CoreTwitchChannelPanels(
  panels: [
    core.CoreTwitchPanel(
      id: '901',
      title: 'Support the stream',
      imageUrl: 'https://panels.example.com/support.png',
      linkUrl: 'https://shop.example.com/cozy',
      body: [
        core.CoreTwitchPanelBlock(
          paragraph: [
            _text('Thanks', bold: true),
            const core.CoreTwitchPanelRun(
              text: '',
              bold: false,
              linkUrl: null,
              isBreak: true,
            ),
            const core.CoreTwitchPanelRun(
              text: 'my shop',
              bold: false,
              linkUrl: 'https://shop.example.com/cozy',
              isBreak: false,
            ),
            // The core never sends one; the app still refuses to open it.
            const core.CoreTwitchPanelRun(
              text: 'bad',
              bold: false,
              linkUrl: 'javascript:alert(1)',
              isBreak: false,
            ),
          ],
          items: const [],
          ordered: false,
        ),
        core.CoreTwitchPanelBlock(
          paragraph: const [],
          items: [
            [_text('one')],
            [_text('two')],
          ],
          ordered: true,
        ),
      ],
    ),
  ],
  extensionsHidden: 2,
);

void main() {
  test('the core panels become the app model; unsafe links stay text', () {
    final data = channelPanelsFromCore(_panels);
    expect(data.extensionsHidden, 2);
    final p = data.panels.single;
    expect(p.title, 'Support the stream');
    expect(p.link?.domain, 'shop.example.com');
    final runs = p.body.first.paragraph;
    expect(runs[0].bold, isTrue);
    expect(runs[1].isBreak, isTrue);
    expect(runs[2].link?.domain, 'shop.example.com');
    expect(runs[3].link, isNull);
    expect(runs[3].text, 'bad');
    final list = p.body[1];
    expect(list.isList, isTrue);
    expect(list.ordered, isTrue);
    expect(list.items.length, 2);
    // One distinct link: the banner's and the text's are the same.
    expect(p.links.length, 1);
  });

  testWidgets('no links: nothing beside the chat', (t) async {
    final data = ChannelLinksData.of('Just a description', null);
    expect(twitchHasLinks(data), isFalse);
    expect(twitchChatLinks(data, 'https://www.twitch.tv/cozy'), isNull);
    expect(twitchChatLinks(null, 'https://www.twitch.tv/cozy'), isNull);
  });

  testWidgets('links: the last of the lists over the chat, which stays '
      'mounted under it', (t) async {
    final data = ChannelLinksData.of(
      'Shop: https://shop.example.com/cozy',
      channelPanelsFromCore(_panels),
    );
    await t.pumpWidget(
      _harness(
        TwitchChatPanel(
          feed: ManualChatFeed(channel: 'cozy'),
          links: twitchChatLinks(data, 'https://www.twitch.tv/cozy'),
          linkCount: data.links.length,
        ),
      ),
    );
    await t.pump();
    final tab = find.byKey(const ValueKey('twitch-side-tab-links'));
    expect(find.byKey(const ValueKey('twitch-chat-tab-all')), findsOneWidget);
    expect(tab, findsOneWidget);
    // Nobody can be named yet: no «Mentions».
    expect(
      find.byKey(const ValueKey('twitch-chat-tab-mentions')),
      findsNothing,
    );

    await t.tap(tab);
    await t.pump(const Duration(milliseconds: 500));
    expect(find.byKey(const ValueKey('twitch-panel-901')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('twitch-channel-extensions')),
      findsOneWidget,
    );
    // Hidden, not removed: the chat keeps its lines and its listener.
    expect(find.byType(TwitchChatView), findsNothing);
    expect(find.byType(TwitchChatView, skipOffstage: false), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('links that come later do not start the chat over', (t) async {
    final feed = ManualChatFeed(channel: 'cozy');
    Widget side(ChannelLinksData? data) => _harness(
      TwitchChatPanel(
        feed: feed,
        links: twitchChatLinks(data, 'https://www.twitch.tv/cozy'),
        linkCount: data?.links.length ?? 0,
      ),
    );
    await t.pumpWidget(side(null));
    await t.pump(const Duration(milliseconds: 500));
    expect(find.byKey(const ValueKey('twitch-side-tab-links')), findsNothing);
    final before = t.state(find.byType(TwitchChatView));
    await t.pumpWidget(
      side(ChannelLinksData.of('https://shop.example.com/cozy', null)),
    );
    await t.pump(const Duration(milliseconds: 500));
    expect(find.byKey(const ValueKey('twitch-side-tab-links')), findsOneWidget);
    expect(t.state(find.byType(TwitchChatView)), same(before));
    await t.pumpWidget(const SizedBox());
  });
}
