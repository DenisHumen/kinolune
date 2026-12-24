// SPDX-License-Identifier: MPL-2.0
//
// TWI-037: «Чат | Ссылки канала» beside the stream on a computer, and the
// core's panels turned into the app's model (links checked again).

import 'package:flutter_test/flutter_test.dart';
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

const _chat = Text('chat lines', key: ValueKey('fake-chat'));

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

  testWidgets('no links: the side panel is the chat alone', (t) async {
    await t.pumpWidget(
      _harness(
        TwitchChatWithLinks(
          chat: _chat,
          links: ChannelLinksData.of('Just a description', null),
          channelUrl: 'https://www.twitch.tv/cozy',
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('fake-chat')), findsOneWidget);
    expect(find.byKey(const ValueKey('twitch-side-tab-links')), findsNothing);
  });

  testWidgets('links: «Чат | Ссылки канала», the chat stays mounted', (
    t,
  ) async {
    await t.pumpWidget(
      _harness(
        TwitchChatWithLinks(
          chat: _chat,
          links: ChannelLinksData.of(
            'Shop: https://shop.example.com/cozy',
            channelPanelsFromCore(_panels),
          ),
          channelUrl: 'https://www.twitch.tv/cozy',
        ),
      ),
    );
    await t.pumpAndSettle();
    final l = t.element(find.byType(TwitchChatWithLinks)).l10n;
    expect(find.text(l.twitchChatUxTabChat), findsOneWidget);
    expect(find.byType(ChannelLinksTabLabel), findsOneWidget);
    expect(find.byKey(const ValueKey('fake-chat')), findsOneWidget);

    await t.tap(find.byKey(const ValueKey('twitch-side-tab-links')));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('twitch-panel-901')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('twitch-channel-extensions')),
      findsOneWidget,
    );
    // Hidden by the IndexedStack, not removed.
    expect(
      find.byKey(const ValueKey('fake-chat'), skipOffstage: false),
      findsOneWidget,
    );

    await t.tap(find.byKey(const ValueKey('twitch-side-tab-chat')));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('fake-chat')), findsOneWidget);
  });

  testWidgets('links that come later do not start the chat over', (t) async {
    final built = <int>[];
    Widget side(ChannelLinksData? links) => _harness(
      TwitchChatWithLinks(
        chat: _CountingChat(built),
        links: links,
        channelUrl: 'https://www.twitch.tv/cozy',
      ),
    );
    await t.pumpWidget(side(null));
    await t.pumpAndSettle();
    await t.pumpWidget(
      side(ChannelLinksData.of('https://shop.example.com/cozy', null)),
    );
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('twitch-side-tab-links')), findsOneWidget);
    expect(built, [1]);
  });
}

/// Notes each time its state starts.
class _CountingChat extends StatefulWidget {
  const _CountingChat(this.started);

  final List<int> started;

  @override
  State<_CountingChat> createState() => _CountingChatState();
}

class _CountingChatState extends State<_CountingChat> {
  @override
  void initState() {
    super.initState();
    widget.started.add(1);
  }

  @override
  Widget build(BuildContext context) => const Text('chat lines');
}
