// SPDX-License-Identifier: MPL-2.0
//
// TWI-038: the chat on the phone while the stream plays on the TV. Two
// fake devices of one family: the TV tells which stream it plays, the
// phone shows the banner, opens that chat (held back by the latency),
// follows a channel switch and keeps the chat when the stream ends; a link
// the TV sends «на телефон» arrives as a card.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/features/twitch/chat/chat_model.dart';
import 'package:kinolune/features/twitch/chat/delayed_feed.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/notices/in_app_notices.dart';
import 'package:kinolune/notices/notifier.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/screens/twitch/channel/channel_links.dart';
import 'package:kinolune/screens/twitch/twitch_remote_chat_screen.dart';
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
    name: 'TV',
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
  title: 'Late night',
  latencyMs: 4000,
);

const _raid = TwitchWatchState(login: 'raid_target', displayName: 'RaidTarget');

Widget _app(
  Widget child, {
  GlobalKey<NavigatorState>? navigatorKey,
  AppServices? services,
}) {
  final app = FormFactorScope(
    formFactor: FormFactor.phone,
    child: MaterialApp(
      navigatorKey: navigatorKey,
      debugShowCheckedModeBanner: false,
      locale: const Locale('en'),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: kLocalizationsDelegates,
      theme: buildKinoluneTheme(FormFactor.phone),
      home: child,
    ),
  );
  return services == null ? app : Services(services: services, child: app);
}

