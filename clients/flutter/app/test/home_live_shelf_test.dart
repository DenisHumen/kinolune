// SPDX-License-Identifier: MPL-2.0
//
// TWI-046: «Сейчас в эфире» is the first row of the app's Home while the
// Streams module is on: live follows and favourites by viewers, a live
// frame that crossfades only once the new one has loaded, a rolling viewer
// count, a refresh every N (a setting) only while the row is on screen,
// channels that went offline fold away, remote focus on a TV. Everything
// runs on the fake Helix and fake timers.
//
// Goldens:
//   flutter test --update-goldens test/home_live_shelf_test.dart

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/fakes/fake_twitch.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/home_live_shelf.dart';
import 'package:kinolune/screens/twitch/twitch_channel_screen.dart';
import 'package:kinolune/services/app_services.dart';
import 'package:kinolune/shell/app_shell.dart';
import 'package:kinolune/twitch/twitch_models.dart';
import 'package:kinolune/widgets/rolling_count.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_app.dart';

const _shelf = ValueKey('home-live-shelf');

Finder _card(String login) => find.byKey(ValueKey('home-live-$login'));

int _streams(FakeTwitchBackend b) =>
    b.calls.where((c) => c == 'streams').length;

int _viewers(WidgetTester t, String login) => t
    .widget<RollingCount>(find.byKey(ValueKey('home-live-viewers-$login')))
    .value;

String? _frame(WidgetTester t, String login) =>
    t.widget<LiveFrame>(find.byKey(ValueKey('home-live-frame-$login'))).url;

/// Replaces the live stream of [login] in the fake Helix.
void _relive(
  FakeTwitchBackend b,
  String login, {
  int? viewers,
  DateTime? fetchedAt,
  String? thumbnailUrl,
}) {
  final i = b.live.indexWhere((s) => s.login == login);
  final s = b.live[i];
  b.live[i] = TwitchStream(
    userId: s.userId,
    login: s.login,
    displayName: s.displayName,
    title: s.title,
    viewers: viewers ?? s.viewers,
    gameId: s.gameId,
    gameName: s.gameName,
    startedAt: s.startedAt,
    thumbnailUrl: thumbnailUrl ?? s.thumbnailUrl,
    language: s.language,
    fetchedAt: fetchedAt ?? s.fetchedAt,
  );
}

Future<(AppServices, FakeTwitchBackend)> _app(
  WidgetTester t, {
  Size size = const Size(1280, 800),
  FormFactor formFactor = FormFactor.desktop,
  bool twitchOn = true,
  FakeTwitchBackend? backend,
}) async {
  setSurface(t, size);
  final b = backend ?? FakeTwitchBackend.demo(now: demoNow);
  final services = twitchOn
      ? await twitchServices(twitch: b)
      : await demoServices(twitch: b);
  await t.pumpWidget(testApp(services, formFactor: formFactor));
  await settle(t);
  return (services, b);
}

Future<void> _end(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await settle(t, 2);
}

double _x(WidgetTester t, Finder f) => t.getTopLeft(f).dx;

