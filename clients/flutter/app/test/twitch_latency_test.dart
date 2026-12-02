// SPDX-License-Identifier: MPL-2.0
//
// TWI-048: latency indicator, «К эфиру» and «Догонять автоматически» in the
// native live player (ADR-0052). A fake live stream stands in for the
// core's proxy: 2 s segments with program date-times, an encoder 1 s
// behind the wall clock, ad breaks as date ranges, and a fake clock that
// moves the playhead at the engine's rate while it plays. The controller
// tests run `LivePlaybackController` with the app's telemetry wrapper on a
// fake engine; the widget tests show the indicator on a phone, a computer
// and a TV.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/l10n/l10n.dart';
import 'package:kinolune/platform/form_factor.dart';
import 'package:kinolune/screens/twitch/twitch_player_screen.dart';
import 'package:kinolune/twitch/twitch_latency.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_player/pa_player.dart';
import 'package:pa_player/testing.dart';

import 'support/test_app.dart';

const _segment = Duration(seconds: 2);
const _encoder = Duration(seconds: 1);
const _target = Duration(seconds: 3);

/// A fake clock the tests move by hand.
class _Clock {
  DateTime now = DateTime.utc(2026, 12, 2, 18);
  DateTime call() => now;
}

/// A fake live playlist behind the proxy: [edge] is the end of the newest
/// complete segment; the playhead moves with the engine on [advance].
class _FakeStream implements LiveTelemetry {
  _FakeStream(this.clock, {required Duration behind})
    : started = clock.now.subtract(const Duration(hours: 1)) {
    playhead = clock.now.subtract(behind);
  }

  final _Clock clock;
  late DateTime playhead;

  /// Ad breaks as `twitch-stitched-ad` date ranges: [start, end).
  final ads = <(DateTime, DateTime)>[];

  /// The proxy's own latency figure (null: only the playhead is reported).
  Duration? proxyLatency;
  int resets = 0;
  int reports = 0;

  /// Program date-time when the stream started.
  final DateTime started;

  /// End of the newest complete segment.
  DateTime get edge {
    final encoded = clock.now.subtract(_encoder).difference(started);
    final whole = encoded.inMilliseconds ~/ _segment.inMilliseconds;
    return started.add(_segment * whole);
  }

  (DateTime, DateTime)? get _ad {
    for (final a in ads) {
      if (!playhead.isBefore(a.$1) && playhead.isBefore(a.$2)) return a;
    }
    return null;
  }

  /// [d] of wall time; the playhead moves at [rate] while [playing].
  void advance(Duration d, {required double rate, required bool playing}) {
    clock.now = clock.now.add(d);
    if (playing) {
      playhead = playhead.add(
        Duration(microseconds: (d.inMicroseconds * rate).round()),
      );
      if (playhead.isAfter(clock.now)) playhead = clock.now;
    }
  }

  @override
  Future<LiveReport?> report({
    required double cacheAhead,
    required double rate,
  }) async {
    reports++;
    final ad = _ad;
    return LiveReport(
      mode: LiveLatencyMode.lowLatency,
      latency: proxyLatency,
      target: _target,
      // What the core would say; the app decides itself.
      rate: 1.0,
      ad: ad == null
          ? null
          : LiveAd(id: 'stitched-ad-1', remaining: ad.$2.difference(playhead)),
      seekAllowed: ad == null,
      playhead: playhead,
      edge: edge,
    );
  }

  /// The proxy forgets the playhead; the player restarts at the newest
  /// segments: the edge minus the target latency.
  @override
  Future<void> resetPlayhead() async {
    resets++;
    playhead = clock.now.subtract(_target);
  }

  @override
  Future<void> close() async {}
}

class _Rig {
  _Rig({Duration behind = const Duration(seconds: 3), bool auto = true}) {
    stream = _FakeStream(clock, behind: behind);
    latency = TwitchLatencyController(autoCatchUp: auto, clock: clock.call);
    engine = FakePlayerEngine()
      ..emit((s) => s.copyWith(playing: true, rate: 1.0));
    controller = LivePlaybackController(
      engine: engine,
      telemetry: TwitchCatchUpTelemetry.wrap(
        stream,
        autoCatchUp: latency.autoCatchUp,
        clock: clock.call,
      ),
      url: 'http://127.0.0.1:9/token/live.m3u8',
    );
    latency.attach(engine: engine.state, status: controller.status);
  }

  final clock = _Clock();
  late final _FakeStream stream;
  late final TwitchLatencyController latency;
  late final FakePlayerEngine engine;
  late final LivePlaybackController controller;

