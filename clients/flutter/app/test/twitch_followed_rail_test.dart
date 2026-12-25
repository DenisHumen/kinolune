// SPDX-License-Identifier: MPL-2.0
//
// TWI-047: the followed-channels rail of the Streams section. Live first by
// viewers (red dot, rolling count), then offline; collapsed to avatars with
// a tooltip; width and collapsed state remembered; a live row opens the
// stream, an offline one the channel page; on a phone it is a tab; live
// data only from the shared LiveStats poll (no Helix request of its own).

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_twitch.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/twitch/twitch_channel_screen.dart';
import 'package:kinolune/screens/twitch/twitch_followed_rail.dart';
import 'package:kinolune/services/preferences.dart' show MemoryPreferences;
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/twitch/live_stats.dart';
import 'package:kinolune/twitch/twitch_backend.dart';
import 'package:kinolune/twitch/twitch_models.dart';
import 'package:kinolune/widgets/rolling_count.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

TwitchChannel _ch(String id) =>
    TwitchChannel(userId: id, login: 'user$id', displayName: 'User$id');

TwitchStream _stream(String id, int viewers, {DateTime? at}) => TwitchStream(
  userId: id,
  login: 'user$id',
  displayName: 'User$id',
  title: 'Stream $id',
  viewers: viewers,
  gameName: 'Game $id',
  fetchedAt: at,
);

/// Helix as LiveStats sees it: `streams` answers from [live]; any other
/// call is recorded in [other] (the rail must make none).
class _Helix extends Fake implements TwitchBackend {
  final live = <String, TwitchStream>{};
  final requests = <List<String>>[];
  final other = <String>[];

  @override
  Future<List<TwitchStream>> liveStreams(List<String> userIds) async {
    requests.add(List.of(userIds));
    return [for (final id in userIds) ?live[id]];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    other.add('${invocation.memberName}');
    return super.noSuchMethod(invocation);
  }
}

class _Host {
  _Host(this.t) {
    stats = LiveStats(backend: helix, clock: () => t.binding.clock.now());
    addTearDown(stats.dispose);
  }

  final WidgetTester t;
  final helix = _Helix();
  final prefs = MemoryPreferences();
  late final LiveStats stats;
  final watched = <String>[];
  final opened = <String>[];

