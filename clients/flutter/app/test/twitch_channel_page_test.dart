// SPDX-License-Identifier: MPL-2.0
//
// The full channel page (TWI-036) over the fake Helix (made-up channels):
// «Главная» live and offline (last broadcast with «Продолжить», the next
// stream with «Напомнить», the week's clips, recent broadcasts), «Записи»
// filters and sort, «Категории» filtering «Записи», «Клипы» periods and a
// clip playing in the app through the official embed page, «Расписание»,
// «О канале» with the followers' total, the TV remote walking the page,
// and the phone, desktop and TV layouts. Run with KINOLUNE_SCREENSHOTS_DIR
// to save the screenshots of the PR.

import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_twitch.dart';
import 'package:kinolune/integration/player.dart' show SystemPip;
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/twitch/channel/channel_data.dart';
import 'package:kinolune/screens/twitch/channel/channel_reminders.dart';
import 'package:kinolune/screens/twitch/channel/channel_tabs.dart';
import 'package:kinolune/screens/twitch/channel/clip_player.dart';
import 'package:kinolune/screens/twitch/twitch_browse.dart';
import 'package:kinolune/screens/twitch/twitch_embed_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/twitch/twitch_models.dart';
import 'package:kinolune/twitch/twitch_service.dart';
import 'package:kinolune/widgets/focusable.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

const _desktop = Size(1280, 800);
const _phone = Size(390, 844);
const _tv = Size(960, 540);

Finder _key(String k) => find.byKey(ValueKey(k));

Future<void> _tap(WidgetTester t, Finder f) async {
  await showClear(t, f.first);
  await settle(t, 4);
  await t.tap(f.first);
  await settle(t, 10);
}

/// The Streams section with the channel page of [login] open.
Future<(AppServices, FakeTwitchBackend)> _open(
  WidgetTester t,
  String login, {
  Size size = _desktop,
  FormFactor ff = FormFactor.desktop,
  bool signedIn = true,
}) async {
  setSurface(t, size);
  final helix = FakeTwitchBackend.demo(now: demoNow, signedIn: signedIn);
  final services = await twitchServices(twitch: helix);
  await t.pumpWidget(
    testApp(services, formFactor: ff, section: Section.twitch),
  );
  await settle(t);
  final context = t.element(_key('twitch-favorite-quietkettle'));
  openTwitchChannel(context, services.twitch.channelOf(login));
  await settle(t, 16);
  expect(_key('twitch-channel-page-$login'), findsOneWidget);
  return (services, helix);
}

Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

AppLocalizations _l(WidgetTester t) =>
    t.element(find.byType(Scaffold).last).l10n;

/// Pages the clip player opened, with the messages the page can post.
class _ClipSurfaces {
  final pages = <String>[];
  final bases = <Uri>[];
  final posts = <void Function(String)>[];
  final scripts = <String>[];

  TwitchEmbedSurface call({
    required String html,
    required Uri baseUrl,
    required void Function(String message) onMessage,
    required void Function(Uri url) onExternalLink,
    void Function(bool fullscreen)? onFullscreen,
    VoidCallback? onBack,
  }) {
    pages.add(html);
    bases.add(baseUrl);
    posts.add(onMessage);
    return _Surface(scripts);
  }
}

class _Surface implements TwitchEmbedSurface {
  _Surface(this.scripts);

  final List<String> scripts;

  @override
  Widget build(BuildContext context) =>
      const SizedBox.expand(key: ValueKey('fake-clip-webview'));

  @override
  Future<void> runJavaScript(String script) async => scripts.add(script);

  @override
  void dispose() {}
}

/// Whether the focused node is inside the widget with key [k].
bool _focusIn(String k) {
  final ctx = FocusManager.instance.primaryFocus?.context;
  if (ctx == null) return false;
  var found = false;
  bool visit(Element e) {
    if (e.widget.key == ValueKey(k)) {
      found = true;
      return false;
    }
    return true;
  }

  if (ctx.widget.key == ValueKey(k)) return true;
  ctx.visitAncestorElements(visit);
  return found;
}

