// SPDX-License-Identifier: MPL-2.0
//
// TWI-021: «Войти с телефона» — the TV's Twitch sign-in page, its code
// already in the link, goes to the family's phones (the `tw` link of
// TWI-038); the phone shows «Войти в Twitch на “ТВ”».

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_device_sync.dart';
import 'package:kinolune/fakes/fake_twitch.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/notices/in_app_notices.dart';
import 'package:kinolune/notices/notifier.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/services/external_links.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/sync/device_sync.dart';
import 'package:kinolune/twitch/twitch_watch_host.dart';
import 'package:kinolune/twitch/twitch_watch_remote.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

void main() {
  setUpAll(loadAppFonts);

  testWidgets('the TV sends its sign-in page to the phone', (t) async {
    setSurface(t, const Size(1920, 1080));
    final lan = FakeSyncLan();
    final tvSync = FakeDeviceSync(
      id: 'ktv',
      name: 'Living room TV',
      kind: SyncDeviceKind.tv,
      lan: lan,
    );
    final phoneSync = FakeDeviceSync(
      id: 'kphone',
      name: 'Phone',
      kind: SyncDeviceKind.phone,
      lan: lan,
    );
    await phoneSync.join((await tvSync.invite()).code);
    final phone = TwitchWatchController(phoneSync)..start();
    final links = <({String url, String? kind})>[];
    phone.links.listen((m) => links.add((url: m.url, kind: m.kind)));

    final helix = FakeTwitchBackend.demo(now: demoNow, signedIn: false);
    final services = await demoServices(twitch: helix, sync: tvSync);
    await services.setShowTwitch(true);
    await t.pumpWidget(
      testApp(services, section: Section.twitch, formFactor: FormFactor.tv),
    );
    await settle(t);
    final button = find.byKey(const ValueKey('twitch-sign-in-button'));
    await t.ensureVisible(button.first);
    await t.tap(button.first);
    await settle(t, 6);
    expect(find.byKey(const ValueKey('twitch-user-code')), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('twitch-sign-in-phone')));
    await settle(t, 4);
    expect(links, hasLength(1));
    expect(links.single.kind, twitchSignInLinkKind);
    expect(links.single.url, contains('twitch.tv/activate'));
    await t.pumpWidget(const SizedBox());
    phone.dispose();
    await settle(t, 2);
    await t.pump(const Duration(minutes: 1));
  });

  // BUG-943: nobody can scan the screen of the phone they hold.
  for (final tv in [false, true]) {
    testWidgets('a tap on the code opens the page, tv: $tv', (t) async {
      setSurface(t, tv ? const Size(1920, 1080) : const Size(390, 844));
      final opened = <Uri>[];
      final saved = openExternalLink;
      openExternalLink = (u) async {
        opened.add(u);
        return true;
      };
      addTearDown(() => openExternalLink = saved);
      final services = await demoServices(
        twitch: FakeTwitchBackend.demo(now: demoNow, signedIn: false),
      );
      await services.setShowTwitch(true);
      await t.pumpWidget(
        testApp(
          services,
          section: Section.twitch,
          formFactor: tv ? FormFactor.tv : FormFactor.phone,
        ),
      );
      await settle(t);
      final button = find.byKey(const ValueKey('twitch-sign-in-button'));
      await t.ensureVisible(button.first);
      await t.tap(button.first);
      await settle(t, 6);
      expect(find.byKey(const ValueKey('twitch-user-code')), findsOneWidget);
      final code = find.byKey(const ValueKey('qr-open'));
      if (tv) {
        expect(code, findsNothing);
      } else {
        await t.tap(code);
        await settle(t, 2);
        expect(opened.single.toString(), contains('twitch.tv/activate'));
        expect(find.byKey(const ValueKey('twitch-user-code')), findsOneWidget);
      }
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(minutes: 1));
    });
  }

  testWidgets('the phone card says what the link is for', (t) async {
    final notices = InAppNotices();
    final watch = TwitchWatchController(NoDeviceSync());
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: kLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: TwitchWatchHost(
          controller: watch,
          notifier: LocalNotifier.banners(notices),
          navigatorKey: GlobalKey<NavigatorState>(),
          phone: true,
          tv: false,
          child: const Text('home'),
        ),
      ),
    );
    watch.onFrame(
      const TwitchWatchFrame(
        action: TwitchWatchAction.link,
        deviceId: 'ktv',
        deviceName: 'Living room TV',
        state: '{"v":1,"url":"https://www.twitch.tv/activate?device-code=KTWQPLMN","kind":"twitch-sign-in"}',
      ),
    );
    await t.pump();
    final l = t.element(find.text('home')).l10n;
    expect(
      notices.current?.title(l),
      l.twitchRemoteSignInNotice('Living room TV'),
    );
    // Not a Twitch page: not a sign-in card.
    notices.clear();
    watch.onFrame(
      const TwitchWatchFrame(
        action: TwitchWatchAction.link,
        deviceId: 'ktv',
        deviceName: 'Living room TV',
        state: '{"v":1,"url":"https://evil.example/x","kind":"twitch-sign-in"}',
      ),
    );
    await t.pump();
    expect(
      notices.current?.title(l),
      l.twitchRemoteLinkNotice('Living room TV'),
    );
    watch.dispose();
  });
}