  Future<void> pump(
    List<TwitchChannel> channels, {
    Map<String, TwitchStream> seeds = const {},
    bool forceCollapsed = false,
    bool onScreen = true,
    Key? key,
  }) => t.pumpWidget(
    MaterialApp(
      locale: const Locale('en'),
      supportedLocales: const [Locale('en'), Locale('ru'), Locale('uk')],
      localizationsDelegates: kLocalizationsDelegates,
      home: Scaffold(
        body: LiveStatsScope(
          stats: stats,
          child: TickerMode(
            enabled: onScreen,
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                height: 900,
                child: TwitchFollowedRail(
                  key: key,
                  channels: channels,
                  seeds: seeds,
                  forceCollapsed: forceCollapsed,
                  preferences: prefs,
                  onWatch: (_, s) => watched.add(s.login),
                  onChannel: (_, c) => opened.add(c.login),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

Finder _row(String login) => find.byKey(ValueKey('twitch-rail-$login'));

double _y(WidgetTester t, String login) => t.getTopLeft(_row(login)).dy;

double _railWidth(WidgetTester t) =>
    t.getSize(find.byKey(const ValueKey('twitch-rail'))).width;

void main() {
  test('order: live by viewers, then offline as given', () {
    final order = twitchRailOrder([
      (channel: _ch('1'), live: null),
      (channel: _ch('2'), live: _stream('2', 50)),
      (channel: _ch('3'), live: null),
      (channel: _ch('4'), live: _stream('4', 900)),
      (channel: _ch('5'), live: _stream('5', 120)),
    ]);
    expect(order.map((i) => i.channel.login), [
      'user4',
      'user5',
      'user2',
      'user1',
      'user3',
    ]);
  });

  testWidgets('live first by viewers with dot and rolling count; one '
      'LiveStats request per period and nothing else', (t) async {
    final h = _Host(t);
    h.prefs.values[twitchRailCollapsedPref] = 'false';
    final now = t.binding.clock.now();
    h.helix.live['2'] = _stream('2', 300);
    h.helix.live['4'] = _stream('4', 1200);
    await h.pump(
      [_ch('1'), _ch('2'), _ch('3'), _ch('4')],
      // Home already knows channel 2 is live.
      seeds: {'user2': _stream('2', 300, at: now)},
    );
    // The remembered width is read first.
    await t.pump();
    // Seeded and shown at once, before any request.
    expect(h.helix.requests, isEmpty);
    expect(find.byKey(const ValueKey('twitch-rail-viewers-user2')), findsOne);

    await t.pump(liveStatsGather);
    await t.pump();
    // One batched request for every channel of the rail.
    expect(h.helix.requests, hasLength(1));
    expect(h.helix.requests.single.toSet(), {'1', '2', '3', '4'});
    expect(_y(t, 'user4'), lessThan(_y(t, 'user2')));
    expect(_y(t, 'user2'), lessThan(_y(t, 'user1')));
    expect(_y(t, 'user1'), lessThan(_y(t, 'user3')));
    expect(find.byKey(const ValueKey('twitch-rail-viewers-user4')), findsOne);
    expect(
      find.byKey(const ValueKey('twitch-rail-viewers-user1')),
      findsNothing,
    );
    expect(
      find.descendant(of: _row('user1'), matching: find.text('Offline')),
      findsOne,
    );

    // A minute later: channel 2 overtakes 4 and its count rolls.
    h.helix.live['2'] = _stream('2', 2500);
    await t.pump(liveStatsInterval);
    await t.pump(const Duration(milliseconds: 100));
    expect(h.helix.requests, hasLength(2));
    final count = t.widget<RollingCount>(
      find.byKey(const ValueKey('twitch-rail-viewers-user2')),
    );
    expect(count.value, 2500);
    expect(_y(t, 'user2'), lessThan(_y(t, 'user4')));
    await t.pump(const Duration(seconds: 1));

    // Off screen: no request at all.
    await h.pump([_ch('1'), _ch('2'), _ch('3'), _ch('4')], onScreen: false);
    await t.pump(liveStatsInterval * 3);
    expect(h.helix.requests, hasLength(2));
    expect(h.helix.other, isEmpty);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a live row opens the stream, an offline one the channel', (
    t,
  ) async {
    final h = _Host(t);
    h.helix.live['2'] = _stream('2', 10);
    await h.pump([_ch('1'), _ch('2')]);
    await t.pump(liveStatsGather);
    await t.pump();
    await t.tap(_row('user2'));
    await t.tap(_row('user1'));
    expect(h.watched, ['user2']);
    expect(h.opened, ['user1']);
    // The context menu of an offline row goes to the channel too.
    await t.tap(_row('user1'), buttons: 2);
    await t.pump();
    expect(h.opened, ['user1', 'user1']);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('collapsed: avatars with a tooltip; width and collapsed '
      'state are remembered', (t) async {
    final h = _Host(t);
    h.helix.live['2'] = _stream('2', 4321);
    await h.pump([_ch('1'), _ch('2')]);
    await t.pump(liveStatsGather);
    await t.pump();
    // DSN-054: folded to the pictures until the user opens it.
    expect(_railWidth(t), twitchRailCollapsedWidth);
    await t.tap(find.byKey(const ValueKey('twitch-rail-expand')));
    await t.pumpAndSettle();
    expect(_railWidth(t), twitchRailDefaultWidth);
    expect(find.text('User2'), findsOne);

    // Drag the edge 60 px wider.
    final handle = find.byKey(const ValueKey('twitch-rail-resize'));
    await t.drag(handle, const Offset(60, 0));
    await t.pumpAndSettle();
    expect(_railWidth(t), twitchRailDefaultWidth + 60);
    expect(h.prefs.values[twitchRailWidthPref], '308');
    // Never wider than the maximum.
    await t.drag(handle, const Offset(400, 0));
    await t.pumpAndSettle();
    expect(_railWidth(t), twitchRailMaxWidth);
    await t.drag(handle, const Offset(-52, 0));
    await t.pumpAndSettle();

    await t.tap(find.byKey(const ValueKey('twitch-rail-collapse')));
    await t.pumpAndSettle();
    expect(_railWidth(t), twitchRailCollapsedWidth);
    expect(h.prefs.values[twitchRailCollapsedPref], 'true');
    expect(find.text('User2'), findsNothing);
    expect(find.byKey(const ValueKey('twitch-rail-resize')), findsNothing);

    // Hovering an avatar tells name, category and viewers.
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    final tip = t.widget<Tooltip>(
      find.byKey(const ValueKey('twitch-rail-tip-user2')),
    );
    expect(tip.message, allOf(contains('User2'), contains('Game 2')));
    expect(tip.message, contains('4.32K'));
    expect(find.text(tip.message!), findsNothing);
    await mouse.moveTo(t.getCenter(_row('user2')));
    await t.pump(const Duration(seconds: 1));
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text(tip.message!), findsOne);
    await mouse.moveTo(Offset.zero);
    await t.pumpAndSettle();

    // A new rail (the app started again) comes back collapsed, and wide
    // as it was once expanded.
    await h.pump([_ch('1'), _ch('2')], key: const ValueKey('again'));
    await t.pumpAndSettle();
    expect(_railWidth(t), twitchRailCollapsedWidth);
    await t.tap(find.byKey(const ValueKey('twitch-rail-expand')));
    await t.pumpAndSettle();
    expect(_railWidth(t), 308);
    expect(h.prefs.values[twitchRailCollapsedPref], 'false');
    expect(h.helix.other, isEmpty);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a narrow window keeps it collapsed', (t) async {
    final h = _Host(t);
    await h.pump([_ch('1')], forceCollapsed: true);
    await t.pumpAndSettle();
    expect(_railWidth(t), twitchRailCollapsedWidth);
    expect(find.byKey(const ValueKey('twitch-rail-expand')), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('"Show more" after ten channels, then "Show less"', (t) async {
    final h = _Host(t);
    await h.pump([for (var i = 1; i <= 15; i++) _ch('$i')]);
    await t.pump(liveStatsGather);
    await t.pump();
    expect(find.byKey(const ValueKey('twitch-rail-user10')), findsOne);
    expect(find.byKey(const ValueKey('twitch-rail-user11')), findsNothing);
    await t.tap(find.byKey(const ValueKey('twitch-rail-more')));
    await t.pump();
    await t.scrollUntilVisible(
      find.byKey(const ValueKey('twitch-rail-less')),
      100,
      scrollable: find.descendant(
        of: find.byKey(const ValueKey('twitch-rail-list')),
        matching: find.byType(Scrollable),
      ),
    );
    expect(find.byKey(const ValueKey('twitch-rail-user15')), findsOne);
    // Fifteen channels: still one request.
    expect(h.helix.requests, hasLength(1));
    await t.pumpWidget(const SizedBox());
  });

  group('in the Streams section', () {
    int calls(FakeTwitchBackend b, String name) =>
        b.calls.where((c) => c == name).length;

    testWidgets('computer: the rail beside the section, live first; rows '
        'open the stream and the channel page', (t) async {
      setSurface(t, const Size(1280, 800));
      final backend = FakeTwitchBackend.demo(now: demoNow);
      final services = await twitchServices(twitch: backend);
      await t.pumpWidget(testApp(services, section: Section.twitch));
      await settle(t);
      final rail = find.byKey(const ValueKey('twitch-rail'));
      expect(rail, findsOne);
      expect(t.getTopLeft(rail).dx, lessThan(400));
      // The page stands clear of the rail, folded and open.
      final tab = find.byKey(const ValueKey('twitch-tab-home'));
      expect(t.getTopLeft(tab).dx, greaterThan(t.getTopRight(rail).dx));
      await t.tap(find.byKey(const ValueKey('twitch-rail-expand')));
      await settle(t);
      expect(t.getSize(rail).width, twitchRailDefaultWidth);
      expect(t.getTopLeft(tab).dx, greaterThan(t.getTopRight(rail).dx));

      // Demo: four of six follows live; live rows come first by viewers.
      final live = backend.live.toList()
        ..sort((a, b) => b.viewers.compareTo(a.viewers));
      final offline = [
        for (final c in backend.channels)
          if (!live.any((s) => s.userId == c.userId)) c.login,
      ];
      final ys = [
        for (final s in live) _y(t, s.login),
        for (final login in offline) _y(t, login),
      ];
      expect(ys, [...ys]..sort());
      for (final s in live) {
        expect(
          find.byKey(ValueKey('twitch-rail-viewers-${s.login}')),
          findsOne,
        );
      }

      await t.tap(_row(offline.first));
      await settle(t);
      expect(find.byType(TwitchChannelScreen), findsOne);
      await t.pageBack();
      await settle(t);

      // A live row starts the stream: the player (or, in a build
      // without one, "Open on Twitch") covers the section.
      await t.tap(_row(live.first.login));
      await settle(t);
      expect(find.byType(TwitchChannelScreen), findsNothing);
      expect(_row(live.first.login).hitTestable(), findsNothing);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });

    testWidgets('the rail adds no Helix request of its own', (t) async {
      Future<FakeTwitchBackend> run(FormFactor f, Size size) async {
        setSurface(t, size);
        final backend = FakeTwitchBackend.demo(now: demoNow);
        final services = await twitchServices(twitch: backend);
        await t.pumpWidget(
          testApp(services, section: Section.twitch, formFactor: f),
        );
        await settle(t);
        await t.pump(const Duration(seconds: 61));
        await settle(t);
        await t.pumpWidget(const SizedBox());
        await settle(t, 2);
        return backend;
      }

      final withRail = await run(FormFactor.desktop, const Size(1280, 800));
      final withoutRail = await run(FormFactor.phone, const Size(390, 844));
      // The list comes from Home's own requests.
      expect(calls(withRail, 'followed'), calls(withoutRail, 'followed'));
      expect(calls(withRail, 'users'), calls(withoutRail, 'users'));
      // Live data: at most the LiveStats poll (a request on open for the
      // offline channels, one per minute after).
      expect(
        calls(withRail, 'streams') - calls(withoutRail, 'streams'),
        lessThanOrEqualTo(2),
      );
    });

    testWidgets('phone: the followed channels are a list of «Channels», a '
        'live one plays from its row', (t) async {
      setSurface(t, const Size(390, 844));
      final backend = FakeTwitchBackend.demo(now: demoNow);
      final services = await twitchServices(twitch: backend);
      await t.pumpWidget(
        testApp(
          services,
          section: Section.twitch,
          formFactor: FormFactor.phone,
        ),
      );
      await settle(t);
      expect(find.byKey(const ValueKey('twitch-rail')), findsNothing);
      final tab = find.byKey(const ValueKey('twitch-tab-channels'));
      await t.ensureVisible(tab);
      await settle(t, 2);
      await t.tap(tab);
      await settle(t);
      await t.tap(find.byKey(const ValueKey('twitch-channels-list')));
      await settle(t);
      await t.tap(find.byKey(const ValueKey('twitch-channels-following')));
      await settle(t);
      Finder row(String login) => find.byKey(ValueKey('twitch-channel-$login'));
      for (final c in backend.channels) {
        expect(row(c.login), findsOne);
      }
      final top = backend.live.reduce((a, b) => a.viewers > b.viewers ? a : b);
      expect(
        find.byKey(ValueKey('twitch-search-watch-${top.login}')),
        findsOne,
      );
      await t.tap(find.text(backend.channels.last.displayName));
      await settle(t);
      expect(find.byType(TwitchChannelScreen), findsOne);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });

    testWidgets('TV: no rail', (t) async {
      setSurface(t, const Size(1920, 1080));
      final services = await twitchServices();
      await t.pumpWidget(
        testApp(services, section: Section.twitch, formFactor: FormFactor.tv),
      );
      await settle(t);
      expect(find.byKey(const ValueKey('twitch-rail')), findsNothing);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  });
}
