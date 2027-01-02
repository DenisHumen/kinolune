// SPDX-License-Identifier: MPL-2.0
//
// TWI-051: the mini player of a Twitch live stream. «Свернуть» moves the
// player into a window over the app that stays on other sections; the
// stream is not opened again (one engine, one proxy session, one chat
// feed); a tap brings the player and the chat back; dragging snaps the
// window to the nearest corner; close stops the stream; a swipe down
// minimizes on a phone; nothing of it on TV. Fake usher, proxy, engine
// and chat; no network.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/shell/phone_tab_bar.dart';
import 'package:kinolune/features/twitch/chat/chat_model.dart';
import 'package:kinolune/platform/app_menu.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/twitch/twitch_player_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/twitch/twitch_mini_player.dart';
import 'package:kinolune/twitch/twitch_native.dart';
import 'package:kinolune/twitch/twitch_service.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

const _desktop = Size(1440, 900);
const _phone = Size(390, 844);
const _tv = Size(1920, 1080);

class _Telemetry implements LiveTelemetry {
  @override
  Future<LiveReport?> report({
    required double cacheAhead,
    required double rate,
  }) async => LiveReport.fromJson({
    'mode': 'low_latency',
    'latency': 2.5,
    'target': 3.0,
    'rate': 1.0,
    'should_jump': false,
    'ad': null,
    'seek_allowed': true,
    'low_latency': {'prefetch': 2, 'parts': 0},
    'totals': {'segments': 10, 'ad_segments': 0},
  });

  @override
  Future<void> resetPlayhead() async {}

  @override
  Future<void> close() async {}
}

class _Session implements TwitchLiveSession {
  _Session(this.variant);

  String variant;
  bool closed = false;

  @override
  final String playlistUrl = 'http://127.0.0.1:9/token/live.m3u8';

  @override
  LiveTelemetry telemetry() => _Telemetry();

  @override
  void setMode(LiveLatencyMode m) {}

  @override
  void setVariant(String url) => variant = url;

  @override
  void close() => closed = true;
}

class _Source implements TwitchNativeSource {
  final sessions = <_Session>[];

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
  TwitchLiveSession startLive(String url, LiveLatencyMode mode) {
    final s = _Session(url);
    sessions.add(s);
    return s;
  }

  @override
  TwitchLiveSession openVod(String url) => _Session(url);
}

class _Feed extends ManualChatFeed {
  _Feed(String channel) : super(channel: channel);

  int closes = 0;

  @override
  void close() {
    closes++;
    super.close();
  }
}

class _Harness {
  _Harness(this.services);

  final AppServices services;
  final source = _Source();
  final engines = <FakePlayerEngine>[];
  final chats = <_Feed>[];

  void register() {
    services.twitch.nativePlayer = (context, target) => openTwitchNative(
      context,
      target,
      source: source,
      engineFactory: (_) {
        final e = FakePlayerEngine();
        engines.add(e);
        return e;
      },
      chat: (context, login) async {
        final f = _Feed(login);
        chats.add(f);
        return f;
      },
    );
  }
}

Future<_Harness> _harness() async {
  final services = await twitchServices(twitchNative: true);
  return _Harness(services)..register();
}

AppShellState _shell(WidgetTester t) =>
    t.state<AppShellState>(find.byType(AppShell, skipOffstage: false));

/// Opens [login] live from inside the Streams section, as a card would.
Future<(Future<void>,)> _play(
  WidgetTester t,
  _Harness h,
  String login, {
  FormFactor formFactor = FormFactor.desktop,
  bool pumpApp = true,
}) async {
  if (pumpApp) {
    await t.pumpWidget(
      testApp(h.services, section: Section.twitch, formFactor: formFactor),
    );
    await settle(t);
  }
  final context = _shell(t).navigatorOf(Section.twitch)!.context;
  final done = h.services.twitch.nativePlayer!(
    context,
    TwitchPlayTarget.live(login),
  );
  await settle(t, 14);
  return (done,);
}

TwitchPlayerScreenState _player(WidgetTester t) =>
    t.state<TwitchPlayerScreenState>(find.byType(TwitchPlayerScreen));

Future<void> _minimize(WidgetTester t) async {
  t.state<PlayerScreenState>(find.byType(PlayerScreen)).osd.show();
  await settle(t, 3);
  await t.tap(find.byKey(const ValueKey('twitch-minimize')));
  await settle(t, 6);
}

final _window = find.byKey(const ValueKey('twitch-mini-window'));

Future<void> _close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await settle(t, 4);
}