void main() {
  group('the row', () {
    testWidgets('is first on Home with the module on, by viewers', (t) async {
      await _app(t);
      expect(find.byKey(_shelf), findsOneWidget);
      // Before every other row of Home.
      final top = t.getTopLeft(find.byKey(_shelf)).dy;
      for (final key in const ['home-continue', 'home-up-next']) {
        final f = find.byKey(ValueKey(key));
        if (f.evaluate().isNotEmpty) {
          expect(top, lessThan(t.getTopLeft(f).dy), reason: key);
        }
      }
      // Demo: PixelHeron 18 400, NovaMarsh 9 100, LunaForge 5 200,
      // ByteLantern 870.
      final xs = [
        for (final l in ['pixelheron', 'novamarsh', 'lunaforge'])
          _x(t, _card(l)),
      ];
      expect(xs[0], lessThan(xs[1]));
      expect(xs[1], lessThan(xs[2]));
      expect(_viewers(t, 'pixelheron'), 18400);
      expect(
        find.byKey(const ValueKey('home-live-uptime-pixelheron')),
        findsOneWidget,
      );
      await _end(t);
    });

    testWidgets('is not there with the module off', (t) async {
      final (_, b) = await _app(t, twitchOn: false);
      expect(find.byKey(_shelf), findsNothing);
      final calls = _streams(b);
      await t.pump(const Duration(minutes: 3));
      await settle(t);
      expect(_streams(b), calls, reason: 'no poll for a hidden module');
      await _end(t);
    });

    testWidgets('is not there when no one is live', (t) async {
      final b = FakeTwitchBackend.demo(now: demoNow)..live.clear();
      await _app(t, backend: b);
      expect(find.byKey(_shelf), findsNothing);
      expect(_streams(b), greaterThan(0));
      await _end(t);
    });

    testWidgets('is not there signed out', (t) async {
      final b = FakeTwitchBackend.demo(now: demoNow, signedIn: false);
      await _app(t, backend: b);
      expect(find.byKey(_shelf), findsNothing);
      await _end(t);
    });

    testWidgets('turning the module off takes it away', (t) async {
      final (services, _) = await _app(t);
      expect(find.byKey(_shelf), findsOneWidget);
      await services.setShowTwitch(false);
      await settle(t);
      expect(find.byKey(_shelf), findsNothing);
      await _end(t);
    });
  });

  group('refresh', () {
    testWidgets('after N the frame and the viewers are new', (t) async {
      final b = FakeTwitchBackend.demo(now: demoNow);
      const tpl =
          'https://static-cdn.jtvnw.net/previews-ttv/live_user_pixelheron-{width}x{height}.jpg';
      _relive(b, 'pixelheron', thumbnailUrl: tpl, fetchedAt: demoNow);
      await _app(t, backend: b);
      final frame = _frame(t, 'pixelheron');
      expect(frame, contains('?v='));
      final calls = _streams(b);

      _relive(
        b,
        'pixelheron',
        viewers: 18460,
        fetchedAt: demoNow.add(const Duration(minutes: 1)),
      );
      // Not before the period (1 min by default)...
      await t.pump(const Duration(seconds: 50));
      expect(_streams(b), calls);
      // ... and right after it.
      await t.pump(const Duration(seconds: 11));
      await settle(t);
      expect(_streams(b), calls + 1);
      expect(_viewers(t, 'pixelheron'), 18460);
      expect(_frame(t, 'pixelheron'), isNot(frame));
      await _end(t);
    });

    testWidgets('no request while the row is not on screen', (t) async {
      final (_, b) = await _app(t);
      final shell = t.state<AppShellState>(find.byType(AppShell));
      shell.select(Section.movies);
      await settle(t);
      final hidden = _streams(b);
      await t.pump(const Duration(minutes: 5));
      await settle(t);
      expect(_streams(b), hidden, reason: 'another section is shown');

      // Back on Home: the missed poll runs at once.
      shell.select(Section.home);
      await settle(t);
      expect(_streams(b), hidden + 1);

      // A page over Home hides it too.
      final calls = _streams(b);
      unawaited(
        Navigator.of(t.element(find.byKey(_shelf)))
            .push(MaterialPageRoute<void>(builder: (_) => const Scaffold())),
      );
      await settle(t);
      await t.pump(const Duration(minutes: 3));
      await settle(t);
      expect(_streams(b), calls, reason: 'a page over Home');
      await _end(t);
    });

    testWidgets('no request in the background', (t) async {
      final (_, b) = await _app(t);
      final calls = _streams(b);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await t.pump(const Duration(minutes: 4));
      await settle(t);
      expect(_streams(b), calls);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await settle(t);
      expect(_streams(b), calls + 1, reason: 'the missed poll on return');
      await _end(t);
    });

    testWidgets('scrolled away: no request', (t) async {
      // Short enough for the row to leave the view entirely.
      final (_, b) = await _app(t, size: const Size(1280, 440));
      // Drag Home's list in its middle (the row itself may leave the tree).
      const at = Offset(800, 300);
      await t.dragFrom(at, const Offset(0, -3000));
      await settle(t);
      final calls = _streams(b);
      await t.pump(const Duration(minutes: 3));
      await settle(t);
      expect(_streams(b), calls);
      await t.dragFrom(at, const Offset(0, 6000));
      await settle(t);
      expect(_streams(b), calls + 1);
      await _end(t);
    });

    testWidgets('the setting changes the period', (t) async {
      final (services, b) = await _app(t);
      final refresh = HomeLiveRefresh.of(services.preferences);
      await refresh.set(const Duration(minutes: 5));
      await settle(t);
      final calls = _streams(b);
      await t.pump(const Duration(minutes: 2));
      await settle(t);
      expect(_streams(b), calls, reason: 'every 5 min now');
      await t.pump(const Duration(minutes: 3));
      await settle(t);
      expect(_streams(b), calls + 1);

      await refresh.set(const Duration(seconds: 30));
      await settle(t);
      final fast = _streams(b);
      await t.pump(const Duration(seconds: 30));
      await settle(t);
      expect(_streams(b), fast + 1);
      expect(
        await services.preferences.read(homeLiveRefreshKey),
        '30',
        reason: 'kept',
      );
      await _end(t);
    });

    testWidgets('Settings → Twitch offers the period', (t) async {
      setSurface(t, const Size(1280, 900));
      final services = await twitchServices();
      await services.setShowAdvancedSettings(true);
      await t.pumpWidget(testApp(services, section: Section.settings));
      await settle(t, 8);
      final tile = find.byKey(const ValueKey('settings-home-live-refresh'));
      final page = settingsContent();
      // DSN-029: in the «twitch» group of Settings.
      await openSettingsGroup(t, 'twitch');
      await t.scrollUntilVisible(tile, 200, scrollable: page);
      await settle(t, 3);
      expect(find.text('Every minute'), findsOneWidget);
      await t.tap(tile);
      await settle(t);
      await t.tap(find.byKey(const ValueKey('settings-home-live-refresh-2')));
      await settle(t);
      expect(
        HomeLiveRefresh.of(services.preferences).value,
        const Duration(minutes: 2),
      );
      expect(find.text('Every 2 minutes'), findsOneWidget);
      await _end(t);
    });

    testWidgets('a channel that went offline folds away', (t) async {
      final (_, b) = await _app(t);
      expect(_card('lunaforge'), findsOneWidget);
      b.live.removeWhere((s) => s.login == 'lunaforge');
      await t.pump(const Duration(minutes: 1));
      await t.pump();
      // Still there for a moment, fading...
      expect(
        find.byKey(const ValueKey('home-live-leaving-lunaforge')),
        findsOneWidget,
      );
      await settle(t, 8);
      // ... then gone; the others stay.
      expect(_card('lunaforge'), findsNothing);
      expect(_card('pixelheron'), findsOneWidget);
      await _end(t);
    });
  });

  group('controller', () {
    test('a failure doubles the period and keeps the list', () async {
      final b = _Flaky(now: demoNow);
      final services = await twitchServices(twitch: b);
      final c = HomeLiveController(
        twitch: services.twitch,
        refresh: HomeLiveRefresh.of(services.preferences),
        clock: () => demoNow,
      );
      await c.poll();
      expect(c.streams.map((s) => s.login), [
        'pixelheron',
        'novamarsh',
        'lunaforge',
        'bytelantern',
      ]);
      expect(c.streams.every((s) => s.fetchedAt == demoNow), isTrue);
      b.fail = true;
      await c.poll();
      expect(c.streams, hasLength(4), reason: 'the last list stays');
      expect(c.period, const Duration(minutes: 2));
      await c.poll();
      expect(c.period, const Duration(minutes: 4));
      b.fail = false;
      await c.poll();
      expect(c.period, homeLiveRefreshDefault);
      c.dispose();
    });

    test('follows are asked again only after ten minutes', () async {
      var now = demoNow;
      final b = FakeTwitchBackend.demo(now: demoNow);
      final services = await twitchServices(twitch: b);
      final c = HomeLiveController(
        twitch: services.twitch,
        refresh: HomeLiveRefresh.of(services.preferences),
        clock: () => now,
      );
      int follows() => b.calls.where((x) => x == 'followed').length;
      final before = follows();
      await c.poll();
      expect(follows(), before + 1);
      now = now.add(const Duration(minutes: 5));
      await c.poll();
      expect(follows(), before + 1);
      now = now.add(const Duration(minutes: 6));
      await c.poll();
      expect(follows(), before + 2);
      c.dispose();
    });

    test('more than 100 channels: one request per 100', () async {
      final b = FakeTwitchBackend(
        now: demoNow,
        channels: [
          for (var i = 0; i < 230; i++)
            TwitchChannel(
              userId: '${10000 + i}',
              login: 'c$i',
              displayName: 'C$i',
            ),
        ],
        follows: [for (var i = 0; i < 230; i++) '${10000 + i}'],
      );
      final services = await twitchServices(twitch: b);
      final c = HomeLiveController(
        twitch: services.twitch,
        refresh: HomeLiveRefresh.of(services.preferences),
        clock: () => demoNow,
      );
      final before = _streams(b);
      await c.poll();
      expect(_streams(b) - before, 3);
      c.dispose();
    });

    test('sorted by viewers, then by name', () {
      TwitchStream s(String name, int v) => TwitchStream(
        userId: name,
        login: name.toLowerCase(),
        displayName: name,
        title: '',
        viewers: v,
      );
      expect(
        sortedByViewers([s('b', 10), s('A', 10), s('c', 50)])
            .map((x) => x.displayName),
        ['c', 'A', 'b'],
      );
    });
  });

  group('card', () {
    testWidgets('tap plays, long press opens the channel', (t) async {
      final (services, _) = await _app(t);
      final played = <String>[];
      services.twitch.embedPlayer = (context, target) async =>
          played.add('${target.login}');
      await t.tap(_card('pixelheron'));
      await settle(t);
      expect(played, ['pixelheron']);

      await t.longPress(
        find.descendant(
          of: _card('novamarsh'),
          matching: find.byType(AspectRatio),
        ),
      );
      await settle(t);
      expect(find.byType(TwitchChannelScreen), findsOneWidget);
      await _end(t);
    });

    testWidgets('the remote moves along the row on a TV', (t) async {
      final (services, _) = await _app(
        t,
        size: const Size(960, 540),
        formFactor: FormFactor.tv,
      );
      final played = <String>[];
      services.twitch.embedPlayer = (context, target) async =>
          played.add('${target.login}');
      final first = find.descendant(
        of: _card('pixelheron'),
        matching: find.byType(AspectRatio),
      );
      Focus.of(t.element(first)).requestFocus();
      await settle(t, 4);
      bool focusedIn(String login) {
        final ctx = FocusManager.instance.primaryFocus?.context;
        return ctx != null &&
            find
                .descendant(
                  of: _card(login),
                  matching: find.byWidget(ctx.widget),
                )
                .evaluate()
                .isNotEmpty;
      }

      expect(focusedIn('pixelheron'), isTrue);
      // DSN-065: how many are on the air, in the name of the shelf.
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('home-live-shelf')),
          matching: find.textContaining(RegExp(r'^Live now · \d+$')),
        ),
        findsOneWidget,
      );
      await pressKey(t, LogicalKeyboardKey.arrowRight);
      expect(focusedIn('novamarsh'), isTrue);
      await pressKey(t, LogicalKeyboardKey.select);
      expect(played, ['novamarsh']);
      await _end(t);
    });

    testWidgets('a new frame fades in only once loaded', (t) async {
      final images = <String, Completer<ImageInfo>>{};
      ImageProvider provider(String url, int? _) => _Manual(url, images);
      final key = GlobalKey<LiveFrameState>();
      Widget frame(String url) => MediaQuery(
        data: const MediaQueryData(),
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(
            width: 320,
            height: 180,
            child: LiveFrame(
              key: key,
              url: 'https://frames.test/$url',
              seed: 's',
              provider: provider,
            ),
          ),
        ),
      );
      final pixel = (await t.runAsync(
        () => createTestImage(width: 1, height: 1),
      ))!;
      await t.pumpWidget(frame('a'));
      images['https://frames.test/a']!.complete(ImageInfo(image: pixel));
      await t.pump();
      await t.pumpWidget(frame('b'));
      await t.pump(const Duration(seconds: 2));
      // Not loaded yet: the old frame stays on screen, the new one waits.
      final state = key.currentState!;
      expect(state.shown, 'https://frames.test/a');
      expect(state.incoming, 'https://frames.test/b');

      images['https://frames.test/b']!.complete(
        ImageInfo(image: pixel.clone()),
      );
      // The stream reports the frame, the next frame starts the fade.
      for (var i = 0; i < 3; i++) {
        await t.pump(const Duration(milliseconds: 16));
      }
      await t.pump(const Duration(milliseconds: 200));
      // Fading in over the old one...
      expect(state.shown, 'https://frames.test/a');
      final fade = t.widget<FadeTransition>(
        find.descendant(
          of: find.byKey(const ValueKey('live-frame-incoming')),
          matching: find.byType(FadeTransition),
        ),
      );
      expect(fade.opacity.value, inExclusiveRange(0, 1));
      // ... then in its place.
      await t.pump(const Duration(seconds: 1));
      expect(state.shown, 'https://frames.test/b');
      expect(state.incoming, isNull);

      // A frame that does not load leaves the last good one.
      await t.pumpWidget(frame('c'));
      images['https://frames.test/c']!.completeError(Exception('gone'));
      await t.pump(const Duration(seconds: 2));
      expect(state.shown, 'https://frames.test/b');
      await t.pumpWidget(const SizedBox());
    });
  });

  group('goldens', () {
    for (final (name, ff, size) in <(String, FormFactor, Size)>[
      ('phone', FormFactor.phone, const Size(390, 844)),
      ('desktop', FormFactor.desktop, const Size(1280, 800)),
      ('tv', FormFactor.tv, const Size(960, 540)),
    ]) {
      testWidgets('home with live now on $name', (t) async {
        await _app(t, size: size, formFactor: ff);
        // Clear of the bar over the top of the page (DSN-053).
        await Scrollable.ensureVisible(
          t.element(find.byKey(_shelf)),
          alignment: .2,
        );
        await settle(t);
        await expectLater(
          find.byKey(screenshotKey),
          matchesGoldenFile('goldens/home_live_$name.png'),
        );
        await _end(t);
      });
    }
  });
}

/// A fake Helix whose `streams` fails like a network error while [fail].
class _Flaky extends FakeTwitchBackend {
  _Flaky({required super.now})
    : super(
        channels: FakeTwitchBackend.demo(now: now).channels,
        live: FakeTwitchBackend.demo(now: now).live,
        follows: FakeTwitchBackend.demo(now: now).follows,
      );

  bool fail = false;

  @override
  Future<List<TwitchStream>> liveStreams(List<String> userIds) async {
    if (fail) throw const SocketException('down');
    return super.liveStreams(userIds);
  }
}

/// An image that loads when the test completes its entry in [images].
class _Manual extends ImageProvider<_Manual> {
  const _Manual(this.url, this.images);

  final String url;
  final Map<String, Completer<ImageInfo>> images;

  @override
  Future<_Manual> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(_Manual key, ImageDecoderCallback decode) =>
      OneFrameImageStreamCompleter(
        images.putIfAbsent(url, Completer<ImageInfo>.new).future,
      );

  @override
  bool operator ==(Object other) => other is _Manual && other.url == url;

  @override
  int get hashCode => url.hashCode;
}
