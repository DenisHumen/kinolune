// SPDX-License-Identifier: MPL-2.0
//
// TWI-044: the shared LiveStats poll of Helix `streams` (batched ids, 60 s,
// never under 30 s, only in the foreground and with subscribers, backoff
// after 429) on fake clocks and a fake Helix; and the live viewer count on
// the stream card and in both players (native and embed) on a phone, a
// computer and a TV. No network.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_twitch.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/twitch/twitch_embed_screen.dart';
import 'package:kinolune/screens/twitch/twitch_player_screen.dart';
import 'package:kinolune/screens/twitch/twitch_widgets.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/twitch/live_stats.dart';
import 'package:kinolune/twitch/twitch_backend.dart';
import 'package:kinolune/twitch/twitch_models.dart';
import 'package:kinolune/twitch/twitch_native.dart';
import 'package:kinolune/twitch/twitch_service.dart';
import 'package:kinolune/widgets/rolling_count.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

TwitchStream _stream(String id, int viewers) => TwitchStream(
  userId: id,
  login: 'user$id',
  displayName: 'User$id',
  title: 'Stream $id',
  viewers: viewers,
  gameName: 'Game',
);

/// Helix `streams` and `users`: records every request.
class _Helix extends Fake implements TwitchBackend {
  final live = <String, TwitchStream>{};
  final requests = <List<String>>[];
  final userRequests = <List<String>>[];
  Object? error;

  @override
  Future<List<TwitchStream>> liveStreams(List<String> userIds) async {
    requests.add(List.of(userIds));
    final e = error;
    if (e != null) throw e;
    return [for (final id in userIds) ?live[id]];
  }

  @override
  Future<List<TwitchChannel>> users({
    List<String> ids = const [],
    List<String> logins = const [],
  }) async {
    userRequests.add(List.of(logins));
    return [
      for (final l in logins)
        if (l.startsWith('user'))
          TwitchChannel(login: l, displayName: l, userId: l.substring(4)),
    ];
  }
}