void main() {
  test('the nearest corner and the window size', () {
    const area = Size(1000, 600);
    expect(
      nearestTwitchMiniCorner(const Offset(100, 100), area),
      TwitchMiniCorner.topLeft,
    );
    expect(
      nearestTwitchMiniCorner(const Offset(900, 100), area),
      TwitchMiniCorner.topRight,
    );
    expect(
      nearestTwitchMiniCorner(const Offset(100, 500), area),
      TwitchMiniCorner.bottomLeft,
    );
    expect(
      nearestTwitchMiniCorner(const Offset(700, 400), area),
      TwitchMiniCorner.bottomRight,
    );
    expect(twitchMiniWidth(const Size(390, 700)), 195);
    expect(twitchMiniWidth(const Size(300, 700)), 160);
    expect(twitchMiniWidth(const Size(560, 700)), 240);
    expect(twitchMiniWidth(area), 320);
  });

  testWidgets('minimize: same stream and chat on other sections, restore', (
    t,
  ) async {
    setSurface(t, _desktop);
    final h = await _harness();
    var closed = false;
    final (done,) = await _play(t, h, 'pixelheron');
    done.then((_) => closed = true).ignore();
    final state = _player(t);
    expect(h.engines, hasLength(1));
    expect(h.source.sessions, hasLength(1));
    expect(h.chats, hasLength(1));
    expect(_window, findsNothing);
    expect(AppMenuModel.instance.covered, isTrue);

    await _minimize(t);
    expect(_window, findsOneWidget);
    // UI-081: the sections of the menu bar work beside the window.
    expect(AppMenuModel.instance.covered, isFalse);
    final mini = _shell(t).twitchMini;
    expect(mini.minimized, isTrue);
    // The very player moved: no new engine, proxy session or chat.
    expect(_player(t), same(state));
    expect(h.engines, hasLength(1));
    expect(h.engines.single.disposed, isFalse);
    expect(h.source.sessions.single.closed, isFalse);
    expect(h.chats.single.closes, 0);
    expect(state.chatFeed, same(h.chats.single));
    // Only the video in the window: no chat panel, no controls.
    expect(find.byKey(const ValueKey('twitch-player-chat')), findsNothing);
    expect(find.byKey(const ValueKey('twitch-minimize')), findsNothing);
    expect(find.byKey(const ValueKey('twitch-mini-viewers')), findsOneWidget);
    expect(find.text('LIVE'), findsWidgets);

    // Another section: the window stays, the stream goes on.
    _shell(t).select(Section.home);
    await settle(t, 8);
    expect(_window, findsOneWidget);
    expect(_player(t), same(state));
    expect(h.engines, hasLength(1));
    expect(h.engines.single.state.value.playing, isTrue);

    // Pause and play from the window.
    await t.tap(find.byKey(const ValueKey('twitch-mini-pause')));
    await settle(t, 2);
    expect(h.engines.single.state.value.playing, isFalse);
    await t.tap(find.byKey(const ValueKey('twitch-mini-pause')));
    await settle(t, 2);
    expect(h.engines.single.state.value.playing, isTrue);

    // A tap brings the player and its chat back.
    await t.tap(_window);
    await settle(t, 10);
    expect(_window, findsNothing);
    expect(mini.minimized, isFalse);
    expect(_player(t), same(state));
    expect(h.engines, hasLength(1));
    expect(h.chats, hasLength(1));
    expect(h.chats.single.closes, 0);
    expect(find.byKey(const ValueKey('twitch-player-chat')), findsOneWidget);
    expect(closed, isFalse);

    // Back closes the stream for good.
    Navigator.of(t.element(find.byType(TwitchPlayerScreen))).pop();
    await settle(t, 8);
    expect(find.byType(TwitchPlayerScreen), findsNothing);
    expect(h.engines.single.disposed, isTrue);
    expect(h.source.sessions.single.closed, isTrue);
    expect(h.chats.single.closes, greaterThan(0));
    expect(mini.session, isNull);
    expect(closed, isTrue);
    await _close(t);
  });

  testWidgets('dragging snaps to the nearest corner', (t) async {
    setSurface(t, _desktop);
    final h = await _harness();
    await _play(t, h, 'pixelheron');
    await _minimize(t);
    final mini = _shell(t).twitchMini;
    expect(mini.corner, TwitchMiniCorner.bottomRight);
    // The spring that brought it into its corner comes to rest.
    await settle(t, 12);
    final start = t.getRect(_window);

    // Dropped past the middle, up and to the left: the top-left corner.
    await t.drag(_window, const Offset(-900, -600));
    await settle(t, 16);
    expect(mini.corner, TwitchMiniCorner.topLeft);
    final topLeft = t.getRect(_window);
    expect(topLeft.top, lessThan(start.top));
    expect(topLeft.left, lessThan(start.left));
    expect(topLeft.width, closeTo(start.width, .5));
    expect(topLeft.height, closeTo(start.height, .5));

    // A short drag snaps back to the same corner.
    await t.drag(_window, const Offset(60, 40));
    await settle(t, 16);
    expect(mini.corner, TwitchMiniCorner.topLeft);
    final back = t.getRect(_window);
    expect((back.topLeft - topLeft.topLeft).distance, lessThan(.5));
    // Still the same stream.
    expect(h.engines, hasLength(1));
    expect(mini.minimized, isTrue);
    await _close(t);
  });

  testWidgets('close stops the stream; reopening the same channel restores', (
    t,
  ) async {
    setSurface(t, _desktop);
    final h = await _harness();
    var closed = false;
    final (done,) = await _play(t, h, 'pixelheron');
    done.then((_) => closed = true).ignore();
    await _minimize(t);

    // The same channel again: the window comes back up, nothing reopens.
    await _play(t, h, 'pixelheron', pumpApp: false);
    expect(_window, findsNothing);
    expect(find.byType(TwitchPlayerScreen), findsOneWidget);
    expect(h.engines, hasLength(1));
    await _minimize(t);

    // Another channel replaces the stream in the window.
    await _play(t, h, 'lumenfox', pumpApp: false);
    expect(h.engines, hasLength(2));
    expect(h.engines.first.disposed, isTrue);
    expect(h.source.sessions.first.closed, isTrue);
    expect(closed, isTrue);
    await _minimize(t);

    await t.tap(find.byKey(const ValueKey('twitch-mini-close')));
    await settle(t, 6);
    expect(_window, findsNothing);
    expect(find.byType(TwitchPlayerScreen), findsNothing);
    expect(h.engines.last.disposed, isTrue);
    expect(h.source.sessions.last.closed, isTrue);
    expect(h.chats.last.closes, greaterThan(0));
    expect(_shell(t).twitchMini.session, isNull);
    await _close(t);
  });

  testWidgets('the Streams section switched off closes the window', (t) async {
    setSurface(t, _desktop);
    final h = await _harness();
    await _play(t, h, 'pixelheron');
    await _minimize(t);
    expect(_window, findsOneWidget);
    await h.services.setShowTwitch(false);
    await settle(t, 6);
    expect(_window, findsNothing);
    expect(h.engines.single.disposed, isTrue);
    await _close(t);
  });

  testWidgets('phone: a swipe down minimizes', (t) async {
    setSurface(t, _phone);
    final h = await _harness();
    await _play(t, h, 'pixelheron', formFactor: FormFactor.phone);
    final state = _player(t);
    final video = t.getRect(find.byKey(const ValueKey('twitch-player-video')));
    await t.timedDragFrom(
      video.topCenter + const Offset(0, 30),
      const Offset(0, 320),
      const Duration(milliseconds: 250),
    );
    await settle(t, 8);
    expect(_window, findsOneWidget);
    expect(_player(t), same(state));
    // Clear of the tabs: inside the content area.
    final window = t.getRect(_window);
    final tabs = t.getRect(find.byType(PhoneTabBar));
    expect(window.bottom, lessThanOrEqualTo(tabs.top));
    expect(h.engines, hasLength(1));
    await _close(t);
  });

  testWidgets('BUG-729: the window lets the phone turn again', (t) async {
    final asked = <List<Object?>>[];
    final m = t.binding.defaultBinaryMessenger;
    m.setMockMethodCallHandler(SystemChannels.platform, (c) async {
      if (c.method == 'SystemChrome.setPreferredOrientations') {
        asked.add(c.arguments as List<Object?>);
      }
      return null;
    });
    addTearDown(
      () => m.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    setSurface(t, _phone);
    final h = await _harness();
    await _play(t, h, 'pixelheron', formFactor: FormFactor.phone);
    t.state<PlayerScreenState>(find.byType(PlayerScreen)).turn();
    expect(asked, hasLength(1));
    _shell(t).twitchMini.minimize();
    await settle(t, 6);
    expect(_window, findsOneWidget);
    expect(asked, hasLength(2));
    expect(asked.last, isEmpty);
    await _close(t);
  });

  testWidgets('TV: no «Свернуть» and no window', (t) async {
    setSurface(t, _tv);
    final h = await _harness();
    await _play(t, h, 'pixelheron', formFactor: FormFactor.tv);
    t.state<PlayerScreenState>(find.byType(PlayerScreen)).osd.show();
    await settle(t, 3);
    expect(find.byType(TwitchPlayerScreen), findsOneWidget);
    expect(find.byKey(const ValueKey('twitch-minimize')), findsNothing);
    expect(_window, findsNothing);
    expect(_shell(t).twitchMini.session, isNull);
    await _close(t);
  });
}