  LiveStatus get status => controller.status.value;
  TwitchLatencyView get view => TwitchLatencyView.of(status);
  double get rate => engine.state.value.rate;
  bool get playing => engine.state.value.playing;

  /// Plays [d] in 0.5 s ticks of the controller; returns the rates seen.
  Future<List<double>> play(Duration d) async {
    final rates = <double>[];
    var left = d;
    const step = Duration(milliseconds: 500);
    while (left > Duration.zero) {
      stream.advance(step, rate: rate, playing: playing);
      await controller.tick();
      rates.add(rate);
      left -= step;
    }
    return rates;
  }

  void pause() => engine.emit((s) => s.copyWith(playing: false));
  void resume() => engine.emit((s) => s.copyWith(playing: true));

  Future<void> dispose() async {
    latency.dispose();
    await controller.dispose();
  }
}

Duration _ms(int ms) => Duration(milliseconds: ms);

Widget _host(Widget child, FormFactor form) => FormFactorScope(
  formFactor: form,
  child: MaterialApp(
    localizationsDelegates: kLocalizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(
      body: Align(
        alignment: Alignment.bottomCenter,
        child: SizedBox(height: 48, child: child),
      ),
    ),
  ),
);

LiveStatus _status({
  required double latency,
  double rate = 1.0,
  LiveAd? ad,
  bool shouldJump = false,
}) => LiveStatus(
  latency: _ms((latency * 1000).round()),
  target: _target,
  rate: rate,
  ad: ad,
  seekAllowed: ad == null,
  shouldJump: shouldJump,
);