void main() {
  group('LiveStats', () {
    late _Helix helix;
    late LiveStats stats;

    void setUpStats(WidgetTester t) {
      helix = _Helix();
      stats = LiveStats(backend: helix, clock: () => t.binding.clock.now());
      addTearDown(stats.dispose);
    }

    testWidgets('ids on screen go in one request, 100 at most', (t) async {
      setUpStats(t);
      helix.live['1'] = _stream('1', 1234);
      final a = stats.subscribe(userId: '1');
      final b = stats.subscribe(userId: '2');
      final c = stats.subscribe(userId: '3');
      // The same channel twice: one id.
      final a2 = stats.subscribe(userId: '1');
      expect(helix.requests, isEmpty);
      await t.pump(liveStatsGather);
      expect(helix.requests, [
        ['1', '2', '3'],
      ]);
      expect(a.entry.value?.viewers, 1234);
      expect(a2.entry.value?.viewers, 1234);
      expect(b.entry.offline, isTrue);
      expect(c.entry.value, isNull);

      for (final s in [a, b, c, a2]) {
        s.cancel();
      }
      helix.requests.clear();
      final many = [
        for (var i = 0; i < 150; i++) stats.subscribe(userId: 'm$i'),
      ];
      await t.pump(liveStatsMinInterval);
      expect(helix.requests.map((r) => r.length), [100, 50]);
      for (final s in many) {
        s.cancel();
      }
    });

    testWidgets('every 60 s; a seed waits its age, not a request', (t) async {
      setUpStats(t);
      final at = t.binding.clock.now();
      final seed = TwitchStream(
        userId: '1',
        login: 'user1',
        displayName: 'User1',
        title: 't',
        viewers: 100,
        fetchedAt: at,
      );
      helix.live['1'] = _stream('1', 140);
      final s = stats.subscribe(userId: '1', seed: seed);
      expect(s.entry.value?.viewers, 100);
      await t.pump(const Duration(seconds: 59));
      expect(helix.requests, isEmpty);
      await t.pump(const Duration(seconds: 1));
      expect(helix.requests, hasLength(1));
      expect(s.entry.value?.viewers, 140);
      await t.pump(const Duration(seconds: 59));
      expect(helix.requests, hasLength(1));
      await t.pump(const Duration(seconds: 1));
      expect(helix.requests, hasLength(2));
      s.cancel();
    });

    testWidgets('never two requests within 30 s', (t) async {
      setUpStats(t);
      final a = stats.subscribe(userId: '1');
      await t.pump(liveStatsGather);
      expect(helix.requests, hasLength(1));
      // A new channel on screen 5 s later waits for the 30 s floor.
      await t.pump(const Duration(seconds: 5));
      final b = stats.subscribe(userId: '2');
      await t.pump(const Duration(seconds: 20));
      expect(helix.requests, hasLength(1));
      await t.pump(const Duration(seconds: 5));
      expect(helix.requests, hasLength(2));
      expect(helix.requests.last, ['1', '2']);
      expect(
        () => LiveStats(backend: helix, interval: const Duration(seconds: 10)),
        throwsAssertionError,
      );
      a.cancel();
      b.cancel();
    });

    testWidgets('stops in the background and without subscribers', (t) async {
      setUpStats(t);
      final s = stats.subscribe(userId: '1');
      await t.pump(liveStatsGather);
      expect(helix.requests, hasLength(1));
      stats.setForeground(false);
      expect(stats.scheduled, isFalse);
      await t.pump(const Duration(minutes: 5));
      expect(helix.requests, hasLength(1));
      // Back in front: the data is old, ask at once.
      stats.setForeground(true);
      await t.pump(const Duration(milliseconds: 1));
      expect(helix.requests, hasLength(2));

      s.cancel();
      expect(stats.scheduled, isFalse);
      await t.pump(const Duration(minutes: 5));
      expect(helix.requests, hasLength(2));
    });

    testWidgets('429 doubles the period, a good answer restores it', (t) async {
      setUpStats(t);
      final s = stats.subscribe(userId: '1');
      helix.error = const TwitchUnavailable(
        TwitchUnavailableReason.network,
        '429 Too Many Requests',
      );
      await t.pump(liveStatsGather);
      expect(helix.requests, hasLength(1));
      expect(stats.period, const Duration(seconds: 120));
      await t.pump(const Duration(seconds: 119));
      expect(helix.requests, hasLength(1));
      await t.pump(const Duration(seconds: 1));
      expect(helix.requests, hasLength(2));
      expect(stats.period, const Duration(seconds: 240));
      for (var i = 0; i < 6; i++) {
        await t.pump(liveStatsMaxBackoff);
      }
      expect(stats.period, liveStatsMaxBackoff);
      helix.error = null;
      helix.live['1'] = _stream('1', 7);
      await t.pump(liveStatsMaxBackoff);
      expect(stats.period, liveStatsInterval);
      expect(s.entry.value?.viewers, 7);
      s.cancel();
    });

    testWidgets('a login is resolved once, then polled by id', (t) async {
      setUpStats(t);
      helix.live['5'] = _stream('5', 55);
      final s = stats.subscribe(login: 'User5');
      final none = stats.subscribe(login: 'ghost');
      await t.pump(liveStatsGather);
      expect(helix.userRequests, [
        ['user5', 'ghost'],
      ]);
      expect(helix.requests, [
        ['5'],
      ]);
      expect(s.entry.value?.viewers, 55);
      expect(none.entry.offline, isTrue);
      await t.pump(liveStatsInterval);
      expect(helix.userRequests, hasLength(1));
      s.cancel();
      none.cancel();
    });
  });

  group('the count on screen', () {
    const sizes = [
      ('phone', Size(390, 844), FormFactor.phone),
      ('computer', Size(1440, 900), FormFactor.desktop),
      ('TV', Size(1920, 1080), FormFactor.tv),
    ];

    RollingCount count(WidgetTester t, Finder of) => t.widget<RollingCount>(
      find.descendant(of: of, matching: find.byType(RollingCount)),
    );

    for (final (name, size, form) in sizes) {
      testWidgets('stream card on a $name: shown and kept current', (t) async {
        setSurface(t, size);
        final backend = FakeTwitchBackend.demo(now: demoNow);
        final services = await twitchServices(twitch: backend);
        await t.pumpWidget(
          testApp(services, section: Section.twitch, formFactor: form),
        );
        await settle(t);
        // On a phone the most watched stream stands over the page only.
        final card = find.byKey(
          ValueKey(
            form == FormFactor.phone
                ? 'twitch-lead-viewers-pixelheron'
                : 'twitch-live-viewers-pixelheron',
          ),
        );
        expect(card, findsOneWidget);
        expect(count(t, card).value, 18400);
        expect(count(t, card).compact, isTrue);
        // On a card the red dot says what the number is.
        expect(
          find.ancestor(of: card, matching: find.byType(LiveMark)),
          findsOneWidget,
        );
        // Twitch counts more viewers: the next poll rolls the number.
        final i = backend.live.indexWhere((s) => s.login == 'pixelheron');
        final old = backend.live[i];
        backend.live[i] = TwitchStream(
          userId: old.userId,
          login: old.login,
          displayName: old.displayName,
          title: old.title,
          viewers: 19100,
          gameId: old.gameId,
          gameName: old.gameName,
          startedAt: old.startedAt,
          thumbnailUrl: old.thumbnailUrl,
        );
        await t.pump(liveStatsInterval);
        await settle(t, 12);
        expect(count(t, card).value, 19100);
        await t.pumpWidget(const SizedBox());
        await settle(t, 2);
      });
    }

    for (final (name, size, form) in sizes) {
      testWidgets('native player on a $name: eye and count by LIVE', (t) async {
        setSurface(t, size);
        final services = await twitchServices(twitchNative: true);
        final source = _Source();
        services.twitch.nativePlayer = (context, target) => openTwitchNative(
          context,
          target,
          source: source,
          engineFactory: (_) => FakePlayerEngine(),
          chat: (context, login) async => null,
        );
        await t.pumpWidget(
          testApp(services, section: Section.twitch, formFactor: form),
        );
        await settle(t);
        final context = t.element(find.byType(Scaffold).first);
        // ignore: unawaited_futures
        services.twitch.nativePlayer!(
          context,
          const TwitchPlayTarget.live('pixelheron'),
        );
        await settle(t, 14);
        t.state<PlayerScreenState>(find.byType(PlayerScreen)).osd.show();
        await settle(t, 3);
        final viewers = find.byKey(const ValueKey('twitch-player-viewers'));
        expect(viewers, findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('twitch-live-bar')),
            matching: viewers,
          ),
          findsOneWidget,
        );
        expect(count(t, viewers).value, 18400);
        expect(count(t, viewers).compact, isFalse);
        expect(find.text('18,400'), findsOneWidget);
        await t.pumpWidget(const SizedBox());
        await settle(t, 4);
      });
    }

    for (final (name, size, form) in sizes) {
      testWidgets('embed player on a $name: LIVE and the count', (t) async {
        setSurface(t, size);
        final services = await twitchServices();
        services.twitch.embedPlayer = (context, target) =>
            openTwitchEmbed(context, target, surface: _Surface.new);
        await t.pumpWidget(
          testApp(services, section: Section.twitch, formFactor: form),
        );
        await settle(t);
        final context = t.element(find.byType(Scaffold).first);
        // ignore: unawaited_futures
        services.twitch.embedPlayer!(
          context,
          const TwitchPlayTarget.live('pixelheron'),
        );
        await settle(t, 8);
        final viewers = find.byKey(const ValueKey('twitch-embed-viewers'));
        expect(viewers, findsOneWidget);
        expect(count(t, viewers).value, 18400);
        expect(find.text('18,400'), findsOneWidget);
        await t.pumpWidget(const SizedBox());
        await settle(t, 2);
      });
    }
  });
}