/// A chat that waits for its connection never stands still.
Future<void> _calm(WidgetTester t) async {
  for (var i = 0; i < 12; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  group('controller', () {
    test('the phone hears the TV, a switch and the end', () async {
      final (tvSync, phoneSync) = await _pair();
      var now = DateTime(2026, 12, 11, 20);
      final tv = TwitchWatchController(tvSync, clock: () => now);
      final phone = TwitchWatchController(phoneSync, clock: () => now)..start();
      final started = <String>[];
      final changes = <TwitchWatchChange>[];
      phone.started.listen((w) => started.add(w.state.login));
      phone.changes.listen(changes.add);

      tv.startWatching(_cozy);
      await pumpEventQueue();
      expect(phone.streams.single.state, _cozy);
      expect(phone.streams.single.deviceName, 'TV');
      expect(started, ['cozy_caster']);
      // Only the latency moved: no new banner, no switch.
      tv.startWatching(
        const TwitchWatchState(
          login: 'cozy_caster',
          userId: '7001',
          displayName: 'CozyCaster',
          title: 'Late night',
          latencyMs: 4500,
        ),
      );
      await pumpEventQueue();
      expect(started, hasLength(1));

      tv.startWatching(_raid);
      await pumpEventQueue();
      expect(changes.single, isA<TwitchWatchSwitched>());
      expect((changes.single as TwitchWatchSwitched).to.login, 'raid_target');
      expect(started, ['cozy_caster', 'raid_target']);

      // A newer player took over: the old one's stop does nothing.
      tv.stopWatching(login: 'cozy_caster');
      await pumpEventQueue();
      expect(phone.streams, hasLength(1));
      tv.stopWatching(login: 'raid_target');
      await pumpEventQueue();
      expect(phone.streams, isEmpty);
      expect(phone.of('ktv')!.ended, isTrue);
      expect(changes.last, isA<TwitchWatchEnded>());
      // The TV sent watching, watching (latency kept quiet), watching, ended.
      expect(tvSync.sentTwitch.map((s) => s.action.name), [
        'watching',
        'watching',
        'ended',
      ]);
      tv.dispose();
      phone.dispose();
    });

    test('a TV that goes quiet ends after 30 s', () async {
      final (tvSync, phoneSync) = await _pair();
      var now = DateTime(2026, 12, 11, 20);
      final tv = TwitchWatchController(tvSync, clock: () => now);
      final phone = TwitchWatchController(phoneSync, clock: () => now)..start();
      tv.startWatching(_cozy);
      await pumpEventQueue();
      now = now.add(const Duration(seconds: 20));
      phone.sweep();
      expect(phone.streams, hasLength(1));
      now = now.add(const Duration(seconds: 11));
      phone.sweep();
      expect(phone.streams, isEmpty);
      tv.dispose();
      phone.dispose();
    });

    test('the state is plain public data and bad states are dropped', () {
      final json = jsonEncode(_cozy.toJson());
      expect(TwitchWatchState.fromJson(json), _cozy);
      expect(json, isNot(contains('token')));
      expect(TwitchWatchState.fromJson('{"v":1,"login":"bad login!"}'), isNull);
      expect(TwitchWatchState.fromJson('not json'), isNull);
    });

    test('a link reaches only the device it is for', () async {
      final (tvSync, phoneSync) = await _pair();
      final tv = TwitchWatchController(tvSync);
      final phone = TwitchWatchController(phoneSync)..start();
      final links = <String>[];
      phone.links.listen((m) => links.add(m.url));
      expect(
        await tv.sendLink('https://shop.example.com/x', to: 'kphone'),
        isTrue,
      );
      expect(
        await tv.sendLink('https://shop.example.com/y', to: 'kother'),
        isTrue,
      );
      await pumpEventQueue();
      expect(links, ['https://shop.example.com/x']);
      tv.dispose();
      phone.dispose();
    });
  });

  group('sent', () {
    test('the TV hears a message the phone posted to its stream', () async {
      final (tvSync, phoneSync) = await _pair();
      final tv = TwitchWatchController(tvSync)..start();
      final phone = TwitchWatchController(phoneSync)..start();
      final heard = <String>[];
      tv.sent.listen((m) => heard.add(m.text));
      tv.startWatching(_cozy);
      await pumpEventQueue();
      await phone.sendSent('cozy_caster', 'hello', to: 'ktv');
      // Another channel than the TV plays: no bubble there.
      await phone.sendSent('raid_target', 'wrong', to: 'ktv');
      await pumpEventQueue();
      expect(heard, ['hello']);
      tv.stopWatching();
      await phone.sendSent('cozy_caster', 'late', to: 'ktv');
      await pumpEventQueue();
      expect(heard, ['hello']);
      tv.dispose();
      phone.dispose();
    });

    testWidgets('the delayed feed reports posted messages only', (t) async {
      final inner = ManualChatFeed(canSend: true);
      final posted = <String>[];
      final feed = DelayedChatFeed(inner, onSent: posted.add);
      await feed.send('hi');
      inner.sendResult = const ChatDropped(
        code: 'msg_duplicate',
        message: 'dup',
      );
      await feed.send('again');
      expect(posted, ['hi']);
      feed.close();
    });
  });

  group('delayed chat', () {
    testWidgets('batches wait for the latency; off releases them', (t) async {
      final inner = ManualChatFeed();
      final feed = DelayedChatFeed(inner, delay: const Duration(seconds: 4));
      final got = <int>[];
      feed.updates.listen((b) => got.add(b.length));
      inner.add(const [LineDeleted('a')]);
      await t.pump(const Duration(seconds: 3));
      expect(got, isEmpty);
      await t.pump(const Duration(seconds: 1));
      expect(got, [1]);
      inner.add(const [LineDeleted('b'), LineDeleted('c')]);
      await t.pump(const Duration(seconds: 1));
      feed.delay = Duration.zero;
      await t.pump();
      expect(got, [1, 2]);
      inner.add(const [LineDeleted('d')]);
      await t.pump();
      expect(got, [1, 2, 1]);
      feed.close();
      feed.close();
    });
  });

  group('phone', () {
    testWidgets('banner → chat of the TV channel; switch; end', (t) async {
      final (tvSync, phoneSync) = await _pair();
      final services = await twitchServices();
      final tv = TwitchWatchController(tvSync);
      final phone = TwitchWatchController(phoneSync)..start();
      final notices = InAppNotices();
      final nav = GlobalKey<NavigatorState>();
      final opened = <String>[];
      final feeds = <ManualChatFeed>[];
      await t.pumpWidget(
        _app(
          TwitchWatchHost(
            controller: phone,
            notifier: LocalNotifier.banners(notices),
            navigatorKey: nav,
            phone: true,
            tv: false,
            child: const Scaffold(body: Text('home')),
          ),
          navigatorKey: nav,
          services: services,
        ),
      );
      tv.startWatching(_cozy);
      await t.pump();
      final notice = [
        ?notices.current,
        ...notices.queued,
      ].firstWhere((n) => n.id == twitchWatchNoticeId('ktv'));
      final l = t.element(find.text('home')).l10n;
      expect(notice.title(l), l.twitchRemoteChatNotice('TV', 'CozyCaster'));

      nav.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => TwitchRemoteChatScreen(
            controller: phone,
            deviceId: 'ktv',
            chat: (context, login) async {
              opened.add(login);
              final f = ManualChatFeed(channel: login, canSend: true);
              feeds.add(f);
              return f;
            },
          ),
        ),
      );
      await _calm(t);
      expect(opened, ['cozy_caster']);
      expect(find.text('CozyCaster'), findsOneWidget);
      expect(
        find.textContaining(l.twitchRemoteChatOnDevice('TV')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('twitch-remote-chat-ended')),
        findsNothing,
      );

      tv.startWatching(_raid);
      await _calm(t);
      expect(opened, ['cozy_caster', 'raid_target']);
      expect(
        find.text(l.twitchRemoteChatSwitched('TV', 'RaidTarget')),
        findsOneWidget,
      );
      expect(find.text('RaidTarget'), findsOneWidget);

      tv.stopWatching();
      await _calm(t);
      expect(
        find.byKey(const ValueKey('twitch-remote-chat-ended')),
        findsOneWidget,
      );
      expect(find.text(l.twitchRemoteChatEnded('TV')), findsOneWidget);
      // The chat stays.
      expect(feeds.last.channel, 'raid_target');
      await t.pumpWidget(const SizedBox());
      tv.dispose();
      phone.dispose();
      // The notice's and the snack bar's own timers.
      await t.pump(const Duration(minutes: 1));
    });

    testWidgets('two TVs: the chat moves to the one picked', (t) async {
      final (tvSync, phoneSync) = await _pair();
      final services = await twitchServices();
      final tv = TwitchWatchController(tvSync);
      final phone = TwitchWatchController(phoneSync)..start();
      final opened = <String>[];
      tv.startWatching(_cozy);
      await t.pump();
      // A second TV of the family (frames as the core hands them over).
      phone.onFrame(
        TwitchWatchFrame(
          action: TwitchWatchAction.watching,
          deviceId: 'ktv2',
          deviceName: 'Bedroom',
          state: jsonEncode(_raid.toJson()),
        ),
      );
      await t.pumpWidget(
        _app(
          TwitchRemoteChatScreen(
            controller: phone,
            deviceId: 'ktv',
            chat: (context, login) async {
              opened.add(login);
              return ManualChatFeed(channel: login);
            },
          ),
          services: services,
        ),
      );
      await _calm(t);
      expect(opened, ['cozy_caster']);
      await t.tap(find.byKey(const ValueKey('twitch-remote-chat-device')));
      await _calm(t);
      await t.tap(find.byKey(const ValueKey('twitch-remote-chat-device-ktv2')));
      await _calm(t);
      expect(opened, ['cozy_caster', 'raid_target']);
      expect(find.text('RaidTarget'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      tv.dispose();
      phone.dispose();
      await t.pump(const Duration(minutes: 1));
    });

    testWidgets('a TV shows no banner', (t) async {
      final (tvSync, phoneSync) = await _pair();
      final sender = TwitchWatchController(phoneSync);
      final onTv = TwitchWatchController(tvSync)..start();
      final notices = InAppNotices();
      await t.pumpWidget(
        _app(
          TwitchWatchHost(
            controller: onTv,
            notifier: LocalNotifier.banners(notices),
            navigatorKey: GlobalKey<NavigatorState>(),
            phone: false,
            tv: true,
            child: const SizedBox(),
          ),
        ),
      );
      sender.startWatching(_cozy);
      await sender.sendLink('https://shop.example.com/x');
      await t.pump();
      expect(notices.current, isNull);
      await t.pumpWidget(const SizedBox());
      sender.dispose();
      onTv.dispose();
    });

    testWidgets('«Отправить на телефон» sends the link', (t) async {
      final (tvSync, phoneSync) = await _pair();
      final onTv = TwitchWatchController(tvSync);
      final phone = TwitchWatchController(phoneSync)..start();
      final links = <String>[];
      phone.links.listen((m) => links.add(m.url));
      await t.pumpWidget(
        _app(
          TwitchWatchHost(
            controller: onTv,
            notifier: LocalNotifier.banners(InAppNotices()),
            navigatorKey: GlobalKey<NavigatorState>(),
            phone: false,
            tv: true,
            child: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showChannelLinkQr(
                    context,
                    ChannelLink.parse('https://shop.example.com/cozy')!,
                  ),
                  child: const Text('qr'),
                ),
              ),
            ),
          ),
        ),
      );
      await t.tap(find.text('qr'));
      await _calm(t);
      await t.tap(find.byKey(const ValueKey('twitch-link-to-phone')));
      await _calm(t);
      expect(links, ['https://shop.example.com/cozy']);
      expect(find.byKey(const ValueKey('twitch-link-qr')), findsNothing);
      await t.pumpWidget(const SizedBox());
      onTv.dispose();
      phone.dispose();
    });
  });
}
