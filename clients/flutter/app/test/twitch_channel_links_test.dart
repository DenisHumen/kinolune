// SPDX-License-Identifier: MPL-2.0
//
// TWI-037: «Ссылки канала». The link rule (http and https only, a real
// host, no user info; the domain shown is the one opened), the Helix
// description with clickable links, GQL panels (banner, heading, text,
// links) when the full build has them, «Все панели — на Twitch» and
// «Расширения — на Twitch», a tap opening the system browser (mocked
// `url_launcher`), the QR code on a TV, and the channel page's «О канале»
// in this flavor: the store build never calls the panels loader. Run with
// KINOLUNE_SCREENSHOTS_DIR to save the screenshots of the PR.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_twitch.dart';
import 'package:kinolune/flavor.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/twitch/channel/channel_links.dart';
import 'package:kinolune/screens/twitch/twitch_browse.dart';
import 'package:kinolune/services/external_links.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/theme/kinolune_theme.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

const _desktop = Size(1280, 800);
const _phone = Size(390, 844);
const _tv = Size(960, 540);

Finder _key(String k) => find.byKey(ValueKey(k));

ChannelLink _link(String url) => ChannelLink.parse(url)!;

const _about =
    'Cozy streams every night. Shop: https://shop.example.com/cozy.\n'
    'Discord (https://discord.example.gg/cozy)\n\n'
    'No javascript:alert(1) here, nor ftp://files.example.com.';

final _panels = ChannelPanelsData(
  panels: [
    ChannelPanel(
      id: '901',
      title: 'Support the stream',
      link: _link('https://shop.example.com/cozy'),
      body: [
        PanelBlock.paragraph([
          const PanelRun.text('Thank you!', bold: true),
          const PanelRun.text(' Tips go to '),
          PanelRun.link('my shop', _link('https://shop.example.com/cozy')),
        ]),
        PanelBlock.list([
          [
            const PanelRun.text('Rules: '),
            PanelRun.link('read', _link('https://rules.example.com')),
          ],
          [const PanelRun.text('Be nice')],
        ]),
      ],
    ),
    const ChannelPanel(
      id: '903',
      title: 'Schedule',
      body: [
        PanelBlock.paragraph([PanelRun.text('Mon–Fri, 20:00')]),
      ],
    ),
  ],
  extensionsHidden: 1,
);

Widget _harness(Widget child, {FormFactor ff = FormFactor.desktop}) =>
    FormFactorScope(
      formFactor: ff,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: kLocalizationsDelegates,
        theme: buildKinoluneTheme(ff),
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: RepaintBoundary(key: screenshotKey, child: child),
          ),
        ),
      ),
    );

/// Mocks `url_launcher`: records what would open in the browser.
List<Uri> _mockBrowser({bool opens = true}) {
  final opened = <Uri>[];
  final saved = openExternalLink;
  openExternalLink = (u) async {
    opened.add(u);
    return opens;
  };
  addTearDown(() => openExternalLink = saved);
  return opened;
}

Future<void> _tap(WidgetTester t, Finder f) async {
  await t.ensureVisible(f.first);
  await settle(t, 2);
  await t.tap(f.first);
  await settle(t, 6);
}

