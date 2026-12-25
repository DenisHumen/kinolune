// SPDX-License-Identifier: MPL-2.0
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_design/pa_design.dart'
    show PaGlassSettings, PaPerformanceProfile;
import 'package:pa_player/pa_player.dart';

Widget _level({
  bool playing = true,
  bool tickers = true,
  bool still = false,
  PaPerformanceProfile performance = PaPerformanceProfile.full,
}) => MediaQuery(
  data: MediaQueryData(disableAnimations: still),
  child: Directionality(
    textDirection: TextDirection.ltr,
    child: PaGlassSettings(
      performance: performance,
      child: TickerMode(
        enabled: tickers,
        child: PlayingLevel(playing: playing, color: Colors.white),
      ),
    ),
  ),
);

void main() {
  bool moving(WidgetTester t) =>
      t.state<PlayingLevelState>(find.byType(PlayingLevel)).moving;

  testWidgets('the level moves ten times a second, not every frame', (t) async {
    await t.pumpWidget(_level());
    expect(moving(t), isTrue);
    expect(t.binding.hasScheduledFrame, isFalse);
    await t.pump(PlayingLevel.frameInterval ~/ 2);
    expect(t.binding.hasScheduledFrame, isFalse);
    await t.pump(PlayingLevel.frameInterval);
    expect(t.binding.transientCallbackCount, 0, reason: 'no ticker runs');
  });

  testWidgets('it stands on pause, out of sight, when asked and on a weak '
      'device', (t) async {
    for (final still in [
      _level(playing: false),
      _level(tickers: false),
      _level(still: true),
      _level(performance: PaPerformanceProfile.reduced),
    ]) {
      await t.pumpWidget(_level());
      expect(moving(t), isTrue);
      await t.pumpWidget(still);
      expect(moving(t), isFalse);
    }
  });

  testWidgets('a list melts only at an edge with more behind it', (t) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await t.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ScrollFade(
          child: ListView.builder(
            controller: scroll,
            itemCount: 40,
            itemBuilder: (_, i) => const SizedBox(height: 50),
          ),
        ),
      ),
    );
    await t.pump();
    (double, double) edges() {
      final s = t.state(find.byType(ScrollFade)) as dynamic;
      return s.hidden as (double, double);
    }

    expect(edges(), (0.0, 1.0));
    scroll.jumpTo(400);
    await t.pump();
    expect(edges(), (1.0, 1.0));
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await t.pump();
    expect(edges(), (1.0, 0.0));
  });
}