void main() {
  setUpAll(loadAppFonts);
  tearDown(() => debugTwitchClipSurface = null);

  group('data', () {
    test('clip periods count back from now', () {
      expect(
        TwitchClipPeriod.day.since(demoNow),
        demoNow.subtract(const Duration(hours: 24)),
      );
      expect(
        TwitchClipPeriod.month.since(demoNow),
        demoNow.subtract(const Duration(days: 30)),
      );
      expect(TwitchClipPeriod.all.since(demoNow), isNull);
    });

    test('categories: live game first, then the most played', () {
      TwitchChapter ch(String id, int from, int? to) => TwitchChapter(
        gameId: id,
        gameName: 'G$id',
        start: Duration(minutes: from),
        end: to == null ? null : Duration(minutes: to),
      );
      final vod = TwitchVideo(
        id: '1',
        userId: 'u',
        login: 'l',
        displayName: 'L',
        title: 't',
        publishedAt: demoNow,
        duration: const Duration(minutes: 300),
        chapters: [ch('a', 0, 20), ch('b', 20, 200), ch('a', 200, null)],
      );
      const live = TwitchStream(
        userId: 'u',
        login: 'l',
        displayName: 'L',
        title: 'now',
        viewers: 1,
        gameId: 'c',
        gameName: 'Gc',
      );
      expect(channelCategories(null, [vod]).map((c) => c.id), ['b', 'a']);
      expect(channelCategories(live, [vod]).map((c) => c.id), ['c', 'b', 'a']);
    });

    test('description links: http(s) only, no trailing stop, no doubles', () {
      expect(
        descriptionLinks(
          'Merch: https://shop.example.com/heron. Discord https://discord.example/x, '
          'again https://shop.example.com/heron ftp://nope.example javascript:alert(1)',
        ).map((u) => u.toString()),
        ['https://shop.example.com/heron', 'https://discord.example/x'],
      );
    });

    test('the clip page embeds only a checked clip id', () {
      final html = twitchClipHtml('calmheronsiegewin', parent: 'kino.test');
      expect(
        html,
        contains(
          'https://clips.twitch.tv/embed?clip=calmheronsiegewin&amp;parent=kino.test',
        ),
      );
      expect(html, isNot(contains('gql')));
      expect(
        () => twitchClipHtml('"><script>alert(1)</script>'),
        throwsArgumentError,
      );
    });
  });

  testWidgets('«Главная» of a live channel', (t) async {
    final (services, helix) = await _open(t, 'pixelheron');
    final l = _l(t);
    expect(_key('twitch-channel-tab-home'), findsOneWidget);
    // One picture of the stream, over the page: what is on, by how many
    // watched, and the main action.
    expect(_key('twitch-watch-live'), findsOneWidget);
    expect(find.text('Grand campaign, day 12'), findsWidgets);
    expect(find.text('18,400'), findsOneWidget);
    expect(find.text(l.twitchLiveBadge), findsWidgets);
    // The next stream with «Напомнить».
    expect(_key('twitch-channel-home-next'), findsOneWidget);
    expect(_key('twitch-remind-s4'), findsOneWidget);
    // The best clips of the last 7 days, most viewed first.
    expect(_key('twitch-home-clip-calmheronsiegewin'), findsOneWidget);
    expect(_key('twitch-home-clip-heronlaughsforever'), findsOneWidget);
    expect(_key('twitch-home-clip-heronmonthlyclutch'), findsNothing);
    expect(helix.calls, contains('followers'));
    // Recent broadcasts with their chapter bar.
    expect(_key('twitch-vod-9101'), findsOneWidget);
    await capture(t, 'twi036-desktop-home-live');

    // The frame plays the stream (the store route without a player:
    // «Открыть на Twitch»).
    TwitchPlayTarget? played;
    services.twitch.embedPlayer = (_, target) async => played = target;
    await _tap(t, _key('twitch-watch-live'));
    expect(played?.login, 'pixelheron');
    expect(played?.isLive, isTrue);
    await _close(t);
  });

  testWidgets('«Главная» offline: last broadcast with «Продолжить»', (t) async {
    final (services, _) = await _open(t, 'embertide');
    final l = _l(t);
    expect(_key('twitch-watch-live'), findsNothing);
    expect(
      t.widget<KButton>(_key('twitch-channel-home-continue')).label,
      l.twitchChannelContinue,
    );
    TwitchPlayTarget? played;
    services.twitch.embedPlayer = (_, target) async => played = target;
    await _tap(t, _key('twitch-channel-home-continue'));
    expect(played?.videoId, '9105');
    expect(played?.startAt, const Duration(minutes: 30));
    await capture(t, 'twi036-desktop-home-offline');
    await _close(t);
  });

  testWidgets('«Напомнить» turns on the bell and is undone', (t) async {
    final (services, _) = await _open(t, 'embertide');
    final twitch = services.twitch;
    final l = _l(t);
    expect(twitch.isFavorite('embertide'), isFalse);
    final remind = _key('twitch-remind-s3');
    expect(t.widget<KButton>(remind).label, l.twitchChannelRemind);

    await _tap(t, remind);
    expect(twitch.isFavorite('embertide'), isTrue);
    expect(twitch.notifyOf('embertide'), isTrue);
    expect(t.widget<KButton>(remind).label, l.twitchChannelReminderOn);
    expect(find.text(l.twitchChannelReminderSet('EmberTide')), findsOneWidget);
    final saved = jsonDecode(
      (await services.preferences.read(twitchRemindersKey))!,
    );
    expect(saved, [containsPair('segment', 's3')]);

    // Cancelled: what the reminder switched on goes back off.
    await _tap(t, remind);
    expect(twitch.isFavorite('embertide'), isFalse);
    expect(t.widget<KButton>(remind).label, l.twitchChannelRemind);
    expect(await services.preferences.read(twitchRemindersKey), isNull);
    await _close(t);
  });

  testWidgets('a reminder on a favourite keeps its own bell', (t) async {
    final (services, _) = await _open(t, 'pixelheron');
    final twitch = services.twitch;
    await twitch.setNotify('pixelheron', true);
    await _tap(t, _key('twitch-channel-tab-schedule'));
    await _tap(t, _key('twitch-remind-s4'));
    await _tap(t, _key('twitch-remind-s4'));
    expect(twitch.isFavorite('pixelheron'), isTrue);
    expect(twitch.notifyOf('pixelheron'), isTrue);
    await _close(t);
  });

  testWidgets('«Записи»: type filter and «Популярные»', (t) async {
    final (_, helix) = await _open(t, 'pixelheron');
    await _tap(t, _key('twitch-channel-tab-videos'));
    expect(_key('twitch-vod-9101'), findsOneWidget);
    expect(_key('twitch-vod-9106'), findsNothing);

    await _tap(t, _key('twitch-videos-type'));
    await _tap(t, _key('twitch-videos-type-highlight'));
    expect(_key('twitch-vod-9106'), findsOneWidget);
    expect(_key('twitch-vod-9110'), findsOneWidget);
    double x(String id) => t.getTopLeft(_key('twitch-vod-$id')).dx;
    expect(x('9106'), lessThan(x('9110')), reason: 'newest first');

    await _tap(t, _key('twitch-videos-sort'));
    await _tap(t, _key('twitch-videos-sort-views'));
    expect(helix.videoQueries, contains('7001:highlight:views'));
    expect(x('9110'), lessThan(x('9106')), reason: 'most viewed first');

    await _tap(t, _key('twitch-videos-type'));
    await _tap(t, _key('twitch-videos-type-upload'));
    expect(_key('twitch-vod-9108'), findsOneWidget);
    expect(_key('twitch-vod-9106'), findsNothing);
    await capture(t, 'twi036-desktop-videos');
    await _close(t);
  });

  testWidgets('«Категории»: a game filters «Записи»', (t) async {
    final (_, _) = await _open(t, 'pixelheron');
    await _tap(t, _key('twitch-channel-tab-categories'));
    expect(_key('twitch-channel-category-501'), findsOneWidget);
    expect(_key('twitch-channel-category-503'), findsOneWidget);
    await capture(t, 'twi036-desktop-categories');

    await _tap(t, _key('twitch-channel-category-503'));
    expect(_key('twitch-channel-body-videos'), findsOneWidget);
    expect(_key('twitch-videos-game'), findsOneWidget);
    expect(_key('twitch-vod-9101'), findsOneWidget);

    await _tap(t, _key('twitch-videos-game'));
    expect(_key('twitch-videos-game'), findsNothing);
    await _close(t);
  });

  testWidgets('«Клипы»: periods, then a clip plays in the app', (t) async {
    final (services, helix) = await _open(t, 'pixelheron');
    await _tap(t, _key('twitch-channel-tab-clips'));
    // 7 days by default, loaded with «Главная».
    expect(_key('twitch-clip-calmheronsiegewin'), findsOneWidget);
    expect(_key('twitch-clip-heronlaughsforever'), findsOneWidget);
    expect(_key('twitch-clip-heronmonthlyclutch'), findsNothing);

    await _tap(t, _key('twitch-clips-period'));
    await _tap(t, _key('twitch-clips-period-day'));
    expect(_key('twitch-clip-calmheronsiegewin'), findsOneWidget);
    expect(_key('twitch-clip-heronlaughsforever'), findsNothing);

    await _tap(t, _key('twitch-clips-period'));
    await _tap(t, _key('twitch-clips-period-month'));
    expect(_key('twitch-clip-heronmonthlyclutch'), findsOneWidget);
    expect(_key('twitch-clip-heronfirstcampaign'), findsNothing);

    await _tap(t, _key('twitch-clips-period'));
    await _tap(t, _key('twitch-clips-period-all'));
    expect(_key('twitch-clip-heronfirstcampaign'), findsOneWidget);
    final day = TwitchClipPeriod.day.since(demoNow)!.millisecondsSinceEpoch;
    expect(helix.clipQueries, containsAll(['7001:$day', '7001:all']));
    await capture(t, 'twi036-desktop-clips');

    // A web view exists (the embed is registered): the clip plays here.
    final surfaces = _ClipSurfaces();
    debugTwitchClipSurface = surfaces.call;
    services.twitch.embedPlayer = (_, _) async {};
    await _tap(t, _key('twitch-clip-heronfirstcampaign'));
    expect(_key('twitch-clip-player-heronfirstcampaign'), findsOneWidget);
    expect(surfaces.pages.single, contains('clips.twitch.tv/embed?clip='));
    expect(surfaces.pages.single, isNot(contains('gql')));
    expect(surfaces.bases.single.scheme, 'https');
    expect(_key('twitch-clip-loading'), findsOneWidget);
    surfaces.posts.single('{"event":"ready"}');
    await settle(t, 2);
    expect(_key('twitch-clip-loading'), findsNothing);
    await capture(t, 'twi036-desktop-clip-player');
    await _tap(t, _key('twitch-clip-back'));
    expect(_key('twitch-clip-player-heronfirstcampaign'), findsNothing);
    // BUG-263: a Mac's window was closed, the app stays: silent at once.
    await _tap(t, _key('twitch-clip-heronfirstcampaign'));
    expect(surfaces.scripts, isEmpty);
    SystemPip.instance.dismissals.value++;
    expect(surfaces.scripts.single, contains('remove()'));
    await settle(t);
    expect(_key('twitch-clip-player-heronfirstcampaign'), findsNothing);
    expect(_key('twitch-channel-page-pixelheron'), findsOneWidget);
    await _close(t);
  });

  testWidgets('no web view: the clip opens on Twitch', (t) async {
    final (services, _) = await _open(t, 'pixelheron');
    expect(services.twitch.embedPlayer, isNull);
    await _tap(t, _key('twitch-home-clip-calmheronsiegewin'));
    expect(_key('twitch-open-dialog'), findsOneWidget);
    expect(
      find.text('https://clips.twitch.tv/calmheronsiegewin'),
      findsOneWidget,
    );
    await _close(t);
  });

  testWidgets('«О канале»: followers, partner, panels on Twitch', (t) async {
    final (_, _) = await _open(t, 'pixelheron');
    final l = _l(t);
    await _tap(t, _key('twitch-channel-tab-about'));
    expect(
      t.widget<Text>(_key('twitch-channel-about-facts')).data,
      '${l.twitchChannelFollowers(128904, '128,904')} · '
      '${l.twitchChannelPartner}',
    );
    expect(find.text('Cozy strategy nights and long talks.'), findsOneWidget);
    await _tap(t, _key('twitch-channel-panels'));
    expect(find.text('https://www.twitch.tv/pixelheron/about'), findsOneWidget);
    await capture(t, 'twi036-desktop-about');
    await _close(t);
  });

  testWidgets('signed out: the cache, no Helix-only parts', (t) async {
    final (_, helix) = await _open(t, 'pixelheron', signedIn: false);
    expect(helix.calls, isNot(contains('followers')));
    await _tap(t, _key('twitch-channel-tab-clips'));
    final l = _l(t);
    expect(find.text(l.twitchNoClips), findsOneWidget);
    await _tap(t, _key('twitch-channel-tab-about'));
    expect(_key('twitch-channel-about-facts'), findsOneWidget);
    expect(
      t.widget<Text>(_key('twitch-channel-about-facts')).data,
      l.twitchChannelPartner,
    );
    await _close(t);
  });

  testWidgets('TV: the remote walks from «Смотреть» to the tabs', (t) async {
    await _open(t, 'pixelheron', size: _tv, ff: FormFactor.tv);
    expect(_focusIn('twitch-watch-live'), isTrue);
    // Down from the buttons reaches the tab pills.
    bool onTabs() => TwitchChannelTab.values.any(
      (tab) => _focusIn('twitch-channel-tab-${tab.name}'),
    );
    for (var i = 0; i < 6 && !onTabs(); i++) {
      await pressKey(t, LogicalKeyboardKey.arrowDown);
      await settle(t, 3);
    }
    expect(onTabs(), isTrue);
    // Sideways along the pills to «Записи».
    for (var i = 0; i < 6 && !_focusIn('twitch-channel-tab-home'); i++) {
      await pressKey(t, LogicalKeyboardKey.arrowLeft);
      await settle(t, 3);
    }
    expect(_focusIn('twitch-channel-tab-home'), isTrue);
    await pressKey(t, LogicalKeyboardKey.arrowRight);
    await settle(t, 3);
    expect(_focusIn('twitch-channel-tab-videos'), isTrue);
    await pressKey(t, LogicalKeyboardKey.enter);
    await settle(t, 6);
    expect(_key('twitch-channel-body-videos'), findsOneWidget);
    // Down again: the filters, then the cards.
    for (var i = 0; i < 6 && !_focusIn('twitch-vod-9101'); i++) {
      await pressKey(t, LogicalKeyboardKey.arrowDown);
      await settle(t, 3);
    }
    expect(_focusIn('twitch-vod-9101'), isTrue);
    await capture(t, 'twi036-tv-videos');
    // The bottom of the page keeps the focus on the page.
    for (var i = 0; i < 4; i++) {
      await pressKey(t, LogicalKeyboardKey.arrowDown);
      await settle(t, 3);
    }
    expect(_focusIn('twitch-channel-page-pixelheron'), isTrue);
    await _close(t);
  });

  for (final (name, size, ff) in [
    ('phone', _phone, FormFactor.phone),
    ('desktop', _desktop, FormFactor.desktop),
    ('tv', _tv, FormFactor.tv),
  ]) {
    testWidgets('$name: every tab lays out', (t) async {
      await _open(t, 'pixelheron', size: size, ff: ff);
      for (final tab in TwitchChannelTab.values) {
        await _tap(t, _key('twitch-channel-tab-${tab.name}'));
        expect(_key('twitch-channel-body-${tab.name}'), findsOneWidget);
        expect(t.takeException(), isNull);
        if (tab == TwitchChannelTab.home) {
          await t.scrollUntilVisible(
            _key('twitch-channel-tab-home'),
            -200,
            scrollable: pageScrollables().first,
          );
          await capture(t, 'twi036-$name-home');
        }
      }
      await _close(t);
    });
  }
}
