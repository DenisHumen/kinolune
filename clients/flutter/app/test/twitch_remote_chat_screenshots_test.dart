// SPDX-License-Identifier: MPL-2.0
//
// TWI-038 screenshots (widget render, made-up channels): the phone's
// banner and chat for the stream on the TV, the end of the stream, the
// same chat on a computer, and on the TV the link dialog with «Отправить
// на телефон» and the «Отправлено» bubble of a message the phone posted.
// Written only when KINOLUNE_SCREENSHOTS_DIR is set.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/features/twitch/chat/chat_model.dart';
import 'package:kinolune/flavor.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/notices/in_app_notices.dart';
import 'package:kinolune/notices/notifier.dart';
import 'package:kinolune/notices/notice_host.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/twitch/channel/channel_links.dart';
import 'package:kinolune/screens/twitch/twitch_remote_chat_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/sync/device_sync.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:kinolune/twitch/twitch_watch_host.dart';
import 'package:kinolune/twitch/twitch_watch_remote.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

Future<(FakeDeviceSync, FakeDeviceSync)> _pair() async {
  final lan = FakeSyncLan();
  final tv = FakeDeviceSync(
    id: 'ktv',
    name: 'Living room TV',
    kind: SyncDeviceKind.tv,
    lan: lan,
  );
  final phone = FakeDeviceSync(
    id: 'kphone',
    name: 'Phone',
    kind: SyncDeviceKind.phone,
    lan: lan,
  );
  await phone.join((await tv.invite()).code);
  return (tv, phone);
}

const _cozy = TwitchWatchState(
  login: 'cozy_caster',
  userId: '7001',
  displayName: 'CozyCaster',
  title: 'Late night pixel art and chill',
  latencyMs: 4200,
);

ChatLine _line(String id, String name, String text, String color) => ChatLine(
  id: id,
  login: name.toLowerCase(),
  displayName: name,
  color: color,
  fragments: [ChatFragment.text(text)],
);

final _lines = [
  _line('1', 'PixelHeron', 'that sunset palette is so good', '#7FB3FF'),
  _line('2', 'MossyBard', 'first time here, love the vibe', '#9BE58F'),
  _line('3', 'NightOwl42', 'can you show the layers panel?', '#FFB86B'),
  _line('4', 'CozyFan', 'lofi + pixels = perfect evening', '#E58FD4'),
];

Future<ManualChatFeed> _feed(String login) async {
  final f = ManualChatFeed(channel: login, canSend: true, ownLogin: 'me')
    ..add(const [ConnectionChanged(ChatConnection.connected)]);
  return f;
}