/// The embed's web view in tests: an empty box.
class _Surface implements TwitchEmbedSurface {
  _Surface({
    required String html,
    required Uri baseUrl,
    required void Function(String message) onMessage,
    required void Function(Uri url) onExternalLink,
    void Function(bool fullscreen)? onFullscreen,
    VoidCallback? onBack,
  });

  @override
  Widget build(BuildContext context) => const SizedBox.expand();

  @override
  Future<void> runJavaScript(String script) async {}

  @override
  void dispose() {}
}

class _Telemetry implements LiveTelemetry {
  @override
  Future<LiveReport?> report({
    required double cacheAhead,
    required double rate,
  }) async => null;

  @override
  Future<void> resetPlayhead() async {}

  @override
  Future<void> close() async {}
}

class _Session implements TwitchLiveSession {
  @override
  String get playlistUrl => 'http://127.0.0.1:9/token/live.m3u8';

  @override
  LiveTelemetry telemetry() => _Telemetry();

  @override
  void setMode(LiveLatencyMode m) {}

  @override
  void setVariant(String url) {}

  @override
  void close() {}
}

class _Source implements TwitchNativeSource {
  @override
  Future<TwitchNativeStream> resolve(TwitchPlayTarget target) async =>
      TwitchNativeStream([
        TwitchQuality(
          id: 'chunked',
          label: '1080p60 (source)',
          url: 'https://usher.test/live/${target.login}/chunked.m3u8',
          isSource: true,
          height: 1080,
          frameRate: 60,
          bandwidth: 6000000,
        ),
      ]);

  @override
  TwitchLiveSession startLive(String url, LiveLatencyMode mode) => _Session();

  @override
  TwitchLiveSession openVod(String url) => _Session();
}