void main() {
  setUpAll(loadAppFonts);
  tearDown(() => channelPanelsLoader = null);

  group('links', () {
    test('only http and https with a real host; the domain is opened', () {
      final ok = _link('https://WWW.Example.com/shop?x=1');
      expect(ok.domain, 'example.com');
      expect(ok.url.toString(), 'https://www.example.com/shop?x=1');
      expect(_link('http://shop.example.org:8080/').domain, 'shop.example.org');
      expect(_link('https://пример.укр/').domain, 'пример.укр');
      for (final bad in [
        'javascript:alert(1)',
        'data:text/html,hi',
        'file:///etc/passwd',
        'ftp://example.com',
        'mailto:me@example.com',
        'https://twitch.tv@evil.example/',
        'https://user:pw@example.com',
        'https://localhost/',
        'https://',
        'https://exa mple.com',
        'https://-bad.example',
        'https://example.com:99999999/',
        '//example.com',
        'example.com',
      ]) {
        expect(ChannelLink.parse(bad), isNull, reason: bad);
      }
    });

    test('the description: bare URLs become links, punctuation stays', () {
      final blocks = descriptionBlocks(_about);
      expect(blocks, hasLength(2));
      final links = blocks.expand((b) => b.links).map((l) => '$l').toList();
      expect(links, [
        'https://shop.example.com/cozy',
        'https://discord.example.gg/cozy',
      ]);
      final first = blocks.first.paragraph;
      expect(first.where((r) => r.isBreak), hasLength(1));
      expect(
        first.map((r) => r.text).join(),
        'Cozy streams every night. Shop: https://shop.example.com/cozy.\n'
        'Discord (https://discord.example.gg/cozy)',
      );
      expect(descriptionBlocks('  \n\n '), isEmpty);
    });

    test('link count: panels and description, without doubles', () {
      final data = ChannelLinksData.of(_about, _panels);
      expect(data.fromPanels, isTrue);
      expect(data.linkCount, 3);
      expect(ChannelLinksData.of(_about, null).linkCount, 2);
      expect(ChannelLinksData.of(null, null).linkCount, 0);
    });

    test('store builds never call the panels loader', () async {
      var calls = 0;
      channelPanelsLoader = (_) async {
        calls++;
        return _panels;
      };
      expect(await loadChannelPanels('7001', full: false), isNull);
      expect(calls, 0);
      expect(await loadChannelPanels('7001', full: true), same(_panels));
      expect(calls, 1);
      expect(await loadChannelPanels(null, full: true), isNull);
      channelPanelsLoader = (_) async => throw StateError('gql down');
      expect(await loadChannelPanels('7001', full: true), isNull);
    });
  });

  group('«Ссылки канала»', () {
    testWidgets('without panels: description links and panels on Twitch', (
      t,
    ) async {
      setSurface(t, _desktop);
      final opened = _mockBrowser();
      await t.pumpWidget(
        _harness(
          ChannelLinksView(
            data: ChannelLinksData.of(_about, null),
            channelUrl: 'https://www.twitch.tv/pixelheron',
          ),
        ),
      );
      await settle(t);
      final l = t.element(find.byType(ChannelLinksView)).l10n;
      expect(find.textContaining('Cozy streams every night'), findsOneWidget);
      expect(
        find.text(l.twitchLinksOpensInBrowser('shop.example.com')),
        findsOneWidget,
      );
      expect(
        find.text(l.twitchLinksOpensInBrowser('discord.example.gg')),
        findsOneWidget,
      );
      expect(find.textContaining('files.example.com'), findsOneWidget);
      expect(_key('twitch-channel-link-ftp://files.example.com'), findsNothing);
      expect(_key('twitch-channel-panels'), findsOneWidget);
      expect(_key('twitch-channel-extensions'), findsNothing);
      await capture(t, 'twi037-desktop-description');

      await _tap(t, _key('twitch-channel-link-https://shop.example.com/cozy'));
      expect(opened, [Uri.parse('https://shop.example.com/cozy')]);

      // The link in the text is clickable too.
      await t.tapOnText(
        find.textRange.ofSubstring('discord.example.gg/cozy').first,
      );
      await settle(t, 4);
      expect(opened.last, Uri.parse('https://discord.example.gg/cozy'));

      expect(_key('twitch-link-qr'), findsNothing);
      // «Все панели — на Twitch»: the usual «Открыть на Twitch» dialog.
      await _tap(t, _key('twitch-channel-panels'));
      expect(_key('twitch-open-dialog'), findsOneWidget);
      expect(
        find.text('https://www.twitch.tv/pixelheron/about'),
        findsOneWidget,
      );
    });

    testWidgets('panels: banner link, text, lists, extensions on Twitch', (
      t,
    ) async {
      setSurface(t, _phone);
      final opened = _mockBrowser();
      await t.pumpWidget(
        _harness(
          ChannelLinksView(
            data: ChannelLinksData.of(_about, _panels),
            channelUrl: 'https://www.twitch.tv/pixelheron',
          ),
          ff: FormFactor.phone,
        ),
      );
      await settle(t);
      final l = t.element(find.byType(ChannelLinksView)).l10n;
      expect(_key('twitch-panel-901'), findsOneWidget);
      expect(_key('twitch-panel-903'), findsOneWidget);
      expect(find.text('Support the stream'), findsNWidgets(2));
      expect(find.text('•'), findsNWidgets(2));
      expect(_key('twitch-channel-panels'), findsNothing);
      expect(_key('twitch-channel-extensions'), findsOneWidget);
      expect(find.text(l.twitchLinksExtensionsOnTwitch), findsOneWidget);
      await capture(t, 'twi037-phone-panels');

      final banner = _key(
        'twitch-panel-901-link-https://shop.example.com/cozy',
      );
      await _tap(t, banner);
      expect(opened, [Uri.parse('https://shop.example.com/cozy')]);
      await _tap(t, _key('twitch-panel-901-link-https://rules.example.com'));
      expect(opened.last, Uri.parse('https://rules.example.com'));
    });

    testWidgets('no browser: the QR code instead', (t) async {
      setSurface(t, _desktop);
      final opened = _mockBrowser(opens: false);
      await t.pumpWidget(
        _harness(
          ChannelLinksView(
            data: ChannelLinksData.of(_about, null),
            channelUrl: 'https://www.twitch.tv/pixelheron',
          ),
        ),
      );
      await settle(t);
      await _tap(t, _key('twitch-channel-link-https://shop.example.com/cozy'));
      expect(opened, hasLength(1));
      expect(_key('twitch-link-qr'), findsOneWidget);
    });

    testWidgets('TV: a QR code for the phone, the browser is not asked', (
      t,
    ) async {
      setSurface(t, _tv);
      final opened = _mockBrowser();
      await t.pumpWidget(
        _harness(
          ChannelLinksView(
            data: ChannelLinksData.of(_about, _panels),
            channelUrl: 'https://www.twitch.tv/pixelheron',
          ),
          ff: FormFactor.tv,
        ),
      );
      await settle(t);
      final l = t.element(find.byType(ChannelLinksView)).l10n;
      await _tap(
        t,
        _key('twitch-panel-901-link-https://shop.example.com/cozy'),
      );
      expect(opened, isEmpty);
      expect(_key('twitch-link-qr'), findsOneWidget);
      expect(find.text(l.twitchLinksOpenOnPhone), findsOneWidget);
      expect(
        t.widget<Text>(_key('twitch-link-qr-domain')).data,
        'shop.example.com',
      );
      expect(find.text('https://shop.example.com/cozy'), findsWidgets);
      await capture(t, 'twi037-tv-qr');
    });

    testWidgets('tab label: chain, name and the number of links', (t) async {
      await t.pumpWidget(_harness(const ChannelLinksTabLabel(count: 3)));
      await settle(t, 2);
      final l = t.element(find.byType(ChannelLinksTabLabel)).l10n;
      expect(find.text(l.twitchLinksTab), findsOneWidget);
      expect(find.text('3'), findsOneWidget);
      expect(find.bySemanticsLabel(l.twitchLinksTabCount(3)), findsOneWidget);
    });
  });

  testWidgets('channel page «О канале»: panels only in full builds', (t) async {
    setSurface(t, _desktop);
    final asked = <String>[];
    channelPanelsLoader = (id) async {
      asked.add(id);
      return _panels;
    };
    final helix = FakeTwitchBackend.demo(now: demoNow);
    final services = await twitchServices(twitch: helix);
    await t.pumpWidget(
      testApp(
        services,
        formFactor: FormFactor.desktop,
        section: Section.twitch,
      ),
    );
    await settle(t);
    final context = t.element(_key('twitch-favorite-quietkettle'));
    openTwitchChannel(context, services.twitch.channelOf('pixelheron'));
    await settle(t, 16);
    await _tap(t, _key('twitch-channel-tab-about'));
    expect(find.text('Cozy strategy nights and long talks.'), findsOneWidget);
    if (AppFlavor.twitchNative) {
      expect(asked, ['7001']);
      expect(_key('twitch-panel-901'), findsOneWidget);
      expect(_key('twitch-channel-extensions'), findsOneWidget);
      expect(_key('twitch-channel-panels'), findsNothing);
    } else {
      expect(asked, isEmpty, reason: 'no GQL from a store build');
      expect(_key('twitch-panel-901'), findsNothing);
      expect(_key('twitch-channel-panels'), findsOneWidget);
    }
    await capture(t, 'twi037-desktop-about-${AppFlavor.name}');
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });
}