Widget _shell(
  Widget child, {
  required FormFactor ff,
  required AppServices services,
  GlobalKey<NavigatorState>? nav,
  InAppNotices? notices,
  TwitchWatchController? watch,
  bool phone = true,
}) {
  final key = nav ?? GlobalKey<NavigatorState>();
  return Services(
    services: services,
    child: FormFactorScope(
      formFactor: ff,
      child: RepaintBoundary(
        key: screenshotKey,
        child: MaterialApp(
          navigatorKey: key,
          debugShowCheckedModeBanner: false,
          locale: const Locale('en'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: kLocalizationsDelegates,
          theme: buildKinoluneTheme(ff),
          builder: (context, child) => watch == null
              ? child!
              : TwitchWatchHost(
                  controller: watch,
                  notifier: LocalNotifier.banners(notices!),
                  navigatorKey: key,
                  phone: phone,
                  tv: ff == FormFactor.tv,
                  child: InAppNoticeHost(
                    notices: notices,
                    navigatorKey: key,
                    child: child!,
                  ),
                ),
          home: child,
        ),
      ),
    ),
  );
}

void main() {
  setUpAll(loadAppFonts);
  tearDown(() => channelPanelsLoader = null);

  testWidgets('phone: banner, chat, links', (t) async {
    setSurface(t, const Size(390, 844), dpr: 2);
    final (tvSync, phoneSync) = await _pair();
    final services = await twitchServices();
    final tv = TwitchWatchController(tvSync);
    final phone = TwitchWatchController(phoneSync)..start();
    final notices = InAppNotices();
    final nav = GlobalKey<NavigatorState>();
    await t.pumpWidget(
      _shell(
        const Scaffold(body: Center(child: Text('Home'))),
        ff: FormFactor.phone,
        services: services,
        nav: nav,
        notices: notices,
        watch: phone,
      ),
    );
    tv.startWatching(_cozy);
    await settle(t);
    final l = t.element(find.text('Home')).l10n;
    expect(
      find.text(l.twitchRemoteChatNotice('Living room TV', 'CozyCaster')),
      findsOneWidget,
    );
    await capture(t, 'twi038-phone-banner');

    ManualChatFeed? feed;
    nav.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => TwitchRemoteChatScreen(
          controller: phone,
          deviceId: 'ktv',
          chat: (context, login) async => feed = await _feed(login),
        ),
      ),
    );
    // The banner covers the bar's buttons: away with it first.
    notices.clear();
    await settle(t);
    // Off for the picture: the lines show at once.
    await t.tap(find.byKey(const ValueKey('twitch-remote-chat-in-step')));
    await settle(t, 2);
    feed!.add([LinesReplaced(_lines)]);
    await settle(t);
    await t.tap(find.byKey(const ValueKey('twitch-remote-chat-in-step')));
    await settle(t);
    await capture(t, 'twi038-phone-chat');

    tv.stopWatching();
    await settle(t);
    await capture(t, 'twi038-phone-ended');

    await t.pumpWidget(const SizedBox());
    tv.dispose();
    phone.dispose();
    await t.pump(const Duration(minutes: 1));
  });

  // TWI-037: the TV plays without a Twitch account, so it sends no id.
  testWidgets('phone: the chat names the channel, the links follow', (t) async {
    final asked = <String>[];
    channelPanelsLoader = (id) async {
      asked.add(id);
      return ChannelPanelsData(
        panels: [
          ChannelPanel(
            id: '901',
            title: 'Shop',
            link: ChannelLink.parse('https://shop.example.com/cozy'),
          ),
        ],
      );
    };
    setSurface(t, const Size(390, 844), dpr: 2);
    final (tvSync, phoneSync) = await _pair();
    final services = await twitchServices();
    final tv = TwitchWatchController(tvSync);
    final phone = TwitchWatchController(phoneSync)..start();
    tv.startWatching(
      const TwitchWatchState(login: 'stranger', displayName: 'Stranger'),
    );
    ManualChatFeed? feed;
    await t.pumpWidget(
      _shell(
        TwitchRemoteChatScreen(
          controller: phone,
          deviceId: 'ktv',
          chat: (context, login) async => feed = await _feed(login),
        ),
        ff: FormFactor.phone,
        services: services,
      ),
    );
    await settle(t);
    final tab = find.byKey(const ValueKey('twitch-side-tab-links'));
    expect(tab, findsNothing);
    feed!.channelId = '7777';
    await t.pump(const Duration(seconds: 1));
    await settle(t);
    expect(asked, ['7777']);
    expect(tab, findsOneWidget);

    await t.pumpWidget(const SizedBox());
    tv.dispose();
    phone.dispose();
    await t.pump(const Duration(minutes: 1));
  }, skip: !AppFlavor.twitchNative);

  testWidgets('computer: the chat of the TV stream', (t) async {
    setSurface(t, const Size(1280, 800));
    final (tvSync, phoneSync) = await _pair();
    final services = await twitchServices();
    final tv = TwitchWatchController(tvSync);
    final laptop = TwitchWatchController(phoneSync)..start();
    tv.startWatching(_cozy);
    await t.pump();
    ManualChatFeed? feed;
    await t.pumpWidget(
      _shell(
        TwitchRemoteChatScreen(
          controller: laptop,
          deviceId: 'ktv',
          chat: (context, login) async => feed = await _feed(login),
        ),
        ff: FormFactor.desktop,
        services: services,
      ),
    );
    await settle(t);
    await t.tap(find.byKey(const ValueKey('twitch-remote-chat-in-step')));
    await settle(t, 2);
    feed!.add([LinesReplaced(_lines)]);
    await settle(t);
    await capture(t, 'twi038-desktop-chat');
    await t.pumpWidget(const SizedBox());
    tv.dispose();
    laptop.dispose();
    await t.pump(const Duration(minutes: 1));
  });

  testWidgets('TV: send a link to the phone; the «Sent» bubble', (t) async {
    setSurface(t, const Size(1920, 1080));
    final (tvSync, phoneSync) = await _pair();
    final services = await twitchServices();
    final onTv = TwitchWatchController(tvSync)..start();
    final phone = TwitchWatchController(phoneSync)..start();
    final notices = InAppNotices();
    final nav = GlobalKey<NavigatorState>();
    await t.pumpWidget(
      _shell(
        Scaffold(
          backgroundColor: Colors.black,
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () => showChannelLinkQr(
                  context,
                  ChannelLink.parse('https://shop.example.com/cozy')!,
                ),
                child: const Text('link'),
              ),
            ),
          ),
        ),
        ff: FormFactor.tv,
        services: services,
        nav: nav,
        notices: notices,
        watch: onTv,
        phone: false,
      ),
    );
    await t.tap(find.text('link'));
    await settle(t);
    expect(find.byKey(const ValueKey('twitch-link-to-phone')), findsOneWidget);
    await capture(t, 'twi038-tv-send-link');
    await t.tap(find.byKey(const ValueKey('twitch-link-to-phone')));
    await settle(t);

    onTv.startWatching(_cozy);
    await t.pump();
    await phone.sendSent('cozy_caster', 'that palette is lovely', to: 'ktv');
    // The bubble at its fullest (TWI-039 timeline).
    for (var i = 0; i < 3; i++) {
      await t.pump(const Duration(milliseconds: 250));
    }
    expect(find.text('that palette is lovely'), findsOneWidget);
    await capture(t, 'twi038-tv-sent-bubble');
    await settle(t, 40);

    await t.pumpWidget(const SizedBox());
    onTv.dispose();
    phone.dispose();
    await t.pump(const Duration(minutes: 1));
  });
}