void main() {
  group('policy', () {
    const p = TwitchCatchUpPolicy.lowLatency;

    test('gentle 1.05×, 1.1× far behind, hysteresis down to the target', () {
      double rate(double latency, double current) => p.rate(
        latency: _ms((latency * 1000).round()),
        inAd: false,
        current: current,
      );
      expect(rate(3.5, 1.0), 1.0, reason: 'within the start margin');
      expect(rate(4.5, 1.0), 1.05);
      expect(rate(7.0, 1.0), 1.1);
      expect(rate(3.5, 1.05), 1.05, reason: 'running: on to the target');
      expect(rate(3.0, 1.05), 1.0, reason: 'at the target');
      expect(rate(30, 2.0), 2.0, reason: 'a speed the user chose stays');
      expect(
        p.rate(latency: null, inAd: false, current: 1.05),
        1.0,
        reason: 'no latency known',
      );
      expect(
        p.rate(latency: _ms(9000), inAd: true, current: 1.05),
        1.0,
        reason: 'ads play at 1×',
      );
      expect(p.shouldJump(_ms(23001)), isTrue);
      expect(p.shouldJump(_ms(22000)), isFalse);
    });

    test('stable mode aims at 8 s', () {
      final s = TwitchCatchUpPolicy.forMode(LiveLatencyMode.stable);
      expect(s.target, const Duration(seconds: 8));
      expect(
        s.rate(latency: _ms(10000), inAd: false, current: 1.0),
        1.0,
      );
      expect(
        s.rate(latency: _ms(11500), inAd: false, current: 1.0),
        1.05,
      );
    });

    test('the stored switch', () {
      expect(twitchAutoCatchUpFrom(null), isTrue);
      expect(twitchAutoCatchUpFrom('off'), isFalse);
      expect(twitchAutoCatchUpFrom('on'), isTrue);
      expect(twitchAutoCatchUpValue(false), 'off');
    });
  });

  group('controller on a fake clock and a fake playlist', () {
    test('the latency is the clock minus the program date-time', () async {
      final r = _Rig(behind: const Duration(seconds: 6), auto: false);
      await r.controller.tick();
      expect(r.status.latency, const Duration(seconds: 6));
      // Playing at 1×: it stays.
      await r.play(const Duration(seconds: 10));
      expect(r.status.latency, const Duration(seconds: 6));
      // Paused 10 s: 10 s more.
      r.pause();
      await r.play(const Duration(seconds: 10));
      expect(r.status.latency, const Duration(seconds: 16));
      // The proxy's own figure wins when it has one.
      r.stream.proxyLatency = _ms(15400);
      await r.controller.tick();
      expect(r.status.latency, _ms(15400));
      await r.dispose();
    });

    test('«К эфиру» moves to the edge minus the target', () async {
      final r = _Rig(behind: const Duration(seconds: 15));
      await r.controller.tick();
      expect(r.view.showGoLive, isTrue);
      expect(r.view.level, TwitchLatencyLevel.behind);
      final opens = r.engine.calls.where((c) => c.startsWith('open')).length;
      expect(await twitchGoLive(r.controller), isTrue);
      expect(r.stream.resets, 1);
      expect(
        r.engine.calls.where((c) => c.startsWith('open')).length,
        opens + 1,
        reason: 'the player reopens the proxy at the edge',
      );
      await r.controller.tick();
      expect(r.stream.playhead, r.clock.now.subtract(_target));
      expect(r.status.latency, _target);
      expect(r.view.showGoLive, isFalse);
      expect(r.view.level, TwitchLatencyLevel.live);
      await r.dispose();
    });

    test('auto catch-up speeds up, then 1× at the target', () async {
      final r = _Rig(behind: const Duration(seconds: 7));
      final rates = await r.play(const Duration(seconds: 120));
      expect(rates.first, 1.1, reason: '4 s over the target: faster');
      expect(rates, contains(1.05));
      expect(rates.every((x) => x <= 1.1 && x >= 1.0), isTrue);
      expect(rates.last, 1.0);
      expect(r.status.latency! <= _target, isTrue);
      expect(r.status.latency! >= _target - _ms(500), isTrue);
      // Stays at 1× once there.
      final later = await r.play(const Duration(seconds: 20));
      expect(later.toSet(), {1.0});
      await r.dispose();
    });

    test('switched off: always 1×, and switching off stops it', () async {
      final r = _Rig(behind: const Duration(seconds: 9), auto: false);
      expect((await r.play(const Duration(seconds: 10))).toSet(), {1.0});
      expect(r.view.showGoLive, isTrue, reason: '«К эфиру» is still there');
      r.latency.autoCatchUpOn = true;
      await r.play(const Duration(seconds: 1));
      expect(r.rate, greaterThan(1.0));
      r.latency.autoCatchUpOn = false;
      await r.play(const Duration(seconds: 1));
      expect(r.rate, 1.0);
      await r.dispose();
    });

    test('during an ad it does nothing', () async {
      final r = _Rig(behind: const Duration(seconds: 6));
      await r.play(const Duration(seconds: 1));
      expect(r.rate, greaterThan(1.0), reason: 'catching up before the ad');
      // An ad break starts under the playhead and lasts 30 s.
      r.stream.ads.add((
        r.stream.playhead,
        r.stream.playhead.add(const Duration(seconds: 30)),
      ));
      final rates = await r.play(const Duration(seconds: 10));
      expect(rates.toSet(), {1.0}, reason: 'ads play at 1×, never faster');
      expect(r.status.inAd, isTrue);
      expect(r.view.showGoLive, isFalse);
      expect(await twitchGoLive(r.controller), isFalse);
      expect(r.stream.resets, 0, reason: 'no jumping over an ad');
      // A pause during the ad offers nothing either.
      r.pause();
      await r.play(const Duration(seconds: 10));
      r.resume();
      await r.play(_ms(500));
      expect(r.latency.offer.value, isNull);
      await r.dispose();
    });

    test('after a pause «Догнать эфир» is offered', () async {
      final r = _Rig();
      await r.play(const Duration(seconds: 2));
      // A short pause: nothing.
      r.pause();
      await r.play(const Duration(seconds: 2));
      r.resume();
      await r.play(_ms(500));
      expect(r.latency.offer.value, isNull);
      // 40 s away: the offer, with how far behind.
      r.pause();
      await r.play(const Duration(seconds: 40));
      expect(r.latency.offer.value, isNull, reason: 'not while paused');
      r.resume();
      await r.play(_ms(500));
      final behind = r.latency.offer.value;
      expect(behind, isNotNull);
      expect(behind! > const Duration(seconds: 40), isTrue);
      expect(r.status.shouldJump, isTrue);
      expect(r.view.level, TwitchLatencyLevel.far);
      // Taken: back at the edge, the offer goes.
      r.latency.dismissOffer();
      await twitchGoLive(r.controller);
      await r.controller.tick();
      expect(r.latency.offer.value, isNull);
      expect(r.status.latency, _target);
      await r.dispose();
    });
  });

  group('indicator', () {
    setUpAll(loadAppFonts);

    Future<void> pumpBar(
      WidgetTester t,
      FormFactor form,
      Size size,
      LiveStatus status, {
      VoidCallback? onGoLive,
    }) async {
      setSurface(t, size);
      await t.pumpWidget(
        _host(
          TwitchLiveBar(
            status: ValueNotifier(status),
            onGoLive: onGoLive ?? () {},
          ),
          form,
        ),
      );
      await t.pump(const Duration(milliseconds: 400));
    }

    Color? dot(WidgetTester t) {
      final box = t.widget<AnimatedContainer>(
        find.byKey(const ValueKey('twitch-latency-dot')),
      );
      return (box.decoration! as BoxDecoration).color;
    }

    testWidgets('computer: the delay, on time, no «К эфиру»', (t) async {
      final semantics = t.ensureSemantics();
      await pumpBar(
        t,
        FormFactor.desktop,
        const Size(1440, 900),
        _status(latency: 2.5),
      );
      expect(find.text('Delay 2.5 s'), findsOneWidget);
      expect(find.byKey(const ValueKey('twitch-go-live')), findsNothing);
      expect(
        dot(t),
        TwitchLatencyIndicator.levelColor(TwitchLatencyLevel.live),
      );
      expect(
        find.bySemanticsLabel('3 s behind the broadcast'),
        findsOneWidget,
      );
      semantics.dispose();
    });

    testWidgets('computer: behind and catching up, «К эфиру»', (t) async {
      var pressed = 0;
      await pumpBar(
        t,
        FormFactor.desktop,
        const Size(1440, 900),
        _status(latency: 6.2, rate: 1.05),
        onGoLive: () => pressed++,
      );
      expect(find.text('Delay 6.2 s · 1.05×'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('twitch-latency-catching-up')),
        findsOneWidget,
      );
      expect(
        dot(t),
        TwitchLatencyIndicator.levelColor(TwitchLatencyLevel.behind),
      );
      await t.tap(find.byKey(const ValueKey('twitch-go-live')));
      expect(pressed, 1);
    });

    testWidgets('phone: «≈ 3 s» in the narrow bar', (t) async {
      await pumpBar(
        t,
        FormFactor.phone,
        const Size(390, 844),
        _status(latency: 3.4),
      );
      expect(find.text('≈ 3 s'), findsOneWidget);
      expect(find.text('Delay 3.4 s'), findsNothing);
      expect(t.takeException(), isNull, reason: 'no overflow');
    });

    testWidgets('TV: larger, far behind in red, «К эфиру»', (t) async {
      await pumpBar(
        t,
        FormFactor.tv,
        const Size(1920, 1080),
        _status(latency: 40, shouldJump: true),
      );
      expect(find.text('Delay 40.0 s'), findsOneWidget);
      final text = t.widget<Text>(find.byKey(const ValueKey('twitch-latency')));
      expect(text.style!.fontSize, 20);
      expect(
        dot(t),
        TwitchLatencyIndicator.levelColor(TwitchLatencyLevel.far),
      );
      expect(find.byKey(const ValueKey('twitch-go-live')), findsOneWidget);
    });

    testWidgets('an ad: no «К эфиру», no catch-up mark', (t) async {
      await pumpBar(
        t,
        FormFactor.desktop,
        const Size(1440, 900),
        _status(
          latency: 12,
          ad: const LiveAd(id: 'stitched-ad-1', remaining: Duration(seconds: 15)),
        ),
      );
      expect(find.byKey(const ValueKey('twitch-go-live')), findsNothing);
      expect(
        find.byKey(const ValueKey('twitch-latency-catching-up')),
        findsNothing,
      );
    });

    testWidgets('the offer after a pause on every form factor', (t) async {
      for (final (form, size) in [
        (FormFactor.phone, const Size(390, 844)),
        (FormFactor.desktop, const Size(1440, 900)),
        (FormFactor.tv, const Size(1920, 1080)),
      ]) {
        setSurface(t, size);
        final offer = ValueNotifier<Duration?>(const Duration(seconds: 45));
        var caught = 0;
        var dismissed = 0;
        await t.pumpWidget(
          FormFactorScope(
            formFactor: form,
            child: MaterialApp(
              localizationsDelegates: kLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                body: Stack(
                  children: [
                    TwitchCatchUpOffer(
                      offer: offer,
                      onCatchUp: () => caught++,
                      onDismiss: () => dismissed++,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await t.pump();
        expect(find.text('Behind the broadcast by 0:45'), findsOneWidget);
        expect(t.takeException(), isNull, reason: '$form: no overflow');
        await t.tap(find.byKey(const ValueKey('twitch-catch-up')));
        await t.tap(find.byKey(const ValueKey('twitch-catch-up-dismiss')));
        expect((caught, dismissed), (1, 1));
        offer.value = null;
        await t.pump();
        expect(
          find.byKey(const ValueKey('twitch-catch-up-offer')),
          findsNothing,
        );
      }
    });
  });
}
